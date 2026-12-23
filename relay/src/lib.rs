//! The Requeue relay. It signs people in and passes sealed copies between their Macs.
//! It never sees the content: each Mac seals an item before the upload.

mod api;
mod db;
mod error;
mod files;
pub mod signin;

use std::{collections::HashMap, net::IpAddr, path::PathBuf, sync::Mutex, time::Instant};

use axum::{
    Router,
    extract::{Request, State},
    http::{HeaderValue, header},
    middleware::{self, Next},
    response::Response,
};
use tokio::sync::broadcast;

pub use db::Db;
pub use error::{Error, Result};
pub use files::{Files, R2};

/// The limits of one account. A sealed item is a little larger than the item.
pub const OBJECT_LIMIT: usize = 52 * 1024 * 1024;
pub const ACCOUNT_LIMIT: i64 = 2 * 1024 * 1024 * 1024;
pub const DEVICE_LIMIT: i64 = 10;
/// Requests without a session, for one address in one minute.
const GUEST_LIMIT: u32 = 60;

pub struct Config {
    pub url: String,
    pub folder: PathBuf,
    pub google: Option<signin::Google>,
    pub apple: signin::Issuer,
    pub r2: Option<R2>,
}

pub struct App {
    pub db: Db,
    pub files: Files,
    folder: PathBuf,
    pub url: String,
    pub google: Option<signin::Google>,
    pub apple: signin::Issuer,
    pub http: reqwest::Client,
    /// Tells open event streams about a change: the account and its newest number.
    pub news: broadcast::Sender<(String, i64)>,
    guests: Mutex<HashMap<IpAddr, (Instant, u32)>>,
}

pub type Shared = std::sync::Arc<App>;

impl App {
    pub fn new(config: Config) -> Result<Shared> {
        let http = reqwest::Client::builder()
            .timeout(std::time::Duration::from_secs(10))
            .redirect(reqwest::redirect::Policy::none())
            .build()?;
        Ok(Shared::new(App {
            files: Files::new(config.r2, config.folder.join("blobs"), http.clone())?,
            db: Db::open(&config.folder)?,
            folder: config.folder,
            url: config.url,
            google: config.google,
            apple: config.apple,
            http,
            news: broadcast::channel(256).0,
            guests: Mutex::default(),
        }))
    }

    /// Deletes the content that no object uses any more. A failed delete stays for the next time.
    pub async fn sweep(&self) -> Result<()> {
        let old: Vec<String> = self
            .db
            .run(|db| {
                let mut statement = db.prepare("SELECT blob FROM garbage WHERE after <= ? LIMIT 1000")?;
                Ok(statement.query_map([db::now()], |r| r.get(0))?.collect::<rusqlite::Result<_>>()?)
            })
            .await?;
        for blob in old {
            self.files.delete(&blob).await?;
            self.db.run(move |db| Ok(db.execute("DELETE FROM garbage WHERE blob = ?", [blob])?)).await?;
        }
        Ok(())
    }

    /// Keeps one copy of the database for each day of the week.
    pub async fn backup(&self) -> Result<()> {
        let copy = self.folder.join("backup.db");
        self.db.copy(copy.clone()).await?;
        let body = tokio::fs::read(&copy).await?;
        tokio::fs::remove_file(&copy).await?;
        self.files.put(&format!("backup-{}.db", db::now() / 86400 % 7), body.into()).await
    }

    fn allows(&self, address: IpAddr) -> bool {
        let mut guests = self.guests.lock().unwrap();
        let now = Instant::now();
        guests.retain(|_, (start, _)| now.duration_since(*start).as_secs() < 60);
        let (_, count) = guests.entry(address).or_insert((now, 0));
        *count += 1;
        *count <= GUEST_LIMIT
    }
}

async fn limit(State(app): State<Shared>, request: Request, next: Next) -> Result<Response> {
    // Railway sets this header, and it replaces a value that the client sends.
    let address = request
        .headers()
        .get("x-real-ip")
        .and_then(|v| v.to_str().ok()?.parse().ok())
        .unwrap_or(IpAddr::from([127, 0, 0, 1]));
    if !app.allows(address) {
        return Err(Error::TooMany);
    }
    Ok(next.run(request).await)
}

async fn harden(request: Request, next: Next) -> Response {
    let mut response = next.run(request).await;
    for (name, value) in [
        (header::CACHE_CONTROL, "no-store"),
        (header::REFERRER_POLICY, "no-referrer"),
        (header::X_CONTENT_TYPE_OPTIONS, "nosniff"),
        (header::STRICT_TRANSPORT_SECURITY, "max-age=31536000"),
    ] {
        response.headers_mut().insert(name, HeaderValue::from_static(value));
    }
    response
}

pub fn router(app: Shared) -> Router {
    let guests = signin::routes().layer(middleware::from_fn_with_state(app.clone(), limit));
    Router::new().merge(guests).merge(api::routes()).layer(middleware::from_fn(harden)).with_state(app)
}
