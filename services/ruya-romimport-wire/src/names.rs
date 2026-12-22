//! The one form in which a name of somebody else's drive is shown.

use crate::limits::MAX_PATH;

/// Somebody else's path as the job record may show it: every character `ruya_ids::plain_text`
/// refuses becomes `?`, and it is cut to [`MAX_PATH`] bytes. The helper sends a problem's names and
/// journals them in this form (RUY-1868); [`crate::wire::decode`] checks a path's length only, so
/// `ruya-gamedata` applies it again to every name it keeps for a record (RUY-1918): a path it
/// receives is an unprivileged process's word. A shown name is shown unchanged.
pub fn shown(path: &str) -> String {
    let mut out = String::new();
    for c in path.chars() {
        let c = if ruya_ids::plain_char(c) { c } else { '?' };
        if out.len() + c.len_utf8() > MAX_PATH {
            break;
        }
        out.push(c);
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn shown_replaces_what_is_not_plain() {
        assert_eq!(shown("a\u{1b}[31mb\u{202e}c"), "a?[31mb?c");
        assert_eq!(shown(&"é".repeat(MAX_PATH)).len(), MAX_PATH);
    }
}
