//! The relay runs on a real port, against a stand-in for Google and Apple that signs real tokens.

use std::{
    collections::HashMap,
    process::Command,
    sync::{Arc, Mutex},
    time::Duration,
};

use axum::{Form, Json, Router, extract::State, routing::get};
use base64::{Engine, engine::general_purpose::URL_SAFE_NO_PAD};
use futures_util::StreamExt;
use jsonwebtoken::{Algorithm, EncodingKey, Header, jwk::Jwk};
use requeue_relay::{
    App, Config, R2, Shared, router,
    signin::{Apple, AppleKey, Google},
};
use reqwest::{Client, Method, RequestBuilder, Response, StatusCode, redirect::Policy};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use tempfile::TempDir;
use url::Url;

fn openssl(args: &str) -> Vec<u8> {
    let out = Command::new("openssl").args(args.split(' ')).output().unwrap();
    assert!(out.status.success(), "{}", String::from_utf8_lossy(&out.stderr));
    out.stdout
}

struct Fake {
    pem: Vec<u8>,
    claims: Mutex<Value>,
    form: Mutex<Value>,
    revoked: Mutex<Vec<Value>>,
}

async fn keys(State(fake): State<Arc<Fake>>) -> Json<Value> {
    let key = EncodingKey::from_rsa_pem(&fake.pem).unwrap();
    let mut jwk = Jwk::from_encoding_key(&key, Algorithm::RS256).unwrap();
    jwk.common.key_id = Some("one".into());
    Json(json!({ "keys": [jwk] }))
}

async fn token(State(fake): State<Arc<Fake>>, Form(form): Form<Value>) -> Json<Value> {
    *fake.form.lock().unwrap() = form;
    Json(json!({ "id_token": sign(&fake), "refresh_token": "refresh" }))
}

async fn revoke(State(fake): State<Arc<Fake>>, Form(form): Form<Value>) -> StatusCode {
    fake.revoked.lock().unwrap().push(form);
    StatusCode::OK
}

fn sign(fake: &Fake) -> String {
    let mut header = Header::new(Algorithm::RS256);
    header.kid = Some("one".into());
    let key = EncodingKey::from_rsa_pem(&fake.pem).unwrap();
    let claims = fake.claims.lock().unwrap().clone();
    jsonwebtoken::encode(&header, &claims, &key).unwrap()
}

type Bucket = Arc<Mutex<HashMap<String, axum::body::Bytes>>>;

/// A stand-in for R2. It refuses a request without a signature.
async fn r2(State(bucket): State<Bucket>, request: axum::extract::Request) -> (StatusCode, axum::body::Bytes) {
    let (parts, body) = request.into_parts();
    let query = parts.uri.query().unwrap_or_default();
    if !query.contains("X-Amz-Credential=key-id") || !query.contains("X-Amz-Signature=") {
        return (StatusCode::FORBIDDEN, Default::default());
    }
    let path = parts.uri.path().to_string();
    match parts.method {
        Method::PUT => {
            let body = axum::body::to_bytes(body, usize::MAX).await.unwrap();
            bucket.lock().unwrap().insert(path, body);
            (StatusCode::OK, Default::default())
        }
        Method::DELETE => {
            bucket.lock().unwrap().remove(&path);
            (StatusCode::NO_CONTENT, Default::default())
        }
        _ => match bucket.lock().unwrap().get(&path) {
            Some(body) => (StatusCode::OK, body.clone()),
            None => (StatusCode::NOT_FOUND, Default::default()),
        },
    }
}

struct World {
    app: Shared,
    bucket: Bucket,
    url: String,
    fake: Arc<Fake>,
    http: Client,
    folder: TempDir,
}

struct Mac<'a> {
    world: &'a World,
    token: String,
    id: String,
}

async fn serve(router: Router) -> String {
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let url = format!("http://{}", listener.local_addr().unwrap());
    tokio::spawn(async move { axum::serve(listener, router).await.unwrap() });
    url
}

