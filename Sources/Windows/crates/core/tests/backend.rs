//! Runs the real Go backend: `cargo test -p messenger-core --test backend -- --ignored`.
//! Set `MESSENGER_BACKEND_PATH`, or build it to `build/windows/MessengerBackend.exe`.

use std::path::Path;

use futures_lite::future::block_on;
use messenger_core::api::messenger::MessengerApi;
use messenger_core::api::whatsapp::WhatsAppApi;
use messenger_core::api::zalo::ZaloApi;
use messenger_core::model::ProviderId;
use messenger_core::process::{BackendOptions, BackendProcess, database_path};

#[test]
#[ignore = "needs MessengerBackend.exe"]
fn every_provider_starts_answers_and_stops() {
    let executable = std::env::var_os("MESSENGER_BACKEND_PATH").map_or_else(
        || Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../../build/windows/MessengerBackend.exe"),
        Into::into,
    );
    let root = std::env::temp_dir().join(format!("mc-{}", &uuid::Uuid::new_v4().simple().to_string()[..12]));
    for provider in ProviderId::ALL {
        let process = BackendProcess::with_options(
            provider,
            BackendOptions { executable: Some(executable.clone()), data_root: Some(root.clone()), key_source: None },
        );
        // The second start opens the encrypted database with the saved key.
        for _ in 0..2 {
            block_on(process.start()).unwrap_or_else(|error| {
                let log = std::fs::read_to_string(process.data_dir().unwrap().join("backend.log")).unwrap_or_default();
                panic!("{provider}: {error}\n{log}")
            });
            let client = process.client(None).unwrap();
            assert_eq!(block_on(client.health()).unwrap().status, "ready", "{provider}");
            // Nobody is signed in: the error envelope must parse.
            if provider == ProviderId::Zalo {
                assert_eq!(block_on(ZaloApi::new(client).login_status()).unwrap().user_id, "");
            } else if provider == ProviderId::WhatsApp {
                let status = block_on(WhatsAppApi::new(client).status()).unwrap();
                assert!(!status.authenticated);
            } else {
                assert_eq!(block_on(MessengerApi::new(client).profile(false)).unwrap_err().status(), Some(401));
            }
            let exit = {
                let watched = process.clone();
                let watcher = std::thread::spawn(move || block_on(watched.wait_for_exit()));
                std::thread::sleep(std::time::Duration::from_millis(100));
                block_on(process.stop()).unwrap();
                watcher.join().unwrap().unwrap()
            };
            assert_eq!((exit.code, exit.requested), (Some(0), true), "{provider} stops gracefully");
        }
        let header = std::fs::read(database_path(&process.data_dir().unwrap())).unwrap();
        assert!(!header.starts_with(b"SQLite format 3"), "{provider} database is encrypted");
    }
    std::fs::remove_dir_all(&root).unwrap();
}
