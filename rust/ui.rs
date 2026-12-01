use std::cell::{OnceCell, RefCell};
use std::path::PathBuf;

use objc2::rc::Retained;
use objc2::runtime::{AnyObject, ProtocolObject, Sel};
use objc2::{DefinedClass, MainThreadOnly, define_class, msg_send, sel};
use objc2_app_kit::*;
use objc2_foundation::{
    MainThreadMarker, NSNotification, NSObject, NSObjectProtocol, NSPoint, NSRect, NSSize,
    NSString, NSTimer,
};

use crate::activity::Activity;
use crate::i18n::{self, Lang, lang, tr};
use crate::model::{self, Forward, ForwardKind, Profile, Store};
use crate::runtime::Manager;

#[path = "ui_editor.rs"]
mod editor;
use editor::Editor;
#[path = "ui_activity.rs"]
mod activity_window;
use activity_window::LogWindow;
#[path = "ui_command.rs"]
mod command_window;
use command_window::CommandWindow;

type Object<T> = Retained<T>;

fn string(s: &str) -> Object<NSString> {
    NSString::from_str(s)
}

fn rect(x: f64, y: f64, w: f64, h: f64) -> NSRect {
    NSRect::new(NSPoint::new(x, y), NSSize::new(w, h))
}

fn add(parent: &NSView, child: &NSView) {
    parent.addSubview(child);
}

fn label(
    parent: &NSView,
    value: &str,
    frame: NSRect,
    size: f64,
    bold: bool,
) -> Object<NSTextField> {
    let field = NSTextField::wrappingLabelWithString(&string(value), parent.mtm());
    field.setFrame(frame);
    field.setFont(Some(&NSFont::systemFontOfSize_weight(
        size,
        if bold { 0.3 } else { 0.0 },
    )));
    add(parent, &field);
    field
}

fn muted(field: &NSTextField) {
    field.setTextColor(Some(&NSColor::secondaryLabelColor()));
}

fn action(
    parent: &NSView,
    target: &Delegate,
    title: &str,
    selector: Sel,
    frame: NSRect,
) -> Object<NSButton> {
    // The selector is an action implemented by Delegate and accepts a single sender.
    let button = unsafe {
        NSButton::buttonWithTitle_target_action(
            &string(title),
            Some(target),
            Some(selector),
            parent.mtm(),
        )
    };
    button.setFrame(frame);
    add(parent, &button);
    button
}

fn make_window(mtm: MainThreadMarker, title: &str, w: f64, h: f64) -> Object<NSWindow> {
    // Retained Rust owners manage the window lifetime, including after its close button is used.
    let window = unsafe {
        NSWindow::initWithContentRect_styleMask_backing_defer(
            NSWindow::alloc(mtm),
            rect(0., 0., w, h),
            NSWindowStyleMask::Titled
                | NSWindowStyleMask::Closable
                | NSWindowStyleMask::Miniaturizable,
            NSBackingStoreType::Buffered,
            false,
        )
    };
    unsafe { window.setReleasedWhenClosed(false) };
    window.setTitle(&string(title));
    window.center();
    window
}

fn menu_item(
    menu: &NSMenu,
    title: &str,
    target: Option<&AnyObject>,
    action: Sel,
    key: &str,
) -> Object<NSMenuItem> {
    let item = unsafe {
        menu.addItemWithTitle_action_keyEquivalent(&string(title), Some(action), &string(key))
    };
    if target.is_some() {
        unsafe { item.setTarget(target) };
    }
    item
}

fn group_menu(bar: &NSMenu, mtm: MainThreadMarker, title: &str) -> Object<NSMenu> {
    let item = NSMenuItem::new(mtm);
    let menu = NSMenu::initWithTitle(NSMenu::alloc(mtm), &string(title));
    item.setTitle(&string(title));
    item.setSubmenu(Some(&menu));
    bar.addItem(&item);
    menu
}

fn search(
    parent: &NSView,
    delegate: &Delegate,
    placeholder: &str,
    selector: Sel,
    frame: NSRect,
) -> Object<NSSearchField> {
    let field = NSSearchField::initWithFrame(NSSearchField::alloc(delegate.mtm()), frame);
    field.setPlaceholderString(Some(&string(placeholder)));
    field.setSendsSearchStringImmediately(true);
    unsafe {
        field.setTarget(Some(delegate));
        field.setAction(Some(selector));
    }
    add(parent, &field);
    field
}

