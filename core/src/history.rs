//! Earlier texts of every note. This is user data, not a cache: it lives in its own database.

use std::path::Path;

use rusqlite::{Connection, OptionalExtension, params};

use crate::{
    error::{NoterError, Result},
    text::{hash, now_ms},
};

const AUTOSAVE_WINDOW_MS: i64 = 5 * 60 * 1000;

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub enum VersionReason {
    Edit,
    OutsideChange,
    BeforeMerge,
    BeforeRestore,
    /// Text that could not be saved because of a conflict.
    Unsaved,
}

impl VersionReason {
    const ALL: [Self; 5] = [Self::Edit, Self::OutsideChange, Self::BeforeMerge, Self::BeforeRestore, Self::Unsaved];

    fn code(self) -> &'static str {
        match self {
            Self::Edit => "edit",
            Self::OutsideChange => "outside",
            Self::BeforeMerge => "merge",
            Self::BeforeRestore => "restore",
            Self::Unsaved => "unsaved",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Version {
    pub id: i64,
    pub saved_at_ms: i64,
    pub reason: VersionReason,
}

pub struct History {
    db: Connection,
}

impl History {
    pub fn open(file: &Path) -> Result<Self> {
        let db = Connection::open(file)?;
        db.pragma_update(None, "journal_mode", "WAL")?;
        db.execute_batch(
            "CREATE TABLE IF NOT EXISTS texts(hash TEXT PRIMARY KEY, content TEXT NOT NULL);
             CREATE TABLE IF NOT EXISTS versions(
                 id INTEGER PRIMARY KEY, path TEXT NOT NULL, saved_at_ms INTEGER NOT NULL,
                 reason TEXT NOT NULL, hash TEXT NOT NULL REFERENCES texts(hash));
             CREATE INDEX IF NOT EXISTS versions_path ON versions(path, id);
             CREATE TABLE IF NOT EXISTS checkpoints(id INTEGER PRIMARY KEY, made_at_ms INTEGER NOT NULL);
             CREATE TABLE IF NOT EXISTS checkpoint_notes(
                 checkpoint INTEGER NOT NULL REFERENCES checkpoints(id), path TEXT NOT NULL,
                 hash TEXT NOT NULL REFERENCES texts(hash), PRIMARY KEY(checkpoint, path));",
        )?;
        Ok(Self { db })
    }

    /// Keeps `content` as an earlier version. Returns false when it is already covered.
    pub fn keep(&mut self, path: &str, content: &str, reason: VersionReason) -> Result<bool> {
        let (digest, now) = (hash(content), now_ms());
        let tx = self.db.transaction()?;
        let last: Option<(String, i64)> = tx
            .query_row("SELECT hash, saved_at_ms FROM versions WHERE path = ?1 ORDER BY id DESC LIMIT 1", [path], |r| {
                Ok((r.get(0)?, r.get(1)?))
            })
            .optional()?;
        if let Some((last_hash, at)) = last {
            let recent = reason == VersionReason::Edit && (0..AUTOSAVE_WINDOW_MS).contains(&(now - at));
            if last_hash == digest || recent {
                return Ok(false);
            }
        }
        tx.execute("INSERT OR IGNORE INTO texts(hash, content) VALUES (?1, ?2)", [&digest, content])?;
        tx.execute(
            "INSERT INTO versions(path, saved_at_ms, reason, hash) VALUES (?1, ?2, ?3, ?4)",
            params![path, now, reason.code(), digest],
        )?;
        tx.commit()?;
        Ok(true)
    }

    pub fn list(&self, path: &str) -> Result<Vec<Version>> {
        let mut query = self
            .db
            .prepare("SELECT id, saved_at_ms, reason FROM versions WHERE path = ?1 ORDER BY id DESC LIMIT 500")?;
        let rows = query.query_map([path], |r| {
            let code: String = r.get(2)?;
            let reason = VersionReason::ALL.into_iter().find(|v| v.code() == code).unwrap_or(VersionReason::Edit);
            Ok(Version { id: r.get(0)?, saved_at_ms: r.get(1)?, reason })
        })?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    pub fn text(&self, path: &str, id: i64) -> Result<String> {
        self.db
            .query_row(
                "SELECT content FROM versions JOIN texts USING(hash) WHERE id = ?1 AND path = ?2",
                params![id, path],
                |r| r.get(0),
            )
            .optional()?
            .ok_or_else(|| NoterError::NotFound { path: format!("{path} (version {id})") })
    }

    pub fn moved(&self, from: &str, to: &str) -> Result<()> {
        self.db.execute("UPDATE versions SET path = ?2 WHERE path = ?1", [from, to])?;
        Ok(())
    }

    /// Remembers every note as it is now, so that later changes can be shown and undone.
    pub fn checkpoint(&mut self, notes: &[(String, String)]) -> Result<i64> {
        let tx = self.db.transaction()?;
        tx.execute("INSERT INTO checkpoints(made_at_ms) VALUES (?1)", [now_ms()])?;
        let id = tx.last_insert_rowid();
        for (path, content) in notes {
            let digest = hash(content);
            tx.execute("INSERT OR IGNORE INTO texts(hash, content) VALUES (?1, ?2)", [&digest, content])?;
            tx.execute("INSERT INTO checkpoint_notes VALUES (?1, ?2, ?3)", params![id, path, digest])?;
        }
        tx.commit()?;
        Ok(id)
    }

    pub fn checkpoint_notes(&self, id: i64) -> Result<Vec<(String, String)>> {
        let mut query = self.db.prepare(
            "SELECT path, content FROM checkpoint_notes JOIN texts USING(hash) WHERE checkpoint = ?1 ORDER BY path",
        )?;
        let rows = query.query_map([id], |r| Ok((r.get(0)?, r.get(1)?)))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }
}
