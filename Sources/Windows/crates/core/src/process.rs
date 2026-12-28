//! Runs the backend sidecar, one process per provider.

use std::ffi::c_void;
use std::fs::{self, File, OpenOptions};
use std::io::{self, Write};
use std::os::windows::io::{AsRawHandle, FromRawHandle, OwnedHandle};
use std::os::windows::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{ChildStdin, Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, OnceLock, PoisonError};
use std::time::{Duration, Instant};

use windows_sys::Win32::System::JobObjects::{
    AssignProcessToJobObject, CreateJobObjectW, JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE,
    JOBOBJECT_EXTENDED_LIMIT_INFORMATION, JobObjectExtendedLimitInformation, SetInformationJobObject,
    TerminateJobObject,
};
use windows_sys::Win32::System::Threading::CREATE_NO_WINDOW;

use crate::api::{BackendClient, Health};
use crate::model::ProviderId;
use crate::secrets::{Cookies, DatabaseKey, SecretError, load_or_create_database_key};
use crate::transport::{UnixHttpTransport, socket_path_fits};
use crate::usecase::cookies::parse_session_cookies;

const MAX_LOG_SIZE: u64 = 5 * 1024 * 1024;
/// Database migrations run before the backend listens.
const READY_TIMEOUT: Duration = Duration::from_secs(30);
/// The backend gives open requests 5 seconds before it exits.
const STOP_TIMEOUT: Duration = Duration::from_secs(8);
const KILL_TIMEOUT: Duration = Duration::from_secs(3);

