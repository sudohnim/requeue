//! What a signed-in Mac can do. An approved Mac holds the key of the account, sealed for it by
//! another Mac. Only approved Macs read or write objects.

use std::convert::Infallible;

use axum::{
    Json, Router,
    body::Bytes,
    extract::{DefaultBodyLimit, FromRequestParts, Path, Query, State},
    http::{StatusCode, header, request::Parts},
    response::{IntoResponse, Response, Sse, sse::Event},
    routing::{delete, get, put},
};
use futures_util::{Stream, StreamExt, stream};
use rusqlite::{Connection, OptionalExtension, params};
use serde::{Deserialize, Serialize};
use tokio_stream::wrappers::BroadcastStream;

use crate::{
    ACCOUNT_LIMIT, Error, OBJECT_LIMIT, Result, Shared,
    db::{hash, now},
};

const UPLOAD_SECONDS: i64 = 3600;
const READ_SECONDS: i64 = 300;

pub fn routes() -> Router<Shared> {
    Router::new()
        .route("/health", get(health))
        .route("/account", get(account).delete(delete_account))
        .route("/account/key", put(replace_key))
        .route("/sessions/current", delete(sign_out))
        .route("/devices", get(devices))
        .route("/devices/current/public-key", put(set_public_key))
        .route("/devices/{id}", delete(delete_device))
        .route("/devices/{id}/key", put(approve))
        .route("/devices/{id}/pairing", put(pair))
        .route("/recovery", get(recovery).put(set_recovery))
        .route("/objects/{id}", get(object).put(put_object).delete(delete_object))
        .route("/changes", get(changes))
        .route("/events", get(events))
        .layer(DefaultBodyLimit::max(OBJECT_LIMIT))
}

/// The Mac that sends the request.
struct Device {
    id: String,
    account: String,
    approved: bool,
}

impl FromRequestParts<Shared> for Device {
    type Rejection = Error;

    async fn from_request_parts(parts: &mut Parts, app: &Shared) -> Result<Self> {
        let token = parts
            .headers
            .get(header::AUTHORIZATION)
            .and_then(|v| v.to_str().ok()?.strip_prefix("Bearer "))
            .map(hash)
            .ok_or(Error::NoSession)?;
        app.db
            .run(move |db| {
                db.query_row("SELECT id, account, sealed_key IS NOT NULL FROM device WHERE token = ?", [token], |r| {
                    Ok(Device { id: r.get(0)?, account: r.get(1)?, approved: r.get(2)? })
                })
                .optional()?
                .ok_or(Error::NoSession)
            })
            .await
    }
}

struct Approved(Device);

impl FromRequestParts<Shared> for Approved {
    type Rejection = Error;

    async fn from_request_parts(parts: &mut Parts, app: &Shared) -> Result<Self> {
        let device = Device::from_request_parts(parts, app).await?;
        if device.approved { Ok(Approved(device)) } else { Err(Error::NotApproved) }
    }
}

async fn health(State(app): State<Shared>) -> Result<Json<serde_json::Value>> {
    app.db.run(|db| Ok(db.query_row("SELECT 1", [], |_| Ok(()))?)).await?;
    Ok(Json(serde_json::json!({
        "status": "ok", "version": env!("CARGO_PKG_VERSION"),
        "storage": app.files.name(), "google": app.google.is_some(),
    })))
}

// Account and devices

#[derive(Serialize)]
struct Account {
    email: String,
    device: String,
    approved: bool,
    used: i64,
    limit: i64,
}

async fn account(State(app): State<Shared>, me: Device) -> Result<Json<Account>> {
    app.db
        .run(move |db| {
            let email = db.query_row("SELECT email FROM account WHERE id = ?", [&me.account], |r| r.get(0))?;
            let used = used(db, &me.account)?;
            Ok(Json(Account { email, device: me.id, approved: me.approved, used, limit: ACCOUNT_LIMIT }))
        })
        .await
}

