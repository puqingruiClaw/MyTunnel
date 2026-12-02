use super::*;

pub(super) struct Advanced {
    port: FormField,
    jump: FormField,
    identity: FormField,
    secret_caption: Object<NSTextField>,
    source: Option<Object<NSTextField>>,
    pub(super) secret: Object<NSSecureTextField>,
    pub(super) clear_secret: Object<NSButton>,
    strict: Object<NSButton>,
    tags: FormField,
    retries: FormField,
    reconnect: Object<NSButton>,
    autostart: Object<NSButton>,
}

impl Advanced {
    pub(super) fn new(parent: &NSView, seed: &Profile) -> Self {
        let mtm = parent.mtm();
        let port = field(
            parent,
            ("SSH 端口", "SSH port"),
            &seed.port.map(|v| v.to_string()).unwrap_or_default(),
            ("跟随 SSH 配置", "Use SSH config"),
            24.,
            283.,
            155.,
        );
        let jump = field(
            parent,
            ("跳板主机", "Jump hosts"),
            &seed.jump,
            ("例如 bastion 或 jump1,jump2", "bastion or jump1,jump2"),
            199.,
            283.,
            365.,
        );

        let identity = field(
            parent,
            ("私钥路径", "Private key path"),
            &seed.identity,
            ("~/.ssh/id_ed25519", "~/.ssh/id_ed25519"),
            24.,
            219.,
            260.,
        );
        let secret_caption = label(parent, "", rect(304., 246., 260., 18.), 12., false);
        muted(&secret_caption);
        let secret = NSSecureTextField::initWithFrame(
            NSSecureTextField::alloc(mtm),
            rect(304., 219., 260., 24.),
        );
        add(parent, &secret);

        let strict = checkbox(parent, seed.strict_host_key, rect(22., 183., 268., 25.));
        let clear_secret = checkbox(parent, false, rect(302., 183., 260., 25.));
        clear_secret.setHidden(seed.credential.is_none());

        let divider = NSBox::initWithFrame(NSBox::alloc(mtm), rect(24., 167., 540., 1.));
        divider.setBoxType(NSBoxType::Separator);
        add(parent, &divider);

        let tags = field(
            parent,
            ("标签", "Tags"),
            &seed.tags.join(", "),
            ("多个标签用逗号分隔", "Separate tags with commas"),
            24.,
            99.,
            260.,
        );
        let retry_value = if seed.max_retries == 0 {
            String::new()
        } else {
            seed.max_retries.to_string()
        };
        let retries = field(
            parent,
            ("最大重试次数", "Retry limit"),
            &retry_value,
            ("不限", "Unlimited"),
            304.,
            99.,
            260.,
        );
        let reconnect = checkbox(parent, seed.auto_reconnect, rect(22., 61., 260., 25.));
        let autostart = checkbox(parent, seed.auto_start, rect(302., 61., 260., 25.));

        let source = seed.config_file.as_ref().map(|source| {
            let source_label = label(parent, "", rect(24., 14., 540., 20.), 11., false);
            source_label.setMaximumNumberOfLines(1);
            source_label.setLineBreakMode(NSLineBreakMode::ByTruncatingMiddle);
            source_label.setSelectable(true);
            source_label.setToolTip(Some(&string(source)));
            muted(&source_label);
            source_label
        });
        Self {
            port,
            jump,
            identity,
            secret,
            secret_caption,
            source,
            clear_secret,
            strict,
            tags,
            retries,
            reconnect,
            autostart,
        }
    }

    pub(super) fn relocalize(&self, seed: &Profile) {
        for field in [
            &self.port,
            &self.jump,
            &self.identity,
            &self.tags,
            &self.retries,
        ] {
            field.relocalize();
        }
        let title = string(tr("密码或私钥口令", "Password or key passphrase"));
        self.secret_caption.setStringValue(&title);
        self.secret.setAccessibilityLabel(Some(&title));
        self.secret
            .setPlaceholderString(Some(&string(if seed.credential.is_some() {
                tr("留空沿用已存凭据", "Leave blank to keep saved credential")
            } else {
                tr(
                    "使用 SSH agent 时可留空",
                    "Leave blank when using an SSH agent",
                )
            })));
        self.strict.setTitle(&string(tr(
            "只连接已登记密钥的主机",
            "Require a known host key",
        )));
        self.clear_secret
            .setTitle(&string(tr("解除凭据引用", "Unlink saved credential")));
        self.reconnect
            .setTitle(&string(tr("断线自动重连", "Reconnect automatically")));
        self.autostart
            .setTitle(&string(tr("打开应用时连接", "Connect on launch")));
        if let (Some(label), Some(path)) = (&self.source, &seed.config_file) {
            label.setStringValue(&string(&format!(
                "{}  {path}",
                tr("导入来源", "Imported from")
            )));
        }
    }

    pub(super) fn apply(&self, p: &mut Profile) -> Result<(), FormError> {
        let port = text(&self.port);
        p.port = if port.is_empty() {
            None
        } else {
            Some(port.parse::<u16>().ok().filter(|n| *n > 0).ok_or_else(|| {
                FormError::validation(
                    "SSH 端口应为 1 至 65535 的整数，留空可沿用 SSH 配置。",
                    "Use an SSH port from 1 to 65535, or leave it blank to use your SSH config.",
                )
            })?)
        };
        p.jump = text(&self.jump);
        if !p.jump.is_empty()
            && let Some(index) = p.jump.split(',').position(|hop| !model::valid_jump(hop))
        {
            let n = index + 1;
            return Err(FormError::validation(
                format!(
                    "第 {n} 个跳板主机格式有误。可填写 bastion 或 user@bastion:22，多个跳板用英文逗号分隔。"
                ),
                format!(
                    "Jump host {n} is invalid. Use bastion or user@bastion:22. Separate hosts with commas."
                ),
            ));
        }
        let identity = self.identity.stringValue().to_string();
        if identity.chars().any(char::is_control) {
            return Err(FormError::validation(
                "私钥路径不能包含换行、制表符等控制字符。",
                "The private key path cannot contain control characters.",
            ));
        }
        if identity != p.identity {
            p.identity = identity.trim().to_owned();
        }

        let tags = self.tags.stringValue().to_string();
        if tags != p.tags.join(", ") {
            p.tags = tags
                .split([',', '，'])
                .map(str::trim)
                .filter(|t| !t.is_empty())
                .map(str::to_owned)
                .collect();
        }
        let retries = text(&self.retries);
        p.max_retries = if retries.is_empty() {
            0
        } else {
            retries.parse().map_err(|_| {
                FormError::validation(
                    "最大重试次数应为非负整数，留空表示不限。",
                    "Use a nonnegative retry limit, or leave it blank for unlimited retries.",
                )
            })?
        };
        p.strict_host_key = self.strict.state() == 1;
        p.auto_start = self.autostart.state() == 1;
        p.auto_reconnect = self.reconnect.state() == 1;
        Ok(())
    }
}