fn application_menu(delegate: &Delegate, app: &NSApplication) {
    let mtm = delegate.mtm();
    let bar = NSMenu::new(mtm);
    let app_menu = group_menu(&bar, mtm, "MyTunnel");
    menu_item(
        &app_menu,
        tr("显示主窗口", "Show Main Window"),
        Some(delegate),
        sel!(showMain:),
        "0",
    );
    language_menu(&app_menu, delegate);
    menu_item(
        &app_menu,
        tr("退出 MyTunnel", "Quit MyTunnel"),
        None,
        sel!(terminate:),
        "q",
    );
    let file = group_menu(&bar, mtm, tr("文件", "File"));
    menu_item(
        &file,
        tr("新建隧道…", "New Tunnel…"),
        Some(delegate),
        sel!(newProfile:),
        "n",
    );
    menu_item(
        &file,
        tr("导入 SSH 配置…", "Import SSH Config…"),
        Some(delegate),
        sel!(importSsh:),
        "o",
    );
    menu_item(
        &file,
        tr(
            "导入旧版 MyTunnel 配置…",
            "Import Legacy MyTunnel Profiles…",
        ),
        Some(delegate),
        sel!(importLegacy:),
        "",
    );
    menu_item(
        &file,
        tr("重新载入配置", "Reload Profiles"),
        Some(delegate),
        sel!(reload:),
        "r",
    );
    menu_item(
        &file,
        tr("关闭窗口", "Close Window"),
        None,
        sel!(performClose:),
        "w",
    );
    let edit = group_menu(&bar, mtm, tr("编辑", "Edit"));
    for (title, selector, key) in [
        (tr("撤销", "Undo"), sel!(undo:), "z"),
        (tr("剪切", "Cut"), sel!(cut:), "x"),
        (tr("复制", "Copy"), sel!(copy:), "c"),
        (tr("粘贴", "Paste"), sel!(paste:), "v"),
        (tr("全选", "Select All"), sel!(selectAll:), "a"),
    ] {
        menu_item(&edit, title, None, selector, key);
    }
    let window = group_menu(&bar, mtm, tr("窗口", "Window"));
    menu_item(
        &window,
        tr("隧道管理", "Tunnels"),
        Some(delegate),
        sel!(showMain:),
        "",
    );
    menu_item(
        &window,
        tr("会话记录…", "Session Log…"),
        Some(delegate),
        sel!(showLog:),
        "l",
    );
    let notifications = menu_item(
        &window,
        tr("连接状态通知", "Connection Notifications"),
        Some(delegate),
        sel!(toggleNotifications:),
        "",
    );
    notifications.setState(
        delegate
            .ivars()
            .workspace
            .borrow()
            .activity
            .notifications_enabled() as isize,
    );
    app.setMainMenu(Some(&bar));
}

fn language_menu(menu: &NSMenu, delegate: &Delegate) {
    let languages = group_menu(menu, delegate.mtm(), "语言 / Language");
    for (language, title) in [(Lang::Zh, "简体中文"), (Lang::En, "English")] {
        let item = menu_item(&languages, title, Some(delegate), sel!(switchLanguage:), "");
        item.setTag(language as isize);
        item.setState((language == lang()) as isize);
    }
}

define_class!(
    #[unsafe(super = NSView)]
    #[thread_kind = MainThreadOnly]
    struct ProfileRows;
    impl ProfileRows {
        #[unsafe(method(isFlipped))]
        fn flipped(&self) -> bool { true }
    }
);

struct Chrome {
    window: Object<NSWindow>,
    sidebar_title: Object<NSTextField>,
    new_tunnel: Object<NSButton>,
    import_ssh: Object<NSButton>,
    rows: Object<ProfileRows>,
    count: Object<NSTextField>,
    query: Object<NSSearchField>,
    title: Object<NSTextField>,
    endpoint: Object<NSTextField>,
    state: Object<NSTextField>,
    rules_title: Object<NSTextField>,
    rules: Object<NSTextView>,
    rules_scroll: Object<NSScrollView>,
    command: Object<NSButton>,
    log: Object<NSButton>,
    primary: Object<NSButton>,
    edit: Object<NSButton>,
    remove: Object<NSButton>,
    notice: Object<NSTextField>,
    status_item: Object<NSStatusItem>,
}

