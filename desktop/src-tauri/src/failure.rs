use noter_core::NoterError;

/// What a page can tell the user. The core names its own failures; the rest belongs to this app.
#[derive(Debug, serde::Serialize)]
#[serde(untagged)]
pub enum Failure {
    Core(NoterError),
    App(AppFailure),
}

#[derive(Debug, serde::Serialize)]
#[serde(tag = "kind", rename_all = "camelCase", rename_all_fields = "camelCase")]
pub enum AppFailure {
    /// A page asked for notes before a folder was open.
    NoFolder,
    /// The new folder could not be made, for example because something with this name exists.
    FolderNotCreated { detail: String },
    /// Only web pages and mail open from a note.
    LinkRefused,
    /// Another app already uses these keys.
    ShortcutTaken,
    /// The system did not do what it was asked, such as opening a file or registering a shortcut.
    System { detail: String },
}

pub type Result<T> = std::result::Result<T, Failure>;

impl From<NoterError> for Failure {
    fn from(error: NoterError) -> Self {
        Self::Core(error)
    }
}

impl From<AppFailure> for Failure {
    fn from(error: AppFailure) -> Self {
        Self::App(error)
    }
}

impl From<std::io::Error> for Failure {
    fn from(error: std::io::Error) -> Self {
        Self::Core(error.into())
    }
}

/// For errors of Tauri and its plugins, which only have a text.
pub fn system(error: impl std::fmt::Display) -> Failure {
    AppFailure::System { detail: error.to_string() }.into()
}
