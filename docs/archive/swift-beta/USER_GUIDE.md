# MyTunnel user guide (Swift Beta)

This page documents the retired Swift version. For the current Rust app, see the [MyTunnel user guide](../../guides/rust-app.md).

MyTunnel is a native macOS app for managing local, remote, and dynamic (SOCKS5) SSH tunnels. This guide assumes installation from a `.dmg`. Xcode, Swift, and Docker are unnecessary.

> **This release was a beta.** The package is ad-hoc signed and has no Apple notarization. The Beta accepts the server's SSH host key without verifying its fingerprint. Obtain the package from a trusted source and use only trusted SSH servers and networks. For production or high-security use, wait for formal signing, notarization, and host-key verification.

## System requirements

- An Apple Silicon Mac (M1 or later)
- macOS 14 Sonoma or later
- A reachable SSH server, a valid username, and a password or private key
- Server-side TCP forwarding permission for remote forwards

The prebuilt package does not support Intel Macs or macOS 13 and earlier.

## Installation and first launch

1. Obtain `MyTunnel-<version>.dmg` from a trusted source.
2. Double-click the DMG and drag `MyTunnel` to `Applications`.
3. Open Applications in Finder and locate `MyTunnel`.
4. On first launch, right-click `MyTunnel`, choose **Open**, and confirm **Open** in the system dialog.
5. If the button is missing, go to **System Settings → Privacy & Security**. Once you have verified the source, choose **Open Anyway**.
6. Allow notifications if desired. Declining does not affect connections.
7. Eject the DMG after installation. You can delete it and launch the app from `/Applications`.

When you double-click an unnotarized app, macOS may say that Apple could not verify it. Keep Gatekeeper enabled and do not override it for packages from unknown sources.

## Interface overview

- **Left sidebar.** Filter tunnels by `All`, `Active`, or `Failed`.
- **Center pane.** Search, create, and import tunnels. Each row shows status and quick start/stop controls.
- **Right pane.** Inspect the selected tunnel's status, listen address, destination, and actions.
- **Menu bar icon.** After closing the main window, start, stop, or retry tunnels, reopen the window, or quit.
- **Log window.** Choose **Window → MyTunnel Log** from the macOS menu bar.

Closing the main window leaves the app and its tunnels running. Choose `Quit` in the menu bar panel or press `Command-Q` to stop all tunnels and exit.

## Create your first local tunnel

A local tunnel listens on your Mac and sends traffic through the SSH server to a service that the server can reach. To access `db.internal:3306` through `bastion.example.com`:

1. Click `+ New`.
2. Under **General**, enter a `Name`, such as `Internal MySQL`. Leave `Auto-reconnect on failure` enabled if desired. Set `Max retries` to `0` for unlimited retries or enter a limit.
3. Under **Connection**, set `Hostname` to `bastion.example.com`, `Port` to the SSH port (usually `22`), and `User` to your SSH username. Under `Auth`, choose `Password` or `Public key`.
4. Enter the SSH password for password authentication. For public-key authentication, click `Choose…` and select the private key. If encrypted, select `Passphrase-protected` and enter the passphrase.
5. Under **Local Forward (-L)**, set `Listen host` to `127.0.0.1`, `Listen port` to `13306`, `Target host` to `db.internal`, and `Target port` to `3306`.
6. Click `Save`.
7. Select the tunnel, click `Connect`, and wait for `Connected`.
8. Point your database client at `127.0.0.1:13306`.

The SSH server resolves and connects to the `Target host`, so you can use internal names that your Mac cannot resolve or reach directly.

Passwords and passphrases are stored in the macOS login keychain. Leave the password or passphrase blank when editing an existing tunnel to keep its value. MyTunnel references the original private key file. If you move or delete it, select the replacement.

## Choose a forwarding type

| Type | Traffic path | Common uses | Notes |
| --- | --- | --- | --- |
| `Local (-L)` | Mac listener → SSH → destination reachable from server | Internal databases, web services, or admin ports | Bind to `127.0.0.1` to limit access to the Mac. |
| `Remote (-R)` | SSH server listener → SSH → destination reachable from Mac | Give the remote side temporary access to a local development service | The server must allow TCP forwarding. A non-loopback listener may require `GatewayPorts`. |
| `Dynamic (-D)` | SOCKS5 proxy on Mac → SSH → client-selected destination | Temporary SSH proxy for browsers or CLI tools | Use a fixed, nonzero listen port and configure the client for SOCKS5. |

### Local forward

- Set `Listen host` to `127.0.0.1` for access from the Mac alone.
- `0.0.0.0` listens on all interfaces. Other devices on the network may reach the port. Use this address only when needed.
- Local and remote forwards accept port `0` for automatic assignment. The Beta UI does not prominently display the allocated port, so a fixed port is easier to use.

### Remote forward

To forward the server's `127.0.0.1:18080` to `127.0.0.1:8080` on your Mac, use:

- `Listen host`: `127.0.0.1`
- `Listen port`: `18080`
- `Target host`: `127.0.0.1`
- `Target port`: `8080`

