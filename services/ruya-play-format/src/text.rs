//! Plain-text, URL, language-tag and name rules for the strings in `play.json` (05 §4.1).

use crate::limits::{MAX_LANGUAGE_TAG_BYTES, MAX_TEXT_MARKS, MAX_URL_BYTES, RESERVED_APP_NAMES};
use crate::problem::codes;
use unicode_normalization::char::is_combining_mark;

/// A broken text rule: the stable code and a message for the developer.
pub type TextFault = (&'static str, String);

/// Unicode's Bidi_Control.
fn is_bidi(c: char) -> bool {
    matches!(c, '\u{061C}' | '\u{200E}' | '\u{200F}' | '\u{202A}'..='\u{202E}' | '\u{2066}'..='\u{2069}')
}

/// Unicode's Join_Control, ZWNJ and ZWJ: invisible, but Persian, Hindi, Bengali and emoji need them
/// between two characters.
fn is_joiner(c: char) -> bool {
    matches!(c, '\u{200C}' | '\u{200D}')
}

/// The characters that are drawn as nothing and that no text needs: Unicode 16.0.0's
/// Default_Ignorable_Code_Point and general category Cf, without the marks (variation selectors
/// are counted as marks), Join_Control and Bidi_Control (their own rules) and
/// Prepended_Concatenation_Mark (drawn). Among them the tag characters, the Hangul fillers, the soft
/// hyphen and the zero-width space. Generated: `the_table_is_unicodes` below derives it from
/// regex-syntax's copy of the Unicode Character Database and prints it when it differs.
const INVISIBLE: &[(u32, u32)] = &[
    (0x00AD, 0x00AD),
    (0x115F, 0x1160),
    (0x180E, 0x180E),
    (0x200B, 0x200B),
    (0x2060, 0x2065),
    (0x206A, 0x206F),
    (0x3164, 0x3164),
    (0xFEFF, 0xFEFF),
    (0xFFA0, 0xFFA0),
    (0xFFF0, 0xFFFB),
    (0x13430, 0x1343F),
    (0x1BCA0, 0x1BCA3),
    (0x1D173, 0x1D17A),
    (0xE0000, 0xE00FF),
    (0xE01F0, 0xE0FFF),
];

fn is_invisible(c: char) -> bool {
    let c = u32::from(c);
    INVISIBLE.iter().any(|&(from, to)| (from..=to).contains(&c))
}

/// Unicode's line and paragraph separators: a second line in a text that is one line, and one more
/// spelling of a line break in a text that may have them.
fn is_line_separator(c: char) -> bool {
    matches!(c, '\u{2028}' | '\u{2029}')
}

/// Drawn as an empty space: white space, and the Braille cell without dots, a graphic symbol that
/// no Unicode property calls blank. Fine between other characters, not as the whole text.
fn is_blank(c: char) -> bool {
    c.is_whitespace() || c == '\u{2800}'
}

/// The characters of `s`, one after the other: none that is refused anywhere, the joiners only
/// where they join, at most [`MAX_TEXT_MARKS`] marks in a row, and something to see. The text is
/// judged as it is written, not normalised.
fn check_characters(s: &str, multiline: bool) -> Result<(), TextFault> {
    let refused = |code, what: &str, c: char| {
        Err((
            code,
            format!(
                "The text contains the {what} U+{:04X}; remove it.",
                c as u32
            ),
        ))
    };
    let lone_joiner = || {
        Err((
            codes::TEXT_ZERO_WIDTH,
            "The text contains a joiner (U+200C or U+200D) that is not between two visible \
             characters; remove it."
                .to_string(),
        ))
    };
    let mut visible = false; // some character is drawn
    let mut base = false; // the last character that is no mark and no joiner is drawn
    let mut joiner = false; // the last character is a joiner
    let mut marks = 0; // since the last character that is no mark; a joiner does not end the run
    for c in s.chars() {
        if is_bidi(c) {
            return refused(codes::TEXT_BIDI, "invisible direction character", c);
        }
        if is_invisible(c) {
            return refused(codes::TEXT_ZERO_WIDTH, "invisible character", c);
        }
        if (c.is_control() && !(c == '\n' && multiline)) || is_line_separator(c) {
            return refused(codes::TEXT_CONTROL, "control character", c);
        }
        if is_joiner(c) {
            if joiner || !base {
                return lone_joiner();
            }
            joiner = true;
        } else if is_combining_mark(c) {
            joiner = false;
            marks += 1;
            if marks > MAX_TEXT_MARKS {
                return Err((
                    codes::TEXT_MARKS,
                    format!(
                        "The text has more than {MAX_TEXT_MARKS} combining marks on one character; \
                         they would be drawn over other text."
                    ),
                ));
            }
        } else {
            if joiner && is_blank(c) {
                return lone_joiner();
            }
            joiner = false;
            marks = 0;
            base = !is_blank(c);
            visible |= base;
        }
    }
    if joiner {
        return lone_joiner();
    }
    if !visible {
        return Err((
            codes::TEXT_EMPTY,
            "The text shows nothing: it has only blanks; write something or leave the field out."
                .into(),
        ));
    }
    Ok(())
}

/// The one rule for a text of a package: plain and visible. No control characters and no Unicode
/// line separators (a line break, `\n`, only when `multiline`), no bidi controls, no invisible
/// characters (a joiner only between visible ones), no stacks of combining marks, something to see,
/// no markup, no inline links.
///
/// The spec text said such characters are stripped; a signed manifest is shown exactly as written,
/// so the format refuses them and the developer removes them.
pub fn check_plain(s: &str, multiline: bool) -> Result<(), TextFault> {
    check_characters(s, multiline)?;
    let bytes = s.as_bytes();
    for (i, w) in bytes.windows(2).enumerate() {
        if w[0] == b'<' && (w[1].is_ascii_alphabetic() || w[1] == b'/' || w[1] == b'!') {
            return Err((
                codes::TEXT_MARKUP,
                format!("The text looks like markup at position {i}; descriptions are plain text."),
            ));
        }
    }
    if s.contains("://") {
        return Err((
            codes::TEXT_LINK,
            "The text contains a link; put links in \"links\" instead.".into(),
        ));
    }
    Ok(())
}

/// Check the length of `s` in characters.
pub fn check_chars(s: &str, max: usize) -> Result<(), TextFault> {
    let n = s.chars().count();
    if n == 0 {
        return Err((codes::TEXT_EMPTY, "The text is empty.".into()));
    }
    if n > max {
        return Err((
            codes::TEXT_TOO_LONG,
            format!("The text has {n} characters; at most {max}."),
        ));
    }
    Ok(())
}

/// A BCP-47-shaped language tag: 2 or 3 letters, then `-` groups of 2 to 8 letters or digits.
pub fn is_language_tag(tag: &str) -> bool {
    if tag.is_empty() || tag.len() > MAX_LANGUAGE_TAG_BYTES {
        return false;
    }
    let mut parts = tag.split('-');
    let first = parts.next().unwrap_or("");
    if !(2..=3).contains(&first.len()) || !first.bytes().all(|b| b.is_ascii_alphabetic()) {
        return false;
    }
    parts.all(|p| (2..=8).contains(&p.len()) && p.bytes().all(|b| b.is_ascii_alphanumeric()))
}

/// Check an `https` URL: scheme, a host, no user info, no spaces or control characters.
pub fn check_https_url(s: &str) -> Result<(), TextFault> {
    if s.len() > MAX_URL_BYTES {
        return Err((
            codes::URL_INVALID,
            format!("The URL is longer than {MAX_URL_BYTES} bytes."),
        ));
    }
    if s.chars().any(|c| c.is_control() || c.is_whitespace()) {
        return Err((
            codes::URL_INVALID,
            "The URL contains a space or a control character.".into(),
        ));
    }
    let Some(colon) = s.find(':') else {
        return Err((
            codes::URL_INVALID,
            "The URL has no scheme; write it as https://...".into(),
        ));
    };
    if !s[..colon].eq_ignore_ascii_case("https") {
        return Err((
            codes::URL_NOT_HTTPS,
            format!("Only https:// links are allowed, not \"{}:\".", &s[..colon]),
        ));
    }
    let Some(rest) = s[colon..].strip_prefix("://") else {
        return Err((
            codes::URL_INVALID,
            "Write the link as https://host/...".into(),
        ));
    };
    let authority = rest.split(['/', '?', '#']).next().unwrap_or("");
    if authority.is_empty() {
        return Err((codes::URL_INVALID, "The URL has no host.".into()));
    }
    if authority.contains('@') {
        return Err((
            codes::URL_INVALID,
            "The URL must not contain a user name or password.".into(),
        ));
    }
    Ok(())
}

fn normalise_name(s: &str) -> String {
    s.chars()
        .filter(|c| c.is_alphanumeric())
        .flat_map(char::to_lowercase)
        .collect()
}

/// True when an app name would pass for a system name (05 §4.1).
pub fn is_reserved_app_name(name: &str) -> bool {
    let n = normalise_name(name);
    n.contains("ruyaos") || RESERVED_APP_NAMES.contains(&n.as_str())
}

#[cfg(test)]
mod tests {
    use super::*;
    use regex::Regex;

    /// `INVISIBLE` is what its comment says, by the Unicode data of the regex crate.
    #[test]
    fn the_table_is_unicodes() {
        let class = Regex::new(
            r"[[\p{Default_Ignorable_Code_Point}\p{Cf}]--[\p{M}\p{Join_Control}\p{Bidi_Control}\p{Prepended_Concatenation_Mark}]]",
        )
        .expect("class");
        let mut table: Vec<(u32, u32)> = Vec::new();
        for c in '\0'..=char::MAX {
            if class.is_match(c.encode_utf8(&mut [0; 4])) {
                let n = u32::from(c);
                match table.last_mut() {
                    Some(last) if last.1 + 1 == n => last.1 = n,
                    _ => table.push((n, n)),
                }
            }
        }
        let printed: String = table
            .iter()
            .map(|(a, b)| format!("    (0x{a:04X}, 0x{b:04X}),\n"))
            .collect();
        assert!(INVISIBLE == table, "INVISIBLE should be:\n{printed}");
    }

    /// The marks and the two small sets of this file are Unicode's too.
    #[test]
    fn marks_joiners_and_direction_characters_are_unicodes() {
        let unassigned = Regex::new(r"\p{Cn}").expect("class");
        for (class, is) in [
            (r"\p{M}", is_combining_mark as fn(char) -> bool),
            (r"\p{Join_Control}", is_joiner),
            (r"\p{Bidi_Control}", is_bidi),
        ] {
            let re = Regex::new(class).expect("class");
            for c in '\0'..=char::MAX {
                let mut buf = [0; 4];
                let s: &str = c.encode_utf8(&mut buf);
                // unicode-normalization has a newer Unicode version than regex: it may know more
                // characters, but only ones regex calls unassigned.
                assert!(
                    is(c) == re.is_match(s) || (is(c) && unassigned.is_match(s)),
                    "{class} U+{:04X}",
                    c as u32
                );
            }
        }
    }
}
