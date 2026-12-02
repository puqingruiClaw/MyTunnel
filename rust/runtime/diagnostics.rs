use super::ssh_address;
use crate::i18n::Lang;
use crate::model::{ForwardKind, Profile, valid_host};
use std::collections::VecDeque;

pub struct Diagnostic {
    pub profile_id: String,
    pub name: String,
    pub message: Message,
}

pub(super) fn record(events: &mut VecDeque<Diagnostic>, profile: &Profile, message: Message) {
    if events.len() == 2000 {
        events.pop_front();
    }
    events.push_back(Diagnostic {
        profile_id: profile.id.clone(),
        name: profile.name.clone(),
        message,
    });
}

/// Fixed program text. The language is selected when the event is displayed.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(crate) struct Caption(pub &'static str, pub &'static str);

impl Caption {
    pub fn text(self, language: Lang) -> &'static str {
        language.choose(self.0, self.1)
    }
}

#[derive(Clone)]
pub(crate) enum Message {
    Label(Caption),
    Confirmed(ConfirmedForward),
    Failure {
        stage: Caption,
        reason: Caption,
        retry: Option<(u64, u32)>,
    },
}

impl Message {
    pub fn text(&self, language: Lang) -> String {
        match self {
            Self::Label(label) => label.text(language).into(),
            Self::Confirmed(rule) => format!(
                "{}  {}",
                language.choose("OpenSSH 已确认转发", "OpenSSH confirmed forwarding"),
                rule.text(language)
            ),
            Self::Failure {
                stage,
                reason,
                retry,
            } => {
                let (stage, reason) = (stage.text(language), reason.text(language));
                match (language, retry) {
                    (Lang::Zh, Some((delay, attempt))) => {
                        format!("{stage}（{reason}），{delay} 秒后进行第 {attempt} 次重连")
                    }
                    (Lang::En, Some((delay, attempt))) => {
                        format!("{stage} ({reason}). Retry #{attempt} in {delay} s")
                    }
                    (Lang::Zh, None) => format!("{stage}（{reason}）"),
                    (Lang::En, None) => format!("{stage} ({reason})"),
                }
            }
        }
    }
}

pub(crate) fn failure_reason(message: &str) -> Caption {
    let reason = message.to_ascii_lowercase();
    let reasons = [
        (
            "host key",
            "主机密钥验证失败",
            "Host key verification failed",
        ),
        (
            "authentication",
            "SSH 认证失败",
            "SSH authentication failed",
        ),
        (
            "already in use",
            "监听端口被占用",
            "Listening port is already in use",
        ),
        (
            "no port forwarding rules",
            "主机未配置转发规则",
            "No forwarding rules configured",
        ),
        (
            "refused remote forwarding",
            "服务器拒绝远程端口转发",
            "Server refused remote forwarding",
        ),
        (
            "bind the local forwarding",
            "无法绑定本地监听端口",
            "Cannot bind the local listening port",
        ),
        ("forward", "端口转发失败", "Port forwarding failed"),
        (
            "identity",
            "无法使用指定的私钥",
            "Cannot use the specified private key",
        ),
        (
            "configuration",
            "SSH 配置无效或无法读取",
            "SSH configuration is invalid or unreadable",
        ),
        (
            "permissions",
            "SSH 文件权限不满足要求",
            "Incorrect SSH file permissions",
        ),
        ("hostname", "无法解析主机名", "Cannot resolve hostname"),
        (
            "network is unreachable",
            "网络不可达",
            "Network unreachable",
        ),
        ("negotiation", "SSH 协商失败", "SSH negotiation failed"),
        ("timed out", "连接超时", "Connection timed out"),
        ("refused", "连接被拒绝", "Connection refused"),
        ("closed", "SSH 连接已关闭", "SSH connection closed"),
    ];
    reasons
        .into_iter()
        .find_map(|(key, zh, en)| reason.contains(key).then_some(Caption(zh, en)))
        .unwrap_or(Caption("连接失败", "Connection failed"))
}

// Only the local mux client's stderr is eligible. Master/ProxyJump output must
// never be treated as a source of endpoint details.
#[derive(Default)]
pub(super) struct ForwardReport {
    line: Vec<u8>,
    skip_line: bool,
    rules: Vec<ConfirmedForward>,
    unlisted: usize,
}

#[derive(Clone)]
pub(crate) enum ConfirmedForward {
    Tcp {
        kind: ForwardKind,
        bind: String,
        port: u16,
        target: Option<String>,
    },
    Unlisted(usize),
}

impl ForwardReport {
    pub fn push(&mut self, bytes: &[u8]) {
        for &byte in bytes {
            if byte == b'\n' {
                if !self.skip_line {
                    let line = std::mem::take(&mut self.line);
                    if let Ok(text) = std::str::from_utf8(&line) {
                        self.parse_line(text.trim_end_matches('\r'));
                    }
                    self.line = line;
                }
                self.line.clear();
                self.skip_line = false;
            } else if self.line.len() < 1024 {
                self.line.push(byte);
            } else {
                self.skip_line = true;
            }
        }
    }

    fn parse_line(&mut self, line: &str) {
        if let Some(spec) = line.strip_prefix("debug1: Requesting forwarding of ") {
            if self.rules.len() < 1024 {
                self.rules
                    .push(parse_rule(spec).unwrap_or(ConfirmedForward::Unlisted(1)));
            } else {
                self.unlisted = self.unlisted.saturating_add(1);
            }
        } else if self.unlisted == 0
            && let Some(allocation) = line.strip_prefix("Allocated port ")
            && let Some((value, raw_target)) = allocation.split_once(" for remote forward to ")
            && let Some(ConfirmedForward::Tcp {
                kind: ForwardKind::Remote,
                port: port @ 0,
                target: Some(previous),
                ..
            }) = self.rules.last_mut()
            && let Some((host, target_port)) = endpoint(raw_target, false)
            && *previous == format!("{host}:{target_port}")
            && let Some(actual) = decimal_port(value).filter(|p| *p != 0)
        {
            *port = actual;
        }
    }

