/// Every command the pages may call. Those missing here are refused, and `capabilities/` says which window gets which.
const COMMANDS: &[&str] = &[
    "add_attachment",
    "add_task",
    "card_notes",
    "choose_vault",
    "close_window",
    "complete_task",
    "create_board",
    "create_folder",
    "create_note",
    "create_vault",
    "delete_forever",
    "delete_note",
    "edit_board",
    "edit_property",
    "first_value",
    "hide_capture",
    "launch",
    "link_target",
    "move_task",
    "note_info",
    "open_file",
    "open_link",
    "overview",
    "picture",
    "read_board",
    "read_note",
    "read_phrase",
    "read_properties",
    "read_typed_date",
    "refresh",
    "rename_note",
    "resolve_link",
    "restore_trash",
    "restore_version",
    "reveal",
    "save_note",
    "save_settings",
    "search",
    "set_folder_template",
    "split_note",
    "trash_text",
    "undo_task",
    "version_diff",
    "versions",
];

fn main() {
    let commands = tauri_build::AppManifest::new().commands(COMMANDS);
    if let Err(error) = tauri_build::try_build(tauri_build::Attributes::new().app_manifest(commands)) {
        println!("cargo::error={error:#}");
    }
}
