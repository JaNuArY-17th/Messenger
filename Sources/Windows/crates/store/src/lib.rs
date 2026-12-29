//! Application state for the Windows client: sessions, workspace and settings as GPUI entities.
mod driver;
mod inbox;
mod instagram;
pub mod media;
mod messenger;
mod network;
mod prefs;
mod remote;
mod session;
mod settings;
mod startup;
mod telegram;
mod types;
mod whatsapp;
mod workspace;
mod zalo;

pub use session::Session;
pub use settings::{ACCENTS, Appearance, BUBBLE_DENSITIES, HeaderTabAlignment, LanguagePref, NavigationPosition, NavigationTabStyle, Settings};
pub use types::*;
pub use workspace::{Overlay, Route, Workspace};