To give other machines access to the remote port, you may need to listen on `0.0.0.0` and enable `GatewayPorts` on the SSH server. Check the server firewall and access controls before broadening access.

### Dynamic forward

For a local SOCKS5 proxy, set `Listen host` to `127.0.0.1` and `Listen port` to `1080`. Dynamic mode ignores `Target host` and `Target port`.

Point a SOCKS5-capable application at `127.0.0.1:1080`. If it offers DNS resolution through the proxy or a `socks5h` option, enable it to reduce local DNS leakage.

## Start, stop, and reconnect

| Status | Meaning | Action |
| --- | --- | --- |
| `Disconnected` | Stopped | `Connect` |
| `Connecting` | Establishing a connection | Cancel connection |
| `Connected` | Tunnel is active | `Disconnect` |
| `Reconnecting` | Connection interrupted, retry in progress | Stop reconnecting |
| `Failed` | Connection failed or retries exhausted | `Retry` |

- Start or stop a tunnel from its list row, details pane, or the menu bar panel.
- Right-click a tunnel and choose `Edit…` to change its configuration.
- Automatic retries pause while offline and resume when the network returns.
- `Max retries = 0` means unlimited retries. To limit background attempts, disable `Auto-reconnect on failure` or set a finite limit.
- The Beta saves the `Auto-start on launch` setting but still requires you to connect manually after launching the app.

## Import SSH config

1. Click **Import…** in the main window.
2. Select the option to use `~/.ssh/config`, or choose another file.
3. Review the preview, deselect unwanted entries, and click **Import**.

The parser recognizes `Host`, `HostName`, `Port`, `User`, `IdentityFile`, and `ProxyJump`. It reports ignored keywords and skips wildcard host sections.

The Beta imports host records only:

- Importing a host does not create a forwarding tunnel.
- The preview displays `ProxyJump`, but saving does not create a working jump chain.
- The `New Tunnel` form lacks a complete imported-host selection workflow. Enter the connection and forwarding fields manually.

Use the preview to see which settings will be imported.

## Notifications and logs

MyTunnel can send notifications when a tunnel connects, begins reconnecting, or finally fails. Manage access under **System Settings → Notifications → MyTunnel**. Notifications are available when launched as an `.app` and disabled when running the bare development executable.

1. Open **Window → MyTunnel Log**.
2. Set the level to `Warning` or `Error`, or search for a hostname or error keyword.
3. Select the relevant entries and click **Copy Selected**.

The log retains about 2,000 entries in process memory. Quitting discards them. The redactor recognizes common password, token, and API key formats. Check logs manually before sharing because other sensitive values may remain.

## Troubleshooting

| Symptom | What to check |
| --- | --- |
| macOS blocks first launch | Verify the DMG source, then right-click the app in Finder and choose **Open**, or choose **Open Anyway** under Privacy & Security. |
| Stuck at `Connecting` or connection times out | Check the hostname, SSH port, network or VPN, and firewall. Test connectivity in Terminal with `ssh -p <port> <user>@<host>`. |
| `Authentication failed` | Check the username and authentication method, re-enter the password or passphrase in the editor, and verify the server has the public key. |
| Cannot find or read the private key | Select the key again and confirm its path and the current macOS user's read access. |
| `Address already in use` | Change the listen port or stop the program using it. |
| Local tunnel connected but destination unreachable | Check that the SSH server can reach the target host and port. Check the service and firewall. |
| Remote forward fails | Ask the server administrator to check `AllowTcpForwarding`, plus `GatewayPorts` and the firewall for non-loopback listeners. |
| Dynamic tunnel connected but application bypasses the proxy | Configure the application for SOCKS5 with the correct listen address and port. An HTTP proxy setting will not work. |
| No notifications | Check notification permission in System Settings and launch from `/Applications/MyTunnel.app`. |
| Cannot find the app after closing its window | Click the network icon in the macOS menu bar and select `Open MyTunnel`. |

## Data and security

- Tunnel and host settings live in `~/Library/Application Support/MyTunnel/store.sqlite`.
- Passwords and private-key passphrases live in the login keychain under the service `com.mytunnel.app`.
- Binding to `127.0.0.1` limits unintended exposure. Assess LAN access before using `0.0.0.0`.
- The Beta does not enforce SSH host-key fingerprint verification, leaving connections on untrusted networks vulnerable to interception.
- Ad-hoc signatures provide basic integrity checking. Anyone can re-sign the app, so the signature does not establish publisher identity or provide Apple notarization.

## Uninstall

1. Stop all tunnels and quit MyTunnel.
2. Move `/Applications/MyTunnel.app` to the Trash.
3. To remove all settings, choose **Go → Go to Folder…** in Finder, open `~/Library/Application Support/MyTunnel/`, and delete that folder after confirming you no longer need it.
4. To remove saved credentials, open Keychain Access, search for the service `com.mytunnel.app`, check the accounts, and delete the corresponding generic password items.

Removing the app alone leaves profiles and credentials available to a later installation.