#[derive(Debug, thiserror::Error)]
pub enum ProcessError {
    #[error("MessengerBackend.exe is missing. Reinstall the app.")]
    ExecutableMissing,
    #[error("The local data folder is not available.")]
    NoDataDirectory,
    #[error("The path of the local data folder is too long.")]
    SocketPathTooLong,
    /// Another copy of the app is running this provider.
    #[error("The backend is already in use by another window of this app.")]
    AlreadyRunning,
    #[error(transparent)]
    Secret(#[from] SecretError),
    #[error("Could not start the backend: {0}")]
    Io(#[from] io::Error),
    /// See `backend.log` in the provider's folder.
    #[error("The backend stopped while starting (exit code {})", code.map_or("unknown".into(), |c| c.to_string()))]
    ExitedEarly { code: Option<i32> },
    #[error("The local Messenger backend did not become ready.")]
    NotReady,
    #[error("The backend did not stop.")]
    DidNotStop,
    /// The browser sign-in helper failed; the text comes from the helper and is safe to show.
    #[error("{0}")]
    HelperFailed(String),
}

/// How a backend process ended.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct BackendExit {
    pub code: Option<i32>,
    /// `true` after [`BackendProcess::stop`] or [`BackendProcess::restart`]; otherwise a crash.
    pub requested: bool,
}

// ---------------------------------------------------------------------------------------------
// Locations

/// Folder of the app's data: `MESSENGER_DATA_DIR`, or `%LOCALAPPDATA%\MessengerNative`.
pub fn data_root() -> Result<PathBuf, ProcessError> {
    let variable = |name| std::env::var_os(name).filter(|value| !value.is_empty()).map(PathBuf::from);
    if let Some(root) = variable("MESSENGER_DATA_DIR") {
        return Ok(std::path::absolute(root)?);
    }
    variable("LOCALAPPDATA").map(|dir| dir.join("MessengerNative")).ok_or(ProcessError::NoDataDirectory)
}

/// Folder of one provider under the data root. Messenger uses the root itself.
pub fn provider_dir(root: &Path, provider: ProviderId) -> PathBuf {
    match provider {
        ProviderId::Messenger => root.to_path_buf(),
        ProviderId::Instagram => root.join("Instagram"),
        ProviderId::Zalo => root.join("Zalo"),
        ProviderId::Telegram => root.join("Telegram"),
        ProviderId::WhatsApp => root.join("WhatsApp"),
    }
}

/// Database file in a provider's folder.
pub fn database_path(provider_dir: &Path) -> PathBuf {
    provider_dir.join("messenger.sqlite")
}

/// `MESSENGER_BACKEND_PATH`, or `MessengerBackend.exe` next to this program.
pub fn locate_backend() -> Result<PathBuf, ProcessError> {
    let path = match std::env::var_os("MESSENGER_BACKEND_PATH").filter(|value| !value.is_empty()) {
        Some(path) => PathBuf::from(path),
        None => std::env::current_exe()?.with_file_name("MessengerBackend.exe"),
    };
    if path.is_file() { Ok(path) } else { Err(ProcessError::ExecutableMissing) }
}

/// `backend.sock` in the provider's folder. When that is too long for a socket address, a short
/// name in a folder of the user's profile that other users cannot open.
fn socket_path(dir: &Path) -> Result<PathBuf, ProcessError> {
    let path = dir.join("backend.sock");
    if socket_path_fits(&path) {
        return Ok(path);
    }
    // FNV-1a keeps the name stable for one data folder.
    let hash = dir.to_string_lossy().to_lowercase().bytes().fold(0xcbf2_9ce4_8422_2325_u64, |hash, byte| {
        (hash ^ u64::from(byte)).wrapping_mul(0x0100_0000_01b3)
    });
    [("LOCALAPPDATA", "MNSock"), ("USERPROFILE", ".mnsock")]
        .into_iter()
        .filter_map(|(variable, folder)| Some(PathBuf::from(std::env::var_os(variable)?).join(folder)))
        .map(|folder| folder.join(format!("{hash:016x}.sock")))
        .find(|path| socket_path_fits(path))
        .ok_or(ProcessError::SocketPathTooLong)
}

// ---------------------------------------------------------------------------------------------
// Process

type KeySource = Arc<dyn Fn(&Path) -> Result<DatabaseKey, SecretError> + Send + Sync>;

/// Where to find the backend and its data. `None` uses the defaults.
#[derive(Clone, Default)]
pub struct BackendOptions {
    /// Default: [`locate_backend`].
    pub executable: Option<PathBuf>,
    /// Default: [`data_root`].
    pub data_root: Option<PathBuf>,
    /// Default: [`load_or_create_database_key`]. Receives the data root.
    pub key_source: Option<KeySource>,
}

/// Handle to one provider's backend. Clones share the process.
///
/// Dropping the last clone stops the backend in the background, and Windows ends it if this
/// program exits or crashes. Call [`Self::stop_blocking`] on quit so it can close its database.
#[derive(Clone)]
pub struct BackendProcess {
    inner: Arc<Inner>,
}

struct Inner {
    provider: ProviderId,
    options: BackendOptions,
    /// Held while starting or stopping, so those never overlap.
    transition: Mutex<()>,
    running: Mutex<Option<Running>>,
}

struct Running {
    /// Closing it asks the backend to shut down.
    stdin: Option<ChildStdin>,
    job: Job,
    exit: Arc<OnceLock<BackendExit>>,
    /// Closed when the process has exited.
    exited: async_channel::Receiver<()>,
    stop_requested: Arc<AtomicBool>,
    socket_path: PathBuf,
}

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}

impl BackendProcess {
    pub fn new(provider: ProviderId) -> Self {
        Self::with_options(provider, BackendOptions::default())
    }

    pub fn with_options(provider: ProviderId, options: BackendOptions) -> Self {
        let inner = Inner { provider, options, transition: Mutex::new(()), running: Mutex::new(None) };
        Self { inner: Arc::new(inner) }
    }

    pub fn provider(&self) -> ProviderId {
        self.inner.provider
    }

    pub fn is_running(&self) -> bool {
        lock(&self.inner.running).as_ref().is_some_and(|running| running.exit.get().is_none())
    }

    /// Socket of the running backend.
    pub fn socket_path(&self) -> Option<PathBuf> {
        let running = lock(&self.inner.running);
        running.as_ref().filter(|r| r.exit.get().is_none()).map(|r| r.socket_path.clone())
    }

    /// Client for the running backend. Signed-in endpoints need the account id.
    pub fn client(&self, account_id: Option<String>) -> Option<BackendClient> {
        Some(BackendClient::new(self.socket_path()?, account_id))
    }

    /// Folder with this provider's database and `backend.log`.
    pub fn data_dir(&self) -> Result<PathBuf, ProcessError> {
        Ok(provider_dir(&self.inner.root()?, self.inner.provider))
    }

    /// Folder that files must be in before Messenger can send them.
    pub fn staging_dir(&self) -> Result<PathBuf, ProcessError> {
        Ok(self.data_dir()?.join("Staging"))
    }