fn soon() -> u64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_secs() + 300
}

fn part(url: &Url, name: &str) -> String {
    url.query_pairs().find(|(n, _)| n == name).unwrap_or_else(|| panic!("no {name}")).1.into()
}

impl World {
    async fn new() -> World {
        World::start(false).await
    }

    async fn start(remote: bool) -> World {
        let bucket = Bucket::default();
        let endpoint = serve(Router::new().fallback(r2).with_state(bucket.clone())).await;
        let fake = Arc::new(Fake {
            pem: openssl("genrsa 2048"),
            claims: Mutex::default(),
            form: Mutex::default(),
            revoked: Mutex::default(),
        });
        let provider = serve(
            Router::new()
                .route("/keys", get(keys))
                .route("/token", axum::routing::post(token))
                .route("/revoke", axum::routing::post(revoke))
                .with_state(fake.clone()),
        )
        .await;
        let mut google = Google::new("google-client".into(), "google-secret".into());
        google.token = format!("{provider}/token");
        let pem = String::from_utf8(openssl("genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256")).unwrap();
        let key = AppleKey { team: "team".into(), id: "key".into(), pem };
        let mut apple = Apple::new("apple-client".into(), Some(key));
        apple.token = format!("{provider}/token");
        apple.revoke = format!("{provider}/revoke");
        for issuer in [&mut google.issuer, &mut apple.issuer] {
            issuer.keys = format!("{provider}/keys");
        }
        let folder = TempDir::new().unwrap();
        let app = App::new(Config {
            url: "https://relay.test".into(),
            r2: remote.then(|| R2 {
                endpoint,
                bucket: "items".into(),
                key: "key-id".into(),
                secret: "key-secret".into(),
            }),
            folder: folder.path().into(),
            google: Some(google),
            apple,
        })
        .unwrap();
        let http = Client::builder().redirect(Policy::none()).build().unwrap();
        World { url: serve(router(app.clone())).await, app, bucket, fake, http, folder }
    }

    fn at(&self, method: Method, path: &str) -> RequestBuilder {
        self.http.request(method, format!("{}{path}", self.url))
    }

    fn claim(&self, provider: &str, subject: &str, nonce: String) {
        let issuer = if provider == "apple" { "https://appleid.apple.com" } else { "https://accounts.google.com" };
        *self.fake.claims.lock().unwrap() = json!({
            "iss": issuer, "aud": format!("{provider}-client"), "sub": subject, "exp": soon(),
            "email": format!("{subject}@example.com"), "nonce": nonce,
        });
    }

    /// Opens the login and prepares the token that Google returns.
    async fn login(&self, subject: &str, verifier: &str) -> Url {
        let challenge = URL_SAFE_NO_PAD.encode(Sha256::digest(verifier));
        let answer = self.at(Method::GET, &format!("/login/google?challenge={challenge}")).send().await.unwrap();
        assert_eq!(answer.status(), StatusCode::SEE_OTHER);
        let to = Url::parse(answer.headers()["location"].to_str().unwrap()).unwrap();
        self.claim("google", subject, part(&to, "nonce"));
        to
    }

    async fn callback(&self, to: &Url) -> Response {
        self.at(Method::GET, &format!("/callback/google?state={}&code=abc", part(to, "state"))).send().await.unwrap()
    }

    /// Sends the token that macOS gives to the app.
    async fn apple(&self, nonce: &str) -> Response {
        let body = json!({ "token": sign(&self.fake), "nonce": nonce, "code": "once", "device": "Test Mac" });
        self.at(Method::POST, "/sessions/apple").json(&body).send().await.unwrap()
    }

    async fn session(&self, code: &str, verifier: &str) -> Response {
        let body = json!({ "code": code, "verifier": verifier, "device": "Test\nMac" });
        self.at(Method::POST, "/sessions").json(&body).send().await.unwrap()
    }

