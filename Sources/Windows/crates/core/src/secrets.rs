//! Secrets on disk, encrypted with DPAPI for the current Windows user.
//!
//! Everything lives in the data root (see [`crate::process::data_root`]). These functions do
//! blocking file I/O; call them off the UI thread.

use std::collections::BTreeMap;
use std::fmt;
use std::io;
use std::os::windows::ffi::OsStrExt;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};
use windows_sys::Win32::Foundation::{ERROR_ALREADY_EXISTS, ERROR_FILE_EXISTS, GetLastError, LocalFree};
use windows_sys::Win32::Security::Cryptography::{
    BCRYPT_USE_SYSTEM_PREFERRED_RNG, BCryptGenRandom, CRYPT_INTEGER_BLOB, CRYPTPROTECT_UI_FORBIDDEN,
    CryptProtectData, CryptUnprotectData,
};
use windows_sys::Win32::Storage::FileSystem::{MOVEFILE_WRITE_THROUGH, MoveFileExW};

use crate::model::ProviderId;
use crate::process::{database_path, provider_dir};

/// Failure to read or save a secret. Never contains secret data.
#[derive(Debug, thiserror::Error)]
pub enum SecretError {
    #[error("Could not access protected storage: {0}")]
    Io(#[from] io::Error),
    /// Windows refused, for example because the file came from another user or computer.
    #[error("Windows could not unlock the protected data (error {0}).")]
    Dpapi(u32),
    #[error("The protected data is damaged.")]
    Corrupt,
    /// Creating a new key would make the existing database unreadable for good.
    #[error("The encryption key for the local database is missing. Your data was left untouched.")]
    MissingDatabaseKey,
}

// ---------------------------------------------------------------------------------------------
// Secret types

/// The 32-byte key of the local databases. Wiped when dropped.
#[derive(Clone, PartialEq, Eq)]
pub struct DatabaseKey([u8; Self::LEN]);

impl DatabaseKey {
    pub const LEN: usize = 32;

    pub fn from_bytes(bytes: [u8; Self::LEN]) -> Self {
        Self(bytes)
    }

    /// The raw key. Only for the backend's stdin.
    pub fn expose(&self) -> &[u8; Self::LEN] {
        &self.0
    }

    fn random() -> Result<Self, SecretError> {
        let mut key = Self([0; Self::LEN]);
        // SAFETY: the pointer and length describe the array; a null algorithm is what this flag requires.
        let status = unsafe {
            BCryptGenRandom(
                std::ptr::null_mut(),
                key.0.as_mut_ptr(),
                Self::LEN as u32,
                BCRYPT_USE_SYSTEM_PREFERRED_RNG,
            )
        };
        if status == 0 { Ok(key) } else { Err(io::Error::other("no secure random numbers").into()) }
    }
}

impl Drop for DatabaseKey {
    fn drop(&mut self) {
        wipe(&mut self.0);
    }
}

impl fmt::Debug for DatabaseKey {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("DatabaseKey(<redacted>)")
    }
}

fn wipe(bytes: &mut [u8]) {
    for byte in bytes {
        // SAFETY: `byte` is a valid reference; volatile keeps the write from being optimized out.
        unsafe { std::ptr::write_volatile(byte, 0) };
    }
}

/// Session cookies by name. `Debug` prints the names only.
#[derive(Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(transparent)]
pub struct Cookies(BTreeMap<String, String>);

impl Cookies {
    pub fn get(&self, name: &str) -> Option<&str> {
        self.0.get(name).map(String::as_str)
    }

    pub fn insert(&mut self, name: impl Into<String>, value: impl Into<String>) {
        self.0.insert(name.into(), value.into());
    }

    pub fn retain(&mut self, mut keep: impl FnMut(&str, &str) -> bool) {
        self.0.retain(|name, value| keep(name, value));
    }

    pub fn names(&self) -> impl Iterator<Item = &str> {
        self.0.keys().map(String::as_str)
    }

    pub fn iter(&self) -> impl Iterator<Item = (&str, &str)> {
        self.0.iter().map(|(name, value)| (name.as_str(), value.as_str()))
    }

    pub fn len(&self) -> usize {
        self.0.len()
    }

    pub fn is_empty(&self) -> bool {
        self.0.is_empty()
    }
}

