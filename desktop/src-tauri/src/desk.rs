//! What the app holds between commands: the open folder, the settings and where both are kept.

use std::{
    fs,
    path::{Path, PathBuf},
    sync::{Arc, Mutex, MutexGuard, PoisonError, RwLock},
};

use noter_core::Noter;

use crate::{
    failure::{AppFailure, Failure, Result, system},
    settings::Settings,
    watcher::FolderWatcher,
};

/// Asks the user for a folder. Tests answer without a dialog.
pub trait FolderPicker: Send + Sync {
    fn existing(&self) -> Option<PathBuf>;
    /// A place for a folder that does not exist yet.
    fn new_folder(&self, name: &str) -> Option<PathBuf>;
}

struct Open {
    noter: Arc<Noter>,
    folder: String,
    _watcher: Option<FolderWatcher>,
}

pub struct Desk {
    /// Index and history of each folder. Never inside the notes, which may be synced.
    data: PathBuf,
    settings_file: PathBuf,
    settings: Mutex<Settings>,
    open: RwLock<Option<Open>>,
    first: Mutex<Option<PathBuf>>,
    pub picker: Box<dyn FolderPicker>,
    on_change: Arc<dyn Fn() + Send + Sync>,
    /// What went wrong before a page could show it.
    problem: Mutex<Option<Failure>>,
    /// Lets the editor add its styles under the content policy.
    pub nonce: String,
}

impl Desk {
    pub fn new(
        data: PathBuf,
        config: &Path,
        nonce: String,
        picker: Box<dyn FolderPicker>,
        on_change: impl Fn() + Send + Sync + 'static,
    ) -> Self {
        let settings_file = config.join("settings.json");
        let (settings, problem) = match Settings::read(&settings_file) {
            Ok(settings) => (settings, None),
            Err(error) => (Settings::default(), Some(Failure::from(error))),
        };
        Self {
            data,
            settings_file,
            settings: Mutex::new(settings),
            open: RwLock::new(None),
            first: Mutex::new(None),
            picker,
            on_change: Arc::new(on_change),
            problem: Mutex::new(problem),
            nonce,
        }
    }

    pub fn noter(&self) -> Result<Arc<Noter>> {
        let open = self.open.read().unwrap_or_else(PoisonError::into_inner);
        open.as_ref().map(|open| open.noter.clone()).ok_or_else(|| AppFailure::NoFolder.into())
    }

    pub fn folder(&self) -> Option<String> {
        self.open.read().unwrap_or_else(PoisonError::into_inner).as_ref().map(|open| open.folder.clone())
    }

    pub fn open(&self, folder: &Path) -> Result<String> {
        let folder = folder
            .canonicalize()
            .map_err(|_| noter_core::NoterError::NotFound { path: folder.display().to_string() })?;
        let name = readable(&folder);
        // One name for the folder however it was reached, as on the Mac.
        let key = blake3::hash(name.as_bytes()).to_hex();
        let data = self.data.join(&key[..16]);
        let noter = Noter::open(name.clone(), data.display().to_string())?;
        let changed = self.on_change.clone();
        // Some network drives cannot be watched. The notes still open, and the window reads them again when it gets the focus.
        let watcher = FolderWatcher::start(&folder, move || changed());
        if let Err(error) = &watcher {
            self.keep_problem(system(error));
        }
        *self.open.write().unwrap_or_else(PoisonError::into_inner) =
            Some(Open { noter: Arc::new(noter), folder: name.clone(), _watcher: watcher.ok() });
        self.change_settings(|settings| settings.vault = Some(name.clone()))?;
        Ok(name)
    }

    /// The folder to open at the start instead of the last one.
    pub fn open_first(&self, folder: Option<PathBuf>) {
        *self.first.lock().unwrap_or_else(PoisonError::into_inner) = folder;
    }

    /// Opens the folder of the last time when a page asks first. Reading it takes a while, and the window is already there.
    /// A failure waits for the page, which then offers to choose another folder.
    pub fn open_once(&self) {
        let mut first = self.first.lock().unwrap_or_else(PoisonError::into_inner);
        if self.folder().is_some() {
            return;
        }
        let Some(folder) = first.take().or_else(|| self.settings().vault.clone().map(PathBuf::from)) else { return };
        if let Err(error) = self.open(&folder) {
            self.keep_problem(error);
        }
    }

    /// Fails when something is already there. Noter never replaces it.
    pub fn create(&self, folder: &Path) -> Result<String> {
        fs::create_dir(folder).map_err(|error| AppFailure::FolderNotCreated { detail: error.to_string() })?;
        self.open(folder)
    }

    pub fn settings(&self) -> MutexGuard<'_, Settings> {
        self.settings.lock().unwrap_or_else(PoisonError::into_inner)
    }

    pub fn change_settings(&self, change: impl FnOnce(&mut Settings)) -> Result<()> {
        let mut settings = self.settings();
        let mut new = settings.clone();
        change(&mut new);
        if new != *settings {
            new.write(&self.settings_file)?;
            *settings = new;
        }
        Ok(())
    }

    pub fn keep_problem(&self, failure: Failure) {
        *self.problem.lock().unwrap_or_else(PoisonError::into_inner) = Some(failure);
    }

    pub fn take_problem(&self) -> Option<Failure> {
        self.problem.lock().unwrap_or_else(PoisonError::into_inner).take()
    }
}

/// Without the `\\?\` that Windows puts before a full path.
fn readable(folder: &Path) -> String {
    let name = folder.display().to_string();
    match name.strip_prefix(r"\\?\") {
        Some(rest) if rest.as_bytes().get(1) == Some(&b':') => rest.to_owned(),
        _ => name,
    }
}
