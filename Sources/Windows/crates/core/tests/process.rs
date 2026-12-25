//! Process lifecycle against a fake backend: this same program, started with `-socket`.
//! It has its own `main` because the default test harness rejects the backend's arguments.

use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::{Duration, Instant};

use futures_lite::future::block_on;
use messenger_core::model::ProviderId;
use messenger_core::process::{BackendExit, BackendOptions, BackendProcess, ProcessError, provider_dir};
use messenger_core::secrets::DatabaseKey;
use messenger_core::transport::UnixHttpTransport;
use socket2::{Domain, SockAddr, Socket, Type};

const KEY: [u8; 32] = [0xa5; 32];

fn main() {
    let arguments: Vec<_> = std::env::args().collect();
    if let Some(index) = arguments.iter().position(|argument| argument == "-socket") {
        return fake_backend(Path::new(&arguments[index + 1]), Path::new(&arguments[index + 3]));
    }
    let tests: [(&str, fn()); 6] = [
        ("start, restart and stop", start_restart_and_stop),
        ("a crash is reported", a_crash_is_reported),
        ("dropping the handle stops the backend", dropping_stops),
        ("a long data path still works", long_data_path),
        ("a second instance is refused", second_instance_is_refused),
        ("a stuck backend is ended", a_stuck_backend_is_ended),
    ];
    for (name, test) in tests {
        test();
        println!("test {name} ... ok");
    }
}

/// Creates its socket after reading the key and exits when stdin closes, unless a `stuck` file
/// is next to the database.
fn fake_backend(socket: &Path, database: &Path) {
    let dir = database.parent().unwrap().to_path_buf();
    let mut key = [0; 32];
    std::io::stdin().read_exact(&mut key).unwrap();
    std::fs::write(dir.join("received-key"), key).unwrap();
    eprintln!("launched");
    let _ = std::fs::remove_file(socket);
    let listener = Socket::new(Domain::UNIX, Type::STREAM, None).unwrap();
    listener.bind(&SockAddr::unix(socket).unwrap()).unwrap();
    listener.listen(8).unwrap();
    std::thread::spawn(move || {
        let _ = std::io::stdin().read_to_end(&mut Vec::new());
        if !dir.join("stuck").exists() {
            std::process::exit(0);
        }
    });
    loop {
        let (mut client, _) = listener.accept().unwrap();
        let mut buffer = [0; 4096];
        let count = client.read(&mut buffer).unwrap_or(0);
        if buffer[..count].starts_with(b"GET /crash") {
            std::process::exit(3);
        }
        let body = r#"{"status":"ready","connectionStatus":"ready","protocolVersion":1}"#;
        let _ = write!(client, "HTTP/1.1 200 OK\r\nContent-Length: {}\r\n\r\n{body}", body.len());
    }
}

struct Fixture {
    root: PathBuf,
    process: BackendProcess,
}

impl Fixture {
    fn new() -> Self {
        Self::at(std::env::temp_dir().join(format!("mc-{}", &uuid::Uuid::new_v4().simple().to_string()[..12])))
    }

    fn at(root: PathBuf) -> Self {
        std::fs::create_dir_all(&root).unwrap();
        let process = Self::process(&root);
        Self { root, process }
    }

    fn process(root: &Path) -> BackendProcess {
        BackendProcess::with_options(
            ProviderId::Instagram,
            BackendOptions {
                executable: Some(std::env::current_exe().unwrap()),
                data_root: Some(root.to_path_buf()),
                key_source: Some(Arc::new(|_| Ok(DatabaseKey::from_bytes(KEY)))),
            },
        )
    }

    fn dir(&self) -> PathBuf {
        provider_dir(&self.root, ProviderId::Instagram)
    }

    fn launches(&self) -> usize {
        std::fs::read_to_string(self.dir().join("backend.log")).unwrap().matches("launched").count()
    }
}

