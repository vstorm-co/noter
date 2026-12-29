/// Failures a client can act on. Expected outcomes such as a merge conflict are return values.
#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum NoterError {
    #[error("path is not allowed: {path}")]
    InvalidPath { path: String },
    #[error("not found: {path}")]
    NotFound { path: String },
    #[error("already exists: {path}")]
    AlreadyExists { path: String },
    #[error("not a readable text note: {path}")]
    NotText { path: String },
    #[error("file error: {detail}")]
    Io { detail: String },
    #[error("database error: {detail}")]
    Storage { detail: String },
    #[error("git: {detail}")]
    Git { detail: String },
}

pub type Result<T> = std::result::Result<T, NoterError>;

impl From<std::io::Error> for NoterError {
    fn from(error: std::io::Error) -> Self {
        Self::Io { detail: error.to_string() }
    }
}

impl From<rusqlite::Error> for NoterError {
    fn from(error: rusqlite::Error) -> Self {
        Self::Storage { detail: error.to_string() }
    }
}
