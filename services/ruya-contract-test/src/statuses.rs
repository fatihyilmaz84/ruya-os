//! The status strings a contract's header lists (the `Status strings are stable API:` block) against
//! the ones a service's `Status::ALL` knows: one reader for every service's drift test (RUY-1153:
//! the reader and the rules of ruya-platform's status.rs tests, made shared for ruya-gamedata; the
//! header list and `Status::ALL` hold the same statuses, each once, in the same order).

/// The line that starts the list.
pub const LIST_START: &str = "Status strings are stable API:";

/// The statuses the header lists, in order and with repeats: from the `LIST_START` line to the
/// closing `-->`, each entry is a line `    "<status>"   <description>` (four spaces, then the
/// quote); the continuation lines of a description are indented further and quote other words
/// freely.
pub fn documented_statuses(header: &str) -> Vec<String> {
    let list = header
        .split_once(LIST_START)
        .unwrap_or_else(|| panic!("the XML has no \"{LIST_START}\" list"))
        .1;
    let list = list.split_once("-->").map_or(list, |(list, _)| list);
    list.lines()
        .filter_map(|line| line.strip_prefix("    \""))
        .filter_map(|rest| rest.split_once('"'))
        .map(|(status, _)| status.to_owned())
        .collect()
}

/// One message per status that only one side knows and per status written twice on either side,
/// else one when the orders differ; empty when both lists agree.
pub fn status_drift(header: &str, known: &[&str]) -> Vec<String> {
    let documented = documented_statuses(header);
    let mut problems = Vec::new();
    for (side, list) in [
        (
            "the XML header list",
            documented.iter().map(String::as_str).collect::<Vec<_>>(),
        ),
        ("Status::ALL", known.to_vec()),
    ] {
        for (i, s) in list.iter().enumerate() {
            if list[..i].contains(s) {
                problems.push(format!("\"{s}\" is written twice in {side}"));
            }
        }
    }
    for s in known {
        if !documented.iter().any(|d| d == s) {
            problems.push(format!(
                "\"{s}\" is in Status::ALL but not in the XML header list"
            ));
        }
    }
    for (i, d) in documented.iter().enumerate() {
        if !known.contains(&d.as_str()) && !documented[..i].contains(d) {
            problems.push(format!(
                "\"{d}\" is in the XML header list but not in Status::ALL"
            ));
        }
    }
    if problems.is_empty()
        && documented
            .iter()
            .map(String::as_str)
            .ne(known.iter().copied())
    {
        problems.push("Status::ALL is not in the order of the XML header list".into());
    }
    problems
}

#[cfg(test)]
mod tests {
    use super::*;

    const HEADER: &str = r#"<!--
  Status strings are stable API:
    "ok"                success
    "not-an-app"        the caller is not an app; a waiting "stopping" is another thing
                        "register" quoted in a continuation line
    "saved"             done
-->
<node>
  <!-- "method-comment" is outside the list -->
</node>"#;

    #[test]
    fn only_the_entries_of_the_list_are_read() {
        assert_eq!(documented_statuses(HEADER), ["ok", "not-an-app", "saved"]);
    }

    #[test]
    fn a_status_missing_from_the_header_is_named() {
        let drift = status_drift(HEADER, &["ok", "not-an-app", "saved", "failed"]);
        assert_eq!(
            drift,
            ["\"failed\" is in Status::ALL but not in the XML header list"]
        );
    }

    #[test]
    fn a_status_missing_from_status_all_is_named() {
        let drift = status_drift(HEADER, &["ok", "not-an-app"]);
        assert_eq!(
            drift,
            ["\"saved\" is in the XML header list but not in Status::ALL"]
        );
    }

    #[test]
    fn equal_lists_have_no_drift() {
        assert!(status_drift(HEADER, &["ok", "not-an-app", "saved"]).is_empty());
    }

    #[test]
    fn another_order_is_named() {
        assert_eq!(
            status_drift(HEADER, &["saved", "ok", "not-an-app"]),
            ["Status::ALL is not in the order of the XML header list"]
        );
    }

    #[test]
    fn a_status_written_twice_is_named() {
        let drift = status_drift(HEADER, &["ok", "not-an-app", "saved", "ok"]);
        assert_eq!(drift, ["\"ok\" is written twice in Status::ALL"]);
        let twice = HEADER.replace(
            "    \"saved\"             done",
            "    \"saved\"             done\n    \"ok\"                again",
        );
        let drift = status_drift(&twice, &["ok", "not-an-app", "saved"]);
        assert_eq!(drift, ["\"ok\" is written twice in the XML header list"]);
    }
}
