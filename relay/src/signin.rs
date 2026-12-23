//! Sign-in with Google and Apple.
//!
//! For Google, the app opens `/login/google` with the hash of a secret. Google sends the browser back
//! here, and the browser takes a one-time code to the app. Only the app has the secret that turns
//! the code into a session. For Apple, macOS gives the app a token, and the app sends it here.

use axum::{
    Json, Router,
    extract::{Query, State},
    http::{StatusCode, header},
    response::{Html, IntoResponse, Redirect, Response},
    routing::{get, post},
};
use base64::{Engine, engine::general_purpose::URL_SAFE_NO_PAD};
use jsonwebtoken::{Algorithm, DecodingKey, EncodingKey, Header, Validation, jwk::JwkSet};
use rusqlite::{Connection, OptionalExtension, params};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use url::Url;
use uuid::Uuid;

use crate::{
    DEVICE_LIMIT, Error, Result, Shared,
    db::{hash, now, secret},
};

const PENDING_SECONDS: i64 = 600;
const CODE_SECONDS: i64 = 120;

/// Who signs the identity tokens, and for which client.
#[derive(Clone)]
pub struct Issuer {
    pub name: &'static str,
    pub issuer: String,
    pub keys: String,
    pub client: String,
}

#[derive(Clone)]
pub struct AppleKey {
    pub team: String,
    pub id: String,
    pub pem: String,
}

#[derive(Clone)]
pub struct Apple {
    pub issuer: Issuer,
    pub token: String,
    pub revoke: String,
    /// Without the key, people can sign in, but a deleted account stays in their Apple settings.
    pub key: Option<AppleKey>,
}

impl Apple {
    /// The app asks macOS for the token, so the client is the bundle ID.
    pub fn new(client: String, key: Option<AppleKey>) -> Self {
        Apple {
            issuer: Issuer {
                name: "apple",
                issuer: "https://appleid.apple.com".into(),
                keys: "https://appleid.apple.com/auth/keys".into(),
                client,
            },
            token: "https://appleid.apple.com/auth/token".into(),
            revoke: "https://appleid.apple.com/auth/revoke".into(),
            key,
        }
    }

    /// Apple wants a short token, signed with the key of the developer team.
    fn secret(&self, key: &AppleKey) -> Result<String> {
        let mut header = Header::new(Algorithm::ES256);
        header.kid = Some(key.id.clone());
        let claims = serde_json::json!({
            "iss": key.team, "iat": now(), "exp": now() + 300, "aud": self.issuer.issuer, "sub": self.issuer.client,
        });
        Ok(jsonwebtoken::encode(&header, &claims, &EncodingKey::from_ec_pem(key.pem.as_bytes())?)?)
    }

    async fn ask(&self, app: &Shared, key: &AppleKey, url: &str, form: &[(&str, &str)]) -> Result<reqwest::Response> {
        let secret = self.secret(key)?;
        let form = [form, &[("client_id", &self.issuer.client), ("client_secret", &secret)]].concat();
        Ok(app.http.post(url).form(&form).send().await?.error_for_status()?)
    }

    /// Turns the one-time code of a sign-in into the token that `revoke` needs later.
    async fn refresh(&self, app: &Shared, key: &AppleKey, code: &str) -> Result<String> {
        #[derive(Deserialize)]
        struct Tokens {
            refresh_token: String,
        }
        let form = [("grant_type", "authorization_code"), ("code", code)];
        let tokens: Tokens = self.ask(app, key, &self.token, &form).await?.json().await?;
        Ok(tokens.refresh_token)
    }

    /// Takes Requeue out of the Apple Account of a person who deletes the account here.
    pub async fn revoke(&self, app: &Shared, token: &str) -> Result<()> {
        let key = self.key.as_ref().ok_or(Error::NotFound)?;
        self.ask(app, key, &self.revoke, &[("token", token), ("token_type_hint", "refresh_token")]).await?;
        Ok(())
    }
}

#[derive(Clone)]
pub struct Google {
    pub issuer: Issuer,
    pub authorize: String,
    pub token: String,
    pub secret: String,
}

impl Google {
    pub fn new(client: String, secret: String) -> Self {
        Google {
            issuer: Issuer {
                name: "google",
                issuer: "https://accounts.google.com".into(),
                keys: "https://www.googleapis.com/oauth2/v3/certs".into(),
                client,
            },
            authorize: "https://accounts.google.com/o/oauth2/v2/auth".into(),
            token: "https://oauth2.googleapis.com/token".into(),
            secret,
        }
    }
}

#[derive(Deserialize)]
struct Claims {
    sub: String,
    nonce: Option<String>,
    email: Option<String>,
}

pub fn routes() -> Router<Shared> {
    Router::new()
        .route("/login/google", get(login))
        .route("/callback/google", get(callback))
        .route("/sessions", post(session))
        .route("/sessions/apple", post(apple_session))
}

fn challenge_of(verifier: &str) -> String {
    URL_SAFE_NO_PAD.encode(Sha256::digest(verifier))
}

