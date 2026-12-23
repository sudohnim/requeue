//! Sign-in with Google and Apple.
//!
//! The app opens `/login/{provider}` with the hash of a secret. The provider sends the browser back
//! here, and the browser takes a one-time code to the app. Only the app has the secret that turns
//! the code into a session.

use axum::{
    Form, Json, Router,
    extract::{Path, Query, State},
    http::{StatusCode, header},
    response::{Html, IntoResponse, Redirect, Response},
    routing::{get, post},
};
use base64::{Engine, engine::general_purpose::URL_SAFE_NO_PAD};
use jsonwebtoken::{Algorithm, DecodingKey, EncodingKey, Header, Validation, jwk::JwkSet};
use rusqlite::{OptionalExtension, params};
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

#[derive(Clone)]
pub enum Secret {
    Text(String),
    /// Apple wants a short token, signed with the key of the developer team.
    Apple {
        team: String,
        key: String,
        pem: String,
    },
}

#[derive(Clone)]
pub struct Provider {
    pub name: &'static str,
    pub authorize: String,
    pub token: String,
    pub keys: String,
    pub issuer: String,
    pub client: String,
    pub secret: Secret,
}

impl Provider {
    pub fn google(client: String, secret: String) -> Self {
        Provider {
            name: "google",
            authorize: "https://accounts.google.com/o/oauth2/v2/auth".into(),
            token: "https://oauth2.googleapis.com/token".into(),
            keys: "https://www.googleapis.com/oauth2/v3/certs".into(),
            issuer: "https://accounts.google.com".into(),
            client,
            secret: Secret::Text(secret),
        }
    }

    pub fn apple(client: String, team: String, key: String, pem: String) -> Self {
        Provider {
            name: "apple",
            authorize: "https://appleid.apple.com/auth/authorize".into(),
            token: "https://appleid.apple.com/auth/token".into(),
            keys: "https://appleid.apple.com/auth/keys".into(),
            issuer: "https://appleid.apple.com".into(),
            client,
            secret: Secret::Apple { team, key, pem },
        }
    }

    fn client_secret(&self) -> Result<String> {
        #[derive(Serialize)]
        struct Claims<'a> {
            iss: &'a str,
            iat: i64,
            exp: i64,
            aud: &'a str,
            sub: &'a str,
        }
        match &self.secret {
            Secret::Text(text) => Ok(text.clone()),
            Secret::Apple { team, key, pem } => {
                let mut header = Header::new(Algorithm::ES256);
                header.kid = Some(key.clone());
                let claims = Claims { iss: team, iat: now(), exp: now() + 300, aud: &self.issuer, sub: &self.client };
                Ok(jsonwebtoken::encode(&header, &claims, &EncodingKey::from_ec_pem(pem.as_bytes())?)?)
            }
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
        .route("/login/{provider}", get(login))
        .route("/callback/{provider}", get(callback_query).post(callback_form))
        .route("/sessions", post(session))
}

fn provider<'a>(app: &'a Shared, name: &str) -> Option<&'a Provider> {
    match name {
        "google" => app.google.as_ref(),
        "apple" => app.apple.as_ref(),
        _ => None,
    }
}

fn challenge_of(verifier: &str) -> String {
    URL_SAFE_NO_PAD.encode(Sha256::digest(verifier))
}

#[derive(Deserialize)]
struct Login {
    challenge: String,
}

