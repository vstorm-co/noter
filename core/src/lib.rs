//! Rules shared by every Noter app. [`Noter`] is the only entry point.

#![cfg_attr(not(test), deny(clippy::unwrap_used, clippy::expect_used, clippy::panic))]

mod board;
mod error;
mod git;
mod history;
mod index;
mod merge;
mod parse;
mod task;
mod text;
mod trash;
mod vault;

use std::{
    collections::{BTreeMap, HashMap},
    path::Path,
    sync::{Mutex, MutexGuard, PoisonError},
};

pub use board::{Board, BoardCard, BoardColumn, BoardEdit};
pub use error::{NoterError, Result};
pub use git::{GitConflict, GitOutcome, GitStatus, Side};
pub use history::{Version, VersionReason};
pub use index::{Backlink, DatedTask, NoteSummary, TagCount};
pub use merge::{DiffLine, LineKind, MergeChunk};
pub use parse::{Checkbox, Property};
pub use task::{QuickTask, TaskChange};
pub use trash::TrashItem;

use history::History;
use index::{Index, relative_link, strip_md};
use vault::{ATTACHMENTS, TEMPLATES, Vault, is_note, safe_name, stem};

uniffi::setup_scaffolding!();

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum SaveOutcome {
    Saved,
    /// Someone else changed other lines; the file and the editor should now hold `text`.
    Merged {
        text: String,
    },
    /// Nothing was written. Save again with `on_disk` as the base once the user has decided.
    Conflict {
        on_disk: String,
        chunks: Vec<MergeChunk>,
    },
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct NoteInfo {
    pub properties: Vec<Property>,
    pub frontmatter_error: Option<String>,
    pub tags: Vec<String>,
    pub backlinks: Vec<Backlink>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct RenameReport {
    pub path: String,
    pub updated_notes: Vec<String>,
    /// Notes whose links could not be rewritten and still use the old name.
    pub failed_notes: Vec<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum ChangeKind {
    Added,
    Edited,
    Deleted,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct NoteChange {
    pub path: String,
    pub kind: ChangeKind,
    pub added_lines: u32,
    pub removed_lines: u32,
}

/// A note split so that properties can be shown apart from the text. Joining both gives the note.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct NoteParts {
    pub frontmatter: String,
    pub body: String,
}

#[uniffi::export]
pub fn split_note(text: String) -> NoteParts {
    let at = parse::body_start(&text);
    NoteParts { frontmatter: text[..at].to_owned(), body: text[at..].to_owned() }
}

/// What a phrase typed into the quick-add field means. None when it holds no task yet.
#[uniffi::export]
pub fn read_quick_task(input: String, today: String) -> Result<Option<QuickTask>> {
    Ok(task::quick(&input, task::iso_date(&today)?))
}

#[uniffi::export]
pub fn read_board(text: String) -> Board {
    board::read(&text)
}

/// The text of the board after one edit. It reaches the file through [`Noter::save`], like any other writing.
#[uniffi::export]
pub fn edit_board(text: String, edit: BoardEdit) -> Result<String> {
    board::apply(&text, &edit)
}

struct State {
    index: Index,
    history: History,
}

#[derive(uniffi::Object)]
pub struct Noter {
    vault: Vault,
    state: Mutex<State>,
    /// Network work must not block saving, so Git has its own lock.
    git: Mutex<()>,
}

#[uniffi::export]
impl Noter {
    /// `data_folder` holds the index and history and must be outside the vault.
    #[uniffi::constructor]
    pub fn open(vault_folder: String, data_folder: String) -> Result<Self> {
        let vault = Vault::open(Path::new(&vault_folder))?;
        let data = Path::new(&data_folder);
        std::fs::create_dir_all(data)?;
        if vault::canonical(data)?.starts_with(vault.root()) {
            return Err(NoterError::InvalidPath { path: data_folder });
        }
        let state =
            State { index: Index::open(&data.join("index.db"))?, history: History::open(&data.join("history.db"))? };
        let noter = Self { vault, state: Mutex::new(state), git: Mutex::new(()) };
        noter.refresh()?;
        Ok(noter)
    }

    /// Reads files changed by other programs and returns the notes that differ.
    pub fn refresh(&self) -> Result<Vec<String>> {
        let mut state = self.lock();
        let State { index, history } = &mut *state;
        let mut known: HashMap<String, (i64, u64)> =
            index.stamps()?.into_iter().map(|(path, modified, size)| (path, (modified, size))).collect();
        let files = self.vault.files()?;
        index.batch(|index| {
            let mut changed = Vec::new();
            for entry in &files {
                if known.remove(&entry.path) == Some((entry.modified_ms, entry.size)) {
                    continue;
                }
                if !is_note(&entry.path) {
                    index.put(entry, None)?;
                    continue;
                }
                let before = index.text(&entry.path)?;
                let now = match self.vault.read(&entry.path) {
                    Ok(text) => Some(text),
                    Err(NoterError::NotText { .. }) => None,
                    // Deleted between listing and reading; the next refresh removes it.
                    Err(NoterError::NotFound { .. }) => continue,
                    Err(error) => return Err(error),
                };
                if before != now {
                    if let Some(text) = &before {
                        history.keep(&entry.path, text, VersionReason::OutsideChange)?;
                    }
                    changed.push(entry.path.clone());
                }
                index.put(entry, now.as_deref())?;
            }
            for path in known.into_keys() {
                if let Some(text) = index.text(&path)? {
                    history.keep(&path, &text, VersionReason::OutsideChange)?;
                }
                index.remove(&path)?;
                if is_note(&path) {
                    changed.push(path);
                }
            }
            changed.sort();
            Ok(changed)
        })
    }

    pub fn notes(&self) -> Result<Vec<NoteSummary>> {
        self.lock().index.notes()
    }

    pub fn folders(&self) -> Result<Vec<String>> {
        self.vault.folders()
    }

    pub fn create_folder(&self, path: String) -> Result<()> {
        self.vault.create_folder(&path)
    }

    pub fn tags(&self) -> Result<Vec<TagCount>> {
        self.lock().index.tags()
    }

    pub fn search(&self, query: String, limit: u32) -> Result<Vec<NoteSummary>> {
        self.lock().index.search(&query, limit)
    }

    /// Open dated checkboxes up to an ISO date.
    pub fn dated_tasks(&self, until: String) -> Result<Vec<DatedTask>> {
        self.lock().index.dated_tasks(&until)
    }

    /// Completes the task whose line is `source`. A repeating task gets its next occurrence in the line above.
    pub fn complete_task(&self, path: String, line: u32, source: String, today: String) -> Result<TaskChange> {
        let today = task::iso_date(&today)?;
        self.change_task(path, line, source, |found| task::completed(found, today))
    }

    pub fn move_task(&self, path: String, line: u32, source: String, due: String) -> Result<TaskChange> {
        let due = task::iso_date(&due)?;
        self.change_task(path, line, source, |found| Ok(vec![task::moved(found, due)]))
    }

    /// Puts the lines back as they were: reopens a task, returns its date, removes the next occurrence.
    pub fn undo_task_change(&self, change: TaskChange) -> Result<()> {
        let mut state = self.lock();
        let now = self.vault.read(&change.path)?;
        let old = task::replace_lines(&now, change.line, &change.after, &[&change.before])
            .ok_or_else(|| NoterError::TaskChanged { path: change.path.clone() })?;
        self.replace(&mut state, &change.path, &now, &old, VersionReason::Edit)
    }

    /// Adds the task to the end of `Tasks.md`, which is created when missing. Returns its path.
    pub fn add_task(&self, task: QuickTask) -> Result<String> {
        let (path, line) = (task::TASKS_NOTE, task::quick_line(&task));
        let mut state = self.lock();
        match self.vault.read(path) {
            Ok(now) => {
                let end = task::line_end(&now);
                let gap = if now.is_empty() || now.ends_with('\n') { "" } else { end };
                self.replace(&mut state, path, &now, &format!("{now}{gap}{line}{end}"), VersionReason::Edit)?;
            }
            Err(NoterError::NotFound { .. }) => {
                self.vault.create(path, format!("{line}\n").as_bytes())?;
                self.reindex(&state, path)?;
            }
            Err(error) => return Err(error),
        }
        Ok(path.to_owned())
    }

    pub fn read(&self, path: String) -> Result<String> {
        self.vault.read(&path)
    }

    pub fn info(&self, path: String) -> Result<NoteInfo> {
        let parsed = parse::parse(&self.vault.read(&path)?);
        Ok(NoteInfo {
            properties: parsed.properties,
            frontmatter_error: parsed.frontmatter_error,
            tags: parsed.tags,
            backlinks: self.lock().index.backlinks(&path)?,
        })
    }

    /// `base` is the text the editor loaded; see "Rules that protect data" in the plan.
    pub fn save(&self, path: String, base: String, text: String) -> Result<SaveOutcome> {
        let mut state = self.lock();
        let on_disk = match self.vault.read(&path) {
            Ok(found) => found,
            Err(NoterError::NotFound { .. }) => {
                // Deleted elsewhere: unsaved writing wins, an untouched note stays deleted.
                if base != text {
                    self.vault.create(&path, text.as_bytes())?;
                    self.reindex(&state, &path)?;
                }
                return Ok(SaveOutcome::Saved);
            }
            Err(error) => return Err(error),
        };
        if text == on_disk {
            return Ok(SaveOutcome::Saved);
        }
        if on_disk == base {
            self.replace(&mut state, &path, &on_disk, &text, VersionReason::Edit)?;
            return Ok(SaveOutcome::Saved);
        }
        let chunks = merge::three_way(&base, &text, &on_disk);
        let Some(merged) = merge::clean(&chunks) else {
            // The user's text exists only in memory now; a crash must not lose it.
            state.history.keep(&path, &text, VersionReason::Unsaved)?;
            return Ok(SaveOutcome::Conflict { on_disk, chunks });
        };
        self.replace(&mut state, &path, &on_disk, &merged, VersionReason::BeforeMerge)?;
        Ok(SaveOutcome::Merged { text: merged })
    }

    /// Creates a note, with a number in the name when it is taken. Returns its path.
    pub fn create_note(&self, folder: String, title: String, template: Option<String>) -> Result<String> {
        self.create_file(&folder, &title, |path| match template {
            Some(template) => Ok(fill_template(&self.vault.read(&template)?, stem(path))),
            None => Ok(String::new()),
        })
    }

    /// Creates a board. The last column marks its cards as done. Returns its path.
    pub fn create_board(&self, folder: String, title: String, columns: Vec<String>) -> Result<String> {
        self.create_file(&folder, &title, |_| board::create(&columns))
    }

    /// What `[[ ]]` has to hold to mean this note: its name, or its path when the name is not unique.
    pub fn link_target(&self, path: String) -> Result<String> {
        let unique = self.lock().index.name_is_unique(&path)?;
        Ok(if unique { stem(&path) } else { strip_md(&path) }.to_owned())
    }

    pub fn templates(&self) -> Result<Vec<NoteSummary>> {
        let mut found = self.notes()?;
        found.retain(|n| n.readable && n.path.starts_with(TEMPLATES) && n.path[TEMPLATES.len()..].starts_with('/'));
        found.sort_by_key(|n| text::fold(&n.title));
        Ok(found)
    }

    /// Renames or moves a note and rewrites the links that pointed at it.
    pub fn rename_note(&self, path: String, folder: String, title: String) -> Result<RenameReport> {
        let name = safe_name(&title);
        if name.is_empty() || !is_note(&path) {
            return Err(NoterError::InvalidPath { path: title });
        }
        let target = if folder.is_empty() { format!("{name}.md") } else { format!("{folder}/{name}.md") };
        let mut state = self.lock();
        if target == path {
            return Ok(RenameReport { path, updated_notes: Vec::new(), failed_notes: Vec::new() });
        }
        let mut sources: Vec<String> = state.index.backlinks(&path)?.into_iter().map(|b| b.path).collect();
        sources.push(path.clone());
        sources.sort();
        sources.dedup();
        // Links are resolved while the old name still exists.
        let mut planned: BTreeMap<String, Vec<(parse::Link, String)>> = BTreeMap::new();
        let mut failed = Vec::new();
        for source in sources {
            let Ok(text) = self.vault.read(&source) else {
                failed.push(source);
                continue;
            };
            for link in parse::parse(&text).links {
                if let Some(meant) = state.index.resolve(&source, &link.target, link.wiki)? {
                    planned.entry(source.clone()).or_default().push((link, meant));
                }
            }
        }

        self.vault.rename(&path, &target)?;
        state.index.remove(&path)?;
        state.history.moved(&path, &target)?;
        self.reindex(&state, &target)?;

        let short = state.index.name_is_unique(&target)?;
        let mut updated = Vec::new();
        for (source, links) in planned {
            let place = if source == path { target.clone() } else { source.clone() };
            let old = self.vault.read(&place)?;
            let mut new = old.clone();
            for (link, meant) in links.iter().rev() {
                let to = if *meant == path { &target } else { meant };
                let text = if link.wiki {
                    if *meant != path {
                        continue;
                    }
                    let full = if short && !link.target.contains('/') { stem(to) } else { strip_md(to) };
                    if is_note(&link.target) { format!("{full}.md") } else { full.to_owned() }
                } else if *meant != path && source != path {
                    continue;
                } else {
                    relative_link(&place, to)
                };
                if new.get(link.range.clone()).is_some() {
                    new.replace_range(link.range.clone(), &text);
                }
            }
            if new == old {
                continue;
            }
            match self.replace(&mut state, &place, &old, &new, VersionReason::Edit) {
                Ok(()) if source != path => updated.push(place),
                Ok(()) => {}
                Err(_) => failed.push(place),
            }
        }
        Ok(RenameReport { path: target, updated_notes: updated, failed_notes: failed })
    }

    /// Path of the note or attachment a link in `from` means.
    pub fn resolve_link(&self, from: String, target: String, wiki: bool) -> Result<Option<String>> {
        self.lock().index.resolve(&from, &target, wiki)
    }

    /// Copies pasted or dropped data into `attachments/` and returns its path.
    pub fn add_attachment(&self, file_name: String, data: Vec<u8>) -> Result<String> {
        let name = safe_name(&file_name);
        if name.is_empty() || is_note(&name) {
            return Err(NoterError::InvalidPath { path: file_name });
        }
        let state = self.lock();
        let path = self.vault.free_path(&format!("{ATTACHMENTS}/{name}"))?;
        self.vault.create(&path, &data)?;
        state.index.put(&self.vault.entry(&path)?, None)?;
        Ok(path)
    }

    pub fn versions(&self, path: String) -> Result<Vec<Version>> {
        self.lock().history.list(&path)
    }

    /// What changed from the version to the note as it is now.
    pub fn version_diff(&self, path: String, id: i64) -> Result<Vec<DiffLine>> {
        let old = self.lock().history.text(&path, id)?;
        Ok(merge::diff(&old, &self.vault.read(&path)?))
    }

    /// Puts an earlier version back; the replaced text becomes a version too.
    pub fn restore_version(&self, path: String, id: i64) -> Result<()> {
        let mut state = self.lock();
        let old = state.history.text(&path, id)?;
        let now = self.vault.read(&path)?;
        self.replace(&mut state, &path, &now, &old, VersionReason::BeforeRestore)
    }

    pub fn delete(&self, path: String) -> Result<TrashItem> {
        let state = self.lock();
        let item = trash::delete(&self.vault, &path)?;
        state.index.remove(&path)?;
        Ok(item)
    }

    pub fn trash(&self) -> Result<Vec<TrashItem>> {
        trash::list(&self.vault)
    }

    pub fn trash_text(&self, id: String) -> Result<String> {
        trash::text(&self.vault, &id)
    }

    /// Returns the path, which has a number in it when the old one is taken.
    pub fn restore_from_trash(&self, id: String) -> Result<String> {
        let state = self.lock();
        let path = trash::restore(&self.vault, &id)?;
        self.reindex(&state, &path)?;
        Ok(path)
    }

    pub fn delete_forever(&self, id: String) -> Result<()> {
        trash::remove_forever(&self.vault, &id)
    }

    /// Call before a terminal tool starts.
    pub fn begin_agent_session(&self) -> Result<i64> {
        self.refresh()?;
        let mut state = self.lock();
        let notes = state.index.texts()?;
        state.history.checkpoint(&notes)
    }

    /// Everything that differs from the start of the session, whoever changed it.
    pub fn session_changes(&self, session: i64) -> Result<Vec<NoteChange>> {
        self.refresh()?;
        let state = self.lock();
        let mut before: BTreeMap<_, _> = state.history.checkpoint_notes(session)?.into_iter().collect();
        let mut changes = Vec::new();
        for (path, now) in state.index.texts()? {
            match before.remove(&path) {
                Some(old) if old == now => {}
                Some(old) => changes.push(change(path, ChangeKind::Edited, &old, &now)),
                None => changes.push(change(path, ChangeKind::Added, "", &now)),
            }
        }
        changes.extend(before.into_iter().map(|(path, old)| change(path, ChangeKind::Deleted, &old, "")));
        Ok(changes)
    }

    pub fn session_diff(&self, session: i64, path: String) -> Result<Vec<DiffLine>> {
        let state = self.lock();
        let old = session_text(&state, session, &path)?.unwrap_or_default();
        Ok(merge::diff(&old, &state.index.text(&path)?.unwrap_or_default()))
    }

    /// Returns one note to the start of the session. An added note goes to the trash.
    pub fn undo_session_change(&self, session: i64, path: String) -> Result<()> {
        let mut state = self.lock();
        let Some(old) = session_text(&state, session, &path)? else {
            trash::delete(&self.vault, &path)?;
            return state.index.remove(&path);
        };
        match self.vault.read(&path) {
            Ok(now) => self.replace(&mut state, &path, &now, &old, VersionReason::BeforeRestore),
            Err(NoterError::NotFound { .. }) => {
                self.vault.create(&path, old.as_bytes())?;
                self.reindex(&state, &path)
            }
            Err(error) => Err(error),
        }
    }

    pub fn git_status(&self) -> Result<GitStatus> {
        git::status(self.vault.root())
    }

    pub fn git_connect(&self, url: Option<String>) -> Result<()> {
        let _guard = self.git.lock().unwrap_or_else(PoisonError::into_inner);
        git::connect(self.vault.root(), url.as_deref())
    }

    pub fn git_sync(&self) -> Result<GitOutcome> {
        let _guard = self.git.lock().unwrap_or_else(PoisonError::into_inner);
        let outcome = git::sync(self.vault.root());
        self.refresh()?;
        outcome
    }

    pub fn git_conflicts(&self) -> Result<Vec<GitConflict>> {
        git::conflicts(self.vault.root())
    }

    pub fn git_resolve_with_text(&self, path: String, text: String) -> Result<()> {
        let _guard = self.git.lock().unwrap_or_else(PoisonError::into_inner);
        let now = self.vault.read(&path)?;
        self.replace(&mut self.lock(), &path, &now, &text, VersionReason::BeforeMerge)?;
        git::accept_file(self.vault.root(), &path)
    }

    pub fn git_resolve_with_side(&self, path: String, side: Side) -> Result<()> {
        let _guard = self.git.lock().unwrap_or_else(PoisonError::into_inner);
        git::choose_side(self.vault.root(), &path, side)?;
        self.refresh()?;
        Ok(())
    }

    pub fn git_abort_merge(&self) -> Result<()> {
        let _guard = self.git.lock().unwrap_or_else(PoisonError::into_inner);
        git::abort(self.vault.root())?;
        self.refresh()?;
        Ok(())
    }
}

impl Noter {
    fn lock(&self) -> MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }

    fn create_file(&self, folder: &str, title: &str, text: impl FnOnce(&str) -> Result<String>) -> Result<String> {
        let name = safe_name(title);
        let name = if name.is_empty() { "Untitled" } else { &name };
        let wanted = if folder.is_empty() { format!("{name}.md") } else { format!("{folder}/{name}.md") };
        let state = self.lock();
        let path = self.vault.free_path(&wanted)?;
        self.vault.create(&path, text(&path)?.as_bytes())?;
        self.reindex(&state, &path)?;
        Ok(path)
    }

    fn reindex(&self, state: &State, path: &str) -> Result<()> {
        let text = if is_note(path) { Some(self.vault.read(path)?) } else { None };
        state.index.put(&self.vault.entry(path)?, text.as_deref())
    }

    fn change_task(
        &self,
        path: String,
        line: u32,
        source: String,
        change: impl FnOnce(&Checkbox) -> Result<Vec<String>>,
    ) -> Result<TaskChange> {
        let mut state = self.lock();
        let now = self.vault.read(&path)?;
        let moved = || NoterError::TaskChanged { path: path.clone() };
        let lines = change(&task::find(&now, line, &source).ok_or_else(moved)?)?;
        let parts: Vec<&str> = lines.iter().map(String::as_str).collect();
        let new = task::replace_lines(&now, line, &source, &parts).ok_or_else(moved)?;
        self.replace(&mut state, &path, &now, &new, VersionReason::Edit)?;
        let (after, added_lines) = (lines.join(task::line_end(&now)), lines.len() as u32 - 1);
        Ok(TaskChange { path, line, before: source, after, added_lines })
    }

    /// History first, then the file, so the old text exists somewhere at every moment.
    fn replace(&self, state: &mut State, path: &str, old: &str, new: &str, reason: VersionReason) -> Result<()> {
        state.history.keep(path, old, reason)?;
        self.vault.write(path, new.as_bytes())?;
        self.reindex(state, path)
    }
}

fn session_text(state: &State, session: i64, path: &str) -> Result<Option<String>> {
    Ok(state.history.checkpoint_notes(session)?.into_iter().find(|(p, _)| p == path).map(|(_, text)| text))
}

fn change(path: String, kind: ChangeKind, old: &str, new: &str) -> NoteChange {
    let lines = merge::diff(old, new);
    let count = |wanted: LineKind| lines.iter().filter(|l| l.kind == wanted && !l.text.is_empty()).count() as u32;
    NoteChange { path, kind, added_lines: count(LineKind::Added), removed_lines: count(LineKind::Removed) }
}

fn fill_template(template: &str, title: &str) -> String {
    let now = jiff::ZonedDateTime::now();
    template
        .replace("{{date}}", &now.strftime("%Y-%m-%d").to_string())
        .replace("{{time}}", &now.strftime("%H:%M").to_string())
        .replace("{{title}}", title)
}
