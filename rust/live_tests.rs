//! The test fixture starts two loopback SSH servers and an echo target.
use super::i18n::Lang;
use super::model::{Forward, ForwardKind, Profile};
use super::runtime::Manager;
use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::time::{Duration, Instant};

fn wait_status(manager: &mut Manager, id: &str, wanted: &str) -> String {
    let deadline = Instant::now() + Duration::from_secs(20);
    loop {
        manager.tick();
        let status = manager.status(id);
        if status.starts_with(wanted) {
            return status;
        }
        assert!(
            !status.starts_with("Failed") && Instant::now() < deadline,
            "expected {wanted}, observed {status}"
        );
        std::thread::sleep(Duration::from_millis(25));
    }
}

fn stream(port: u16) -> TcpStream {
    let stream = TcpStream::connect(("127.0.0.1", port)).unwrap();
    stream
        .set_read_timeout(Some(Duration::from_secs(4)))
        .unwrap();
    stream
        .set_write_timeout(Some(Duration::from_secs(4)))
        .unwrap();
    stream
}

fn verify_echo(stream: &mut TcpStream) {
    let payload = b"mytunnel: e2e encrypted forwarding\n";
    stream.write_all(payload).unwrap();
    let mut received = vec![0; payload.len()];
    stream.read_exact(&mut received).unwrap();
    assert_eq!(&received, payload);
}

fn verify_socks(port: u16, target: u16) {
    let mut socks = stream(port);
    socks.write_all(&[5, 1, 0]).unwrap();
    let mut method = [0; 2];
    socks.read_exact(&mut method).unwrap();
    assert_eq!(method, [5, 0]);
    let [hi, lo] = target.to_be_bytes();
    socks
        .write_all(&[5, 1, 0, 1, 127, 0, 0, 1, hi, lo])
        .unwrap();
    let mut reply = [0; 10];
    socks.read_exact(&mut reply).unwrap();
    assert_eq!(reply[..4], [5, 0, 0, 1]);
    verify_echo(&mut socks);
}

fn available_ports(count: usize) -> Vec<u16> {
    let sockets: Vec<_> = (0..count)
        .map(|_| TcpListener::bind(("127.0.0.1", 0)).unwrap())
        .collect();
    sockets
        .iter()
        .map(|s| s.local_addr().unwrap().port())
        .collect()
}

fn fixture_profile(config: &Path, alias: &str) -> Profile {
    super::model::import_ssh_config(config)
        .unwrap()
        .into_iter()
        .find(|p| p.host == alias)
        .expect("imported SSH alias")
}

