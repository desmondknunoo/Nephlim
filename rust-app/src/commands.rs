use regex::Regex;
use std::sync::LazyLock;
#[derive(Debug, PartialEq)]
pub enum Intent {
    Goodbye,
    Stop,
    Confirm,
    Reject,
    Snapshot,
    Share,
    Local(String, String),
    Screen,
    Question,
}
pub fn wake_suffix(text: &str) -> Option<&str> {
    static WAKE: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r"(?i)\bhey[ ,]+(?:nephlim|nephilim|nephlem|nef lim|neflim|nefilim|neph lim|nephelim|nephlin|neph land|nephling)\b[ ,.!?]*")
            .unwrap()
    });
    WAKE.find_iter(text).last().map(|m| text[m.end()..].trim())
}
// Apple may return punctuation, nonbreaking hyphens, or homophones.
fn normalized_words(text: &str) -> String {
    text.split(|c: char| !c.is_alphanumeric())
        .filter(|s| !s.is_empty())
        .collect::<Vec<_>>()
        .join(" ")
        .to_ascii_lowercase()
}
fn farewell(text: &str) -> bool {
    static END: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(
        r"^(?:(?:ok|okay|thanks|thank you|please|hey nephlim) )*(?:bye|byebye|(?:bye|buy|by)(?: (?:bye|by|buy)){1,3}|good ?bye|good by|good buy|goodbye bye|that s all|that is all|stop listening|end (?:the |this )?(?:conversation|session)|close (?:the |this )?conversation|go to sleep|talk to you later|see you later)(?: (?:nephlim|nephilim|neflim|please|thanks|thank you|for now))?$"
    ).unwrap()
    });
    END.is_match(&normalized_words(text))
}
// During playback, recognition may append the user’s interruption to speaker audio.
// This path can only close a session. Never dispatch the surrounding transcript.
pub fn exit_during_reply(text: &str, spoken: &str) -> bool {
    let words = normalized_words(text);
    let output = normalized_words(spoken);
    if words.is_empty() || output.contains(&words) {
        return false;
    }
    if farewell(&words) {
        return true;
    }
    let tail = words.split_whitespace().rev().take(2).collect::<Vec<_>>();
    if tail.first() == Some(&"goodbye") && !output.contains("goodbye") {
        return true;
    }
    if tail.len() != 2 {
        return false;
    }
    let phrase = format!("{} {}", tail[1], tail[0]);
    farewell(&phrase) && !output.contains(&phrase)
}
pub fn intent(text: &str) -> Intent {
    let input = wake_suffix(text.trim())
        .filter(|_| text.trim().to_ascii_lowercase().starts_with("hey "))
        .unwrap_or(text.trim());
    let key = input.trim_end_matches(['.', '!', '?']).to_ascii_lowercase();
    let mut key = key.as_str();
    for prefix in [
        "please ",
        "can you ",
        "could you ",
        "would you ",
        "i want you to ",
        "i need you to ",
        "please ",
    ] {
        key = key.strip_prefix(prefix).unwrap_or(key);
    }
    if farewell(key) {
        return Intent::Goodbye;
    }
    let op = match key {
        "cancel" | "stop" | "stop now" | "never mind" | "nevermind" => return Intent::Stop,
        "confirm" | "approve" | "confirm action" => return Intent::Confirm,
        "reject" | "dismiss" => return Intent::Reject,
        "capture screen" | "capture the screen" | "take a screenshot" | "show my screen" => {
            return Intent::Snapshot
        }
        "share snapshot" | "share this snapshot" => return Intent::Share,
        "open a new tab" | "open new tab" | "new tab" => "new tab",
        "next tab" | "switch to the next tab" => "next tab",
        "previous tab" | "switch to the previous tab" => "previous tab",
        "open a new window" | "open new window" | "new window" => "new window",
        "scroll down" | "page down" => "page down",
        "scroll up" | "page up" => "page up",
        "back" | "go back" => "go back",
        "forward" | "go forward" => "go forward",
        "focus address bar" | "address bar" => "address bar",
        "zoom in" | "zoom out" | "copy" | "find" | "select all" | "next field" => key,
        _ => {
            for prefix in ["type ", "insert text ", "write "] {
                if let Some(rest) = key.strip_prefix(prefix) {
                    let offset = input.len() - input.trim_end_matches(['.', '!', '?']).len();
                    let content = &input[input.len() - offset - rest.len()..];
                    if !content.is_empty() && content.len() <= 4000 {
                        return Intent::Local("type".into(), content.into());
                    }
                    return Intent::Reject;
                }
            }
            for prefix in ["launch ", "open up ", "open ", "switch to ", "start "] {
                if let Some(app) = key.strip_prefix(prefix) {
                    let app = app.strip_suffix(" for me").unwrap_or(app);
                    let app = app.strip_suffix(" please").unwrap_or(app);
                    if !app.is_empty()
                        && app.len() <= 80
                        && app
                            .chars()
                            .all(|c| c.is_alphanumeric() || " -+".contains(c))
                    {
                        return Intent::Local("open".into(), app.into());
                    }
                }
            }
            for prefix in ["click on ", "click ", "press ", "select "] {
                if let Some(label) = key.strip_prefix(prefix) {
                    let label = label.strip_prefix("the ").unwrap_or(label);
                    let label = label.strip_suffix(" button").unwrap_or(label);
                    if !label.is_empty() && label.len() <= 100 {
                        return Intent::Local("press".into(), label.into());
                    }
                }
            }
            if [
                "click ",
                "move the mouse ",
                "move to ",
                "scroll ",
                "show me where ",
                "what's on my screen",
                "what is on my screen",
                "look at my screen",
            ]
            .iter()
            .any(|p| key.starts_with(p))
            {
                return Intent::Screen;
            }
            return Intent::Question;
        }
    };
    Intent::Local(op.into(), String::new())
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn explicit_wake_only() {
        assert_eq!(wake_suffix("open Notes"), None);
        assert_eq!(wake_suffix("Hey Nephliminator"), None);
        assert_eq!(
            wake_suffix("private words Hey, Nephilim, Open Notes"),
            Some("Open Notes")
        );
        assert_eq!(wake_suffix("Hey Nephlim!"), Some(""));
    }
    #[test]
    fn direct_tasks() {
        assert_eq!(
            intent("Please open Safari."),
            Intent::Local("open".into(), "safari".into())
        );
        assert_eq!(
            intent("Type Hello, Sam!"),
            Intent::Local("type".into(), "Hello, Sam!".into())
        );
        assert_eq!(
            intent("Open a new tab"),
            Intent::Local("new tab".into(), "".into())
        );
        assert_eq!(
            intent("Click the blue button"),
            Intent::Local("press".into(), "blue".into())
        );
        assert_ne!(intent("do not confirm"), Intent::Confirm);
    }
}