impl<K: Into<String>, V: Into<String>> FromIterator<(K, V)> for Cookies {
    fn from_iter<I: IntoIterator<Item = (K, V)>>(iter: I) -> Self {
        Self(iter.into_iter().map(|(name, value)| (name.into(), value.into())).collect())
    }
}

impl fmt::Debug for Cookies {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("Cookies")?;
        f.debug_set().entries(self.0.keys()).finish()
    }
}

/// Device session from Messenger's native sign-in. Pass it back unchanged.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct NativeSession {
    pub access_token: String,
    pub app_id: String,
    pub device_id: String,
    pub family_device_id: String,
    pub machine_id: Option<String>,
}

impl fmt::Debug for NativeSession {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("NativeSession(<redacted>)")
    }
}

/// A saved sign-in.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct StoredSession {
    /// Backend platform name, such as `messenger` or `instagram`.
    pub platform: String,
    pub cookies: Cookies,
    pub native_session: Option<NativeSession>,
    #[serde(rename = "accountID")]
    pub account_id: Option<String>,
}

// ---------------------------------------------------------------------------------------------
// Storage

/// Reads the database key, creating it on first use. All providers share one key.
///
/// Fails instead of creating a key when the stored one is unreadable, or is missing while any
/// provider already has a database.
pub fn load_or_create_database_key(root: &Path) -> Result<DatabaseKey, SecretError> {
    const PURPOSE: &str = "database-key";
    let path = root.join("database.key");
    if let Some(key) = load_key(&path, PURPOSE)? {
        return Ok(key);
    }
    if ProviderId::ALL.iter().any(|provider| has_database(&provider_dir(root, *provider))) {
        return Err(SecretError::MissingDatabaseKey);
    }
    let key = DatabaseKey::random()?;
    std::fs::create_dir_all(root)?;
    match write_protected(&path, key.expose(), PURPOSE, false) {
        // Another provider's process created it first; that key is the one in use.
        Err(SecretError::Io(error)) if error.kind() == io::ErrorKind::AlreadyExists => {
            load_key(&path, PURPOSE)?.ok_or(SecretError::Corrupt)
        }
        Err(error) => Err(error),
        // Read it back, so a database never depends on a key that cannot be restored.
        Ok(()) => load_key(&path, PURPOSE)?.filter(|saved| *saved == key).ok_or(SecretError::Corrupt),
    }
}

fn load_key(path: &Path, purpose: &str) -> Result<Option<DatabaseKey>, SecretError> {
    let Some(mut bytes) = read_protected(path, purpose)? else { return Ok(None) };
    let key = bytes.as_slice().try_into().map(DatabaseKey);
    wipe(&mut bytes);
    key.map(Some).map_err(|_| SecretError::Corrupt)
}

/// Includes the files an interrupted encryption migration leaves behind.
fn has_database(dir: &Path) -> bool {
    let database = database_path(dir);
    ["", "-wal", ".encrypted-migration", ".plaintext-migration-backup"].iter().any(|suffix| {
        let mut path = database.clone().into_os_string();
        path.push(suffix);
        // An unreadable file counts as a database.
        match std::fs::metadata(path) {
            Ok(metadata) => metadata.len() > 0,
            Err(error) => error.kind() != io::ErrorKind::NotFound,
        }
    })
}

/// Saved sign-ins, one file per provider. Zalo keeps its session in the backend's database.
#[derive(Clone, Debug)]
pub struct SessionStore {
    root: PathBuf,
}

impl SessionStore {
    pub fn new(root: impl Into<PathBuf>) -> Self {
        Self { root: root.into() }
    }

    fn path(&self, provider: ProviderId) -> PathBuf {
        self.root.join(format!("{provider}.session"))
    }

    fn purpose(provider: ProviderId) -> String {
        format!("session-{provider}")
    }

    /// `None` when nobody is signed in. An error means a session exists but cannot be read.
    pub fn load(&self, provider: ProviderId) -> Result<Option<StoredSession>, SecretError> {
        let Some(mut bytes) = read_protected(&self.path(provider), &Self::purpose(provider))? else {
            return Ok(None);
        };
        let session = serde_json::from_slice(&bytes);
        wipe(&mut bytes);
        session.map(Some).map_err(|_| SecretError::Corrupt)
    }

