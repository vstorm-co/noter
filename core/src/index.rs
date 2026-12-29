//! A cache of the vault. It can be deleted at any time and is rebuilt from the files.

use std::path::Path;

use rusqlite::{Connection, OptionalExtension, params};

use crate::{
    board,
    error::Result,
    parse::{self, Checkbox},
    text::fold,
    vault::{Entry, is_note, stem},
};

const SCHEMA_VERSION: i64 = 5;
const PREVIEW_CHARS: usize = 140;

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct NoteSummary {
    pub path: String,
    pub title: String,
    pub preview: String,
    pub modified_ms: i64,
    pub tags: Vec<String>,
    /// False for files that are not UTF-8 or are too large; they are listed but never changed.
    pub readable: bool,
    /// A board is shown apart from notes.
    pub board: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TagCount {
    pub tag: String,
    pub notes: u32,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct Backlink {
    pub path: String,
    pub title: String,
    pub sentence: String,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DatedTask {
    pub path: String,
    pub title: String,
    pub task: Checkbox,
}

pub struct Index {
    db: Connection,
}

/// Last part of a link or path without `.md`, folded: what a link is looked up by.
fn link_key(target: &str) -> String {
    let name = target.rsplit('/').next().unwrap_or(target);
    fold(strip_md(name))
}

pub fn strip_md(path: &str) -> &str {
    if is_note(path) { &path[..path.len() - 3] } else { path }
}

/// Joins a Markdown link to the folder of its note. None when it leaves the vault.
fn join(from: &str, target: &str) -> Option<String> {
    let mut parts: Vec<&str> = if target.starts_with('/') { Vec::new() } else { from.split('/').collect() };
    parts.pop();
    for part in target.split('/') {
        match part {
            "" | "." => {}
            ".." => {
                parts.pop()?;
            }
            name => parts.push(name),
        }
    }
    Some(parts.join("/"))
}

impl Index {
    pub fn open(file: &Path) -> Result<Self> {
        let db = Connection::open(file)?;
        db.pragma_update(None, "journal_mode", "WAL")?;
        db.pragma_update(None, "synchronous", "NORMAL")?;
        db.pragma_update(None, "foreign_keys", true)?;
        let version: i64 = db.pragma_query_value(None, "user_version", |r| r.get(0))?;
        if version != SCHEMA_VERSION {
            db.execute_batch(
                "DROP TABLE IF EXISTS words; DROP TABLE IF EXISTS search; DROP TABLE IF EXISTS tags;
                 DROP TABLE IF EXISTS links; DROP TABLE IF EXISTS tasks; DROP TABLE IF EXISTS files;
                 CREATE TABLE files(id INTEGER PRIMARY KEY, path TEXT NOT NULL UNIQUE, key TEXT NOT NULL,
                     modified_ms INTEGER NOT NULL, size INTEGER NOT NULL, text TEXT, preview TEXT NOT NULL,
                     board INTEGER NOT NULL);
                 CREATE INDEX files_key ON files(key);
                 CREATE VIRTUAL TABLE search USING fts5(title, body, tokenize = 'unicode61 remove_diacritics 0');
                 CREATE VIRTUAL TABLE words USING fts5vocab(search, row);
                 CREATE TABLE tags(file INTEGER NOT NULL REFERENCES files(id) ON DELETE CASCADE,
                     tag TEXT NOT NULL, key TEXT NOT NULL);
                 CREATE INDEX tags_file ON tags(file);
                 CREATE TABLE links(file INTEGER NOT NULL REFERENCES files(id) ON DELETE CASCADE,
                     target TEXT NOT NULL, key TEXT NOT NULL, wiki INTEGER NOT NULL, sentence TEXT NOT NULL);
                 CREATE INDEX links_file ON links(file);
                 CREATE INDEX links_key ON links(key);
                 CREATE TABLE tasks(file INTEGER NOT NULL REFERENCES files(id) ON DELETE CASCADE,
                     line INTEGER NOT NULL, text TEXT NOT NULL, done INTEGER NOT NULL, due TEXT, time TEXT,
                     repeats TEXT, source TEXT NOT NULL);
                 CREATE INDEX tasks_file ON tasks(file);",
            )?;
            db.pragma_update(None, "user_version", SCHEMA_VERSION)?;
        }
        Ok(Self { db })
    }

    /// One transaction for a whole scan; without it a first run syncs the disk once per note.
    pub fn batch<T>(&mut self, work: impl FnOnce(&Self) -> Result<T>) -> Result<T> {
        self.db.execute_batch("BEGIN IMMEDIATE")?;
        let result = work(self);
        self.db.execute_batch(if result.is_ok() { "COMMIT" } else { "ROLLBACK" })?;
        result
    }

    /// `text` is None for attachments and unreadable notes.
    pub fn put(&self, entry: &Entry, text: Option<&str>) -> Result<()> {
        self.remove(&entry.path)?;
        let parsed = text.map(parse::parse).unwrap_or_default();
        let start: String = parsed.body.lines().take(20).map(parse::preview).collect::<Vec<_>>().join(" ");
        let plain = start.split_whitespace().collect::<Vec<_>>().join(" ");
        let board = board::is_board(&parsed.properties);
        let preview: String = plain.chars().take(PREVIEW_CHARS).collect();
        self.db.execute(
            "INSERT INTO files(path, key, modified_ms, size, text, preview, board) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
            params![entry.path, link_key(&entry.path), entry.modified_ms, entry.size as i64, text, preview, board],
        )?;
        let id = self.db.last_insert_rowid();
        if !is_note(&entry.path) {
            return Ok(());
        }
        let heading = parsed.heading.as_deref().unwrap_or_default();
        self.db.execute(
            "INSERT INTO search(rowid, title, body) VALUES (?1, ?2, ?3)",
            params![id, fold(stem(&entry.path)), fold(&format!("{heading}\n{}", parsed.body))],
        )?;
        for tag in &parsed.tags {
            self.db.execute("INSERT INTO tags VALUES (?1, ?2, ?3)", params![id, tag, fold(tag)])?;
        }
        for link in &parsed.links {
            self.db.execute(
                "INSERT INTO links VALUES (?1, ?2, ?3, ?4, ?5)",
                params![id, link.target, link_key(&link.target), link.wiki, link.sentence],
            )?;
        }
        // Archived cards are not work to do.
        let tasks_end = text.filter(|_| board).map_or(u32::MAX, board::end_line);
        for task in parsed.tasks.iter().filter(|t| t.line < tasks_end) {
            self.db.execute(
                "INSERT INTO tasks VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)",
                params![id, task.line, task.text, task.done, task.due, task.time, task.repeats, task.source],
            )?;
        }
        Ok(())
    }

    pub fn remove(&self, path: &str) -> Result<()> {
        self.db.execute("DELETE FROM search WHERE rowid = (SELECT id FROM files WHERE path = ?1)", [path])?;
        self.db.execute("DELETE FROM files WHERE path = ?1", [path])?;
        Ok(())
    }

    /// Path, modification time and size of everything known, to find what changed.
    pub fn stamps(&self) -> Result<Vec<(String, i64, u64)>> {
        let mut query = self.db.prepare("SELECT path, modified_ms, size FROM files")?;
        let rows = query.query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get::<_, i64>(2)? as u64)))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    pub fn text(&self, path: &str) -> Result<Option<String>> {
        let found = self.db.query_row("SELECT text FROM files WHERE path = ?1", [path], |r| r.get(0));
        Ok(found.optional()?.flatten())
    }

    pub fn texts(&self) -> Result<Vec<(String, String)>> {
        let mut query = self.db.prepare("SELECT path, text FROM files WHERE text IS NOT NULL ORDER BY path")?;
        let rows = query.query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    fn summary(&self, id: i64) -> Result<NoteSummary> {
        let mut query = self.db.prepare_cached("SELECT tag FROM tags WHERE file = ?1")?;
        let tags = query.query_map([id], |r| r.get(0))?.collect::<rusqlite::Result<_>>()?;
        Ok(self.db.query_row(
            "SELECT path, preview, modified_ms, text IS NOT NULL, board FROM files WHERE id = ?1",
            [id],
            |r| {
                let path: String = r.get(0)?;
                let title = stem(&path).to_owned();
                Ok(NoteSummary {
                    path,
                    title,
                    preview: r.get(1)?,
                    modified_ms: r.get(2)?,
                    tags,
                    readable: r.get(3)?,
                    board: r.get(4)?,
                })
            },
        )?)
    }

    fn summaries(&self, sql: &str, args: impl rusqlite::Params) -> Result<Vec<NoteSummary>> {
        let mut query = self.db.prepare(sql)?;
        let ids: Vec<i64> = query.query_map(args, |r| r.get(0))?.collect::<rusqlite::Result<_>>()?;
        ids.into_iter().map(|id| self.summary(id)).collect()
    }

    /// Newest first.
    pub fn notes(&self) -> Result<Vec<NoteSummary>> {
        self.summaries("SELECT id FROM files WHERE lower(path) LIKE '%.md' ORDER BY modified_ms DESC, path", [])
    }

    pub fn tags(&self) -> Result<Vec<TagCount>> {
        let mut query = self.db.prepare("SELECT min(tag), count(DISTINCT file) FROM tags GROUP BY key ORDER BY key")?;
        let rows = query.query_map([], |r| Ok(TagCount { tag: r.get(0)?, notes: r.get(1)? }))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// Words match by prefix; `#tag` limits the result to that tag and the ones below it.
    pub fn search(&self, input: &str, limit: u32) -> Result<Vec<NoteSummary>> {
        let (mut groups, mut tags) = (Vec::new(), Vec::new());
        for part in input.split_whitespace() {
            match part.strip_prefix('#') {
                Some(tag) if !tag.is_empty() => tags.push(fold(tag)),
                _ => {
                    for word in fold(part).split(|c: char| !c.is_alphanumeric()).filter(|w| !w.is_empty()) {
                        groups.push(self.word_group(word)?);
                    }
                }
            }
        }
        let tags_json = serde_json::to_string(&tags).unwrap_or_default();
        const HAS_TAGS: &str = "NOT EXISTS (SELECT 1 FROM json_each(?1) wanted WHERE NOT EXISTS (
             SELECT 1 FROM tags WHERE file = files.id
             AND (key = wanted.value OR substr(key, 1, length(wanted.value) + 1) = wanted.value || '/')))";
        if groups.is_empty() {
            if tags.is_empty() {
                return Ok(Vec::new());
            }
            let sql = format!(
                "SELECT id FROM files WHERE text IS NOT NULL AND {HAS_TAGS} ORDER BY modified_ms DESC LIMIT ?2"
            );
            return self.summaries(&sql, params![tags_json, limit]);
        }
        let sql = format!(
            "SELECT files.id FROM search JOIN files ON files.id = search.rowid
             WHERE search MATCH ?3 AND {HAS_TAGS} ORDER BY bm25(search, 10.0, 1.0), files.modified_ms DESC LIMIT ?2"
        );
        self.summaries(&sql, params![tags_json, limit, groups.join(" AND ")])
    }

    /// The word itself, or the closest words in the vault when nothing starts with it.
    fn word_group(&self, word: &str) -> Result<String> {
        let exact = format!("\"{word}\"*");
        let allowed = match word.chars().count() {
            0..4 => return Ok(exact),
            4..8 => 1,
            _ => 2,
        };
        let known: bool = self.db.query_row(
            "SELECT EXISTS(SELECT 1 FROM words WHERE term >= ?1 AND term < ?1 || char(1114111))",
            [word],
            |r| r.get(0),
        )?;
        if known {
            return Ok(exact);
        }
        let mut query = self.db.prepare("SELECT term FROM words")?;
        let mut close = Vec::new();
        for term in query.query_map([], |r| r.get::<_, String>(0))? {
            let term = term?;
            let distance = strsim::osa_distance(word, &term);
            if distance <= allowed {
                close.push((distance, term));
            }
        }
        if close.is_empty() {
            return Ok(exact);
        }
        close.sort();
        let options: Vec<String> = close.iter().take(5).map(|(_, term)| format!("\"{term}\"")).collect();
        Ok(format!("({})", options.join(" OR ")))
    }

    /// Finds the file a link means: an exact path first, then the shortest path with that name.
    pub fn resolve(&self, from: &str, target: &str, wiki: bool) -> Result<Option<String>> {
        let mut query = self.db.prepare_cached("SELECT path FROM files WHERE key = ?1")?;
        let mut paths: Vec<String> =
            query.query_map([link_key(target)], |r| r.get(0))?.collect::<rusqlite::Result<_>>()?;
        let same = |path: &str, wanted: &str| fold(strip_md(path)) == fold(strip_md(wanted));
        if !wiki {
            let Some(joined) = join(from, target) else { return Ok(None) };
            return Ok(paths.into_iter().find(|p| same(p, &joined)));
        }
        if let Some(found) = paths.iter().find(|p| same(p, target)) {
            return Ok(Some(found.clone()));
        }
        if target.contains('/') {
            return Ok(None);
        }
        paths.sort_by_key(|p| (p.matches('/').count(), p.len(), p.clone()));
        Ok(paths.into_iter().next())
    }

    pub fn backlinks(&self, path: &str) -> Result<Vec<Backlink>> {
        let mut query = self.db.prepare(
            "SELECT DISTINCT files.path, target, wiki, sentence FROM links JOIN files ON files.id = links.file
             WHERE links.key = ?1 AND files.path <> ?2 ORDER BY files.modified_ms DESC, files.path, links.rowid",
        )?;
        let rows: Vec<(String, String, bool, String)> = query
            .query_map([link_key(path), path.to_owned()], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)))?
            .collect::<rusqlite::Result<_>>()?;
        let mut found = Vec::new();
        for (source, target, wiki, sentence) in rows {
            if self.resolve(&source, &target, wiki)?.as_deref() == Some(path) {
                let link = Backlink { title: stem(&source).to_owned(), path: source, sentence };
                if !found.contains(&link) {
                    found.push(link);
                }
            }
        }
        Ok(found)
    }

    /// True when no other file could be meant by the bare name.
    pub fn name_is_unique(&self, path: &str) -> Result<bool> {
        let others: i64 = self.db.query_row(
            "SELECT count(*) FROM files WHERE key = ?1 AND path <> ?2",
            [link_key(path), path.to_owned()],
            |r| r.get(0),
        )?;
        Ok(others == 0)
    }

    /// Open checkboxes with a date, up to and including `until`.
    pub fn dated_tasks(&self, until: &str) -> Result<Vec<DatedTask>> {
        let mut query = self.db.prepare(
            "SELECT path, line, tasks.text, done, due, time, repeats, source FROM tasks JOIN files ON files.id = tasks.file
             WHERE NOT done AND due IS NOT NULL AND due <= ?1 ORDER BY due, time IS NULL, time, path, line",
        )?;
        let rows = query.query_map([until], |r| {
            let path: String = r.get(0)?;
            let task = Checkbox {
                line: r.get(1)?,
                text: r.get(2)?,
                done: r.get(3)?,
                due: r.get(4)?,
                time: r.get(5)?,
                repeats: r.get(6)?,
                source: r.get(7)?,
            };
            Ok(DatedTask { title: stem(&path).to_owned(), path, task })
        })?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }
}

/// Text of a link to `to` written inside `from`, in the style of the link it replaces.
pub fn relative_link(from: &str, to: &str) -> String {
    let (mut base, target): (Vec<&str>, Vec<&str>) = (from.split('/').collect(), to.split('/').collect());
    base.pop();
    let shared = base.iter().zip(&target[..target.len() - 1]).take_while(|(a, b)| a == b).count();
    let mut parts = vec![".."; base.len() - shared];
    parts.extend(&target[shared..]);
    parts.join("/").replace('%', "%25").replace(' ', "%20").replace('(', "%28").replace(')', "%29")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn relative_links_climb_and_encode() {
        assert_eq!(relative_link("a/b/x.md", "a/c/Moja notatka.md"), "../c/Moja%20notatka.md");
        assert_eq!(relative_link("x.md", "y.md"), "y.md");
        assert_eq!(join("a/b/x.md", "../c/y.md").as_deref(), Some("a/c/y.md"));
        assert_eq!(join("x.md", "../y.md"), None);
    }
}
