use serde::{Deserialize, Serialize};
use std::collections::HashSet;
use std::fs::{self, File, OpenOptions};
use std::io::{ErrorKind, Write};
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{SystemTime, UNIX_EPOCH};

mod import;
mod transfer;
pub use import::{import_legacy, import_ssh_config};
pub use transfer::read_tunnel_export;

static NEXT_ID: AtomicU64 = AtomicU64::new(1);

pub(crate) fn fresh_id() -> String {
    let stamp = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_nanos();
    format!(
        "{stamp:x}-{:x}-{:x}",
        std::process::id(),
        NEXT_ID.fetch_add(1, Ordering::Relaxed)
    )
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum ForwardKind {
    #[default]
    Local,
    Remote,
    Dynamic,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Forward {
    pub kind: ForwardKind,
    pub bind: String,
    pub port: u16,
    pub target: String,
    pub target_port: u16,
}

impl Default for Forward {
    fn default() -> Self {
        Self {
            kind: ForwardKind::Local,
            bind: "127.0.0.1".into(),
            port: 8080,
            target: "localhost".into(),
            target_port: 80,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Profile {
    pub id: String,
    pub name: String,
    pub host: String,
    pub user: String,
    pub port: Option<u16>,
    pub identity: String,
    pub jump: String,
    pub forwards: Vec<Forward>,
    pub auto_reconnect: bool,
    pub auto_start: bool,
    pub tags: Vec<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub credential: Option<String>,
    #[serde(default)]
    pub config_file: Option<String>,
    #[serde(default)]
    pub max_retries: u32,
    #[serde(default = "strict_by_default")]
    pub strict_host_key: bool,
}

fn strict_by_default() -> bool {
    true
}

impl Default for Profile {
    fn default() -> Self {
        Self {
            id: fresh_id(),
            name: String::new(),
            host: String::new(),
            user: String::new(),
            port: None,
            identity: String::new(),
            jump: String::new(),
            forwards: vec![Forward::default()],
            auto_reconnect: true,
            auto_start: false,
            tags: Vec::new(),
            credential: None,
            config_file: None,
            max_retries: 0,
            strict_host_key: true,
        }
    }
}

pub(crate) fn valid_host(host: &str) -> bool {
    if host.is_empty() || host.starts_with('-') {
        return false;
    }
    if host.contains(':') {
        let address = host
            .strip_prefix('[')
            .and_then(|s| s.strip_suffix(']'))
            .unwrap_or(host);
        let address = if let Some((address, zone)) = address.split_once('%') {
            if zone.is_empty()
                || !zone
                    .bytes()
                    .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'_' | b'-' | b'.'))
            {
                return false;
            }
            address
        } else {
            address
        };
        return address.parse::<std::net::Ipv6Addr>().is_ok();
    }
    host.bytes()
        .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'.' | b'-' | b'_'))
}

pub(crate) fn valid_user(user: &str) -> bool {
    !user.starts_with('-')
        && !user.is_empty()
        && user.bytes().all(|c| {
            c.is_ascii_alphanumeric() || matches!(c, b'_' | b'-' | b'.' | b'+' | b'@' | b'\\')
        })
}

pub(crate) fn valid_jump(hop: &str) -> bool {
    let hostport = match hop.rsplit_once('@') {
        Some((user, hp)) if valid_user(user) && !user.contains('@') => hp,
        Some(_) => return false,
        None => hop,
    };
    if hostport.starts_with('[') {
        let Some((addr, rest)) = hostport.split_once(']') else {
            return false;
        };
        valid_host(&format!("{addr}]"))
            && (rest.is_empty() || rest.strip_prefix(':').is_some_and(valid_port))
    } else {
        let (host, port) = hostport
            .split_once(':')
            .map_or((hostport, None), |(h, p)| (h, Some(p)));
        valid_host(host) && port.is_none_or(valid_port)
    }
}

fn valid_port(text: &str) -> bool {
    text.parse::<u16>().is_ok_and(|port| port != 0)
}

impl Profile {
    pub fn validate(&self) -> Result<(), String> {
        if self.id.is_empty() || self.id.chars().any(char::is_control) {
            return Err("Invalid profile ID".into());
        }
        if self.name.trim().is_empty() || self.name.chars().any(char::is_control) {
            return Err("A profile name is required".into());
        }
        if !valid_host(&self.host) {
            return Err("Enter a hostname, SSH alias or IP address".into());
        }
        if !self.user.is_empty() && !valid_user(&self.user) {
            return Err("Invalid SSH username".into());
        }
        if self.port == Some(0) {
            return Err("SSH port must be between 1 and 65535".into());
        }
        if !self.jump.is_empty() && !self.jump.split(',').all(valid_jump) {
            return Err("Invalid ProxyJump chain".into());
        }
        if self.identity.chars().any(char::is_control)
            || self
                .config_file
                .as_deref()
                .is_some_and(|p| p.is_empty() || p.chars().any(char::is_control))
        {
            return Err("Invalid file path".into());
        }
        if self
            .credential
            .as_deref()
            .is_some_and(|v| v.is_empty() || v.chars().any(char::is_control))
        {
            return Err("Invalid Keychain account".into());
        }
        if self.forwards.is_empty() && self.config_file.is_none() {
            return Err("Add a forward or select an SSH configuration file".into());
        }
        for rule in &self.forwards {
            if rule.bind != "*" && !valid_host(&rule.bind) {
                return Err("Invalid forwarding bind address".into());
            }
            if rule.port == 0 && rule.kind == ForwardKind::Dynamic {
                return Err("Dynamic forwards require a nonzero listening port".into());
            }
            if rule.kind != ForwardKind::Dynamic
                && (!valid_host(&rule.target) || rule.target_port == 0)
            {
                return Err("A forwarding target host and nonzero port are required".into());
            }
        }
        Ok(())
    }
}

#[derive(Deserialize, Serialize)]
struct Document {
    version: u32,
    profiles: Vec<Profile>,
}

pub struct Store {
    dir: PathBuf,
    // Comparing the exact loaded bytes also catches edits made outside this application.
    observed: Option<Option<Vec<u8>>>,
}

impl Store {
    pub fn directory(&self) -> &Path {
        &self.dir
    }

    pub fn open() -> Result<Self, String> {
        let dir = match std::env::var_os("MYTUNNEL_DATA_DIR") {
            Some(dir) if !dir.is_empty() => PathBuf::from(dir),
            _ => PathBuf::from(std::env::var_os("HOME").ok_or("Missing home directory")?)
                .join("Library/Application Support/MyTunnel/Rust"),
        };
        Self::at(dir)
    }

    fn at(dir: PathBuf) -> Result<Self, String> {
        fs::DirBuilder::new()
            .recursive(true)
            .mode(0o700)
            .create(&dir)
            .map_err(|e| e.to_string())?;
        Ok(Self {
            dir,
            observed: None,
        })
    }

    fn read(&self) -> Result<Option<Vec<u8>>, String> {
        match fs::read(self.dir.join("profiles.json")) {
            Ok(bytes) => Ok(Some(bytes)),
            Err(e) if e.kind() == ErrorKind::NotFound => Ok(None),
            Err(e) => Err(format!("Read profiles: {e}")),
        }
    }

    pub fn load(&mut self) -> Result<Vec<Profile>, String> {
        self.observed = None;
        let data = self.read()?;
        let profiles = match &data {
            None => Vec::new(),
            Some(bytes) => {
                let document: Document = serde_json::from_slice(bytes)
                    .map_err(|e| format!("Read profile document: {e}"))?;
                if document.version != 1 {
                    return Err(format!("Unsupported profile version {}", document.version));
                }
                validate_profiles(&document.profiles)?;
                document.profiles
            }
        };
        self.observed = Some(data);
        Ok(profiles)
    }

    pub fn save(&mut self, profiles: &[Profile]) -> Result<(), String> {
        validate_profiles(profiles)?;
        let expected = self
            .observed
            .as_ref()
            .ok_or("Load profiles before saving")?;
        let data = serde_json::to_vec_pretty(&Document {
            version: 1,
            profiles: profiles.to_vec(),
        })
        .map_err(|e| e.to_string())?;
        let lock = OpenOptions::new()
            .read(true)
            .write(true)
            .create(true)
            .truncate(false)
            .mode(0o600)
            .open(self.dir.join("profiles.lock"))
            .map_err(|e| format!("Open profiles lock: {e}"))?;
        lock.lock().map_err(|e| format!("Lock profiles: {e}"))?;
        if &self.read()? != expected {
            return Err("Profiles changed on disk. Reload before saving.".into());
        }
        write_private_atomic(&self.dir.join("profiles.json"), &data)
            .map_err(|e| format!("Save profiles: {e}"))?;
        self.observed = Some(Some(data));
        Ok(())
    }
}

fn write_private_atomic(path: &Path, data: &[u8]) -> std::io::Result<()> {
    let tmp = path.with_file_name(format!(".mytunnel-{}.tmp", fresh_id()));
    let mut output = OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(&tmp)?;
    let write = output
        .write_all(data)
        .and_then(|()| output.sync_all())
        .and_then(|()| fs::rename(&tmp, path));
    if let Err(error) = write {
        let _ = fs::remove_file(&tmp);
        return Err(error);
    }
    // The rename has committed. A caller may roll back newly stored credentials
    // on Err, so a directory flush cannot turn this visible commit into failure.
    if let Some(dir) = path.parent() {
        let _ = File::open(dir).and_then(|dir| dir.sync_all());
    }
    Ok(())
}

fn validate_profiles(profiles: &[Profile]) -> Result<(), String> {
    let mut ids = HashSet::new();
    for profile in profiles {
        profile
            .validate()
            .map_err(|e| format!("{}: {e}", profile.name))?;
        if !ids.insert(&profile.id) {
            return Err("Duplicate profile ID".into());
        }
    }
    Ok(())
}

pub fn merge_import(existing: &mut Vec<Profile>, imported: Vec<Profile>) -> usize {
    let mut ids: HashSet<_> = existing.iter().map(|p| p.id.clone()).collect();
    let before = existing.len();
    existing.extend(imported.into_iter().filter(|p| ids.insert(p.id.clone())));
    existing.len() - before
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn invalid_endpoints_and_jump_chains_are_rejected() {
        let mut p = Profile {
            name: "Sample".into(),
            host: "db.internal".into(),
            jump: "alice@[::1]:2201,gateway".into(),
            ..Profile::default()
        };
        assert!(p.validate().is_ok());
        p.jump = "gateway:65536".into();
        assert!(p.validate().is_err());
        p.jump.clear();
        p.host = "-oProxyCommand=bad".into();
        assert!(p.validate().is_err());
    }

    #[test]
    fn explicit_user_and_scoped_ipv6_are_preserved() {
        let mut p = Profile {
            name: "science".into(),
            host: "[fe80::1%en0]".into(),
            user: "alice@example.org".into(),
            ..Profile::default()
        };
        assert!(p.validate().is_ok());
        p.host = "fe80::1%".into();
        assert!(p.validate().is_err());
        p.host = "fe80::1%en0".into();
        p.user = "-oProxyCommand".into();
        assert!(p.validate().is_err());
    }

    #[test]
    fn stale_writer_and_broken_store_cannot_overwrite() {
        let dir = std::env::temp_dir().join(format!("mytunnel-model-{}", fresh_id()));
        let mut a = Store::at(dir.clone()).unwrap();
        let mut b = Store::at(dir.clone()).unwrap();
        assert!(a.load().unwrap().is_empty());
        b.load().unwrap();
        let p = Profile {
            name: "example".into(),
            host: "example.org".into(),
            ..Profile::default()
        };
        a.save(std::slice::from_ref(&p)).unwrap();
        assert!(b.save(&[]).is_err());
        assert_eq!(b.load().unwrap(), vec![p]);
        fs::write(dir.join("profiles.json"), b"{").unwrap();
        assert!(b.load().is_err());
        assert!(b.save(&[]).is_err());
        assert_eq!(fs::read(dir.join("profiles.json")).unwrap(), b"{");
        fs::remove_dir_all(dir).unwrap();
    }
}
