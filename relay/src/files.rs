//! The sealed content of the objects: in R2, or in a folder for tests and local work.

use std::{io::ErrorKind, path::PathBuf, time::Duration};

use axum::body::Bytes;
use reqwest::{Client, StatusCode};
use rusty_s3::{Bucket, Credentials, S3Action, UrlStyle};

use crate::Result;

const SIGNED: Duration = Duration::from_secs(300);
const LIMIT: Duration = Duration::from_secs(120);

pub struct R2 {
    pub endpoint: String,
    pub bucket: String,
    pub key: String,
    pub secret: String,
}

pub enum Files {
    Folder(PathBuf),
    R2 { bucket: Box<Bucket>, credentials: Credentials, http: Client },
}

impl Files {
    pub fn new(r2: Option<R2>, folder: PathBuf, http: Client) -> Result<Self> {
        let Some(r2) = r2 else {
            std::fs::create_dir_all(&folder)?;
            return Ok(Files::Folder(folder));
        };
        let bucket = Bucket::new(r2.endpoint.parse()?, UrlStyle::Path, r2.bucket, "auto")?;
        Ok(Files::R2 { bucket: Box::new(bucket), credentials: Credentials::new(r2.key, r2.secret), http })
    }

    pub fn name(&self) -> &'static str {
        match self {
            Files::Folder(_) => "folder",
            Files::R2 { .. } => "r2",
        }
    }

    pub async fn put(&self, key: &str, body: Bytes) -> Result<()> {
        match self {
            Files::Folder(folder) => tokio::fs::write(folder.join(key), body).await?,
            Files::R2 { bucket, credentials, http } => {
                let url = bucket.put_object(Some(credentials), key).sign(SIGNED);
                http.put(url)
                    .timeout(LIMIT)
                    .body(body)
                    .send()
                    .await
                    .and_then(|r| r.error_for_status())
                    .map_err(hide)?;
            }
        }
        Ok(())
    }

    pub async fn get(&self, key: &str) -> Result<Option<Bytes>> {
        match self {
            Files::Folder(folder) => match tokio::fs::read(folder.join(key)).await {
                Ok(body) => Ok(Some(body.into())),
                Err(e) if e.kind() == ErrorKind::NotFound => Ok(None),
                Err(e) => Err(e.into()),
            },
            Files::R2 { bucket, credentials, http } => {
                let url = bucket.get_object(Some(credentials), key).sign(SIGNED);
                let answer = http.get(url).timeout(LIMIT).send().await.map_err(hide)?;
                if answer.status() == StatusCode::NOT_FOUND {
                    return Ok(None);
                }
                let answer = answer.error_for_status().map_err(hide)?;
                Ok(Some(answer.bytes().await.map_err(hide)?))
            }
        }
    }

    /// A key that does not exist is not an error.
    pub async fn delete(&self, key: &str) -> Result<()> {
        match self {
            Files::Folder(folder) => match tokio::fs::remove_file(folder.join(key)).await {
                Err(e) if e.kind() != ErrorKind::NotFound => Err(e.into()),
                _ => Ok(()),
            },
            Files::R2 { bucket, credentials, http } => {
                let url = bucket.delete_object(Some(credentials), key).sign(SIGNED);
                http.delete(url).send().await.and_then(|r| r.error_for_status()).map_err(hide)?;
                Ok(())
            }
        }
    }
}

/// A signed address is a secret, so it must not reach the log.
fn hide(e: reqwest::Error) -> reqwest::Error {
    e.without_url()
}
