use crate::i18n::{Lang, lang};
use crate::runtime::{Caption, Diagnostic, Message, failure_reason};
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
    Failed(Caption),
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
                Some(Self::Failed(failure_reason(
                    status.strip_prefix("Failed:")?,
                )))
            }
        }
    }
    fn label(self) -> Caption {
        match self {
            Self::Idle => Caption("已停止", "Stopped"),
            Self::Connecting => Caption("正在连接", "Connecting"),
            Self::Connected => Caption("已连接", "Connected"),
            Self::Reconnecting => Caption("正在重连", "Reconnecting"),
            Self::Failed(reason) => reason,
        }
    }
}

struct LogEntry {
    time: String,
    name: String,
    message: Message,
}

pub struct Activity {
    last: HashMap<String, Phase>,
    lines: VecDeque<LogEntry>,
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
        let clean_name: String = name.chars().filter(|c| !c.is_control()).take(160).collect();
        if self.permission.load(Ordering::Acquire) == GRANTED
            && matches!(
                phase,
                Phase::Connected | Phase::Reconnecting | Phase::Failed(_)
            )
        {
            let content = UNMutableNotificationContent::new();
            content.setTitle(&NSString::from_str(&clean_name));
            content.setBody(&NSString::from_str(phase.label().text(lang())));
            let request = UNNotificationRequest::requestWithIdentifier_content_trigger(
                &NSString::from_str(&format!("mytunnel.connection.{id}")),
                &content,
                None,
            );
            UNUserNotificationCenter::currentNotificationCenter()
                .addNotificationRequest_withCompletionHandler(&request, None);
        }
        self.append(clean_name, Message::Label(phase.label()));
    }

    pub fn record_diagnostic(&mut self, event: &Diagnostic) {
        let name = if event.name.is_empty() {
            &event.profile_id
        } else {
            &event.name
        };
        let clean_name: String = name.chars().filter(|c| !c.is_control()).take(160).collect();
        self.append(clean_name, event.message.clone());
    }

    fn append(&mut self, name: String, message: Message) {
        if self.lines.len() == CAPACITY {
            self.lines.pop_front();
        }
        self.lines.push_back(LogEntry {
            time: local_time(),
            name,
            message,
        });
    }

    pub fn forget(&mut self, id: &str) {
        self.last.remove(id);
    }

    pub fn text(&self, filter: &str) -> String {
        self.text_in(filter, lang())
    }

    fn text_in(&self, filter: &str, language: Lang) -> String {
        let filter = filter.trim().to_lowercase();
        self.lines
            .iter()
            .rev()
            .map(|line| {
                format!(
                    "{}  {}  {}",
                    line.time,
                    line.name,
                    line.message.text(language)
                )
            })
            .filter(|line| filter.is_empty() || line.to_lowercase().contains(&filter))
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
        assert!(
            a.text_in("orders", Lang::Zh)
                .lines()
                .next()
                .unwrap()
                .contains("已连接")
        );
        assert!(
            a.text_in("orders", Lang::En)
                .lines()
                .next()
                .unwrap()
                .contains("Connected")
        );
        assert!(a.text_in("认证", Lang::Zh).contains("Build"));
        assert!(a.text_in("authentication", Lang::En).contains("Build"));
        assert!(!a.text_in("", Lang::En).contains("sensitive-test-value"));
        assert!(!a.text("").contains("sensitive-test-value"));
        assert!(!a.notifications_enabled());
        a.forget("a");
        a.observe("a", "Orders", "Connected");
        assert_eq!(a.text("orders").lines().count(), 3);
    }

    #[test]
    fn runtime_events_use_the_same_local_log_and_profile_filter() {
        let mut activity = Activity::empty();
        activity.observe("a", "Orders", "Connecting");
        activity.record_diagnostic(&Diagnostic {
            profile_id: "a".into(),
            name: "Ord\ners".into(),
            message: Message::Failure {
                stage: Caption("会话中断", "Session interrupted"),
                reason: failure_reason("SSH connection timed out: private-marker"),
                retry: Some((2, 3)),
            },
        });
        let filtered = activity.text("Orders");
        assert_eq!(filtered.lines().count(), 2);
        assert!(
            activity
                .text_in("2 秒后进行第 3 次重连", Lang::Zh)
                .contains("Orders")
        );
        let english = activity.text_in("retry #3", Lang::En);
        assert!(
            english.contains("Orders  Session interrupted (Connection timed out). Retry #3 in 2 s")
        );
        assert!(!english.contains("private-marker"));
        assert!(!activity.notifications_enabled());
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
