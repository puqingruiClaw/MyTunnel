use super::*;

const ROW_HEIGHT: f64 = 36.;
const LISTEN_X: f64 = 94.;

pub(in crate::ui) struct RuleList {
    list: Object<ProfileRows>,
    rows: Vec<RuleRow>,
    title: Object<NSTextField>,
    add_button: Object<NSButton>,
    empty: Object<NSTextField>,
    headers: Vec<Object<NSTextField>>,
    imported: bool,
}

struct RuleRow {
    view: Object<NSView>,
    kind: Object<NSPopUpButton>,
    listen: Object<NSTextField>,
    target: Object<NSTextField>,
    socks: Object<NSTextField>,
    remove: Object<NSButton>,
    seed: Option<Forward>,
}

impl RuleList {
    pub(super) fn new(
        parent: &NSView,
        d: &Delegate,
        frame: NSRect,
        forwards: &[Forward],
        imported: bool,
    ) -> Self {
        let section = NSView::initWithFrame(NSView::alloc(d.mtm()), frame);
        add(parent, &section);
        let (width, height) = (frame.size.width, frame.size.height);
        let title = label(&section, "", rect(0., height - 28., 164., 25.), 17., true);
        let button = action(
            &section,
            d,
            "",
            sel!(addRule:),
            rect(width - 91., height - 30., 90., 28.),
        );
        button.setControlSize(NSControlSize::Small);
        if let Some(symbol) =
            NSImage::imageWithSystemSymbolName_accessibilityDescription(&string("plus"), None)
        {
            button.setImage(Some(&symbol));
            button.setImagePosition(NSCellImagePosition::ImageLeading);
        }
        let list_width = width - 15.;
        let target_x = target_column(list_width);
        let headers = [1., LISTEN_X, target_x]
            .into_iter()
            .map(|x| {
                let name = label(&section, "", rect(x, height - 56., 92., 18.), 11., false);
                muted(&name);
                name
            })
            .collect();
        let scroll = NSScrollView::initWithFrame(
            NSScrollView::alloc(d.mtm()),
            rect(0., 0., width, height - 57.),
        );
        scroll.setDrawsBackground(false);
        scroll.setHasVerticalScroller(true);
        scroll.setAutohidesScrollers(true);
        let list: Object<ProfileRows> = unsafe {
            msg_send![ProfileRows::alloc(d.mtm()), initWithFrame: rect(0., 0., list_width, 0.)]
        };
        scroll.setDocumentView(Some(&list));
        add(&section, &scroll);
        let empty = label(&section, "", rect(0., height - 66., width, 21.), 13., false);
        muted(&empty);
        let mut editor = Self {
            list,
            rows: Vec::new(),
            title,
            add_button: button,
            empty,
            headers,
            imported,
        };
        for rule in forwards {
            editor.push(d, Some(rule));
        }
        if forwards.is_empty() && !imported {
            editor.push(d, None);
        }
        editor.layout();
        editor
    }

    pub(super) fn relocalize(&self) {
        self.title
            .setStringValue(&string(tr("转发规则", "Forwarding rules")));
        self.add_button
            .setTitle(&string(tr("添加规则", "Add Rule")));
        for (header, title) in self.headers.iter().zip([
            tr("类型", "Type"),
            tr("监听地址", "Listen address"),
            tr("目标地址", "Destination"),
        ]) {
            header.setStringValue(&string(title));
        }
        self.empty.setStringValue(&string(if self.imported {
            tr(
                "沿用 SSH 配置文件中的转发规则",
                "Using forwarding rules from the SSH config",
            )
        } else {
            tr(
                "添加一条转发规则以继续",
                "Add a forwarding rule to continue",
            )
        }));
        for row in &self.rows {
            row.relocalize();
        }
    }