async fn delete_account(State(app): State<Shared>, me: Device) -> Result<StatusCode> {
    let account = me.account.clone();
    let tokens: Vec<String> = app
        .db
        .run(move |db| {
            let mut found = db.prepare("SELECT refresh FROM identity WHERE account = ? AND refresh IS NOT NULL")?;
            let tokens = found.query_map([&account], |r| r.get(0))?.collect::<rusqlite::Result<_>>()?;
            discard_all(db, &account)?;
            db.execute("DELETE FROM account WHERE id = ?", [account])?;
            Ok(tokens)
        })
        .await?;
    tell(&app, me.account, 0);
    for token in tokens {
        if let Err(e) = app.apple.revoke(&app, &token).await {
            eprintln!("apple did not revoke a token: {e:?}");
        }
    }
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Deserialize)]
struct NewKey {
    remove: String,
}

/// Removes a Mac, and all that its key can open. The other Macs need a new approval.
/// A second call does no harm, so a Mac that lost the answer can ask again.
async fn replace_key(State(app): State<Shared>, Approved(me): Approved, Json(new): Json<NewKey>) -> Result<StatusCode> {
    if new.remove == me.id {
        return Err(Error::Bad("a Mac cannot remove itself"));
    }
    let account = me.account.clone();
    app.db
        .run(move |db| {
            discard_all(db, &me.account)?;
            db.execute("DELETE FROM object WHERE account = ?", [&me.account])?;
            db.execute("DELETE FROM device WHERE id = ? AND account = ?", [&new.remove, &me.account])?;
            db.execute(
                "UPDATE device SET sealed_key = NULL, commitment = NULL, nonce = NULL, reveal = NULL
                 WHERE account = ? AND id <> ?",
                [&me.account, &me.id],
            )?;
            Ok(db.execute("UPDATE account SET recovery = NULL, proof = NULL WHERE id = ?", [&me.account])?)
        })
        .await?;
    tell(&app, account, 0);
    Ok(StatusCode::NO_CONTENT)
}

async fn sign_out(app: State<Shared>, me: Device) -> Result<StatusCode> {
    let id = me.id.clone();
    delete_device(app, me, Path(id)).await
}

#[derive(Serialize)]
struct Listed {
    id: String,
    name: String,
    public_key: Option<String>,
    approved: bool,
    created: i64,
    commitment: Option<String>,
    nonce: Option<String>,
    reveal: Option<String>,
    /// Only the Mac itself gets its sealed key.
    sealed_key: Option<String>,
}

async fn devices(State(app): State<Shared>, me: Device) -> Result<Json<Vec<Listed>>> {
    app.db
        .run(move |db| {
            let mut statement = db.prepare(
                "SELECT id, name, public_key, sealed_key, created, commitment, nonce, reveal
                 FROM device WHERE account = ? ORDER BY created, id",
            )?;
            let rows = statement.query_map([&me.account], |r| {
                let (id, sealed): (String, Option<String>) = (r.get(0)?, r.get(3)?);
                Ok(Listed {
                    name: r.get(1)?,
                    public_key: r.get(2)?,
                    approved: sealed.is_some(),
                    created: r.get(4)?,
                    commitment: r.get(5)?,
                    nonce: r.get(6)?,
                    reveal: r.get(7)?,
                    sealed_key: sealed.filter(|_| id == me.id),
                    id,
                })
            })?;
            Ok(Json(rows.collect::<rusqlite::Result<_>>()?))
        })
        .await
}

#[derive(Deserialize)]
struct PublicKey {
    public_key: String,
}

async fn set_public_key(State(app): State<Shared>, me: Device, Json(new): Json<PublicKey>) -> Result<StatusCode> {
    small(&new.public_key)?;
    let account = me.account.clone();
    app.db
        .run(move |db| {
            // A new public key makes the old sealed key useless.
            let sql =
                "UPDATE device SET public_key = ?, sealed_key = NULL, commitment = NULL, nonce = NULL, reveal = NULL
                       WHERE id = ?";
            Ok(db.execute(sql, params![new.public_key, me.id])?)
        })
        .await?;
    tell(&app, account, 0);
    Ok(StatusCode::NO_CONTENT)
}

