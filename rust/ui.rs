use std::cell::{OnceCell, RefCell};

use objc2::rc::Retained;
use objc2::runtime::{AnyObject, ProtocolObject, Sel};
use objc2::{AnyThread, DefinedClass, MainThreadOnly, define_class, msg_send, sel};
use objc2_app_kit::*;
use objc2_foundation::{
    MainThreadMarker, NSArray, NSDictionary, NSNotification, NSObject, NSObjectProtocol, NSPoint,
    NSRange, NSRect, NSSize, NSString, NSTimer,
};

use crate::activity::Activity;
use crate::i18n::{self, Lang, lang, tr};
use crate::model::{self, Forward, ForwardKind, Profile, Store};
use crate::runtime::{Manager, ssh_address};

#[path = "ui_editor.rs"]
mod editor;
use editor::Editor;
#[path = "ui_activity.rs"]
mod activity_window;
use activity_window::LogWindow;
#[path = "ui_command.rs"]
mod command_window;
use command_window::CommandWindow;
#[path = "ui_overview.rs"]
mod overview;
#[path = "ui_transfer.rs"]
mod transfer;
use crate::runtime::traffic::Sampler;
use transfer::ImportSource;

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
        tr("导入隧道…", "Import Tunnels…"),
        Some(delegate),
        sel!(importTunnels:),
        "",
    );
    menu_item(
        &file,
        tr("导出全部隧道…", "Export All Tunnels…"),
        Some(delegate),
        sel!(exportTunnels:),
        "",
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

const PROFILE_ROW_HEIGHT: f64 = 34.;

define_class!(
    #[unsafe(super = NSView)]
    #[thread_kind = MainThreadOnly]
    struct InactiveSwitchTint;

    impl InactiveSwitchTint {
        // All input, including clicks that activate the window, belongs to NSSwitch.
        #[unsafe(method_id(hitTest:))]
        fn hit_test(&self, _: NSPoint) -> Option<Object<NSView>> { None }

        #[unsafe(method(drawRect:))]
        fn draw(&self, _: NSRect) {
            let track = self.bounds();
            let height = track.size.height;
            let width = track.size.width;
            NSColor::controlAccentColor().setFill();
            NSBezierPath::bezierPathWithRoundedRect_xRadius_yRadius(track, height / 2., height / 2.).fill();

            let knob_height = height - 4.;
            let knob_width = (width - height + 2.).max(knob_height);
            let x = if self.userInterfaceLayoutDirection() == NSUserInterfaceLayoutDirection::RightToLeft {
                2.
            } else {
                width - knob_width - 2.
            };
            NSColor::whiteColor().setFill();
            NSBezierPath::bezierPathWithRoundedRect_xRadius_yRadius(
                rect(x, 2., knob_width, knob_height), knob_height / 2., knob_height / 2.,
            ).fill();
        }
    }
);

impl InactiveSwitchTint {
    fn should_show(key_window: bool, enabled: bool, state: NSControlStateValue) -> bool {
        !key_window && enabled && state == NSControlStateValueOn
    }
}

fn rounded_fill(parent: &NSView, frame: NSRect, radius: f64, color: &NSColor) -> Object<NSBox> {
    let shape = NSBox::initWithFrame(NSBox::alloc(parent.mtm()), frame);
    shape.setBoxType(NSBoxType::Custom);
    shape.setTitlePosition(NSTitlePosition::NoTitle);
    shape.setBorderWidth(0.);
    shape.setCornerRadius(radius);
    shape.setFillColor(color);
    shape.setAccessibilityElement(false);
    add(parent, &shape);
    shape
}

fn status_color(status: &str) -> Object<NSColor> {
    match status {
        "Connected" => NSColor::systemGreenColor(),
        "Reconnecting" => NSColor::systemRedColor(),
        failed if failed.starts_with("Failed:") => NSColor::systemRedColor(),
        _ => NSColor::systemGrayColor(),
    }
}

fn profile_row(
    list: &ProfileRows,
    d: &Delegate,
    name: &str,
    status: &str,
    index: usize,
    visible_index: usize,
    selected: bool,
) {
    let width = list.bounds().size.width - 8.;
    let row = NSView::initWithFrame(
        NSView::alloc(d.mtm()),
        rect(
            4.,
            visible_index as f64 * PROFILE_ROW_HEIGHT + 2.,
            width,
            PROFILE_ROW_HEIGHT - 4.,
        ),
    );
    let stretch = NSAutoresizingMaskOptions::ViewWidthSizable;
    row.setAutoresizingMask(stretch);
    add(list, &row);
    if selected {
        rounded_fill(
            &row,
            row.bounds(),
            6.,
            &NSColor::unemphasizedSelectedContentBackgroundColor(),
        )
        .setAutoresizingMask(stretch);
    }
    let mid_y = row.bounds().size.height / 2.;
    rounded_fill(
        &row,
        rect(10., mid_y - 4., 8., 8.),
        4.,
        &status_color(status),
    );
    let title = NSTextField::labelWithString(&string(name), d.mtm());
    title.setLineBreakMode(NSLineBreakMode::ByTruncatingTail);
    let height = title.intrinsicContentSize().height.ceil();
    title.setFrame(rect(
        24.,
        (mid_y - height / 2.).round(),
        width - 32.,
        height,
    ));
    title.setAutoresizingMask(stretch);
    title.setAccessibilityElement(false);
    add(&row, &title);

    let button = action(&row, d, name, sel!(chooseProfile:), row.bounds());
    button.setTransparent(true);
    button.setAutoresizingMask(stretch);
    button.setTag(index as isize);
    button.setAccessibilitySelected(selected);
    let description = string(&format!("{name} · {}", status_text(status)));
    button.setAccessibilityLabel(Some(&description));
    button.setToolTip(Some(&description));
}

struct Chrome {
    window: Object<NSWindow>,
    sidebar_title: Object<NSTextField>,
    new_tunnel: Object<NSButton>,
    import_ssh: Object<NSButton>,
    import_tunnels: Object<NSButton>,
    export_tunnels: Object<NSButton>,
    rows: Object<ProfileRows>,
    count: Object<NSTextField>,
    query: Object<NSSearchField>,
    all_label: Object<NSTextField>,
    all_switch: Object<NSSwitch>,
    inactive_switch_tint: Object<InactiveSwitchTint>,
    metrics: overview::Metrics,
    more: Object<NSButton>,
    title: Object<NSTextField>,
    endpoint: Object<NSTextField>,
    state_dot: Object<NSBox>,
    state: Object<NSTextField>,
    rules_title: Object<NSTextField>,
    rules: Object<NSTextView>,
    rules_scroll: Object<NSScrollView>,
    primary: Object<NSButton>,
    edit: Object<NSButton>,
    notice: Object<NSTextField>,
    status_item: Object<NSStatusItem>,
}

impl Chrome {
    fn new(d: &Delegate) -> Self {
        let mtm = d.mtm();
        let window = make_window(mtm, "MyTunnel", 852., 494.);
        window.setDelegate(Some(ProtocolObject::from_ref(d)));
        let root = window.contentView().expect("window content view");
        let sidebar = NSVisualEffectView::initWithFrame(
            NSVisualEffectView::alloc(mtm),
            rect(0., 0., 252., 494.),
        );
        sidebar.setMaterial(NSVisualEffectMaterial::Sidebar);
        add(&root, &sidebar);
        let sidebar_title = label(&sidebar, "", rect(20., 445., 143., 31.), 24., true);
        let import_tunnels = transfer::sidebar_button(
            &sidebar,
            d,
            sel!(importTunnels:),
            "square.and.arrow.down",
            164.,
        );
        let export_tunnels = transfer::sidebar_button(
            &sidebar,
            d,
            sel!(exportTunnels:),
            "square.and.arrow.up",
            202.,
        );
        let count = label(&sidebar, "", rect(21., 418., 207., 21.), 12., false);
        muted(&count);
        let all_label = label(&sidebar, "", rect(21., 389., 170., 20.), 13., true);
        let all_switch = NSSwitch::initWithFrame(NSSwitch::alloc(mtm), rect(193., 386., 42., 25.));
        unsafe {
            all_switch.setTarget(Some(d));
            all_switch.setAction(Some(sel!(toggleAll:)));
        }
        add(&sidebar, &all_switch);
        let size = all_switch.intrinsicContentSize();
        let center = all_switch.frame().mid();
        let track = rect(
            center.x - size.width / 2.,
            center.y - size.height / 2.,
            size.width,
            size.height,
        );
        let inactive_switch_tint: Object<InactiveSwitchTint> =
            unsafe { msg_send![InactiveSwitchTint::alloc(mtm), initWithFrame: track] };
        inactive_switch_tint.setAccessibilityElement(false);
        inactive_switch_tint.setHidden(true);
        add(&sidebar, &inactive_switch_tint);
        let query = search(
            &sidebar,
            d,
            "",
            sel!(filterProfiles:),
            rect(15., 350., 221., 25.),
        );
        let scroll =
            NSScrollView::initWithFrame(NSScrollView::alloc(mtm), rect(9., 61., 235., 282.));
        scroll.setDrawsBackground(false);
        scroll.setHasVerticalScroller(true);
        scroll.setAutohidesScrollers(true);
        let list_frame = NSRect::new(NSPoint::ZERO, scroll.contentSize());
        let rows: Object<ProfileRows> =
            unsafe { msg_send![ProfileRows::alloc(mtm), initWithFrame: list_frame] };
        rows.setAutoresizingMask(NSAutoresizingMaskOptions::ViewWidthSizable);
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

        let state_dot = rounded_fill(&root, rect(282., 453., 8., 8.), 4., &status_color("Idle"));
        let state = label(&root, "", rect(296., 446., 294., 21.), 12., true);
        let title = label(&root, "", rect(279., 391., 545., 43.), 29., true);
        let endpoint = label(&root, "", rect(280., 364., 544., 25.), 14., false);
        for field in [&state, &title, &endpoint] {
            field.setMaximumNumberOfLines(1);
            field.setLineBreakMode(NSLineBreakMode::ByTruncatingTail);
        }
        muted(&endpoint);
        let primary = action(&root, d, "", sel!(primary:), rect(601., 439., 109., 32.));
        let edit = action(&root, d, "", sel!(editProfile:), rect(713., 439., 68., 32.));
        let more = action(&root, d, "…", sel!(showMore:), rect(786., 439., 38., 32.));
        let metrics = overview::Metrics::new(&root);
        let rules_title = label(&root, "", rect(280., 181., 544., 24.), 15., true);
        let rules_scroll =
            NSScrollView::initWithFrame(NSScrollView::alloc(mtm), rect(280., 53., 544., 119.));
        rules_scroll.setDrawsBackground(false);
        rules_scroll.setHasVerticalScroller(true);
        rules_scroll.setHasHorizontalScroller(true);
        rules_scroll.setAutohidesScrollers(true);
        let rules = NSTextView::initWithFrame(NSTextView::alloc(mtm), rect(0., 0., 540., 116.));
        rules.setEditable(false);
        rules.setDrawsBackground(false);
        rules.setFont(Some(&NSFont::monospacedSystemFontOfSize_weight(12., 0.)));
        rules.setTextColor(Some(&NSColor::labelColor()));
        let max_size = NSSize::new(1_000_000., 1_000_000.);
        rules.setMinSize(rules_scroll.contentSize());
        rules.setMaxSize(max_size);
        rules.setHorizontallyResizable(true);
        rules.setVerticallyResizable(true);
        if let Some(container) = unsafe { rules.textContainer() } {
            container.setWidthTracksTextView(false);
            container.setSize(max_size);
        }
        rules_scroll.setDocumentView(Some(&rules));
        add(&root, &rules_scroll);
        let notice = label(&root, "", rect(280., 8., 544., 36.), 12., false);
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
            import_tunnels,
            export_tunnels,
            rows,
            count,
            query,
            all_label,
            all_switch,
            inactive_switch_tint,
            metrics,
            more,
            title,
            endpoint,
            state_dot,
            state,
            rules_title,
            rules,
            rules_scroll,
            primary,
            edit,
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
        let all = string(tr("启用全部隧道", "Enable all tunnels"));
        self.all_label.setStringValue(&all);
        self.all_switch.setAccessibilityLabel(Some(&all));
        self.all_switch.setToolTip(Some(&string(tr(
            "连接或断开所有已保存的隧道，含搜索隐藏项。",
            "Connect or disconnect every saved tunnel, including hidden search results.",
        ))));
        self.more
            .setAccessibilityLabel(Some(&string(tr("更多操作", "More actions"))));
        self.more
            .setToolTip(Some(&string(tr("更多操作", "More actions"))));
        self.metrics.relocalize();
        for (button, title) in [
            (&self.new_tunnel, tr("新建隧道…", "New Tunnel…")),
            (&self.import_ssh, tr("导入 SSH…", "Import SSH…")),
            (&self.edit, tr("编辑…", "Edit…")),
        ] {
            button.setTitle(&string(title));
        }
        for (button, title) in [
            (&self.import_tunnels, tr("导入隧道…", "Import Tunnels…")),
            (
                &self.export_tunnels,
                tr("导出全部隧道…", "Export All Tunnels…"),
            ),
        ] {
            button.setToolTip(Some(&string(title)));
            button.setAccessibilityLabel(Some(&string(title)));
        }
    }

    fn update_switch_tint(&self, key_window: bool) {
        self.inactive_switch_tint
            .setHidden(!InactiveSwitchTint::should_show(
                key_window,
                self.all_switch.isEnabled(),
                self.all_switch.state(),
            ));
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
        self.all_switch.setEnabled(total != 0);
        self.all_switch
            .setState(all_enabled(statuses, state.bulk_requested) as isize);
        self.update_switch_tint(self.window.isKeyWindow());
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
                profile_row(
                    &self.rows,
                    d,
                    &profile.name,
                    status,
                    index,
                    visible,
                    state.selected == Some(index),
                );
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
        if let Some(scroll) = self.rows.enclosingScrollView() {
            let view = scroll.contentSize();
            self.rows.setFrameSize(NSSize::new(
                view.width,
                (visible as f64 * PROFILE_ROW_HEIGHT).max(view.height),
            ));
        }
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
        self.more.setHidden(selected.is_none());
        self.metrics.panel.setHidden(selected.is_none());
        self.edit.setHidden(selected.is_none());
        self.export_tunnels.setEnabled(total > 0);
        self.rules_title.setHidden(selected.is_none());
        self.state_dot.setHidden(selected.is_none());
        self.rules_scroll.setHidden(selected.is_none());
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
                let description = string(&status_text(status));
                if status.starts_with("Failed: ") {
                    self.notice.setStringValue(&description);
                    self.state
                        .setStringValue(&string(tr("连接失败", "Connection failed")));
                } else {
                    self.state.setStringValue(&description);
                }
                self.state.setToolTip(Some(&description));
                self.state.setAccessibilityLabel(Some(&description));
                self.title.setToolTip(Some(&string(&p.name)));
                self.endpoint.setToolTip(Some(&string(&endpoint)));
                self.state_dot.setFillColor(&status_color(status));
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
                    state
                        .manager
                        .confirmed_forwards(&p.id)
                        .iter()
                        .map(|rule| rule.format(lang(), "\t"))
                        .collect()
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
                show_forward_rows(&self.rules, &lines);
            }
            None => {
                self.title.setToolTip(None);
                self.endpoint.setToolTip(None);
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
    let mut line = format!("{name}\t{}:{port}", ssh_address(&f.bind));
    if f.kind != ForwardKind::Dynamic {
        line.push_str(&format!("\t→ {}:{}", ssh_address(&f.target), f.target_port));
    }
    line
}

fn show_forward_rows(view: &NSTextView, lines: &[String]) {
    let header = lines.iter().any(|line| line.contains('\t')).then(|| {
        string(tr(
            "类型\t监听地址\t目标地址",
            "Type\tListen address\tDestination",
        ))
    });
    let mut text = lines.join("\n");
    if let Some(header) = &header {
        text = format!("{header}\n{text}");
    }
    let content = string(&text);
    if view.string().isEqualToString(&content) {
        return;
    }
    let font = NSFont::monospacedSystemFontOfSize_weight(12., 0.);
    let attributes =
        NSDictionary::from_slices(&[unsafe { NSFontAttributeName }], &[&*font as &AnyObject]);
    let listen_width = lines
        .iter()
        .filter_map(|line| line.split('\t').nth(1))
        .map(|listen| unsafe { string(listen).sizeWithAttributes(Some(&attributes)).width })
        .fold(110., f64::max);
    let tabs = [68., 68. + listen_width.ceil() + 18.].map(|x| {
        NSTextTab::initWithType_location(NSTextTab::alloc(), NSTextTabType::LeftTabStopType, x)
    });
    let style = NSMutableParagraphStyle::new();
    style.setTabStops(Some(&NSArray::from_retained_slice(&tabs)));
    style.setParagraphSpacing(8.);
    view.setString(&content);
    // Use the storage's UTF-16 range, including non-ASCII hosts and file paths.
    unsafe {
        if let Some(storage) = view.textStorage() {
            let range = NSRange::new(0, storage.length());
            storage.addAttribute_value_range(NSFontAttributeName, &font, range);
            storage.addAttribute_value_range(
                NSForegroundColorAttributeName,
                &NSColor::labelColor(),
                range,
            );
            if let Some(header) = header {
                let range = NSRange::new(0, header.length());
                storage.addAttribute_value_range(
                    NSFontAttributeName,
                    &NSFont::systemFontOfSize_weight(11., 0.2),
                    range,
                );
                storage.addAttribute_value_range(
                    NSForegroundColorAttributeName,
                    &NSColor::secondaryLabelColor(),
                    range,
                );
            }
            storage.addAttribute_value_range(
                NSParagraphStyleAttributeName,
                &style,
                NSRange::new(0, storage.length()),
            );
        }
    }
    view.sizeToFit();
}

fn all_enabled(statuses: &[String], requested: bool) -> bool {
    statuses.iter().any(|s| running(s))
        && statuses
            .iter()
            .all(|s| running(s) || requested && s.starts_with("Failed:"))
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
    bulk_requested: bool,
    sampler: Sampler,
    notice: Notice,
}

#[derive(Default)]
enum Notice {
    #[default]
    None,
    Message(&'static str, &'static str),
    Imported(usize),
    Exported(usize),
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
            Self::Exported(n) => match lang() {
                Lang::Zh => format!("已导出 {n} 条隧道。"),
                Lang::En if *n == 1 => "Exported 1 tunnel.".into(),
                Lang::En => format!("Exported {n} tunnels."),
            },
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
    unsafe impl NSWindowDelegate for Delegate {
        #[unsafe(method(windowDidBecomeKey:))]
        fn window_did_become_key(&self, _: &NSNotification) {
            if let Some(chrome) = self.ivars().chrome.get() { chrome.update_switch_tint(true); }
        }
        #[unsafe(method(windowDidResignKey:))]
        fn window_did_resign_key(&self, _: &NSNotification) {
            if let Some(chrome) = self.ivars().chrome.get() { chrome.update_switch_tint(false); }
        }
    }
    unsafe impl NSMenuItemValidation for Delegate {
        #[unsafe(method(validateMenuItem:))]
        fn validate_menu_item(&self, item: &NSMenuItem) -> bool {
            item.action() != Some(sel!(exportTunnels:)) || !self.ivars().workspace.borrow().profiles.is_empty()
        }
    }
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
            let mut state = self.ivars().workspace.borrow_mut();
            state.selected = usize::try_from(sender.tag()).ok();
            state.notice = Notice::None;
            drop(state);
            self.refresh(true);
        }
        #[unsafe(method(primary:))]
        fn primary(&self, _: &AnyObject) {
            let idx = self.ivars().workspace.borrow().selected;
            if let Some(idx) = idx { self.toggle(idx); } else { self.edit(None); }
        }
        #[unsafe(method(showMore:))]
        fn show_more(&self, button: &NSButton) { overview::more_menu(self, button); }

        #[unsafe(method(toggleAll:))]
        fn toggle_all(&self, switch: &NSSwitch) {
            let mut state = self.ivars().workspace.borrow_mut();
            state.bulk_requested = switch.state() != 0;
            state.notice = Notice::None;
            if state.bulk_requested {
                let Workspace { manager, profiles, notice, .. } = &mut *state;
                for profile in profiles {
                    if let Err(error) = manager.start(profile) { *notice = Notice::Error(error); }
                }
            } else {
                state.manager.stop_all();
            }
            drop(state);
            self.refresh(true);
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
        #[unsafe(method(duplicateProfile:))]
        fn duplicate_profile(&self, _: &AnyObject) {
            let state = self.ivars().workspace.borrow();
            let source = state.selected.and_then(|i| state.profiles.get(i)).cloned();
            drop(state);
            if let Some(source) = source { self.open_editor(|| Editor::duplicate(self, source)); }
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
                    self.reveal_selection();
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
        fn import_ssh(&self, _: &AnyObject) { self.import(ImportSource::Ssh); }
        #[unsafe(method(importLegacy:))]
        fn import_legacy(&self, _: &AnyObject) { self.import(ImportSource::Legacy); }
        #[unsafe(method(importTunnels:))]
        fn import_tunnels(&self, _: &AnyObject) { self.import(ImportSource::Export); }
        #[unsafe(method(exportTunnels:))]
        fn export_tunnels(&self, _: &AnyObject) { self.export(false); }
        #[unsafe(method(exportSelected:))]
        fn export_selected(&self, _: &AnyObject) { self.export(true); }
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
        let Workspace {
            selected,
            profiles,
            manager,
            sampler,
            statuses,
            ..
        } = &mut *state;
        let selection = selected
            .and_then(|i| Some((profiles.get(i)?, statuses.get(i)?)))
            .filter(|_| chrome.window.isVisible() && !chrome.window.isMiniaturized());
        let flow = selection.and_then(|(p, _)| manager.transport(&p.id));
        let sample = sampler.read(flow);
        if let Some((_, status)) = selection {
            let caption = if status != "Connected" {
                tr("当前未连接", "Offline")
            } else if flow.is_none() || sampler.unavailable {
                tr("暂无统计数据", "Statistics unavailable")
            } else if sample.is_none() {
                tr("正在采样…", "Sampling…")
            } else {
                tr("本次连接", "This connection")
            };
            chrome.metrics.draw(sample, caption);
        }
    }

    fn notice(&self, message: Notice) {
        self.ivars().workspace.borrow_mut().notice = message;
        self.refresh(true);
    }

    fn reveal_selection(&self) {
        let Some(chrome) = self.ivars().chrome.get() else {
            return;
        };
        let state = self.ivars().workspace.borrow();
        let Some(index) = state.selected else { return };
        let filter = chrome.query.stringValue().to_string().to_lowercase();
        let row = if profile_matches(&state.profiles[index], filter.trim()) {
            state.profiles[..index]
                .iter()
                .filter(|p| profile_matches(p, filter.trim()))
                .count()
        } else {
            chrome.query.setStringValue(&string(""));
            index
        };
        drop(state);
        self.refresh(true);
        if let Some(view) = chrome.rows.subviews().iter().nth(row) {
            view.scrollRectToVisible(view.bounds());
        }
    }

    fn toggle(&self, idx: usize) {
        let mut state = self.ivars().workspace.borrow_mut();
        let Some(profile) = state.profiles.get(idx).cloned() else {
            return;
        };
        state.bulk_requested = false;
        if running(&state.manager.status(&profile.id)) {
            state.manager.stop(&profile.id);
            state.notice = Notice::None;
        } else {
            state.notice = match state.manager.start(&profile) {
                Ok(()) => Notice::None,
                Err(e) => Notice::Error(e),
            };
        }
        drop(state);
        self.refresh(true);
    }

    fn edit(&self, idx: Option<usize>) {
        self.open_editor(|| {
            let profile =
                idx.and_then(|i| self.ivars().workspace.borrow().profiles.get(i).cloned());
            Editor::new(self, profile)
        });
    }

    fn open_editor(&self, create: impl FnOnce() -> Editor) {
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
        let editor = create();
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
        if original.and_then(|index| state.profiles.get(index)) != editor.original() {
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
            bulk_requested: false,
            sampler: Sampler::default(),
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

#[cfg(test)]
mod profile_display_tests {
    use super::*;

    #[test]
    fn background_tint_follows_the_enabled_on_switch() {
        for (key_window, enabled, state, expected) in [
            (false, true, NSControlStateValueOn, true),
            (true, true, NSControlStateValueOn, false),
            (false, false, NSControlStateValueOn, false),
            (false, true, NSControlStateValueOff, false),
            (false, true, NSControlStateValueMixed, false),
        ] {
            assert_eq!(
                InactiveSwitchTint::should_show(key_window, enabled, state),
                expected
            );
        }
    }

    #[test]
    fn all_switch_tracks_mixed_connections_and_batch_failures() {
        let partial = ["Connected".into(), "Idle".into()];
        assert!(!all_enabled(&[], true));
        assert!(!all_enabled(&partial, false));
        assert!(!all_enabled(&partial, true));
        assert!(all_enabled(
            &["Connecting".into(), "Reconnecting".into()],
            false
        ));
        assert!(all_enabled(
            &["Connected".into(), "Failed: refused".into()],
            true
        ));
        assert!(!all_enabled(&["Failed: refused".into()], true));
    }

    #[test]
    fn status_dot_turns_green_only_after_confirmation() {
        for status in ["Idle", "Connecting"] {
            assert_eq!(status_color(status), NSColor::systemGrayColor());
        }
        assert_eq!(status_color("Reconnecting"), NSColor::systemRedColor());
        assert_eq!(status_color("Connected"), NSColor::systemGreenColor());
        assert_eq!(
            status_color("Failed: setup timed out"),
            NSColor::systemRedColor()
        );
    }

    #[test]
    fn configured_rows_keep_ipv6_and_auto_ports_in_their_columns() {
        let mut rule = Forward {
            kind: ForwardKind::Remote,
            bind: "::1".into(),
            port: 0,
            target: "[fd00::2]".into(),
            target_port: 443,
        };
        assert_eq!(
            forward_label(&rule),
            format!(
                "{}\t[::1]:{}\t→ [fd00::2]:443",
                tr("远程", "Remote"),
                tr("自动", "auto")
            )
        );
        rule.kind = ForwardKind::Dynamic;
        rule.port = 1080;
        assert_eq!(forward_label(&rule), "SOCKS\t[::1]:1080");
    }
}