#[derive(Deserialize)]
struct Login {
    challenge: String,
}

async fn login(State(app): State<Shared>, Query(q): Query<Login>) -> Result<Response> {
    let Some(google) = &app.google else {
        return Ok(page(StatusCode::SERVICE_UNAVAILABLE, "This sign-in is not ready yet", "Try again later.", None));
    };
    if URL_SAFE_NO_PAD.decode(&q.challenge).map(|b| b.len()) != Ok(32) {
        return Err(Error::Bad("the challenge is not valid"));
    }
    let (state, nonce, verifier) = (secret(), secret(), secret());
    let mut to = Url::parse(&google.authorize)?;
    to.query_pairs_mut()
        .append_pair("client_id", &google.issuer.client)
        .append_pair("redirect_uri", &format!("{}/callback/google", app.url))
        .append_pair("response_type", "code")
        .append_pair("scope", "openid email")
        .append_pair("state", &state)
        .append_pair("nonce", &nonce)
        .append_pair("code_challenge", &challenge_of(&verifier))
        .append_pair("code_challenge_method", "S256")
        .append_pair("prompt", "select_account");
    app.db
        .run(move |db| {
            db.execute("DELETE FROM pending WHERE expires < ?", [now()])?;
            db.execute("DELETE FROM code WHERE expires < ?", [now()])?;
            db.execute(
                "INSERT INTO pending VALUES (?, ?, ?, ?, ?, ?)",
                params![hash(&state), "google", q.challenge, nonce, verifier, now() + PENDING_SECONDS],
            )?;
            Ok(())
        })
        .await?;
    Ok(Redirect::to(to.as_str()).into_response())
}

#[derive(Deserialize)]
struct Callback {
    state: Option<String>,
    code: Option<String>,
}

async fn callback(State(app): State<Shared>, Query(q): Query<Callback>) -> Response {
    match finish(&app, q).await {
        Ok(code) => page(
            StatusCode::OK,
            "You're signed in",
            "Go back to Requeue. You can close this page.",
            Some(&format!("requeue://login?code={code}")),
        ),
        Err(e) => {
            if let Error::Internal(cause) = &e {
                eprintln!("a sign-in failed: {cause}");
            }
            let text = "Go back to Requeue and try again.";
            page(StatusCode::BAD_REQUEST, "The sign-in did not finish", text, Some("requeue://login"))
        }
    }
}

async fn finish(app: &Shared, q: Callback) -> Result<String> {
    let google = app.google.as_ref().ok_or(Error::NotFound)?;
    let state = hash(&q.state.ok_or(Error::Bad("no state"))?);
    // The state works once, also when the rest of the sign-in fails.
    let (challenge, nonce, verifier): (String, String, String) = app
        .db
        .run(move |db| {
            Ok(db
                .query_row(
                    "DELETE FROM pending WHERE state = ? AND expires > ? RETURNING challenge, nonce, verifier",
                    params![state, now()],
                    |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
                )
                .optional()?)
        })
        .await?
        .ok_or(Error::Bad("the sign-in is too old"))?;
    let code = q.code.ok_or(Error::Bad("the person cancelled"))?;
    let claims = check(app, &google.issuer, &exchange(app, google, &code, &verifier).await?, &nonce).await?;

    let once = secret();
    let hashed = hash(&once);
    app.db
        .run(move |db| {
            let account = account_of(db, "google", claims)?;
            db.execute(
                "INSERT INTO code VALUES (?, ?, ?, ?)",
                params![hashed, account, challenge, now() + CODE_SECONDS],
            )?;
            Ok(())
        })
        .await?;
    Ok(once)
}

/// Finds the account of a person, or makes one.
fn account_of(db: &Connection, provider: &str, claims: Claims) -> Result<String> {
    let sql = "SELECT account FROM identity WHERE provider = ? AND subject = ?";
    let found: Option<String> = db.query_row(sql, [provider, &claims.sub], |r| r.get(0)).optional()?;
    let email = claims.email.unwrap_or_default();
    if let Some(id) = found {
        if !email.is_empty() {
            db.execute("UPDATE account SET email = ? WHERE id = ?", params![email, id])?;
        }
        return Ok(id);
    }
    let id = Uuid::new_v4().to_string();
    db.execute("INSERT INTO account (id, email, created) VALUES (?, ?, ?)", params![id, email, now()])?;
    let sql = "INSERT INTO identity (provider, subject, account) VALUES (?, ?, ?)";
    db.execute(sql, params![provider, claims.sub, id])?;
    Ok(id)
}

/// Turns the code of Google into an identity token.
async fn exchange(app: &Shared, google: &Google, code: &str, verifier: &str) -> Result<String> {
    #[derive(Deserialize)]
    struct Tokens {
        id_token: String,
    }
    let redirect = format!("{}/callback/google", app.url);
    let form = [
        ("grant_type", "authorization_code"),
        ("code", code),
        ("redirect_uri", &redirect),
        ("client_id", &google.issuer.client),
        ("client_secret", &google.secret),
        ("code_verifier", verifier),
    ];
    let tokens: Tokens = app.http.post(&google.token).form(&form).send().await?.error_for_status()?.json().await?;
    Ok(tokens.id_token)
}