async fn delete_device(State(app): State<Shared>, me: Device, Path(id): Path<String>) -> Result<StatusCode> {
    if id != me.id && !me.approved {
        return Err(Error::NotApproved);
    }
    let account = me.account.clone();
    let count = app
        .db
        .run(move |db| Ok(db.execute("DELETE FROM device WHERE id = ? AND account = ?", [id, me.account])?))
        .await?;
    tell(&app, account, 0);
    if count == 0 { Err(Error::NotFound) } else { Ok(StatusCode::NO_CONTENT) }
}

#[derive(Deserialize)]
struct SealedKey {
    sealed_key: String,
    /// Shows that this Mac opened the recovery key.
    proof: Option<String>,
}

/// An approved Mac approves another one. A Mac approves itself only when it is the first one of
/// a new account, or when it has the recovery phrase.
async fn approve(
    State(app): State<Shared>,
    me: Device,
    Path(id): Path<String>,
    Json(new): Json<SealedKey>,
) -> Result<StatusCode> {
    small(&new.sealed_key)?;
    let account = me.account.clone();
    app.db
        .run(move |db| {
            if !me.approved {
                let first: bool = db.query_row(
                    "SELECT proof IS NULL AND NOT EXISTS (SELECT 1 FROM device WHERE account = ?1 AND sealed_key IS NOT NULL)
                     AND NOT EXISTS (SELECT 1 FROM object WHERE account = ?1) FROM account WHERE id = ?1",
                    [&me.account],
                    |r| r.get(0),
                )?;
                let proof: Option<String> =
                    db.query_row("SELECT proof FROM account WHERE id = ?", [&me.account], |r| r.get(0))?;
                let recovered = proof.is_some() && proof == new.proof.as_deref().map(hash);
                if id != me.id || !(first || recovered) {
                    return Err(Error::NotApproved);
                }
            }
            let sql = "UPDATE device SET sealed_key = ? WHERE id = ? AND account = ? AND public_key IS NOT NULL";
            match db.execute(sql, params![new.sealed_key, id, me.account])? {
                0 => Err(Error::NotFound),
                _ => Ok(()),
            }
        })
        .await?;
    tell(&app, account, 0);
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Deserialize)]
struct Pairing {
    commitment: String,
    nonce: Option<String>,
    reveal: Option<String>,
}

/// Two Macs agree on a code. An approved Mac commits to a secret, the new Mac answers with a nonce,
/// and only then the approved Mac shows the secret. So a relay that swaps a key cannot choose the code.
async fn pair(
    State(app): State<Shared>,
    me: Device,
    Path(id): Path<String>,
    Json(new): Json<Pairing>,
) -> Result<StatusCode> {
    small(&new.commitment)?;
    let (sql, value) = match (new.nonce, new.reveal) {
        (Some(nonce), None) if id == me.id => {
            ("UPDATE device SET nonce = ?1 WHERE id = ?2 AND account = ?3 AND commitment = ?4 AND nonce IS NULL", nonce)
        }
        (None, Some(reveal)) if me.approved => (
            "UPDATE device SET reveal = ?1 WHERE id = ?2 AND account = ?3 AND commitment = ?4
             AND nonce IS NOT NULL AND reveal IS NULL",
            reveal,
        ),
        (None, None) if me.approved => (
            "UPDATE device SET commitment = ?1, nonce = NULL, reveal = NULL
             WHERE id = ?2 AND account = ?3 AND ?4 = ?1 AND sealed_key IS NULL AND public_key IS NOT NULL",
            new.commitment.clone(),
        ),
        _ => return Err(Error::NotApproved),
    };
    small(&value)?;
    let account = me.account.clone();
    let count = app.db.run(move |db| Ok(db.execute(sql, params![value, id, me.account, new.commitment])?)).await?;
    tell(&app, account, 0);
    if count == 0 { Err(Error::NotFound) } else { Ok(StatusCode::NO_CONTENT) }
}

#[derive(Deserialize)]
struct NewRecovery {
    sealed: String,
    proof: String,
}

async fn set_recovery(
    State(app): State<Shared>,
    Approved(me): Approved,
    Json(new): Json<NewRecovery>,
) -> Result<StatusCode> {
    small(&new.sealed)?;
    small(&new.proof)?;
    app.db
        .run(move |db| {
            let sql = "UPDATE account SET recovery = ?, proof = ? WHERE id = ?";
            Ok(db.execute(sql, params![new.sealed, hash(&new.proof), me.account])?)
        })
        .await?;
    Ok(StatusCode::NO_CONTENT)
}