impl Chrome {
    fn new(d: &Delegate) -> Self {
        let mtm = d.mtm();
        let window = make_window(mtm, "MyTunnel", 830., 494.);
        let root = window.contentView().expect("window content view");
        let sidebar = NSVisualEffectView::initWithFrame(
            NSVisualEffectView::alloc(mtm),
            rect(0., 0., 252., 494.),
        );
        sidebar.setMaterial(NSVisualEffectMaterial::Sidebar);
        add(&root, &sidebar);
        let sidebar_title = label(&sidebar, "", rect(20., 445., 164., 31.), 24., true);
        let count = label(&sidebar, "", rect(21., 418., 207., 21.), 12., false);
        muted(&count);
        let query = search(
            &sidebar,
            d,
            "",
            sel!(filterProfiles:),
            rect(15., 383., 221., 25.),
        );
        let scroll =
            NSScrollView::initWithFrame(NSScrollView::alloc(mtm), rect(9., 61., 235., 315.));
        scroll.setDrawsBackground(false);
        scroll.setHasVerticalScroller(true);
        scroll.setAutohidesScrollers(true);
        let rows: Object<ProfileRows> =
            unsafe { msg_send![ProfileRows::alloc(mtm), initWithFrame: rect(0., 0., 220., 315.)] };
        scroll.setDocumentView(Some(&rows));
        add(&sidebar, &scroll);
        let new_tunnel = action(
            &sidebar,
            d,
            "",
            sel!(newProfile:),
            rect(12., 17., 112., 31.),
        );
        let import_ssh = action(
            &sidebar,
            d,
            "",
            sel!(importSsh:),
            rect(128., 17., 110., 31.),
        );

        let title = label(&root, "", rect(282., 432., 520., 43.), 28., true);
        title.setMaximumNumberOfLines(1);
        let endpoint = label(&root, "", rect(283., 397., 513., 28.), 14., false);
        muted(&endpoint);
        let state = label(&root, "", rect(283., 328., 514., 64.), 14., false);
        let primary = action(
            &root,
            d,
            tr("连接", "Connect"),
            sel!(primary:),
            rect(277., 283., 111., 34.),
        );
        primary.setBezelColor(Some(&NSColor::controlAccentColor()));
        let edit = action(&root, d, "", sel!(editProfile:), rect(391., 283., 89., 34.));
        let remove = action(
            &root,
            d,
            "",
            sel!(removeProfile:),
            rect(484., 283., 89., 34.),
        );
        let rules_title = label(&root, "", rect(283., 222., 259., 26.), 15., true);
        let command = action(
            &root,
            d,
            "",
            sel!(showCommand:),
            rect(549., 218., 138., 31.),
        );
        let log = action(
            &root,
            d,
            "",
            sel!(showProfileLog:),
            rect(690., 218., 111., 31.),
        );
        let rules_scroll =
            NSScrollView::initWithFrame(NSScrollView::alloc(mtm), rect(282., 70., 515., 143.));
        rules_scroll.setDrawsBackground(false);
        rules_scroll.setHasVerticalScroller(true);
        rules_scroll.setAutohidesScrollers(true);
        let rules = NSTextView::initWithFrame(NSTextView::alloc(mtm), rect(0., 0., 505., 141.));
        rules.setEditable(false);
        rules.setDrawsBackground(false);
        rules.setFont(Some(&NSFont::systemFontOfSize(14.)));
        rules.setTextColor(Some(&NSColor::labelColor()));
        rules.setVerticallyResizable(true);
        rules_scroll.setDocumentView(Some(&rules));
        add(&root, &rules_scroll);
        let notice = label(&root, "", rect(283., 12., 517., 49.), 12., false);
        muted(&notice);
        let status_item = NSStatusBar::systemStatusBar().statusItemWithLength(-1.);
        if let Some(button) = status_item.button(mtm) {
            if let Some(image) = NSImage::imageWithSystemSymbolName_accessibilityDescription(
                &string("arrow.left.arrow.right"),
                Some(&string("MyTunnel")),
            ) {
                image.setTemplate(true);
                button.setImage(Some(&image));
            } else {
                button.setTitle(&string("MyTunnel"));
            }
            button.setToolTip(Some(&string("MyTunnel")));
        }
        let chrome = Self {
            window,
            sidebar_title,
            new_tunnel,
            import_ssh,
            rows,
            count,
            query,
            title,
            endpoint,
            state,
            rules_title,
            rules,
            rules_scroll,
            command,
            log,
            primary,
            edit,
            remove,
            notice,
            status_item,
        };
        chrome.relocalize();
        chrome
    }

    fn relocalize(&self) {
        self.sidebar_title
            .setStringValue(&string(tr("隧道", "Tunnels")));
        self.query.setPlaceholderString(Some(&string(tr(
            "搜索名称、主机或标签",
            "Find by name, host or tag",
        ))));
        for (button, title) in [
            (&self.new_tunnel, tr("新建隧道…", "New Tunnel…")),
            (&self.import_ssh, tr("导入 SSH…", "Import SSH…")),
            (&self.edit, tr("编辑…", "Edit…")),
            (&self.remove, tr("移除…", "Remove…")),
            (&self.command, tr("SSH 命令…", "SSH Command…")),
            (&self.log, tr("会话记录…", "Session Log…")),
        ] {
            button.setTitle(&string(title));
        }
    }

