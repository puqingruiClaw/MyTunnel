use security_framework::passwords::{get_generic_password, set_generic_password};
use std::ffi::{OsStr, OsString};
use std::io::{self, Read, Write};
use std::mem::{MaybeUninit, size_of, size_of_val};
use std::os::fd::AsRawFd;
use std::os::unix::ffi::OsStringExt;
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::Arc;
use std::sync::atomic::{AtomicU32, Ordering};
use std::time::Duration;

const SERVICE: &str = "com.mytunnel.app";
const REVOKED: u32 = u32::MAX;

pub fn save(account: &str, secret: &str) -> Result<(), String> {
    if account.is_empty() || secret.is_empty() || secret.contains(['\n', '\r', '\0']) {
        return Err("请输入一行有效的密码或私钥口令".into());
    }
    set_generic_password(SERVICE, account, secret.as_bytes())
        .map_err(|e| format!("无法保存到登录钥匙串：{e}"))
}

pub fn discard_new(account: &str) -> Result<(), String> {
    if !account.starts_with("rust-") {
        return Err("仅可清理新版创建的钥匙串引用".into());
    }
    match security_framework::passwords::delete_generic_password(SERVICE, account) {
        Ok(()) => Ok(()),
        Err(error) if error.code() == -25300 => Ok(()),
        Err(error) => Err(format!("无法清理钥匙串条目：{error}")),
    }
}

// OpenSSH launches askpass with no inherited application file descriptors.
// A private socket lets the main app retain Keychain access under its own identity.
pub struct Broker {
    directory: PathBuf,
    executable: PathBuf,
    ssh_pid: Arc<AtomicU32>,
}

impl Broker {
    pub fn new(account: &str) -> Result<Self, String> {
        let executable = std::env::current_exe().map_err(|e| e.to_string())?;
        let account = account.to_owned();
        Self::with_reader(executable, move || {
            get_generic_password(SERVICE, &account).ok()
        })
    }

    fn with_reader(
        executable: PathBuf,
        read_secret: impl Fn() -> Option<Vec<u8>> + Send + 'static,
    ) -> Result<Self, String> {
        let mut template = b"/tmp/mytunnel-ask.XXXXXX\0".to_vec();
        // mkdtemp creates a new mode-0700 directory and replaces the six X bytes.
        if unsafe { libc::mkdtemp(template.as_mut_ptr().cast()) }.is_null() {
            return Err(io::Error::last_os_error().to_string());
        }
        template.pop();
        let directory = PathBuf::from(OsString::from_vec(template));
        let broker = Self {
            directory,
            executable,
            ssh_pid: Arc::new(AtomicU32::new(0)),
        };
        let listener = UnixListener::bind(broker.socket()).map_err(|e| e.to_string())?;
        let expected_pid = broker.ssh_pid.clone();
        let program = std::fs::canonicalize(&broker.executable).map_err(|e| e.to_string())?;
        std::thread::Builder::new()
            .name("ssh-askpass".into())
            .spawn(move || {
                for incoming in listener.incoming() {
                    if expected_pid.load(Ordering::Acquire) == REVOKED {
                        break;
                    }
                    let Ok(mut peer) = incoming else { break };
                    // The helper can connect just before spawn() returns its parent's PID.
                    for _ in 0..100 {
                        if expected_pid.load(Ordering::Acquire) != 0 {
                            break;
                        }
                        std::thread::sleep(Duration::from_millis(5));
                    }
                    let pid = expected_pid.load(Ordering::Acquire);
                    if pid == 0 || pid == REVOKED || !is_our_helper(&peer, pid, &program) {
                        continue;
                    }
                    if let Some(secret) = read_secret()
                        && expected_pid.load(Ordering::Acquire) == pid
                        && !secret.is_empty()
                        && !secret.iter().any(|b| matches!(b, 0 | b'\n' | b'\r'))
                    {
                        let _ = peer.set_write_timeout(Some(Duration::from_secs(2)));
                        let _ = peer.write_all(&secret);
                    }
                }
            })
            .map_err(|e| e.to_string())?;
        Ok(broker)
    }

    fn socket(&self) -> PathBuf {
        self.directory.join("ask")
    }

    pub fn configure(&self, command: &mut Command) {
        command
            .env("SSH_ASKPASS", &self.executable)
            .env("SSH_ASKPASS_REQUIRE", "force")
            .env("MYTUNNEL_ASKPASS_SOCKET", self.socket());
    }

    pub fn authorize(&self, pid: u32) {
        self.ssh_pid.store(pid, Ordering::Release);
    }
}

impl Drop for Broker {
    fn drop(&mut self) {
        self.ssh_pid.store(REVOKED, Ordering::Release);
        let socket = self.socket();
        let _ = UnixStream::connect(&socket); // wake accept after revocation
        let _ = std::fs::remove_file(socket);
        let _ = std::fs::remove_dir(&self.directory);
    }
}