async fn recovery(State(app): State<Shared>, me: Device) -> Result<Json<serde_json::Value>> {
    let sealed: Option<String> = app
        .db
        .run(move |db| Ok(db.query_row("SELECT recovery FROM account WHERE id = ?", [me.account], |r| r.get(0))?))
        .await?;
    sealed.map(|s| Json(serde_json::json!({ "sealed": s }))).ok_or(Error::NotFound)
}

// Objects

fn used(db: &Connection, account: &str) -> Result<i64> {
    Ok(db.query_row("SELECT IFNULL(SUM(size), 0) FROM object WHERE account = ?", [account], |r| r.get(0))?)
}

/// Keys and proofs are short.
fn small(text: &str) -> Result<()> {
    if (1..=8192).contains(&text.len()) { Ok(()) } else { Err(Error::Bad("the value has a wrong length")) }
}

/// Every change gets the next number of the account, so a Mac asks only for what is new.
fn next(db: &Connection, account: &str) -> Result<i64> {
    Ok(db.query_row("UPDATE account SET seq = seq + 1 WHERE id = ? RETURNING seq", [account], |r| r.get(0))?)
}

fn tell(app: &Shared, account: String, seq: i64) {
    // This fails only when no stream is open.
    let _ = app.news.send((account, seq));
}

/// The content that an object no longer uses. A read that started before can still finish.
fn discard(db: &Connection, blob: Option<String>) -> Result<()> {
    if let Some(blob) = blob {
        db.execute("INSERT OR REPLACE INTO garbage VALUES (?, ?)", params![blob, now() + READ_SECONDS])?;
    }
    Ok(())
}

fn discard_all(db: &Connection, account: &str) -> Result<()> {
    let sql = "INSERT OR REPLACE INTO garbage SELECT blob, ? FROM object WHERE account = ? AND blob IS NOT NULL";
    db.execute(sql, params![now(), account])?;
    Ok(())
}

fn check_room(db: &Connection, account: &str, id: &str, size: i64) -> Result<Option<String>> {
    let sql = "SELECT size, blob FROM object WHERE account = ? AND id = ?";
    let old: Option<(i64, Option<String>)> =
        db.query_row(sql, [account, id], |r| Ok((r.get(0)?, r.get(1)?))).optional()?;
    let (freed, blob) = old.unwrap_or_default();
    if used(db, account)? - freed + size > ACCOUNT_LIMIT {
        return Err(Error::Full("the account is full"));
    }
    Ok(blob)
}

async fn put_object(
    State(app): State<Shared>,
    Approved(me): Approved,
    Path(id): Path<String>,
    body: Bytes,
) -> Result<Json<serde_json::Value>> {
    if uuid::Uuid::parse_str(&id).is_err() || body.is_empty() {
        return Err(Error::Bad("the object is not valid"));
    }
    let size = body.len() as i64;
    let blob = uuid::Uuid::new_v4().to_string();
    // The new content counts as garbage until the object uses it, so a crash leaves nothing behind.
    let (account, object, new) = (me.account.clone(), id.clone(), blob.clone());
    app.db
        .run(move |db| {
            check_room(db, &account, &object, size)?;
            Ok(db.execute("INSERT INTO garbage VALUES (?, ?)", params![new, now() + UPLOAD_SECONDS])?)
        })
        .await?;
    app.files.put(&blob, body).await?;
    let account = me.account.clone();
    let seq = app
        .db
        .run(move |db| {
            let old = check_room(db, &me.account, &id, size)?;
            if db.execute("DELETE FROM garbage WHERE blob = ?", [&blob])? == 0 {
                return Err(Error::Internal("the upload took too long".into()));
            }
            let seq = next(db, &me.account)?;
            db.execute(
                "INSERT INTO object VALUES (?, ?, ?, ?, ?) ON CONFLICT (account, id)
                 DO UPDATE SET seq = excluded.seq, size = excluded.size, blob = excluded.blob",
                params![me.account, id, seq, size, blob],
            )?;
            discard(db, old)?;
            Ok(seq)
        })
        .await?;
    tell(&app, account, seq);
    Ok(Json(serde_json::json!({ "seq": seq })))
}

