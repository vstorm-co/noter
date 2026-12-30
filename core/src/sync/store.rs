//! What encrypted sync remembers on this device, in `sync.db` next to the index. It holds texts of notes, like the
//! index and the history, and no secrets. Without the file, encrypted sync is off.

use std::{
    collections::HashMap,
    path::{Path, PathBuf},
    time::Duration,
};

use noter_sync_protocol::{Hash, MemberId, ObjectId, SignedRecord, VaultId};
use rusqlite::{Connection, OpenFlags, OptionalExtension, params};
use serde::{Deserialize, Serialize, de::DeserializeOwned};

use super::{keyring::Keyring, problem::SyncProblem, snapshot::Head};
use crate::error::Result;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Config {
    pub server: String,
    pub vault: VaultId,
    pub device: MemberId,
}

/// The version of a file that this device and the server last agreed on. Changes are found against it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Base {
    pub hash: Hash,
    /// None for files that are not text.
    pub text: Option<String>,
}

/// A note changed in the same place here and elsewhere. The version from here stays in the folder.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Waiting {
    pub path: String,
    pub theirs: Base,
}

pub struct Store {
    db: Connection,
}

fn file(data: &Path) -> PathBuf {
    data.join("sync.db")
}

impl Store {
    pub fn open(data: &Path) -> Result<Self> {
        let file = file(data);
        if !file.exists() {
            return Err(SyncProblem::Off.into());
        }
        let db = Connection::open_with_flags(file, OpenFlags::SQLITE_OPEN_READ_WRITE)?;
        db.busy_timeout(Duration::from_secs(10))?;
        Ok(Self { db })
    }

    pub fn exists(data: &Path) -> bool {
        file(data).exists()
    }

    /// The database appears under its name only when it is complete.
    pub fn create(data: &Path, config: &Config, ring: &Keyring) -> Result<Self> {
        if Self::exists(data) {
            return Err(SyncProblem::AlreadyOn.into());
        }
        let folder = tempfile::Builder::new().prefix("sync-").tempdir_in(data)?;
        let db = Connection::open(folder.path().join("sync.db"))?;
        db.execute_batch(
            "CREATE TABLE facts(name TEXT PRIMARY KEY, value TEXT NOT NULL);
             CREATE TABLE records(epoch INTEGER PRIMARY KEY, record TEXT NOT NULL);
             CREATE TABLE bases(path TEXT PRIMARY KEY, hash BLOB NOT NULL, text TEXT);
             CREATE TABLE waiting(path TEXT PRIMARY KEY, hash BLOB NOT NULL, text TEXT);
             CREATE TABLE hashes(path TEXT PRIMARY KEY, modified_ms INTEGER NOT NULL, size INTEGER NOT NULL, hash BLOB NOT NULL);
             CREATE TABLE pages(id BLOB PRIMARY KEY, data BLOB NOT NULL);",
        )?;
        let mut store = Self { db };
        store.set("config", config)?;
        store.keep_records(ring)?;
        drop(store);
        std::fs::rename(folder.path().join("sync.db"), file(data))?;
        Self::open(data)
    }

    /// Turns encrypted sync off on this device. Notes stay.
    pub fn remove(data: &Path) -> Result<()> {
        let journal = data.join("sync.db-journal");
        std::fs::remove_file(file(data))?;
        if journal.exists() {
            std::fs::remove_file(journal)?;
        }
        Ok(())
    }

    fn get<T: DeserializeOwned>(&self, name: &str) -> Result<Option<T>> {
        let text: Option<String> =
            self.db.query_row("SELECT value FROM facts WHERE name = ?1", [name], |r| r.get(0)).optional()?;
        text.map(|text| serde_json::from_str(&text).map_err(|error| storage(&error))).transpose()
    }

    fn set(&self, name: &str, value: &impl Serialize) -> Result<()> {
        let text = serde_json::to_string(value).map_err(|error| storage(&error))?;
        self.db.execute("INSERT OR REPLACE INTO facts VALUES (?1, ?2)", [name, &text])?;
        Ok(())
    }

    pub fn config(&self) -> Result<Config> {
        self.get("config")?.ok_or_else(|| SyncProblem::Off.into())
    }

    pub fn records(&self) -> Result<Vec<SignedRecord>> {
        let mut query = self.db.prepare("SELECT record FROM records ORDER BY epoch")?;
        let texts = query.query_map([], |r| r.get::<_, String>(0))?.collect::<rusqlite::Result<Vec<_>>>()?;
        texts.iter().map(|text| serde_json::from_str(text).map_err(|error| storage(&error))).collect()
    }

    pub fn keep_records(&mut self, ring: &Keyring) -> Result<()> {
        let tx = self.db.transaction()?;
        for (epoch, signed) in ring.records() {
            let text = serde_json::to_string(signed).map_err(|error| storage(&error))?;
            tx.execute("INSERT OR IGNORE INTO records VALUES (?1, ?2)", params![epoch, text])?;
        }
        Ok(tx.commit()?)
    }

