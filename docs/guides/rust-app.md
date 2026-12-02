# MyTunnel user guide

MyTunnel manages SSH tunnels from the macOS main window and menu bar. The disk image contains the complete application, which uses the system OpenSSH client. Development builds are ad-hoc signed and have not been notarized by Apple.

![Tunnel list, connection controls, and local forwarding rules in the MyTunnel main window](rust-main-window.png)

## Switch the interface language

Open **Language** in the application menu or the menu bar icon's menu. Choose **Simplified Chinese** or **English**. Open windows and the session log switch immediately. Active tunnels keep running, and the editor preserves unsaved changes.

On first launch, MyTunnel uses whichever of Chinese or English appears first in your macOS preferred languages. It defaults to English if neither appears. Your manual selection persists across launches. macOS controls the language of system buttons in file pickers and permission dialogs.

## Create your first tunnel

1. Click **New Tunnel…**. In **SSH address**, enter the alias, hostname, or `user@host` you normally pass to `ssh`, such as `developer@bastion.dev`. The name defaults to the hostname if you leave it blank.
2. In the first rule, select **Local**, enter `15432` for the listen address and `db.internal:5432` for the destination. Click **Add Rule** for additional ports.
3. Click **Save**, then **Connect**. Once the status reads **Connected**, point your database client at `127.0.0.1:15432`.

![General tab in the tunnel editor, forwarding local port 15432 to a development database](rust-tunnel-editor.png)

Use **Advanced** to set the SSH port, jump hosts, private key, credentials, tags, automatic reconnection, and whether to connect on launch. Leave the credential fields blank to use your SSH agent or an identity from your configuration file. A blank SSH port uses the OpenSSH configuration.

New profiles select **Require a known host key** by default. Before the first connection, verify the host fingerprint with your administrator and register it by running `ssh host-alias` in Terminal. Clearing the checkbox trusts new keys on first use. A change to a previously seen key still stops the connection.

## Control all tunnels and read session activity

Use **Enable all tunnels** above the search field to start every saved tunnel, including entries hidden by a search. If some are already running, the switch starts the rest. Switching it off stops the group and cancels pending retries. The count shows how many connections OpenSSH has confirmed. Each profile retains its own **Connect on launch** setting.

Select a connected tunnel to see its first-hop TCP round-trip time, total bytes received and sent, and current transfer rates. For a direct connection the first hop is the SSH host. With a jump host it is the first TCP peer. Totals include SSH protocol overhead and start again on each connection. Rates appear after two samples. A shared proxy or another transport that macOS cannot attribute to this tunnel shows **Statistics unavailable**.

## Copy and transfer saved tunnels

Select a tunnel and choose **… → Duplicate…**. The editor opens a separate copy with the source's SSH settings, forwarding rules, tags, and startup options. Change the name or endpoints, then click **Save** to add it to the list. **Cancel** discards the draft. If both tunnels will run at once, give each a free listening port or choose automatic allocation where supported.

Choose **… → Export…** in a tunnel’s details to save that tunnel as JSON. To back up the full list, choose **File → Export All Tunnels…** or click the up-arrow button above the list. The export includes tunnels hidden by the current search.

Choose **File → Import Tunnels…** or click the down-arrow button and select a MyTunnel JSON export. MyTunnel adds new tunnels and skips IDs already in your list, preserving your local edits. If the file includes SSH configuration paths or tunnels that connect on launch, review the confirmation before importing.

Copies and JSON exports carry settings. For tunnels that used a Keychain password or key passphrase, enter it under **Advanced** on the copy or imported tunnel. When moving between Macs, provide private keys and trusted SSH configuration files at the referenced paths.

## Forwarding rules

| Type | Listen address | Destination |
| --- | --- | --- |
| Local | `15432` | `db.internal:5432` |
| Remote | `18080` | `127.0.0.1:8080` |
| SOCKS | `1080` | Set by the SOCKS client |

When you enter only a port, the listen address defaults to `127.0.0.1` and the destination host defaults to `localhost`. You can also enter a full address such as `[::1]:8080`. Local forwards reach the destination from the SSH server. Remote forwards reach it from your Mac and require the server to allow remote forwarding.

## Use an existing SSH configuration

Choose **File → Import SSH Config…** and select a trusted configuration file. MyTunnel previews explicitly named hosts and retains the alias and source path. At connection time, OpenSSH reads the file's `Include`, `ProxyJump`, identity files, and forwarding rules. Keep the file at its original path.

If an alias already defines forwarding rules, the editor indicates that it will use the SSH file's rules. Save and connect directly. If the file defines only a host, select it and choose **Edit → Add Rule**. The preview does not execute commands. During connection, OpenSSH can execute local commands specified by the trusted configuration.

## Check the SSH command and forwarding rules

Select a tunnel and choose **… → SSH Command… → Copy Command**. Compare the `-L`, `-R`, `-D`, jump-host, and keepalive arguments with your old script. For an active tunnel, the command reflects the settings used when it started and the listen ports actually allocated by the app. Edits saved during the connection take effect the next time the tunnel starts.

Imported tunnels use their original host alias and configuration file. After connecting, check **Confirmed Forwards** in the details for each listen address, port, and destination, including rules inherited through `Include`. Running the command in Terminal reads the file as it exists at that moment. A `RemoteForward` configured with port 0 requests a new port on each run.

To reproduce a connection in Terminal, copy the command and disconnect the app's tunnel to release its listen ports. If the app uses a keychain password or private-key passphrase, enter it at the terminal prompt. MyTunnel manages automatic reconnection.

## Menu bar, reconnection, and diagnostics

The status dot turns green once OpenSSH confirms forwarding. A failed connection shows red, including the wait before an automatic retry. Disconnected tunnels and attempts in progress show gray. Select a tunnel to see its status or failure reason. Search tunnels by name, host, or tag.

After closing the main window, you can start or stop individual tunnels from the menu bar or reopen the window. **Connect on launch** attempts a connection the next time the app starts.

Automatic reconnection responds to interrupted SSH connections. The delay increases after consecutive failures. Set the maximum retry count to 0 to keep trying indefinitely. Stopping a tunnel manually cancels pending retries. For authentication or host-key failures, fix the cause and retry manually.

Choose **… → Session Log…** in a tunnel’s details to filter by its current name. Choose **Window → Session Log…** to see all tunnels. Each entry includes a timestamp and tunnel name. Look here for authentication, forwarding requests and confirmations, the stage of a failure, and the next retry number and delay. The log retains the latest 2,000 entries in memory and clears on quit. To receive notifications, enable them in the menu and grant the macOS notification permission. Quitting the app stops all tunnels.

![Session log showing successful SSH authentication and the local listen port and destination confirmed by OpenSSH](rust-session-log.png)

## Migrate from the Swift version of MyTunnel

Quit the Swift version first. In the new app, choose **File → Import Legacy MyTunnel Profiles…** and select `~/Library/Application Support/MyTunnel/store.sqlite`. Confirm the preview to write the configured tunnels to the new store. Repeated imports skip identical records.

The new store is `~/Library/Application Support/MyTunnel/Rust/profiles.json`. The original database stays intact. Passwords and passphrases remain in the login keychain. macOS may ask you to authorize the new app to use an existing entry.

The importer reads configured tunnels. For standalone host records, import the original SSH configuration again. If the old configuration stored separate passwords or private-key passphrases for individual jump hosts, configure a usable identity for each hop in OpenSSH and connect using the host alias. Importing Core Tunnel's proprietary `.coretunnel` backups is currently unsupported.
