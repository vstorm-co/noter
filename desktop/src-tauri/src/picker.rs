use std::path::PathBuf;

use tauri::{AppHandle, Manager, Runtime};
use tauri_plugin_dialog::DialogExt;

use crate::{
    desk::{Desk, FolderPicker},
    words::tr,
};

const CHOOSE: &str = "Choose a folder with notes or create a new one.";
const CREATE: &str = "Create";
#[cfg(test)]
pub const TEXTS: &[&str] = &[CHOOSE, CREATE];

/// The dialogs of the system.
pub struct SystemPicker<R: Runtime>(pub AppHandle<R>);

impl<R: Runtime> SystemPicker<R> {
    fn text(&self, text: &'static str) -> &'static str {
        let language = self.0.state::<Desk>().settings().language;
        tr(text, language)
    }

    fn dialog(&self, title: &'static str) -> tauri_plugin_dialog::FileDialogBuilder<R> {
        let dialog = self.0.dialog().file().set_title(self.text(title));
        match self.0.get_webview_window("main") {
            Some(window) => dialog.set_parent(&window),
            None => dialog,
        }
    }
}

impl<R: Runtime> FolderPicker for SystemPicker<R> {
    fn existing(&self) -> Option<PathBuf> {
        self.dialog(CHOOSE).blocking_pick_folder()?.into_path().ok()
    }

    fn new_folder(&self, name: &str) -> Option<PathBuf> {
        let mut dialog = self.dialog(CREATE).set_file_name(name);
        if let Ok(documents) = self.0.path().document_dir() {
            dialog = dialog.set_directory(documents);
        }
        dialog.blocking_save_file()?.into_path().ok()
    }
}
