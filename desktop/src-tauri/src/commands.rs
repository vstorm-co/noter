//! What the pages can ask for. Each command passes its question to the core or to the system and decides nothing itself.
//!
//! They are `async` so that they run beside the main thread: the core reads files and waits for locks.

use noter_core::{
    Board, BoardEdit, CardNote, DatedTask, DiffLine, FolderTemplate, KnownProperty, NewNote, NoteInfo, NoteParts,
    NoteProperties, NoteSummary, NoterError, PropertyEdit, QuickPhrase, QuickTask, RenameReport, SaveOutcome, TagCount,
    TaskChange, TrashItem, TypedDate, Version,
};
use serde::Serialize;
use tauri::{
    AppHandle, Runtime, State,
    ipc::{InvokeBody, Request, Response},
};

use crate::{
    desk::Desk,
    failure::{AppFailure, Failure, Result, system},
    policy, quick,
    settings::Settings,
    windows,
};

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Launch {
    pub nonce: String,
    pub settings: Settings,
    /// The open folder. The one in the settings may have failed to open.
    pub folder: Option<String>,
    pub problem: Option<Failure>,
    /// Whether the window lets the desktop show through where the page is clear.
    pub material: bool,
    pub system: &'static str,
    /// Whether another app can be in front when the capture window opens.
    pub capture_works: bool,
}

/// Everything the lists show, read at one moment.
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Overview {
    pub notes: Vec<NoteSummary>,
    pub folders: Vec<String>,
    pub tags: Vec<TagCount>,
    pub templates: Vec<NoteSummary>,
    pub folder_templates: Vec<FolderTemplate>,
    pub known_properties: Vec<KnownProperty>,
    pub trash: Vec<TrashItem>,
    pub tasks: Vec<DatedTask>,
}

// The app and its folder

#[tauri::command(async)]
pub fn launch<R: Runtime>(app: AppHandle<R>, desk: State<'_, Desk>) -> Launch {
    desk.open_once();
    Launch {
        nonce: desk.nonce.clone(),
        settings: desk.settings().clone(),
        folder: desk.folder(),
        problem: desk.take_problem(),
        material: windows::has_material(&app),
        system: std::env::consts::OS,
        capture_works: quick::works(),
    }
}

/// Returns None when the user closes the dialog.
#[tauri::command(async)]
pub fn choose_vault(desk: State<'_, Desk>) -> Result<Option<String>> {
    desk.picker.existing().map(|folder| desk.open(&folder)).transpose()
}

#[tauri::command(async)]
pub fn create_vault(desk: State<'_, Desk>, name: String) -> Result<Option<String>> {
    desk.picker.new_folder(&name).map(|folder| desk.create(&folder)).transpose()
}

#[tauri::command(async)]
pub fn save_settings<R: Runtime>(app: AppHandle<R>, desk: State<'_, Desk>, settings: Settings) -> Result<()> {
    let old = desk.settings().clone();
    // The folder changes only by opening another one.
    let new = Settings { vault: old.vault.clone(), ..settings };
    if (new.capture, &new.shortcut) != (old.capture, &old.shortcut) {
        quick::listen(&app, &new).inspect_err(|_| {
            // The old keys worked before, so this restores them.
            let _ = quick::listen(&app, &old);
        })?;
    }
    desk.change_settings(|settings| *settings = Settings { vault: settings.vault.take(), ..new.clone() })?;
    windows::follow(&app, &new);
    Ok(())
}

/// The page has tried to save everything. When that failed, the window stays and shows why.
#[tauri::command(async)]
pub fn close_window<R: Runtime>(app: AppHandle<R>, desk: State<'_, Desk>, saved: bool, quit: bool) -> Result<()> {
    windows::answered(&app);
    if !saved {
        return Ok(());
    }
    let stays = !quit && desk.settings().capture;
    windows::leave(&app, stays)
}

#[tauri::command(async)]
pub fn hide_capture<R: Runtime>(app: AppHandle<R>) -> Result<()> {
    quick::hide(&app)
}

// Lists

#[tauri::command(async)]
pub fn overview(desk: State<'_, Desk>, until: String) -> Result<Overview> {
    let core = desk.noter()?;
    Ok(Overview {
        notes: core.notes()?,
        folders: core.folders()?,
        tags: core.tags()?,
        templates: core.templates()?,
        folder_templates: core.folder_templates()?,
        known_properties: core.known_properties()?,
        trash: core.trash()?,
        tasks: core.dated_tasks(until)?,
    })
}

/// The notes that other programs changed.
#[tauri::command(async)]
pub fn refresh(desk: State<'_, Desk>) -> Result<Vec<String>> {
    Ok(desk.noter()?.refresh()?)
}

