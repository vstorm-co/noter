//! The only module that touches the user's files.

use std::{
    fs,
    io::{BufRead, BufReader, Write},
    path::{Component, Path, PathBuf},
    time::SystemTime,
};

use crate::error::{NoterError, Result};

pub const ATTACHMENTS: &str = "attachments";
pub const TEMPLATES: &str = "templates";
pub const PRIVATE: &str = ".noter";
pub const MAX_NOTE_BYTES: u64 = 10 * 1024 * 1024;

pub struct Vault {
    root: PathBuf,
}

pub struct Entry {
    pub path: String,
    pub modified_ms: i64,
    pub size: u64,
    /// False while only a sync service has the content.
    pub downloaded: bool,
}

impl Vault {
    pub fn open(root: &Path) -> Result<Self> {
        let root = canonical(root).map_err(|_| NoterError::NotFound { path: root.display().to_string() })?;
        if !root.is_dir() {
            return Err(NoterError::InvalidPath { path: root.display().to_string() });
        }
        Ok(Self { root })
    }

    pub fn root(&self) -> &Path {
        &self.root
    }

    /// Refuses anything that could name a file outside the vault or a hidden file.
    pub fn resolve(&self, relative: &str) -> Result<PathBuf> {
        let invalid = || NoterError::InvalidPath { path: relative.to_owned() };
        let path = Path::new(relative);
        let plain = path.components().all(|c| match c {
            Component::Normal(name) => !name.to_string_lossy().starts_with('.'),
            _ => false,
        });
        if relative.is_empty() || !plain || relative.contains(['\0', '\n', '\\']) {
            return Err(invalid());
        }
        let full = self.root.join(path);
        // A symbolic link may lead outside even when the text of the path does not.
        let mut existing = full.as_path();
        while !existing.exists() {
            if existing.is_symlink() {
                return Err(invalid());
            }
            existing = existing.parent().ok_or_else(invalid)?;
        }
        if !canonical(existing)?.starts_with(&self.root) {
            return Err(invalid());
        }
        Ok(full)
    }

    /// Visible files; links are skipped so a loop or an outside folder is never indexed.
    pub fn files(&self) -> Result<Vec<Entry>> {
        let mut found = Vec::new();
        let walk = walkdir::WalkDir::new(&self.root).into_iter().filter_entry(|e| {
            let name = e.file_name().to_string_lossy();
            e.depth() == 0 || !name.starts_with('.') || promised(&name).is_some()
        });
        for entry in walk {
            let entry = entry.map_err(|e| NoterError::Io { detail: e.to_string() })?;
            if !entry.file_type().is_file() {
                continue;
            }
            let Some(mut path) = self.relative(entry.path()) else { continue };
            let meta = entry.metadata().map_err(|e| NoterError::Io { detail: e.to_string() })?;
            let mut downloaded = !dataless(&meta);
            if let Some(name) = promised(&entry.file_name().to_string_lossy()) {
                path = path.rsplit_once('/').map_or_else(|| name.to_owned(), |(folder, _)| format!("{folder}/{name}"));
                downloaded = false;
            }
            found.push(Entry { path, modified_ms: modified_ms(&meta), size: meta.len(), downloaded });
        }
        Ok(found)
    }

    pub fn folders(&self) -> Result<Vec<String>> {
        let mut found = Vec::new();
        let walk = walkdir::WalkDir::new(&self.root)
            .min_depth(1)
            .into_iter()
            .filter_entry(|e| !e.file_name().to_string_lossy().starts_with('.'));
        for entry in walk {
            let entry = entry.map_err(|e| NoterError::Io { detail: e.to_string() })?;
            if let (true, Some(path)) = (entry.file_type().is_dir(), self.relative(entry.path())) {
                found.push(path);
            }
        }
        found.sort_by_key(|p| crate::text::fold(p));
        Ok(found)
    }

    /// The path used everywhere else in the core: from the vault, with `/` on every system.
    fn relative(&self, path: &Path) -> Option<String> {
        let parts: Option<Vec<_>> = path.strip_prefix(&self.root).ok()?.iter().map(|part| part.to_str()).collect();
        Some(parts?.join("/"))
    }

