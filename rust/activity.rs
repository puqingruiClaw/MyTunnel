use block2::RcBlock;
use objc2::runtime::Bool;
use objc2_foundation::{NSBundle, NSError, NSString, NSUserDefaults};
use objc2_user_notifications::{
    UNAuthorizationOptions, UNMutableNotificationContent, UNNotificationRequest,
    UNUserNotificationCenter,
};
use std::collections::{HashMap, VecDeque};
use std::sync::{
    Arc,
    atomic::{AtomicU8, Ordering},
};

const CAPACITY: usize = 2000;
const PREFERENCE: &str = "MyTunnelRustConnectionNotifications";
const OFF: u8 = 0;
const REQUESTING: u8 = 1;
const GRANTED: u8 = 2;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Phase {
    Idle,
    Connecting,
    Connected,
    Reconnecting,
    Failed(&'static str),
}

impl Phase {
    fn parse(status: &str) -> Option<Self> {
        match status {
            "Idle" => Some(Self::Idle),
            "Connecting" => Some(Self::Connecting),
            "Connected" => Some(Self::Connected),
            "Reconnecting" => Some(Self::Reconnecting),
            _ => {
                // Only known diagnostic categories enter the log or the lock screen.
                // An unfamiliar error may include a command, file name or secret.
                let reason = status.strip_prefix("Failed:")?.to_ascii_lowercase();
                let reasons = [
                    ("host key", "主机密钥验证失败"),
                    ("authentication", "SSH 认证失败"),
                    ("already in use", "监听端口被占用"),
                    ("forwarding", "端口转发失败"),
                    ("identity", "无法使用指定的私钥"),
                    ("configuration", "SSH 配置无效或无法读取"),
                    ("permissions", "SSH 文件权限不满足要求"),
                    ("hostname", "无法解析主机名"),
                    ("network is unreachable", "网络不可达"),
                    ("timed out", "连接超时"),
                    ("refused", "连接被拒绝"),
                    ("closed", "SSH 连接已关闭"),
                ];
                Some(Self::Failed(
                    reasons
                        .iter()
                        .find_map(|(key, label)| reason.contains(key).then_some(*label))
                        .unwrap_or("连接失败"),
                ))
            }
        }
    }
    fn label(self) -> &'static str {
        match self {
            Self::Idle => "已停止",
            Self::Connecting => "正在连接",
            Self::Connected => "已连接",
            Self::Reconnecting => "正在重连",
            Self::Failed(reason) => reason,
        }
    }
}

pub struct Activity {
    last: HashMap<String, Phase>,
    lines: VecDeque<String>,
    permission: Arc<AtomicU8>,
}

impl Activity {
    fn empty() -> Self {
        Self {
            last: HashMap::new(),
            lines: VecDeque::new(),
            permission: Arc::new(AtomicU8::new(OFF)),
        }
    }

    pub fn observe(&mut self, id: &str, name: &str, status: &str) {
        let Some(phase) = Phase::parse(status) else {
            return;
        };
        if self.last.get(id).copied().unwrap_or(Phase::Idle) == phase {
            return;
        }
        if phase == Phase::Idle {
            self.last.remove(id);
        } else {
            self.last.insert(id.to_string(), phase);
        }
        if self.lines.len() == CAPACITY {
            self.lines.pop_front();
        }
        let clean_name: String = name.chars().filter(|c| !c.is_control()).take(160).collect();
        self.lines.push_back(format!(
            "{}  {}  {}",
            local_time(),
            clean_name,
            phase.label()
        ));
        if self.permission.load(Ordering::Acquire) == GRANTED
            && matches!(
                phase,
                Phase::Connected | Phase::Reconnecting | Phase::Failed(_)
            )
        {
            let content = UNMutableNotificationContent::new();
            content.setTitle(&NSString::from_str(&clean_name));
            content.setBody(&NSString::from_str(phase.label()));
            let request = UNNotificationRequest::requestWithIdentifier_content_trigger(
                &NSString::from_str(&format!("mytunnel.connection.{id}")),
                &content,
                None,
            );
            UNUserNotificationCenter::currentNotificationCenter()
                .addNotificationRequest_withCompletionHandler(&request, None);
        }
    }