    fn push(&mut self, d: &Delegate, seed: Option<&Forward>) {
        let width = self.list.frame().size.width;
        let view = NSView::initWithFrame(NSView::alloc(d.mtm()), rect(0., 0., width, ROW_HEIGHT));
        let kind = NSPopUpButton::initWithFrame_pullsDown(
            NSPopUpButton::alloc(d.mtm()),
            rect(0., 4., 86., 29.),
            false,
        );
        for name in kind_titles() {
            kind.addItemWithTitle(&string(name));
        }
        kind.selectItemAtIndex(match seed.map(|r| r.kind) {
            Some(ForwardKind::Remote) => 1,
            Some(ForwardKind::Dynamic) => 2,
            _ => 0,
        });
        unsafe {
            kind.setTarget(Some(d));
            kind.setAction(Some(sel!(changeRuleKind:)));
        }
        add(&view, &kind);
        let target_x = target_column(width);
        let listen = address_field(
            &view,
            rect(LISTEN_X, 5., target_x - LISTEN_X - 18., 25.),
            seed.map(|r| format_endpoint(&r.bind, r.port))
                .unwrap_or_default(),
        );
        let target_rect = rect(target_x, 5., width - target_x - 32., 25.);
        let target = address_field(
            &view,
            target_rect,
            seed.filter(|r| !r.target.is_empty())
                .map(|r| format_endpoint(&r.target, r.target_port))
                .unwrap_or_default(),
        );
        let socks = label(&view, "", target_rect, 12., false);
        muted(&socks);
        let remove = action(
            &view,
            d,
            "−",
            sel!(removeRule:),
            rect(width - 27., 4., 27., 28.),
        );
        remove.setBordered(false);
        if let Some(symbol) = NSImage::imageWithSystemSymbolName_accessibilityDescription(
            &string("minus.circle"),
            None,
        ) {
            remove.setImage(Some(&symbol));
            remove.setImagePosition(NSCellImagePosition::ImageOnly);
            remove.setContentTintColor(Some(&NSColor::secondaryLabelColor()));
        }
        add(&self.list, &view);
        let row = RuleRow {
            view,
            kind,
            listen,
            target,
            socks,
            remove,
            seed: seed.cloned(),
        };
        row.relocalize();
        row.sync_kind();
        self.rows.push(row);
    }

    fn layout(&self) {
        let has_rows = !self.rows.is_empty();
        self.empty.setHidden(has_rows);
        for header in &self.headers {
            header.setHidden(!has_rows);
        }
        for (index, row) in self.rows.iter().enumerate() {
            row.view
                .setFrameOrigin(NSPoint::new(0., index as f64 * ROW_HEIGHT));
            row.kind.setTag(index as isize);
            row.remove.setTag(index as isize);
        }
        self.list.setFrameSize(NSSize::new(
            self.list.frame().size.width,
            self.rows.len() as f64 * ROW_HEIGHT,
        ));
    }

    pub(in crate::ui) fn add(&mut self, d: &Delegate) {
        self.push(d, None);
        self.layout();
        if let Some(row) = self.rows.last() {
            self.list.scrollRectToVisible(row.view.frame());
            if let Some(window) = row.view.window() {
                window.makeFirstResponder(Some(&row.listen));
            }
        }
    }

    pub(in crate::ui) fn remove(&mut self, sender: &NSButton) {
        let Ok(index) = usize::try_from(sender.tag()) else {
            return;
        };
        if index < self.rows.len() {
            self.rows.remove(index).view.removeFromSuperview();
            self.layout();
        }
    }

    pub(in crate::ui) fn kind_changed(&self, sender: &NSPopUpButton) {
        if let Some(row) = self.rows.get(sender.tag() as usize) {
            row.sync_kind();
        }
    }

    pub(super) fn forwards(&self) -> Result<Vec<Forward>, FormError> {
        if self.rows.is_empty() && !self.imported {
            return Err(FormError::validation(
                "请添加一条转发规则。",
                "Add a forwarding rule.",
            ));
        }
        self.rows
            .iter()
            .enumerate()
            .map(|(i, row)| {
                compose_forward(
                    row.selected_kind(),
                    &row.listen.stringValue().to_string(),
                    &row.target.stringValue().to_string(),
                    row.seed.as_ref(),
                )
                .map_err(|reason| {
                    let n = i + 1;
                    FormError::validation(
                        format!("第 {n} 条规则，{}", reason.text(Lang::Zh)),
                        format!("Rule {n}: {}", reason.text(Lang::En)),
                    )
                })
            })
            .collect()
    }
}