    async fn mac(&self, provider: &str, subject: &str) -> Mac<'_> {
        let answer = if provider == "apple" {
            self.claim("apple", subject, hex::encode(Sha256::digest("raw")));
            self.apple("raw").await
        } else {
            let to = self.login(subject, "verifier").await;
            let code = code_in(self.callback(&to).await).await;
            self.session(&code, "verifier").await
        };
        assert_eq!(answer.status(), StatusCode::OK);
        let body: Value = answer.json().await.unwrap();
        assert_eq!(body["email"], format!("{subject}@example.com"));
        Mac { world: self, token: body["token"].as_str().unwrap().into(), id: body["device"].as_str().unwrap().into() }
    }

    /// The first Mac of an account, which approved itself.
    async fn first(&self, subject: &str) -> Mac<'_> {
        let mac = self.mac("google", subject).await;
        assert_eq!(mac.offer("public").await, StatusCode::NO_CONTENT);
        assert_eq!(mac.approve(&mac.id, json!({ "sealed_key": "sealed" })).await, StatusCode::NO_CONTENT);
        mac
    }
}

async fn code_in(page: Response) -> String {
    assert_eq!(page.status(), StatusCode::OK);
    assert!(page.headers()["content-security-policy"].to_str().unwrap().contains("default-src 'none'"));
    assert_eq!(page.headers()["cache-control"], "no-store");
    let text = page.text().await.unwrap();
    text.split("requeue://login?code=").nth(1).unwrap().split('"').next().unwrap().into()
}

impl Mac<'_> {
    fn at(&self, method: Method, path: &str) -> RequestBuilder {
        self.world.at(method, path).bearer_auth(&self.token)
    }

    async fn status(&self, method: Method, path: &str) -> StatusCode {
        self.at(method, path).send().await.unwrap().status()
    }

    async fn json(&self, path: &str) -> Value {
        self.at(Method::GET, path).send().await.unwrap().error_for_status().unwrap().json().await.unwrap()
    }

    async fn offer(&self, key: &str) -> StatusCode {
        let body = json!({ "public_key": key });
        self.at(Method::PUT, "/devices/current/public-key").json(&body).send().await.unwrap().status()
    }

    async fn approve(&self, id: &str, body: Value) -> StatusCode {
        self.at(Method::PUT, &format!("/devices/{id}/key")).json(&body).send().await.unwrap().status()
    }

    async fn pair(&self, id: &str, body: Value) -> StatusCode {
        self.at(Method::PUT, &format!("/devices/{id}/pairing")).json(&body).send().await.unwrap().status()
    }

    async fn put(&self, id: &str, body: &'static [u8]) -> StatusCode {
        self.at(Method::PUT, &format!("/objects/{id}")).body(body).send().await.unwrap().status()
    }
}

const A: &str = "0b7e7c1e-5f0b-4c57-9d0f-3a4d7e1f0001";
const B: &str = "0b7e7c1e-5f0b-4c57-9d0f-3a4d7e1f0002";

#[tokio::test]
async fn google_signs_in_with_pkce_and_identity_only() {
    let world = World::new().await;
    let to = world.login("ana", "verifier").await;
    assert_eq!(part(&to, "scope"), "openid email");
    assert_eq!(part(&to, "redirect_uri"), "https://relay.test/callback/google");
    let mac = world.mac("google", "ana").await;
    let form = world.fake.form.lock().unwrap().clone();
    assert_eq!(form["client_secret"], "google-secret");
    assert_eq!(form["code_verifier"].as_str().unwrap().len(), 64);
    let account = mac.json("/account").await;
    assert_eq!((account["approved"].clone(), account["used"].clone()), (json!(false), json!(0)));
    assert_eq!(mac.json("/devices").await[0]["name"], "TestMac");
}

