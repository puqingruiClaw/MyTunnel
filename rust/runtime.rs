use crate::credentials::Broker;
use crate::model::{Forward, ForwardKind, Profile};
use std::collections::{HashMap, VecDeque};
use std::fs::{self, DirBuilder};
use std::io::{self, Read};
use std::os::fd::OwnedFd;
use std::os::unix::{fs::DirBuilderExt, net::UnixStream, process::CommandExt};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, ExitStatus, Stdio};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, Instant};

mod command;
mod diagnostics;
pub(crate) mod traffic;
pub use diagnostics::Diagnostic;
pub(crate) use diagnostics::{Caption, Message, failure_reason};
use diagnostics::{ConfirmedForward, ForwardReport, record};

const SSH: &str = "/usr/bin/ssh";
const SETUP_TIMEOUT: Duration = Duration::from_secs(90);

pub struct Manager {
    entries: HashMap<String, Entry>,
    diagnostics: VecDeque<Diagnostic>,
}

struct Entry {
    profile: Profile,
    retries: u32,
    state: State,
}

enum State {
    Running(Box<Attempt>),
    Waiting(Instant),
    Failed(String),
}

impl Manager {
    pub fn new() -> Self {
        Self {
            entries: HashMap::new(),
            diagnostics: VecDeque::new(),
        }
    }

    pub fn start(&mut self, profile: &Profile) -> Result<(), String> {
        if self
            .entries
            .get(&profile.id)
            .is_some_and(|e| !matches!(e.state, State::Failed(_)))
        {
            return Ok(());
        }
        let attempt = profile
            .validate()
            .map_err(|e| {
                (
                    e,
                    Caption(
                        "启动失败，连接设置无效",
                        "Cannot start: invalid connection settings",
                    ),
                )
            })
            .and_then(|()| {
                Attempt::new(profile).map_err(|e| {
                    (
                        e,
                        Caption(
                            "启动失败，无法初始化 SSH 会话",
                            "Cannot start the SSH session",
                        ),
                    )
                })
            });
        let (state, result) = match attempt {
            Ok(attempt) => (State::Running(Box::new(attempt)), Ok(())),
            Err((reason, stage)) => {
                record(&mut self.diagnostics, profile, Message::Label(stage));
                (State::Failed(reason.clone()), Err(reason))
            }
        };
        self.entries.insert(
            profile.id.clone(),
            Entry {
                profile: profile.clone(),
                retries: 0,
                state,
            },
        );
        result
    }

    pub fn stop(&mut self, id: &str) {
        self.entries.remove(id);
    }

    pub fn stop_all(&mut self) {
        self.entries.clear();
    }

    pub fn status(&self, id: &str) -> String {
        match self.entries.get(id).map(|entry| &entry.state) {
            None => "Idle".into(),
            Some(State::Running(attempt)) if attempt.connected => "Connected".into(),
            Some(State::Running(_)) => "Connecting".into(),
            Some(State::Waiting(_)) => "Reconnecting".into(),
            Some(State::Failed(message)) => format!("Failed: {message}"),
        }
    }

    pub fn take_diagnostics(&mut self) -> Vec<Diagnostic> {
        self.diagnostics.drain(..).collect()
    }

    pub(crate) fn confirmed_forwards(&self, id: &str) -> &[ConfirmedForward] {
        match self.entries.get(id).map(|entry| &entry.state) {
            Some(State::Running(attempt)) if attempt.connected => &attempt.confirmed_forwards,
            _ => &[],
        }
    }

    pub(crate) fn transport(&self, id: &str) -> Option<&traffic::Flow> {
        match &self.entries.get(id)?.state {
            State::Running(attempt) if attempt.connected => attempt.transport.as_ref(),
            _ => None,
        }
    }

    #[cfg(test)]
    pub fn allocated_port(&self, id: &str, rule_index: usize) -> Option<u16> {
        let State::Running(attempt) = &self.entries.get(id)?.state else {
            return None;
        };
        if !attempt.connected {
            return None;
        }
        attempt.allocated_ports.get(rule_index).copied().flatten()
    }