#[test]
#[ignore = "run scripts/test-rust-ssh.py with AsyncSSH installed"]
fn openssh_data_and_lifecycle() {
    let dir = PathBuf::from(std::env::var_os("MYTUNNEL_SSH_FIXTURE").expect("fixture directory"));
    let target: u16 = std::fs::read_to_string(dir.join("port"))
        .unwrap()
        .trim()
        .parse()
        .unwrap();
    let ports = available_ports(3);
    let mut tunnel = fixture_profile(&dir.join("config"), "target");
    for (index, kind) in [
        ForwardKind::Local,
        ForwardKind::Remote,
        ForwardKind::Dynamic,
    ]
    .into_iter()
    .enumerate()
    {
        tunnel.forwards.push(Forward {
            kind,
            bind: "127.0.0.1".into(),
            port: ports[index],
            target: "127.0.0.1".into(),
            target_port: target,
        });
    }
    let mut manager = Manager::new();
    manager.start(&tunnel).unwrap();
    wait_status(&mut manager, &tunnel.id, "Connected");
    verify_echo(&mut stream(ports[0]));
    verify_echo(&mut stream(ports[1]));
    verify_socks(ports[2], target);
    assert!(
        dir.join("jump-used").exists(),
        "no direct-tcpip request through jump host"
    );

    let second = fixture_profile(&dir.join("configured"), "direct");
    manager.start(&second).unwrap();
    wait_status(&mut manager, &second.id, "Connected");
    let from_config = std::fs::read_to_string(dir.join("config-port"))
        .unwrap()
        .trim()
        .parse()
        .unwrap();
    verify_echo(&mut stream(from_config));

    manager.take_diagnostics();
    std::fs::write(dir.join("disconnect"), b"").unwrap();
    wait_status(&mut manager, &tunnel.id, "Reconnecting");
    let retry = manager.take_diagnostics();
    assert!(retry.iter().any(|event| {
        event.profile_id == tunnel.id
            && event
                .message
                .text(Lang::Zh)
                .contains("1 秒后进行第 1 次重连")
            && event.message.text(Lang::En).contains("Retry #1 in 1 s")
    }));
    wait_status(&mut manager, &tunnel.id, "Connected");
    assert!(manager.take_diagnostics().iter().any(|event| {
        event.profile_id == tunnel.id
            && event.message.text(Lang::Zh).contains("OpenSSH 已确认转发")
            && event
                .message
                .text(Lang::En)
                .contains("OpenSSH confirmed forwarding")
    }));
    verify_echo(&mut stream(ports[0]));
    manager.stop(&tunnel.id);
    assert_eq!(manager.status(&tunnel.id), "Idle");
    wait_status(&mut manager, &second.id, "Connected");
    verify_echo(&mut stream(from_config));
    assert!(TcpStream::connect(("127.0.0.1", ports[0])).is_err());

    let mut agent_only = fixture_profile(&dir.join("agent-config"), "direct");
    agent_only.forwards = vec![tunnel.forwards[0].clone()];
    manager.start(&agent_only).unwrap();
    wait_status(&mut manager, &agent_only.id, "Connected");
    verify_echo(&mut stream(ports[0]));
    manager.stop(&agent_only.id);

    let invalid = fixture_profile(&dir.join("changed-host"), "direct");
    manager.start(&invalid).unwrap();
    wait_status(&mut manager, &invalid.id, "Failed");
    assert!(
        manager
            .status(&invalid.id)
            .to_lowercase()
            .contains("host key")
    );

    let occupied = TcpListener::bind(("127.0.0.1", 0)).unwrap();
    let mut collision = second.clone();
    collision.id = "occupied".into();
    collision.config_file = Some(dir.join("config").to_str().unwrap().into());
    collision.forwards = vec![Forward {
        kind: ForwardKind::Local,
        bind: "127.0.0.1".into(),
        port: occupied.local_addr().unwrap().port(),
        target: "127.0.0.1".into(),
        target_port: target,
    }];
    manager.start(&collision).unwrap();
    wait_status(&mut manager, &collision.id, "Failed");
    assert!(manager.confirmed_forwards(&collision.id).is_empty());
    assert!(manager.take_diagnostics().iter().any(|event| {
        event.profile_id == collision.id
            && event.message.text(Lang::Zh).contains("申请转发失败")
            && event
                .message
                .text(Lang::En)
                .contains("Forwarding request failed")
    }));
    collision.forwards[0].kind = ForwardKind::Remote;
    manager.start(&collision).unwrap();
    wait_status(&mut manager, &collision.id, "Failed");

    std::fs::write(dir.join("disconnect"), b"").unwrap();
    wait_status(&mut manager, &second.id, "Reconnecting");
    manager.stop(&second.id);
    std::thread::sleep(Duration::from_millis(1100));
    manager.tick();
    assert_eq!(manager.status(&second.id), "Idle");
    manager.stop_all();
    assert!(TcpStream::connect(("127.0.0.1", from_config)).is_err());
}

