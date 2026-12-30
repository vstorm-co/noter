//! The main window, how it closes, and the icon next to the clock.

use std::{
    sync::{Mutex, PoisonError},
    time::{Duration, Instant},
};

use tauri::{AppHandle, Emitter, Manager, Runtime, Url, WebviewUrl, WebviewWindow, WebviewWindowBuilder};

use crate::{
    desk::Desk,
    failure::{Failure, Result, system},
    settings::{Settings, Theme},
};

const MAIN: &str = "main";
#[cfg(not(target_os = "linux"))]
const TRAY: &str = "tray";
#[cfg(any(test, not(target_os = "linux")))]
const CAPTURE: &str = "Quick capture";
#[cfg(any(test, not(target_os = "linux")))]
const OPEN: &str = "Open Noter";
#[cfg(any(test, not(target_os = "linux")))]
const QUIT: &str = "Quit Noter";
#[cfg(test)]
pub const TEXTS: &[&str] = &[CAPTURE, OPEN, QUIT];

/// How long a page may take to save before the window closes without it.
const PATIENCE: Duration = Duration::from_secs(3);

#[derive(Default)]
pub struct WindowState {
    material: Mutex<bool>,
    asked_to_close: Mutex<Option<Instant>>,
}

pub fn open<R: Runtime>(app: &AppHandle<R>) -> tauri::Result<()> {
    let window = WebviewWindowBuilder::new(app, MAIN, WebviewUrl::App("index.html".into()))
        .title("Noter")
        .inner_size(1180.0, 780.0)
        .min_inner_size(900.0, 560.0)
        // The page itself takes dropped files and dragged notes.
        .disable_drag_drop_handler()
        .transparent_where_it_helps()
        .on_navigation(is_own_page)
        .build()?;
    let state = app.state::<WindowState>();
    *state.material.lock().unwrap_or_else(PoisonError::into_inner) = add_material(&window);
    Ok(())
}

trait TransparentWhereItHelps {
    fn transparent_where_it_helps(self) -> Self;
}

impl<R: Runtime, M: Manager<R>> TransparentWhereItHelps for WebviewWindowBuilder<'_, R, M> {
    #[cfg(windows)]
    fn transparent_where_it_helps(self) -> Self {
        self.transparent(true)
    }
    #[cfg(not(windows))]
    fn transparent_where_it_helps(self) -> Self {
        self
    }
}

/// Mica exists from Windows 11. Elsewhere the page draws a solid sidebar.
#[cfg(windows)]
fn add_material<R: Runtime>(window: &WebviewWindow<R>) -> bool {
    window_vibrancy::apply_mica(window, None).is_ok()
}
#[cfg(not(windows))]
fn add_material<R: Runtime>(_: &WebviewWindow<R>) -> bool {
    false
}

pub fn has_material<R: Runtime>(app: &AppHandle<R>) -> bool {
    app.try_state::<WindowState>().is_some_and(|state| *state.material.lock().unwrap_or_else(PoisonError::into_inner))
}

/// Pages never leave the app. Links of notes open through a command, in the browser.
pub fn is_own_page(url: &Url) -> bool {
    match url.scheme() {
        "tauri" => true,
        "http" | "https" => {
            url.host_str() == Some("tauri.localhost")
                || (tauri::is_dev() && url.host_str() == Some("localhost") && url.port() == Some(1420))
        }
        _ => false,
    }
}

/// The page saves first and then calls `close_window`. When it does not answer, the next press closes the window.
/// Returns whether the window should wait.
pub fn ask_to_close<R: Runtime>(app: &AppHandle<R>) -> bool {
    let state = app.state::<WindowState>();
    let mut asked = state.asked_to_close.lock().unwrap_or_else(PoisonError::into_inner);
    if asked.is_some_and(|at| at.elapsed() > PATIENCE) {
        return false;
    }
    asked.get_or_insert_with(Instant::now);
    app.emit_to(MAIN, "close-requested", false).is_ok()
}

