use super::*;

#[path = "ui_editor_advanced.rs"]
mod advanced;
#[path = "ui_editor_rules.rs"]
mod rules;

use advanced::Advanced;
use rules::RuleList;

const WIDTH: f64 = 628.;
const CARD_WIDTH: f64 = 588.;
const FOOTER: f64 = 68.;
const HEADER: f64 = 68.;
const BASIC_HEIGHT: f64 = 254.;
const ADVANCED_HEIGHT: f64 = 350.;

fn field(
    parent: &NSView,
    name: &str,
    value: &str,
    hint: &str,
    x: f64,
    y: f64,
    width: f64,
) -> Object<NSTextField> {
    let caption = label(parent, name, rect(x, y + 29., width, 18.), 12., true);
    muted(&caption);
    let field = NSTextField::textFieldWithString(&string(value), parent.mtm());
    field.setFrame(rect(x, y, width, 26.));
    field.setAccessibilityLabel(Some(&string(name)));
    field.setPlaceholderString(Some(&string(hint)));
    add(parent, &field);
    field
}

fn checkbox(parent: &NSView, title: &str, on: bool, frame: NSRect) -> Object<NSButton> {
    let button = unsafe {
        NSButton::checkboxWithTitle_target_action(&string(title), None, None, parent.mtm())
    };
    button.setState(if on { 1 } else { 0 });
    button.setFrame(frame);
    add(parent, &button);
    button
}

fn text(f: &NSTextField) -> String {
    f.stringValue().to_string().trim().to_owned()
}

fn surface(
    parent: &NSView,
    frame: NSRect,
    radius: f64,
    fill: &NSColor,
    border: &NSColor,
) -> Object<NSBox> {
    let box_view = NSBox::initWithFrame(NSBox::alloc(parent.mtm()), frame);
    box_view.setBoxType(NSBoxType::Custom);
    box_view.setTitlePosition(NSTitlePosition::NoTitle);
    box_view.setCornerRadius(radius);
    box_view.setBorderWidth(1.);
    box_view.setBorderColor(border);
    box_view.setFillColor(fill);
    box_view.setAccessibilityElement(false);
    add(parent, &box_view);
    box_view
}

fn split_destination(address: &str) -> Result<(&str, &str), String> {
    let address = address.trim();
    let (user, host) = match address.rsplit_once('@') {
        Some((user, host)) if model::valid_user(user) => (user, host),
        Some(_) => return Err("SSH 用户名无效。请填写 用户@主机，或只填主机。".into()),
        None => ("", address),
    };
    if !model::valid_host(host) {
        return Err("请填写有效的 SSH 主机名、IP 地址或配置别名。端口可在高级设置中填写。".into());
    }
    Ok((user, host))
}

pub(super) struct Editor {
    pub(super) window: Object<NSWindow>,
    pub(super) original: Option<Profile>,
    seed: Profile,
    header: Object<NSView>,
    card: Object<NSBox>,
    pages: Object<NSSegmentedControl>,
    basic: Object<NSView>,
    options: Object<NSView>,
    address: Object<NSTextField>,
    name: Object<NSTextField>,
    pub(super) rules: RuleList,
    advanced: Advanced,
    pub(super) error: Object<NSTextField>,
}

impl Editor {
    pub(super) fn new(d: &Delegate, original: Option<Profile>) -> Self {
        let mtm = d.mtm();
        let seed = original.clone().unwrap_or_else(|| Profile {
            forwards: Vec::new(),
            ..Profile::default()
        });
        let title = if original.is_some() {
            "编辑隧道"
        } else {
            "新建隧道"
        };
        let window = make_window(mtm, title, WIDTH, HEADER + BASIC_HEIGHT + FOOTER);
        window.setTitleVisibility(NSWindowTitleVisibility::Hidden);
        window.setTitlebarAppearsTransparent(true);
        let root = window.contentView().expect("editor content view");
        let header = NSView::initWithFrame(
            NSView::alloc(mtm),
            rect(0., FOOTER + BASIC_HEIGHT, WIDTH, HEADER),
        );
        add(&root, &header);

        let ink = NSColor::colorWithSRGBRed_green_blue_alpha(0.10, 0.20, 0.22, 1.);
        surface(&header, rect(24., 16., 38., 38.), 11., &ink, &ink);
        if let Some(image) = NSImage::imageWithSystemSymbolName_accessibilityDescription(
            &string("arrow.left.arrow.right"),
            None,
        ) {
            let symbol = NSImageView::imageViewWithImage(&image, mtm);
            symbol.setFrame(rect(31., 23., 24., 24.));
            symbol.setImageScaling(NSImageScaling::ScaleProportionallyUpOrDown);
            symbol.setContentTintColor(Some(&NSColor::colorWithSRGBRed_green_blue_alpha(
                0.67, 0.91, 0.85, 1.,
            )));
            symbol.setAccessibilityElement(false);
            add(&header, &symbol);
        }
        label(&header, title, rect(75., 17., 240., 34.), 24., true);
        let segments =
            objc2_foundation::NSArray::from_retained_slice(&[string("常规"), string("高级")]);
        let pages = unsafe {
            NSSegmentedControl::segmentedControlWithLabels_trackingMode_target_action(
                &segments,
                NSSegmentSwitchTracking::SelectOne,
                Some(d),
                Some(sel!(editorPage:)),
                mtm,
            )
        };
        pages.setFrame(rect(WIDTH - 166., 20., 144., 28.));
        pages.setWidth_forSegment(67., 0);
        pages.setWidth_forSegment(67., 1);
        pages.setSelectedSegment(0);
        pages.setAccessibilityLabel(Some(&string("编辑器设置页")));
        add(&header, &pages);

        let card_frame = rect(20., FOOTER, CARD_WIDTH, BASIC_HEIGHT);
        let card = surface(
            &root,
            card_frame,
            13.,
            &NSColor::controlBackgroundColor(),
            &NSColor::separatorColor(),
        );
        let basic = NSView::initWithFrame(NSView::alloc(mtm), card_frame);
        let options = NSView::initWithFrame(
            NSView::alloc(mtm),
            rect(20., FOOTER, CARD_WIDTH, ADVANCED_HEIGHT),
        );
        options.setHidden(true);
        add(&root, &basic);
        add(&root, &options);

        let destination = if seed.user.is_empty() {
            seed.host.clone()
        } else {
            format!("{}@{}", seed.user, seed.host)
        };
        let address = field(
            &basic,
            "SSH 地址",
            &destination,
            "用户名@主机 或 SSH 别名",
            24.,
            190.,
            300.,
        );
        let name = field(
            &basic,
            "名称（可选）",
            &seed.name,
            "默认使用主机名",
            342.,
            190.,
            222.,
        );
        let divider = NSBox::initWithFrame(NSBox::alloc(mtm), rect(24., 170., 540., 1.));
        divider.setBoxType(NSBoxType::Separator);
        add(&basic, &divider);
        let rules = RuleList::new(
            &basic,
            d,
            rect(24., 12., 540., 150.),
            &seed.forwards,
            seed.config_file.is_some(),
        );
        let advanced = Advanced::new(&options, &seed);

        let error = label(&root, "", rect(23., 8., 379., 49.), 12., false);
        error.setTextColor(Some(&NSColor::systemRedColor()));
        let cancel = action(
            &root,
            d,
            "取消",
            sel!(cancelEditor:),
            rect(WIDTH - 218., 15., 88., 34.),
        );
        cancel.setKeyEquivalent(&string("\x1b"));
        let save = action(
            &root,
            d,
            "保存",
            sel!(saveEditor:),
            rect(WIDTH - 126., 15., 106., 34.),
        );
        save.setBezelColor(Some(&NSColor::controlAccentColor()));
        save.setKeyEquivalent(&string("\r"));
        window.setDefaultButtonCell(
            save.cell()
                .as_deref()
                .and_then(|cell| cell.downcast_ref::<NSButtonCell>()),
        );
        window.setInitialFirstResponder(Some(&address));
        Self {
            window,
            original,
            seed,
            header,
            card,
            pages,
            basic,
            options,
            address,
            name,
            rules,
            advanced,
            error,
        }
    }