/// Checks an identity token with the keys of its issuer.
async fn check(app: &Shared, issuer: &Issuer, token: &str, nonce: &str) -> Result<Claims> {
    let wrong = |_| Error::Bad("the token is not valid");
    let kid = jsonwebtoken::decode_header(token).map_err(wrong)?.kid.ok_or(Error::Bad("the token has no key id"))?;
    let keys: JwkSet = app.http.get(&issuer.keys).send().await?.error_for_status()?.json().await?;
    let key = DecodingKey::from_jwk(keys.find(&kid).ok_or(Error::Bad("the key is not known"))?)?;
    let mut rules = Validation::new(Algorithm::RS256);
    rules.set_audience(&[&issuer.client]);
    rules.set_issuer(&[&issuer.issuer]);
    rules.set_required_spec_claims(&["exp", "aud", "iss", "sub"]);
    let claims = jsonwebtoken::decode::<Claims>(token, &key, &rules).map_err(wrong)?.claims;
    if claims.nonce.as_deref() != Some(nonce) {
        return Err(Error::Bad("the nonce is wrong"));
    }
    Ok(claims)
}

#[derive(Deserialize)]
struct NewSession {
    code: String,
    verifier: String,
    device: String,
}

#[derive(Serialize)]
struct Session {
    token: String,
    device: String,
    email: String,
}

async fn session(State(app): State<Shared>, Json(new): Json<NewSession>) -> Result<Json<Session>> {
    let code = hash(&new.code);
    // A wrong verifier also uses the code up, so this commits before the check.
    let found: Option<(String, String)> = app
        .db
        .run(move |db| {
            Ok(db
                .query_row(
                    "DELETE FROM code WHERE hash = ? AND expires > ? RETURNING account, challenge",
                    params![code, now()],
                    |r| Ok((r.get(0)?, r.get(1)?)),
                )
                .optional()?)
        })
        .await?;
    let (account, challenge) = found.ok_or(Error::Bad("the code is not valid"))?;
    if challenge != challenge_of(&new.verifier) {
        return Err(Error::Bad("the code is not valid"));
    }
    Ok(Json(app.db.run(move |db| add_device(db, &account, &new.device)).await?))
}

#[derive(Deserialize)]
struct AppleSession {
    token: String,
    /// The token holds only the hash, so a stolen token is useless without this.
    nonce: String,
    code: Option<String>,
    device: String,
}

async fn apple_session(State(app): State<Shared>, Json(new): Json<AppleSession>) -> Result<Json<Session>> {
    let claims = check(&app, &app.apple.issuer, &new.token, &hash(&new.nonce)).await?;
    let mut refresh = None;
    if let (Some(key), Some(code)) = (&app.apple.key, &new.code) {
        match app.apple.refresh(&app, key, code).await {
            Ok(token) => refresh = Some(token),
            Err(e) => eprintln!("apple gave no token to revoke: {e:?}"),
        }
    }
    let work = move |db: &Connection| {
        let account = account_of(db, "apple", claims)?;
        if refresh.is_some() {
            db.execute("UPDATE identity SET refresh = ? WHERE account = ?", params![refresh, account])?;
        }
        add_device(db, &account, &new.device)
    };
    Ok(Json(app.db.run(work).await?))
}

fn add_device(db: &Connection, account: &str, name: &str) -> Result<Session> {
    let count: i64 = db.query_row("SELECT COUNT(*) FROM device WHERE account = ?", [account], |r| r.get(0))?;
    if count >= DEVICE_LIMIT {
        return Err(Error::Full("this account has too many Macs"));
    }
    let name: String = name.chars().filter(|c| !c.is_control()).take(80).collect();
    let (token, device) = (secret(), Uuid::new_v4().to_string());
    db.execute(
        "INSERT INTO device (id, account, name, token, created) VALUES (?, ?, ?, ?, ?)",
        params![device, account, name, hash(&token), now()],
    )?;
    let email = db.query_row("SELECT email FROM account WHERE id = ?", [account], |r| r.get(0))?;
    Ok(Session { token, device, email })
}

/// The page that the browser shows at the end. All values are fixed text or hexadecimal.
fn page(status: StatusCode, title: &str, text: &str, link: Option<&str>) -> Response {
    let (refresh, button) = link.map_or_else(Default::default, |to| {
        (format!(r#"<meta http-equiv="refresh" content="0;url={to}">"#), format!(r#"<a href="{to}">Open Requeue</a>"#))
    });
    let body = include_str!("page.html")
        .replace("{refresh}", &refresh)
        .replace("{title}", title)
        .replace("{text}", text)
        .replace("{button}", &button);
    let policy = "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'";
    (status, [(header::CONTENT_SECURITY_POLICY, policy)], Html(body)).into_response()
}
