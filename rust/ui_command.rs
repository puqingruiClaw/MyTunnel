use super::*;
use crate::i18n::{error_text, lang, tr};
use std::cell::Cell;

pub(super) struct CommandWindow {
    pub(super) window: Object<NSWindow>,
    profile: Object<NSTextField>,
    source: Object<NSTextField>,
    command: Object<NSTextView>,
    hint: Object<NSTextField>,
    copy: Object<NSButton>,
    copied: Cell<Option<bool>>,
    log: Object<NSButton>,
}

impl CommandWindow {
    pub(super) fn new(delegate: &Delegate) -> Self {
        let mtm = delegate.mtm();
        let window = make_window(mtm, "", 660., 348.);
        let content = window.contentView().expect("window content view");
        let profile = label(&content, "", rect(20., 297., 620., 31.), 21., true);
        profile.setMaximumNumberOfLines(1);
        let source = label(&content, "", rect(21., 268., 617., 24.), 13., false);
        muted(&source);

        let scroll =
            NSScrollView::initWithFrame(NSScrollView::alloc(mtm), rect(20., 110., 620., 152.));
        scroll.setBorderType(NSBorderType::BezelBorder);
        scroll.setHasVerticalScroller(true);
        scroll.setAutohidesScrollers(true);
        let command = NSTextView::initWithFrame(NSTextView::alloc(mtm), rect(0., 0., 600., 150.));
        command.setEditable(false);
        command.setSelectable(true);
        command.setFont(Some(&NSFont::monospacedSystemFontOfSize_weight(13., 0.)));
        command.setTextContainerInset(NSSize::new(7., 7.));
        command.setVerticallyResizable(true);
        scroll.setDocumentView(Some(&command));
        add(&content, &scroll);

        let hint = label(&content, "", rect(21., 57., 617., 43.), 12., false);
        muted(&hint);
        let log = action(
            &content,
            delegate,
            "",
            sel!(showProfileLog:),
            rect(14., 16., 111., 33.),
        );
        let copy = action(
            &content,
            delegate,
            "",
            sel!(copyCommand:),
            rect(500., 16., 145., 33.),
        );
        copy.setBezelColor(Some(&NSColor::controlAccentColor()));
        let panel = Self {
            window,
            profile,
            source,
            command,
            hint,
            copy,
            copied: Cell::new(None),
            log,
        };
        panel.relocalize();
        panel
    }

    pub(super) fn relocalize(&self) {
        self.window.setTitle(&string(tr("SSH 命令", "SSH Command")));
        self.hint.setStringValue(&string(tr("在终端运行前，请先断开占用相同端口的隧道。如需密码或私钥口令，按终端提示输入。",
            "Disconnect any tunnel using the same ports before running this command. Enter a password or passphrase in Terminal if prompted.")));
        self.log.setTitle(&string(tr("会话记录…", "Session Log…")));
        self.update_copy_title();
    }

    pub(super) fn render(&self, state: &Workspace) {
        let selected = state.selected.and_then(|i| state.profiles.get(i));
        let (name, source, result) = if let Some(p) = selected {
            let title = &p.name;
            let source = match state.manager.active_profile(&p.id) {
                Some(active) if active != p => tr(
                    "当前连接使用启动时的配置。已保存的更改将在重新连接后生效。",
                    "This connection uses its original settings. Saved changes take effect on reconnect.",
                ),
                Some(_) => tr("来自本次连接的启动配置", "From the active connection"),
                None => tr("来自已保存的隧道配置", "From the saved tunnel settings"),
            };
            (title.as_str(), source, state.manager.terminal_command(p))
        } else {
            (
                tr("未选择隧道", "No tunnel selected"),
                "",
                Err(tr(
                    "请先在主窗口选择一条隧道。",
                    "Select a tunnel in the main window.",
                )
                .into()),
            )
        };
        self.profile.setStringValue(&string(name));
        self.source.setStringValue(&string(source));
        self.log.setEnabled(selected.is_some());
        self.copy.setEnabled(result.is_ok());
        let display = result.unwrap_or_else(|reason| error_text(&reason, lang()));
        if self.command.string().to_string() != display {
            self.command.setString(&string(&display));
            self.command
                .scrollRangeToVisible(objc2_foundation::NSRange::new(0, 0));
            self.reset_copy_title();
        }
    }

    pub(super) fn reset_copy_title(&self) {
        self.copied.set(None);
        self.update_copy_title();
    }

    fn update_copy_title(&self) {
        let title = match self.copied.get() {
            None => tr("复制命令", "Copy Command"),
            Some(true) => tr("已复制", "Copied"),
            Some(false) => tr("复制失败，重试", "Copy Failed · Retry"),
        };
        self.copy.setTitle(&string(title));
    }

    pub(super) fn copy_to(&self, pasteboard: &NSPasteboard) {
        if self.copy.isEnabled() {
            pasteboard.clearContents();
            let copied = pasteboard
                .setString_forType(&self.command.string(), unsafe { NSPasteboardTypeString });
            self.copied.set(Some(copied));
            self.update_copy_title();
        }
    }
}