    fn draw(&self, d: &Delegate, state: &Workspace, statuses: &[String]) {
        let active = statuses
            .iter()
            .filter(|s| s.starts_with("Connected"))
            .count();
        let total = statuses.len();
        let count = match lang() {
            Lang::Zh => format!("共 {total} 条 · 已连接 {active} 条"),
            Lang::En if total == 1 => format!("1 tunnel · {active} connected"),
            Lang::En => format!("{total} tunnels · {active} connected"),
        };
        self.count.setStringValue(&string(&count));
        for old in self.rows.subviews().iter() {
            old.removeFromSuperview();
        }
        let filter = self.query.stringValue().to_string().to_lowercase();
        let mut visible = 0;
        let menu = NSMenu::new(d.mtm());
        menu_item(
            &menu,
            tr("打开 MyTunnel", "Open MyTunnel"),
            Some(d),
            sel!(showMain:),
            "",
        );
        menu.addItem(&NSMenuItem::separatorItem(d.mtm()));
        for (index, (profile, status)) in state.profiles.iter().zip(statuses).enumerate() {
            if profile_matches(profile, filter.trim()) {
                let row = action(
                    &self.rows,
                    d,
                    &profile.name,
                    sel!(chooseProfile:),
                    rect(4., visible as f64 * 43. + 2., 211., 37.),
                );
                row.setTag(index as isize);
                row.setAlignment(NSTextAlignment::Left);
                row.setBordered(state.selected == Some(index));
                let symbol = if status.starts_with("Connected") {
                    "checkmark.circle.fill"
                } else if status.starts_with("Failed") {
                    "exclamationmark.circle"
                } else if running(status) {
                    "clock"
                } else {
                    "circle"
                };
                if let Some(icon) = NSImage::imageWithSystemSymbolName_accessibilityDescription(
                    &string(symbol),
                    Some(&string(&status_text(status))),
                ) {
                    row.setImage(Some(&icon));
                    row.setImagePosition(NSCellImagePosition::ImageLeading);
                }
                row.setToolTip(Some(&string(&format!(
                    "{} · {}",
                    profile.name,
                    status_text(status)
                ))));
                visible += 1;
            }
            let title = format!(
                "{} {} · {}",
                if running(status) {
                    tr("断开", "Disconnect")
                } else {
                    tr("连接", "Connect")
                },
                profile.name,
                status_text(status)
            );
            let item = menu_item(&menu, &title, Some(d), sel!(toggleFromMenu:), "");
            item.setTag(index as isize);
        }
        self.rows
            .setFrameSize(NSSize::new(219., (visible as f64 * 43.).max(315.)));
        if visible == 0 && !filter.trim().is_empty() {
            muted(&label(
                &self.rows,
                tr("无匹配的隧道", "No matching tunnels"),
                rect(12., 8., 190., 25.),
                13.,
                false,
            ));
        }
        if !state.profiles.is_empty() {
            menu.addItem(&NSMenuItem::separatorItem(d.mtm()));
        }
        menu_item(
            &menu,
            tr("新建隧道…", "New Tunnel…"),
            Some(d),
            sel!(newProfile:),
            "",
        );
        language_menu(&menu, d);
        menu_item(
            &menu,
            tr("退出 MyTunnel", "Quit MyTunnel"),
            None,
            sel!(terminate:),
            "",
        );
        self.status_item.setMenu(Some(&menu));

        let selected = state
            .selected
            .and_then(|idx| Some((state.profiles.get(idx)?, statuses.get(idx)?)));
        self.edit.setHidden(selected.is_none());
        self.remove.setHidden(selected.is_none());
        self.rules_title.setHidden(selected.is_none());
        self.rules_scroll.setHidden(selected.is_none());
        self.command.setHidden(selected.is_none());
        self.log.setHidden(selected.is_none());
        self.notice.setStringValue(&string(&state.notice.text()));
        match selected {
            Some((p, status)) => {
                self.title.setStringValue(&string(&p.name));
                let connection = state.manager.active_profile(&p.id).unwrap_or(p);
                let mut endpoint = connection.host.clone();
                if !connection.user.is_empty() {
                    endpoint = format!("{}@{endpoint}", connection.user);
                }
                if let Some(port) = connection.port {
                    endpoint.push_str(&format!(" · {} {port}", tr("端口", "port")));
                }
                if !p.tags.is_empty() {
                    endpoint.push_str(&format!("   ·   {}", p.tags.join(" / ")));
                }
                self.endpoint.setStringValue(&string(&endpoint));
                self.state.setStringValue(&string(&status_text(status)));
                let color = if status.starts_with("Connected") {
                    NSColor::systemGreenColor()
                } else if status.starts_with("Failed") {
                    NSColor::systemRedColor()
                } else {
                    NSColor::secondaryLabelColor()
                };
                self.state.setTextColor(Some(&color));
                self.primary.setTitle(&string(if running(status) {
                    tr("断开连接", "Disconnect")
                } else {
                    tr("连接", "Connect")
                }));
                let confirmed = status == "Connected";
                self.rules_title.setStringValue(&string(if confirmed {
                    tr("已确认的转发", "Confirmed Forwards")
                } else if running(status) {
                    tr("等待确认的转发", "Pending Forwards")
                } else {
                    tr("已配置的转发", "Configured Forwards")
                }));
                let lines = if confirmed {
                    state.manager.confirmed_forwards(&p.id)
                } else {
                    let mut lines: Vec<_> = connection.forwards.iter().map(forward_label).collect();
                    if let Some(file) = &connection.config_file {
                        lines.push(format!("{}  {file}", tr("SSH 配置文件", "SSH config")));
                    }
                    if lines.is_empty() {
                        lines.push(
                            tr(
                                "使用 SSH 主机配置中的转发规则",
                                "Use forwards from the SSH host configuration",
                            )
                            .into(),
                        );
                    }
                    lines
                };
                self.rules.setString(&string(&lines.join("\n\n")));
            }
            None => {
                self.title
                    .setStringValue(&string(tr("创建第一条隧道", "Create your first tunnel")));
                self.endpoint.setStringValue(&string(tr(
                    "新建端口转发，或从已有 SSH 配置导入主机。",
                    "Create a port forward or import hosts from your SSH configuration.",
                )));
                self.state.setStringValue(&string(""));
                self.primary
                    .setTitle(&string(tr("新建隧道…", "New Tunnel…")));
            }
        }
    }
}

fn profile_matches(p: &Profile, filter: &str) -> bool {
    filter.is_empty()
        || std::iter::once(&p.name)
            .chain(std::iter::once(&p.host))
            .chain(p.tags.iter())
            .any(|value| value.to_lowercase().contains(filter))
}

fn forward_label(f: &Forward) -> String {
    let name = match f.kind {
        ForwardKind::Local => tr("本地", "Local"),
        ForwardKind::Remote => tr("远程", "Remote"),
        ForwardKind::Dynamic => "SOCKS",
    };
    let port = if f.port == 0 {
        tr("自动", "auto").into()
    } else {
        f.port.to_string()
    };
    if f.kind == ForwardKind::Dynamic {
        format!("{name}    {}:{port}", f.bind)
    } else {
        format!(
            "{name}    {}:{port}   →   {}:{}",
            f.bind, f.target, f.target_port
        )
    }
}