    /// Starts the backend and waits until it answers. Does nothing when it is running.
    pub async fn start(&self) -> Result<(), ProcessError> {
        let inner = self.inner.clone();
        blocking::unblock(move || inner.start()).await
    }

    /// Asks the backend to shut down and waits; ends it after 8 seconds.
    pub async fn stop(&self) -> Result<(), ProcessError> {
        let inner = self.inner.clone();
        blocking::unblock(move || inner.stop()).await
    }

    /// [`Self::stop`] for when the program is quitting.
    pub fn stop_blocking(&self) -> Result<(), ProcessError> {
        self.inner.stop()
    }

    pub async fn restart(&self) -> Result<(), ProcessError> {
        self.stop().await?;
        self.start().await
    }

    /// Waits for the current process to end. `None` when none was started or it was stopped.
    pub async fn wait_for_exit(&self) -> Option<BackendExit> {
        let (exited, exit) = {
            let running = lock(&self.inner.running);
            let running = running.as_ref()?;
            (running.exited.clone(), running.exit.clone())
        };
        // Nothing is ever sent; the channel only closes.
        let _ = exited.recv().await;
        exit.get().copied()
    }
}

impl Inner {
    fn root(&self) -> Result<PathBuf, ProcessError> {
        self.options.data_root.clone().map_or_else(data_root, Ok)
    }

    fn start(&self) -> Result<(), ProcessError> {
        let _transition = lock(&self.transition);
        if lock(&self.running).as_ref().is_some_and(|running| running.exit.get().is_none()) {
            return Ok(());
        }
        let executable = self.options.executable.clone().map_or_else(locate_backend, Ok)?;
        let root = self.root()?;
        let dir = provider_dir(&root, self.provider);
        fs::create_dir_all(dir.join("Staging"))?;
        let socket_path = socket_path(&dir)?;
        if let Some(parent) = socket_path.parent() {
            fs::create_dir_all(parent)?;
        }

        // An earlier process may still be shutting down. Do not confuse it with the new one.
        let transport = UnixHttpTransport::new(&socket_path).with_timeout(Duration::from_secs(5));
        let deadline = Instant::now() + STOP_TIMEOUT;
        while transport.can_connect() {
            if Instant::now() >= deadline {
                return Err(ProcessError::AlreadyRunning);
            }
            std::thread::sleep(Duration::from_millis(100));
        }

        let key = match &self.options.key_source {
            Some(source) => source(&root)?,
            None => load_or_create_database_key(&root)?,
        };
        let mut running = self.spawn(&executable, &dir, socket_path)?;
        if let Some(stdin) = &mut running.stdin {
            // A failure here means the process has ended, which the loop below reports.
            let _ = stdin.write_all(key.expose()).and_then(|()| stdin.flush());
        }
        drop(key);

        let deadline = Instant::now() + READY_TIMEOUT;
        loop {
            let ready = transport
                .request("GET", "/v1/health", None, None)
                .ok()
                .and_then(|body| serde_json::from_slice::<Health>(&body).ok())
                .is_some_and(|health| health.status == "ready");
            if let Some(exit) = running.exit.get() {
                return Err(ProcessError::ExitedEarly { code: exit.code });
            }
            if ready {
                *lock(&self.running) = Some(running);
                return Ok(());
            }
            if Instant::now() >= deadline {
                running.shut_down()?;
                return Err(ProcessError::NotReady);
            }
            std::thread::sleep(Duration::from_millis(50));
        }
    }

    fn spawn(&self, executable: &Path, dir: &Path, socket_path: PathBuf) -> Result<Running, ProcessError> {
        let job = Job::new()?;
        let mut child = Command::new(executable)
            .args(["-provider", self.provider.as_str(), "-socket"])
            .arg(&socket_path)
            .arg("-database")
            .arg(database_path(dir))
            .stdin(Stdio::piped())
            .stdout(Stdio::null())
            .stderr(open_log(&dir.join("backend.log")).map_or_else(|_| Stdio::null(), Stdio::from))
            .creation_flags(CREATE_NO_WINDOW)
            .spawn()?;
        if let Err(error) = job.assign(child.as_raw_handle()) {
            let _ = child.kill();
            return Err(error.into());
        }

        let stdin = child.stdin.take();
        let (sender, exited) = async_channel::bounded(1);
        let (exit, stop_requested) = (Arc::new(OnceLock::new()), Arc::new(AtomicBool::new(false)));
        let running = Running {
            stdin,
            job,
            exit: exit.clone(),
            exited,
            stop_requested: stop_requested.clone(),
            socket_path,
        };
        std::thread::Builder::new().name(format!("{}-backend-exit", self.provider)).spawn(move || {
            let code = child.wait().ok().and_then(|status| status.code());
            let _ = exit.set(BackendExit { code, requested: stop_requested.load(Ordering::SeqCst) });
            drop(sender);
        })?;
        Ok(running)
    }

