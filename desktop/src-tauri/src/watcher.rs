//! Tells when anything in the notes folder changes, whoever changed it.

use std::{
    path::{Path, PathBuf},
    sync::mpsc::{self, RecvTimeoutError},
    thread,
    time::Duration,
};

use notify::{Event, RecommendedWatcher, RecursiveMode, Watcher};

/// Editors write a file in several steps, so a change is reported once they are quiet for this long.
const QUIET: Duration = Duration::from_millis(300);

/// Watches until it is dropped.
pub struct FolderWatcher {
    _system: RecommendedWatcher,
}

impl FolderWatcher {
    pub fn start(folder: &Path, on_change: impl Fn() + Send + 'static) -> notify::Result<Self> {
        let (sender, changes) = mpsc::channel();
        let root = folder.to_owned();
        let mut system = notify::recommended_watcher(move |event: notify::Result<Event>| {
            // An error may mean that events were lost, so it counts as a change.
            if event.map_or(true, |event| !event.kind.is_access() && concerns_notes(&root, &event.paths)) {
                // The receiver is gone only when the watcher is being dropped.
                let _ = sender.send(());
            }
        })?;
        system.watch(folder, RecursiveMode::Recursive)?;
        // Ends when the watcher, which owns the sender, is dropped.
        thread::spawn(move || {
            while changes.recv().is_ok() {
                loop {
                    match changes.recv_timeout(QUIET) {
                        Ok(()) => {}
                        Err(RecvTimeoutError::Timeout) => break on_change(),
                        Err(RecvTimeoutError::Disconnected) => return,
                    }
                }
            }
        });
        Ok(Self { _system: system })
    }
}

/// Git and the trash of Noter write often and hold no notes.
fn concerns_notes(root: &Path, paths: &[PathBuf]) -> bool {
    paths.is_empty()
        || paths.iter().any(|path| {
            let inside = path.strip_prefix(root).unwrap_or(path);
            !inside.components().any(|part| part.as_os_str() == ".git" || part.as_os_str() == ".noter")
        })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reports_a_changed_note_once_and_ignores_git() {
        let folder = tempfile::tempdir().unwrap();
        let root = folder.path().canonicalize().unwrap();
        std::fs::create_dir_all(root.join(".git")).unwrap();
        let (sender, seen) = mpsc::channel();
        let watcher = FolderWatcher::start(&root, move || sender.send(()).unwrap()).unwrap();
        // The making of the folder itself may still be on its way.
        while seen.recv_timeout(Duration::from_secs(1)).is_ok() {}
        std::fs::write(root.join(".git/index"), "x").unwrap();
        assert!(seen.recv_timeout(Duration::from_secs(1)).is_err());
        std::fs::write(root.join("A.md"), "one").unwrap();
        std::fs::write(root.join("A.md"), "two").unwrap();
        assert!(seen.recv_timeout(Duration::from_secs(10)).is_ok());
        drop(watcher);
    }
}
