# Backend dependency baseline

The helper builds directly against `messagix`; it does not start a Matrix homeserver or a `bridgev2` runtime. `bridgev2.LoginStep` is used as the data type for the upstream native login flow.

| Component | Pinned version | Source of pin |
| --- | --- | --- |
| `go.mau.fi/mautrix-meta` (`messagix`) | `v0.2611.1-0.20261204034619-0896a5760af3` (pseudo-version từ main 2026-12-04, commit `0896a5760af3`) | `Backend/go.mod`, `Backend/go.sum` |
| `maunium.net/go/mautrix` (`bridgev2.LoginStep`) | `v0.33.0` | `Backend/go.mod`, `Backend/go.sum` |
| `go.mau.fi/whatsmeow` | `v0.0.0-20261116172437-19d61352436f` | `Backend/go.mod`, `Backend/go.sum` |
| Go toolchain | `go1.26.2` | `Backend/go.mod` toolchain directive |
| Swift package dependencies | none | `Package.swift` |

No upstream source fork or patch is currently carried. Upgrades should review the upstream changelog and API changes, update `go.mod`/`go.sum` together, run Go tests and vet, build the packaged helper, and repeat account-level login, sync, send/receive, media, and E2EE restore checks before release. `scripts/copy-go-licenses.sh` generates `manifest.txt` from modules linked into the `sqlite_fts5` helper build and a separate development inventory from the full module graph. A newly linked module without a discovered license file fails packaging until an explicit license source is added.