#[tokio::test]
async fn apple_signs_in_with_the_token_of_the_mac() {
    let world = World::new().await;
    world.mac("apple", "bo").await;
    assert_eq!(world.apple("another").await.status(), StatusCode::BAD_REQUEST);
    for (claim, value) in [("aud", json!("another-app")), ("iss", json!("https://evil.example")), ("exp", json!(1))] {
        world.claim("apple", "bo", hex::encode(Sha256::digest("raw")));
        world.fake.claims.lock().unwrap()[claim] = value;
        assert_eq!(world.apple("raw").await.status(), StatusCode::BAD_REQUEST, "{claim}");
    }
    let body = json!({ "token": "not a token", "nonce": "raw", "device": "Test Mac" });
    let answer = world.at(Method::POST, "/sessions/apple").json(&body).send().await.unwrap();
    assert_eq!(answer.status(), StatusCode::BAD_REQUEST);
}

#[tokio::test]
async fn a_deleted_account_leaves_the_apple_account_of_the_person() {
    let world = World::new().await;
    let mac = world.mac("apple", "bo").await;
    let form = world.fake.form.lock().unwrap().clone();
    assert_eq!((form["code"].clone(), form["client_id"].clone()), (json!("once"), json!("apple-client")));
    assert_eq!(form["client_secret"].as_str().unwrap().split('.').count(), 3);
    // A later sign-in without a code keeps the token.
    world.claim("apple", "bo", hex::encode(Sha256::digest("raw")));
    let body = json!({ "token": sign(&world.fake), "nonce": "raw", "device": "Test Mac" });
    world.at(Method::POST, "/sessions/apple").json(&body).send().await.unwrap().error_for_status().unwrap();
    assert_eq!(mac.status(Method::DELETE, "/account").await, StatusCode::NO_CONTENT);
    let revoked = world.fake.revoked.lock().unwrap().clone();
    assert_eq!((revoked.len(), revoked[0]["token"].clone()), (1, json!("refresh")));

    let google = world.mac("google", "ana").await;
    assert_eq!(google.status(Method::DELETE, "/account").await, StatusCode::NO_CONTENT);
    assert_eq!(world.fake.revoked.lock().unwrap().len(), 1);
}

#[tokio::test]
async fn the_same_person_gets_the_same_account_and_providers_stay_apart() {
    let world = World::new().await;
    let (one, _two) = (world.mac("google", "ana").await, world.mac("google", "ana").await);
    assert_eq!(one.json("/devices").await.as_array().unwrap().len(), 2);
    let other = world.mac("apple", "ana").await;
    assert_eq!(other.json("/devices").await.as_array().unwrap().len(), 1);
}

#[tokio::test]
async fn a_token_with_one_wrong_claim_does_not_sign_in() {
    let world = World::new().await;
    for (claim, value) in [
        ("nonce", json!("other")),
        ("aud", json!("another-app")),
        ("iss", json!("https://evil.example")),
        ("exp", json!(1_000_000)),
    ] {
        let to = world.login("ana", "verifier").await;
        world.fake.claims.lock().unwrap()[claim] = value;
        let page = world.callback(&to).await;
        assert_eq!(page.status(), StatusCode::BAD_REQUEST, "{claim}");
        assert!(!page.text().await.unwrap().contains("code="), "{claim}");
    }
}

#[tokio::test]
async fn a_state_and_a_code_work_once_and_only_with_the_verifier() {
    let world = World::new().await;
    let to = world.login("ana", "verifier").await;
    let code = code_in(world.callback(&to).await).await;
    assert_eq!(world.callback(&to).await.status(), StatusCode::BAD_REQUEST);
    assert_eq!(world.session(&code, "wrong").await.status(), StatusCode::BAD_REQUEST);
    assert_eq!(world.session(&code, "verifier").await.status(), StatusCode::BAD_REQUEST);
}

#[tokio::test]
async fn bad_logins_are_refused() {
    let world = World::new().await;
    let status = async |path: &str| world.at(Method::GET, path).send().await.unwrap().status();
    assert_eq!(status("/login/google?challenge=short").await, StatusCode::BAD_REQUEST);
    assert_eq!(status("/callback/google").await, StatusCode::BAD_REQUEST);
    assert_eq!(status("/account").await, StatusCode::UNAUTHORIZED);
    let wrong = world.at(Method::GET, "/account").bearer_auth("wrong").send().await.unwrap();
    assert_eq!(wrong.status(), StatusCode::UNAUTHORIZED);
}