fn target_column(width: f64) -> f64 {
    (LISTEN_X + width - 32.) / 2. + 9.
}

fn kind_titles() -> [&'static str; 3] {
    [tr("本地", "Local"), tr("远程", "Remote"), "SOCKS"]
}

impl RuleRow {
    fn relocalize(&self) {
        for (index, title) in kind_titles().into_iter().enumerate() {
            if let Some(item) = self.kind.itemAtIndex(index as isize) {
                item.setTitle(&string(title));
            }
        }
        self.kind.synchronizeTitleAndSelectedItem();
        let kind_label = string(tr("转发类型", "Forwarding type"));
        self.kind.setAccessibilityLabel(Some(&kind_label));
        self.kind.setToolTip(Some(&string(tr(
            "选择本地、远程或动态 SOCKS 转发",
            "Choose local, remote or dynamic SOCKS forwarding",
        ))));
        for (field, hint, description) in [
            (
                &self.listen,
                tr("如 8080", "e.g. 8080"),
                tr(
                    "监听地址和端口（只填端口时使用 127.0.0.1）",
                    "Listen address and port (port alone uses 127.0.0.1)",
                ),
            ),
            (
                &self.target,
                tr("如 localhost:80", "e.g. localhost:80"),
                tr(
                    "目标地址和端口（只填端口时使用 localhost）",
                    "Destination address and port (port alone uses localhost)",
                ),
            ),
        ] {
            field.setPlaceholderString(Some(&string(hint)));
            field.setToolTip(Some(&string(description)));
            field.setAccessibilityLabel(Some(&string(description)));
        }
        self.socks.setStringValue(&string(tr(
            "由 SOCKS 客户端指定",
            "Set by the SOCKS client",
        )));
        let remove = string(tr("移除这条转发规则", "Remove this forwarding rule"));
        self.remove.setAccessibilityLabel(Some(&remove));
        self.remove.setToolTip(Some(&remove));
    }

    fn selected_kind(&self) -> ForwardKind {
        match self.kind.indexOfSelectedItem() {
            1 => ForwardKind::Remote,
            2 => ForwardKind::Dynamic,
            _ => ForwardKind::Local,
        }
    }

    fn sync_kind(&self) {
        let dynamic = self.selected_kind() == ForwardKind::Dynamic;
        self.target.setHidden(dynamic);
        self.socks.setHidden(!dynamic);
    }
}

fn address_field(parent: &NSView, frame: NSRect, value: String) -> Object<NSTextField> {
    let field = NSTextField::textFieldWithString(&string(&value), parent.mtm());
    field.setFrame(frame);
    field.setFont(Some(&NSFont::monospacedSystemFontOfSize_weight(12., 0.)));
    add(parent, &field);
    field
}

fn format_endpoint(host: &str, port: u16) -> String {
    if host.contains(':') && !host.starts_with('[') {
        format!("[{host}]:{port}")
    } else {
        format!("{host}:{port}")
    }
}

fn parse_endpoint(
    value: &str,
    original: Option<&str>,
    listener: bool,
    allow_zero: bool,
) -> Result<(String, u16), FormError> {
    let (zh, en) = if listener {
        ("监听地址", "Listen address")
    } else {
        ("目标地址", "Destination")
    };
    let issue = |zh_reason: &str, en_reason: &str| {
        FormError::validation(format!("{zh}{zh_reason}"), format!("{en}: {en_reason}"))
    };
    let value = value.trim();
    let (host, port) = if !value.is_empty() && value.bytes().all(|b| b.is_ascii_digit()) {
        (if listener { "127.0.0.1" } else { "localhost" }, value)
    } else {
        value.rsplit_once(':').ok_or_else(|| {
            issue(
                "须填写端口或完整的主机和端口。",
                "enter a port or host:port.",
            )
        })?
    };
    let host = if host.contains(':') {
        host.strip_prefix('[')
            .and_then(|h| h.strip_suffix(']'))
            .ok_or_else(|| {
                issue(
                    "中的 IPv6 地址须使用方括号，如 [::1]:8282。",
                    "wrap IPv6 addresses in brackets, e.g. [::1]:8282.",
                )
            })?
    } else {
        host
    };
    if host.contains(['[', ']']) || !(model::valid_host(host) || listener && host == "*") {
        return Err(issue(
            "中的主机名或 IP 地址无效。",
            "invalid host name or IP address.",
        ));
    }
    let port: u16 = port
        .parse()
        .map_err(|_| issue("中的端口无效。", "invalid port."))?;
    if port == 0 && !allow_zero {
        return Err(issue(
            "中的端口须为 1 至 65535。",
            "use a port from 1 to 65535.",
        ));
    }
    // Preserve the stored spelling (including brackets) when only the port changes.
    let saved = original.filter(|s| s.trim_start_matches('[').trim_end_matches(']') == host);
    Ok((saved.unwrap_or(host).to_owned(), port))
}

