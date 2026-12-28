//! UI-independent core of the native Windows chat client.
//!
//! * [`model`]: plain data types shared by every provider.
//! * [`usecase`]: pure functions and small state machines behind the UI.
//! * [`api`]: typed async clients for the backend sidecar.
//! * [`process`]: starts, watches and stops the sidecar.
//! * [`secrets`]: database key and saved sessions, protected by DPAPI.
//! * [`dates`] and [`l10n`]: timestamps and interface text in Vietnamese and English.
//!
//! Async functions run their blocking work on the `blocking` thread pool, so they can be
//! awaited from any executor, including GPUI's.

#[cfg(not(windows))]
compile_error!("messenger-core runs on Windows only");

pub mod api;
pub mod custom_stickers;
pub mod dates;
pub mod feedback;
pub mod l10n;
pub mod model;
pub mod process;
pub mod secrets;
pub mod transport;
pub mod usecase;