    pub fn create_folder(&self, relative: &str) -> Result<()> {
        fs::create_dir(self.resolve(relative)?).map_err(|e| taken(e, relative))
    }

    pub fn entry(&self, relative: &str) -> Result<Entry> {
        let meta = self.metadata(relative)?;
        let downloaded = !dataless(&meta);
        Ok(Entry { path: relative.to_owned(), modified_ms: modified_ms(&meta), size: meta.len(), downloaded })
    }

    /// When the file was made and last changed. Some file systems do not keep the first.
    pub fn dates(&self, relative: &str) -> Result<(SystemTime, SystemTime)> {
        let meta = self.metadata(relative)?;
        let modified = meta.modified()?;
        Ok((meta.created().unwrap_or(modified), modified))
    }

    fn metadata(&self, relative: &str) -> Result<fs::Metadata> {
        let full = self.resolve(relative)?;
        fs::metadata(&full).map_err(|error| match missing(error, relative) {
            NoterError::NotFound { path } if is_promised(&full) => NoterError::NotDownloaded { path },
            other => other,
        })
    }

    /// Fails for a file whose content is still with a sync service. Reading it would wait for the network.
    pub fn require_downloaded(&self, relative: &str) -> Result<fs::Metadata> {
        let meta = self.metadata(relative)?;
        if dataless(&meta) {
            return Err(NoterError::NotDownloaded { path: relative.to_owned() });
        }
        Ok(meta)
    }

    pub fn read(&self, relative: &str) -> Result<String> {
        let full = self.resolve(relative)?;
        let meta = self.require_downloaded(relative)?;
        if meta.len() > MAX_NOTE_BYTES {
            return Err(NoterError::NotText { path: relative.to_owned() });
        }
        String::from_utf8(fs::read(&full).map_err(|e| missing(e, relative))?)
            .map_err(|_| NoterError::NotText { path: relative.to_owned() })
    }

    /// Replaces the whole file or leaves the old one; a crash cannot leave half a note.
    pub fn write(&self, relative: &str, data: &[u8]) -> Result<()> {
        let full = self.resolve(relative)?;
        let folder = full.parent().ok_or_else(|| NoterError::InvalidPath { path: relative.to_owned() })?;
        fs::create_dir_all(folder)?;
        let mut temporary = tempfile::Builder::new().prefix(".noter-").tempfile_in(folder)?;
        temporary.write_all(data)?;
        // A temporary file is private to the user; the note keeps its own permissions.
        #[cfg(unix)]
        temporary
            .as_file()
            .set_permissions(fs::metadata(&full).map_or_else(|_| default_permissions(), |m| m.permissions()))?;
        temporary.as_file().sync_all()?;
        temporary.persist(&full).map_err(|e| NoterError::from(e.error))?;
        Ok(())
    }

    /// Opens any file of the vault for reading, a piece at a time.
    pub fn open_file(&self, relative: &str) -> Result<fs::File> {
        let full = self.resolve(relative)?;
        if !self.require_downloaded(relative)?.is_file() {
            return Err(NoterError::NotFound { path: relative.to_owned() });
        }
        fs::File::open(full).map_err(|e| missing(e, relative))
    }

    /// A hidden file next to where `relative` will be, for content that arrives in pieces.
    pub fn incoming(&self, relative: &str) -> Result<tempfile::NamedTempFile> {
        let full = self.resolve(relative)?;
        let folder = full.parent().ok_or_else(|| NoterError::InvalidPath { path: relative.to_owned() })?;
        fs::create_dir_all(folder)?;
        Ok(tempfile::Builder::new().prefix(".noter-").tempfile_in(folder)?)
    }

    /// Gives a complete incoming file its name. Fails instead of replacing a file.
    pub fn place(&self, relative: &str, incoming: tempfile::NamedTempFile) -> Result<()> {
        let full = self.resolve(relative)?;
        if is_promised(&full) {
            return Err(NoterError::NotDownloaded { path: relative.to_owned() });
        }
        #[cfg(unix)]
        incoming.as_file().set_permissions(default_permissions())?;
        incoming.as_file().sync_all()?;
        incoming.persist_noclobber(&full).map_err(|e| taken(e.error, relative))?;
        Ok(())
    }

