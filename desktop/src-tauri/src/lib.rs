//! Noter for Windows and Linux: windows, dialogs and shortcuts around `noter_core`.

#![cfg_attr(not(test), deny(clippy::unwrap_used, clippy::expect_used, clippy::panic))]

mod commands;
pub mod desk;
mod failure;
mod picker;
pub mod policy;
mod quick;
mod settings;
mod watcher;
mod windows;
mod words;

#[cfg(test)]
mod contract;

use std::path::PathBuf;

use tauri::{Emitter, Manager, Runtime, WindowEvent, utils::config::Csp};

use desk::Desk;

/// Told to the pages when files change on disk.
pub const NOTES_CHANGED: &str = "notes-changed";

/// Adds the commands. The app and the tests share them.
pub fn with_commands<R: Runtime>(builder: tauri::Builder<R>) -> tauri::Builder<R> {
    builder.invoke_handler(tauri::generate_handler![
        commands::add_attachment,
        commands::add_task,
        commands::card_notes,
        commands::choose_vault,
        commands::close_window,
        commands::complete_task,
        commands::create_board,
        commands::create_folder,
        commands::set_pinned,
        commands::create_note,
        commands::create_vault,
        commands::delete_forever,
        commands::delete_note,
        commands::edit_board,
        commands::edit_property,
        commands::first_value,
        commands::hide_capture,
        commands::launch,
        commands::link_target,
        commands::move_task,
        commands::note_info,
        commands::open_file,
        commands::open_link,
        commands::overview,
        commands::picture,
        commands::read_board,
        commands::read_note,
        commands::read_phrase,
        commands::read_properties,
        commands::read_typed_date,
        commands::refresh,
        commands::rename_note,
        commands::resolve_link,
        commands::restore_trash,
        commands::restore_version,
        commands::reveal,
        commands::save_note,
        commands::save_settings,
        commands::search,
        commands::set_folder_template,
        commands::split_note,
        commands::trash_text,
        commands::undo_task,
        commands::version_diff,
        commands::versions,
    ])
}

pub fn run() {
    let nonce = policy::nonce();
    let mut context = tauri::generate_context!();
    let commands = "ipc: http://ipc.localhost";
    context.config_mut().app.security.csp = Some(Csp::Policy(policy::content_policy(&nonce, commands)));

    let builder = tauri::Builder::default()
        .plugin(tauri_plugin_single_instance::init(|app, _, _| windows::show(app)))
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_global_shortcut::Builder::new().build())
        .plugin(tauri_plugin_window_state::Builder::new().with_denylist(&["capture"]).build())
        .manage(windows::WindowState::default())
        .setup(move |app| {
            let handle = app.handle().clone();
            let changed = handle.clone();
            let desk = Desk::new(
                app.path().app_local_data_dir()?,
                &app.path().app_config_dir()?,
                nonce,
                Box::new(picker::SystemPicker(handle.clone())),
                move || {
                    if let Err(error) = changed.emit(NOTES_CHANGED, ()) {
                        eprintln!("noter: {error}");
                    }
                },
            );
            // For trying the app on a copy of notes: `noter-desktop --vault <folder>`.
            let mut arguments = std::env::args_os().skip_while(|argument| argument != "--vault").skip(1);
            desk.open_first(arguments.next().map(PathBuf::from));
            app.manage(desk);
            windows::open(&handle)?;
            let settings = windows::settings(&handle);
            windows::follow(&handle, &settings);
            if let Err(failure) = quick::listen(&handle, &settings) {
                handle.state::<Desk>().keep_problem(failure);
            }
            Ok(())
        })
        .on_window_event(|window, event| match (window.label(), event) {
            ("main", WindowEvent::CloseRequested { api, .. }) if windows::ask_to_close(window.app_handle()) => {
                api.prevent_close();
            }
            // The hidden capture window would keep the app running.
            ("main", WindowEvent::Destroyed) => window.app_handle().exit(0),
            ("capture", WindowEvent::Focused(false)) => {
                if let Err(failure) = quick::hide(window.app_handle()) {
                    windows::tell(window.app_handle(), failure);
                }
            }
            _ => {}
        });
    if let Err(error) = with_commands(builder).run(context) {
        eprintln!("noter: {error}");
        std::process::exit(1);
    }
}