fn running(status: &str) -> bool {
    ["Connecting", "Connected", "Reconnecting"]
        .iter()
        .any(|prefix| status.starts_with(prefix))
}

fn status_text(status: &str) -> String {
    if let Some(reason) = status.strip_prefix("Failed: ") {
        return format!(
            "{}{}",
            tr("连接失败：", "Connection failed: "),
            i18n::error_text(reason, lang())
        );
    }
    match status {
        "Idle" => tr("未连接", "Disconnected").into(),
        "Connecting" => tr("正在连接", "Connecting").into(),
        "Connected" => tr("已连接", "Connected").into(),
        "Reconnecting" => tr("等待重连", "Reconnecting").into(),
        _ => status.to_owned(),
    }
}

struct Workspace {
    activity: Activity,
    store: Store,
    profiles: Vec<Profile>,
    manager: Manager,
    selected: Option<usize>,
    statuses: Vec<String>,
    notice: Notice,
}

#[derive(Default)]
enum Notice {
    #[default]
    None,
    Message(&'static str, &'static str),
    Imported(usize),
    Error(String),
}

impl Notice {
    fn text(&self) -> String {
        match self {
            Self::None => String::new(),
            Self::Message(zh, en) => tr(zh, en).into(),
            Self::Imported(n) => match lang() {
                Lang::Zh => format!("已导入 {n} 条配置"),
                Lang::En if *n == 1 => "Imported 1 profile.".into(),
                Lang::En => format!("Imported {n} profiles."),
            },
            Self::Error(error) => i18n::error_text(error, lang()),
        }
    }
}

struct Ivars {
    workspace: RefCell<Workspace>,
    chrome: OnceCell<Chrome>,
    editor: RefCell<Option<Editor>>,
    log: OnceCell<LogWindow>,
    command: OnceCell<CommandWindow>,
}

