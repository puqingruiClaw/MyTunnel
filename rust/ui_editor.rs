use super::*;

fn field(
    parent: &NSView,
    name: &str,
    value: &str,
    hint: &str,
    x: f64,
    y: f64,
    width: f64,
) -> Object<NSTextField> {
    muted(&label(
        parent,
        name,
        rect(x, y + 27., width, 18.),
        12.,
        false,
    ));
    let field = NSTextField::textFieldWithString(&string(value), parent.mtm());
    field.setFrame(rect(x, y, width, 24.));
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

pub(super) struct Editor {
    pub(super) window: Object<NSWindow>,
    pub(super) original: Option<Profile>,
    seed: Profile,
    name: Object<NSTextField>,
    host: Object<NSTextField>,
    user: Object<NSTextField>,
    port: Object<NSTextField>,
    identity: Object<NSTextField>,
    jump: Object<NSTextField>,
    tags: Object<NSTextField>,
    pub(super) secret: Object<NSSecureTextField>,
    clear_secret: Object<NSButton>,
    rules: Object<NSTextView>,
    kind: Object<NSPopUpButton>,
    reconnect: Object<NSButton>,
    autostart: Object<NSButton>,
    strict: Object<NSButton>,
    retries: Object<NSTextField>,
    pub(super) error: Object<NSTextField>,
}

impl Editor {
    pub(super) fn new(d: &Delegate, original: Option<Profile>) -> Self {
        let mtm = d.mtm();
        let seed = original.clone().unwrap_or_default();
        let title = if original.is_some() {
            "编辑隧道"
        } else {
            "新建隧道"
        };
        let window = make_window(mtm, title, 660., 596.);
        let root = window.contentView().expect("window content view");
        let name = field(
            &root,
            "名称",
            &seed.name,
            "例如：开发数据库",
            25.,
            537.,
            220.,
        );
        let host = field(
            &root,
            "SSH 主机或配置别名",
            &seed.host,
            "bastion.example.com",
            263.,
            537.,
            270.,
        );
        let port = field(
            &root,
            "SSH 端口",
            &seed.port.map(|p| p.to_string()).unwrap_or_default(),
            "默认",
            550.,
            537.,
            83.,
        );
        let user = field(
            &root,
            "SSH 用户",
            &seed.user,
            "使用 SSH 配置",
            25.,
            479.,
            220.,
        );
        let jump = field(
            &root,
            "跳板链（可选）",
            &seed.jump,
            "jump1,jump2",
            263.,
            479.,
            370.,
        );
        let identity = field(
            &root,
            "私钥路径（可选）",
            &seed.identity,
            "~/.ssh/id_ed25519",
            25.,
            421.,
            315.,
        );
        muted(&label(
            &root,
            "密码或私钥口令",
            rect(357., 449., 146., 18.),
            12.,
            false,
        ));
        let clear_secret = checkbox(&root, "解除凭据引用", false, rect(510., 447., 126., 22.));
        clear_secret.setHidden(seed.credential.is_none());
        let secret = NSSecureTextField::initWithFrame(
            NSSecureTextField::alloc(mtm),
            rect(357., 421., 276., 24.),
        );
        secret.setPlaceholderString(Some(&string(if seed.credential.is_some() {
            "已保存 · 留空沿用"
        } else {
            "可留空，使用 SSH agent 或密钥"
        })));
        add(&root, &secret);

        label(&root, "转发规则", rect(25., 373., 160., 24.), 16., true);
        let kind = NSPopUpButton::initWithFrame_pullsDown(
            NSPopUpButton::alloc(mtm),
            rect(322., 372., 172., 29.),
            false,
        );
        for title in ["本地转发（L）", "远程转发（R）", "动态转发（D）"] {
            kind.addItemWithTitle(&string(title));
        }
        add(&root, &kind);
        action(
            &root,
            d,
            "插入规则",
            sel!(addRule:),
            rect(503., 371., 134., 30.),
        );
        muted(&label(
            &root,
            "每行：类型  监听地址  端口  目标主机  端口。动态转发只填前三项。",
            rect(25., 344., 606., 21.),
            12.,
            false,
        ));
        let scroll =
            NSScrollView::initWithFrame(NSScrollView::alloc(mtm), rect(25., 246., 608., 94.));
        scroll.setHasVerticalScroller(true);
        scroll.setAutohidesScrollers(true);
        scroll.setBorderType(NSBorderType::BezelBorder);
        let rules = NSTextView::initWithFrame(NSTextView::alloc(mtm), rect(0., 0., 588., 90.));
        rules.setRichText(false);
        rules.setAllowsUndo(true);
        rules.setAutomaticQuoteSubstitutionEnabled(false);
        rules.setAutomaticDashSubstitutionEnabled(false);
        rules.setVerticallyResizable(true);
        rules.setFont(Some(&NSFont::monospacedSystemFontOfSize_weight(13., 0.)));
        rules.setTextContainerInset(NSSize::new(5., 5.));
        let lines = seed
            .forwards
            .iter()
            .map(format_rule)
            .collect::<Vec<_>>()
            .join("\n");
        rules.setString(&string(&lines));
        scroll.setDocumentView(Some(&rules));
        add(&root, &scroll);

        let tags = field(
            &root,
            "标签（逗号分隔）",
            &seed.tags.join(", "),
            "开发，数据库",
            25.,
            185.,
            365.,
        );
        let retries = field(
            &root,
            "最大重试次数（0 为无限）",
            &seed.max_retries.to_string(),
            "0",
            407.,
            185.,
            226.,
        );
        let reconnect = checkbox(
            &root,
            "断线自动重连",
            seed.auto_reconnect,
            rect(23., 141., 175., 25.),
        );
        let autostart = checkbox(
            &root,
            "打开应用时连接",
            seed.auto_start,
            rect(218., 141., 177., 25.),
        );
        let strict = checkbox(
            &root,
            "只连接已登记密钥的主机",
            seed.strict_host_key,
            rect(405., 141., 236., 25.),
        );
        let source = seed.config_file.as_deref().unwrap_or("~/.ssh/config");
        let source_label = label(
            &root,
            &format!("SSH 配置  {source}"),
            rect(25., 93., 606., 35.),
            12.,
            false,
        );
        muted(&source_label);
        let error = label(&root, "", rect(25., 14., 387., 62.), 12., false);
        error.setTextColor(Some(&NSColor::systemRedColor()));
        action(
            &root,
            d,
            "取消",
            sel!(cancelEditor:),
            rect(420., 22., 94., 33.),
        );
        let save = action(
            &root,
            d,
            "保存",
            sel!(saveEditor:),
            rect(523., 22., 113., 33.),
        );
        save.setBezelColor(Some(&NSColor::controlAccentColor()));
        window.setInitialFirstResponder(Some(&name));
        Self {
            window,
            original,
            seed,
            name,
            host,
            user,
            port,
            identity,
            jump,
            tags,
            secret,
            clear_secret,
            rules,
            kind,
            reconnect,
            autostart,
            strict,
            retries,
            error,
        }
    }

    pub(super) fn add_rule(&self) {
        let sample = match self.kind.indexOfSelectedItem() {
            1 => "R 127.0.0.1 18080 127.0.0.1 8080",
            2 => "D 127.0.0.1 1080",
            _ => "L 127.0.0.1 15432 localhost 5432",
        };
        let old = self.rules.string().to_string();
        let separator = if old.trim().is_empty() { "" } else { "\n" };
        self.rules
            .setString(&string(&format!("{}{separator}{sample}", old.trim_end())));
        self.window.makeFirstResponder(Some(&self.rules));
    }

    pub(super) fn profile(&self) -> Result<Profile, String> {
        let mut p = self.seed.clone();
        p.name = text(&self.name);
        p.host = text(&self.host);
        p.user = text(&self.user);
        let port = text(&self.port);
        p.port = if port.is_empty() {
            None
        } else {
            Some(port.parse().map_err(|_| "SSH 端口应为 1 至 65535 的整数")?)
        };
        p.identity = text(&self.identity);
        p.jump = text(&self.jump);
        p.tags = text(&self.tags)
            .split([',', '，'])
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(str::to_owned)
            .collect();
        p.forwards = parse_rules(&self.rules.string().to_string())?;
        p.auto_reconnect = self.reconnect.state() == 1;
        p.auto_start = self.autostart.state() == 1;
        p.strict_host_key = self.strict.state() == 1;
        p.max_retries = text(&self.retries)
            .parse()
            .map_err(|_| "最大重试次数应为非负整数")?;
        if self.clear_secret.state() == 1 {
            if !self.secret.stringValue().is_empty() {
                return Err("请先取消解除凭据引用，再输入新密码。".into());
            }
            p.credential = None;
        } else if let Some(original) = &self.original
            && (p.host != original.host
                || p.user != original.user
                || p.port != original.port
                || p.identity != original.identity
                || p.jump != original.jump
                || p.config_file != original.config_file)
        {
            p.credential = None;
            if original.credential.is_some() && self.secret.stringValue().is_empty() {
                return Err(
                    "连接目标或认证配置已更改。请重新输入密码或口令，或勾选「解除凭据引用」。"
                        .into(),
                );
            }
        }
        p.validate()?;
        Ok(p)
    }
}

fn format_rule(f: &Forward) -> String {
    match f.kind {
        ForwardKind::Local => format!("L {} {} {} {}", f.bind, f.port, f.target, f.target_port),
        ForwardKind::Remote => format!("R {} {} {} {}", f.bind, f.port, f.target, f.target_port),
        ForwardKind::Dynamic => format!("D {} {}", f.bind, f.port),
    }
}

fn parse_rules(rules: &str) -> Result<Vec<Forward>, String> {
    let mut forwards = Vec::new();
    for (line, rule) in rules.lines().enumerate() {
        let tokens: Vec<_> = rule.split_whitespace().collect();
        if tokens.is_empty() {
            continue;
        }
        let err = |why: &str| format!("第 {} 行规则：{why}", line + 1);
        let (kind, bind, port, target, target_port) = match tokens.as_slice() {
            [kind, bind, port] if kind.eq_ignore_ascii_case("D") => {
                (ForwardKind::Dynamic, *bind, *port, "", 0)
            }
            [kind, bind, port, target, target_port]
                if kind.eq_ignore_ascii_case("L") || kind.eq_ignore_ascii_case("R") =>
            {
                let which = if kind.eq_ignore_ascii_case("L") {
                    ForwardKind::Local
                } else {
                    ForwardKind::Remote
                };
                (
                    which,
                    *bind,
                    *port,
                    *target,
                    target_port.parse().map_err(|_| err("目标端口无效"))?,
                )
            }
            _ => return Err(err("请使用 L 或 R 加四个参数，或 D 加两个参数")),
        };
        let port = port.parse().map_err(|_| err("监听端口无效"))?;
        forwards.push(Forward {
            kind,
            bind: bind.into(),
            port,
            target: target.into(),
            target_port,
        });
    }
    Ok(forwards)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rule_editor_round_trips_directions_and_ipv6() {
        let src = "L ::1 15432 db.internal 5432\nR 127.0.0.1 18080 ::1 80\nD ::1 1080";
        let normalized = parse_rules(src)
            .unwrap()
            .iter()
            .map(format_rule)
            .collect::<Vec<_>>()
            .join("\n");
        assert_eq!(src, normalized);
        assert!(parse_rules("\n \n").unwrap().is_empty());
    }

    #[test]
    fn bad_line_is_reported_without_returning_partial_rules() {
        assert!(
            parse_rules("D ::1 1080\nL localhost 80")
                .unwrap_err()
                .contains("第 2 行")
        );
        assert!(parse_rules("R ::1 abc localhost 80").is_err());
        assert!(parse_rules("D ::1 100000").is_err());
    }
}
