//! What happened in some days and what is left from them.

use super::{DatedTask, Index, NoteSummary};
use crate::{error::Result, task, vault::stem};

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FinishedTask {
    pub path: String,
    pub title: String,
    pub text: String,
    /// ISO date of completion.
    pub on: String,
}

/// Checkboxes without a date in one note.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct LooseTasks {
    pub path: String,
    pub title: String,
    pub tasks: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct Review {
    /// Newest first.
    pub finished: Vec<FinishedTask>,
    /// Still open although their day has passed.
    pub late: Vec<DatedTask>,
    /// Open checkboxes without a date in notes that changed in these days: nothing else would remind of them.
    pub loose: Vec<LooseTasks>,
    /// Notes that changed in these days, newest first.
    pub notes: Vec<NoteSummary>,
}

impl Index {
    /// `from` and `to` are ISO dates, both included. `changed` holds the same days as milliseconds, the end excluded.
    pub fn review(&self, from: &str, to: &str, changed: (i64, i64), yesterday: &str) -> Result<Review> {
        let mut query = self.db.prepare(
            "SELECT path, tasks.text, source FROM tasks JOIN files ON files.id = tasks.file
             WHERE done AND source LIKE '%✅%' ORDER BY path, line",
        )?;
        let mut finished = Vec::new();
        for row in query.query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))? {
            let (path, text, source): (String, String, String) = row?;
            if let Some(on) = task::finished_on(&source).filter(|on| (from..=to).contains(&on.as_str())) {
                finished.push(FinishedTask { title: stem(&path).to_owned(), path, text, on });
            }
        }
        // The order inside a day stays the one of the notes.
        finished.sort_by(|a, b| b.on.cmp(&a.on));

        let notes = self.summaries(
            "SELECT id FROM files WHERE text IS NOT NULL AND NOT board AND path NOT LIKE 'templates/%'
             AND modified_ms >= ?1 AND modified_ms < ?2 ORDER BY modified_ms DESC, path",
            [changed.0, changed.1],
        )?;
        let mut open = self.db.prepare(
            "SELECT tasks.text FROM tasks JOIN files ON files.id = tasks.file
             WHERE path = ?1 AND NOT done AND due IS NULL AND trim(tasks.text) <> '' ORDER BY line",
        )?;
        let mut loose = Vec::new();
        for note in &notes {
            let tasks: Vec<String> = open.query_map([&note.path], |r| r.get(0))?.collect::<rusqlite::Result<_>>()?;
            if !tasks.is_empty() {
                loose.push(LooseTasks { path: note.path.clone(), title: note.title.clone(), tasks });
            }
        }
        Ok(Review { finished, late: self.dated_tasks(yesterday)?, loose, notes })
    }
}
