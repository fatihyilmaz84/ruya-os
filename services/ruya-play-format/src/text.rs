//! Plain-text, URL, language-tag and name rules for the strings in `play.json` (05 §4.1).

use crate::limits::{MAX_LANGUAGE_TAG_BYTES, MAX_TEXT_MARKS, MAX_URL_BYTES, RESERVED_APP_NAMES};
use crate::problem::codes;
use crate::unassigned::UNASSIGNED;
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

/// The variation selectors VS1 to VS256: invisible marks that choose the form of the character
/// before them (an emoji's colour form, a variant of an ideograph).
fn is_variation_selector(c: char) -> bool {
    matches!(c, '\u{FE00}'..='\u{FE0F}' | '\u{E0100}'..='\u{E01EF}')
}

/// The invisible characters no text may have: Unicode 16.0.0's Default_Ignorable_Code_Point and
/// general category Cf, without the variation selectors ([`is_variation_selector`]), Join_Control
/// and Bidi_Control (their own rules) and Prepended_Concatenation_Mark (drawn). Among them the tag
/// characters, the Hangul fillers, the soft hyphen, the zero-width space, and three kinds of
/// invisible mark: U+034F, the Khmer inherent vowels and the Mongolian selectors. Some real
/// spellings use them; play-packages.md ("Text") says what to write instead. Generated:
/// `the_table_is_unicodes` below derives it from regex-syntax's copy of the Unicode Character
/// Database and prints it when it differs.
const INVISIBLE: &[(u32, u32)] = &[
    (0x00AD, 0x00AD),
    (0x034F, 0x034F),
    (0x115F, 0x1160),
    (0x17B4, 0x17B5),
    (0x180B, 0x180F),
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

/// Whether `c` is in one of `ranges`, which are in ascending order.
fn is_in(ranges: &[(u32, u32)], c: char) -> bool {
    let c = u32::from(c);
    let at = ranges.partition_point(|&(_, to)| to < c);
    ranges.get(at).is_some_and(|&(from, _)| from <= c)
}

fn is_invisible(c: char) -> bool {
    is_in(INVISIBLE, c)
}

/// Unicode's private use characters (Co) and noncharacters: they mean nothing outside one font or
/// program, and in the shell's icon font they would be its icons.
fn is_private(c: char) -> bool {
    matches!(c, '\u{E000}'..='\u{F8FF}' | '\u{FDD0}'..='\u{FDEF}' | '\u{F0000}'..='\u{10FFFF}')
        || u32::from(c) & 0xFFFE == 0xFFFE
}

/// Unicode's line and paragraph separators: a second line in a text that is one line, and one more
/// spelling of a line break in a text that may have them.
fn is_line_separator(c: char) -> bool {
    matches!(c, '\u{2028}' | '\u{2029}')
}

/// Shows nothing of its own: white space, and the characters no Unicode property calls blank: the
/// Braille cell without dots, the object replacement character, the Egyptian blanks and the musical
/// null notehead. Fine between other characters, not as the whole text, and no base for a mark.
fn is_blank(c: char) -> bool {
    c.is_whitespace()
        || matches!(
            c,
            '\u{2800}' | '\u{FFFC}' | '\u{13441}' | '\u{13442}' | '\u{1D159}'
        )
}

/// Not assigned in Unicode 16.0.0: a font draws a box at most. Not refused, because a newer Unicode
/// version may assign it, but it is not something to see.
fn is_unassigned(c: char) -> bool {
    is_in(UNASSIGNED, c)
}

/// What a character of a text is to the one after it.
#[derive(Clone, Copy, PartialEq)]
enum After {
    /// Neither a mark nor a joiner; a blank too.
    Base,
    Mark,
    Joiner,
}

/// The characters of `s`, one after the other: none that is refused anywhere, the joiners only
/// where they join, a variation selector only directly after the character it varies, a mark only on
/// a character, at most [`MAX_TEXT_MARKS`] marks in a row (selectors count), and something to see.
/// The text is judged as it is written, not normalised.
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
    let mut base = false; // the last character that is no mark and no joiner is there and no blank
    let mut joining = false; // a joiner waits for the visible character after it (marks may come first)
    let mut after = After::Mark; // what the last character is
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
        if is_private(c) {
            return refused(codes::TEXT_PRIVATE_USE, "private use character", c);
        }
        if is_joiner(c) {
            if after == After::Joiner || !base {
                return lone_joiner();
            }
            joining = true;
            after = After::Joiner;
        } else if is_combining_mark(c) {
            if is_variation_selector(c) && !(base && after == After::Base) {
                return Err((
                    codes::TEXT_ZERO_WIDTH,
                    format!(
                        "The text contains the variation selector U+{:04X} that is not directly \
                         after a visible character; remove it.",
                        c as u32
                    ),
                ));
            }
            if !base {
                return Err((
                    codes::TEXT_MARKS,
                    format!(
                        "The text contains the combining mark U+{:04X} at its start or after a \
                         space, where it has no character to stand on; it would be drawn over \
                         something else.",
                        c as u32
                    ),
                ));
            }
            after = After::Mark;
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
            base = !is_blank(c);
            if joining && !base {
                return lone_joiner();
            }
            joining = false;
            after = After::Base;
            marks = 0;
            visible |= base && !is_unassigned(c);
        }
    }
    if joining {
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
/// characters (a joiner only between visible ones, a variation selector only after one), no private
/// use characters, combining marks only on a character and not in stacks, something to see, no
/// markup, no inline links.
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

    /// The ranges of the characters `class` matches, by the Unicode data of the regex crate.
    fn ranges(class: &str) -> Vec<(u32, u32)> {
        let class = Regex::new(class).expect("class");
        let mut table: Vec<(u32, u32)> = Vec::new();
        for c in '\0'..=char::MAX {
            if class.is_match(c.encode_utf8(&mut [0; 4])) {
                let n = u32::from(c);
                match table.last_mut() {
                    // The surrogates are no characters: a range may span them.
                    Some(last) if last.1 + 1 == n => last.1 = n,
                    _ => table.push((n, n)),
                }
            }
        }
        table
    }

    /// `INVISIBLE` is what its comment says.
    #[test]
    fn the_table_is_unicodes() {
        let table = ranges(
            r"[[\p{Default_Ignorable_Code_Point}\p{Cf}]--[\x{FE00}-\x{FE0F}\x{E0100}-\x{E01EF}\p{Join_Control}\p{Bidi_Control}\p{Prepended_Concatenation_Mark}]]",
        );
        let printed: String = table
            .iter()
            .map(|(a, b)| format!("    (0x{a:04X}, 0x{b:04X}),\n"))
            .collect();
        assert!(INVISIBLE == table, "INVISIBLE should be:\n{printed}");
    }

    /// `UNASSIGNED` is Unicode's too, and both tables are in the order `is_in` needs.
    #[test]
    fn the_unassigned_characters_are_unicodes() {
        let table = ranges(r"\p{Cn}");
        let rows: Vec<String> = table
            .chunks(6)
            .map(|row| {
                let row: Vec<String> = row
                    .iter()
                    .map(|(a, b)| format!("(0x{a:04X}, 0x{b:04X})"))
                    .collect();
                format!("    {},\n", row.join(", "))
            })
            .collect();
        assert!(
            UNASSIGNED == table,
            "UNASSIGNED should be:\n{}",
            rows.concat()
        );
        assert!(INVISIBLE.is_sorted() && UNASSIGNED.is_sorted());
    }

    /// The marks and the small sets of this file are Unicode's too.
    #[test]
    fn marks_joiners_and_direction_characters_are_unicodes() {
        let unassigned = Regex::new(r"\p{Cn}").expect("class");
        for (class, is) in [
            (r"\p{M}", is_combining_mark as fn(char) -> bool),
            (r"\p{Join_Control}", is_joiner),
            (r"\p{Bidi_Control}", is_bidi),
            (r"[\p{Co}\p{Noncharacter_Code_Point}]", is_private),
            (
                r"[\p{Variation_Selector}--[\x{180B}-\x{180F}]]",
                is_variation_selector,
            ),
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
