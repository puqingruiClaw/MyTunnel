use objc2_foundation::NSLocale;
use std::fs::{self, OpenOptions};
use std::io::Write;
use std::os::unix::fs::OpenOptionsExt;
use std::path::Path;
use std::sync::atomic::{AtomicU8, Ordering};

mod errors;
pub use errors::error_text;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum Lang {
    Zh,
    En,
}

impl Lang {
    pub fn choose<'a>(self, zh: &'a str, en: &'a str) -> &'a str {
        match self {
            Self::Zh => zh,
            Self::En => en,
        }
    }

    fn from_tag(tag: &str) -> Option<Self> {
        match tag.split(['-', '_']).next()? {
            primary if primary.eq_ignore_ascii_case("zh") => Some(Self::Zh),
            primary if primary.eq_ignore_ascii_case("en") => Some(Self::En),
            _ => None,
        }
    }
}

static LANGUAGE: AtomicU8 = AtomicU8::new(Lang::Zh as u8);

pub fn lang() -> Lang {
    if LANGUAGE.load(Ordering::Relaxed) == Lang::En as u8 {
        Lang::En
    } else {
        Lang::Zh
    }
}

pub fn tr(zh: &'static str, en: &'static str) -> &'static str {
    lang().choose(zh, en)
}

pub fn initialize(dir: &Path) {
    let saved = fs::read_to_string(dir.join("language")).ok();
    let language = saved
        .as_deref()
        .and_then(|s| Lang::from_tag(s.trim()))
        .unwrap_or_else(|| {
            NSLocale::preferredLanguages()
                .iter()
                .find_map(|locale| Lang::from_tag(&locale.to_string()))
                .unwrap_or(Lang::En)
        });
    LANGUAGE.store(language as u8, Ordering::Relaxed);
}

pub fn select(next: Lang, dir: &Path) -> std::io::Result<()> {
    // Keep the preference independent of profile edits, including unsaved drafts.
    let temp = dir.join(format!(".language-{}.tmp", crate::model::fresh_id()));
    let mut file = OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(&temp)?;
    let write = file
        .write_all(next.choose("zh-Hans\n", "en\n").as_bytes())
        .and_then(|()| file.sync_all())
        .and_then(|()| fs::rename(&temp, dir.join("language")));
    if let Err(error) = write {
        let _ = fs::remove_file(temp);
        return Err(error);
    }
    LANGUAGE.store(next as u8, Ordering::Relaxed);
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn macos_language_tags() {
        for tag in ["zh-Hans-CN", "zh_Hant_TW", "ZH"] {
            assert_eq!(Lang::from_tag(tag), Some(Lang::Zh));
        }
        assert_eq!(Lang::from_tag("en-GB"), Some(Lang::En));
        assert_eq!(Lang::from_tag("fr-CA"), None);
        assert_eq!(Lang::from_tag(""), None);
    }
}
