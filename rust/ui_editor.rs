use super::*;
use crate::i18n::{self, Lang, lang, tr};
use std::ops::Deref;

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

type TextPair = (&'static str, &'static str);

struct FormField {
    input: Object<NSTextField>,
    caption: Object<NSTextField>,
    title: TextPair,
    hint: TextPair,
}

impl FormField {
    fn relocalize(&self) {
        let title = string(tr(self.title.0, self.title.1));
        self.caption.setStringValue(&title);
        self.input.setAccessibilityLabel(Some(&title));
        self.input
            .setPlaceholderString(Some(&string(tr(self.hint.0, self.hint.1))));
    }
}

impl Deref for FormField {
    type Target = NSTextField;

    fn deref(&self) -> &Self::Target {
        &self.input
    }
}

fn field(
    parent: &NSView,
    title: TextPair,
    value: &str,
    hint: TextPair,
    x: f64,
    y: f64,
    width: f64,
) -> FormField {
    let caption = label(parent, "", rect(x, y + 29., width, 18.), 12., true);
    muted(&caption);
    let input = NSTextField::textFieldWithString(&string(value), parent.mtm());
    input.setFrame(rect(x, y, width, 26.));
    add(parent, &input);
    FormField {
        input,
        caption,
        title,
        hint,
    }
}

#[derive(Debug, Clone)]
enum FormError {
    Validation { zh: String, en: String },
    External(String),
}

impl FormError {
    fn validation(zh: impl Into<String>, en: impl Into<String>) -> Self {
        Self::Validation {
            zh: zh.into(),
            en: en.into(),
        }
    }

    fn text(&self, language: Lang) -> String {
        match self {
            Self::Validation { zh, en } => match language {
                Lang::Zh => zh.clone(),
                Lang::En => en.clone(),
            },
            Self::External(message) => i18n::error_text(message, language),
        }
    }
}

fn checkbox(parent: &NSView, on: bool, frame: NSRect) -> Object<NSButton> {
    let button =
        unsafe { NSButton::checkboxWithTitle_target_action(&string(""), None, None, parent.mtm()) };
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
    let box_view = rounded_fill(parent, frame, radius, fill);
    box_view.setBorderWidth(1.);
    box_view.setBorderColor(border);
    box_view
}

fn split_destination(address: &str) -> Result<(&str, &str), FormError> {
    let address = address.trim();
    let (user, host) = match address.rsplit_once('@') {
        Some((user, host)) if model::valid_user(user) => (user, host),
        Some(_) => {
            return Err(FormError::validation(
                "SSH 用户名无效。请填写 用户@主机，或只填主机。",
                "Invalid SSH username. Enter user@host or a host name.",
            ));
        }
        None => ("", address),
    };
    if !model::valid_host(host) {
        return Err(FormError::validation(
            "请填写有效的 SSH 主机名、IP 地址或配置别名。端口可在高级设置中填写。",
            "Enter an SSH host, IP address or alias. Set the port under Advanced.",
        ));
    }
    Ok((user, host))
}

enum EditorMode {
    New,
    Edit,
    Duplicate { needs_credential: bool },
}

fn duplicate_seed(mut source: Profile, language: Lang) -> (Profile, EditorMode) {
    source.id = model::fresh_id();
    source.name.push_str(language.choose(" 副本", " Copy"));
    let needs_credential = source.credential.take().is_some();
    (source, EditorMode::Duplicate { needs_credential })
}

pub(super) struct Editor {
    pub(super) window: Object<NSWindow>,
    mode: EditorMode,
    seed: Profile,
    header: Object<NSView>,
    card: Object<NSBox>,
    pages: Object<NSSegmentedControl>,
    basic: Object<NSView>,
    options: Object<NSView>,
    heading: Object<NSTextField>,
    cancel: Object<NSButton>,
    save: Object<NSButton>,
    address: FormField,
    name: FormField,
    pub(super) rules: RuleList,
    advanced: Advanced,
    error: Object<NSTextField>,
    last_error: RefCell<Option<FormError>>,
}

impl Editor {
    pub(super) fn new(d: &Delegate, original: Option<Profile>) -> Self {
        let (seed, mode) = match original {
            Some(profile) => (profile, EditorMode::Edit),
            None => (
                Profile {
                    forwards: Vec::new(),
                    ..Profile::default()
                },
                EditorMode::New,
            ),
        };
        Self::build(d, seed, mode)
    }

    pub(super) fn duplicate(d: &Delegate, source: Profile) -> Self {
        let (seed, mode) = duplicate_seed(source, lang());
        Self::build(d, seed, mode)
    }