#[test]
#[ignore = "run scripts/test-rust-ssh.py with the isolated SSH fixture"]
fn openssh_transport_statistics_exclude_forwarded_sockets() {
    use crate::runtime::traffic::Sampler;
    let dir = PathBuf::from(std::env::var_os("MYTUNNEL_SSH_FIXTURE").unwrap());
    let target = std::fs::read_to_string(dir.join("port"))
        .unwrap()
        .trim()
        .parse()
        .unwrap();
    let mut manager = Manager::new();
    let mut sampler = Sampler::default();
    for alias in ["direct", "target"] {
        let mut profile = fixture_profile(&dir.join("config"), alias);
        profile.forwards = vec![Forward {
            port: 0,
            target: "127.0.0.1".into(),
            target_port: target,
            ..Forward::default()
        }];
        manager.start(&profile).unwrap();
        wait_status(&mut manager, &profile.id, "Connected");
        let flow = manager
            .transport(&profile.id)
            .expect("authenticated SSH transport");
        let deadline = Instant::now() + Duration::from_secs(7);
        let mut next_sample = |min_received| loop {
            if let Some(sample) = sampler.read(Some(flow))
                && sample.received >= min_received
            {
                break sample;
            }
            assert!(
                Instant::now() < deadline,
                "missing traffic sample for {alias}"
            );
            std::thread::sleep(Duration::from_millis(25));
        };
        let baseline = next_sample(0);
        assert!(baseline.rtt_ms.is_some());
        let port = manager.allocated_port(&profile.id, 0).unwrap();
        let mut client = stream(port);
        let payload = vec![42; 64 * 1024];
        client.write_all(&payload).unwrap();
        let mut echo = vec![0; payload.len()];
        client.read_exact(&mut echo).unwrap();
        assert_eq!(payload, echo);
        let sample = next_sample(baseline.received + payload.len() as u64);
        for delta in [
            sample.received - baseline.received,
            sample.sent - baseline.sent,
        ] {
            assert!(
                delta >= payload.len() as u64 && delta < 2 * payload.len() as u64,
                "{alias}: {delta}"
            );
        }
        assert!(sample.rates.is_some_and(|(rx, tx)| rx > 0. && tx > 0.));
        manager.stop(&profile.id);
        assert!(sampler.read(manager.transport(&profile.id)).is_none());
    }
}

struct TerminalSession(Child);

impl Drop for TerminalSession {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

#[test]
#[ignore = "run scripts/test-rust-ssh.py with the isolated SSH fixture"]
fn openssh_terminal_command_replays_confirmed_forwards() {
    let dir = PathBuf::from(std::env::var_os("MYTUNNEL_SSH_FIXTURE").unwrap());
    let read_port = |name| {
        std::fs::read_to_string(dir.join(name))
            .unwrap()
            .trim()
            .parse::<u16>()
            .unwrap()
    };
    let (target, inherited) = (read_port("port"), read_port("config-port"));
    let mut p = fixture_profile(&dir.join("replay's ssh config"), "direct");
    let socks = available_ports(1)[0];
    for (kind, port) in [
        (ForwardKind::Local, 0),
        (ForwardKind::Remote, 0),
        (ForwardKind::Dynamic, socks),
    ] {
        p.forwards.push(Forward {
            kind,
            bind: "127.0.0.1".into(),
            port,
            target: "127.0.0.1".into(),
            target_port: target,
        });
    }
    let mut manager = Manager::new();
    manager.start(&p).unwrap();
    wait_status(&mut manager, &p.id, "Connected");
    let local = manager.allocated_port(&p.id, 0).unwrap();
    let remote = manager.allocated_port(&p.id, 1).unwrap();
    let confirmed = manager
        .confirmed_forwards(&p.id)
        .iter()
        .map(|rule| rule.text(Lang::En))
        .collect::<Vec<_>>()
        .join("\n");
    for port in [local, remote, socks, inherited] {
        assert!(
            confirmed.contains(&port.to_string()),
            "missing confirmed port {port}: {confirmed}"
        );
    }
    let mut edited = p.clone();
    edited.host = "future-config.invalid".into();
    let command = manager.terminal_command(&edited).unwrap();
    assert!(!command.contains("future-config.invalid"));
    manager.stop(&p.id);

    // Execute exactly the text offered to the clipboard, including its shell quoting.
    let mut session = TerminalSession(
        Command::new("/bin/sh")
            .arg("-c")
            .arg(format!("exec {command}"))
            .stdin(Stdio::null())
            .spawn()
            .unwrap(),
    );
    let deadline = Instant::now() + Duration::from_secs(10);
    loop {
        assert!(
            session.0.try_wait().unwrap().is_none(),
            "the copied command exited early"
        );
        if let Ok(mut connected) = TcpStream::connect(("127.0.0.1", local)) {
            connected
                .set_read_timeout(Some(Duration::from_secs(4)))
                .unwrap();
            verify_echo(&mut connected);
            break;
        }
        assert!(
            Instant::now() < deadline,
            "the copied command did not bind its local port"
        );
        std::thread::sleep(Duration::from_millis(25));
    }
    verify_echo(&mut stream(remote));
    verify_echo(&mut stream(inherited));
    verify_socks(socks, target);
}