/// The page works, so the next press waits for it again.
pub fn answered<R: Runtime>(app: &AppHandle<R>) {
    if let Some(state) = app.try_state::<WindowState>() {
        *state.asked_to_close.lock().unwrap_or_else(PoisonError::into_inner) = None;
    }
}

pub fn leave<R: Runtime>(app: &AppHandle<R>, stays: bool) -> Result<()> {
    let window = app.get_webview_window(MAIN);
    match window {
        Some(window) if stays && has_tray(app) => window.hide().map_err(system),
        _ => {
            app.exit(0);
            Ok(())
        }
    }
}

pub fn show<R: Runtime>(app: &AppHandle<R>) {
    let Some(window) = app.get_webview_window(MAIN) else { return };
    let shown = window.unminimize().and_then(|()| window.show()).and_then(|()| window.set_focus());
    if let Err(error) = shown {
        tell(app, system(error));
    }
}

/// Shows a failure that no command can return.
pub fn tell<R: Runtime>(app: &AppHandle<R>, failure: Failure) {
    if let Err(failure) = app.emit_to(MAIN, "failure", &failure).map_err(|_| failure) {
        eprintln!("noter: {failure:?}");
    }
}

/// Applies the settings that belong to the system.
pub fn follow<R: Runtime>(app: &AppHandle<R>, settings: &Settings) {
    // Tests have neither windows nor a desktop.
    if app.try_state::<WindowState>().is_none() {
        return;
    }
    app.set_theme(match settings.theme {
        Theme::System => None,
        Theme::Light => Some(tauri::Theme::Light),
        Theme::Dark => Some(tauri::Theme::Dark),
    });
    if let Err(error) = update_tray(app, settings) {
        tell(app, system(error));
    }
}

#[cfg(target_os = "linux")]
fn has_tray<R: Runtime>(_: &AppHandle<R>) -> bool {
    false
}
#[cfg(not(target_os = "linux"))]
fn has_tray<R: Runtime>(app: &AppHandle<R>) -> bool {
    app.tray_by_id(TRAY).is_some()
}

#[cfg(target_os = "linux")]
fn update_tray<R: Runtime>(_: &AppHandle<R>, _: &Settings) -> tauri::Result<()> {
    Ok(())
}

/// The icon is there while capture is on, because the app then goes on without its window.
#[cfg(not(target_os = "linux"))]
fn update_tray<R: Runtime>(app: &AppHandle<R>, settings: &Settings) -> tauri::Result<()> {
    use tauri::{
        menu::MenuBuilder,
        tray::{MouseButton, TrayIconBuilder, TrayIconEvent},
    };

    use crate::{quick, words::tr};

    if !settings.capture {
        app.remove_tray_by_id(TRAY);
        return Ok(());
    }
    let text = |text| tr(text, settings.language);
    let menu = MenuBuilder::new(app)
        .text(CAPTURE, text(CAPTURE))
        .separator()
        .text(OPEN, text(OPEN))
        .text(QUIT, text(QUIT))
        .build()?;
    if let Some(tray) = app.tray_by_id(TRAY) {
        return tray.set_menu(Some(menu));
    }
    let mut tray = TrayIconBuilder::with_id(TRAY)
        .tooltip("Noter")
        .menu(&menu)
        .show_menu_on_left_click(false)
        .on_menu_event(|app, event| match event.id().as_ref() {
            CAPTURE => quick::toggle(app),
            OPEN => show(app),
            // The page saves first.
            QUIT if app.emit_to(MAIN, "close-requested", true).is_err() => app.exit(0),
            _ => {}
        })
        .on_tray_icon_event(|tray, event| {
            if let TrayIconEvent::DoubleClick { button: MouseButton::Left, .. } = event {
                show(tray.app_handle());
            }
        });
    if let Some(icon) = app.default_window_icon() {
        tray = tray.icon(icon.clone());
    }
    tray.build(app)?;
    Ok(())
}

pub fn settings<R: Runtime>(app: &AppHandle<R>) -> Settings {
    app.state::<Desk>().settings().clone()
}
