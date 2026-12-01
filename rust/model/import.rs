use super::{Forward, ForwardKind, Profile, valid_host};
use serde::Deserialize;
use std::collections::HashSet;
use std::ffi::CString;
use std::fs;
use std::os::unix::ffi::OsStrExt;
use std::path::{Component, Path, PathBuf};
use std::process::Command;

pub fn import_ssh_config(path: &Path) -> Result<Vec<Profile>, String> {
    let root = fs::canonicalize(path).map_err(|e| format!("Open SSH configuration: {e}"))?;
    let source = root.to_str().ok_or("SSH configuration path is not UTF-8")?;
    let mut visited = HashSet::new();
    let mut aliases = Vec::new();
    read_aliases(&root, &mut visited, &mut aliases)?;
    let mut seen = HashSet::new();
    let mut profiles = Vec::new();
    for alias in aliases {
        let key = alias.to_ascii_lowercase();
        if !seen.insert(key.clone()) {
            continue;
        }
        // Store alias and source together. At connect time ssh evaluates Host, Match,
        // Include and forward directives itself, including per-host jump identities.
        let id = stable_ssh_id(source, &key);
        profiles.push(Profile {
            id,
            name: alias.clone(),
            host: alias,
            forwards: Vec::new(),
            config_file: Some(source.to_owned()),
            ..Profile::default()
        });
    }
    Ok(profiles)
}

fn stable_ssh_id(source: &str, alias: &str) -> String {
    let mut hash = 0x6c62272e07bb014262b821756295c58du128;
    for byte in source.bytes().chain([0]).chain(alias.bytes()) {
        hash = (hash ^ u128::from(byte)).wrapping_mul(0x0000000001000000000000000000013b);
    }
    format!("ssh-{hash:032x}")
}

fn read_aliases(
    path: &Path,
    visited: &mut HashSet<PathBuf>,
    aliases: &mut Vec<String>,
) -> Result<(), String> {
    let canonical = fs::canonicalize(path).map_err(|e| format!("Read SSH include: {e}"))?;
    if !visited.insert(canonical.clone()) {
        return Ok(());
    }
    if !fs::metadata(&canonical)
        .map_err(|e| e.to_string())?
        .is_file()
    {
        return Err("SSH configuration must be a regular file".into());
    }
    let text =
        fs::read_to_string(&canonical).map_err(|e| format!("Read SSH configuration: {e}"))?;
    for line in text.lines() {
        let line = line.trim_start();
        let split = line
            .find(|c: char| c.is_ascii_whitespace() || c == '=')
            .unwrap_or(line.len());
        let key = &line[..split];
        if !key.eq_ignore_ascii_case("host") && !key.eq_ignore_ascii_case("include") {
            continue;
        }
        let value = line[split..]
            .trim_start()
            .trim_start_matches('=')
            .trim_start();
        for token in ssh_tokens(value)? {
            if key.eq_ignore_ascii_case("host") {
                if !token.contains(['*', '?', '!']) && valid_host(&token) {
                    aliases.push(token);
                }
            } else {
                for file in expand_include(&token)? {
                    read_aliases(&file, visited, aliases)?;
                }
            }
        }
    }
    Ok(())
}

fn ssh_tokens(text: &str) -> Result<Vec<String>, String> {
    let mut tokens = Vec::new();
    let mut token = String::new();
    let mut quote = None;
    let mut escaped = false;
    for c in text.chars() {
        if escaped {
            token.push(c);
            escaped = false;
            continue;
        }
        if c == '\\' && quote != Some('\'') {
            escaped = true;
            continue;
        }
        if quote == Some(c) {
            quote = None;
            continue;
        }
        if quote.is_none() {
            if c == '"' || c == '\'' {
                quote = Some(c);
                continue;
            }
            if c == '#' && token.is_empty() {
                break;
            }
            if c.is_ascii_whitespace() {
                if !token.is_empty() {
                    tokens.push(std::mem::take(&mut token));
                }
                continue;
            }
        }
        token.push(c);
    }
    if quote.is_some() || escaped {
        return Err("Unterminated SSH configuration token".into());
    }
    if !token.is_empty() {
        tokens.push(token);
    }
    Ok(tokens)
}

// fnmatch is provided by libSystem. Paths are enumerated without a shell.
unsafe extern "C" {
    fn fnmatch(pattern: *const std::ffi::c_char, text: *const std::ffi::c_char, flags: i32) -> i32;
}

