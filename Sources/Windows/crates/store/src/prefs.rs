//! Small preferences in one JSON key/value file in the data directory. Never put secrets here.
//!
//! Values live in memory until [`init`] names the file, so tests that skip it touch no disk.
use std::fs;
use std::io::{self, Write};
use std::path::{Path, PathBuf};
use std::sync::{LazyLock, Mutex, MutexGuard, PoisonError};
use std::time::Duration;

use serde::{Serialize, de::DeserializeOwned};
use serde_json::{Map, Value};

static STORE: LazyLock<Store> = LazyLock::new(Store::default);

/// Loads the file and saves later changes to it.
pub(crate) fn init(path: PathBuf) {
    STORE.open(path);
}

/// The saved value, or the default when it is missing or has another shape.
pub(crate) fn load<T: DeserializeOwned + Default>(key: &str) -> T {
    STORE.load(key)
}

/// Changes the value now and writes the file in the background.
pub(crate) fn save<T: Serialize>(key: &str, value: &T) {
    if STORE.set(key, value) {
        blocking::unblock(flush).detach();
    }
}

/// Writes unsaved changes; call on quit.
pub(crate) fn flush() {
    STORE.flush();
}

#[derive(Default)]
struct Store {
    state: Mutex<State>,
    /// Held while writing, so an older snapshot never replaces a newer one.
    writing: Mutex<()>,
}

#[derive(Default)]
struct State {
    path: Option<PathBuf>,
    values: Map<String, Value>,
    dirty: bool,
}

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}

impl Store {
    fn open(&self, path: PathBuf) {
        let mut state = lock(&self.state);
        match fs::read(&path) {
            Ok(bytes) => match serde_json::from_slice(&bytes) {
                Ok(values) => state.values = values,
                // Keep the damaged file for inspection and start over.
                Err(_) => drop(fs::rename(&path, path.with_extension("corrupt.json"))),
            },
            Err(error) if error.kind() == io::ErrorKind::NotFound => {}
            // Readable later, perhaps: do not replace what could not be read.
            Err(_) => return,
        }
        state.path = Some(path);
    }

    fn load<T: DeserializeOwned + Default>(&self, key: &str) -> T {
        lock(&self.state).values.get(key).and_then(|value| T::deserialize(value).ok()).unwrap_or_default()
    }

    /// Returns whether the file needs writing.
    fn set<T: Serialize>(&self, key: &str, value: &T) -> bool {
        let Ok(value) = serde_json::to_value(value) else { return false };
        let mut state = lock(&self.state);
        if state.values.get(key) == Some(&value) {
            return false;
        }
        state.values.insert(key.to_owned(), value);
        state.dirty = true;
        state.path.is_some()
    }

    fn flush(&self) {
        let _writing = lock(&self.writing);
        let (path, bytes) = {
            let mut state = lock(&self.state);
            let Some(path) = state.path.clone().filter(|_| state.dirty) else { return };
            let Ok(bytes) = serde_json::to_vec_pretty(&state.values) else { return };
            state.dirty = false;
            (path, bytes)
        };
        if write_atomic(&path, &bytes).is_err() {
            lock(&self.state).dirty = true;
        }
    }
}

fn write_atomic(path: &Path, bytes: &[u8]) -> io::Result<()> {
    if let Some(dir) = path.parent() {
        fs::create_dir_all(dir)?;
    }
    let temporary = path.with_extension("tmp");
    let mut file = fs::File::create(&temporary)?;
    file.write_all(bytes)?;
    file.sync_all()?;
    drop(file);
    // Virus scanners and indexers can hold the old file for a moment.
    let mut attempts = 0;
    loop {
        match fs::rename(&temporary, path) {
            Err(_) if attempts < 5 => attempts += 1,
            result => return result,
        }
        std::thread::sleep(Duration::from_millis(20 * attempts));
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;

    fn file() -> PathBuf {
        std::env::temp_dir().join(format!("mn-prefs-{}", uuid::Uuid::new_v4())).join("preferences.json")
    }

    fn open(path: &Path) -> Store {
        let store = Store::default();
        store.open(path.to_owned());
        store
    }

    #[test]
    fn round_trip() {
        let path = file();
        let store = open(&path);
        assert_eq!(store.load::<Vec<String>>("pins"), Vec::<String>::new());
        assert!(store.set("pins", &["a", "b"]));
        assert!(!store.set("pins", &["a", "b"]));
        store.flush();
        assert_eq!(open(&path).load::<Vec<String>>("pins"), ["a", "b"]);
        assert_eq!(open(&path).load::<bool>("pins"), false);
        assert!(!path.with_extension("tmp").exists());
        fs::remove_dir_all(path.parent().unwrap()).unwrap();
    }

    #[test]
    fn corrupt_file_is_set_aside() {
        let path = file();
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        for bad in ["{\"a\":", "[1]", ""] {
            fs::write(&path, bad).unwrap();
            let store = open(&path);
            assert_eq!(store.load::<i64>("a"), 0);
            store.set("a", &7);
            store.flush();
            assert_eq!(open(&path).load::<i64>("a"), 7);
            assert_eq!(fs::read_to_string(path.with_extension("corrupt.json")).unwrap(), bad);
        }
        fs::remove_dir_all(path.parent().unwrap()).unwrap();
    }

    #[test]
    fn without_a_file_values_stay_in_memory() {
        let store = Store::default();
        assert!(!store.set("a", &1));
        store.flush();
        assert_eq!(store.load::<i64>("a"), 1);
    }
}