    /// The newest head this device has seen, whether or not its changes are in the folder already.
    pub fn last_head(&self) -> Result<Option<Head>> {
        self.get("head")
    }

    pub fn set_last_head(&self, head: &Head) -> Result<()> {
        self.set("head", head)
    }

    pub fn last_sync_ms(&self) -> Result<Option<i64>> {
        self.get("last_sync_ms")
    }

    pub fn set_last_sync_ms(&self, at: i64) -> Result<()> {
        self.set("last_sync_ms", &at)
    }

    pub fn last_cleaning_ms(&self) -> Result<i64> {
        Ok(self.get("last_cleaning_ms")?.unwrap_or_default())
    }

    pub fn set_last_cleaning_ms(&self, at: i64) -> Result<()> {
        self.set("last_cleaning_ms", &at)
    }

    pub fn base_hashes(&self) -> Result<HashMap<String, Hash>> {
        let mut query = self.db.prepare("SELECT path, hash FROM bases")?;
        let rows = query.query_map([], |r| Ok((r.get(0)?, Hash(r.get(1)?))))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    pub fn base_text(&self, path: &str) -> Result<Option<String>> {
        let text = self.db.query_row("SELECT text FROM bases WHERE path = ?1", [path], |r| r.get(0)).optional()?;
        Ok(text.flatten())
    }

    /// Remembers what both sides now agree on. None when the file is gone on both.
    pub fn agree(&mut self, agreed: &[(String, Option<Base>)]) -> Result<()> {
        let tx = self.db.transaction()?;
        for (path, base) in agreed {
            match base {
                Some(base) => tx.execute(
                    "INSERT OR REPLACE INTO bases VALUES (?1, ?2, ?3)",
                    params![path, base.hash.0.as_slice(), base.text],
                )?,
                None => tx.execute("DELETE FROM bases WHERE path = ?1", [path])?,
            };
            tx.execute("DELETE FROM waiting WHERE path = ?1", [path])?;
        }
        Ok(tx.commit()?)
    }

    pub fn waiting(&self) -> Result<Vec<Waiting>> {
        let mut query = self.db.prepare("SELECT path, hash, text FROM waiting ORDER BY path")?;
        let rows = query.query_map([], |r| {
            Ok(Waiting { path: r.get(0)?, theirs: Base { hash: Hash(r.get(1)?), text: r.get(2)? } })
        })?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// Replaces the list, because every sync finds all of them again.
    pub fn set_waiting(&mut self, waiting: &[Waiting]) -> Result<()> {
        let tx = self.db.transaction()?;
        tx.execute("DELETE FROM waiting", [])?;
        for Waiting { path, theirs } in waiting {
            tx.execute(
                "INSERT INTO waiting VALUES (?1, ?2, ?3)",
                params![path, theirs.hash.0.as_slice(), theirs.text],
            )?;
        }
        Ok(tx.commit()?)
    }

    /// Hashes of files by time and size, so that only changed files are read.
    pub fn known_hashes(&self) -> Result<HashMap<String, (i64, u64, Hash)>> {
        let mut query = self.db.prepare("SELECT path, modified_ms, size, hash FROM hashes")?;
        let rows =
            query.query_map([], |r| Ok((r.get(0)?, (r.get(1)?, r.get::<_, i64>(2)? as u64, Hash(r.get(3)?)))))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    pub fn keep_hashes(&mut self, hashes: &[(String, i64, u64, Hash)]) -> Result<()> {
        let tx = self.db.transaction()?;
        for (path, modified, size, hash) in hashes {
            tx.execute(
                "INSERT OR REPLACE INTO hashes VALUES (?1, ?2, ?3, ?4)",
                params![path, modified, *size as i64, hash.0.as_slice()],
            )?;
        }
        Ok(tx.commit()?)
    }

    pub fn page(&self, id: &ObjectId) -> Result<Option<Vec<u8>>> {
        Ok(self.db.query_row("SELECT data FROM pages WHERE id = ?1", [id.0.as_slice()], |r| r.get(0)).optional()?)
    }

    /// Keeps the pages of the newest snapshot, so that only changed ones are fetched next time.
    pub fn keep_pages(&mut self, pages: &[(ObjectId, Vec<u8>)]) -> Result<()> {
        let tx = self.db.transaction()?;
        tx.execute("DELETE FROM pages", [])?;
        for (id, data) in pages {
            tx.execute("INSERT INTO pages VALUES (?1, ?2)", params![id.0.as_slice(), data])?;
        }
        Ok(tx.commit()?)
    }
}

fn storage(error: &serde_json::Error) -> crate::NoterError {
    crate::NoterError::Storage { detail: error.to_string() }
}