#[tokio::test]
async fn one_address_gets_sixty_guest_requests_in_a_minute() {
    let world = World::new().await;
    let from = async |address: &str| {
        let request = world.at(Method::GET, "/callback/google").header("x-real-ip", address);
        request.send().await.unwrap().status()
    };
    for _ in 0..60 {
        assert_eq!(from("10.0.0.1").await, StatusCode::BAD_REQUEST);
    }
    assert_eq!(from("10.0.0.1").await, StatusCode::TOO_MANY_REQUESTS);
    assert_eq!(from("10.0.0.2").await, StatusCode::BAD_REQUEST);
}

#[tokio::test]
async fn only_an_approved_mac_reads_and_approves() {
    let world = World::new().await;
    let one = world.first("ana").await;
    let two = world.mac("google", "ana").await;
    assert_eq!(two.offer("public two").await, StatusCode::NO_CONTENT);
    for (method, path) in [
        (Method::GET, "/changes".to_string()),
        (Method::GET, format!("/objects/{A}")),
        (Method::DELETE, format!("/objects/{A}")),
        (Method::DELETE, format!("/devices/{}", one.id)),
    ] {
        assert_eq!(two.status(method, &path).await, StatusCode::FORBIDDEN, "{path}");
    }
    assert_eq!(two.put(A, b"x").await, StatusCode::FORBIDDEN);
    assert_eq!(two.approve(&two.id, json!({ "sealed_key": "mine" })).await, StatusCode::FORBIDDEN);

    assert_eq!(one.approve(&two.id, json!({ "sealed_key": "for two" })).await, StatusCode::NO_CONTENT);
    assert_eq!(two.status(Method::GET, "/changes").await, StatusCode::OK);
    let seen = |list: Value, id: &str| list.as_array().unwrap().iter().find(|d| d["id"] == id).unwrap().clone();
    assert_eq!(seen(two.json("/devices").await, &two.id)["sealed_key"], "for two");
    assert_eq!(seen(one.json("/devices").await, &two.id)["sealed_key"], Value::Null);
    // A new public key needs a new approval.
    assert_eq!(two.offer("public three").await, StatusCode::NO_CONTENT);
    assert_eq!(two.status(Method::GET, "/changes").await, StatusCode::FORBIDDEN);
}

#[tokio::test]
async fn a_code_needs_a_commitment_then_a_nonce_then_the_secret() {
    let world = World::new().await;
    let (one, two) = (world.first("ana").await, world.mac("google", "ana").await);
    let start = json!({ "commitment": "c" });
    let nonce = json!({ "commitment": "c", "nonce": "n" });
    let reveal = json!({ "commitment": "c", "reveal": "r" });
    assert_eq!(one.pair(&two.id, start.clone()).await, StatusCode::NOT_FOUND, "the new Mac has no key yet");
    two.offer("public two").await;
    assert_eq!(two.pair(&two.id, start.clone()).await, StatusCode::FORBIDDEN);
    assert_eq!(one.pair(&two.id, start.clone()).await, StatusCode::NO_CONTENT);
    assert_eq!(one.pair(&two.id, reveal.clone()).await, StatusCode::NOT_FOUND, "the nonce comes first");
    assert_eq!(one.pair(&two.id, nonce.clone()).await, StatusCode::FORBIDDEN);
    assert_eq!(two.pair(&two.id, json!({ "commitment": "old", "nonce": "n" })).await, StatusCode::NOT_FOUND);
    assert_eq!(two.pair(&two.id, nonce.clone()).await, StatusCode::NO_CONTENT);
    assert_eq!(two.pair(&two.id, nonce).await, StatusCode::NOT_FOUND, "a nonce does not change");
    assert_eq!(two.pair(&two.id, reveal.clone()).await, StatusCode::FORBIDDEN);
    assert_eq!(one.pair(&two.id, reveal.clone()).await, StatusCode::NO_CONTENT);
    assert_eq!(one.pair(&two.id, reveal).await, StatusCode::NOT_FOUND, "a secret does not change");
    let seen = two.json("/devices").await.as_array().unwrap().iter().find(|d| d["id"] == two.id).unwrap().clone();
    assert_eq!((&seen["commitment"], &seen["nonce"], &seen["reveal"]), (&json!("c"), &json!("n"), &json!("r")));
    assert_eq!(one.pair(&two.id, json!({ "commitment": "d" })).await, StatusCode::NO_CONTENT);
    assert_eq!(world.first("bo").await.pair(&two.id, start).await, StatusCode::NOT_FOUND);
    two.offer("public three").await;
    let list = two.json("/devices").await;
    assert!(list.as_array().unwrap().iter().all(|d| d["commitment"].is_null() && d["nonce"].is_null()));
}