async fn login(State(app): State<Shared>, Path(name): Path<String>, Query(q): Query<Login>) -> Result<Response> {
    let Some(provider) = provider(&app, &name).cloned() else {
        return Ok(page(StatusCode::SERVICE_UNAVAILABLE, "This sign-in is not ready yet", "Try the other one.", None));
    };
    if URL_SAFE_NO_PAD.decode(&q.challenge).map(|b| b.len()) != Ok(32) {
        return Err(Error::Bad("the challenge is not valid"));
    }
    let (state, nonce, verifier) = (secret(), secret(), secret());
    let mut to = Url::parse(&provider.authorize)?;
    to.query_pairs_mut()
        .append_pair("client_id", &provider.client)
        .append_pair("redirect_uri", &format!("{}/callback/{}", app.url, provider.name))
        .append_pair("response_type", "code")
        .append_pair("scope", if provider.name == "apple" { "email" } else { "openid email" })
        .append_pair("state", &state)
        .append_pair("nonce", &nonce);
    if provider.name == "apple" {
        // Apple sends the email address only in a form.
        to.query_pairs_mut().append_pair("response_mode", "form_post");
    } else {
        to.query_pairs_mut()
            .append_pair("code_challenge", &challenge_of(&verifier))
            .append_pair("code_challenge_method", "S256")
            .append_pair("prompt", "select_account");
    }
    app.db
        .run(move |db| {
            db.execute("DELETE FROM pending WHERE expires < ?", [now()])?;
            db.execute("DELETE FROM code WHERE expires < ?", [now()])?;
            db.execute(
                "INSERT INTO pending VALUES (?, ?, ?, ?, ?, ?)",
                params![hash(&state), provider.name, q.challenge, nonce, verifier, now() + PENDING_SECONDS],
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

async fn callback_query(state: State<Shared>, name: Path<String>, Query(q): Query<Callback>) -> Response {
    callback(state, name, q).await
}

async fn callback_form(state: State<Shared>, name: Path<String>, Form(q): Form<Callback>) -> Response {
    callback(state, name, q).await
}

async fn callback(State(app): State<Shared>, Path(name): Path<String>, q: Callback) -> Response {
    match finish(&app, &name, q).await {
        Ok(code) => page(
            StatusCode::OK,
            "You're signed in",
            "Go back to Requeue. You can close this page.",
            Some(&format!("requeue://login?code={code}")),
        ),
        Err(e) => {
            if let Error::Internal(cause) = &e {
                eprintln!("sign-in with {name} failed: {cause}");
            }
            let text = "Go back to Requeue and try again.";
            page(StatusCode::BAD_REQUEST, "The sign-in did not finish", text, Some("requeue://login"))
        }
    }
}

async fn finish(app: &Shared, name: &str, q: Callback) -> Result<String> {
    let provider = provider(app, name).ok_or(Error::NotFound)?;
    let state = hash(&q.state.ok_or(Error::Bad("no state"))?);
    let name = provider.name;
    // The state works once, also when the rest of the sign-in fails.
    let (challenge, nonce, verifier): (String, String, String) = app
        .db
        .run(move |db| {
            Ok(db
                .query_row(
                    "DELETE FROM pending WHERE state = ? AND provider = ? AND expires > ?
                     RETURNING challenge, nonce, verifier",
                    params![state, name, now()],
                    |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
                )
                .optional()?)
        })
        .await?
        .ok_or(Error::Bad("the sign-in is too old"))?;
    let code = q.code.ok_or(Error::Bad("the person cancelled"))?;
    let claims = identify(app, provider, &code, &verifier).await?;
    if claims.nonce.as_deref() != Some(&nonce) {
        return Err(Error::Bad("the nonce is wrong"));
    }

    let once = secret();
    let hashed = hash(&once);
    app.db
        .run(move |db| {
            let found: Option<String> = db
                .query_row(
                    "SELECT account FROM identity WHERE provider = ? AND subject = ?",
                    params![name, claims.sub],
                    |r| r.get(0),
                )
                .optional()?;
            let email = claims.email.unwrap_or_default();
            let account = match found {
                Some(id) => {
                    if !email.is_empty() {
                        db.execute("UPDATE account SET email = ? WHERE id = ?", params![email, id])?;
                    }
                    id
                }
                None => {
                    let id = Uuid::new_v4().to_string();
                    db.execute("INSERT INTO account (id, email, created) VALUES (?, ?, ?)", params![id, email, now()])?;
                    db.execute("INSERT INTO identity VALUES (?, ?, ?)", params![name, claims.sub, id])?;
                    id
                }
            };
            db.execute(
                "INSERT INTO code VALUES (?, ?, ?, ?)",
                params![hashed, account, challenge, now() + CODE_SECONDS],
            )?;
            Ok(())
        })
        .await?;
    Ok(once)
}

/// Turns the code of the provider into an identity, and checks the signature with the provider's keys.
async fn identify(app: &Shared, provider: &Provider, code: &str, verifier: &str) -> Result<Claims> {
    #[derive(Deserialize)]
    struct Tokens {
        id_token: String,
    }
    let redirect = format!("{}/callback/{}", app.url, provider.name);
    let client_secret = provider.client_secret()?;
    let mut form = vec![
        ("grant_type", "authorization_code"),
        ("code", code),
        ("redirect_uri", &redirect),
        ("client_id", &provider.client),
        ("client_secret", &client_secret),
    ];
    if provider.name != "apple" {
        form.push(("code_verifier", verifier));
    }
    let tokens: Tokens = app.http.post(&provider.token).form(&form).send().await?.error_for_status()?.json().await?;
    let keys: JwkSet = app.http.get(&provider.keys).send().await?.error_for_status()?.json().await?;
    let kid = jsonwebtoken::decode_header(&tokens.id_token)?.kid.ok_or(Error::Bad("the token has no key id"))?;
    let key = DecodingKey::from_jwk(keys.find(&kid).ok_or(Error::Bad("the key is not known"))?)?;
    let mut rules = Validation::new(Algorithm::RS256);
    rules.set_audience(&[&provider.client]);
    rules.set_issuer(&[&provider.issuer]);
    rules.set_required_spec_claims(&["exp", "aud", "iss", "sub"]);
    Ok(jsonwebtoken::decode::<Claims>(&tokens.id_token, &key, &rules)?.claims)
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
    let token = secret();
    let hashed = hash(&token);
    let device = Uuid::new_v4().to_string();
    let id = device.clone();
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
    let name: String = new.device.chars().filter(|c| !c.is_control()).take(80).collect();
    let email = app
        .db
        .run(move |db| {
            let count: i64 = db.query_row("SELECT COUNT(*) FROM device WHERE account = ?", [&account], |r| r.get(0))?;
            if count >= DEVICE_LIMIT {
                return Err(Error::Full("this account has too many Macs"));
            }
            db.execute(
                "INSERT INTO device (id, account, name, token, created) VALUES (?, ?, ?, ?, ?)",
                params![id, account, name, hashed, now()],
            )?;
            Ok(db.query_row("SELECT email FROM account WHERE id = ?", [&account], |r| r.get(0))?)
        })
        .await?;
    Ok(Json(Session { token, device, email }))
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
