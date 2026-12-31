//! A cache of the vault. It can be deleted at any time and is rebuilt from the files.

mod related;

use std::{
    collections::{BTreeMap, HashMap, HashSet},
    path::Path,
};

use rusqlite::{Connection, OptionalExtension, params};

use crate::{
    board,
    error::Result,
    parse::{self, Checkbox},
    property::{self, PropertyKind, STANDARD, TEMPLATE_FOR},
    text::fold,
    vault::{ATTACHMENTS, Entry, TEMPLATES, is_note, stem},
};

const SCHEMA_VERSION: i64 = 8;
const PREVIEW_CHARS: usize = 140;
/// Values of one property worth offering.
const SUGGESTED_VALUES: usize = 50;

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record, serde::Serialize)]
#[serde(rename_all = "camelCase")]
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
    /// Stays at the top of lists.
    pub pinned: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct TagCount {
    pub tag: String,
    pub notes: u32,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Backlink {
    pub path: String,
    pub title: String,
    pub sentence: String,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DatedTask {
    pub path: String,
    pub title: String,
    pub task: Checkbox,
}

/// A file in the vault that is not a note.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct VaultFile {
    pub path: String,
    pub modified_ms: i64,
    pub size: u64,
}

/// A property that notes use, or that Noter offers before they do.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct KnownProperty {
    pub name: String,
    pub kind: PropertyKind,
    pub notes: u32,
    /// The most used first.
    pub values: Vec<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum GraphKind {
    Note,
    Board,
    /// Named in a link, but not written yet.
    Missing,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct GraphNode {
    /// Empty when the note does not exist.
    pub path: String,
    pub title: String,
    pub kind: GraphKind,
    pub tags: Vec<String>,
}

/// Positions in the list of nodes.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct GraphLink {
    pub from: u32,
    pub to: u32,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct Graph {
    pub nodes: Vec<GraphNode>,
    pub links: Vec<GraphLink>,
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

/// The file a link means, out of those with its name: an exact path first, then the shortest one.
fn choose<'a>(paths: &'a [String], from: &str, target: &str, wiki: bool) -> Option<&'a String> {
    let same = |path: &str, wanted: &str| fold(strip_md(path)) == fold(strip_md(wanted));
    if !wiki {
        let joined = join(from, target)?;
        return paths.iter().find(|p| same(p, &joined));
    }
    if let Some(found) = paths.iter().find(|p| same(p, target)) {
        return Some(found);
    }
    if target.contains('/') {
        return None;
    }
    paths.iter().min_by_key(|p| (p.matches('/').count(), p.len(), (*p).clone()))
}

/// `photo.png`, but not `Plan 1.2`.
fn is_attachment(target: &str) -> bool {
    let extension = target.rsplit_once('.').map_or("", |(_, extension)| extension);
    !is_note(target)
        && (2..=5).contains(&extension.len())
        && extension.starts_with(|c: char| c.is_ascii_alphabetic())
        && extension.bytes().all(|b| b.is_ascii_alphanumeric())
}

/// Files that a note shows instead of only naming them.
pub fn is_shown(path: &str) -> bool {
    const SHOWN: [&str; 13] =
        ["png", "jpg", "jpeg", "gif", "heic", "webp", "tiff", "pdf", "m4a", "mp3", "wav", "aac", "flac"];
    path.rsplit_once('.').is_some_and(|(_, extension)| SHOWN.iter().any(|s| s.eq_ignore_ascii_case(extension)))
}

pub fn is_template(path: &str) -> bool {
    path.strip_prefix(TEMPLATES).is_some_and(|rest| rest.starts_with('/'))
}

/// How kinds are kept in the database.
const KINDS: [PropertyKind; 6] = [
    PropertyKind::Text,
    PropertyKind::List,
    PropertyKind::Date,
    PropertyKind::Number,
    PropertyKind::Checkbox,
    PropertyKind::Other,
];

fn stem_of_target(target: &str) -> &str {
    strip_md(target.rsplit('/').next().unwrap_or(target))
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
                 DROP TABLE IF EXISTS links; DROP TABLE IF EXISTS tasks; DROP TABLE IF EXISTS properties; DROP TABLE IF EXISTS files;
                 DROP TABLE IF EXISTS picture_text; DROP TABLE IF EXISTS pictures;
                 CREATE TABLE files(id INTEGER PRIMARY KEY, path TEXT NOT NULL UNIQUE, key TEXT NOT NULL,
                     modified_ms INTEGER NOT NULL, size INTEGER NOT NULL, text TEXT, preview TEXT NOT NULL,
                     board INTEGER NOT NULL, pinned INTEGER NOT NULL);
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
                 CREATE INDEX tasks_file ON tasks(file);
                 CREATE TABLE properties(file INTEGER NOT NULL REFERENCES files(id) ON DELETE CASCADE,
                     name TEXT NOT NULL, kind INTEGER NOT NULL, value TEXT);
                 CREATE INDEX properties_file ON properties(file);
                 CREATE TABLE pictures(id INTEGER PRIMARY KEY, path TEXT NOT NULL UNIQUE,
                     modified_ms INTEGER NOT NULL, size INTEGER NOT NULL);
                 CREATE VIRTUAL TABLE picture_text USING fts5(body, tokenize = 'unicode61 remove_diacritics 0');",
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
            "INSERT INTO files(path, key, modified_ms, size, text, preview, board, pinned) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)",
            params![
                entry.path,
                link_key(&entry.path),
                entry.modified_ms,
                entry.size as i64,
                text,
                preview,
                board,
                property::is_pinned(&parsed.properties)
            ],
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
        // Only what is worth offering for other notes.
        if !board && !is_template(&entry.path) {
            for property in parsed.properties.iter().filter(|p| p.name != property::PINNED) {
                let values: Vec<Option<&String>> =
                    if property.values.is_empty() { vec![None] } else { property.values.iter().map(Some).collect() };
                for value in values {
                    self.db.execute(
                        "INSERT INTO properties VALUES (?1, ?2, ?3, ?4)",
                        params![
                            id,
                            property.name,
                            KINDS.iter().position(|k| *k == property.kind).map(|k| k as i64),
                            value
                        ],
                    )?;
                }
            }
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

    pub fn preview(&self, path: &str) -> Result<String> {
        Ok(self.db.query_row("SELECT preview FROM files WHERE path = ?1", [path], |r| r.get(0))?)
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
            "SELECT path, preview, modified_ms, text IS NOT NULL, board, pinned FROM files WHERE id = ?1",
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
                    pinned: r.get(5)?,
                })
            },
        )?)
    }

    fn summaries(&self, sql: &str, args: impl rusqlite::Params) -> Result<Vec<NoteSummary>> {
        let mut query = self.db.prepare(sql)?;
        let ids: Vec<i64> = query.query_map(args, |r| r.get(0))?.collect::<rusqlite::Result<_>>()?;
        ids.into_iter().map(|id| self.summary(id)).collect()
    }

    /// Pinned ones first, then the newest.
    pub fn notes(&self) -> Result<Vec<NoteSummary>> {
        self.summaries(
            "SELECT id FROM files WHERE lower(path) LIKE '%.md' ORDER BY pinned DESC, modified_ms DESC, path",
            [],
        )
    }

    pub fn files(&self) -> Result<Vec<VaultFile>> {
        let mut query = self.db.prepare(
            "SELECT path, modified_ms, size FROM files WHERE lower(path) NOT LIKE '%.md' AND path NOT LIKE ?1 || '/%'
             ORDER BY modified_ms DESC, path",
        )?;
        let rows = query.query_map([ATTACHMENTS], |r| {
            Ok(VaultFile { path: r.get(0)?, modified_ms: r.get(1)?, size: r.get::<_, i64>(2)? as u64 })
        })?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    pub fn tags(&self) -> Result<Vec<TagCount>> {
        let mut query = self.db.prepare("SELECT min(tag), count(DISTINCT file) FROM tags GROUP BY key ORDER BY key")?;
        let rows = query.query_map([], |r| Ok(TagCount { tag: r.get(0)?, notes: r.get(1)? }))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// Words match by prefix, in notes and then in their pictures; `#tag` limits the result to that tag and the ones below it.
    pub fn search(&self, input: &str, limit: u32) -> Result<Vec<NoteSummary>> {
        let (mut groups, mut tags, mut words) = (Vec::new(), Vec::new(), Vec::new());
        for part in input.split_whitespace() {
            match part.strip_prefix('#') {
                Some(tag) if !tag.is_empty() => tags.push(fold(tag)),
                _ => {
                    for word in fold(part).split(|c: char| !c.is_alphanumeric()).filter(|w| !w.is_empty()) {
                        groups.push(self.word_group(word)?);
                        words.push(word.to_owned());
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
        let mut found = self.summaries(&sql, params![tags_json, limit, groups.join(" AND ")])?;
        let room = (limit as usize).saturating_sub(found.len());
        // A tag belongs to a note, not to what its pictures show.
        if tags.is_empty() && room > 0 {
            let shown = self.notes_with_pictures(&words, limit as usize)?;
            let new: Vec<_> = shown.into_iter().filter(|note| found.iter().all(|f| f.path != note.path)).collect();
            found.extend(new.into_iter().take(room));
        }
        Ok(found)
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

    /// Finds the file a link means.
    pub fn resolve(&self, from: &str, target: &str, wiki: bool) -> Result<Option<String>> {
        let mut query = self.db.prepare_cached("SELECT path FROM files WHERE key = ?1")?;
        let paths: Vec<String> = query.query_map([link_key(target)], |r| r.get(0))?.collect::<rusqlite::Result<_>>()?;
        Ok(choose(&paths, from, target, wiki).cloned())
    }

    /// Notes and the links between them. Templates and attachments are not part of it.
    pub fn graph(&self) -> Result<Graph> {
        let mut query = self.db.prepare("SELECT id, path, key, board FROM files ORDER BY path")?;
        let files: Vec<(i64, String, String, bool)> = query
            .query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)))?
            .collect::<rusqlite::Result<_>>()?;
        let mut tags: HashMap<i64, Vec<String>> = HashMap::new();
        for row in self.db.prepare("SELECT file, tag FROM tags")?.query_map([], |r| Ok((r.get(0)?, r.get(1)?)))? {
            let (file, tag) = row?;
            tags.entry(file).or_default().push(tag);
        }
        // Asking the database about each link would take seconds in a large vault.
        let mut by_key: HashMap<String, Vec<String>> = HashMap::new();
        let mut graph = Graph { nodes: Vec::new(), links: Vec::new() };
        let mut places: HashMap<String, u32> = HashMap::new();
        for (id, path, key, board) in files {
            by_key.entry(key).or_default().push(path.clone());
            if !is_note(&path) || is_template(&path) {
                continue;
            }
            places.insert(path.clone(), graph.nodes.len() as u32);
            graph.nodes.push(GraphNode {
                title: stem(&path).to_owned(),
                path,
                kind: if board { GraphKind::Board } else { GraphKind::Note },
                tags: tags.remove(&id).unwrap_or_default(),
            });
        }
        let mut query = self.db.prepare(
            "SELECT files.path, target, links.key, wiki FROM links JOIN files ON files.id = links.file ORDER BY files.path, links.rowid",
        )?;
        let links: Vec<(String, String, String, bool)> = query
            .query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)))?
            .collect::<rusqlite::Result<_>>()?;
        let (mut missing, mut seen) = (HashMap::new(), HashSet::new());
        for (source, target, key, wiki) in links {
            let Some(&from) = places.get(&source) else { continue };
            let to = match choose(by_key.get(&key).map_or(&[], Vec::as_slice), &source, &target, wiki) {
                Some(path) => places.get(path).copied(),
                None if is_attachment(&target) => None,
                None => Some(*missing.entry(key).or_insert_with(|| {
                    let title = stem_of_target(&target).to_owned();
                    graph.nodes.push(GraphNode {
                        path: String::new(),
                        title,
                        kind: GraphKind::Missing,
                        tags: Vec::new(),
                    });
                    graph.nodes.len() as u32 - 1
                })),
            };
            if let Some(to) = to.filter(|to| *to != from)
                && seen.insert((from, to))
            {
                graph.links.push(GraphLink { from, to });
            }
        }
        Ok(graph)
    }

    /// Properties to offer: the standard ones and those in use, each with its values.
    pub fn known_properties(&self) -> Result<Vec<KnownProperty>> {
        #[derive(Default)]
        struct Use {
            notes: HashSet<i64>,
            kinds: BTreeMap<i64, u32>,
            values: HashMap<String, u32>,
        }
        let mut uses: BTreeMap<String, Use> = BTreeMap::new();
        let mut query = self.db.prepare("SELECT file, name, kind, value FROM properties")?;
        for row in query.query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)))? {
            let (file, name, kind, value): (i64, String, i64, Option<String>) = row?;
            // `createdAt` in one note and `created` in another are the same property.
            let name = property::standard_name(&name).map_or(name, str::to_owned);
            let found = uses.entry(name).or_default();
            found.notes.insert(file);
            if let Some(value) = value.filter(|v| !v.is_empty()) {
                *found.kinds.entry(kind).or_default() += 1;
                *found.values.entry(value).or_default() += 1;
            }
        }
        for (name, _) in STANDARD {
            uses.entry(name.to_owned()).or_default();
        }
        let mut known = Vec::new();
        for (name, found) in uses {
            let used =
                found.kinds.iter().max_by_key(|(_, count)| **count).and_then(|(kind, _)| KINDS.get(*kind as usize));
            let kind = used.copied().unwrap_or_else(|| property::kind_of(&name));
            let mut values: Vec<(String, u32)> = match kind {
                PropertyKind::Text | PropertyKind::List | PropertyKind::Number => found.values.into_iter().collect(),
                _ => Vec::new(),
            };
            values.sort_by(|a, b| b.1.cmp(&a.1).then_with(|| fold(&a.0).cmp(&fold(&b.0))));
            let values = if name == property::TAGS {
                // Tags written in the text count as well.
                self.tags()?.into_iter().map(|t| t.tag).collect()
            } else {
                values.into_iter().take(SUGGESTED_VALUES).map(|(value, _)| value).collect()
            };
            known.push(KnownProperty { name, kind, notes: found.notes.len() as u32, values });
        }
        let order = |name: &str| STANDARD.iter().position(|(n, _)| *n == name).unwrap_or(STANDARD.len());
        known.sort_by(|a, b| b.notes.cmp(&a.notes).then_with(|| order(&a.name).cmp(&order(&b.name))));
        Ok(known)
    }

    /// All values of one property.
    pub fn values_of(&self, name: &str) -> Result<Vec<String>> {
        let mut query = self.db.prepare("SELECT value FROM properties WHERE name = ?1 AND value IS NOT NULL")?;
        let rows = query.query_map([name], |r| r.get(0))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// Folder and template, for every folder that has one. The main folder is empty text.
    pub fn folder_templates(&self) -> Result<Vec<(String, String)>> {
        let mut query = self
            .db
            .prepare("SELECT path, text FROM files WHERE path LIKE 'templates/%' AND instr(text, ?1) ORDER BY path")?;
        let rows = query.query_map([TEMPLATE_FOR], |r| Ok((r.get(0)?, r.get(1)?)))?;
        let mut found = Vec::new();
        for row in rows {
            let (path, text): (String, String) = row?;
            for property in property::read(&text).properties.into_iter().filter(|p| p.name == TEMPLATE_FOR) {
                found.extend(property.values.iter().map(|f| (f.trim_matches('/').to_owned(), path.clone())));
            }
        }
        Ok(found)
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
