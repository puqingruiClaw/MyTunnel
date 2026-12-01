use super::*;

pub(super) struct CommandWindow {
    pub(super) window: Object<NSWindow>,
    profile: Object<NSTextField>,
    source: Object<NSTextField>,
    command: Object<NSTextView>,
    copy: Object<NSButton>,
    log: Object<NSButton>,
}

impl CommandWindow {
    pub(super) fn new(delegate: &Delegate) -> Self {
        let mtm = delegate.mtm();
        let window = make_window(mtm, "SSH 命令", 660., 348.);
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

        muted(&label(
            &content,
            "在终端运行前，请先断开占用相同端口的隧道。如需密码或私钥口令，按终端提示输入。",
            rect(21., 57., 617., 43.),
            12.,
            false,
        ));
        let log = action(
            &content,
            delegate,
            "会话记录…",
            sel!(showProfileLog:),
            rect(14., 16., 111., 33.),
        );
        let copy = action(
            &content,
            delegate,
            "复制命令",
            sel!(copyCommand:),
            rect(532., 16., 113., 33.),
        );
        copy.setBezelColor(Some(&NSColor::controlAccentColor()));
        Self {
            window,
            profile,
            source,
            command,
            copy,
            log,
        }
    }

    pub(super) fn render(&self, state: &Workspace) {
        let selected = state.selected.and_then(|i| state.profiles.get(i));
        let (name, source, result) = if let Some(p) = selected {
            let title = &p.name;
            let source = match state.manager.active_profile(&p.id) {
                Some(active) if active != p => {
                    "当前连接使用启动时的配置。已保存的更改将在重新连接后生效。"
                }
                Some(_) => "来自本次连接的启动配置",
                None => "来自已保存的隧道配置",
            };
            (title.as_str(), source, state.manager.terminal_command(p))
        } else {
            ("未选择隧道", "", Err("请先在主窗口选择一条隧道。".into()))
        };
        self.profile.setStringValue(&string(name));
        self.source.setStringValue(&string(source));
        self.log.setEnabled(selected.is_some());
        self.copy.setEnabled(result.is_ok());
        let display = result.unwrap_or_else(|reason| reason);
        if self.command.string().to_string() != display {
            self.command.setString(&string(&display));
            self.command
                .scrollRangeToVisible(objc2_foundation::NSRange::new(0, 0));
            self.reset_copy_title();
        }
    }

    pub(super) fn reset_copy_title(&self) {
        self.copy.setTitle(&string("复制命令"));
    }

    pub(super) fn copy_to(&self, pasteboard: &NSPasteboard) {
        if self.copy.isEnabled() {
            pasteboard.clearContents();
            let copied = pasteboard
                .setString_forType(&self.command.string(), unsafe { NSPasteboardTypeString });
            self.copy.setTitle(&string(if copied {
                "已复制"
            } else {
                "复制失败，重试"
            }));
        }
    }
}