/// The row stays without its content, so that the other Macs learn about the deletion.
async fn delete_object(
    State(app): State<Shared>,
    Approved(me): Approved,
    Path(id): Path<String>,
) -> Result<StatusCode> {
    let account = me.account.clone();
    let seq = app
        .db
        .run(move |db| {
            let blob = blob_of(db, &me.account, &id)?.ok_or(Error::NotFound)?;
            let seq = next(db, &me.account)?;
            let sql = "UPDATE object SET seq = ?, size = 0, blob = NULL WHERE account = ? AND id = ?";
            db.execute(sql, params![seq, me.account, id])?;
            discard(db, Some(blob))?;
            Ok(seq)
        })
        .await?;
    tell(&app, account, seq);
    Ok(StatusCode::NO_CONTENT)
}

fn blob_of(db: &Connection, account: &str, id: &str) -> Result<Option<String>> {
    let sql = "SELECT blob FROM object WHERE account = ? AND id = ?";
    Ok(db.query_row(sql, [account, id], |r| r.get(0)).optional()?.flatten())
}

async fn object(State(app): State<Shared>, Approved(me): Approved, Path(id): Path<String>) -> Result<Response> {
    let blob = app.db.run(move |db| blob_of(db, &me.account, &id)).await?.ok_or(Error::NotFound)?;
    let body = app.files.get(&blob).await?.ok_or(Error::Internal("an object has no content".into()))?;
    Ok(([(header::CONTENT_TYPE, "application/octet-stream")], body).into_response())
}

#[derive(Deserialize)]
struct After {
    #[serde(default)]
    after: i64,
}

#[derive(Serialize)]
struct Change {
    id: String,
    seq: i64,
    size: i64,
    deleted: bool,
}

/// At most 500 changes. A Mac asks again with the last number until the list is empty.
async fn changes(
    State(app): State<Shared>,
    Approved(me): Approved,
    Query(q): Query<After>,
) -> Result<Json<Vec<Change>>> {
    app.db
        .run(move |db| {
            let mut statement = db.prepare(
                "SELECT id, seq, size, blob IS NULL FROM object WHERE account = ? AND seq > ? ORDER BY seq LIMIT 500",
            )?;
            let rows = statement.query_map(params![me.account, q.after], |r| {
                Ok(Change { id: r.get(0)?, seq: r.get(1)?, size: r.get(2)?, deleted: r.get(3)? })
            })?;
            Ok(Json(rows.collect::<rusqlite::Result<_>>()?))
        })
        .await
}

/// Sends the newest number after each change, and 0 when the devices change.
/// The stream ends when this Mac is signed out.
async fn events(
    State(app): State<Shared>,
    me: Device,
) -> Sse<impl Stream<Item = std::result::Result<Event, Infallible>>> {
    let (id, account, db) = (me.id, me.account, app.db.clone());
    let news = BroadcastStream::new(app.news.subscribe())
        .filter_map(move |new| {
            // A slow stream can lose news. Then 0 makes the Mac look for itself.
            let seq = match new {
                Ok((of, seq)) if of == account => Some(seq),
                Ok(_) => None,
                Err(_) => Some(0),
            };
            std::future::ready(seq)
        })
        .then(move |seq| {
            let (id, db) = (id.clone(), db.clone());
            async move {
                let here = db.run(move |db| {
                    Ok(db.query_row("SELECT 1 FROM device WHERE id = ?", [id], |_| Ok(())).optional()?)
                });
                here.await.ok().flatten().map(|()| seq)
            }
        })
        .take_while(|seq| std::future::ready(seq.is_some()))
        .map(|seq| Ok(Event::default().data(seq.unwrap_or(0).to_string())));
    // URLSession gives the stream to the app only after the first bytes.
    let hello = stream::once(std::future::ready(Ok(Event::default().comment("ready"))));
    Sse::new(hello.chain(news)).keep_alive(Default::default())
}
