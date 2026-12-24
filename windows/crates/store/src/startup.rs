//! The "open at sign-in" entry in the current user's Run key.
use windows_registry::CURRENT_USER;

const RUN: &str = r"Software\Microsoft\Windows\CurrentVersion\Run";
const NAME: &str = "MessengerNative";

pub(crate) fn is_enabled() -> bool {
    CURRENT_USER.open(RUN).and_then(|key| key.get_string(NAME)).is_ok()
}

pub(crate) fn set_enabled(enabled: bool) -> anyhow::Result<()> {
    let key = CURRENT_USER.create(RUN)?;
    if enabled {
        key.set_string(NAME, format!("\"{}\"", std::env::current_exe()?.display()))?;
    } else if key.get_string(NAME).is_ok() {
        key.remove_value(NAME)?;
    }
    Ok(())
}
