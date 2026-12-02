use super::*;
use crate::runtime::traffic::Traffic;

pub(super) struct Metrics {
    pub panel: Object<NSView>,
    title: Object<NSTextField>,
    availability: Object<NSTextField>,
    labels: [Object<NSTextField>; 3],
    values: [Object<NSTextField>; 3],
    details: [Object<NSTextField>; 3],
}

impl Metrics {
    pub fn new(root: &NSView) -> Self {
        let panel = NSView::initWithFrame(NSView::alloc(root.mtm()), rect(280., 230., 544., 109.));
        add(root, &panel);
        let title = label(&panel, "", rect(0., 85., 265., 23.), 15., true);
        let availability = label(&panel, "", rect(268., 86., 276., 18.), 11., false);
        availability.setAlignment(NSTextAlignment::Right);
        muted(&availability);
        let surface = rounded_fill(
            &panel,
            rect(0., 0., 544., 76.),
            10.,
            &NSColor::controlBackgroundColor(),
        );
        surface.setBorderColor(&NSColor::separatorColor());
        surface.setBorderWidth(0.5);
        for x in [181., 362.] {
            rounded_fill(
                &panel,
                rect(x, 13., 0.5, 50.),
                0.,
                &NSColor::separatorColor(),
            );
        }
        let columns = [16., 197., 378.];
        let labels = columns.map(|x| {
            let field = label(&panel, "", rect(x, 51., 151., 17.), 11., false);
            muted(&field);
            field
        });
        let values = columns.map(|x| {
            let field = label(&panel, "", rect(x, 23., 151., 30.), 22., true);
            field.setFont(Some(&NSFont::monospacedDigitSystemFontOfSize_weight(
                22., 0.25,
            )));
            field
        });
        let details = columns.map(|x| {
            let field = label(&panel, "", rect(x, 6., 151., 17.), 11., false);
            muted(&field);
            field
        });
        Self {
            panel,
            title,
            availability,
            labels,
            values,
            details,
        }
    }

    pub fn relocalize(&self) {
        self.title
            .setStringValue(&string(tr("会话统计", "Session activity")));
        for (field, text) in self.labels.iter().zip([
            tr("首跳延时", "First-hop latency"),
            tr("已接收", "Received"),
            tr("已发送", "Sent"),
        ]) {
            field.setStringValue(&string(text));
        }
        self.details[0].setStringValue(&string(tr("TCP 往返时间", "TCP round trip")));
        self.panel.setToolTip(Some(&string(tr(
            "统计当前 SSH 传输连接的字节数，含协议开销。使用跳板时，延时测量到第一个 TCP 对端。",
            "Bytes on this SSH transport include protocol overhead. Latency measures the round trip to the first TCP peer.",
        ))));
    }

    pub fn draw(&self, sample: Option<Traffic>, status: &str) {
        self.availability.setStringValue(&string(status));
        let rtt = sample.and_then(|s| s.rtt_ms).map(|ms| {
            if ms < 1. {
                "< 1 ms".into()
            } else {
                format!("{ms:.0} ms")
            }
        });
        let values = [
            rtt,
            sample.map(|s| bytes(s.received as f64)),
            sample.map(|s| bytes(s.sent as f64)),
        ];
        for (field, value) in self.values.iter().zip(values) {
            field.setStringValue(&string(value.as_deref().unwrap_or("--")));
        }
        let rates = sample.and_then(|s| s.rates);
        for (field, rate) in self.details[1..]
            .iter()
            .zip([rates.map(|r| r.0), rates.map(|r| r.1)])
        {
            field.setStringValue(&string(
                &rate.map(|r| format!("{}/s", bytes(r))).unwrap_or_default(),
            ));
        }
    }
}

fn bytes(mut amount: f64) -> String {
    let mut unit = "B";
    for next in ["KiB", "MiB", "GiB", "TiB", "PiB", "EiB"] {
        if amount < 1024. {
            break;
        }
        amount /= 1024.;
        unit = next;
    }
    if unit == "B" || amount >= 100. {
        format!("{amount:.0} {unit}")
    } else {
        format!("{amount:.1} {unit}")
    }
}

pub(super) fn more_menu(delegate: &Delegate, button: &NSButton) {
    let menu = NSMenu::new(delegate.mtm());
    for group in [
        &[
            (tr("SSH 命令…", "SSH Command…"), sel!(showCommand:)),
            (tr("会话记录…", "Session Log…"), sel!(showProfileLog:)),
        ][..],
        &[
            (tr("创建副本…", "Duplicate…"), sel!(duplicateProfile:)),
            (tr("导出…", "Export…"), sel!(exportSelected:)),
        ],
        &[(tr("移除…", "Remove…"), sel!(removeProfile:))],
    ] {
        if menu.numberOfItems() > 0 {
            menu.addItem(&NSMenuItem::separatorItem(delegate.mtm()));
        }
        for &(title, selector) in group {
            menu_item(&menu, title, Some(delegate), selector, "");
        }
    }
    menu.popUpMenuPositioningItem_atLocation_inView(None, NSPoint::new(0., 0.), Some(button));
}