    pub fn tick(&mut self) {
        let now = Instant::now();
        for entry in self.entries.values_mut() {
            match &mut entry.state {
                State::Running(attempt) => {
                    let was_connected = attempt.connected;
                    let was_forwarding = attempt.forward.is_some();
                    match attempt.poll(&entry.profile) {
                        Ok(()) if attempt.connected && !was_connected => {
                            entry.retries = 0;
                            for rule in &attempt.confirmed_forwards {
                                record(
                                    &mut self.diagnostics,
                                    &entry.profile,
                                    Message::Confirmed(rule.clone()),
                                );
                            }
                        }
                        Ok(()) if !was_forwarding && attempt.forward.is_some() => {
                            record(
                                &mut self.diagnostics,
                                &entry.profile,
                                Message::Label(Caption(
                                    "SSH 认证成功，已向 OpenSSH 提交转发请求",
                                    "SSH authenticated. Forwarding requested from OpenSSH.",
                                )),
                            );
                        }
                        Ok(()) => {}
                        Err(failure) => {
                            let stage = if was_connected {
                                Caption("会话中断", "Session interrupted")
                            } else if was_forwarding || attempt.socket.path.exists() {
                                Caption("申请转发失败", "Forwarding request failed")
                            } else {
                                Caption(
                                    "建立 SSH 连接或认证失败",
                                    "SSH connection or authentication failed",
                                )
                            };
                            let reason = failure_reason(failure.message);
                            let budget = entry.profile.max_retries;
                            if failure.retryable
                                && entry.profile.auto_reconnect
                                && (budget == 0 || entry.retries < budget)
                            {
                                let delay = Duration::from_secs(1 << entry.retries.min(5));
                                entry.retries = entry.retries.saturating_add(1);
                                record(
                                    &mut self.diagnostics,
                                    &entry.profile,
                                    Message::Failure {
                                        stage,
                                        reason,
                                        retry: Some((delay.as_secs(), entry.retries)),
                                    },
                                );
                                entry.state = State::Waiting(now + delay);
                            } else {
                                record(
                                    &mut self.diagnostics,
                                    &entry.profile,
                                    Message::Failure {
                                        stage,
                                        reason,
                                        retry: None,
                                    },
                                );
                                entry.state = State::Failed(failure.message.into());
                            }
                        }
                    }
                }
                State::Waiting(until) if now >= *until => {
                    entry.state = match Attempt::new(&entry.profile) {
                        Ok(attempt) => State::Running(Box::new(attempt)),
                        Err(message) => {
                            record(
                                &mut self.diagnostics,
                                &entry.profile,
                                Message::Label(Caption(
                                    "重连失败，无法初始化 SSH 会话",
                                    "Cannot reconnect: failed to initialize the SSH session",
                                )),
                            );
                            State::Failed(message)
                        }
                    }
                }
                _ => {}
            }
        }
    }
}

struct Attempt {
    // Drop processes before their socket directory and credential broker.
    discovery: Option<traffic::Snapshot>,
    transport: Option<traffic::Flow>,
    master: Process,
    forward: Option<Process>,
    socket: ControlSocket,
    _broker: Option<Broker>,
    started: Instant,
    connected: bool,
    confirmed_forwards: Vec<ConfirmedForward>,
    allocated_ports: Vec<Option<u16>>,
    remote_stdout: Option<UnixStream>,
    remote_port_numbers: Vec<u8>,
}

impl Attempt {
    fn new(profile: &Profile) -> Result<Self, String> {
        let socket = ControlSocket::create()
            .map_err(|e| format!("Cannot create private SSH control directory: {e}"))?;
        let mut command = common_command(profile, &socket.path);
        command.args(["-M", "-o", "ClearAllForwardings=yes"]);
        command::session_options(&mut command, profile);
        let broker = if let Some(account) = &profile.credential {
            let broker = Broker::new(account)?;
            broker.configure(&mut command);
            command.env("MYTUNNEL_ASKPASS_KIND", command::credential_kind(profile));
            Some(broker)
        } else {
            None
        };
        command.arg("--").arg(destination(&profile.host));
        let master =
            Process::spawn(&mut command).map_err(|e| format!("Cannot start OpenSSH: {e}"))?;
        if let Some(broker) = &broker {
            broker.authorize(master.child.id());
        }
        Ok(Self {
            discovery: None,
            transport: None,
            master,
            forward: None,
            socket,
            _broker: broker,
            started: Instant::now(),
            connected: false,
            confirmed_forwards: Vec::new(),
            allocated_ports: vec![None; profile.forwards.len()],
            remote_stdout: None,
            remote_port_numbers: Vec::new(),
        })
    }

