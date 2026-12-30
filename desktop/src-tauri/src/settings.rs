use std::{fs, io, path::Path};

use serde::{Deserialize, Serialize};

pub const DEFAULT_SHORTCUT: &str = "Alt+Shift+KeyN";

/// Choices of the user on this device. Unknown or missing fields take the standard value, so versions can share the file.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Settings {
    /// The folder with notes. Pages read it but cannot change it here.
    pub vault: Option<String>,
    pub language: Language,
    pub theme: Theme,
    pub text_size: f64,
    pub line_width: f64,
    pub column_width: f64,
    pub sidebar_shown: bool,
    pub sidebar_width: f64,
    pub list_width: f64,
    pub panel_width: f64,
    pub hidden_parts: Vec<String>,
    pub folded_parts: Vec<String>,
    pub counts: bool,
    pub standard_properties: bool,
    pub properties_open: bool,
    pub capture: bool,
    /// Named by the keys of a standard keyboard, such as `Alt+Shift+KeyN`.
    pub shortcut: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Language {
    En,
    Pl,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Theme {
    System,
    Light,
    Dark,
}

impl Default for Settings {
    fn default() -> Self {
        Self {
            vault: None,
            language: Language::En,
            theme: Theme::System,
            text_size: 16.0,
            line_width: 580.0,
            column_width: 270.0,
            sidebar_shown: true,
            sidebar_width: 224.0,
            list_width: 260.0,
            panel_width: 432.0,
            hidden_parts: Vec::new(),
            folded_parts: Vec::new(),
            counts: true,
            standard_properties: true,
            properties_open: false,
            capture: true,
            shortcut: DEFAULT_SHORTCUT.to_owned(),
        }
    }
}

impl Settings {
    /// A missing file means the standard settings; a broken one is an error, so that the user hears about it.
    pub fn read(file: &Path) -> io::Result<Self> {
        match fs::read(file) {
            Ok(bytes) => serde_json::from_slice(&bytes).map_err(io::Error::from),
            Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(Self::default()),
            Err(error) => Err(error),
        }
    }

    pub fn write(&self, file: &Path) -> io::Result<()> {
        let folder = file.parent().ok_or(io::ErrorKind::InvalidInput)?;
        fs::create_dir_all(folder)?;
        let mut temporary = tempfile::NamedTempFile::new_in(folder)?;
        serde_json::to_writer_pretty(&mut temporary, self)?;
        temporary.persist(file).map_err(|error| error.error)?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn missing_file_gives_the_standard_settings_and_a_broken_one_an_error() {
        let folder = tempfile::tempdir().unwrap();
        let file = folder.path().join("deep/settings.json");
        assert_eq!(Settings::read(&file).unwrap(), Settings::default());
        let changed = Settings { language: Language::Pl, text_size: 18.0, ..Settings::default() };
        changed.write(&file).unwrap();
        assert_eq!(Settings::read(&file).unwrap(), changed);
        fs::write(&file, r#"{"language":"pl","from the future":1}"#).unwrap();
        assert_eq!(Settings::read(&file).unwrap(), Settings { language: Language::Pl, ..Settings::default() });
        fs::write(&file, "{").unwrap();
        assert!(Settings::read(&file).is_err());
    }
}
