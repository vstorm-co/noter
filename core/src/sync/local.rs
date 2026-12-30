//! Reads and changes the notes folder for encrypted sync, under the same lock and rules as every other change.

use std::{
    io::{Read, Write},
    path::Path,
};

use noter_sync_protocol::Hash;
use sha2::{Digest, Sha256};
use tempfile::NamedTempFile;

use super::{crypto::CHUNK, store::Base};
use crate::{
    Noter, VersionReason,
    error::{NoterError, Result},
    history::History,
    merge, property, trash,
    vault::{Vault, is_note, stem},
};

/// A file that arrived whole and was checked.
pub enum Content {
    Text(String),
    File(NamedTempFile),
}

pub enum Merged {
    /// The folder has the merged text, or had it already.
    Clean,
    Conflict,
    /// One of the versions is not text.
    NotText,
}

/// Fills `buffer` as far as the file goes.
pub fn read_piece(file: &mut impl Read, buffer: &mut Vec<u8>) -> std::io::Result<()> {
    buffer.clear();
    file.take(CHUNK as u64).read_to_end(buffer)?;
    Ok(())
}

pub fn hash_file(vault: &Vault, path: &str) -> Result<Hash> {
    let mut file = vault.open_file(path)?;
    let mut hasher = Sha256::new();
    let mut buffer = vec![0; 64 * 1024];
    loop {
        match file.read(&mut buffer)? {
            0 => return Ok(Hash(hasher.finalize().into())),
            length => hasher.update(&buffer[..length]),
        }
    }
}

fn hash_now(vault: &Vault, path: &str) -> Result<Option<Hash>> {
    match hash_file(vault, path) {
        Ok(hash) => Ok(Some(hash)),
        Err(NoterError::NotFound { .. }) => Ok(None),
        Err(error) => Err(error),
    }
}

impl Noter {
    /// Puts a file from the server in the folder. False when the file here is not `expected` any more: somebody wrote
    /// it meanwhile, and the next round decides again.
    pub(super) fn receive_file(&self, path: &str, expected: Option<Hash>, content: Content) -> Result<bool> {
        let mut state = self.lock();
        let now = hash_now(&self.vault, path)?;
        if now != expected {
            // Also a name that differs only in case from another one here, on a disk that does not tell them apart.
            return if expected.is_none() {
                Err(NoterError::AlreadyExists { path: path.to_owned() })
            } else {
                Ok(false)
            };
        }
        let old = if now.is_some() && is_note(path) { self.vault.read(path).ok() } else { None };
        if let (Content::Text(new), Some(old)) = (&content, &old) {
            self.replace(&mut state, path, old, new, VersionReason::BeforeMerge)?;
            return Ok(true);
        }
        let incoming = match content {
            Content::File(file) => file,
            Content::Text(text) => {
                let mut file = self.vault.incoming(path)?;
                file.write_all(text.as_bytes())?;
                file
            }
        };
        if now.is_some() {
            // The history keeps only texts.
            trash::delete(&self.vault, path)?;
        }
        self.vault.place(path, incoming)?;
        self.index_file(&state, path)?;
        Ok(true)
    }

    /// Moves a file that was deleted elsewhere to the trash, unless it changed here meanwhile.
    pub(super) fn receive_deletion(&self, path: &str, expected: Hash) -> Result<bool> {
        let state = self.lock();
        if hash_now(&self.vault, path)? != Some(expected) {
            return Ok(false);
        }
        trash::delete(&self.vault, path)?;
        state.index.remove(path)?;
        Ok(true)
    }

    /// Follows a rename made elsewhere, so that the note keeps its history.
    pub(super) fn receive_rename(&self, from: &str, to: &str, expected: Hash) -> Result<bool> {
        let state = self.lock();
        if hash_now(&self.vault, from)? != Some(expected) {
            return Ok(false);
        }
        self.vault.rename(from, to)?;
        state.index.remove(from)?;
        state.history.moved(from, to)?;
        self.index_file(&state, to)?;
        Ok(true)
    }

    pub(super) fn merge_file(&self, path: &str, base: Option<&str>, content: &Content) -> Result<Merged> {
        let Content::Text(theirs) = content else { return Ok(Merged::NotText) };
        let mut state = self.lock();
        let ours = match self.vault.read(path) {
            Ok(text) => text,
            Err(NoterError::NotText { .. }) => return Ok(Merged::NotText),
            Err(error) => return Err(error),
        };
        let Some(merged) = merge::clean(&merge_chunks(base, &ours, theirs)) else { return Ok(Merged::Conflict) };
        if merged != ours {
            self.replace(&mut state, path, &ours, &merged, VersionReason::BeforeMerge)?;
        }
        Ok(Merged::Clean)
    }

    /// Keeps the other version of a file that cannot be merged next to the one here. Returns its path.
    pub(super) fn keep_copy(&self, path: &str, hash: Hash, content: Content) -> Result<String> {
        let state = self.lock();
        let name = Path::new(path).extension().map_or_else(String::new, |ext| format!(".{}", ext.to_string_lossy()));
        let folder = path.rsplit_once('/').map_or_else(String::new, |(folder, _)| format!("{folder}/"));
        let wanted = format!("{folder}{} (other device){name}", stem(path));
        // Written by a sync that was interrupted before it could finish.
        if hash_now(&self.vault, &wanted)? == Some(hash) {
            return Ok(wanted);
        }
        let copy = self.vault.free_path(&wanted)?;
        let incoming = match content {
            Content::File(file) => file,
            Content::Text(text) => {
                let mut file = self.vault.incoming(&copy)?;
                file.write_all(text.as_bytes())?;
                file
            }
        };
        self.vault.place(&copy, incoming)?;
        self.index_file(&state, &copy)?;
        Ok(copy)
    }

    /// Puts the user's answer to a conflict in the note. The version from the other device enters the history too.
    pub(super) fn answer_conflict(&self, path: &str, theirs: &str, text: Option<&str>) -> Result<()> {
        let mut state = self.lock();
        let now = self.vault.read(path)?;
        keep(&mut state.history, path, theirs)?;
        match text {
            Some(text) if text != now => self.replace(&mut state, path, &now, text, VersionReason::BeforeMerge),
            _ => Ok(()),
        }
    }

    fn index_file(&self, state: &crate::State, path: &str) -> Result<()> {
        // A file that is not text is listed without its content, as in `refresh`.
        let text = if is_note(path) { self.vault.read(path).ok() } else { None };
        state.index.put(&self.vault.entry(path)?, text.as_deref())
    }
}

fn keep(history: &mut History, path: &str, text: &str) -> Result<()> {
    history.keep(path, text, VersionReason::Unsaved).map(drop)
}

/// With the last agreed text this is a three-way merge. Without one, as when two folders are joined, only lines that
/// one side has more are merged.
pub fn merge_chunks(base: Option<&str>, ours: &str, theirs: &str) -> Vec<merge::MergeChunk> {
    let same = property::with_same_update(ours, theirs);
    let (ours, theirs) = same.as_ref().map_or((ours, theirs), |(ours, theirs)| (ours, theirs));
    match base {
        Some(base) => merge::three_way(base, ours, theirs),
        None => merge::two_way(ours, theirs),
    }
}

/// The content as the store keeps it: text for merging later, and only the hash of anything else.
pub fn base_of(hash: Hash, content: &Content) -> Base {
    let text = match content {
        Content::Text(text) => Some(text.clone()),
        Content::File(_) => None,
    };
    Base { hash, text }
}
