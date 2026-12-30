//! Deleted files move to `.noter/trash/<id>/` with a small record of where they came from.

use std::{fs, path::PathBuf};

use serde::{Deserialize, Serialize};

use crate::{
    error::{NoterError, Result},
    text::now_ms,
    vault::{PRIVATE, Vault},
};

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct TrashItem {
    pub id: String,
    pub original_path: String,
    pub deleted_at_ms: i64,
}

fn folder(vault: &Vault) -> PathBuf {
    vault.root().join(PRIVATE).join("trash")
}

fn item_folder(vault: &Vault, id: &str) -> Result<PathBuf> {
    if id.is_empty() || !id.chars().all(|c| c.is_ascii_alphanumeric() || c == '-') {
        return Err(NoterError::InvalidPath { path: id.to_owned() });
    }
    Ok(folder(vault).join(id))
}

pub fn delete(vault: &Vault, path: &str) -> Result<TrashItem> {
    let source = vault.resolve(path)?;
    // A file without content can be moved too, but not one that is only a placeholder.
    vault.entry(path)?;
    if !source.is_file() {
        return Err(NoterError::NotFound { path: path.to_owned() });
    }
    fs::create_dir_all(folder(vault))?;
    let now = now_ms();
    let (id, target) = (0..1000)
        .map(|n| format!("{now}-{n}"))
        .find_map(|id| {
            let target = folder(vault).join(&id);
            fs::create_dir(&target).is_ok().then_some((id, target))
        })
        .ok_or_else(|| NoterError::Io { detail: "cannot create a trash folder".to_owned() })?;
    let item = TrashItem { id, original_path: path.to_owned(), deleted_at_ms: now };
    // The record goes first: a crash in between leaves the note in place, not lost.
    let record = serde_json::to_vec_pretty(&item).map_err(|e| NoterError::Io { detail: e.to_string() })?;
    fs::write(target.join("item.json"), record)?;
    if let Err(error) = fs::rename(&source, target.join("content")) {
        fs::remove_dir_all(&target)?;
        return Err(error.into());
    }
    Ok(item)
}

fn load(vault: &Vault, id: &str) -> Result<TrashItem> {
    let place = item_folder(vault, id)?;
    let missing = || NoterError::NotFound { path: id.to_owned() };
    if !place.join("content").is_file() {
        return Err(missing());
    }
    let mut item: TrashItem =
        serde_json::from_slice(&fs::read(place.join("item.json")).map_err(|_| missing())?).map_err(|_| missing())?;
    item.id = id.to_owned();
    Ok(item)
}

pub fn list(vault: &Vault) -> Result<Vec<TrashItem>> {
    let place = folder(vault);
    if !place.exists() {
        return Ok(Vec::new());
    }
    let mut items = Vec::new();
    for entry in fs::read_dir(place)? {
        if let Some(id) = entry?.file_name().to_str() {
            items.extend(load(vault, id).ok());
        }
    }
    items.sort_by(|a, b| b.deleted_at_ms.cmp(&a.deleted_at_ms).then_with(|| b.id.cmp(&a.id)));
    Ok(items)
}

pub fn text(vault: &Vault, id: &str) -> Result<String> {
    load(vault, id)?;
    String::from_utf8(fs::read(item_folder(vault, id)?.join("content"))?)
        .map_err(|_| NoterError::NotText { path: id.to_owned() })
}

/// Returns the restored path; a new name is used when the old one is taken.
pub fn restore(vault: &Vault, id: &str) -> Result<String> {
    let item = load(vault, id)?;
    let place = item_folder(vault, id)?;
    let path = vault.free_path(&item.original_path)?;
    let target = vault.resolve(&path)?;
    if let Some(parent) = target.parent() {
        fs::create_dir_all(parent)?;
    }
    fs::rename(place.join("content"), target)?;
    fs::remove_dir_all(place)?;
    Ok(path)
}

pub fn remove_forever(vault: &Vault, id: &str) -> Result<()> {
    load(vault, id)?;
    fs::remove_dir_all(item_folder(vault, id)?)?;
    Ok(())
}