#[tauri::command(async)]
pub fn search(desk: State<'_, Desk>, query: String, limit: u32) -> Result<Vec<NoteSummary>> {
    Ok(desk.noter()?.search(query, limit)?)
}

#[tauri::command(async)]
pub fn set_pinned(desk: State<'_, Desk>, path: String, pinned: bool) -> Result<()> {
    Ok(desk.noter()?.set_pinned(path, pinned)?)
}

#[tauri::command(async)]
pub fn create_folder(desk: State<'_, Desk>, path: String) -> Result<()> {
    Ok(desk.noter()?.create_folder(path)?)
}

#[tauri::command(async)]
pub fn set_folder_template(desk: State<'_, Desk>, folder: String, template: Option<String>) -> Result<()> {
    Ok(desk.noter()?.set_folder_template(folder, template)?)
}

// Notes

#[tauri::command(async)]
pub fn read_note(desk: State<'_, Desk>, path: String) -> Result<NoteParts> {
    Ok(noter_core::split_note(desk.noter()?.read(path)?))
}

#[tauri::command(async)]
pub fn split_note(text: String) -> NoteParts {
    noter_core::split_note(text)
}

#[tauri::command(async)]
pub fn note_info(desk: State<'_, Desk>, path: String) -> Result<NoteInfo> {
    Ok(desk.noter()?.info(path)?)
}

#[tauri::command(async)]
pub fn save_note(desk: State<'_, Desk>, path: String, base: String, text: String) -> Result<SaveOutcome> {
    Ok(desk.noter()?.save(path, base, text)?)
}

#[tauri::command(async)]
pub fn create_note(desk: State<'_, Desk>, folder: String, title: String, start: NewNote) -> Result<String> {
    let standard = desk.settings().standard_properties;
    Ok(desk.noter()?.create_note(folder, title, start, standard)?)
}

#[tauri::command(async)]
pub fn rename_note(desk: State<'_, Desk>, path: String, folder: String, title: String) -> Result<RenameReport> {
    Ok(desk.noter()?.rename_note(path, folder, title)?)
}

#[tauri::command(async)]
pub fn delete_note(desk: State<'_, Desk>, path: String) -> Result<()> {
    desk.noter()?.delete(path)?;
    Ok(())
}

#[tauri::command(async)]
pub fn versions(desk: State<'_, Desk>, path: String) -> Result<Vec<Version>> {
    Ok(desk.noter()?.versions(path)?)
}

#[tauri::command(async)]
pub fn version_diff(desk: State<'_, Desk>, path: String, id: i64) -> Result<Vec<DiffLine>> {
    Ok(desk.noter()?.version_diff(path, id)?)
}

#[tauri::command(async)]
pub fn restore_version(desk: State<'_, Desk>, path: String, id: i64) -> Result<()> {
    Ok(desk.noter()?.restore_version(path, id)?)
}

// Trash

#[tauri::command(async)]
pub fn trash_text(desk: State<'_, Desk>, id: String) -> Result<String> {
    Ok(desk.noter()?.trash_text(id)?)
}

#[tauri::command(async)]
pub fn restore_trash(desk: State<'_, Desk>, id: String) -> Result<String> {
    Ok(desk.noter()?.restore_from_trash(id)?)
}

#[tauri::command(async)]
pub fn delete_forever(desk: State<'_, Desk>, id: String) -> Result<()> {
    Ok(desk.noter()?.delete_forever(id)?)
}

// Properties

#[tauri::command(async)]
pub fn read_properties(text: String) -> NoteProperties {
    noter_core::read_properties(text)
}

#[tauri::command(async)]
pub fn edit_property(text: String, edit: PropertyEdit) -> Result<String> {
    Ok(noter_core::edit_property(text, edit)?)
}

#[tauri::command(async)]
pub fn first_value(desk: State<'_, Desk>, path: String, name: String) -> Result<Vec<String>> {
    Ok(desk.noter()?.first_value(path, name)?)
}

// Links and files

#[tauri::command(async)]
pub fn resolve_link(desk: State<'_, Desk>, from: String, target: String, wiki: bool) -> Result<Option<String>> {
    Ok(desk.noter()?.resolve_link(from, target, wiki)?)
}

#[tauri::command(async)]
pub fn link_target(desk: State<'_, Desk>, path: String) -> Result<String> {
    Ok(desk.noter()?.link_target(path)?)
}

/// The body is the file itself. Its name is in the header `name`, encoded, because headers hold only plain letters.
#[tauri::command(async)]
pub fn add_attachment(desk: State<'_, Desk>, request: Request<'_>) -> Result<String> {
    let InvokeBody::Raw(data) = request.body() else { return Err(system("a file was expected")) };
    let name = request.headers().get("name").and_then(|name| name.to_str().ok()).unwrap_or_default();
    Ok(desk.noter()?.add_attachment(decoded(name), data.clone())?)
}

