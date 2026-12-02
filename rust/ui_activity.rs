use super::*;
use crate::i18n::tr;

pub(super) struct LogWindow {
    pub(super) window: Object<NSWindow>,
    query: Object<NSSearchField>,
    events: Object<NSTextView>,
}

impl LogWindow {
    pub(super) fn new(delegate: &Delegate) -> Self {
        let mtm = delegate.mtm();
        let window = make_window(mtm, "", 640., 380.);
        let content = window.contentView().expect("window content view");
        let query = search(
            &content,
            delegate,
            "",
            sel!(filterLog:),
            rect(18., 332., 604., 27.),
        );
        let scroll =
            NSScrollView::initWithFrame(NSScrollView::alloc(mtm), rect(18., 18., 604., 300.));
        scroll.setBorderType(NSBorderType::BezelBorder);
        scroll.setHasVerticalScroller(true);
        scroll.setAutohidesScrollers(true);
        let events = NSTextView::initWithFrame(NSTextView::alloc(mtm), rect(0., 0., 580., 297.));
        events.setEditable(false);
        events.setFont(Some(&NSFont::monospacedSystemFontOfSize_weight(12., 0.)));
        events.setTextContainerInset(NSSize::new(7., 7.));
        events.setVerticallyResizable(true);
        scroll.setDocumentView(Some(&events));
        add(&content, &scroll);
        let log = Self {
            window,
            query,
            events,
        };
        log.relocalize();
        log
    }

    pub(super) fn relocalize(&self) {
        self.window.setTitle(&string(tr("会话记录", "Session Log")));
        let hint = string(tr("筛选隧道或状态", "Filter by tunnel or status"));
        self.query.setPlaceholderString(Some(&hint));
        self.query.setAccessibilityLabel(Some(&hint));
    }

    pub(super) fn set_query(&self, query: &str) {
        self.query.setStringValue(&string(query));
    }

    pub(super) fn render(&self, activity: &Activity) {
        let query = self.query.stringValue().to_string();
        let text = activity.text(query.trim());
        let display = if !text.is_empty() {
            &text
        } else if query.trim().is_empty() {
            tr(
                "本次启动暂无连接记录",
                "No connections recorded this session",
            )
        } else {
            tr("无匹配的连接记录", "No matching connection records")
        };
        if self.events.string().to_string() != display {
            self.events.setString(&string(display));
        }
    }
}