define_class!(
    #[unsafe(super = NSObject)]
    #[thread_kind = MainThreadOnly]
    #[ivars = Ivars]
    struct Delegate;
    unsafe impl NSObjectProtocol for Delegate {}
    unsafe impl NSApplicationDelegate for Delegate {
        #[unsafe(method(applicationDidFinishLaunching:))]
        fn launched(&self, _: &NSNotification) {
            let app = NSApplication::sharedApplication(self.mtm());
            application_menu(self, &app);
            let _ = self.ivars().chrome.set(Chrome::new(self));
            {
                let mut state = self.ivars().workspace.borrow_mut();
                for profile in state.profiles.clone().into_iter().filter(|p| p.auto_start) {
                    if let Err(err) = state.manager.start(&profile) { state.notice = Notice::Error(err); }
                }
            }
            self.refresh(true);
            self.show();
            // The run loop retains the timer. Its selector below accepts the timer parameter.
            unsafe { NSTimer::scheduledTimerWithTimeInterval_target_selector_userInfo_repeats(
                0.35, self, sel!(onTick:), None, true) };
        }
        #[unsafe(method(applicationWillTerminate:))]
        fn terminating(&self, _: &NSNotification) {
            self.ivars().workspace.borrow_mut().manager.stop_all();
        }
        #[unsafe(method(applicationShouldHandleReopen:hasVisibleWindows:))]
        fn reopen(&self, _: &NSApplication, _: bool) -> bool {
            self.show();
            true
        }
    }
    impl Delegate {
        #[unsafe(method(switchLanguage:))]
        fn switch_language(&self, item: &NSMenuItem) {
            let next = match item.tag() { 0 => Lang::Zh, 1 => Lang::En, _ => return };
            let result = i18n::select(next, self.ivars().workspace.borrow().store.directory());
            if let Err(error) = result {
                self.notice(Notice::Error(format!("Save language preference: {error}")));
                return;
            }
            application_menu(self, &NSApplication::sharedApplication(self.mtm()));
            if let Some(chrome) = self.ivars().chrome.get() { chrome.relocalize(); }
            if let Some(editor) = self.ivars().editor.borrow().as_ref() { editor.relocalize(); }
            if let Some(panel) = self.ivars().command.get() { panel.relocalize(); }
            if let Some(log) = self.ivars().log.get() { log.relocalize(); }
            self.refresh(true);
        }
        #[unsafe(method(filterProfiles:))]
        fn filter_profiles(&self, _: &NSSearchField) { self.refresh(true); }
        #[unsafe(method(showLog:))]
        fn show_log(&self, _: &AnyObject) {
            self.open_log(None);
        }
        #[unsafe(method(showProfileLog:))]
        fn show_profile_log(&self, _: &AnyObject) {
            let state = self.ivars().workspace.borrow();
            if let Some(p) = state.selected.and_then(|i| state.profiles.get(i)) {
                let name = state.manager.active_profile(&p.id).unwrap_or(p).name.clone();
                self.open_log(Some(&name));
            }
        }
        #[unsafe(method(showCommand:))]
        fn show_command(&self, _: &AnyObject) {
            let panel = self.ivars().command.get_or_init(|| CommandWindow::new(self));
            panel.render(&self.ivars().workspace.borrow());
            panel.reset_copy_title();
            panel.window.makeKeyAndOrderFront(None);
        }
        #[unsafe(method(copyCommand:))]
        fn copy_command(&self, _: &AnyObject) {
            if let Some(panel) = self.ivars().command.get() {
                panel.copy_to(&NSPasteboard::generalPasteboard());
            }
        }
        #[unsafe(method(filterLog:))]
        fn filter_log(&self, _: &NSSearchField) {
            if let Some(log) = self.ivars().log.get() {
                log.render(&self.ivars().workspace.borrow().activity);
            }
        }
        #[unsafe(method(toggleNotifications:))]
        fn toggle_notifications(&self, item: &NSMenuItem) {
            let mut state = self.ivars().workspace.borrow_mut();
            let enable = !state.activity.notifications_enabled();
            match state.activity.set_notifications(enable) {
                Ok(()) => {
                    item.setState(enable as isize);
                    state.notice = if enable {
                        Notice::Message("已开启连接状态通知，请在系统提示中允许通知。", "Connection notifications enabled. Allow notifications when macOS asks.")
                    } else {
                        Notice::Message("已关闭连接状态通知。", "Connection notifications disabled.")
                    };
                }
                Err(e) => state.notice = Notice::Error(e),
            }
            drop(state);
            self.refresh(true);
        }
        #[unsafe(method(onTick:))]
        fn tick(&self, _: &NSTimer) {
            self.ivars().workspace.borrow_mut().manager.tick();
            self.refresh(false);
        }
        #[unsafe(method(showMain:))]
        fn show_main(&self, _: &AnyObject) { self.show(); }
        #[unsafe(method(chooseProfile:))]
        fn choose_profile(&self, sender: &NSButton) {
            self.ivars().workspace.borrow_mut().selected = usize::try_from(sender.tag()).ok();
            self.refresh(true);
        }
        #[unsafe(method(primary:))]
        fn primary(&self, _: &AnyObject) {
            let idx = self.ivars().workspace.borrow().selected;
            if let Some(idx) = idx { self.toggle(idx); } else { self.edit(None); }
        }
        #[unsafe(method(toggleFromMenu:))]
        fn toggle_from_menu(&self, item: &NSMenuItem) {
            if let Ok(idx) = usize::try_from(item.tag()) { self.toggle(idx); }
        }
        #[unsafe(method(newProfile:))]
        fn new_profile(&self, _: &AnyObject) { self.edit(None); }
        #[unsafe(method(editProfile:))]
        fn edit_profile(&self, _: &AnyObject) {
            let idx = self.ivars().workspace.borrow().selected;
            if let Some(idx) = idx { self.edit(Some(idx)); }
        }
        #[unsafe(method(cancelEditor:))]
        fn cancel_editor(&self, _: &AnyObject) {
            if let Some(editor) = self.ivars().editor.borrow_mut().take() { editor.window.orderOut(None); }
        }
        #[unsafe(method(saveEditor:))]
        fn save_editor(&self, _: &AnyObject) {
            let result = self.save_form();
            match result {
                Ok(()) => {
                    if let Some(editor) = self.ivars().editor.borrow_mut().take() { editor.window.orderOut(None); }
                    self.show();
                    self.refresh(true);
                }
                Err(error) => {
                    if let Some(editor) = self.ivars().editor.borrow().as_ref() { editor.show_error(&error); }
                }
            }
        }
        #[unsafe(method(addRule:))]
        fn add_rule(&self, _: &AnyObject) {
            if let Some(editor) = self.ivars().editor.borrow_mut().as_mut() { editor.rules.add(self); }
        }
        #[unsafe(method(removeRule:))]
        fn remove_rule(&self, sender: &NSButton) {
            if let Some(editor) = self.ivars().editor.borrow_mut().as_mut() { editor.rules.remove(sender); }
        }
        #[unsafe(method(changeRuleKind:))]
        fn change_rule_kind(&self, sender: &NSPopUpButton) {
            if let Some(editor) = self.ivars().editor.borrow().as_ref() { editor.rules.kind_changed(sender); }
        }
        #[unsafe(method(editorPage:))]
        fn editor_page(&self, sender: &NSSegmentedControl) {
            if let Some(editor) = self.ivars().editor.borrow().as_ref() { editor.show_advanced(sender.selectedSegment() == 1); }
        }
        #[unsafe(method(removeProfile:))]
        fn remove_profile(&self, _: &AnyObject) { self.remove_selected(); }
        #[unsafe(method(importSsh:))]
        fn import_ssh(&self, _: &AnyObject) { self.import(false); }
        #[unsafe(method(importLegacy:))]
        fn import_legacy(&self, _: &AnyObject) { self.import(true); }
        #[unsafe(method(reload:))]
        fn reload(&self, _: &AnyObject) {
            let mut state = self.ivars().workspace.borrow_mut();
            match state.store.load() {
                Ok(profiles) => {
                    let old = state.selected.and_then(|i| state.profiles.get(i)).map(|p| p.id.clone());
                    for previous in state.profiles.clone() {
                        if !profiles.iter().any(|p| p.id == previous.id) { state.manager.stop(&previous.id); }
                    }
                    state.selected = old.and_then(|id| profiles.iter().position(|p| p.id == id)).or((!profiles.is_empty()).then_some(0));
                    state.profiles = profiles;
                    state.notice = Notice::Message("已重新载入配置", "Profiles reloaded.");
                }
                Err(error) => { state.notice = Notice::Error(error); }
            }
            drop(state);
            self.refresh(true);
        }
    }
);