#[tokio::test]
async fn the_recovery_phrase_approves_a_mac_when_no_other_is_left() {
    let world = World::new().await;
    let one = world.first("ana").await;
    assert_eq!(one.status(Method::GET, "/recovery").await, StatusCode::NOT_FOUND);
    let body = json!({ "sealed": "sealed by the phrase", "proof": "right" });
    let saved = one.at(Method::PUT, "/recovery").json(&body).send().await.unwrap();
    assert_eq!(saved.status(), StatusCode::NO_CONTENT);
    assert_eq!(one.status(Method::DELETE, "/sessions/current").await, StatusCode::NO_CONTENT);
    assert_eq!(one.status(Method::GET, "/account").await, StatusCode::UNAUTHORIZED);

    let two = world.mac("google", "ana").await;
    two.offer("public two").await;
    assert_eq!(two.json("/recovery").await["sealed"], "sealed by the phrase");
    assert_eq!(two.approve(&two.id, json!({ "sealed_key": "k" })).await, StatusCode::FORBIDDEN);
    assert_eq!(two.approve(&two.id, json!({ "sealed_key": "k", "proof": "wrong" })).await, StatusCode::FORBIDDEN);
    assert_eq!(two.approve(&two.id, json!({ "sealed_key": "k", "proof": "right" })).await, StatusCode::NO_CONTENT);
}

#[tokio::test]
async fn objects_change_in_order_and_deletions_sync() {
    for remote in [false, true] {
        objects(World::start(remote).await).await;
    }
}

async fn objects(world: World) {
    let mac = world.first("ana").await;
    assert_eq!(mac.put(A, b"one").await, StatusCode::OK);
    assert_eq!(mac.put(B, b"second").await, StatusCode::OK);
    assert_eq!(mac.put(A, b"newer").await, StatusCode::OK);
    let body = mac.at(Method::GET, &format!("/objects/{A}")).send().await.unwrap().bytes().await.unwrap();
    assert_eq!(&body[..], b"newer");
    assert_eq!(mac.json("/account").await["used"], 11);
    let after = mac.json("/changes?after=2").await;
    assert_eq!(after, json!([{ "id": A, "seq": 3, "size": 5, "deleted": false }]));

    let path = format!("/objects/{A}");
    assert_eq!(mac.status(Method::DELETE, &path).await, StatusCode::NO_CONTENT);
    assert_eq!(mac.status(Method::DELETE, &path).await, StatusCode::NOT_FOUND);
    assert_eq!(mac.status(Method::GET, &path).await, StatusCode::NOT_FOUND);
    assert_eq!(mac.json("/changes?after=3").await, json!([{ "id": A, "seq": 4, "size": 0, "deleted": true }]));
    assert_eq!(mac.put("not-an-id", b"x").await, StatusCode::BAD_REQUEST);
    assert_eq!(mac.put(A, b"").await, StatusCode::BAD_REQUEST);
}

