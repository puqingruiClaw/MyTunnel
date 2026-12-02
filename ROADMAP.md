# MyTunnel project status

## Current stage

MyTunnel 0.1.5 keeps the enabled sidebar switch in the system accent color when another app has focus. The session overview shows first-hop TCP latency, transfer rates, and byte totals. MyTunnel also supports editable tunnel copies, JSON import and export, English and Simplified Chinese, and migration from the legacy database. [User guide](docs/guides/rust-app.md)

Run `make test`, `make lint`, and `python3 scripts/test-rust-ssh.py` for local Rust verification.

## Open work

Developer ID signing and Apple notarization are planned for a later release.

## Known limitations

The current local build targets Apple Silicon. It requires macOS 14 or later and was tested on macOS 27.2.1. Full-system sleep and wake, authorization to access an actual user's legacy keychain items, and system notification banners have yet to be tested. Core Tunnel proprietary backups, cloud sync, and AppleScript automation are unsupported.

## Recently completed

- 2026-12-02 20:07 Fixed the background appearance of **Enable all tunnels** in light and dark mode. The native switch still handles keyboard and accessibility actions.
- 2026-12-02 18:49 Added batch connect and disconnect across search results and grouped the selected connection’s controls, transport statistics, and forwarding endpoints. [Session activity](docs/guides/rust-app.md#control-all-tunnels-and-read-session-activity)
- 2026-12-02 12:57 Aligned the tunnel list and forwarding columns and added connection status dots. Added editable tunnel copies and JSON transfer for one tunnel or the full list. [Saved tunnels guide](docs/guides/rust-app.md#copy-and-transfer-saved-tunnels)
- 2026-12-01 23:41 Localized the UI, notifications, and session log in Chinese and English. Language selections from the app or menu bar persist across restarts. Packaged the 0.1.2 Apple Silicon DMG.
- 2026-12-01 23:28 Simplified the native tunnel editor. The General tab combines username and host and takes one forwarding rule per row. Credentials, jump hosts, and reconnection settings moved to Advanced. [Editor example](docs/guides/rust-app.md#create-your-first-tunnel)
- 2026-12-01 22:58 Removed the legacy Swift build, test, and SwiftLint GitHub Actions workflows and their configuration.
- 2026-12-01 22:54 Retired 42 Swift source files, 18 Swift test files, the SwiftPM manifest, and SwiftFormat configuration. Kept the Docker SSH fixtures. Git commit `dbbb813` contains the complete project before retirement.
- 2026-12-01 22:53 Archived the Swift Beta design, plan, changelog, user guide, and architecture decisions. Updated Rust packaging and local Docker SSH test instructions. [Historical design](docs/archive/swift-beta/DESIGN.md) · [Rust rewrite acceptance plan](docs/archive/2026-12-01-rust-rewrite.md)
- 2026-12-01 22:29 Designed a graphite and silver tunnel icon. The packaging script generates app icons from the project's PNG master.
- 2026-12-01 22:23 Completed the SSH command panel, forwarding endpoint confirmation, and connection-stage logging for 0.1.1. Built the Apple Silicon app and DMG.
- 2026-12-01 21:30 Completed the Rust tunnel manager, read-only import of legacy profiles, application packaging, and DMG verification. At this stage the Swift sources were retained for compatibility reference.
- 2026-12-01 21:06 Added [project guidelines](AGENTS.md) and a project status page. Updated the README module descriptions and Git ignore rules.

## Recent verification

- 2026-12-02 20:27 The 0.1.5 candidate passed 38 regular tests, four OpenSSH loopback tests, rustfmt, and strict Clippy. Verified the Apple Silicon DMG, app signature, version, and Applications link. The mounted app opened a window and quit normally with an isolated store.
- 2026-12-02 18:57 Verified the 0.1.4 Apple Silicon release candidate with 37 regular tests, four OpenSSH loopback tests, rustfmt, and strict Clippy. Mounted the DMG read-only, checked the signature, version, architecture, and Applications link, and launched and quit its app with an isolated store.
- 2026-12-02 18:49 Passed 37 regular tests, four OpenSSH loopback tests, formatting, and strict Clippy. Transferred 64 KiB through both a direct and a jump-host tunnel and checked directional byte deltas, rates, and RTT. Verified the native switch across filtered profiles, port release, English and Chinese layouts, and light and dark appearances. Opened and quit the signed local preview with an isolated store.
- 2026-12-02 13:06 Passed 34 regular tests, three live OpenSSH tests, formatting, and strict Clippy. In isolated AppKit windows, checked the three status colors, light and dark layouts, and canceling and saving a copy. Saving a copy outside the search filter selected and scrolled to the new entry in a 30-tunnel list. Native file panels exported one and all tunnels. Importing a mixed backup twice added only the new tunnel, confirmed on disk. Canceling the SSH configuration review preserved the store. The signed app bundle opened its main window and quit normally.
- 2026-12-01 23:41 Passed 27 regular tests, three OpenSSH loopback tests, and strict lint. Five isolated AppKit launches verified language switching and preference persistence. The same TCP stream carried data during the switch, and unsaved text and its selection survived. Launched the main window from the read-only DMG and checked the signature, bilingual resources, and image checksum.
- 2026-12-01 23:28 Checked light and dark layouts, Return to save, Escape to cancel, adding and removing multiple rules, input-error location, and preservation of existing settings in an isolated AppKit window. Entering `8282` at both ends produced the expected local forward. Four targeted tests, rustfmt, strict Clippy, and the Apple Silicon app signature check passed.
- 2026-12-01 22:55 After retiring the old project, the Cargo build, rustfmt, strict Clippy, 24 regular tests, and three live loopback SSH tests passed from the repository root. Confirmed that all nine Docker SSH fixture paths existed and the CI files still matched the pre-retirement versions.
- 2026-12-01 22:52 Built and packaged 0.1.1 from scratch in a standalone Rust project and verified its signature. Passed 24 regular tests and three live SSH loopback tests covering legacy SwiftData import, credential authentication, forwarding, and reconnection. Rustfmt and strict Clippy passed.
- 2026-12-01 22:29 Extracted and checked all ten icon sizes from the signed app, reviewed the 16, 32, 64, and 128 pixel previews, and checked the Finder icon on light and dark backgrounds. The DMG with the new icon passed verification.
- 2026-12-01 22:23 Launched packaged version 0.1.1, confirmed the main window opened, and quit normally. Mounted the DMG read-only and confirmed that its app matched the tested bundle. The signature and image checks passed.
- 2026-12-01 22:22 Passed 24 regular tests, three loopback SSH integration tests, rustfmt, and strict Clippy. After stopping the app's connection, the copied command carried data through the actual local, remote, and SOCKS ports and rules inherited from the SSH config. Used an isolated test service.
- 2026-12-01 22:20 Used the AppKit main window to check the command panel, session log, actual dynamically allocated ports, complete command copying, and tunnel-name filtering. Long commands supported scrolling and Select All.
- 2026-12-01 21:32 Mounted the DMG read-only. Its executable and Info.plist matched the launched app byte for byte. The app signature and Applications symlink were valid.
- 2026-12-01 21:30 Passed 17 regular tests, two loopback SSH integration tests, rustfmt, and strict Clippy. Coverage included SSH config import, all three forwarding types, jump hosts, passwords, encrypted keys, an isolated ssh-agent, disconnect recovery, retry cancellation, port conflicts, and server host-key changes. Authentication tests used isolated credentials in place of real keychain reads.
- 2026-12-01 21:29 Launched the signed app through LaunchServices. It connected automatically to the system sshd, sent and received 96 bytes, and released the port after a normal quit. The DMG checksum and app signature were valid.
- 2026-12-01 21:27 Used actual AppKit controls to search, edit, save, operate tunnels from the menu bar, and inspect the session log. Traffic continued after the main window closed. Quitting from the menu released the port. Reviewed the main window, editor, and session log screenshots.
- 2026-12-01 21:07 All 24 local links in the three root documents resolved. Placeholder and whitespace checks passed, six Make targets passed dry runs, and five Git ignore checks behaved as expected. Application tests were outside this check.
