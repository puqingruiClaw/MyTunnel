use super::{Profile, Store, validate_profiles, write_private_atomic};
use serde::{Deserialize, Serialize};
use std::fs::{self, OpenOptions};
use std::io::{self, BufReader};
use std::os::unix::fs::{MetadataExt, OpenOptionsExt};
use std::path::Path;

const FORMAT: &str = "MyTunnel";
const VERSION: u32 = 1;

#[derive(Deserialize, Serialize)]
struct TunnelExport {
    format: String,
    version: u32,
    tunnels: Vec<Profile>,
}

impl Store {
    pub fn export_tunnels(&self, path: &Path, profiles: &[Profile]) -> Result<(), String> {
        validate_profiles(profiles)?;
        if self
            .is_store_file(path)
            .map_err(|e| format!("Export tunnels: {e}"))?
        {
            return Err("Choose a different file from MyTunnel's active configuration".into());
        }
        let mut tunnels = profiles.to_vec();
        for tunnel in &mut tunnels {
            tunnel.credential = None;
        }
        let document = TunnelExport {
            format: FORMAT.into(),
            version: VERSION,
            tunnels,
        };
        let data = serde_json::to_vec_pretty(&document).map_err(|e| e.to_string())?;
        write_private_atomic(path, &data).map_err(|e| format!("Export tunnels: {e}"))
    }

    fn is_store_file(&self, path: &Path) -> io::Result<bool> {
        let reserved = ["profiles.json", "profiles.lock", "language"];
        let same_file =
            |a: &fs::Metadata, b: &fs::Metadata| a.dev() == b.dev() && a.ino() == b.ino();
        if let Ok(destination) = fs::metadata(path)
            && reserved
                .iter()
                .filter_map(|name| fs::metadata(self.dir.join(name)).ok())
                .any(|file| same_file(&file, &destination))
        {
            return Ok(true);
        }
        // Reserve the store's names even before its first save.
        if let Some(name) = path.file_name()
            && reserved
                .iter()
                .any(|reserved| name.eq_ignore_ascii_case(reserved))
        {
            let parent = path
                .parent()
                .filter(|p| !p.as_os_str().is_empty())
                .unwrap_or(Path::new("."));
            return Ok(same_file(&fs::metadata(parent)?, &fs::metadata(&self.dir)?));
        }
        Ok(false)
    }
}