    fn poll(&mut self, profile: &Profile) -> Result<(), Failure> {
        if self.master.poll()?.is_some() {
            // After authentication, failures on individual forwarded channels can
            // also appear on stderr. They do not describe the next SSH handshake.
            return Err(if self.connected {
                Failure::connection()
            } else {
                self.master.output.failure.unwrap_or(Failure::connection())
            });
        }
        if self.connected {
            return Ok(());
        }
        if self.started.elapsed() >= SETUP_TIMEOUT {
            return Err(Failure {
                message: "SSH setup timed out",
                retryable: true,
            });
        }
        if let Some(forward) = &mut self.forward {
            let status = forward.poll()?;
            if let Some(stdout) = &mut self.remote_stdout {
                let mut buf = [0; 1024];
                while let Ok(n) = stdout.read(&mut buf) {
                    if n == 0 {
                        break;
                    }
                    // Output is decimal ports, one per line. Config-file-only requests
                    // follow explicit requests; only explicit rules appear in this view.
                    let remaining = profile
                        .forwards
                        .len()
                        .saturating_mul(6)
                        .saturating_sub(self.remote_port_numbers.len());
                    self.remote_port_numbers
                        .extend_from_slice(&buf[..n.min(remaining)]);
                }
            }
            if let Some(status) = status {
                if !status.success() {
                    return Err(forward
                        .output
                        .failure
                        .or(self.master.output.failure)
                        .unwrap_or(Failure::permanent(
                            "OpenSSH could not establish all requested forwards",
                        )));
                }
                let report = forward.output.forwards.take().unwrap_or_default();
                if !report.requested() {
                    return Err(Failure::permanent(
                        "No port forwarding rules were configured for this host",
                    ));
                }
                let ports = std::str::from_utf8(&self.remote_port_numbers).unwrap_or("");
                let mut ports = ports.lines().map(|s| s.parse::<u16>().ok());
                for (index, rule) in profile.forwards.iter().enumerate() {
                    if rule.kind == ForwardKind::Remote && rule.port == 0 {
                        // OpenSSH collapses duplicate forwarding specifications.
                        self.allocated_ports[index] =
                            match profile.forwards[..index].iter().position(|r| r == rule) {
                                Some(prior) => self.allocated_ports[prior],
                                None => ports.next().flatten(),
                            };
                    }
                }
                self.remote_stdout = None;
                self.confirmed_forwards = report.confirmed();
                self.connected = true;
                self.forward = None;
            }
        } else if self.socket.path.exists() {
            match traffic::discover(self.master.child.id(), &mut self.discovery) {
                std::task::Poll::Pending => return Ok(()),
                std::task::Poll::Ready(flow) => self.transport = flow,
            }
            // -O forward waits for a reply for every forwarding request, including
            // server-side bind failures for -R. An authenticated master alone is not ready.
            let mut command = common_command(profile, &self.socket.path);
            command.args([
                "-O",
                "forward",
                "-o",
                "ControlMaster=no",
                "-o",
                "ClearAllForwardings=no",
                "-o",
                "LogLevel=DEBUG1",
            ]);
            if profile
                .forwards
                .iter()
                .any(|r| r.kind == ForwardKind::Remote && r.port == 0)
            {
                let (read, write) = UnixStream::pair()
                    .map_err(|_| Failure::permanent("Cannot monitor allocated ports"))?;
                read.set_nonblocking(true)
                    .map_err(|_| Failure::permanent("Cannot monitor allocated ports"))?;
                command.stdout(Stdio::from(OwnedFd::from(write)));
                self.remote_stdout = Some(read);
            }
            for (index, rule) in profile.forwards.iter().enumerate() {
                self.allocated_ports[index] = add_forward(&mut command, rule)?;
            }
            command.arg("--").arg(destination(&profile.host));
            let mut process = Process::spawn(&mut command)
                .map_err(|_| Failure::permanent("Cannot launch OpenSSH forwarding request"))?;
            process.output.forwards = Some(ForwardReport::default());
            self.forward = Some(process);
        }
        Ok(())
    }
}

fn destination(host: &str) -> &str {
    host.strip_prefix('[')
        .and_then(|rest| rest.strip_suffix(']'))
        .unwrap_or(host)
}

fn common_command(profile: &Profile, socket: &Path) -> Command {
    command_with_paths(
        profile,
        socket,
        profile.config_file.as_deref(),
        &profile.identity,
    )
}