/// The bytes of a picture that a note shows.
#[tauri::command(async)]
pub fn picture(desk: State<'_, Desk>, from: String, target: String, wiki: bool) -> Result<Response> {
    let core = desk.noter()?;
    let missing = || NoterError::NotFound { path: target.clone() };
    let path = core.resolve_link(from, target.clone(), wiki)?.ok_or_else(missing)?;
    if !policy::is_document(&path) {
        return Err(missing().into());
    }
    Ok(Response::new(std::fs::read(core.file(&path)?)?))
}

/// Opens a picture or a PDF in its app, and shows any other file in its folder.
#[tauri::command(async)]
pub fn open_file(desk: State<'_, Desk>, path: String) -> Result<()> {
    let file = desk.noter()?.file(&path)?;
    if policy::is_document(&path) {
        tauri_plugin_opener::open_path(file, None::<&str>).map_err(system)
    } else {
        tauri_plugin_opener::reveal_item_in_dir(file).map_err(system)
    }
}

#[tauri::command(async)]
pub fn reveal(desk: State<'_, Desk>, path: String) -> Result<()> {
    tauri_plugin_opener::reveal_item_in_dir(desk.noter()?.file(&path)?).map_err(system)
}

#[tauri::command(async)]
pub fn open_link(url: String) -> Result<()> {
    if !policy::may_open(&url) {
        return Err(AppFailure::LinkRefused.into());
    }
    tauri_plugin_opener::open_url(url, None::<&str>).map_err(system)
}

// Tasks

#[tauri::command(async)]
pub fn read_phrase(input: String, today: String) -> Result<Option<QuickPhrase>> {
    Ok(noter_core::read_quick_phrase(input, today)?)
}

#[tauri::command(async)]
pub fn read_typed_date(line: String, column: u32, today: String) -> Result<Option<TypedDate>> {
    Ok(noter_core::read_typed_date(line, column, today)?)
}

#[tauri::command(async)]
pub fn add_task(desk: State<'_, Desk>, task: QuickTask) -> Result<String> {
    Ok(desk.noter()?.add_task(task)?)
}

#[tauri::command(async)]
pub fn complete_task(
    desk: State<'_, Desk>,
    path: String,
    line: u32,
    source: String,
    today: String,
) -> Result<TaskChange> {
    Ok(desk.noter()?.complete_task(path, line, source, today)?)
}

#[tauri::command(async)]
pub fn move_task(desk: State<'_, Desk>, path: String, line: u32, source: String, due: String) -> Result<TaskChange> {
    Ok(desk.noter()?.move_task(path, line, source, due)?)
}

#[tauri::command(async)]
pub fn undo_task(desk: State<'_, Desk>, change: TaskChange) -> Result<()> {
    Ok(desk.noter()?.undo_task_change(change)?)
}

// Boards

#[tauri::command(async)]
pub fn read_board(text: String) -> Board {
    noter_core::read_board(text)
}

#[tauri::command(async)]
pub fn edit_board(text: String, edit: BoardEdit) -> Result<String> {
    Ok(noter_core::edit_board(text, edit)?)
}

#[tauri::command(async)]
pub fn create_board(desk: State<'_, Desk>, folder: String, title: String, columns: Vec<String>) -> Result<String> {
    Ok(desk.noter()?.create_board(folder, title, columns)?)
}

#[tauri::command(async)]
pub fn card_notes(desk: State<'_, Desk>, from: String, targets: Vec<String>) -> Result<Vec<CardNote>> {
    Ok(desk.noter()?.card_notes(from, targets)?)
}

/// `%C5%82` to `ł`, as `encodeURIComponent` writes it. Anything else stays.
fn decoded(text: &str) -> String {
    let mut bytes = Vec::with_capacity(text.len());
    let mut rest = text.as_bytes();
    while let [first, tail @ ..] = rest {
        let sign = match tail {
            [a, b, ..] if *first == b'%' => {
                std::str::from_utf8(&[*a, *b]).ok().and_then(|d| u8::from_str_radix(d, 16).ok())
            }
            _ => None,
        };
        bytes.push(sign.unwrap_or(*first));
        rest = if sign.is_some() { &tail[2..] } else { tail };
    }
    String::from_utf8_lossy(&bytes).into_owned()
}

#[cfg(test)]
mod tests {
    #[test]
    fn a_file_name_arrives_as_it_was() {
        assert_eq!(super::decoded("Zdj%C4%99cie%201%25.png"), "Zdjęcie 1%.png");
        assert_eq!(super::decoded("100%"), "100%");
    }
}