    pub fn save(&self, provider: ProviderId, session: &StoredSession) -> Result<(), SecretError> {
        std::fs::create_dir_all(&self.root)?;
        let mut bytes = serde_json::to_vec(session).map_err(|_| SecretError::Corrupt)?;
        let result = write_protected(&self.path(provider), &bytes, &Self::purpose(provider), true);
        wipe(&mut bytes);
        result
    }

    /// Succeeds when there is nothing to delete.
    pub fn delete(&self, provider: ProviderId) -> Result<(), SecretError> {
        match std::fs::remove_file(self.path(provider)) {
            Err(error) if error.kind() != io::ErrorKind::NotFound => Err(error.into()),
            _ => Ok(()),
        }
    }
}

fn read_protected(path: &Path, purpose: &str) -> Result<Option<Vec<u8>>, SecretError> {
    match std::fs::read(path) {
        Ok(bytes) => crypt(&bytes, purpose, Direction::Unprotect).map(Some),
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(None),
        Err(error) => Err(error.into()),
    }
}

/// Writes through a temporary file, so a crash leaves either the old file or the new one.
fn write_protected(path: &Path, data: &[u8], purpose: &str, replace: bool) -> Result<(), SecretError> {
    use std::io::Write;

    let protected = crypt(data, purpose, Direction::Protect)?;
    let temporary = path.with_extension(format!("{}.tmp", uuid::Uuid::new_v4().simple()));
    let write = || -> io::Result<()> {
        let mut file = std::fs::File::create_new(&temporary)?;
        file.write_all(&protected)?;
        file.sync_all()?;
        drop(file);
        if replace { std::fs::rename(&temporary, path) } else { rename_new(&temporary, path) }
    };
    write().map_err(|error| {
        let _ = std::fs::remove_file(&temporary);
        error.into()
    })
}

/// Renames without replacing: `AlreadyExists` when `to` is taken.
fn rename_new(from: &Path, to: &Path) -> io::Result<()> {
    let wide = |path: &Path| path.as_os_str().encode_wide().chain([0]).collect::<Vec<u16>>();
    let (from, to) = (wide(from), wide(to));
    // SAFETY: both strings are null-terminated and outlive the call.
    if unsafe { MoveFileExW(from.as_ptr(), to.as_ptr(), MOVEFILE_WRITE_THROUGH) } != 0 {
        return Ok(());
    }
    // SAFETY: reads this thread's last error.
    match unsafe { GetLastError() } {
        ERROR_ALREADY_EXISTS | ERROR_FILE_EXISTS => Err(io::ErrorKind::AlreadyExists.into()),
        code => Err(io::Error::from_raw_os_error(code as i32)),
    }
}

enum Direction {
    Protect,
    Unprotect,
}

