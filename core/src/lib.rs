//! Rules shared by every Noter app. [`Noter`] is the only entry point.

#![cfg_attr(not(test), deny(clippy::unwrap_used, clippy::expect_used, clippy::panic))]

mod address;
mod board;
mod error;
mod git;
mod history;
mod import;
mod index;
mod merge;
mod parse;
mod property;
mod sync;
mod task;
mod text;
mod trash;
mod vault;

use std::{
    collections::{BTreeMap, HashMap},
    path::{Path, PathBuf},
    sync::{Mutex, MutexGuard, PoisonError},
};

pub use board::{Board, BoardCard, BoardColumn, BoardEdit};
pub use error::{NoterError, Result};
pub use git::{GitConflict, GitOutcome, GitStatus, Side};
pub use history::{Version, VersionReason};
pub use import::{ForeignFile, ForeignNote};
pub use index::{
    Backlink, DatedTask, Graph, GraphKind, GraphLink, GraphNode, KnownProperty, NoteSummary, TagCount, VaultFile,
};
pub use merge::{DiffLine, LineKind, MergeChunk};
pub use parse::Checkbox;
pub use property::{NoteProperties, Property, PropertyEdit, PropertyKind};
pub use sync::{
    PairingCode, PairingRequest, SkipReason, SkippedFile, SyncCreated, SyncDevice, SyncOutcome, SyncProblem,
    SyncReport, SyncState, SyncStatus,
};
pub use task::{QuickPhrase, QuickTask, TaskChange, TypedDate};
pub use trash::TrashItem;

use history::History;
use index::{Index, is_shown, is_template, relative_link, strip_md};
use vault::{ATTACHMENTS, Entry, Vault, canonical, file_name, is_note, safe_name, stem};

/// The time of a note that is not downloaded, so that any real file differs from it.
const UNKNOWN_TIME: i64 = -1;

uniffi::setup_scaffolding!();

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum, serde::Serialize)]
#[serde(tag = "kind", rename_all = "camelCase", rename_all_fields = "camelCase")]
pub enum SaveOutcome {
    Saved,
    /// The file holds more than was sent: other lines changed on disk, or the date of the last change was brought up
    /// to today. The editor should now hold `text`.
    Merged {
        text: String,
    },
    /// Nothing was written. Save again with `on_disk` as the base once the user has decided.
    Conflict {
        on_disk: String,
        chunks: Vec<MergeChunk>,
    },
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct NoteInfo {
    pub tags: Vec<String>,
    pub backlinks: Vec<Backlink>,
    pub words: u32,
    pub characters: u32,
    /// How long reading takes, at 200 words a minute.
    pub minutes: u32,
}

/// What a new note starts with.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum, serde::Deserialize)]
#[serde(tag = "kind", rename_all = "camelCase", rename_all_fields = "camelCase")]
pub enum NewNote {
    /// The template of its folder or of the nearest folder above, if there is one.
    OfFolder,
    Empty,
    FromTemplate {
        path: String,
    },
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct FolderTemplate {
    /// Empty for the main folder, whose template serves every folder without its own.
    pub folder: String,
    pub template: String,
}

/// A note linked from a card.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CardNote {
    /// As written in the link.
    pub target: String,
    pub path: String,
    pub preview: String,
    pub properties: Vec<Property>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record, serde::Serialize)]
#[serde(rename_all = "camelCase")]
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
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct NoteParts {
    pub frontmatter: String,
    pub body: String,
}

#[uniffi::export]
pub fn split_note(text: String) -> NoteParts {
    let at = parse::body_start(&text);
    NoteParts { frontmatter: text[..at].to_owned(), body: text[at..].to_owned() }
}

/// Properties of a note, or of only its frontmatter.
#[uniffi::export]
pub fn read_properties(text: String) -> NoteProperties {
    property::read(&text)
}

/// The text after one edit of its properties. Lines of other properties stay as they were.
#[uniffi::export]
pub fn edit_property(text: String, edit: PropertyEdit) -> Result<String> {
    property::edit(&text, &edit)
}

/// What a phrase typed as a quick task says. None when it holds no text yet.
#[uniffi::export]
pub fn read_quick_phrase(input: String, today: String) -> Result<Option<QuickPhrase>> {
    Ok(task::quick(&input, task::iso_date(&today)?))
}