fn confirm(mtm: MainThreadMarker, title: &str, text: &str, button: &str) -> bool {
    let alert = NSAlert::new(mtm);
    alert.setMessageText(&string(title));
    alert.setInformativeText(&string(text));
    alert.addButtonWithTitle(&string(button));
    alert.addButtonWithTitle(&string(tr("取消", "Cancel")));
    alert.runModal() == 1000
}

impl Delegate {
    fn open_log(&self, query: Option<&str>) {
        let log = self.ivars().log.get_or_init(|| LogWindow::new(self));
        log.set_query(query.unwrap_or(""));
        log.render(&self.ivars().workspace.borrow().activity);
        log.window.makeKeyAndOrderFront(None);
    }

    fn show(&self) {
        if let Some(chrome) = self.ivars().chrome.get() {
            chrome.window.makeKeyAndOrderFront(None);
            #[allow(deprecated)]
            NSApplication::sharedApplication(self.mtm()).activateIgnoringOtherApps(true);
        }
    }

    fn refresh(&self, force: bool) {
        let Some(chrome) = self.ivars().chrome.get() else {
            return;
        };
        let mut state = self.ivars().workspace.borrow_mut();
        let Workspace {
            profiles,
            activity,
            manager,
            ..
        } = &mut *state;
        let statuses: Vec<_> = profiles.iter().map(|p| manager.status(&p.id)).collect();
        let diagnostics = manager.take_diagnostics();
        for event in &diagnostics {
            activity.record_diagnostic(event);
        }
        for (profile, status) in profiles.iter().zip(&statuses) {
            let name = &manager.active_profile(&profile.id).unwrap_or(profile).name;
            activity.observe(&profile.id, name, status);
        }
        if force || !diagnostics.is_empty() || state.statuses != statuses {
            chrome.draw(self, &state, &statuses);
            state.statuses = statuses;
            if let Some(panel) = self.ivars().command.get().filter(|p| p.window.isVisible()) {
                panel.render(&state);
            }
            if let Some(log) = self.ivars().log.get().filter(|log| log.window.isVisible()) {
                log.render(&state.activity);
            }
        }
    }

    fn notice(&self, message: Notice) {
        self.ivars().workspace.borrow_mut().notice = message;
        self.refresh(true);
    }

    fn toggle(&self, idx: usize) {
        let mut state = self.ivars().workspace.borrow_mut();
        let Some(profile) = state.profiles.get(idx).cloned() else {
            return;
        };
        if running(&state.manager.status(&profile.id)) {
            state.manager.stop(&profile.id);
            state.notice = Notice::None;
        } else {
            state.notice = match state.manager.start(&profile) {
                Ok(()) => Notice::None,
                Err(e) => {
                    state
                        .activity
                        .observe(&profile.id, &profile.name, &format!("Failed: {e}"));
                    Notice::Error(e)
                }
            };
        }
        drop(state);
        self.refresh(true);
    }

    fn edit(&self, idx: Option<usize>) {
        if let Some(open) = self
            .ivars()
            .editor
            .borrow()
            .as_ref()
            .filter(|e| e.window.isVisible())
        {
            open.window.makeKeyAndOrderFront(None);
            return;
        }
        let profile = idx.and_then(|i| self.ivars().workspace.borrow().profiles.get(i).cloned());
        let editor = Editor::new(self, profile);
        editor.window.makeKeyAndOrderFront(None);
        #[allow(deprecated)]
        NSApplication::sharedApplication(self.mtm()).activateIgnoringOtherApps(true);
        *self.ivars().editor.borrow_mut() = Some(editor);
    }

    fn save_form(&self) -> Result<(), String> {
        let form = self.ivars().editor.borrow();
        let editor = form.as_ref().ok_or("编辑窗口已关闭")?;
        let mut updated = editor.profile()?;
        let mut state = self.ivars().workspace.borrow_mut();
        let original = state.profiles.iter().position(|p| p.id == updated.id);
        if let Some(before) = &editor.original
            && original.and_then(|index| state.profiles.get(index)) != Some(before)
        {
            return Err("此隧道已更改。请取消编辑，重新打开最新配置。".into());
        }
        let secret = editor.secret().stringValue().to_string();
        let mut new_account = None;
        if !secret.is_empty() {
            let account = format!("rust-{}", Profile::default().id);
            crate::credentials::save(&account, &secret)?;
            updated.credential = Some(account.clone());
            new_account = Some(account);
        }
        let mut profiles = state.profiles.clone();
        let index = original.unwrap_or(profiles.len());
        if original.is_some() {
            profiles[index] = updated;
        } else {
            profiles.push(updated);
        }
        if let Err(reason) = state.store.save(&profiles) {
            if let Some(account) = new_account {
                crate::credentials::discard_new(&account)
                    .map_err(|_| format!("{reason}；新建的钥匙串记录清理失败"))?;
            }
            return Err(reason);
        }
        let id = &profiles[index].id;
        let needs_restart = running(&state.manager.status(id));
        state.profiles = profiles;
        state.selected = Some(index);
        state.notice = if needs_restart {
            Notice::Message(
                "配置已保存，重新连接后生效",
                "Saved. Changes take effect when you reconnect.",
            )
        } else {
            Notice::Message("配置已保存", "Profile saved.")
        };
        Ok(())
    }

