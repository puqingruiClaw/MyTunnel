use super::{Entry, Manager, State, command_with_paths, destination, ssh_address};
use crate::model::{Forward, ForwardKind, Profile};
use std::borrow::Cow;
use std::path::Path;
use std::process::Command;

impl Manager {
    fn active_entry(&self, id: &str) -> Option<&Entry> {
        self.entries
            .get(id)
            .filter(|entry| !matches!(entry.state, State::Failed(_)))
    }

    pub fn active_profile(&self, id: &str) -> Option<&Profile> {
        self.active_entry(id).map(|entry| &entry.profile)
    }

    pub fn terminal_command(&self, configured: &Profile) -> Result<String, String> {
        let Some(entry) = self.active_entry(&configured.id) else {
            return render(configured, None);
        };
        let ports = match &entry.state {
            State::Running(attempt) if attempt.connected => {
                Some(attempt.allocated_ports.as_slice())
            }
            _ => None,
        };
        render(&entry.profile, ports)
    }
}

pub(super) fn credential_kind(profile: &Profile) -> &'static str {
    if !profile.identity.is_empty()
        || profile
            .credential
            .as_deref()
            .is_some_and(|s| s.starts_with("passphrase:"))
    {
        "key"
    } else {
        "password"
    }
}

pub(super) fn session_options(command: &mut Command, profile: &Profile) {
    command.args([
        "-N",
        "-T",
        "-o",
        "ExitOnForwardFailure=yes",
        "-o",
        "ForkAfterAuthentication=no",
        "-o",
        "ControlPersist=no",
        "-o",
        "ServerAliveInterval=15",
        "-o",
        "ServerAliveCountMax=3",
        "-o",
        "ConnectTimeout=15",
        "-o",
        if profile.strict_host_key {
            "StrictHostKeyChecking=yes"
        } else {
            "StrictHostKeyChecking=accept-new"
        },
        "-o",
        "LogLevel=ERROR",
    ]);
    if profile.credential.is_some() {
        command.args([
            "-o",
            "BatchMode=no",
            "-o",
            "NumberOfPasswordPrompts=1",
            "-o",
            "KbdInteractiveAuthentication=no",
            "-o",
            if credential_kind(profile) == "key" {
                "PreferredAuthentications=publickey"
            } else {
                "PreferredAuthentications=password"
            },
        ]);
    } else {
        command.args(["-o", "BatchMode=yes"]);
    }
}

pub(super) fn forward_option(command: &mut Command, rule: &Forward, listen_port: u16) {
    let bind = format!("{}:{listen_port}", ssh_address(&rule.bind));
    match rule.kind {
        ForwardKind::Dynamic => {
            command.arg("-D").arg(bind);
        }
        ForwardKind::Local | ForwardKind::Remote => {
            command.arg(if rule.kind == ForwardKind::Local {
                "-L"
            } else {
                "-R"
            });
            command.arg(format!(
                "{bind}:{}:{}",
                ssh_address(&rule.target),
                rule.target_port
            ));
        }
    }
}

/// Generate a foreground connection independent of the application's control master.
/// OpenSSH still reads the same Host/Include/Match configuration when the user runs it.
fn render(profile: &Profile, allocated: Option<&[Option<u16>]>) -> Result<String, String> {
    profile.validate()?;
    let identity = terminal_path(&profile.identity)?;
    let config = profile
        .config_file
        .as_deref()
        .map(terminal_path)
        .transpose()?;
    let mut command = command_with_paths(profile, Path::new("none"), config.as_deref(), &identity);
    session_options(&mut command, profile);
    command.args(["-o", "ControlMaster=no", "-o", "ClearAllForwardings=no"]);
    for (index, rule) in profile.forwards.iter().enumerate() {
        let listen_port = if rule.port != 0 {
            rule.port
        } else if let Some(port) = allocated
            .and_then(|ports| ports.get(index))
            .copied()
            .flatten()
        {
            port
        } else if rule.kind == ForwardKind::Local {
            return Err(crate::i18n::tr(
                "请先连接隧道，取得随机分配的本地端口后即可复制命令。",
                "Connect the tunnel to obtain its assigned local port before copying the command.",
            )
            .into());
        } else if allocated.is_some() {
            return Err(crate::i18n::tr(
                "OpenSSH 未返回本次连接分配的远程端口。",
                "OpenSSH did not return the remote port assigned to this connection.",
            )
            .into());
        } else {
            0 // OpenSSH can request a new remote port directly with -R.
        };
        forward_option(&mut command, rule, listen_port);
    }
    command.arg("--").arg(destination(&profile.host));
    Ok(std::iter::once(command.get_program())
        .chain(command.get_args())
        .map(|arg| shell_word(&arg.to_string_lossy()))
        .collect::<Vec<_>>()
        .join(" "))
}