    pub fn forget(&mut self, id: &str) {
        self.last.remove(id);
    }

    pub fn text(&self, filter: &str) -> String {
        let filter = filter.trim().to_lowercase();
        self.lines
            .iter()
            .rev()
            .filter(|line| filter.is_empty() || line.to_lowercase().contains(&filter))
            .map(String::as_str)
            .collect::<Vec<_>>()
            .join("\n")
    }

    pub fn notifications_enabled(&self) -> bool {
        self.permission.load(Ordering::Acquire) != OFF
    }

    pub fn set_notifications(&mut self, enabled: bool) -> Result<(), String> {
        if !is_app_bundle() {
            return Err("系统通知需要从 MyTunnel.app 启动".into());
        }
        NSUserDefaults::standardUserDefaults()
            .setBool_forKey(enabled, &NSString::from_str(PREFERENCE));
        // Replacing this token leaves earlier callbacks unable to re-enable delivery.
        self.permission = Arc::new(AtomicU8::new(if enabled { REQUESTING } else { OFF }));
        if enabled {
            self.request_authorization();
        }
        Ok(())
    }

    fn request_authorization(&self) {
        let token = self.permission.clone();
        let block = RcBlock::new(move |granted: Bool, error: *mut NSError| {
            token.store(
                if granted.as_bool() && error.is_null() {
                    GRANTED
                } else {
                    OFF
                },
                Ordering::Release,
            );
        });
        UNUserNotificationCenter::currentNotificationCenter()
            .requestAuthorizationWithOptions_completionHandler(
                UNAuthorizationOptions::Alert,
                &block,
            );
    }
}

impl Default for Activity {
    fn default() -> Self {
        let activity = Self::empty();
        if is_app_bundle()
            && NSUserDefaults::standardUserDefaults().boolForKey(&NSString::from_str(PREFERENCE))
        {
            activity.permission.store(REQUESTING, Ordering::Release);
            activity.request_authorization();
        }
        activity
    }
}

fn is_app_bundle() -> bool {
    let bundle = NSBundle::mainBundle();
    bundle.bundleIdentifier().is_some() && bundle.bundlePath().to_string().ends_with(".app")
}

fn local_time() -> String {
    let mut time = std::mem::MaybeUninit::<libc::tm>::uninit();
    // localtime_r writes only to our tm and returns null on an invalid timestamp.
    unsafe {
        let seconds = libc::time(std::ptr::null_mut());
        if libc::localtime_r(&seconds, time.as_mut_ptr()).is_null() {
            return seconds.to_string();
        }
        let time = time.assume_init();
        format!(
            "{:04}-{:02}-{:02} {:02}:{:02}:{:02}",
            time.tm_year + 1900,
            time.tm_mon + 1,
            time.tm_mday,
            time.tm_hour,
            time.tm_min,
            time.tm_sec
        )
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn transitions_are_deduplicated_ordered_and_searchable() {
        let mut a = Activity::empty();
        a.observe("a", "Orders", "Idle");
        assert!(a.text("").is_empty());
        a.observe("a", "Orders", "Connecting");
        a.observe("a", "Orders", "Connecting");
        a.observe("a", "Orders", "Connected");
        a.observe(
            "b",
            "Build",
            "Failed: SSH authentication failed for sensitive-test-value",
        );
        assert_eq!(a.text("orders").lines().count(), 2);
        assert!(a.text("orders").lines().next().unwrap().contains("已连接"));
        assert!(a.text("认证").contains("Build"));
        assert!(!a.text("").contains("sensitive-test-value"));
        assert!(!a.notifications_enabled());
        a.forget("a");
        a.observe("a", "Orders", "Connected");
        assert_eq!(a.text("orders").lines().count(), 3);
    }

    #[test]
    fn ring_retains_the_newest_events() {
        let mut a = Activity::empty();
        a.observe("a", "oldest event", "Connecting");
        for _ in 0..CAPACITY / 2 {
            a.observe("a", "current", "Idle");
            a.observe("a", "current", "Connecting");
        }
        assert_eq!(a.text("").lines().count(), CAPACITY);
        assert!(a.text("oldest").is_empty());
        assert_eq!(
            a.text("current").lines().next().unwrap().get(4..5),
            Some("-")
        );
    }
}
