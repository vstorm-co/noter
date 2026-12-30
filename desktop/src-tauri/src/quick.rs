//! Quick capture: keys that work in every app and a small window for one note or task.

use tauri::{AppHandle, Emitter, Manager, Runtime, WebviewUrl, WebviewWindowBuilder};
use tauri_plugin_global_shortcut::{GlobalShortcut, ShortcutState};

use crate::{
    failure::{AppFailure, Result, system},
    settings::Settings,
    windows,
};

const WINDOW: &str = "capture";

/// Wayland gives no app the keys pressed in another one.
pub fn works() -> bool {
    !cfg!(target_os = "linux") || std::env::var("XDG_SESSION_TYPE").is_ok_and(|kind| kind == "x11")
}

pub fn listen<R: Runtime>(app: &AppHandle<R>, settings: &Settings) -> Result<()> {
    // Missing in tests, which have no keyboard.
    let Some(keys) = app.try_state::<GlobalShortcut<R>>() else { return Ok(()) };
    keys.unregister_all().map_err(system)?;
    if !settings.capture || !works() {
        return Ok(());
    }
    keys.on_shortcut(settings.shortcut.as_str(), |app, _, event| {
        if event.state() == ShortcutState::Pressed {
            toggle(app);
        }
    })
    .map_err(|_| AppFailure::ShortcutTaken.into())
}

pub fn toggle<R: Runtime>(app: &AppHandle<R>) {
    let app = app.clone();
    // Making a window from an event handler blocks for ever on Windows.
    std::thread::spawn(move || {
        if let Err(error) = open_or_hide(&app) {
            windows::tell(&app, system(error));
        }
    });
}

fn open_or_hide<R: Runtime>(app: &AppHandle<R>) -> tauri::Result<()> {
    let window = match app.get_webview_window(WINDOW) {
        Some(window) if window.is_visible()? => return window.hide(),
        Some(window) => window,
        None => WebviewWindowBuilder::new(app, WINDOW, WebviewUrl::App("capture.html".into()))
            .title("Noter")
            .inner_size(560.0, 158.0)
            .resizable(false)
            .decorations(false)
            .always_on_top(true)
            .skip_taskbar(true)
            .visible(false)
            .on_navigation(windows::is_own_page)
            .build()?,
    };
    if let Some(screen) = window.current_monitor()? {
        // In the upper part of the screen, where the eyes are.
        let (area, size) = (screen.size(), window.outer_size()?);
        let x = screen.position().x + (area.width as i32 - size.width as i32) / 2;
        let y = screen.position().y + (f64::from(area.height) * 0.22) as i32;
        window.set_position(tauri::PhysicalPosition::new(x, y))?;
    }
    window.show()?;
    window.set_focus()?;
    window.emit_to(WINDOW, "capture-opened", ())
}

/// Written words stay in the window until they are saved.
pub fn hide<R: Runtime>(app: &AppHandle<R>) -> Result<()> {
    app.get_webview_window(WINDOW).map_or(Ok(()), |window| window.hide()).map_err(system)
}