    fn remove_selected(&self) {
        let selected = {
            let state = self.ivars().workspace.borrow();
            state.selected.and_then(|i| state.profiles.get(i)).cloned()
        };
        let Some(profile) = selected else {
            return;
        };
        if !confirm(
            self.mtm(),
            &match lang() {
                Lang::Zh => format!("移除“{}”？", profile.name),
                Lang::En => format!("Remove “{}”?", profile.name),
            },
            tr(
                "将停止这条隧道并从 MyTunnel 的配置列表移除。",
                "This will stop the tunnel and remove it from MyTunnel.",
            ),
            tr("移除", "Remove"),
        ) {
            return;
        }
        let mut state = self.ivars().workspace.borrow_mut();
        let profiles: Vec<_> = state
            .profiles
            .iter()
            .filter(|p| p.id != profile.id)
            .cloned()
            .collect();
        match state.store.save(&profiles) {
            Ok(()) => {
                state.manager.stop(&profile.id);
                state.activity.forget(&profile.id);
                state.profiles = profiles;
                state.selected = (!state.profiles.is_empty()).then_some(0);
                state.notice = Notice::Message("隧道已移除", "Tunnel removed.");
            }
            Err(error) => state.notice = Notice::Error(error),
        }
        drop(state);
        self.refresh(true);
    }

    fn import(&self, legacy: bool) {
        let panel = NSOpenPanel::openPanel(self.mtm());
        panel.setTitle(Some(&string(if legacy {
            tr(
                "选择旧版 MyTunnel 的 store.sqlite",
                "Choose the legacy MyTunnel store.sqlite",
            )
        } else {
            tr(
                "选择可信的 OpenSSH 配置文件",
                "Choose a trusted OpenSSH configuration file",
            )
        })));
        panel.setCanChooseDirectories(false);
        panel.setPrompt(Some(&string(tr("打开", "Open"))));
        panel.setAllowsMultipleSelection(false);
        panel.setShowsHiddenFiles(true);
        if panel.runModal() != 1 {
            return;
        }
        let Some(path) = panel
            .URL()
            .and_then(|url| url.path())
            .map(|s| PathBuf::from(s.to_string()))
        else {
            return;
        };
        let imported = if legacy {
            model::import_legacy(&path)
        } else {
            model::import_ssh_config(&path)
        };
        let imported = match imported {
            Ok(v) => v,
            Err(e) => {
                self.notice(Notice::Error(e));
                return;
            }
        };
        if imported.is_empty() {
            self.notice(Notice::Message(
                "未找到可导入的隧道或主机别名",
                "No tunnels or host aliases to import.",
            ));
            return;
        }
        let names = imported
            .iter()
            .take(6)
            .map(|p| p.name.as_str())
            .collect::<Vec<_>>()
            .join(tr("、", ", "));
        let note = if legacy {
            tr(
                "旧版数据库将保留在原位置。",
                "The original database will remain in place.",
            )
        } else {
            tr(
                "连接时 OpenSSH 将读取此文件，其中可能包含在本机执行的命令。仅导入可信配置。",
                "OpenSSH reads this file when connecting. It can run commands on your Mac. Import only configurations you trust.",
            )
        };
        if !confirm(
            self.mtm(),
            &match (lang(), imported.len()) {
                (Lang::Zh, n) => format!("导入 {n} 条配置？"),
                (Lang::En, 1) => "Import 1 profile?".into(),
                (Lang::En, n) => format!("Import {n} profiles?"),
            },
            &format!("{names}\n\n{note}"),
            tr("导入", "Import"),
        ) {
            return;
        }
        let mut state = self.ivars().workspace.borrow_mut();
        let mut profiles = state.profiles.clone();
        let old_len = profiles.len();
        let added = model::merge_import(&mut profiles, imported);
        if added == 0 {
            drop(state);
            self.notice(Notice::Message(
                "这些配置已经导入",
                "These profiles have already been imported.",
            ));
            return;
        }
        match state.store.save(&profiles) {
            Ok(()) => {
                state.profiles = profiles;
                state.selected = Some(old_len);
                state.notice = Notice::Imported(added);
            }
            Err(e) => state.notice = Notice::Error(e),
        }
        drop(state);
        self.refresh(true);
    }
}

pub fn run() -> Result<(), String> {
    let mtm = MainThreadMarker::new().ok_or("MyTunnel must start on the main thread")?;
    let app = NSApplication::sharedApplication(mtm);
    app.setActivationPolicy(NSApplicationActivationPolicy::Regular);
    let mut store = Store::open()?;
    i18n::initialize(store.directory());
    let profiles = store
        .load()
        .map_err(|error| i18n::error_text(&error, lang()))?;
    let selected = (!profiles.is_empty()).then_some(0);
    let ivars = Ivars {
        workspace: RefCell::new(Workspace {
            store,
            activity: Activity::default(),
            profiles,
            selected,
            manager: Manager::new(),
            statuses: vec![],
            notice: Notice::None,
        }),
        chrome: OnceCell::new(),
        editor: RefCell::new(None),
        log: OnceCell::new(),
        command: OnceCell::new(),
    };
    let this = Delegate::alloc(mtm).set_ivars(ivars);
    let delegate: Object<Delegate> = unsafe { msg_send![super(this), init] };
    app.setDelegate(Some(ProtocolObject::from_ref(&*delegate)));
    app.run();
    Ok(())
}
