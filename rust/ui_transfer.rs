use super::*;
use objc2_foundation::NSArray;
use std::collections::BTreeSet;
use std::path::Path;

pub(super) enum ImportSource {
    Export,
    Ssh,
    Legacy,
}

pub(super) fn sidebar_button(
    parent: &NSView,
    d: &Delegate,
    selector: Sel,
    symbol: &str,
    x: f64,
) -> Object<NSButton> {
    let button = action(parent, d, "", selector, rect(x, 445., 35., 30.));
    let image = NSImage::imageWithSystemSymbolName_accessibilityDescription(&string(symbol), None);
    button.setImage(image.as_deref());
    button.setImagePosition(NSCellImagePosition::ImageOnly);
    button
}

fn json_file(panel: &NSSavePanel) {
    #[allow(deprecated)]
    panel.setAllowedFileTypes(Some(&NSArray::from_retained_slice(&[string("json")])));
}

impl Delegate {
    pub(super) fn export(&self, selected_only: bool) {
        let profiles = {
            let state = self.ivars().workspace.borrow();
            if selected_only {
                state
                    .selected
                    .and_then(|i| state.profiles.get(i))
                    .cloned()
                    .into_iter()
                    .collect()
            } else {
                state.profiles.clone()
            }
        };
        if profiles.is_empty() {
            return;
        }
        let panel = NSSavePanel::savePanel(self.mtm());
        json_file(&panel);
        panel.setTitle(Some(&string(if selected_only {
            tr("导出所选隧道", "Export Selected Tunnel")
        } else {
            tr("导出全部隧道", "Export All Tunnels")
        })));
        let filename = if selected_only {
            format!("{}.json", profiles[0].name.replace(['/', ':'], "-"))
        } else {
            "MyTunnel.json".into()
        };
        panel.setNameFieldStringValue(&string(&filename));
        panel.setMessage(Some(&string(tr(
            "导出隧道设置。密码、私钥口令和私钥文件保留在本机。",
            "Exports tunnel settings. Passwords, passphrases, and private key files stay on this Mac.",
        ))));
        if panel.runModal() == 1
            && let Some(path) = panel.URL().and_then(|u| u.to_file_path())
        {
            let result = self
                .ivars()
                .workspace
                .borrow()
                .store
                .export_tunnels(&path, &profiles);
            self.notice(match result {
                Ok(()) => Notice::Exported(profiles.len()),
                Err(error) => Notice::Error(error),
            });
        }
    }

    pub(super) fn import(&self, source: ImportSource) {
        let panel = NSOpenPanel::openPanel(self.mtm());
        let title = match source {
            ImportSource::Export => {
                json_file(&panel);
                panel.setMessage(Some(&string(tr(
                    "已有隧道会跳过。使用钥匙串凭据的隧道，导入后请在「高级」中重新输入密码或口令。",
                    "Existing tunnels are skipped. For tunnels using Keychain, enter the password or passphrase again in Advanced.",
                ))));
                tr("导入隧道", "Import Tunnels")
            }
            ImportSource::Ssh => tr(
                "选择可信的 OpenSSH 配置文件",
                "Choose a trusted OpenSSH configuration file",
            ),
            ImportSource::Legacy => tr(
                "选择旧版 MyTunnel 的 store.sqlite",
                "Choose the legacy MyTunnel store.sqlite",
            ),
        };
        panel.setTitle(Some(&string(title)));
        panel.setCanChooseDirectories(false);
        panel.setPrompt(Some(&string(tr("导入", "Import"))));
        panel.setAllowsMultipleSelection(false);
        panel.setShowsHiddenFiles(true);
        if panel.runModal() == 1
            && let Some(path) = panel.URL().and_then(|u| u.to_file_path())
        {
            self.import_path(source, &path);
        }
    }