    fn stop(&self) -> Result<(), ProcessError> {
        let _transition = lock(&self.transition);
        let running = lock(&self.running).take();
        running.map_or(Ok(()), |mut running| running.shut_down())
    }
}

impl Drop for Inner {
    fn drop(&mut self) {
        let running = self.running.get_mut().unwrap_or_else(PoisonError::into_inner).take();
        if let Some(mut running) = running {
            // If the thread cannot start, dropping `running` closes the job, which ends the backend.
            let _ = std::thread::Builder::new().spawn(move || running.shut_down());
        }
    }
}

impl Running {
    fn shut_down(&mut self) -> Result<(), ProcessError> {
        self.stop_requested.store(true, Ordering::SeqCst);
        drop(self.stdin.take());
        if self.wait(STOP_TIMEOUT) {
            return Ok(());
        }
        self.job.terminate();
        if self.wait(KILL_TIMEOUT) { Ok(()) } else { Err(ProcessError::DidNotStop) }
    }

    fn wait(&self, timeout: Duration) -> bool {
        let deadline = Instant::now() + timeout;
        while self.exit.get().is_none() {
            if Instant::now() >= deadline {
                return false;
            }
            std::thread::sleep(Duration::from_millis(20));
        }
        true
    }
}

/// Opens the log for appending. A log over 5 MB becomes `backend.log.1` first.
fn open_log(path: &Path) -> io::Result<File> {
    if fs::metadata(path).is_ok_and(|metadata| metadata.len() > MAX_LOG_SIZE) {
        let previous = path.with_extension("log.1");
        if fs::rename(path, previous).is_err() {
            File::create(path)?;
        }
    }
    OpenOptions::new().create(true).append(true).open(path)
}

/// A job object that ends its processes when its last handle closes, even if this program crashes.
struct Job(OwnedHandle);

impl Job {
    fn new() -> io::Result<Self> {
        // SAFETY: null arguments ask for an unnamed job with default security. A non-null result
        // is a handle that this value owns. `limits` is plain data of the size passed.
        unsafe {
            let handle = CreateJobObjectW(std::ptr::null(), std::ptr::null());
            if handle.is_null() {
                return Err(io::Error::last_os_error());
            }
            let job = Self(OwnedHandle::from_raw_handle(handle));
            let mut limits: JOBOBJECT_EXTENDED_LIMIT_INFORMATION = std::mem::zeroed();
            limits.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
            let size = size_of_val(&limits) as u32;
            let limits = (&raw const limits).cast::<c_void>();
            if SetInformationJobObject(handle, JobObjectExtendedLimitInformation, limits, size) == 0 {
                return Err(io::Error::last_os_error());
            }
            Ok(job)
        }
    }

    fn assign(&self, process: *mut c_void) -> io::Result<()> {
        // SAFETY: both handles are open for the duration of the call.
        if unsafe { AssignProcessToJobObject(self.0.as_raw_handle(), process) } == 0 {
            return Err(io::Error::last_os_error());
        }
        Ok(())
    }

    fn terminate(&self) {
        // SAFETY: the handle is open. Failure shows up as the process not exiting.
        unsafe { TerminateJobObject(self.0.as_raw_handle(), 1) };
    }
}

// ---------------------------------------------------------------------------------------------
// Browser sign-in

/// How the helper gets cookies from a browser.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum BrowserLogin {
    /// Read an existing Messenger session from an installed browser.
    MessengerFromBrowser,
    /// Open a browser window and wait for the user to sign in to Messenger.
    MessengerLogin,
    /// Open a browser window and wait for the user to sign in to Instagram.
    InstagramLogin,
}

