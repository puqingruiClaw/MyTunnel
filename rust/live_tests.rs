//! The test fixture starts two loopback SSH servers and an echo target.
use super::model::{Forward, ForwardKind, Profile};
use super::runtime::Manager;
use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::path::{Path, PathBuf};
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
    let mut socks = stream(ports[2]);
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
    assert!(
        dir.join("jump-used").exists(),
        "no direct-tcpip request through jump host"
    );
    drop(socks);

    let second = fixture_profile(&dir.join("configured"), "direct");
    manager.start(&second).unwrap();
    wait_status(&mut manager, &second.id, "Connected");
    let from_config = std::fs::read_to_string(dir.join("config-port"))
        .unwrap()
        .trim()
        .parse()
        .unwrap();
    verify_echo(&mut stream(from_config));

    std::fs::write(dir.join("disconnect"), b"").unwrap();
    wait_status(&mut manager, &tunnel.id, "Reconnecting");
    wait_status(&mut manager, &tunnel.id, "Connected");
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
