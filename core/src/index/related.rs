//! What belongs together without a link: similar notes, and text in pictures.

use std::collections::{HashMap, HashSet};

use rusqlite::params;

use super::{Index, NoteSummary};
use crate::{
    error::Result,
    parse,
    text::fold,
    vault::{is_note, stem},
};

/// Words of a note that are compared. More would only add common ones.
const COMPARED: usize = 60;
/// Fewer words in common are a coincidence.
const SHARED: usize = 3;
/// Part of what a note says that has to be in the other one too.
const ENOUGH: f64 = 0.16;
const PICTURES: [&str; 7] = ["png", "jpg", "jpeg", "heic", "gif", "tiff", "webp"];

/// The part of a word that stays the same in its forms, which matters in Polish. `None` for words too short to compare.
fn root(word: &str) -> Option<String> {
    let length = word.chars().count();
    if length < 4 || word.chars().all(|c| c.is_ascii_digit()) {
        return None;
    }
    let kept = match length {
        ..=5 => 4,
        _ => length - 2,
    };
    Some(word.chars().take(kept).collect())
}

fn words(folded: &str) -> impl Iterator<Item = &str> {
    folded.split(|c: char| !c.is_alphanumeric()).filter(|w| !w.is_empty())
}

impl Index {
    /// Notes with a word that starts like this.
    fn with_root(&self, root: &str) -> Result<Vec<i64>> {
        let mut query = self.db.prepare_cached(
            "SELECT files.id FROM search JOIN files ON files.id = search.rowid
             WHERE search MATCH ?1 AND NOT board AND path NOT LIKE 'templates/%'",
        )?;
        let rows = query.query_map([format!("\"{root}\"*")], |r| r.get(0))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    fn count(&self) -> Result<usize> {
        Ok(self.db.query_row("SELECT count(*) FROM search", [], |r| r.get::<_, i64>(0))? as usize)
    }

    /// Notes about the same things that are not linked with this one yet, the closest first.
    pub fn similar(&self, path: &str, limit: u32) -> Result<Vec<NoteSummary>> {
        let Some(text) = self.text(path)? else { return Ok(Vec::new()) };
        let parsed = parse::parse(&text);
        let own: String = parsed.body.lines().map(parse::preview).collect::<Vec<_>>().join("\n");
        let own = fold(&format!("{}\n{}\n{own}", stem(path), parsed.heading.unwrap_or_default()));
        let mut counts: HashMap<String, u32> = HashMap::new();
        for found in words(&own).filter_map(root) {
            *counts.entry(found).or_default() += 1;
        }
        let mut roots: Vec<(String, u32)> = counts.into_iter().collect();
        roots.sort_by(|a, b| b.1.cmp(&a.1).then_with(|| b.0.len().cmp(&a.0.len())).then_with(|| a.0.cmp(&b.0)));

        let all = self.count()?;
        // A word in many notes says nothing about what they are about.
        let common = (all / 5).max(4);
        let mut total = 0.0;
        let mut scores: HashMap<i64, (f64, usize)> = HashMap::new();
        for (root, times) in roots.iter().take(COMPARED) {
            let notes = self.with_root(root)?;
            if notes.len() > common {
                continue;
            }
            let weight = f64::from(*times).sqrt() * (1.0 + all as f64 / notes.len().max(1) as f64).ln();
            total += weight;
            for note in notes {
                let score = scores.entry(note).or_default();
                *score = (score.0 + weight, score.1 + 1);
            }
        }
        let mut found: Vec<(i64, f64)> = scores
            .into_iter()
            .filter(|(_, (score, shared))| *shared >= SHARED && *score >= total * ENOUGH)
            .map(|(id, (score, _))| (id, score))
            .collect();
        found.sort_by(|a, b| b.1.total_cmp(&a.1).then_with(|| a.0.cmp(&b.0)));

        let mut known: HashSet<String> = self.backlinks(path)?.into_iter().map(|link| link.path).collect();
        for link in &parsed.links {
            known.extend(self.resolve(path, &link.target, link.wiki)?);
        }
        known.insert(path.to_owned());
        let mut notes = Vec::new();
        for (id, _) in found {
            if notes.len() == limit as usize {
                break;
            }
            let note = self.summary(id)?;
            if !known.contains(&note.path) {
                notes.push(note);
            }
        }
        Ok(notes)
    }

    // MARK: Text in pictures

    /// Pictures on this device whose text was not read since they changed.
    pub fn unread_pictures(&self, limit: u32) -> Result<Vec<String>> {
        let mut query = self.db.prepare(
            "SELECT files.path FROM files LEFT JOIN pictures ON pictures.path = files.path
                 AND pictures.modified_ms = files.modified_ms AND pictures.size = files.size
             WHERE pictures.path IS NULL AND files.modified_ms >= 0 AND NOT files.path LIKE '%.md'
             ORDER BY files.modified_ms DESC",
        )?;
        let mut found = Vec::new();
        for path in query.query_map([], |r| r.get::<_, String>(0))? {
            let path = path?;
            let extension = path.rsplit_once('.').map(|(_, extension)| extension.to_lowercase());
            if extension.is_some_and(|e| PICTURES.contains(&e.as_str())) {
                found.push(path);
                if found.len() == limit as usize {
                    break;
                }
            }
        }
        Ok(found)
    }

    /// An empty text also counts: the picture is not read again.
    pub fn set_picture_text(&self, path: &str, text: &str) -> Result<()> {
        self.db.execute("DELETE FROM picture_text WHERE rowid = (SELECT id FROM pictures WHERE path = ?1)", [path])?;
        self.db.execute("DELETE FROM pictures WHERE path = ?1", [path])?;
        let added = self.db.execute(
            "INSERT INTO pictures(path, modified_ms, size) SELECT path, modified_ms, size FROM files WHERE path = ?1",
            [path],
        )?;
        if added > 0 {
            let id = self.db.last_insert_rowid();
            self.db.execute("INSERT INTO picture_text(rowid, body) VALUES (?1, ?2)", params![id, fold(text)])?;
        }
        Ok(())
    }

    /// Notes that show a picture with all these words.
    pub(super) fn notes_with_pictures(&self, words: &[String], limit: usize) -> Result<Vec<NoteSummary>> {
        let wanted: Vec<String> = words.iter().map(|word| format!("\"{word}\"*")).collect();
        let mut query = self.db.prepare(
            "SELECT pictures.path FROM picture_text JOIN pictures ON pictures.id = picture_text.rowid
             JOIN files ON files.path = pictures.path WHERE picture_text MATCH ?1 ORDER BY rank LIMIT ?2",
        )?;
        let rows = query.query_map(params![wanted.join(" AND "), limit as i64], |r| r.get::<_, String>(0))?;
        let pictures: Vec<String> = rows.collect::<rusqlite::Result<_>>()?;
        let mut notes: Vec<NoteSummary> = Vec::new();
        for picture in pictures {
            for link in self.backlinks(&picture)? {
                if notes.iter().all(|note| note.path != link.path) {
                    let id = self.db.query_row("SELECT id FROM files WHERE path = ?1", [&link.path], |r| r.get(0))?;
                    notes.push(self.summary(id)?);
                }
            }
        }
        notes.retain(|note| is_note(&note.path));
        Ok(notes)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn forms_of_a_word_have_one_root() {
        for forms in [["budzet", "budzetu"], ["projekty", "projektow"], ["meeting", "meetings"]] {
            let (short, long) = (root(forms[0]).unwrap(), root(forms[1]).unwrap());
            assert!(long.starts_with(&short), "{forms:?}");
        }
        assert_eq!((root("ale"), root("2026")), (None, None));
    }
}