/// Keep only the portion after the detected wake phrase. A revised recognition
/// may change the name, but must never turn earlier ambient words into a command.
#[derive(Default)]
pub struct WakeTurn {
    name_start: Option<String>,
    last: String,
}
impl WakeTurn {
    pub fn update(&mut self, text: &str) -> String {
        if let Some(suffix) = wake_suffix(text) {
            let prefix = &text[..text.len() - suffix.len()];
            self.name_start = prefix
                .to_ascii_lowercase()
                .rfind("hey")
                .map(|pos| prefix[..pos].to_ascii_lowercase());
            self.last = suffix.into();
        } else if let Some(before) = &self.name_start {
            let lower = text.to_ascii_lowercase();
            if let Some(rest) = lower
                .strip_prefix(before)
                .and_then(|s| s.strip_prefix("hey "))
            {
                if let Some((name, tail)) = rest.split_once(' ') {
                    if name.starts_with("ne") && !tail.is_empty() {
                        self.last = text[text.len() - tail.len()..].trim().to_owned();
                    }
                }
            }
        }
        self.last.clone()
    }
}
#[test]
fn revised_wake_keeps_command() {
    let mut turn = WakeTurn::default();
    assert_eq!(turn.update("background Hey Nephlim"), "");
    assert_eq!(turn.update("background Hey Nephlin open"), "open");
    assert_eq!(
        turn.update("background Hey Nefflin open Safari"),
        "open Safari"
    );
    assert_eq!(turn.update("background Hey"), "open Safari");
    assert_eq!(
        intent("Hey Nephlim, could you please open Safari for me?"),
        Intent::Local("open".into(), "safari".into())
    );
}
