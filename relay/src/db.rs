use std::{
    path::{Path, PathBuf},
    sync::{Arc, Mutex},
    time::{SystemTime, UNIX_EPOCH},
};

use rusqlite::Connection;
use sha2::{Digest, Sha256};

use crate::{Error, Result};

const SCHEMA: &str = "
PRAGMA journal_mode = WAL;
PRAGMA synchronous = NORMAL;
PRAGMA foreign_keys = ON;
PRAGMA secure_delete = ON;
CREATE TABLE IF NOT EXISTS account (
    id TEXT PRIMARY KEY, email TEXT NOT NULL, created INTEGER NOT NULL,
    seq INTEGER NOT NULL DEFAULT 0, recovery BLOB, proof TEXT);
CREATE TABLE IF NOT EXISTS identity (
    provider TEXT NOT NULL, subject TEXT NOT NULL,
    account TEXT NOT NULL REFERENCES account(id) ON DELETE CASCADE, refresh TEXT,
    PRIMARY KEY (provider, subject));
CREATE TABLE IF NOT EXISTS pending (
    state TEXT PRIMARY KEY, provider TEXT NOT NULL, challenge TEXT NOT NULL, nonce TEXT NOT NULL,
    verifier TEXT NOT NULL, expires INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS code (
    hash TEXT PRIMARY KEY, account TEXT NOT NULL REFERENCES account(id) ON DELETE CASCADE,
    challenge TEXT NOT NULL, expires INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS device (
    id TEXT PRIMARY KEY, account TEXT NOT NULL REFERENCES account(id) ON DELETE CASCADE, name TEXT NOT NULL,
    token TEXT NOT NULL UNIQUE, public_key TEXT, sealed_key TEXT, created INTEGER NOT NULL,
    commitment TEXT, nonce TEXT, reveal TEXT);
CREATE INDEX IF NOT EXISTS device_account ON device(account);
CREATE TABLE IF NOT EXISTS object (
    account TEXT NOT NULL REFERENCES account(id) ON DELETE CASCADE, id TEXT NOT NULL,
    seq INTEGER NOT NULL, size INTEGER NOT NULL, blob TEXT, PRIMARY KEY (account, id));
CREATE INDEX IF NOT EXISTS object_seq ON object(account, seq);
CREATE TABLE IF NOT EXISTS garbage (blob TEXT PRIMARY KEY, after INTEGER NOT NULL);
";

/// One SQLite file. Each call runs on a thread that may block.
#[derive(Clone)]
pub struct Db(Arc<Mutex<Connection>>);

impl Db {
    pub fn open(folder: &Path) -> Result<Self> {
        std::fs::create_dir_all(folder)?;
        let connection = Connection::open(folder.join("relay.db"))?;
        connection.execute_batch(SCHEMA)?;
        // The first version kept the content in this column. No object existed then.
        if connection.prepare("SELECT body FROM object").is_ok() {
            connection.execute_batch("ALTER TABLE object RENAME COLUMN body TO blob")?;
        }
        if connection.prepare("SELECT reveal FROM device").is_err() {
            connection.execute_batch(
                "ALTER TABLE device ADD COLUMN commitment TEXT; ALTER TABLE device ADD COLUMN nonce TEXT;
                 ALTER TABLE device ADD COLUMN reveal TEXT;",
            )?;
        }
        if connection.prepare("SELECT refresh FROM identity").is_err() {
            connection.execute_batch("ALTER TABLE identity ADD COLUMN refresh TEXT")?;
        }
        Ok(Db(Arc::new(Mutex::new(connection))))
    }

    /// Runs the work in one transaction. An error undoes all of it.
    pub async fn run<T: Send + 'static>(
        &self,
        work: impl FnOnce(&Connection) -> Result<T> + Send + 'static,
    ) -> Result<T> {
        let db = self.0.clone();
        tokio::task::spawn_blocking(move || {
            let mut connection = db.lock().map_err(|_| Error::Internal("the database lock broke".into()))?;
            let transaction = connection.transaction()?;
            let value = work(&transaction)?;
            transaction.commit()?;
            Ok(value)
        })
        .await?
    }

    /// Writes a complete copy of the database to a new file.
    pub async fn copy(&self, to: PathBuf) -> Result<()> {
        let db = self.0.clone();
        tokio::task::spawn_blocking(move || {
            // A stopped backup can leave its file behind.
            let _ = std::fs::remove_file(&to);
            let connection = db.lock().map_err(|_| Error::Internal("the database lock broke".into()))?;
            connection.execute("VACUUM INTO ?", [to.to_string_lossy()])?;
            Ok(())
        })
        .await?
    }
}

pub fn now() -> i64 {
    SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_secs() as i64
}

/// The database keeps only the hash of a secret.
pub fn hash(secret: &str) -> String {
    hex::encode(Sha256::digest(secret))
}

pub fn secret() -> String {
    let mut bytes = [0u8; 32];
    getrandom::fill(&mut bytes).expect("the system has random bytes");
    hex::encode(bytes)
}
