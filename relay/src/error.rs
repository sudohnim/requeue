use axum::{
    Json,
    http::StatusCode,
    response::{IntoResponse, Response},
};

pub type Result<T> = std::result::Result<T, Error>;

#[derive(Debug)]
pub enum Error {
    Bad(&'static str),
    NoSession,
    NotApproved,
    NotFound,
    Full(&'static str),
    TooMany,
    Internal(String),
}

impl<E: std::error::Error> From<E> for Error {
    fn from(e: E) -> Self {
        Error::Internal(e.to_string())
    }
}

impl IntoResponse for Error {
    fn into_response(self) -> Response {
        let (status, text) = match self {
            Error::Bad(text) => (StatusCode::BAD_REQUEST, text),
            Error::NoSession => (StatusCode::UNAUTHORIZED, "sign in again"),
            Error::NotApproved => (StatusCode::FORBIDDEN, "another Mac must approve this one"),
            Error::NotFound => (StatusCode::NOT_FOUND, "not found"),
            Error::Full(text) => (StatusCode::INSUFFICIENT_STORAGE, text),
            Error::TooMany => (StatusCode::TOO_MANY_REQUESTS, "too many requests"),
            Error::Internal(cause) => {
                eprintln!("error: {cause}");
                (StatusCode::INTERNAL_SERVER_ERROR, "the relay failed")
            }
        };
        (status, Json(serde_json::json!({ "error": text }))).into_response()
    }
}