fn compose_forward(
    kind: ForwardKind,
    listen: &str,
    target: &str,
    seed: Option<&Forward>,
) -> Result<Forward, FormError> {
    let (bind, port) = parse_endpoint(
        listen,
        seed.map(|r| r.bind.as_str()),
        true,
        kind != ForwardKind::Dynamic,
    )?;
    let (target, target_port) = if kind == ForwardKind::Dynamic {
        // Imported dynamic rules may retain an unused destination. Keep that metadata
        // on an untouched rule, while newly switched SOCKS rules need no destination.
        seed.filter(|s| s.kind == kind)
            .map(|s| (s.target.clone(), s.target_port))
            .unwrap_or_default()
    } else {
        parse_endpoint(target, seed.map(|r| r.target.as_str()), false, false)?
    };
    Ok(Forward {
        kind,
        bind,
        port,
        target,
        target_port,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn editable_endpoints_round_trip_existing_rules() {
        for (kind, bind, port, target, target_port) in [
            (ForwardKind::Local, "127.0.0.1", 8282, "localhost", 8282),
            (ForwardKind::Remote, "*", 0, "::1", 22),
            (ForwardKind::Local, "[fe80::1%en0]", 0, "[::1]", 443),
            (ForwardKind::Dynamic, "::1", 1080, "", 0),
            (ForwardKind::Dynamic, "localhost", 1080, "unused", 443),
        ] {
            let seed = Forward {
                kind,
                bind: bind.into(),
                port,
                target: target.into(),
                target_port,
            };
            assert_eq!(
                compose_forward(
                    kind,
                    &format_endpoint(bind, port),
                    &format_endpoint(target, target_port),
                    Some(&seed)
                )
                .unwrap(),
                seed
            );
        }
        assert_eq!(format_endpoint("::1", 82), "[::1]:82");
        assert_eq!(
            parse_endpoint("[::1]:22", None, false, false).unwrap(),
            ("::1".into(), 22)
        );
        assert_eq!(
            compose_forward(ForwardKind::Dynamic, "*:1080", "", None)
                .unwrap()
                .target_port,
            0
        );
        assert_eq!(
            compose_forward(ForwardKind::Local, "8282", "8282", None).unwrap(),
            Forward {
                kind: ForwardKind::Local,
                bind: "127.0.0.1".into(),
                port: 8282,
                target: "localhost".into(),
                target_port: 8282
            }
        );
    }

    #[test]
    fn invalid_or_ambiguous_endpoints_report_the_field() {
        for invalid in [
            "",
            "::1:8080",
            "host",
            ":8282",
            "bad host:12",
            "[host]:12",
            "[[::1]]:22",
            "host:65536",
            "host:-1",
        ] {
            assert!(
                compose_forward(ForwardKind::Local, invalid, "localhost:22", None)
                    .unwrap_err()
                    .text(Lang::Zh)
                    .contains("监听地址"),
                "{invalid}"
            );
        }
        assert!(
            compose_forward(ForwardKind::Remote, "*:0", "localhost:0", None)
                .unwrap_err()
                .text(Lang::En)
                .contains("Destination")
        );
        assert!(compose_forward(ForwardKind::Local, "localhost:0", "*:22", None).is_err());
        assert!(compose_forward(ForwardKind::Dynamic, "localhost:0", "", None).is_err());
    }
}