pub fn read_tunnel_export(path: &Path) -> Result<Vec<Profile>, String> {
    let file = OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NONBLOCK)
        .open(path)
        .map_err(|e| format!("Read tunnel export: {e}"))?;
    if !file
        .metadata()
        .map_err(|e| format!("Read tunnel export: {e}"))?
        .is_file()
    {
        return Err("Choose a MyTunnel JSON export file".into());
    }
    let document: TunnelExport = serde_json::from_reader(BufReader::new(file))
        .map_err(|e| format!("Invalid tunnel export: {e}"))?;
    if document.format != FORMAT {
        return Err("Choose a MyTunnel JSON export file".into());
    }
    if document.version != VERSION {
        return Err(format!(
            "Unsupported tunnel export version {}",
            document.version
        ));
    }
    if document.tunnels.iter().any(|p| p.credential.is_some()) {
        return Err("A tunnel export cannot contain Keychain references".into());
    }
    validate_profiles(&document.tunnels)?;
    Ok(document.tunnels)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::model::{Forward, ForwardKind, fresh_id, merge_import};
    use std::os::unix::fs::{PermissionsExt, symlink};
    use std::path::PathBuf;

    fn workspace() -> (PathBuf, Store, PathBuf) {
        let dir = Path::new(".tmp").join(format!("tunnel-transfer-{}", fresh_id()));
        let mut store = Store::at(dir.join("store")).unwrap();
        store.load().unwrap();
        let export = dir.join("Tunnels.json");
        (dir, store, export)
    }

    fn sample_tunnel() -> Profile {
        Profile {
            name: "Development database".into(),
            host: "db.example".into(),
            user: "developer".into(),
            port: Some(2222),
            identity: "~/.ssh/work key".into(),
            jump: "relay,[::1]:2222".into(),
            tags: vec!["database".into()],
            auto_start: true,
            auto_reconnect: false,
            strict_host_key: false,
            max_retries: 4,
            forwards: vec![
                Forward::default(),
                Forward {
                    kind: ForwardKind::Remote,
                    bind: "::1".into(),
                    port: 0,
                    ..Forward::default()
                },
                Forward {
                    kind: ForwardKind::Dynamic,
                    port: 1080,
                    ..Forward::default()
                },
            ],
            credential: Some("private-account-reference".into()),
            ..Profile::default()
        }
    }

    #[test]
    fn exported_tunnels_round_trip_without_secrets_or_changes_to_existing_records() {
        let (dir, mut store, export) = workspace();
        let manual = sample_tunnel();
        let ssh = Profile {
            id: "ssh-alias".into(),
            name: manual.name.clone(),
            host: "ssh-alias".into(),
            config_file: Some("/original/ssh config".into()),
            forwards: vec![],
            ..Profile::default()
        };
        let profiles = vec![manual.clone(), ssh.clone()];
        store.export_tunnels(&export, &profiles).unwrap();
        assert_eq!(
            fs::metadata(&export).unwrap().permissions().mode() & 0o777,
            0o600
        );
        let contents = fs::read_to_string(&export).unwrap();
        assert!(!contents.contains("credential"));
        assert!(!contents.contains("private-account-reference"));
        let mut portable = manual.clone();
        portable.credential = None;
        assert_eq!(
            read_tunnel_export(&export).unwrap(),
            [portable, ssh.clone()]
        );

        // A later import preserves local edits and keys even when an exported ID matches.
        let edited = Profile {
            name: "Edited locally".into(),
            ..manual
        };
        let mut merged = vec![edited.clone()];
        assert_eq!(
            merge_import(&mut merged, read_tunnel_export(&export).unwrap()),
            1
        );
        store.save(&merged).unwrap();
        assert_eq!(store.load().unwrap(), [edited, ssh]);
        assert_eq!(
            merge_import(&mut merged, read_tunnel_export(&export).unwrap()),
            0
        );
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn invalid_export_documents_reject_the_whole_batch() {
        let (dir, store, export) = workspace();
        let mut profile = sample_tunnel();
        profile.credential = None;
        store.export_tunnels(&export, &[profile]).unwrap();
        let document: serde_json::Value =
            serde_json::from_slice(&fs::read(&export).unwrap()).unwrap();
        let mut invalid = document.clone();
        invalid["version"] = 99.into();
        fs::write(&export, invalid.to_string()).unwrap();
        assert_eq!(
            read_tunnel_export(&export).unwrap_err(),
            "Unsupported tunnel export version 99"
        );
        invalid = document.clone();
        invalid["format"] = "other".into();
        fs::write(&export, invalid.to_string()).unwrap();
        assert!(read_tunnel_export(&export).is_err());
        for (field, value, expected) in [
            (
                "id",
                document["tunnels"][0]["id"].clone(),
                "Duplicate profile ID",
            ),
            ("host", "-invalid".into(), "Enter a hostname"),
            (
                "credential",
                "local-keychain-ref".into(),
                "cannot contain Keychain",
            ),
        ] {
            let mut second = document["tunnels"][0].clone();
            second["id"] = "second-tunnel".into();
            second[field] = value;
            let mut invalid = document.clone();
            invalid["tunnels"].as_array_mut().unwrap().push(second);
            fs::write(&export, invalid.to_string()).unwrap();
            assert!(read_tunnel_export(&export).unwrap_err().contains(expected));
        }
        fs::write(&export, b"{").unwrap();
        assert!(read_tunnel_export(&export).is_err());
        assert!(read_tunnel_export(&dir).is_err());
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn export_failures_preserve_files_and_the_live_configuration() {
        let (dir, mut store, export) = workspace();
        let profile = sample_tunnel();
        store.save(std::slice::from_ref(&profile)).unwrap();
        let alias = dir.join("alias");
        symlink(fs::canonicalize(&store.dir).unwrap(), &alias).unwrap();
        for name in [
            "profiles.json",
            "Profiles.JSON",
            "profiles.lock",
            "language",
        ] {
            assert!(store.export_tunnels(&alias.join(name), &[]).is_err());
        }
        assert_eq!(store.load().unwrap(), std::slice::from_ref(&profile));
        fs::write(&export, b"existing contents").unwrap();
        let bad = Profile {
            host: "".into(),
            ..profile
        };
        assert!(store.export_tunnels(&export, &[bad]).is_err());
        assert_eq!(fs::read(&export).unwrap(), b"existing contents");
        assert!(store.export_tunnels(&store.dir, &[]).is_err());
        assert_eq!(fs::read_dir(&dir).unwrap().count(), 3);
        // The active store may itself point to a file in another directory.
        let active = store.dir.join("profiles.json");
        let redirected = dir.join("custom-profile-location.json");
        fs::rename(&active, &redirected).unwrap();
        symlink(fs::canonicalize(&redirected).unwrap(), &active).unwrap();
        assert!(store.export_tunnels(&redirected, &[]).is_err());
        fs::remove_dir_all(dir).unwrap();
    }
}