/// Runs the browser helper and returns its cookies. This can take minutes while the user signs
/// in. Check the result with [`crate::usecase::cookies::validated_cookies`].
pub async fn browser_login(login: BrowserLogin) -> Result<Cookies, ProcessError> {
    let arguments: &[&str] = match login {
        BrowserLogin::MessengerFromBrowser => &["cookie-import", "--from-browser"],
        BrowserLogin::MessengerLogin => &["cookie-import", "--login"],
        BrowserLogin::InstagramLogin => &["instagram-cookie-login"],
    };
    blocking::unblock(move || {
        // Not in a job: that would also close the user's browser.
        let output = Command::new(locate_backend()?)
            .args(arguments)
            .stdin(Stdio::null())
            .creation_flags(CREATE_NO_WINDOW)
            .output()?;
        if output.status.success() {
            return Ok(parse_session_cookies(&String::from_utf8_lossy(&output.stdout)));
        }
        let message = String::from_utf8_lossy(&output.stderr).trim().to_owned();
        Err(ProcessError::HelperFailed(if message.is_empty() { "Browser sign-in failed.".into() } else { message }))
    })
    .await
}

#[cfg(test)]
pub(crate) mod testing {
    use std::path::{Path, PathBuf};

    /// A folder that is deleted when dropped.
    pub struct TempDir(PathBuf);

    impl TempDir {
        pub fn new() -> Self {
            let name = format!("mc-{}", &uuid::Uuid::new_v4().simple().to_string()[..12]);
            let path = std::env::temp_dir().join(name);
            std::fs::create_dir(&path).unwrap();
            Self(path)
        }

        pub fn path(&self) -> &Path {
            &self.0
        }
    }

    impl Drop for TempDir {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::testing::TempDir;
    use super::*;

    #[test]
    fn provider_folders() {
        let root = Path::new("C:\\data");
        assert_eq!(provider_dir(root, ProviderId::Messenger), root);
        assert_eq!(provider_dir(root, ProviderId::Zalo), root.join("Zalo"));
    }

    #[test]
    fn long_socket_paths_fall_back() {
        let short = Path::new("C:\\data");
        assert_eq!(socket_path(short).unwrap(), short.join("backend.sock"));
        let long = PathBuf::from("C:\\").join("x".repeat(120));
        let fallback = socket_path(&long).unwrap();
        assert!(socket_path_fits(&fallback));
        assert_eq!(socket_path(&long).unwrap(), fallback);
        assert_ne!(socket_path(&long.join("Zalo")).unwrap(), fallback);
    }

    #[test]
    fn log_rotates_at_five_megabytes() {
        let dir = TempDir::new();
        let path = dir.path().join("backend.log");
        open_log(&path).unwrap().write_all(b"first").unwrap();
        open_log(&path).unwrap().write_all(b" second").unwrap();
        assert_eq!(fs::read(&path).unwrap(), b"first second");
        OpenOptions::new().write(true).open(&path).unwrap().set_len(MAX_LOG_SIZE + 1).unwrap();
        open_log(&path).unwrap();
        assert_eq!(fs::metadata(&path).unwrap().len(), 0);
        assert_eq!(fs::metadata(dir.path().join("backend.log.1")).unwrap().len(), MAX_LOG_SIZE + 1);
    }

    #[test]
    fn missing_executable_and_early_exit() {
        let dir = TempDir::new();
        let start = |executable: PathBuf| {
            let options = BackendOptions {
                executable: Some(executable),
                data_root: Some(dir.path().to_path_buf()),
                key_source: Some(Arc::new(|_| Ok(DatabaseKey::from_bytes([1; 32])))),
            };
            let process = BackendProcess::with_options(ProviderId::Zalo, options);
            let result = futures_lite::future::block_on(process.start());
            assert!(!process.is_running() && process.client(None).is_none());
            assert_eq!(futures_lite::future::block_on(process.wait_for_exit()), None);
            result.unwrap_err()
        };
        assert!(matches!(start("C:\\missing.exe".into()), ProcessError::Io(_)));
        // `whoami` rejects the arguments and exits.
        let whoami = PathBuf::from(std::env::var_os("SystemRoot").unwrap()).join("System32\\whoami.exe");
        assert!(matches!(start(whoami), ProcessError::ExitedEarly { code: Some(1) }));
        assert!(dir.path().join("Zalo\\Staging").is_dir());
    }
}