fn expand_include(value: &str) -> Result<Vec<PathBuf>, String> {
    let home = || {
        std::env::var_os("HOME")
            .map(PathBuf::from)
            .ok_or("Missing home directory")
    };
    let pattern = if let Some(rest) = value.strip_prefix("~/") {
        home()?.join(rest)
    } else if Path::new(value).is_absolute() {
        PathBuf::from(value)
    } else {
        home()?.join(".ssh").join(value)
    };
    let mut paths = vec![PathBuf::new()];
    for component in pattern.components() {
        let Component::Normal(part) = component else {
            for path in &mut paths {
                path.push(component.as_os_str());
            }
            continue;
        };
        let bytes = part.as_bytes();
        if !bytes.iter().any(|b| matches!(b, b'*' | b'?' | b'[')) {
            for path in &mut paths {
                path.push(part);
            }
            continue;
        }
        let mut next = Vec::new();
        let pat = CString::new(bytes).map_err(|_| "NUL in SSH include")?;
        for dir in paths {
            if !dir.is_dir() {
                continue;
            }
            for entry in fs::read_dir(dir).map_err(|e| e.to_string())? {
                let entry = entry.map_err(|e| e.to_string())?;
                let filename = entry.file_name();
                if filename.as_bytes().starts_with(b".") && !bytes.starts_with(b".") {
                    continue;
                }
                let name = CString::new(filename.as_bytes()).map_err(|_| "NUL in filename")?;
                // Both buffers are NUL-terminated for the duration of this call.
                if unsafe { fnmatch(pat.as_ptr(), name.as_ptr(), 0) } == 0 {
                    next.push(entry.path());
                }
            }
        }
        next.sort();
        paths = next;
    }
    paths.retain(|path| path.is_file());
    Ok(paths)
}

#[derive(Deserialize)]
struct LegacyRow {
    id: String,
    name: String,
    kind: ForwardKind,
    host: Option<String>,
    user: Option<String>,
    port: Option<u16>,
    identity: Option<String>,
    password: i32,
    passphrase: Option<i32>,
    interactive: i32,
    reference: Option<String>,
    policy: Option<String>,
    bindings: String,
    jump_order: String,
    jumps: String,
    tags: String,
    auto_start: i32,
    auto_reconnect: i32,
    max_retries: u32,
}

#[derive(Deserialize)]
struct LegacyBinding {
    #[serde(rename = "listenHost")]
    bind: String,
    #[serde(rename = "listenPort")]
    port: u16,
    #[serde(rename = "targetHost")]
    target: String,
    #[serde(rename = "targetPort")]
    target_port: u16,
}

#[derive(Deserialize)]
struct LegacyJump {
    id: String,
    host: String,
    user: String,
    port: u16,
    agent: bool,
}

const LEGACY_SQL: &str = "
PRAGMA trusted_schema=OFF;
PRAGMA query_only=ON;
SELECT hex(t.ZID) AS id, t.ZNAME AS name, t.ZKINDRAW AS kind, h.ZHOSTNAME AS host,
h.ZUSER AS user, h.ZPORT AS port, h.ZIDENTITYFILE AS identity,
h.ZPASSWORD IS NOT NULL AS password,
h.ZPASSPHRASEINKEYCHAIN AS passphrase,
h.ZKEYBOARDINTERACTIVE IS NOT NULL AS interactive,
h.ZKEYCHAINREF AS reference, h.ZSTRICTHOSTKEYCHECKING AS policy,
hex(t.ZBINDINGSDATA) AS bindings, hex(t.ZJUMPCHAINORDERDATA) AS jump_order,
(SELECT json_group_array(json_object('id',hex(j.ZID),'host',j.ZHOSTNAME,'user',j.ZUSER,'port',j.ZPORT,
  'agent',json(CASE WHEN j.ZAGENT IS NOT NULL THEN 'true' ELSE 'false' END)))
 FROM Z_1TUNNELSUSINGASJUMP r JOIN ZHOSTALIAS j ON j.Z_PK=r.Z_1JUMPCHAIN WHERE r.Z_3TUNNELSUSINGASJUMP=t.Z_PK) AS jumps,
(SELECT json_group_array(tag.ZNAME) FROM Z_2TUNNELS k JOIN ZTAG tag ON tag.Z_PK=k.Z_2TAGS WHERE k.Z_3TUNNELS=t.Z_PK) AS tags,
t.ZAUTOSTART AS auto_start,
t.ZAUTORECONNECT AS auto_reconnect, t.ZMAXRETRIES AS max_retries
FROM ZTUNNEL t LEFT JOIN ZHOSTALIAS h ON h.Z_PK=t.ZHOST ORDER BY t.Z_PK";

