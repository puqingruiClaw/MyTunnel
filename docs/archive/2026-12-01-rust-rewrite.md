# MyTunnel Rust rewrite acceptance plan

The Rust version has shipped. This plan is archived. See [project status](../../ROADMAP.md) for acceptance results.

## Swift baseline

MyTunnel already supported multiple tunnels in its macOS main window and menu bar. SwiftData stored host and forwarding settings, and Keychain held passwords and private-key passphrases. [AppState.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/App/AppState.swift) initiated connections. A successful return from the engine required both authentication and forwarding to be ready. [Engine protocol](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH/SSHEngine.swift)

Two gaps affected migration. SSH config import previewed jump hosts but saved only host records. The default libssh2 engine returned an error for jump chains. [Import implementation](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/Import/ImportWizardViewModel.swift) · [Engine implementation](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH/LibSSH2Engine.swift)

## Agreed scope

Use Rust for the main window, menu bar, storage, keychain integration, and tunnel runtime. Delegate the SSH protocol, user configuration, and jump hosts to the system OpenSSH client. Import legacy SwiftData profiles read-only into a separate store.

[Core Tunnel](https://codinn.com/tunnel/) also lists tags, advanced per-host options, import and export, sync, and AppleScript automation. Actual migration needs determine which features belong in the first release.

## Acceptance sequence

| Scenario | Pass criteria |
| --- | --- |
| Existing profiles and credentials | Test passwords, encrypted private keys, and agent authentication. After upgrading, connect to existing tunnels from the app. Profile files, logs, and subprocess arguments must contain no passwords or passphrases. |
| Three forwarding types | In an isolated sshd environment, obtain a known service response through each local, remote, and SOCKS5 entry point. The UI reports failure if the port is busy or the server rejects forwarding. |
| SSH config and jump hosts | Select a file with a host alias and ProxyJump. Reach a target accessible only through the jump host and receive the expected response. A changed known host key must fail the connection and stop retries. |
| Concurrent tunnels and reconnection | Connect two tunnels. Stopping one must leave the other carrying traffic. Reconnect after a network interruption or sleep and wake. A manual stop during reconnection must prevent another child process from starting. |
| Desktop delivery | In the packaged app, create and connect a tunnel, close the main window, stop and start it from the menu bar, and quit. Check the actual UI and traffic and confirm that quitting releases the listen port. |

## Pre-rewrite checks

On 2026-12-01, all 17 Swift configuration-builder tests passed. System OpenSSH parsed arguments for all three forwarding types. These checks recorded configuration generation before the rewrite. The Rust loopback SSH acceptance tests use a separate test service.