#[tokio::test]
async fn a_new_key_ends_all_that_the_old_one_opens() {
    let world = World::start(true).await;
    let (one, two, three) =
        (world.first("ana").await, world.mac("google", "ana").await, world.mac("google", "ana").await);
    for mac in [&two, &three] {
        mac.offer("public").await;
        assert_eq!(one.approve(&mac.id, json!({ "sealed_key": "k" })).await, StatusCode::NO_CONTENT);
    }
    one.put(A, b"old").await;
    let recovery = json!({ "sealed": "s", "proof": "p" });
    one.at(Method::PUT, "/recovery").json(&recovery).send().await.unwrap();
    let replace = async |mac: &Mac<'_>, id: &str| {
        mac.at(Method::PUT, "/account/key").json(&json!({ "remove": id })).send().await.unwrap().status()
    };
    assert_eq!(replace(&one, &one.id).await, StatusCode::BAD_REQUEST);
    for _ in 0..2 {
        assert_eq!(replace(&one, &two.id).await, StatusCode::NO_CONTENT, "a second call does no harm");
    }
    assert_eq!(two.status(Method::GET, "/account").await, StatusCode::UNAUTHORIZED);
    assert_eq!(three.status(Method::GET, "/changes").await, StatusCode::FORBIDDEN);
    assert_eq!(replace(&three, &one.id).await, StatusCode::FORBIDDEN);
    assert_eq!(three.approve(&three.id, json!({ "sealed_key": "k", "proof": "p" })).await, StatusCode::FORBIDDEN);
    assert_eq!(one.status(Method::GET, "/recovery").await, StatusCode::NOT_FOUND);
    assert_eq!(one.json("/changes").await, json!([]));
    sweep(&world).await;
    assert!(world.bucket.lock().unwrap().is_empty());
    assert_eq!(one.put(A, b"new").await, StatusCode::OK);
    assert_eq!(one.json("/changes?after=1").await[0]["seq"], 2, "the numbers go on");
    assert_eq!(world.first("bo").await.json("/changes").await, json!([]));
}

#[tokio::test]
async fn a_backup_holds_the_accounts() {
    let world = World::start(true).await;
    world.first("ana").await;
    world.app.backup().await.unwrap();
    world.app.backup().await.unwrap();
    let copies: Vec<_> = world.bucket.lock().unwrap().iter().map(|(k, v)| (k.clone(), v.clone())).collect();
    assert_eq!(copies.len(), 1, "one file for each day");
    assert!(copies[0].0.starts_with("/items/backup-"));
    let folder = TempDir::new().unwrap();
    std::fs::write(folder.path().join("relay.db"), &copies[0].1).unwrap();
    let count = "SELECT COUNT(*) FROM device WHERE sealed_key IS NOT NULL";
    let db = requeue_relay::Db::open(folder.path()).unwrap();
    assert_eq!(db.run(move |db| Ok(db.query_row(count, [], |r| r.get::<_, i64>(0))?)).await.unwrap(), 1);
}

/// Makes all garbage old enough, then deletes it.
async fn sweep(world: &World) {
    world.app.db.run(|db| Ok(db.execute("UPDATE garbage SET after = 0", [])?)).await.unwrap();
    world.app.sweep().await.unwrap();
}

#[tokio::test]
async fn unused_content_leaves_the_storage() {
    let world = World::start(true).await;
    let mac = world.first("ana").await;
    let bodies = || world.bucket.lock().unwrap().values().map(|b| b.to_vec()).collect::<Vec<_>>();
    mac.put(A, b"old").await;
    mac.put(A, b"new").await;
    world.app.sweep().await.unwrap();
    assert_eq!(bodies().len(), 2, "a read of the old content can still finish");
    sweep(&world).await;
    assert_eq!(bodies(), [b"new"]);
    assert!(world.bucket.lock().unwrap().keys().all(|k| k.starts_with("/items/")));

    mac.put(B, b"second").await;
    mac.status(Method::DELETE, &format!("/objects/{A}")).await;
    sweep(&world).await;
    assert_eq!(bodies(), [b"second"]);
    mac.status(Method::DELETE, "/account").await;
    sweep(&world).await;
    assert!(bodies().is_empty());
}

