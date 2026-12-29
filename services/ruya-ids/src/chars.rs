//! What the characters of a shown text are: one home for the classes the `.play` text rule
//! (`ruya-play-format`) and the profile name rule (`ruya-profiles`) both judge by. Each caller
//! says what it refuses.

/// Unicode's Bidi_Control.
pub fn is_bidi(c: char) -> bool {
    matches!(c, '\u{061C}' | '\u{200E}' | '\u{200F}' | '\u{202A}'..='\u{202E}' | '\u{2066}'..='\u{2069}')
}

/// Unicode's Join_Control, ZWNJ and ZWJ: invisible, but Persian, Hindi, Bengali and emoji need them
/// between two characters.
pub fn is_joiner(c: char) -> bool {
    matches!(c, '\u{200C}' | '\u{200D}')
}

/// The variation selectors VS1 to VS256: invisible marks that choose the form of the character
/// before them (an emoji's colour form, a variant of an ideograph).
pub fn is_variation_selector(c: char) -> bool {
    matches!(c, '\u{FE00}'..='\u{FE0F}' | '\u{E0100}'..='\u{E01EF}')
}

/// The invisible characters no text may have: Unicode 16.0.0's Default_Ignorable_Code_Point and
/// general category Cf, without the variation selectors ([`is_variation_selector`]), Join_Control
/// and Bidi_Control (their own rules) and Prepended_Concatenation_Mark (drawn). Among them the tag
/// characters, the Hangul fillers, the soft hyphen, the zero-width space, and three kinds of
/// invisible mark: U+034F, the Khmer inherent vowels and the Mongolian selectors. Some real
/// spellings use them; play-packages.md ("Text") says what to write instead in a package. Generated:
/// `the_table_is_unicodes` below derives it from regex-syntax's copy of the Unicode Character
/// Database and prints it when it differs.
pub const INVISIBLE: &[(u32, u32)] = &[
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
pub fn is_in(ranges: &[(u32, u32)], c: char) -> bool {
    let c = u32::from(c);
    let at = ranges.partition_point(|&(_, to)| to < c);
    ranges.get(at).is_some_and(|&(from, _)| from <= c)
}

pub fn is_invisible(c: char) -> bool {
    is_in(INVISIBLE, c)
}

/// Unicode's private use characters (Co) and noncharacters: they mean nothing outside one font or
/// program, and in the shell's icon font they would be its icons.
pub fn is_private(c: char) -> bool {
    matches!(c, '\u{E000}'..='\u{F8FF}' | '\u{FDD0}'..='\u{FDEF}' | '\u{F0000}'..='\u{10FFFF}')
        || u32::from(c) & 0xFFFE == 0xFFFE
}

/// Unicode's line and paragraph separators: a second line in a text that is one line, and one more
/// spelling of a line break in a text that may have them.
pub fn is_line_separator(c: char) -> bool {
    matches!(c, '\u{2028}' | '\u{2029}')
}

/// Shows nothing of its own: white space, and the characters no Unicode property calls blank: the
/// Braille cell without dots, the object replacement character, the Egyptian blanks and the musical
/// null notehead. Fine between other characters, not as the whole text, and no base for a mark.
pub fn is_blank(c: char) -> bool {
    c.is_whitespace()
        || matches!(
            c,
            '\u{2800}' | '\u{FFFC}' | '\u{13441}' | '\u{13442}' | '\u{1D159}'
        )
}

#[cfg(test)]
mod tests {
    use super::*;
    use regex::Regex;

    /// `INVISIBLE` is what its comment says.
    #[test]
    fn the_table_is_unicodes() {
        let class = Regex::new(
            r"[[\p{Default_Ignorable_Code_Point}\p{Cf}]--[\x{FE00}-\x{FE0F}\x{E0100}-\x{E01EF}\p{Join_Control}\p{Bidi_Control}\p{Prepended_Concatenation_Mark}]]",
        )
        .expect("class");
        let differ: Vec<String> = ('\0'..=char::MAX)
            .filter(|&c| is_invisible(c) != class.is_match(c.encode_utf8(&mut [0; 4])))
            .map(|c| format!("U+{:04X}", u32::from(c)))
            .collect();
        assert!(
            differ.is_empty(),
            "INVISIBLE is not Unicode's at {differ:?}"
        );
        assert!(INVISIBLE.is_sorted());
    }
}