    /// Fails instead of replacing a file that appeared in the meantime.
    pub fn create(&self, relative: &str, data: &[u8]) -> Result<()> {
        let full = self.resolve(relative)?;
        if is_promised(&full) {
            return Err(NoterError::NotDownloaded { path: relative.to_owned() });
        }
        if let Some(folder) = full.parent() {
            fs::create_dir_all(folder)?;
        }
        let mut file = fs::File::create_new(&full).map_err(|e| taken(e, relative))?;
        file.write_all(data)?;
        file.sync_all()?;
        Ok(())
    }

    /// Copies a file from anywhere on the disk without reading it into memory. It appears under its name only when it is whole.
    pub fn copy_in(&self, source: &Path, relative: &str) -> Result<()> {
        let full = self.resolve(relative)?;
        if is_promised(&full) {
            return Err(NoterError::NotDownloaded { path: relative.to_owned() });
        }
        let folder = full.parent().ok_or_else(|| NoterError::InvalidPath { path: relative.to_owned() })?;
        fs::create_dir_all(folder)?;
        // A folder of its own, so that the disk can clone the file instead of copying it.
        let temporary = tempfile::Builder::new().prefix(".noter-").tempdir_in(folder)?;
        let copy = temporary.path().join("file");
        fs::copy(source, &copy).map_err(|e| missing(e, &source.to_string_lossy()))?;
        flush_copy(&copy)?;
        let copy = tempfile::TempPath::try_from_path(copy)?;
        copy.persist_noclobber(&full).map_err(|e| taken(e.error, relative))
    }

    /// The path in the vault of a file named by its place on the disk.
    pub fn inside(&self, file: &Path) -> Option<String> {
        let path = self.relative(&canonical(file).ok()?)?;
        self.resolve(&path).is_ok().then_some(path)
    }

    /// True when both files have the same content.
    pub fn same_content(&self, relative: &str, other: &Path) -> Result<bool> {
        let full = self.resolve(relative)?;
        if !full.is_file()
            || dataless(&fs::metadata(&full)?)
            || fs::metadata(&full)?.len() != fs::metadata(other)?.len()
        {
            return Ok(false);
        }
        let (mut ours, mut theirs) = (BufReader::new(fs::File::open(full)?), BufReader::new(fs::File::open(other)?));
        loop {
            let (a, b) = (ours.fill_buf()?, theirs.fill_buf()?);
            let length = a.len().min(b.len());
            if length == 0 || a[..length] != b[..length] {
                return Ok(a.is_empty() && b.is_empty());
            }
            ours.consume(length);
            theirs.consume(length);
        }
    }

    /// For a note that comes from another app with its own dates.
    pub fn set_modified(&self, relative: &str, time: SystemTime) -> Result<()> {
        Ok(fs::File::options().write(true).open(self.resolve(relative)?)?.set_modified(time)?)
    }

    pub fn rename(&self, from: &str, to: &str) -> Result<()> {
        let (source, target) = (self.resolve(from)?, self.resolve(to)?);
        // On a case-insensitive disk "plan.md" exists when renaming "Plan.md" to it.
        let same = target.exists() && source.canonicalize()? == target.canonicalize()?;
        if (target.exists() && !same) || is_promised(&target) {
            return Err(NoterError::AlreadyExists { path: to.to_owned() });
        }
        if let Some(folder) = target.parent() {
            fs::create_dir_all(folder)?;
        }
        fs::rename(source, target).map_err(|e| missing(e, from))
    }

    pub fn exists(&self, relative: &str) -> bool {
        self.resolve(relative).is_ok_and(|p| p.exists() || is_promised(&p))
    }

    /// `folder/name.ext`, or `folder/name 2.ext` and so on when taken.
    pub fn free_path(&self, wanted: &str) -> Result<String> {
        self.resolve(wanted)?;
        let (stem, extension) = match wanted.rsplit_once('.') {
            Some((stem, ext)) if !ext.contains('/') => (stem, format!(".{ext}")),
            _ => (wanted, String::new()),
        };
        (1..10_000)
            .map(|n| if n == 1 { wanted.to_owned() } else { format!("{stem} {n}{extension}") })
            .find(|candidate| !self.exists(candidate))
            .ok_or_else(|| NoterError::AlreadyExists { path: wanted.to_owned() })
    }
}

