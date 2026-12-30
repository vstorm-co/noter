use crate::sync::SyncProblem;

/// Failures a client can act on. Expected outcomes such as a merge conflict are return values.
#[derive(Debug, thiserror::Error, uniffi::Error, serde::Serialize)]
#[serde(tag = "kind", rename_all = "camelCase", rename_all_fields = "camelCase")]
pub enum NoterError {
    #[error("path is not allowed: {path}")]
    InvalidPath { path: String },
    #[error("not found: {path}")]
    NotFound { path: String },
    #[error("already exists: {path}")]
    AlreadyExists { path: String },
    /// A sync service has the file, but its content is not on this device yet.
    #[error("not downloaded yet: {path}")]
    NotDownloaded { path: String },
    #[error("not a readable text note: {path}")]
    NotText { path: String },
    /// A column or card that does not exist, or an empty title or card.
    #[error("this change does not fit the board")]
    InvalidEdit,
    #[error("file error: {detail}")]
    Io { detail: String },
    #[error("database error: {detail}")]
    Storage { detail: String },
    #[error("the task is no longer on its line in {path}")]
    TaskChanged { path: String },
    #[error("repeat rule is not understood: {rule}")]
    UnknownRepeat { rule: String },
    #[error("not a date: {text}")]
    InvalidDate { text: String },
    #[error("git: {detail}")]
    Git { detail: String },
    #[error("encrypted sync: {problem}")]
    Sync { problem: SyncProblem },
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

impl From<SyncProblem> for NoterError {
    fn from(problem: SyncProblem) -> Self {
        Self::Sync { problem }
    }
}