    pub fn requested(&self) -> bool {
        !self.rules.is_empty()
    }

    pub fn confirmed(self) -> Vec<ConfirmedForward> {
        let mut unlisted = self.unlisted;
        let mut details = self.rules;
        details.retain(|rule| {
            if let ConfirmedForward::Unlisted(count) = rule {
                unlisted += count;
                false
            } else {
                true
            }
        });
        if unlisted > 0 {
            details.push(ConfirmedForward::Unlisted(unlisted));
        }
        details
    }
}

impl ConfirmedForward {
    pub fn text(&self, language: Lang) -> String {
        self.format(language, " ")
    }

    pub(crate) fn format(&self, language: Lang, separator: &str) -> String {
        match self {
            Self::Tcp {
                kind,
                bind,
                port,
                target,
            } => {
                let flag = match kind {
                    ForwardKind::Local => "-L",
                    ForwardKind::Remote => "-R",
                    ForwardKind::Dynamic => "-D",
                };
                let port = if *port == 0 {
                    language.choose("自动", "auto").into()
                } else {
                    port.to_string()
                };
                let mut text = format!("{flag}{separator}{bind}:{port}");
                if let Some(target) = target {
                    text.push_str(separator);
                    text.push_str("→ ");
                    text.push_str(target);
                }
                text
            }
            Self::Unlisted(n) => match language {
                Lang::Zh => format!("另有 {n} 条转发，未展开端点"),
                Lang::En if *n == 1 => "1 additional forward (endpoints unavailable)".into(),
                Lang::En => format!("{n} additional forwards (endpoints unavailable)"),
            },
        }
    }
}

fn decimal_port(value: &str) -> Option<u16> {
    if value.is_empty() || !value.bytes().all(|c| c.is_ascii_digit()) {
        return None;
    }
    value.parse().ok()
}

fn endpoint(value: &str, listen: bool) -> Option<(String, u16)> {
    let (host, port) = value.rsplit_once(':')?;
    // OpenSSH truncates host/path strings at 200 bytes in format_forward.
    if host.len() >= 200 || !(valid_host(host) || listen && host == "*") {
        return None;
    }
    Some((ssh_address(host), decimal_port(port)?))
}

fn parse_rule(spec: &str) -> Option<ConfirmedForward> {
    let (kind, spec) = spec.split_once(" forward ")?;
    let (listen, target) = spec.split_once(" -> ")?;
    let (bind, port) = endpoint(listen, true)?;
    let kind = match kind {
        "local" if port > 0 => ForwardKind::Local,
        "remote" => ForwardKind::Remote,
        "dynamic" if port > 0 && target == "*" => ForwardKind::Dynamic,
        _ => return None,
    };
    let target = if kind == ForwardKind::Dynamic {
        None
    } else {
        let (host, port) = endpoint(target, false)?;
        if port == 0 {
            return None;
        }
        Some(format!("{host}:{port}"))
    };
    Some(ConfirmedForward::Tcp {
        kind,
        bind,
        port,
        target,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn matches_complete_mux_records_and_allocations_across_reads() {
        let mut report = ForwardReport::default();
        let records = b"debug1: Requesting forwarding of local forward ::1:4001 -> Db.Example:80\r\ndebug1: Requesting forwarding of dynamic forward LOCALHOST:1080 -> *\r\ndebug1: Requesting forwarding of remote forward *:0 -> fe80::1%en0:80\r\nAllocated port 43210 for remote forward to fe80::1%en0:80\r\n";
        for fragment in records.chunks(7) {
            report.push(fragment);
        }
        assert!(report.requested());
        assert_eq!(
            report
                .confirmed()
                .iter()
                .map(|r| r.text(Lang::Zh))
                .collect::<Vec<_>>(),
            [
                "-L [::1]:4001 → Db.Example:80",
                "-D LOCALHOST:1080",
                "-R *:43210 → [fe80::1%en0]:80"
            ]
        );
    }

    #[test]
    fn omits_other_debug_output_unsafe_endpoints_and_unmatched_allocations() {
        let mut report = ForwardReport::default();
        report.push(b"debug1: Executing proxy command: <sensitive>\n");
        report.push(b"banner debug1: Requesting forwarding of dynamic forward x:10 -> *\n");
        report.push(&[b'x'; 1025]);
        report.push(b"debug1: Requesting forwarding of dynamic forward x:10 -> *\n");
        assert!(!report.requested());
        report.push(
            b"debug1: Requesting forwarding of local forward /private/sensitive:-2 -> x:10\n",
        );
        report.push(b"debug1: Requesting forwarding of local forward user@sensitive:1 -> x:10\n");
        report.push(b"debug1: Requesting forwarding of remote forward localhost:0 -> service:80\n");
        report.push(b"Allocated port 43111 for remote forward to other:80\n");
        let confirmed = report.confirmed();
        assert_eq!(
            confirmed
                .iter()
                .map(|r| r.text(Lang::En))
                .collect::<Vec<_>>(),
            [
                "-R localhost:auto → service:80",
                "2 additional forwards (endpoints unavailable)"
            ]
        );
        assert_eq!(
            confirmed
                .iter()
                .map(|r| r.text(Lang::Zh))
                .collect::<Vec<_>>(),
            [
                "-R localhost:自动 → service:80",
                "另有 2 条转发，未展开端点"
            ]
        );
    }
}
