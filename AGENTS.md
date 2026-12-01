# MyTunnel project guidelines

MyTunnel manages SSH port forwarding on macOS 14 and later. Cargo builds the Rust application. AppKit provides the main window and menu bar, and the system OpenSSH client establishes connections.

## Repository layout

| Directory | Purpose |
| --- | --- |
| `rust/` | Application entry point, native UI, configuration storage, SSH lifecycle, login keychain, and session log. See [Cargo.toml](Cargo.toml) for dependencies. |
| `scripts/` | Application and DMG packaging, and SSH integration tests. |
| `Tests/Fixtures/` | Fixed keys and configuration for the local Docker SSH service used by `make sshd-smoke`. |
| `docs/` | The current user guide lives in `guides/`. Earlier designs, release notes, and completed plans live in `archive/`. |

## Engineering conventions

- Report a tunnel as connected only after OpenSSH confirms forwarding. When stopping, retrying, or quitting, reap the connection's child process and its jump-host processes.
- SSH configuration import enumerates host aliases. The system OpenSSH client reads the selected trusted file when connecting. Changes to configuration handling must cover both imported and manually configured forwarding rules.
- Store passwords and private-key passphrases in the login keychain. Configuration files contain references. The askpass helper supplies credentials only to verified processes started for the current connection.
- Set `MYTUNNEL_DATA_DIR` to isolate test configuration from user data. Import legacy SwiftData databases explicitly in read-only mode. Save new configuration with atomic writes that detect conflicts.

## Verification

Run the app with `cargo run --locked` and package it with `make app`. For a local change, filter tests by module, for example `cargo test --locked model::`. For changes across modules, run `make test` and `make lint`.

For connection, credential, or lifecycle changes, run `python3 scripts/test-rust-ssh.py` in a Python environment with `asyncssh` and `bcrypt`. The test generates its own SSH identities and listens on loopback. Verify menu bar operations and cleanup on quit in the macOS app.

## Further reading

[User guide](docs/guides/rust-app.md) · [Migrate from an earlier version](docs/guides/rust-app.md#migrate-from-the-swift-version-of-mytunnel) · [Project status and verification](ROADMAP.md) · [Archived Swift Beta design](docs/archive/swift-beta/DESIGN.md)