/// The file that `.Plan.md.icloud` stands for. Older systems keep such a placeholder until iCloud Drive has downloaded
/// the file.
fn promised(name: &str) -> Option<&str> {
    name.strip_prefix('.')?.strip_suffix(".icloud").filter(|name| !name.is_empty())
}

fn is_promised(full: &Path) -> bool {
    let name = full.file_name().map(|name| name.to_string_lossy());
    name.is_some_and(|name| full.with_file_name(format!(".{name}.icloud")).exists())
}

/// Newer systems keep the file with its name and size but without content, and any read waits for the download.
#[cfg(any(target_os = "macos", target_os = "ios"))]
fn dataless(meta: &fs::Metadata) -> bool {
    #[cfg(target_os = "ios")]
    use std::os::ios::fs::MetadataExt;
    #[cfg(target_os = "macos")]
    use std::os::macos::fs::MetadataExt;
    /// `SF_DATALESS` in `sys/stat.h`.
    const DATALESS: u32 = 0x4000_0000;
    meta.st_flags() & DATALESS != 0
}

#[cfg(not(any(target_os = "macos", target_os = "ios")))]
fn dataless(_: &fs::Metadata) -> bool {
    false
}

pub fn is_note(path: &str) -> bool {
    path.rsplit_once('.').is_some_and(|(_, ext)| ext.eq_ignore_ascii_case("md"))
}

pub fn stem(path: &str) -> &str {
    let name = path.rsplit('/').next().unwrap_or(path);
    name.rsplit_once('.').map_or(name, |(stem, _)| stem)
}

/// The last part of a path, with its extension.
pub fn file_name(path: &str) -> &str {
    path.rsplit('/').next().unwrap_or(path)
}

/// A file name from free text: characters that break paths or links are dropped.
pub fn safe_name(title: &str) -> String {
    let kept: String = title.chars().filter(|c| !c.is_control() && !r#"/\:*?"<>|#[]^"#.contains(*c)).collect();
    let short: String = kept.trim().trim_start_matches('.').chars().take(120).collect();
    short.trim().to_owned()
}

/// The real path, without the `\\?\` prefix that Windows adds and Git does not accept.
pub fn canonical(path: &Path) -> std::io::Result<PathBuf> {
    let full = path.canonicalize()?;
    #[cfg(windows)]
    if let Some(plain) =
        full.to_str().and_then(|p| p.strip_prefix(r"\\?\")).filter(|p| p.as_bytes().get(1) == Some(&b':'))
    {
        return Ok(PathBuf::from(plain));
    }
    Ok(full)
}

fn modified_ms(meta: &fs::Metadata) -> i64 {
    let since = meta.modified().ok().and_then(|m| m.duration_since(std::time::UNIX_EPOCH).ok());
    since.map_or(0, |d| d.as_millis() as i64)
}

#[cfg(unix)]
fn default_permissions() -> fs::Permissions {
    use std::os::unix::fs::PermissionsExt;
    fs::Permissions::from_mode(0o644)
}

/// Writes a copied file to the disk. `fs::copy` also copies the permissions, so on Unix it may be readable only, which is enough there.
#[cfg(not(windows))]
fn flush_copy(copy: &Path) -> std::io::Result<()> {
    fs::File::open(copy)?.sync_all()
}

/// Windows flushes only a file that is open for writing.
#[cfg(windows)]
fn flush_copy(copy: &Path) -> std::io::Result<()> {
    let mut permissions = fs::metadata(copy)?.permissions();
    if permissions.readonly() {
        #[allow(clippy::permissions_set_readonly_false, reason = "on Windows it only clears the attribute")]
        permissions.set_readonly(false);
        fs::set_permissions(copy, permissions)?;
    }
    fs::OpenOptions::new().write(true).open(copy)?.sync_all()
}

fn missing(error: std::io::Error, path: &str) -> NoterError {
    if error.kind() == std::io::ErrorKind::NotFound {
        return NoterError::NotFound { path: path.to_owned() };
    }
    error.into()
}

fn taken(error: std::io::Error, path: &str) -> NoterError {
    if error.kind() == std::io::ErrorKind::AlreadyExists {
        return NoterError::AlreadyExists { path: path.to_owned() };
    }
    error.into()
}