/// Explicit opt-in only. Immutable mode prevents SQLite from creating lock/WAL sidecars.
/// Refuse live WALs to avoid silently importing an older snapshot.
pub fn import_legacy(path: &Path) -> Result<Vec<Profile>, String> {
    let path = fs::canonicalize(path).map_err(|e| format!("Open legacy store: {e}"))?;
    if !path.is_file() {
        return Err("Select the legacy MyTunnel store.sqlite file".into());
    }
    let mut wal = path.as_os_str().to_os_string();
    wal.push("-wal");
    let ensure_closed = || match fs::metadata(&wal) {
        Ok(metadata) if metadata.len() > 0 => Err(
            "Close the Swift app so pending database writes are checkpointed, then import again"
                .to_string(),
        ),
        Err(e) if e.kind() != std::io::ErrorKind::NotFound => Err(e.to_string()),
        _ => Ok(()),
    };
    ensure_closed()?;
    let before = fs::metadata(&path)
        .and_then(|m| m.modified())
        .map_err(|e| e.to_string())?;
    let uri = format!("file:{}?immutable=1&mode=ro", sqlite_uri_path(&path));
    let out = Command::new("/usr/bin/sqlite3")
        .args([
            "-init",
            "/dev/null",
            "-safe",
            "-readonly",
            "-batch",
            "-json",
            &uri,
            LEGACY_SQL,
        ])
        .output()
        .map_err(|e| format!("Read legacy store: {e}"))?;
    ensure_closed()?;
    if fs::metadata(&path)
        .and_then(|m| m.modified())
        .map_err(|e| e.to_string())?
        != before
    {
        return Err(
            "The legacy store changed during import. Close the Swift app and retry.".into(),
        );
    }
    if !out.status.success() {
        return Err("Unsupported or unreadable MyTunnel SwiftData store; original configuration was left intact".into());
    }
    if out.stdout.is_empty() {
        return Ok(Vec::new());
    }
    let rows: Vec<LegacyRow> = serde_json::from_slice(&out.stdout)
        .map_err(|e| format!("Cannot decode legacy tunnels: {e}"))?;
    let mut profiles = Vec::with_capacity(rows.len());
    for raw in rows {
        let name = raw.name.clone();
        let p = legacy_profile(raw).map_err(|e| format!("Cannot import {name}: {e}"))?;
        p.validate()
            .map_err(|e| format!("Cannot import {name}: {e}"))?;
        profiles.push(p);
    }
    Ok(profiles)
}

fn sqlite_uri_path(path: &Path) -> String {
    let mut result = String::new();
    for &byte in path.as_os_str().as_bytes() {
        if byte.is_ascii_alphanumeric() || b"/._-~".contains(&byte) {
            result.push(char::from(byte));
        } else {
            result.push_str(&format!("%{byte:02X}"));
        }
    }
    result
}

fn legacy_profile(raw: LegacyRow) -> Result<Profile, String> {
    if raw.id.len() != 32 || !raw.id.bytes().all(|b| b.is_ascii_hexdigit()) {
        return Err("Unsupported legacy UUID".into());
    }
    let host = raw.host.ok_or("The saved tunnel has no SSH host")?;
    let user = raw.user.ok_or("Missing SSH user")?;
    let port = raw.port.ok_or("Missing SSH port")?;
    if raw.interactive != 0 {
        return Err(
            "Configure keyboard-interactive authentication separately before importing".into(),
        );
    }
    let credential = if raw.password != 0 {
        Some(format!("ssh:{user}@{host}:{port}"))
    } else if raw.passphrase == Some(1) {
        Some(format!(
            "passphrase:{host}@{}",
            raw.reference
                .filter(|s| !s.is_empty())
                .ok_or("Missing Keychain account reference")?
        ))
    } else {
        None
    };
    let identity = if raw.passphrase.is_some() {
        decode_file_url(
            &raw.identity
                .ok_or("Public-key profile has no identity file")?,
        )?
    } else {
        String::new()
    };
    let strict_host_key = match raw.policy.as_deref() {
        Some("strict") | Some("ask") => true,
        Some("acceptNew") => false,
        _ => return Err("Unknown host key policy".into()),
    };
    let bindings: Vec<LegacyBinding> = decode_blob(&raw.bindings)?;
    let forwards = bindings
        .into_iter()
        .map(|b| Forward {
            kind: raw.kind,
            bind: b.bind,
            port: b.port,
            target: b.target,
            target_port: b.target_port,
        })
        .collect();
    let order: Vec<String> = decode_blob(&raw.jump_order)?;
    let mut jumps: Vec<LegacyJump> = serde_json::from_str(&raw.jumps).map_err(|e| e.to_string())?;
    let mut chain = Vec::new();
    for uuid in order {
        let id = uuid.replace('-', "");
        if let Some(index) = jumps.iter().position(|j| j.id.eq_ignore_ascii_case(&id)) {
            chain.push(jumps.remove(index));
        }
    }
    chain.extend(jumps);
    let jump = chain
        .into_iter()
        .map(|j| {
            if !j.agent {
                return Err(
                    "Per-hop credentials require an SSH config Host with its own IdentityFile"
                        .to_string(),
                );
            }
            let host = if j.host.contains(':') && !j.host.starts_with('[') {
                format!("[{}]", j.host)
            } else {
                j.host
            };
            let who = if j.user.is_empty() {
                String::new()
            } else {
                format!("{}@", j.user)
            };
            Ok(format!("{who}{host}:{}", j.port))
        })
        .collect::<Result<Vec<_>, _>>()?
        .join(",");
    Ok(Profile {
        id: format!("legacy-{}", raw.id.to_ascii_lowercase()),
        name: raw.name,
        host,
        user,
        port: Some(port),
        identity,
        jump,
        forwards,
        auto_reconnect: raw.auto_reconnect != 0,
        auto_start: raw.auto_start != 0,
        tags: serde_json::from_str(&raw.tags).map_err(|e| e.to_string())?,
        credential,
        config_file: None,
        max_retries: raw.max_retries,
        strict_host_key,
    })
}