/// Runs DPAPI for the current user. `purpose` is mixed in, so one file cannot replace another.
fn crypt(data: &[u8], purpose: &str, direction: Direction) -> Result<Vec<u8>, SecretError> {
    let entropy = format!("MessengerNative/{purpose}");
    let blob = |bytes: &[u8]| CRYPT_INTEGER_BLOB { cbData: bytes.len() as u32, pbData: bytes.as_ptr().cast_mut() };
    let (input, entropy) = (blob(data), blob(entropy.as_bytes()));
    let mut output = CRYPT_INTEGER_BLOB { cbData: 0, pbData: std::ptr::null_mut() };
    let null = std::ptr::null();
    let flags = CRYPTPROTECT_UI_FORBIDDEN;
    // SAFETY: the inputs are only read and outlive the call. On success Windows sets `output` to
    // a LocalAlloc buffer of `cbData` bytes, which is copied, wiped and freed exactly once.
    unsafe {
        let succeeded = match direction {
            Direction::Protect => CryptProtectData(&input, null, &entropy, null.cast(), null.cast(), flags, &mut output),
            Direction::Unprotect => {
                CryptUnprotectData(&input, std::ptr::null_mut(), &entropy, null.cast(), null.cast(), flags, &mut output)
            }
        };
        if succeeded == 0 {
            return Err(SecretError::Dpapi(GetLastError()));
        }
        let bytes = std::slice::from_raw_parts_mut(output.pbData, output.cbData as usize);
        let result = bytes.to_vec();
        wipe(bytes);
        LocalFree(output.pbData.cast());
        Ok(result)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::process::testing::TempDir;

    fn session() -> StoredSession {
        StoredSession {
            platform: "messenger".into(),
            // Larger than Credential Manager allows.
            cookies: Cookies::from_iter([("c_user", "1".to_owned()), ("xs", "hunter2".repeat(1000))]),
            native_session: Some(NativeSession {
                access_token: "hunter2".into(),
                app_id: "a".into(),
                device_id: "d".into(),
                family_device_id: "f".into(),
                machine_id: None,
            }),
            account_id: Some("1".into()),
        }
    }

    #[test]
    fn database_key_is_created_once() {
        let root = TempDir::new();
        let key = load_or_create_database_key(root.path()).unwrap();
        assert_ne!(key.expose(), &[0; 32]);
        std::fs::write(database_path(root.path()), "data").unwrap();
        assert_eq!(load_or_create_database_key(root.path()).unwrap(), key);
        let file = std::fs::read(root.path().join("database.key")).unwrap();
        assert!(!file.windows(32).any(|window| window == key.expose()));
        assert_eq!(std::fs::read_dir(root.path()).unwrap().count(), 2, "no temporary files are left");
    }

    #[test]
    fn concurrent_first_starts_agree_on_one_key() {
        let root = TempDir::new();
        let keys: Vec<_> = std::thread::scope(|scope| {
            let threads: Vec<_> =
                (0..8).map(|_| scope.spawn(|| load_or_create_database_key(root.path()).unwrap())).collect();
            threads.into_iter().map(|thread| thread.join().unwrap()).collect()
        });
        assert!(keys.iter().all(|key| *key == keys[0]));
    }

    #[test]
    fn never_replaces_the_key_of_an_existing_database() {
        for provider in ProviderId::ALL {
            let root = TempDir::new();
            let dir = provider_dir(root.path(), provider);
            std::fs::create_dir_all(&dir).unwrap();
            std::fs::write(database_path(&dir), "data").unwrap();
            let error = load_or_create_database_key(root.path()).unwrap_err();
            assert!(matches!(error, SecretError::MissingDatabaseKey), "{provider}");
            assert!(!root.path().join("database.key").exists());
        }
    }

    #[test]
    fn an_unreadable_key_is_an_error_and_is_kept() {
        let root = TempDir::new();
        let path = root.path().join("database.key");
        for damaged in [&b"damaged"[..], b""] {
            std::fs::write(&path, damaged).unwrap();
            assert!(load_or_create_database_key(root.path()).is_err());
            assert_eq!(std::fs::read(&path).unwrap(), damaged);
        }
        write_protected(&path, b"short", "database-key", true).unwrap();
        assert!(matches!(load_or_create_database_key(root.path()), Err(SecretError::Corrupt)));
    }

    #[test]
    fn sessions_round_trip_per_provider() {
        let root = TempDir::new();
        let store = SessionStore::new(root.path());
        assert!(store.load(ProviderId::Messenger).unwrap().is_none());
        store.save(ProviderId::Messenger, &session()).unwrap();
        store.save(ProviderId::Messenger, &session()).unwrap();
        assert_eq!(store.load(ProviderId::Messenger).unwrap().unwrap(), session());
        assert!(store.load(ProviderId::Instagram).unwrap().is_none());
        // A file moved to another provider does not decrypt.
        std::fs::copy(store.path(ProviderId::Messenger), store.path(ProviderId::Instagram)).unwrap();
        assert!(matches!(store.load(ProviderId::Instagram), Err(SecretError::Dpapi(_))));
        store.delete(ProviderId::Messenger).unwrap();
        store.delete(ProviderId::Messenger).unwrap();
        assert!(store.load(ProviderId::Messenger).unwrap().is_none());
    }

    #[test]
    fn debug_output_is_redacted() {
        let text = format!("{:?} {:?}", session(), DatabaseKey::from_bytes([7; 32]));
        assert!(!text.contains("hunter2") && !text.contains("7, 7"), "{text}");
        assert!(text.contains("\"xs\""));
    }

    #[test]
    fn stored_session_json_matches_the_backend() {
        let json = r#"{"platform":"messenger","cookies":{},"nativeSession":null}"#;
        let session: StoredSession = serde_json::from_str(json).unwrap();
        assert_eq!((session.account_id, session.native_session), (None, None));
    }
}