#[tokio::test]
async fn a_folder_also_loses_unused_content() {
    let world = World::new().await;
    let mac = world.first("ana").await;
    mac.put(A, b"old").await;
    mac.status(Method::DELETE, &format!("/objects/{A}")).await;
    let count = || std::fs::read_dir(world.folder.path().join("blobs")).unwrap().count();
    assert_eq!(count(), 1);
    sweep(&world).await;
    assert_eq!(count(), 0);
}

#[tokio::test]
async fn lost_content_is_an_error_and_not_a_deletion() {
    let world = World::start(true).await;
    let mac = world.first("ana").await;
    mac.put(A, b"one").await;
    world.bucket.lock().unwrap().clear();
    assert_eq!(mac.status(Method::GET, &format!("/objects/{A}")).await, StatusCode::INTERNAL_SERVER_ERROR);
}

#[tokio::test]
async fn accounts_cannot_reach_each_other() {
    let world = World::new().await;
    let (ana, bo) = (world.first("ana").await, world.first("bo").await);
    ana.put(A, b"private").await;
    assert_eq!(bo.status(Method::GET, &format!("/objects/{A}")).await, StatusCode::NOT_FOUND);
    assert_eq!(bo.status(Method::DELETE, &format!("/objects/{A}")).await, StatusCode::NOT_FOUND);
    assert_eq!(bo.status(Method::DELETE, &format!("/devices/{}", ana.id)).await, StatusCode::NOT_FOUND);
    assert_eq!(bo.approve(&ana.id, json!({ "sealed_key": "bad" })).await, StatusCode::NOT_FOUND);
    assert_eq!(bo.json("/changes").await, json!([]));
    assert_eq!(bo.put(A, b"mine").await, StatusCode::OK);

    assert_eq!(bo.status(Method::DELETE, "/account").await, StatusCode::NO_CONTENT);
    assert_eq!(bo.status(Method::GET, "/account").await, StatusCode::UNAUTHORIZED);
    let kept = ana.at(Method::GET, &format!("/objects/{A}")).send().await.unwrap().text().await.unwrap();
    assert_eq!(kept, "private");
}

#[tokio::test]
async fn an_account_has_ten_macs_at_most() {
    let world = World::new().await;
    for _ in 0..10 {
        world.mac("google", "ana").await;
    }
    let to = world.login("ana", "verifier").await;
    let code = code_in(world.callback(&to).await).await;
    assert_eq!(world.session(&code, "verifier").await.status(), StatusCode::INSUFFICIENT_STORAGE);
}

#[tokio::test]
async fn events_reach_only_the_account_and_end_at_the_sign_out() {
    let world = World::new().await;
    let (ana, bo) = (world.first("ana").await, world.first("bo").await);
    let mut stream = ana.at(Method::GET, "/events").send().await.unwrap().bytes_stream();
    let wait = Duration::from_secs(5);
    let hello = tokio::time::timeout(wait, stream.next()).await.unwrap().unwrap().unwrap();
    assert_eq!(&hello[..], b": ready\n\n", "the stream starts at once");
    bo.put(B, b"other").await;
    ana.put(A, b"mine").await;
    let news = tokio::time::timeout(wait, stream.next()).await.unwrap().unwrap().unwrap();
    assert_eq!(&news[..], b"data: 1\n\n");
    ana.status(Method::DELETE, "/sessions/current").await;
    assert!(tokio::time::timeout(wait, stream.next()).await.unwrap().is_none());
}

#[tokio::test]
async fn health_shows_the_providers() {
    let world = World::new().await;
    let health: Value = world.at(Method::GET, "/health").send().await.unwrap().json().await.unwrap();
    assert_eq!((health["status"].clone(), health["google"].clone()), (json!("ok"), json!(true)));
    assert_eq!(health["storage"], "folder");
}