fn command_with_paths(
    profile: &Profile,
    socket: &Path,
    config_file: Option<&str>,
    identity: &str,
) -> Command {
    let mut command = Command::new(SSH);
    command
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .env("LC_ALL", "C");
    command.arg("-S").arg(socket);
    if let Some(config) = config_file {
        command.arg("-F").arg(config);
    }
    if !profile.user.is_empty() {
        command.arg("-l").arg(&profile.user);
    }
    if let Some(port) = profile.port {
        command.arg("-p").arg(port.to_string());
    }
    if !identity.is_empty() {
        command
            .arg("-i")
            .arg(identity)
            .args(["-o", "IdentitiesOnly=yes"]);
    }
    if !profile.jump.is_empty() {
        command.arg("-J").arg(&profile.jump);
    }
    command
}

fn add_forward(command: &mut Command, rule: &Forward) -> Result<Option<u16>, Failure> {
    let listen_port = if matches!(rule.kind, ForwardKind::Local) && rule.port == 0 {
        // OpenSSH accepts an ephemeral remote port, but rejects -L port zero.
        // Ask the OS for a candidate and let the mux acknowledgement confirm its bind.
        let family = if rule.bind.contains(':') {
            "::1"
        } else {
            "127.0.0.1"
        };
        let listener = std::net::TcpListener::bind((family, 0))
            .map_err(|_| Failure::permanent("Cannot allocate local forwarding port"))?;
        listener
            .local_addr()
            .map_err(|_| Failure::permanent("Cannot read local forwarding port"))?
            .port()
    } else {
        rule.port
    };
    command::forward_option(command, rule, listen_port);
    Ok((rule.port == 0 && listen_port != 0).then_some(listen_port))
}

pub(crate) fn ssh_address(host: &str) -> String {
    if host.contains(':') && !host.starts_with('[') {
        format!("[{host}]")
    } else {
        host.to_string()
    }
}

struct ControlSocket {
    path: PathBuf,
}

impl ControlSocket {
    fn create() -> io::Result<Self> {
        static NEXT: AtomicU64 = AtomicU64::new(0);
        // macOS sockaddr_un is limited to 104 bytes. /tmp is deliberately
        // short; create a fresh owner-only directory without following symlinks.
        loop {
            let ticket = NEXT.fetch_add(1, Ordering::Relaxed);
            let dir = PathBuf::from(format!("/tmp/mytunnel-{}-{ticket:x}", std::process::id()));
            match DirBuilder::new().mode(0o700).create(&dir) {
                Ok(()) => {
                    return Ok(Self {
                        path: dir.join("ctl"),
                    });
                }
                Err(e) if e.kind() == io::ErrorKind::AlreadyExists => continue,
                Err(e) => return Err(e),
            }
        }
    }
}

impl Drop for ControlSocket {
    fn drop(&mut self) {
        let _ = fs::remove_file(&self.path);
        if let Some(parent) = self.path.parent() {
            let _ = fs::remove_dir(parent);
        }
    }
}

struct Process {
    child: Child,
    diagnostics: UnixStream,
    output: Output,
    reaped: Option<ExitStatus>,
}

impl Process {
    fn spawn(command: &mut Command) -> io::Result<Self> {
        let (read, write) = UnixStream::pair()?;
        read.set_nonblocking(true)?;
        command
            .process_group(0)
            .stderr(Stdio::from(OwnedFd::from(write)));
        Ok(Self {
            child: command.spawn()?,
            diagnostics: read,
            output: Output::default(),
            reaped: None,
        })
    }

    fn poll(&mut self) -> Result<Option<ExitStatus>, Failure> {
        if self.reaped.is_some() {
            return Ok(self.reaped);
        }
        // Keep the leader as a zombie until after its entire group has been
        // signalled. This prevents both leaked ProxyJump children and a race in
        // which the kernel reuses the group ID before we send the signal.
        let mut info: libc::siginfo_t = unsafe { std::mem::zeroed() };
        let result = unsafe {
            libc::waitid(
                libc::P_PID,
                self.child.id(),
                &mut info,
                libc::WEXITED | libc::WNOHANG | libc::WNOWAIT,
            )
        };
        if result < 0 && io::Error::last_os_error().kind() != io::ErrorKind::Interrupted {
            return Err(Failure::permanent("Cannot monitor SSH process"));
        }
        let status = if result == 0 && info.si_pid != 0 {
            Some(
                self.terminate_group()
                    .map_err(|_| Failure::permanent("Cannot reap SSH process"))?,
            )
        } else {
            None
        };
        let mut data = [0; 4096];
        // Bounded work on the AppKit main thread. No raw diagnostics leave this process.
        for _ in 0..32 {
            match self.diagnostics.read(&mut data) {
                Ok(0) => break,
                Ok(n) => self.output.push(&data[..n]),
                Err(e) if e.kind() == io::ErrorKind::Interrupted => continue,
                Err(_) => break,
            }
        }
        Ok(status)
    }
    fn terminate_group(&mut self) -> io::Result<ExitStatus> {
        if let Some(status) = self.reaped {
            return Ok(status);
        }
        // The child is the leader of a freshly-created process group. Include
        // ProxyJump and askpass children when stopping an in-flight connection.
        if unsafe { libc::kill(-(self.child.id() as i32), libc::SIGKILL) } < 0 {
            let _ = self.child.kill();
        }
        let status = self.child.wait()?;
        self.reaped = Some(status);
        Ok(status)
    }
}