/// The date for a word such as `@tomorrow` or `@jutro` that ends at this column of the line, counted in UTF-16. None when
/// the word is something else.
#[uniffi::export]
pub fn read_typed_date(line: String, column: u32, today: String) -> Result<Option<TypedDate>> {
    Ok(task::typed_date(&line, column, task::iso_date(&today)?))
}

/// What is still to do in a note, without dates and other fields.
#[uniffi::export]
pub fn open_tasks(text: String) -> Vec<String> {
    let tasks = parse::parse(&text).tasks;
    let open = tasks.iter().filter(|task| !task.done).map(|task| parse::task_name(&task.text).to_owned());
    open.filter(|name| !name.is_empty()).collect()
}

#[uniffi::export]
pub fn tasks_note() -> String {
    task::TASKS_NOTE.to_owned()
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
    /// Notes whose newest content is not on this device yet, from the last refresh.
    waiting: Vec<String>,
}

#[derive(uniffi::Object)]
pub struct Noter {
    vault: Vault,
    state: Mutex<State>,
    /// Network work must not block saving, so Git has its own lock.
    git: Mutex<()>,
    sync: sync::Sync,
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
        let state = State {
            index: Index::open(&data.join("index.db"))?,
            history: History::open(&data.join("history.db"))?,
            waiting: Vec::new(),
        };
        let noter =
            Self { vault, state: Mutex::new(state), git: Mutex::new(()), sync: sync::Sync::new(data.to_owned()) };
        noter.refresh()?;
        Ok(noter)
    }

    /// Reads files changed by other programs and returns the notes that differ.
    pub fn refresh(&self) -> Result<Vec<String>> {
        let mut state = self.lock();
        let State { index, history, waiting } = &mut *state;
        waiting.clear();
        let mut known: HashMap<String, (i64, u64)> =
            index.stamps()?.into_iter().map(|(path, modified, size)| (path, (modified, size))).collect();
        let files = self.vault.files()?;
        index.batch(|index| {
            let mut changed = Vec::new();
            for entry in &files {
                let stamp = known.remove(&entry.path);
                if stamp == Some((entry.modified_ms, entry.size)) {
                    continue;
                }
                // What is known about the note stays until the new content arrives. It is not a deletion.
                let mut wait = || -> Result<()> {
                    if is_note(&entry.path) {
                        waiting.push(entry.path.clone());
                    }
                    match stamp {
                        Some(_) => Ok(()),
                        None => {
                            index.put(&Entry { modified_ms: UNKNOWN_TIME, path: entry.path.clone(), ..*entry }, None)
                        }
                    }
                };
                if !entry.downloaded {
                    wait()?;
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
                    Err(NoterError::NotDownloaded { .. }) => {
                        wait()?;
                        continue;
                    }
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

    /// Notes that a sync service has not downloaded yet, by path, as of the last refresh. The app asks the system for them.
    pub fn waiting_notes(&self) -> Vec<String> {
        let mut waiting = self.lock().waiting.clone();
        // Each file system lists files in its own order.
        waiting.sort();
        waiting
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

    /// Moves a task to a day and an hour. Without `time` it is for the whole day.
    pub fn schedule_task(
        &self,
        path: String,
        line: u32,
        source: String,
        due: String,
        time: Option<String>,
    ) -> Result<TaskChange> {
        let due = task::iso_date(&due)?;
        let time = time.map(|t| task::clock(&t).ok_or(NoterError::InvalidDate { text: t })).transpose()?;
        self.change_task(path, line, source, |found| Ok(vec![task::scheduled(found, due, time.as_deref())]))
    }

    /// Notes about the same things that are not linked with this one.
    pub fn similar_notes(&self, path: String, limit: u32) -> Result<Vec<NoteSummary>> {
        self.lock().index.similar(&path, limit)
    }

    /// Pictures whose text the app has not read yet. What it finds goes to [`Noter::set_picture_text`].
    pub fn unread_pictures(&self, limit: u32) -> Result<Vec<String>> {
        self.lock().index.unread_pictures(limit)
    }

    /// Lets a search find the notes with this picture. The file does not change.
    pub fn set_picture_text(&self, path: String, text: String) -> Result<()> {
        self.lock().index.set_picture_text(&path, &text)
    }

    /// What was imported before, as [`ForeignNote::source`].
    pub fn imported(&self) -> Result<Vec<String>> {
        self.lock().index.values_of(import::SOURCE)
    }

    /// Writes a note from another app with its pictures and files. Returns its path, or None when it is here already.
    pub fn import_note(&self, note: ForeignNote) -> Result<Option<String>> {
        if self.imported()?.contains(&note.source) {
            return Ok(None);
        }
        let import::Converted { mut text, pictures } = import::markdown(&note.html, &note.title);
        let name = safe_name(&note.title);
        let name = if name.is_empty() { "Untitled" } else { &name };
        for picture in pictures {
            let path = self.add_attachment(format!("{name}.{}", picture.extension), picture.data)?;
            text = text.replace(&picture.mark, &format!("![[{}]]", path.rsplit('/').next().unwrap_or(&path)));
        }
        for file in note.files {
            let path = self.add_attachment(file.name, file.data)?;
            let gap = if text.is_empty() {
                ""
            } else {
                "
"
            };
            text = format!(
                "{text}{gap}![[{}]]
",
                path.rsplit('/').next().unwrap_or(&path)
            );
        }
        let day = |ms: i64| -> Result<jiff::civil::Date> {
            let time =
                jiff::Timestamp::from_millisecond(ms).map_err(|_| NoterError::InvalidDate { text: ms.to_string() })?;
            Ok(time.to_zoned_datetime(jiff::tz::TimeZone::system()).date())
        };
        for (name, value) in [
            (property::CREATED, day(note.created_ms)?.to_string()),
            (property::UPDATED, day(note.modified_ms)?.to_string()),
            (import::SOURCE, note.source),
        ] {
            text =
                property::edit(&text, &PropertyEdit::Set { name: name.to_owned(), values: vec![value], list: false })?;
        }
        let folder: Vec<String> = note.folder.split('/').map(safe_name).filter(|part| !part.is_empty()).collect();
        let path = self.create_file(&folder.join("/"), name, |_| Ok(text))?;
        let modified = std::time::UNIX_EPOCH + std::time::Duration::from_millis(note.modified_ms.max(0) as u64);
        self.vault.set_modified(&path, modified)?;
        self.reindex(&self.lock(), &path)?;
        Ok(Some(path))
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
        let text = self.vault.read(&path)?;
        let (words, characters) = parse::length(&text);
        let (tags, backlinks) = (parse::parse(&text).tags, self.lock().index.backlinks(&path)?);
        Ok(NoteInfo { tags, backlinks, words, characters, minutes: words.div_ceil(200) })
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
            let stamped = if is_template(&path) { None } else { property::stamped(&base, &text, today()) };
            self.replace(&mut state, &path, &on_disk, stamped.as_ref().unwrap_or(&text), VersionReason::Edit)?;
            return Ok(stamped.map_or(SaveOutcome::Saved, |text| SaveOutcome::Merged { text }));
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

    /// Brings a version that a sync service set aside back into the note. The service does not say what both versions
    /// came from, so only lines that one of them has more are merged. `other` is kept in the history first.
    pub fn merge_version(&self, path: String, other: String) -> Result<SaveOutcome> {
        let mut state = self.lock();
        let on_disk = self.vault.read(&path)?;
        if other == on_disk {
            return Ok(SaveOutcome::Saved);
        }
        state.history.keep(&path, &other, VersionReason::Unsaved)?;
        let chunks = merge::two_way(&on_disk, &other);
        let Some(merged) = merge::clean(&chunks) else {
            return Ok(SaveOutcome::Conflict { on_disk, chunks });
        };
        if merged != on_disk {
            self.replace(&mut state, &path, &on_disk, &merged, VersionReason::BeforeMerge)?;
        }
        Ok(SaveOutcome::Merged { text: merged })
    }

    /// Creates a note, with a number in the name when it is taken. Returns its path.
    /// `standard` adds the standard properties that its template does not have.
    pub fn create_note(&self, folder: String, title: String, start: NewNote, standard: bool) -> Result<String> {
        let template = match start {
            NewNote::Empty => None,
            NewNote::FromTemplate { path } => Some(path),
            NewNote::OfFolder => self.template_of(&folder)?,
        };
        self.create_file(&folder, &title, |path| {
            let text = match &template {
                Some(template) => fill_template(&self.vault.read(template)?, stem(path)),
                None => String::new(),
            };
            Ok(if standard && !is_template(path) { property::with_standard(text, today()) } else { text })
        })
    }

    pub fn folder_templates(&self) -> Result<Vec<FolderTemplate>> {
        let found = self.lock().index.folder_templates()?;
        Ok(found.into_iter().map(|(folder, template)| FolderTemplate { folder, template }).collect())
    }

    /// Kept in the properties of the template, so that it goes wherever the notes go. None takes the template away.
    pub fn set_folder_template(&self, folder: String, template: Option<String>) -> Result<()> {
        let mut state = self.lock();
        let all = state.index.folder_templates()?;
        let mut paths: Vec<&String> = all.iter().filter(|(f, _)| *f == folder).map(|(_, path)| path).collect();
        paths.extend(template.iter().filter(|path| is_template(path)));
        paths.sort();
        paths.dedup();
        for path in paths {
            let mut folders: Vec<&str> =
                all.iter().filter(|(f, p)| p == path && *f != folder).map(|(f, _)| f.as_str()).collect();
            if template.as_ref() == Some(path) {
                folders.push(&folder);
            }
            let name = property::TEMPLATE_FOR.to_owned();
            let edit = if folders.is_empty() {
                PropertyEdit::Remove { name }
            } else {
                let values = folders.iter().map(|f| if f.is_empty() { "/" } else { f }.to_owned()).collect();
                PropertyEdit::Set { name, values, list: true }
            };
            let old = self.vault.read(path)?;
            let new = property::edit(&old, &edit)?;
            self.replace(&mut state, path, &old, &new, VersionReason::Edit)?;
        }
        Ok(())
    }

    /// Kept in the properties of the note, so that it is pinned on every device.
    pub fn set_pinned(&self, path: String, pinned: bool) -> Result<()> {
        let mut state = self.lock();
        let name = property::PINNED.to_owned();
        let edit = if pinned {
            PropertyEdit::Set { name, values: vec!["true".to_owned()], list: false }
        } else {
            PropertyEdit::Remove { name }
        };
        let old = self.vault.read(&path)?;
        let new = property::edit(&old, &edit)?;
        if new == old { Ok(()) } else { self.replace(&mut state, &path, &old, &new, VersionReason::Edit) }
    }

    /// Adds a tag to the properties of a note, or takes it away. Returns whether the note changed: a tag that is already
    /// there, also in the text, is not written again.
    pub fn set_tag(&self, path: String, tag: String, on: bool) -> Result<bool> {
        let mut state = self.lock();
        let old = self.vault.read(&path)?;
        let new = property::with_tag(&old, &tag, on)?;
        if new == old {
            return Ok(false);
        }
        self.replace(&mut state, &path, &old, &new, VersionReason::Edit)?;
        Ok(true)
    }

    /// The address that opens this note from another app.
    pub fn note_address(&self, path: String) -> String {
        address::of(&path)
    }

    /// The note that an address from another app means. Nothing outside of the notes can be reached this way.
    pub fn note_at(&self, address: String) -> Result<Option<String>> {
        let notes = self.notes()?;
        Ok(address::find(&address, notes.iter().map(|n| n.path.as_str())).map(str::to_owned))
    }

    /// Properties to offer while writing them.
    pub fn known_properties(&self) -> Result<Vec<KnownProperty>> {
        self.lock().index.known_properties()
    }

    /// What a property of this note starts with when it is added: the dates of its file.
    pub fn first_value(&self, path: String, name: String) -> Result<Vec<String>> {
        let (created, modified) = self.vault.dates(&path)?;
        let day = |time: std::time::SystemTime| {
            let time = jiff::Timestamp::try_from(time).map_err(|e| NoterError::Io { detail: e.to_string() })?;
            Ok(vec![time.to_zoned_datetime(jiff::tz::TimeZone::system()).date().to_string()])
        };
        match property::standard_name(&name) {
            Some(property::CREATED) => day(created),
            Some(property::UPDATED) => day(modified),
            _ => Ok(Vec::new()),
        }
    }

    pub fn graph(&self) -> Result<Graph> {
        self.lock().index.graph()
    }

    /// The notes that links in `from` lead to. Links to anything else are left out.
    pub fn card_notes(&self, from: String, targets: Vec<String>) -> Result<Vec<CardNote>> {
        let state = self.lock();
        let mut found = Vec::new();
        for target in targets {
            let Some(path) = state.index.resolve(&from, &target, true)?.filter(|path| is_note(path)) else { continue };
            let Some(text) = state.index.text(&path)? else { continue };
            let properties = property::read(&text).properties;
            found.push(CardNote { target, preview: state.index.preview(&path)?, path, properties });
        }
        Ok(found)
    }

    /// Creates a board. The last column marks its cards as done. Returns its path.
    pub fn create_board(&self, folder: String, title: String, columns: Vec<String>) -> Result<String> {
        self.create_file(&folder, &title, |_| board::create(&columns))
    }

    /// What `[[ ]]` has to hold to mean this note: its name, or its path when the name is not unique.
    pub fn link_target(&self, path: String) -> Result<String> {
        let unique = self.lock().index.name_is_unique(&path)?;
        // `[[photo]]` would be a note.
        let name = if is_note(&path) { stem(&path) } else { file_name(&path) };
        Ok(if unique { name } else { strip_md(&path) }.to_owned())
    }

    pub fn templates(&self) -> Result<Vec<NoteSummary>> {
        let mut found = self.notes()?;
        found.retain(|n| n.readable && is_template(&n.path));
        found.sort_by_key(|n| text::fold(&n.title));
        Ok(found)
    }

    /// Renames or moves a note or a file and rewrites the links that pointed at it. A file keeps its extension.
    pub fn rename_note(&self, path: String, folder: String, title: String) -> Result<RenameReport> {
        let name = safe_name(&title);
        if name.is_empty() {
            return Err(NoterError::InvalidPath { path: title });
        }
        let name = file_name(&path).strip_prefix(stem(&path)).map_or(name.clone(), |extension| name + extension);
        let target = if folder.is_empty() { name } else { format!("{folder}/{name}") };
        let mut state = self.lock();
        if target == path {
            return Ok(RenameReport { path, updated_notes: Vec::new(), failed_notes: Vec::new() });
        }
        self.vault.require_downloaded(&path)?;
        let mut sources: Vec<String> = state.index.backlinks(&path)?.into_iter().map(|b| b.path).collect();
        // Its own links may be relative to where it is.
        sources.extend(is_note(&path).then(|| path.clone()));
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
                    let bare = if is_note(to) { stem(to) } else { file_name(to) };
                    let full = if short && !link.target.contains('/') { bare } else { strip_md(to) };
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

    /// Copies a file from the disk into a folder of the vault. Markdown becomes a note. A folder comes with everything
    /// visible in it. Returns the new paths; nothing is replaced.
    pub fn add_file(&self, source: String, folder: String) -> Result<Vec<String>> {
        let source = PathBuf::from(source);
        let name = safe_name(&source.file_name().unwrap_or_default().to_string_lossy());
        if name.is_empty() {
            return Err(NoterError::InvalidPath { path: source.display().to_string() });
        }
        let wanted = if folder.is_empty() { name } else { format!("{folder}/{name}") };
        if source.is_dir() {
            // Its copy would be copied too, without end.
            if canonical(&source)?.starts_with(self.vault.root()) || self.vault.root().starts_with(canonical(&source)?)
            {
                return Err(NoterError::InvalidPath { path: source.display().to_string() });
            }
            let target = self.vault.free_path(&wanted)?;
            self.vault.create_folder(&target)?;
            let mut added = Vec::new();
            for entry in std::fs::read_dir(&source)? {
                let entry = entry?;
                if entry.file_type()?.is_symlink() || entry.file_name().to_string_lossy().starts_with('.') {
                    continue;
                }
                added.extend(self.add_file(entry.path().display().to_string(), target.clone())?);
            }
            return Ok(added);
        }
        let state = self.lock();
        let path = self.vault.free_path(&wanted)?;
        self.vault.copy_in(&source, &path)?;
        self.reindex_any(&state, &path)?;
        Ok(vec![path])
    }

    /// Brings a file from the disk to a note and returns the text that shows it there: a picture, a PDF or sound in the note,
    /// any other file as a link. The same file is not copied twice.
    pub fn attach_file(&self, source: String, note: String) -> Result<String> {
        let file = PathBuf::from(&source);
        let name = safe_name(&file.file_name().unwrap_or_default().to_string_lossy());
        if !file.is_file() || name.is_empty() {
            return Err(NoterError::NotFound { path: source });
        }
        let place = format!("{ATTACHMENTS}/{name}");
        let path = if let Some(path) = self.vault.inside(&file) {
            path
        } else if is_note(&name) {
            let folder = note.rsplit_once('/').map_or("", |(folder, _)| folder);
            self.add_file(source, folder.to_owned())?.remove(0)
        } else if self.vault.exists(&place) && self.vault.same_content(&place, &file)? {
            place
        } else {
            self.add_file(source, ATTACHMENTS.to_owned())?.remove(0)
        };
        self.link_to(path)
    }

    /// The link that shows a file in a note.
    pub fn link_to(&self, path: String) -> Result<String> {
        let shown = is_shown(&path);
        Ok(format!("{}[[{}]]", if shown { "!" } else { "" }, self.link_target(path)?))
    }

    /// Files that are not notes, except those that belong to notes, newest first.
    pub fn files(&self) -> Result<Vec<VaultFile>> {
        self.lock().index.files()
    }

    /// Writes a copy of a note into a new folder together with the files it links to, and points its links at them.
    /// Links to other notes stay as they are. Returns the path of the new folder.
    pub fn export_note(&self, path: String, to: String) -> Result<String> {
        let text = self.vault.read(&path)?;
        let files: Vec<(parse::Link, String)> = {
            let state = self.lock();
            let mut found = Vec::new();
            for link in parse::parse(&text).links {
                found.extend(state.index.resolve(&path, &link.target, link.wiki)?.map(|file| (link, file)));
            }
            found.into_iter().filter(|(_, file)| !is_note(file)).collect()
        };
        let place = PathBuf::from(to);
        let folder = (1..1000)
            .map(|n| place.join(if n == 1 { stem(&path).to_owned() } else { format!("{} {n}", stem(&path)) }))
            .find(|folder| !folder.exists())
            .ok_or_else(|| NoterError::AlreadyExists { path: stem(&path).to_owned() })?;
        std::fs::create_dir(&folder)?;
        let copy = Vault::open(&folder)?;
        let mut names: BTreeMap<String, String> = BTreeMap::new();
        for (_, file) in &files {
            if !names.contains_key(file) {
                let name = copy.free_path(&format!("{ATTACHMENTS}/{}", file_name(file)))?;
                self.vault.require_downloaded(file)?;
                copy.copy_in(&self.vault.resolve(file)?, &name)?;
                names.insert(file.clone(), name);
            }
        }
        let note = file_name(&path);
        let mut new = text;
        for (link, file) in files.iter().rev() {
            let to = &names[file];
            let text = if link.wiki { file_name(to).to_owned() } else { relative_link(note, to) };
            if new.get(link.range.clone()).is_some() {
                new.replace_range(link.range.clone(), &text);
            }
        }
        copy.create(note, new.as_bytes())?;
        Ok(folder.display().to_string())
    }

    /// Notes that link to a file.
    pub fn file_links(&self, path: String) -> Result<Vec<Backlink>> {
        self.lock().index.backlinks(&path)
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
    /// Where a file of the vault is on disk, for apps written in Rust. Refuses anything outside the vault.
    pub fn file(&self, path: &str) -> Result<PathBuf> {
        self.vault.resolve(path)
    }

    fn lock(&self) -> MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }

    fn template_of(&self, folder: &str) -> Result<Option<String>> {
        let known: HashMap<String, String> = self.lock().index.folder_templates()?.into_iter().collect();
        let mut folder = folder;
        loop {
            if let Some(template) = known.get(folder) {
                return Ok(Some(template.clone()));
            }
            if folder.is_empty() {
                return Ok(None);
            }
            folder = folder.rsplit_once('/').map_or("", |(above, _)| above);
        }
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

    /// A file that says it is Markdown may still hold something else.
    fn reindex_any(&self, state: &State, path: &str) -> Result<()> {
        match self.reindex(state, path) {
            Err(NoterError::NotText { .. }) => state.index.put(&self.vault.entry(path)?, None),
            other => other,
        }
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

fn today() -> jiff::civil::Date {
    jiff::ZonedDateTime::now().date()
}

fn fill_template(template: &str, title: &str) -> String {
    let now = jiff::ZonedDateTime::now();
    let own = PropertyEdit::Remove { name: property::TEMPLATE_FOR.to_owned() };
    // A template whose properties cannot be read has no folders either.
    let text = property::edit(template, &own).unwrap_or_else(|_| template.to_owned());
    text.replace("{{date}}", &now.strftime("%Y-%m-%d").to_string())
        .replace("{{time}}", &now.strftime("%H:%M").to_string())
        .replace("{{title}}", title)
}