    pub(super) fn show_advanced(&self, advanced: bool) {
        if self.basic.isHidden() == advanced {
            return;
        }
        self.window.makeFirstResponder(Some(&self.pages));
        self.pages.setSelectedSegment(if advanced { 1 } else { 0 });
        let height = if advanced {
            ADVANCED_HEIGHT
        } else {
            BASIC_HEIGHT
        };
        let old = self.window.frame();
        let mut frame =
            self.window
                .frameRectForContentRect(rect(0., 0., WIDTH, HEADER + height + FOOTER));
        frame.origin = NSPoint::new(
            old.origin.x,
            old.origin.y + old.size.height - frame.size.height,
        );
        self.window.setFrame_display(frame, false);
        self.header
            .setFrameOrigin(NSPoint::new(0., FOOTER + height));
        self.card.setFrame(rect(20., FOOTER, CARD_WIDTH, height));
        self.basic.setHidden(advanced);
        self.options.setHidden(!advanced);
        self.window.recalculateKeyViewLoop();
        self.window.displayIfNeeded();
    }

    pub(super) fn secret(&self) -> &NSSecureTextField {
        &self.advanced.secret
    }

    pub(super) fn profile(&self) -> Result<Profile, String> {
        let address = text(&self.address);
        let (user, host) =
            split_destination(&address).inspect_err(|_| self.show_advanced(false))?;
        let mut p = self.seed.clone();
        p.user = user.into();
        p.host = host.into();
        let name = self.name.stringValue().to_string();
        if name.trim().is_empty() {
            p.name = p.host.clone();
        } else if name != p.name {
            p.name = name.trim().into();
        }
        if p.name.chars().any(char::is_control) {
            self.show_advanced(false);
            return Err("名称不能包含换行或制表符。".into());
        }
        p.forwards = self
            .rules
            .forwards()
            .inspect_err(|_| self.show_advanced(false))?;
        self.advanced
            .apply(&mut p)
            .inspect_err(|_| self.show_advanced(true))?;
        if self.advanced.clear_secret.state() == 1 {
            if !self.secret().stringValue().is_empty() {
                self.show_advanced(true);
                return Err("请先取消解除凭据引用，再输入新密码。".into());
            }
            p.credential = None;
        } else if let Some(original) = &self.original
            && original.credential.is_some()
            && (p.host != original.host
                || p.user != original.user
                || p.port != original.port
                || p.identity != original.identity
                || p.jump != original.jump
                || p.config_file != original.config_file)
        {
            if self.secret().stringValue().is_empty() {
                self.show_advanced(true);
                return Err(
                    "连接目标已更改。请重新输入密码或口令，或勾选「解除凭据引用」。".into(),
                );
            }
            p.credential = None;
        }
        p.validate()?;
        Ok(p)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ssh_address_preserves_aliases_ipv6_and_usernames() {
        assert_eq!(split_destination(" alias ").unwrap(), ("", "alias"));
        assert_eq!(split_destination("user@[::1]").unwrap(), ("user", "[::1]"));
        assert_eq!(
            split_destination("u@realm@fe80::1%en0").unwrap(),
            ("u@realm", "fe80::1%en0")
        );
        for bad in ["@host", "user@", "host:22", "ssh host", "-oOption"] {
            assert!(split_destination(bad).is_err());
        }
    }
}