fn is_our_helper(peer: &UnixStream, ssh_pid: u32, program: &Path) -> bool {
    let mut pid: libc::pid_t = 0;
    let mut len = size_of_val(&pid) as libc::socklen_t;
    // Read the kernel's identity for this socket peer. The helper supplies no PID.
    let status = unsafe {
        libc::getsockopt(
            peer.as_raw_fd(),
            libc::SOL_LOCAL,
            libc::LOCAL_PEERPID,
            (&mut pid as *mut libc::pid_t).cast(),
            &mut len,
        )
    };
    if status != 0 || pid <= 0 || len as usize != size_of_val(&pid) {
        return false;
    }
    let mut info = MaybeUninit::<libc::proc_bsdinfo>::uninit();
    let count = unsafe {
        libc::proc_pidinfo(
            pid,
            libc::PROC_PIDTBSDINFO,
            0,
            info.as_mut_ptr().cast(),
            size_of::<libc::proc_bsdinfo>() as i32,
        )
    };
    if count as usize != size_of::<libc::proc_bsdinfo>() {
        return false;
    }
    let info = unsafe { info.assume_init() };
    if info.pbi_ppid != ssh_pid || info.pbi_uid != unsafe { libc::geteuid() } {
        return false;
    }
    let mut path = vec![0u8; 4096];
    let n = unsafe { libc::proc_pidpath(pid, path.as_mut_ptr().cast(), path.len() as u32) };
    if n <= 0 {
        return false;
    }
    path.truncate(n as usize);
    if path.last() == Some(&0) {
        path.pop();
    }
    std::fs::canonicalize(OsString::from_vec(path)).is_ok_and(|p| p == program)
}

fn accepts_prompt(kind: &str, prompt: &str) -> bool {
    let message = prompt.trim().to_ascii_lowercase();
    match kind {
        "key" => message.starts_with("enter passphrase for key ") && message.ends_with(':'),
        "password" => message == "password:" || message.ends_with("'s password:"),
        _ => false,
    }
}

pub fn answer(socket: &OsStr) -> Result<(), ()> {
    let prompt = std::env::args().nth(1).ok_or(())?;
    let kind = std::env::var("MYTUNNEL_ASKPASS_KIND").map_err(|_| ())?;
    if !accepts_prompt(&kind, &prompt) || std::env::var_os("SSH_ASKPASS_PROMPT").is_some() {
        return Err(());
    }
    let peer = UnixStream::connect(socket).map_err(|_| ())?;
    peer.set_read_timeout(Some(Duration::from_secs(90)))
        .map_err(|_| ())?;
    let mut secret = Vec::new();
    peer.take(65537).read_to_end(&mut secret).map_err(|_| ())?;
    if secret.is_empty() || secret.len() > 65536 {
        return Err(());
    }
    // OpenSSH owns this pipe and consumes a single line. Never log its contents.
    let mut stdout = io::stdout().lock();
    stdout
        .write_all(&secret)
        .and_then(|_| stdout.write_all(b"\n"))
        .map_err(|_| ())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn only_matching_ssh_prompts_receive_a_credential() {
        assert!(accepts_prompt(
            "key",
            "Enter passphrase for key '/tmp/key': "
        ));
        assert!(accepts_prompt("password", "user@example's password: "));
        assert!(!accepts_prompt(
            "password",
            "Are you sure you want to continue connecting?"
        ));
        assert!(!accepts_prompt("key", "user@example's password:"));
        assert!(!accepts_prompt("password", "One-time code:"));
    }

    #[test]
    fn broker_rejects_direct_requests_and_cleans_up() {
        let broker = Broker::new("unused-test-account").unwrap();
        broker.authorize(std::process::id());
        let path = broker.socket();
        let mut peer = UnixStream::connect(&path).unwrap();
        let mut response = Vec::new();
        peer.read_to_end(&mut response).unwrap();
        assert!(response.is_empty());
        drop(broker);
        assert!(!path.exists());
    }

    #[test]
    #[ignore = "run scripts/test-rust-ssh.py with the isolated credential fixture"]
    fn openssh_askpass_authenticates_with_password_and_encrypted_key() {
        let dir = PathBuf::from(std::env::var_os("MYTUNNEL_SSH_FIXTURE").unwrap());
        let program = PathBuf::from(std::env::var_os("MYTUNNEL_FIXTURE_EXECUTABLE").unwrap());
        for kind in ["password", "key"] {
            let source = dir.join(format!("{kind}-response"));
            let broker =
                Broker::with_reader(program.clone(), move || std::fs::read(&source).ok()).unwrap();
            let mut command = Command::new("/usr/bin/ssh");
            broker.configure(&mut command);
            command
                .env("MYTUNNEL_ASKPASS_KIND", kind)
                .env("LC_ALL", "C")
                .arg("-F")
                .arg(dir.join("credential-config"))
                .args([
                    "-o",
                    "BatchMode=no",
                    "-o",
                    "NumberOfPasswordPrompts=1",
                    "-o",
                    if kind == "key" {
                        "PreferredAuthentications=publickey"
                    } else {
                        "PreferredAuthentications=password"
                    },
                    "--",
                    "direct",
                    "fixture-check",
                ])
                .stdin(std::process::Stdio::null())
                .stdout(std::process::Stdio::piped());
            let child = command.spawn().unwrap();
            broker.authorize(child.id());
            let result = child.wait_with_output().unwrap();
            assert!(result.status.success(), "{kind} authentication failed");
            assert_eq!(result.stdout, b"fixture-ok\n");
        }
    }
}