fn decode_file_url(value: &str) -> Result<String, String> {
    let path = value
        .strip_prefix("file://localhost")
        .or_else(|| value.strip_prefix("file://"))
        .unwrap_or(value);
    if !path.starts_with('/') {
        return Err("Invalid legacy identity file URL".into());
    }
    if !value.starts_with("file://") {
        return Ok(path.to_string());
    }
    let bytes = path.as_bytes();
    let mut i = 0;
    let mut decoded = Vec::new();
    while i < bytes.len() {
        if bytes[i] == b'%' {
            let pair = path
                .get(i + 1..i + 3)
                .ok_or("Invalid escaped identity file path")?;
            decoded.push(
                u8::from_str_radix(pair, 16).map_err(|_| "Invalid escaped identity file path")?,
            );
            i += 3;
        } else {
            decoded.push(bytes[i]);
            i += 1;
        }
    }
    String::from_utf8(decoded).map_err(|e| e.to_string())
}

fn decode_blob<T: serde::de::DeserializeOwned>(hex: &str) -> Result<T, String> {
    if !hex.is_ascii() || !hex.len().is_multiple_of(2) {
        return Err("Invalid SwiftData blob".into());
    }
    let data = (0..hex.len())
        .step_by(2)
        .map(|i| u8::from_str_radix(&hex[i..i + 2], 16))
        .collect::<Result<Vec<_>, _>>()
        .map_err(|e| e.to_string())?;
    // SwiftData externalStorage uses a one-byte tag even for inline JSON.
    let json = data.strip_prefix(&[1]).unwrap_or(&data);
    serde_json::from_slice(json)
        .map_err(|_| "Unsupported external or invalid SwiftData payload".into())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::model::{fresh_id, merge_import};

    #[test]
    fn ssh_preview_preserves_source_and_never_runs_match_exec() {
        let dir = std::env::temp_dir().join(format!("mytunnel-ssh-{}", fresh_id()));
        fs::create_dir(&dir).unwrap();
        let root = dir.join("config");
        let included = dir.join("extra.conf");
        let marker = dir.join("unexpected");
        fs::write(
            &included,
            "Host secondary\n  DynamicForward 127.0.0.1:1080\n",
        )
        .unwrap();
        fs::write(&root,format!("Include \"{}\"\nHost db DB *.internal !blocked\n  ProxyJump secondary\n  LocalForward 127.0.0.1:3307 db.internal:3306\nMatch exec \"touch {}\"\n",included.display(),marker.display())).unwrap();
        let rows = import_ssh_config(&root).unwrap();
        assert_eq!(
            rows.iter().map(|r| &*r.host).collect::<Vec<_>>(),
            vec!["secondary", "db"]
        );
        assert!(
            rows.iter()
                .all(|r| r.forwards.is_empty() && r.config_file.is_some() && r.validate().is_ok())
        );
        let mut merged = rows.clone();
        assert_eq!(
            merge_import(&mut merged, import_ssh_config(&root).unwrap()),
            0
        );
        assert!(!marker.exists());
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn legacy_swiftdata_inline_encoding_and_wal_protection() {
        let dir = std::env::temp_dir().join(format!("mytunnel-legacy-{}", fresh_id()));
        fs::create_dir(&dir).unwrap();
        let path = dir.join("legacy ? database.sqlite");
        // Layout and inline data tag obtained from a SwiftData ModelContainer
        // using the actual MyTunnel model definitions, including join-table directions.
        let sql = r#"
        CREATE TABLE ZTUNNEL (Z_PK INTEGER, ZID BLOB, ZNAME TEXT, ZKINDRAW TEXT, ZHOST INTEGER, ZBINDINGSDATA BLOB, ZJUMPCHAINORDERDATA BLOB, ZAUTOSTART INTEGER, ZAUTORECONNECT INTEGER, ZMAXRETRIES INTEGER);
        CREATE TABLE ZHOSTALIAS (Z_PK INTEGER, ZID BLOB, ZHOSTNAME TEXT, ZUSER TEXT, ZPORT INTEGER, ZIDENTITYFILE TEXT, ZPASSWORD TEXT, ZPASSPHRASEINKEYCHAIN INTEGER, ZKEYBOARDINTERACTIVE TEXT, ZKEYCHAINREF TEXT, ZSTRICTHOSTKEYCHECKING TEXT, ZAGENT TEXT);
        CREATE TABLE Z_1TUNNELSUSINGASJUMP (Z_1JUMPCHAIN INTEGER,Z_3TUNNELSUSINGASJUMP INTEGER);
        CREATE TABLE Z_2TUNNELS (Z_2TAGS INTEGER,Z_3TUNNELS INTEGER);
        CREATE TABLE ZTAG (Z_PK INTEGER,ZNAME TEXT);
        INSERT INTO ZHOSTALIAS VALUES(1,zeroblob(16),'db.internal','dbuser',2222,'file:///tmp/test%20identity',NULL,1,NULL,'sample','ask',NULL);
        INSERT INTO ZHOSTALIAS VALUES(2,x'11223344556677889900AABBCCDDEEFF','bastion','relay',22,NULL,NULL,NULL,NULL,NULL,'ask','agent');
        INSERT INTO ZHOSTALIAS VALUES(3,randomblob(16),'second.example','user',22,NULL,'password',NULL,NULL,NULL,'strict',NULL);
        INSERT INTO ZTUNNEL VALUES(16,zeroblob(16),'Database','local',1,x'01'||'[{"listenHost":"127.0.0.1","listenPort":3307,"targetHost":"localhost","targetPort":3306}]',x'01'||'["11223344-5566-7788-9900-AABBCCDDEEFF"]',0,1,4);
        INSERT INTO ZTUNNEL VALUES(17,randomblob(16),'Server','dynamic',3,x'01'||'[{"listenHost":"127.0.0.1","listenPort":1080,"targetHost":"","targetPort":0}]',x'01'||'[]',0,1,0);
        INSERT INTO ZTAG VALUES(5,'work');
        INSERT INTO Z_2TUNNELS VALUES(5,16);
        INSERT INTO Z_1TUNNELSUSINGASJUMP VALUES(2,16);
        "#;
        let write = Command::new("/usr/bin/sqlite3")
            .arg(&path)
            .arg(sql)
            .output()
            .unwrap();
        assert!(write.status.success());
        let before = fs::read(&path).unwrap();
        let rows = import_legacy(&path).unwrap();
        assert_eq!(rows[0].jump, "relay@bastion:22");
        assert_eq!(rows[0].tags, ["work"]);
        assert_eq!(rows[0].identity, "/tmp/test identity");
        assert_eq!(
            rows[0].credential.as_deref(),
            Some("passphrase:db.internal@sample")
        );
        assert_eq!(rows[0].max_retries, 4);
        assert_eq!(rows[0].forwards[0].target_port, 3306);
        assert_eq!(
            rows[1].credential.as_deref(),
            Some("ssh:user@second.example:22")
        );
        assert_eq!(rows, import_legacy(&path).unwrap());
        assert_eq!(fs::read(&path).unwrap(), before);
        assert_eq!(fs::read_dir(&dir).unwrap().count(), 1);
        let mut wal = path.as_os_str().to_owned();
        wal.push("-wal");
        fs::write(wal, [1u8]).unwrap();
        assert!(import_legacy(&path).unwrap_err().contains("checkpointed"));
        fs::remove_dir_all(dir).unwrap();
    }
}