    fn import_path(&self, source: ImportSource, path: &Path) {
        let imported = match source {
            ImportSource::Export => model::read_tunnel_export(path),
            ImportSource::Ssh => model::import_ssh_config(path),
            ImportSource::Legacy => model::import_legacy(path),
        };
        let mut imported = match imported {
            Ok(profiles) if profiles.is_empty() => {
                self.notice(Notice::Message(
                    "未找到可导入的隧道或主机别名",
                    "No tunnels or host aliases to import.",
                ));
                return;
            }
            Ok(profiles) => profiles,
            Err(error) => {
                self.notice(Notice::Error(error));
                return;
            }
        };
        {
            let state = self.ivars().workspace.borrow();
            let existing: std::collections::HashSet<_> =
                state.profiles.iter().map(|p| &p.id).collect();
            imported.retain(|p| !existing.contains(&p.id));
        }
        if imported.is_empty() {
            self.notice(Notice::Message(
                "这些配置已经导入",
                "These profiles have already been imported.",
            ));
            return;
        }
        if !confirm_import(self.mtm(), source, &imported) {
            return;
        }
        let mut state = self.ivars().workspace.borrow_mut();
        let mut profiles = state.profiles.clone();
        let first = profiles.len();
        let added = model::merge_import(&mut profiles, imported);
        if added == 0 {
            drop(state);
            self.notice(Notice::Message(
                "这些配置已经导入",
                "These profiles have already been imported.",
            ));
            return;
        }
        if let Err(error) = state.store.save(&profiles) {
            drop(state);
            self.notice(Notice::Error(error));
            return;
        }
        state.selected = Some(first);
        state.profiles = profiles;
        state.notice = Notice::Imported(added);
        drop(state);
        self.reveal_selection();
    }
}

fn confirm_import(mtm: MainThreadMarker, source: ImportSource, profiles: &[Profile]) -> bool {
    let title = match (lang(), profiles.len()) {
        (Lang::Zh, n) => format!("导入 {n} 条隧道？"),
        (Lang::En, 1) => "Import 1 tunnel?".into(),
        (Lang::En, n) => format!("Import {n} tunnels?"),
    };
    let note = match source {
        ImportSource::Legacy => tr(
            "旧版数据库将保留在原位置。",
            "The original database will remain in place.",
        ),
        ImportSource::Ssh => tr(
            "连接时 OpenSSH 将读取此文件，其中可能包含在本机执行的命令。仅导入可信配置。",
            "OpenSSH reads this file when connecting. It can run commands on your Mac. Import only configurations you trust.",
        ),
        ImportSource::Export => {
            let paths: BTreeSet<_> = profiles
                .iter()
                .filter_map(|p| p.config_file.as_deref())
                .collect();
            let startup = profiles.iter().filter(|p| p.auto_start).count();
            if paths.is_empty() && startup == 0 {
                return true;
            }
            let mut notes = Vec::new();
            if startup > 0 {
                notes.push(match lang() {
                    Lang::Zh => format!("{startup} 条隧道将在下次启动 MyTunnel 时自动连接。"),
                    Lang::En => {
                        format!("Tunnels set to connect on the next app launch: {startup}.")
                    }
                });
            }
            if !paths.is_empty() {
                notes.push(tr(
                    "连接时 OpenSSH 会读取以下文件，可能执行其中的本机命令。请确认你信任这些文件。",
                    "OpenSSH will read the files below when connecting and may run local commands from them. Confirm that you trust these files.",
                ).into());
            }
            let alert = NSAlert::new(mtm);
            alert.setMessageText(&string(&title));
            alert.setInformativeText(&string(&notes.join("\n\n")));
            if !paths.is_empty() {
                let scroll =
                    NSScrollView::initWithFrame(NSScrollView::alloc(mtm), rect(0., 0., 360., 84.));
                scroll.setHasVerticalScroller(true);
                let list =
                    NSTextView::initWithFrame(NSTextView::alloc(mtm), rect(0., 0., 345., 84.));
                list.setEditable(false);
                list.setVerticallyResizable(true);
                list.setString(&string(&paths.into_iter().collect::<Vec<_>>().join("\n")));
                scroll.setDocumentView(Some(&list));
                alert.setAccessoryView(Some(&scroll));
            }
            alert.addButtonWithTitle(&string(tr("导入", "Import")));
            alert.addButtonWithTitle(&string(tr("取消", "Cancel")));
            return alert.runModal() == 1000;
        }
    };
    let names = profiles
        .iter()
        .take(6)
        .map(|p| p.name.as_str())
        .collect::<Vec<_>>()
        .join(tr("、", ", "));
    confirm(
        mtm,
        &title,
        &format!("{names}\n\n{note}"),
        tr("导入", "Import"),
    )
}