    fn build(d: &Delegate, seed: Profile, mode: EditorMode) -> Self {
        let mtm = d.mtm();
        let window = make_window(mtm, "", WIDTH, HEADER + BASIC_HEIGHT + FOOTER);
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
        let heading = label(&header, "", rect(75., 17., 240., 34.), 24., true);
        let segments = objc2_foundation::NSArray::from_retained_slice(&[string(""), string("")]);
        let pages = unsafe {
            NSSegmentedControl::segmentedControlWithLabels_trackingMode_target_action(
                &segments,
                NSSegmentSwitchTracking::SelectOne,
                Some(d),
                Some(sel!(editorPage:)),
                mtm,
            )
        };
        pages.setFrame(rect(WIDTH - 200., 20., 178., 28.));
        pages.setWidth_forSegment(84., 0);
        pages.setWidth_forSegment(84., 1);
        pages.setSelectedSegment(0);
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
            ("SSH 地址", "SSH address"),
            &destination,
            ("用户名@主机 或 SSH 别名", "user@host or SSH alias"),
            24.,
            190.,
            300.,
        );
        let name = field(
            &basic,
            ("名称（可选）", "Name (optional)"),
            &seed.name,
            ("默认使用主机名", "Defaults to host name"),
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
        let cancel = action(
            &root,
            d,
            "",
            sel!(cancelEditor:),
            rect(WIDTH - 218., 15., 88., 34.),
        );
        cancel.setKeyEquivalent(&string("\x1b"));
        let save = action(
            &root,
            d,
            "",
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
        window.setInitialFirstResponder(Some(&*address));
        let editor = Self {
            window,
            mode,
            heading,
            save,
            cancel,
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
            last_error: RefCell::default(),
        };
        editor.relocalize();
        editor
    }

    pub(super) fn relocalize(&self) {
        let title = string(match self.mode {
            EditorMode::New => tr("新建隧道", "New Tunnel"),
            EditorMode::Edit => tr("编辑隧道", "Edit Tunnel"),
            EditorMode::Duplicate { .. } => tr("复制隧道", "Duplicate Tunnel"),
        });
        self.window.setTitle(&title);
        self.heading.setStringValue(&title);
        self.pages
            .setLabel_forSegment(&string(tr("常规", "General")), 0);
        self.pages
            .setLabel_forSegment(&string(tr("高级", "Advanced")), 1);
        self.pages
            .setAccessibilityLabel(Some(&string(tr("编辑器设置页", "Editor settings"))));
        self.cancel.setTitle(&string(tr("取消", "Cancel")));
        self.save.setTitle(&string(tr("保存", "Save")));
        self.address.relocalize();
        self.name.relocalize();
        self.advanced.relocalize(&self.seed);
        self.rules.relocalize();
        self.update_error_text();
    }

    pub(super) fn show_error(&self, message: &str) {
        let mut error = self.last_error.borrow_mut();
        if error.is_none() {
            *error = Some(FormError::External(message.to_owned()));
        }
        drop(error);
        self.update_error_text();
    }

    fn update_error_text(&self) {
        if let Some(error) = self.last_error.borrow().as_ref() {
            self.error.setTextColor(Some(&NSColor::systemRedColor()));
            self.error.setStringValue(&string(&error.text(lang())));
        } else if matches!(
            self.mode,
            EditorMode::Duplicate {
                needs_credential: true
            }
        ) {
            muted(&self.error);
            self.error.setStringValue(&string(tr(
                "如需密码或私钥口令，请在「高级」中为副本填写。",
                "If this copy needs a password or key passphrase, enter it under Advanced.",
            )));
        } else {
            self.error.setStringValue(&string(""));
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

    pub(super) fn original(&self) -> Option<&Profile> {
        matches!(self.mode, EditorMode::Edit).then_some(&self.seed)
    }

    pub(super) fn profile(&self) -> Result<Profile, String> {
        let result = self.read_profile();
        *self.last_error.borrow_mut() = result.as_ref().err().cloned();
        result.map_err(|error| error.text(lang()))
    }

    fn read_profile(&self) -> Result<Profile, FormError> {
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
            return Err(FormError::validation(
                "名称不能包含换行或制表符。",
                "The name cannot contain tabs or line breaks.",
            ));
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
                return Err(FormError::validation(
                    "请先取消解除凭据引用，再输入新密码。",
                    "Deselect “Unlink saved credential” before entering a new password.",
                ));
            }
            p.credential = None;
        } else if let Some(original) = self.original()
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
                return Err(FormError::validation(
                    "连接目标已更改。请重新输入密码或口令，或勾选「解除凭据引用」。",
                    "Connection details changed. Enter the password or passphrase again, or select “Unlink saved credential”.",
                ));
            }
            p.credential = None;
        }
        p.validate().map_err(FormError::External)?;
        Ok(p)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn duplicate_preserves_settings_with_independent_identity_and_credentials() {
        let source = Profile {
            name: "Database".into(),
            host: "db".into(),
            user: "alice".into(),
            port: Some(2222),
            identity: "~/.ssh/db".into(),
            jump: "bastion".into(),
            auto_start: true,
            auto_reconnect: false,
            max_retries: 5,
            strict_host_key: false,
            tags: vec!["work".into()],
            credential: Some("saved-account".into()),
            ..Profile::default()
        };
        let (copy, mode) = duplicate_seed(source.clone(), Lang::En);
        assert!(matches!(
            mode,
            EditorMode::Duplicate {
                needs_credential: true
            }
        ));
        assert_ne!(copy.id, source.id);
        assert_eq!(
            copy,
            Profile {
                id: copy.id.clone(),
                name: "Database Copy".into(),
                credential: None,
                ..source.clone()
            }
        );
        assert!(copy.validate().is_ok());
        assert_ne!(duplicate_seed(source, Lang::En).0.id, copy.id);
    }

    #[test]
    fn duplicate_preserves_forwarding_from_a_trusted_ssh_config() {
        let source = Profile {
            name: "Dev".into(),
            host: "dev".into(),
            forwards: Vec::new(),
            config_file: Some("/trusted/config".into()),
            ..Profile::default()
        };
        let (copy, mode) = duplicate_seed(source.clone(), Lang::Zh);
        assert!(matches!(
            mode,
            EditorMode::Duplicate {
                needs_credential: false
            }
        ));
        assert_eq!(copy.name, "Dev 副本");
        assert_eq!(copy.config_file, source.config_file);
        assert!(copy.forwards.is_empty());
        assert!(copy.validate().is_ok());
    }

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
