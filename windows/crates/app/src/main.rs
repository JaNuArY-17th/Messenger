#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]
//! Messenger for Windows: process setup and the main window.
extern crate gpui_kit as gpui;

#[cfg(feature = "driver")]
mod demo;
mod native;
mod shell;
mod tray;

use gpui_kit::component::TitleBar;
use gpui_kit::*;
use messenger_store::{Settings, Workspace};

use shell::Shell;

fn main() {
    let Some(instance) = native::Instance::acquire() else { return };

    gpui_kit::application()
        .with_quit_mode(QuitMode::Explicit)
        .with_assets(messenger_ui::Assets)
        .run(move |cx| {
            cx.set_app_identity("com.local.MessengerNative", "Messenger");
            gpui_kit::init(cx);
            Settings::init(cx);
            messenger_ui::init(cx);
            shell::bind_keys(cx);

            let workspace = cx.new(Workspace::new);
            let options = WindowOptions {
                window_bounds: Some(WindowBounds::centered(None, size(px(1260.), px(760.)), cx)),
                window_min_size: Some(size(px(1060.), px(580.))),
                ..TitleBar::window_options()
            };
            let window = gpui_kit::open_window(options, cx, move |window, cx| {
                window.set_window_title("Messenger");
                cx.new(|cx| Shell::new(workspace, instance, window, cx))
            });
            cx.spawn(async move |cx| {
                if let Err(error) = window.await {
                    eprintln!("could not open the main window: {error:#}");
                    cx.update(|cx| cx.quit());
                }
            })
            .detach();
        });
}