impl Drop for Fixture {
    fn drop(&mut self) {
        let _ = self.process.stop_blocking();
        let _ = std::fs::remove_dir_all(&self.root);
    }
}

fn start_restart_and_stop() {
    let fixture = Fixture::new();
    let process = &fixture.process;
    block_on(process.start()).unwrap();
    assert!(process.is_running());
    assert_eq!(std::fs::read(fixture.dir().join("received-key")).unwrap(), KEY);
    assert_eq!(block_on(process.client(None).unwrap().health()).unwrap().status, "ready");
    block_on(process.start()).unwrap();
    assert_eq!(fixture.launches(), 1, "starting twice does nothing");

    block_on(process.restart()).unwrap();
    assert!(process.is_running());
    assert_eq!(fixture.launches(), 2);

    let watcher = std::thread::spawn({
        let process = process.clone();
        move || block_on(process.wait_for_exit())
    });
    std::thread::sleep(Duration::from_millis(200));
    let started = Instant::now();
    block_on(process.stop()).unwrap();
    assert!(started.elapsed() < Duration::from_secs(4), "closing stdin is enough");
    assert_eq!(watcher.join().unwrap(), Some(BackendExit { code: Some(0), requested: true }));
    assert!(!process.is_running() && process.client(None).is_none());
    block_on(process.stop()).unwrap();
}

fn a_crash_is_reported() {
    let fixture = Fixture::new();
    block_on(fixture.process.start()).unwrap();
    let socket = fixture.process.socket_path().unwrap();
    assert!(UnixHttpTransport::new(socket).request("GET", "/crash", None, None).is_err());
    let exit = block_on(fixture.process.wait_for_exit());
    assert_eq!(exit, Some(BackendExit { code: Some(3), requested: false }));
    assert!(!fixture.process.is_running());
    block_on(fixture.process.start()).unwrap();
    assert_eq!(fixture.launches(), 2);
}

fn dropping_stops() {
    let mut fixture = Fixture::new();
    block_on(fixture.process.start()).unwrap();
    let transport = UnixHttpTransport::new(fixture.process.socket_path().unwrap());
    fixture.process = BackendProcess::new(ProviderId::Instagram);
    let deadline = Instant::now() + Duration::from_secs(5);
    while transport.can_connect() {
        assert!(Instant::now() < deadline, "the backend outlived its handle");
        std::thread::sleep(Duration::from_millis(50));
    }
}

fn long_data_path() {
    let name = format!("mc-{}", uuid::Uuid::new_v4().simple());
    let fixture = Fixture::at(std::env::temp_dir().join(&name).join("x".repeat(90)));
    block_on(fixture.process.start()).unwrap();
    let socket = fixture.process.socket_path().unwrap();
    assert!(!socket.starts_with(&fixture.root));
    assert!(block_on(fixture.process.client(None).unwrap().health()).is_ok());
    drop(fixture);
    let _ = std::fs::remove_file(socket);
    let _ = std::fs::remove_dir_all(std::env::temp_dir().join(name));
}

fn second_instance_is_refused() {
    let fixture = Fixture::new();
    block_on(fixture.process.start()).unwrap();
    let second = Fixture::process(&fixture.root);
    assert!(matches!(block_on(second.start()), Err(ProcessError::AlreadyRunning)));
    assert!(fixture.process.is_running(), "the first instance keeps working");
}

fn a_stuck_backend_is_ended() {
    let fixture = Fixture::new();
    std::fs::create_dir_all(fixture.dir()).unwrap();
    std::fs::write(fixture.dir().join("stuck"), "").unwrap();
    block_on(fixture.process.start()).unwrap();
    let transport = UnixHttpTransport::new(fixture.process.socket_path().unwrap());
    let started = Instant::now();
    block_on(fixture.process.stop()).unwrap();
    assert!((8..12).contains(&started.elapsed().as_secs()));
    assert!(!transport.can_connect());
}