impl Drop for Process {
    fn drop(&mut self) {
        let _ = self.terminate_group();
    }
}

#[derive(Clone, Copy)]
struct Failure {
    message: &'static str,
    retryable: bool,
}

impl Failure {
    fn permanent(message: &'static str) -> Self {
        Self {
            message,
            retryable: false,
        }
    }
    fn connection() -> Self {
        Self {
            message: "SSH connection closed",
            retryable: true,
        }
    }
}

// Only remember known diagnostic categories. Never show arbitrary SSH banners,
// ProxyCommand output or configuration values, which can contain credentials.
#[derive(Default)]
struct Output {
    tail: String,
    forwards: Option<ForwardReport>,
    failure: Option<Failure>,
}

impl Output {
    fn push(&mut self, data: &[u8]) {
        let mut text = std::mem::take(&mut self.tail);
        text.push_str(&String::from_utf8_lossy(data).to_ascii_lowercase());
        if let Some(report) = &mut self.forwards {
            report.push(data);
        }
        let rules = [
            (
                "host key verification failed",
                "SSH host key is unknown or has changed; verify it in known_hosts",
            ),
            (
                "remote host identification has changed",
                "SSH host key has changed; verify it in known_hosts",
            ),
            ("host key for ", "SSH host key verification failed"),
            (
                "permission denied",
                "SSH authentication or access was denied",
            ),
            ("authentication failed", "SSH authentication failed"),
            (
                "too many authentication failures",
                "SSH authentication failed",
            ),
            ("load key ", "Cannot load the SSH identity"),
            ("bad configuration option", "Invalid OpenSSH configuration"),
            ("bad configuration options", "Invalid OpenSSH configuration"),
            (
                "bad owner or permissions",
                "OpenSSH rejected file permissions",
            ),
            (
                "no matching ",
                "SSH negotiation failed: no matching algorithm",
            ),
            ("invalid format", "Invalid SSH configuration or identity"),
            (
                "bad stdio forwarding specification",
                "Invalid SSH forwarding specification",
            ),
            (
                "address already in use",
                "Forwarding port is already in use",
            ),
            (
                "forwarding request failed",
                "OpenSSH rejected a forwarding request",
            ),
            (
                "could not request local forwarding",
                "Cannot bind the local forwarding port",
            ),
            (
                "remote port forwarding failed",
                "Server refused remote forwarding",
            ),
            (
                "can't open user config file",
                "Cannot read SSH configuration",
            ),
        ];
        if self.failure.is_none_or(|v| v.retryable)
            && let Some((_, message)) = rules.iter().find(|(needle, _)| text.contains(needle))
        {
            self.failure = Some(Failure::permanent(message));
        }
        if self.failure.is_none_or(|v| v.retryable) {
            for (needle, reason) in [
                ("connection refused", "SSH connection refused"),
                ("connection timed out", "SSH connection timed out"),
                (
                    "could not resolve hostname",
                    "SSH hostname could not be resolved",
                ),
                ("network is unreachable", "Network is unreachable"),
            ] {
                if text.contains(needle) {
                    self.failure = Some(Failure {
                        message: reason,
                        retryable: true,
                    });
                    break;
                }
            }
        }
        // Retain only a short suffix so a diagnostic split across reads can match.
        self.tail = text
            .chars()
            .rev()
            .take(80)
            .collect::<String>()
            .chars()
            .rev()
            .collect();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn system_ssh_resolves_the_exact_requested_forwards() {
        let p = Profile {
            name: "fixture".into(),
            host: "example.invalid".into(),
            config_file: Some("/dev/null".into()),
            user: "test".into(),
            port: Some(2222),
            jump: "relay.example".into(),
            ..Profile::default()
        };
        let mut command = common_command(&p, Path::new("/tmp/unused-mytunnel-socket"));
        command.arg("-G");
        for kind in [
            ForwardKind::Local,
            ForwardKind::Remote,
            ForwardKind::Dynamic,
        ] {
            let rule = Forward {
                kind,
                bind: "::1".into(),
                port: 4000,
                target: "::1".into(),
                target_port: 80,
            };
            add_forward(&mut command, &rule).ok().unwrap();
        }
        let output = command
            .arg("--")
            .arg(&p.host)
            .stdout(Stdio::piped())
            .output()
            .unwrap();
        assert!(output.status.success());
        let config = String::from_utf8(output.stdout).unwrap();
        for field in [
            "port 2222",
            "user test",
            "proxyjump relay.example",
            "localforward [::1]:4000 [::1]:80",
            "remoteforward [::1]:4000 [::1]:80",
            "dynamicforward [::1]:4000",
        ] {
            assert!(config.lines().any(|line| line == field), "missing {field}");
        }
    }

    #[test]
    fn a_security_failure_overrides_an_earlier_transient_error() {
        let mut output = Output::default();
        output.push(b"connection timed out\nHost key verif");
        output.push(b"ication failed.\n");
        assert!(!output.failure.unwrap().retryable);
        assert!(output.forwards.is_none());
    }

    #[test]
    fn invalid_profile_never_starts_a_process() {
        let p = Profile {
            name: "invalid".into(),
            host: "-oProxyCommand=x".into(),
            ..Profile::default()
        };
        let mut manager = Manager::new();
        let reason = manager.start(&p).unwrap_err();
        assert_eq!(manager.status(&p.id), format!("Failed: {reason}"));
        let diagnostics = manager.take_diagnostics();
        assert_eq!(diagnostics.len(), 1);
        assert_eq!(diagnostics[0].profile_id, p.id);
        assert_eq!(
            diagnostics[0].message.text(crate::i18n::Lang::Zh),
            "启动失败，连接设置无效"
        );
        assert!(manager.take_diagnostics().is_empty());
        assert!(manager.confirmed_forwards(&p.id).is_empty());
        assert!(manager.active_profile(&p.id).is_none());
        manager.stop(&p.id);
        assert_eq!(manager.status(&p.id), "Idle");
    }

    #[test]
    fn positional_ipv6_destination_does_not_include_forwarding_brackets() {
        assert_eq!(destination("[fe80::1%en0]"), "fe80::1%en0");
        assert_eq!(destination("office"), "office");
        assert_eq!(ssh_address("fe80::1%en0"), "[fe80::1%en0]");
    }

    #[test]
    fn descendants_exit_on_manual_stop_and_on_unexpected_leader_exit() {
        for unexpected_exit in [false, true] {
            let (mut witness, inherited_writer) = UnixStream::pair().unwrap();
            witness
                .set_read_timeout(Some(Duration::from_secs(4)))
                .unwrap();
            let mut command = Command::new("/bin/sh");
            let fixture = if unexpected_exit {
                "/bin/sleep 60 & printf x; exit 1"
            } else {
                "/bin/sleep 60 & printf x; wait"
            };
            command
                .args(["-c", fixture])
                .stdout(Stdio::from(OwnedFd::from(inherited_writer)));
            let mut leader = Process::spawn(&mut command).unwrap();
            drop(command);
            let mut buf = [0];
            witness.read_exact(&mut buf).unwrap();
            if unexpected_exit {
                let timeout = Instant::now() + Duration::from_secs(3);
                while leader.poll().ok().unwrap().is_none() {
                    assert!(Instant::now() < timeout);
                    std::thread::sleep(Duration::from_millis(5));
                }
            }
            drop(leader);
            // sleep inherited stdout. EOF proves it was removed along with the shell.
            assert_eq!(witness.read(&mut buf).unwrap(), 0);
        }
    }

    #[test]
    fn dropping_a_process_releases_the_child() {
        let mut command = Command::new("/bin/sleep");
        command.arg("60");
        let p = Process::spawn(&mut command).unwrap();
        let pid = p.child.id() as i32;
        drop(p);
        // waitpid has already reaped our child.
        assert_eq!(
            unsafe { libc::waitpid(pid, std::ptr::null_mut(), libc::WNOHANG) },
            -1
        );
        assert_eq!(
            io::Error::last_os_error().raw_os_error(),
            Some(libc::ECHILD)
        );
    }
}