fn terminal_path(value: &str) -> Result<Cow<'_, str>, String> {
    let path = Path::new(value);
    if value.is_empty()
        || path.is_absolute()
        || value.eq_ignore_ascii_case("none")
        || value.starts_with('~')
        || value.starts_with("%d")
        || value.starts_with("${")
    {
        return Ok(Cow::Borrowed(value));
    }
    // Preserve symlinks and allow paths that only exist when the command is run.
    let path = std::path::absolute(path).map_err(|_| {
        crate::i18n::tr(
            "无法读取 MyTunnel 的当前工作目录。",
            "Cannot read MyTunnel’s current working directory.",
        )
    })?;
    path.into_os_string()
        .into_string()
        .ok()
        .filter(|s| !s.chars().any(char::is_control))
        .map(Cow::Owned)
        .ok_or_else(|| {
            crate::i18n::tr(
                "当前工作目录无法用单行终端命令表示。",
                "The current working directory cannot be represented in a single-line command.",
            )
            .into()
        })
}

fn shell_word(word: &str) -> String {
    if !word.is_empty()
        && word
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"_@%+=:,./-".contains(&b))
    {
        word.to_owned()
    } else {
        format!("'{}'", word.replace('\'', "'\\''"))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::Instant;

    fn test_profile() -> Profile {
        Profile {
            name: "db".into(),
            host: "server.example".into(),
            user: "reader".into(),
            port: Some(2200),
            config_file: Some("/dev/null".into()),
            ..Profile::default()
        }
    }

    #[test]
    fn generated_command_matches_openssh_and_preserves_shell_words() {
        let mut p = test_profile();
        let identity = std::env::temp_dir().join(format!("mytunnel-{} O'Brien $key", p.id));
        std::fs::File::create_new(&identity).unwrap();
        p.identity = identity.to_str().unwrap().to_owned();
        p.jump = "hop1,hop2".into();
        p.strict_host_key = false;
        p.credential = Some("passphrase:reference-for-test".into());
        let rule = Forward {
            bind: "::1".into(),
            port: 4000,
            target: "db.example".into(),
            target_port: 5432,
            kind: ForwardKind::Local,
        };
        p.forwards = [
            ForwardKind::Local,
            ForwardKind::Remote,
            ForwardKind::Dynamic,
        ]
        .map(|kind| Forward {
            kind,
            ..rule.clone()
        })
        .to_vec();
        let cmd = Manager::new().terminal_command(&p).unwrap();
        assert!(!cmd.contains("reference-for-test"));
        assert!(!cmd.contains("MYTUNNEL_"));
        // Add -G to evaluate the exact shell representation without making a connection.
        let dry_run = cmd.replacen("/usr/bin/ssh ", "/usr/bin/ssh -G ", 1);
        let output = Command::new("/bin/sh")
            .arg("-c")
            .arg(dry_run)
            .output()
            .unwrap();
        std::fs::remove_file(identity).unwrap();
        assert!(
            output.status.success(),
            "{}",
            String::from_utf8_lossy(&output.stderr)
        );
        let config = String::from_utf8(output.stdout).unwrap();
        for setting in [
            "hostname server.example",
            "user reader",
            "port 2200",
            "proxyjump hop1,hop2",
            "localforward [::1]:4000 [db.example]:5432",
            "remoteforward [::1]:4000 [db.example]:5432",
            "dynamicforward [::1]:4000",
            "serveraliveinterval 15",
            "serveralivecountmax 3",
            "stricthostkeychecking accept-new",
            "preferredauthentications publickey",
            "batchmode no",
            "controlmaster false",
            "clearallforwardings no",
        ] {
            assert!(
                config.lines().any(|line| line == setting),
                "missing {setting}"
            );
        }
        assert!(
            config
                .lines()
                .any(|line| line == format!("identityfile {}", p.identity))
        );
    }

    #[test]
    fn preview_keeps_source_config_and_keychain_reference_private() {
        let mut p = test_profile();
        p.config_file = Some("/example/ssh config".into());
        p.credential = Some("private-account".into());
        p.forwards.clear();
        let cmd = render(&p, None).unwrap();
        assert!(cmd.contains("-F '/example/ssh config'"));
        assert!(cmd.contains("PreferredAuthentications=password"));
        assert!(!cmd.contains("private-account"));
        assert!(!cmd.contains(" -L "));
        assert!(!cmd.contains(" -R "));
        assert!(!cmd.contains(" -D "));
        p.host = "-invalid".into();
        assert!(render(&p, None).is_err());
    }

    #[test]
    fn relative_paths_work_from_another_shell_directory() {
        use std::fs;
        let mut p = test_profile();
        let dir = Path::new(".tmp").join(format!("mytunnel-command-{}", p.id));
        fs::create_dir_all(&dir).unwrap();
        let config = dir.join("ssh config");
        let identity = dir.join("test identity");
        fs::write(
            &config,
            "Host server.example\n    HostName configured.example\n",
        )
        .unwrap();
        fs::File::create_new(&identity).unwrap();
        p.config_file = Some(config.to_str().unwrap().into());
        p.identity = identity.to_str().unwrap().into();
        let preview = Manager::new().terminal_command(&p).unwrap();
        let output = Command::new("/bin/sh")
            .current_dir("/")
            .arg("-c")
            .arg(preview.replacen("/usr/bin/ssh ", "/usr/bin/ssh -G ", 1))
            .output()
            .unwrap();
        fs::remove_dir_all(dir).unwrap();
        assert!(
            output.status.success(),
            "{}",
            String::from_utf8_lossy(&output.stderr)
        );
        let settings = String::from_utf8(output.stdout).unwrap();
        assert!(
            settings
                .lines()
                .any(|line| line == "hostname configured.example")
        );
        let identity = format!(
            "identityfile {}",
            std::path::absolute(identity).unwrap().display()
        );
        assert!(settings.lines().any(|line| line == identity));
        for special in [
            "",
            "none",
            "NONE",
            "~/.ssh/id_ed25519",
            "~user/config",
            "%d/key",
            "${HOME}/key",
        ] {
            assert_eq!(terminal_path(special).unwrap(), special);
        }
    }

    #[test]
    fn resolved_ports_and_reconnect_snapshot_are_used_when_available() {
        let mut p = test_profile();
        p.forwards[0].port = 0;
        assert!(render(&p, None).is_err());
        assert!(
            render(&p, Some(&[Some(4444)]))
                .unwrap()
                .contains("-L 127.0.0.1:4444:")
        );
        p.forwards[0].kind = ForwardKind::Remote;
        assert!(render(&p, None).unwrap().contains("-R 127.0.0.1:0:"));
        assert!(
            render(&p, Some(&[Some(5555)]))
                .unwrap()
                .contains("-R 127.0.0.1:5555:")
        );
        let mut manager = Manager::new();
        manager.entries.insert(
            p.id.clone(),
            Entry {
                profile: p.clone(),
                retries: 0,
                state: State::Waiting(Instant::now()),
            },
        );
        p.host = "edited.example".into();
        assert_eq!(
            manager.active_profile(&p.id).unwrap().host,
            "server.example"
        );
        assert!(
            manager
                .terminal_command(&p)
                .unwrap()
                .ends_with("-- server.example")
        );
        manager.stop(&p.id);
        assert!(manager.active_profile(&p.id).is_none());
        assert!(
            manager
                .terminal_command(&p)
                .unwrap()
                .ends_with("-- edited.example")
        );
    }
}
