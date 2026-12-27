//! The shell's D-Bus clients read as many values as the contract answers. `statusOf(reply, n)`
//! (`shell/src/dbus/DBusValues.h`) takes a reply of any other length for "failed", and no mock can show a
//! wrong number, so every number is read from the source here and held to `api/dbus` (RUY-56).

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

use ruya_contract_test::{contract_dir, parse, read_contract, Members};

/// Where the clients are. Of this folder only `DBus*.cpp` is read: `scripts/test-parts.json` declares it.
const SOURCES: [&str; 2] = ["shell", "src"];

fn repo() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../..")
}

#[derive(Clone, Copy)]
enum Reads {
    /// The number of values, no other.
    Exactly,
    /// At least that many.
    AtLeast,
    /// The value with this index.
    Index,
}

/// The functions that read a reply: which of their arguments is the number. `ask` is game data's,
/// `getRecord` the update client's.
const READERS: [(&str, usize, Reads); 5] = [
    ("statusOf", 1, Reads::Exactly),
    ("ask", 3, Reads::Exactly),
    ("callService", 4, Reads::AtLeast),
    ("readArgument", 3, Reads::Index),
    ("getRecord", 1, Reads::Index),
];

/// The functions that take a method's name: which of their arguments it is. `call` is storage's.
const NAMING: [(&str, usize); 3] = [("createMethodCall", 3), ("call", 0), ("getRecord", 0)];

/// The helpers that pass on a number they were given: every call of them is looked at instead.
const HELPERS: [&str; 3] = [
    "void ask(",
    "::getRecord(const QString &method,",
    "::call(const char *method,",
];

/// The arguments of every call of `function` in `code`.
fn calls(code: &str, function: &str) -> Vec<Vec<String>> {
    let mut found = Vec::new();
    for (at, name) in code.match_indices(&format!("{function}(")) {
        let before = code[..at].chars().next_back();
        if before.is_some_and(|c| c.is_alphanumeric() || c == '_') {
            continue;
        }
        let (mut arguments, mut depth, mut quoted) = (vec![String::new()], 0, false);
        for c in code[at + name.len()..].chars() {
            match c {
                '"' => quoted = !quoted,
                _ if quoted => {}
                ')' if depth == 0 => break,
                '(' | '{' | '[' => depth += 1,
                ')' | '}' | ']' => depth -= 1,
                ',' if depth == 0 => {
                    arguments.push(String::new());
                    continue;
                }
                _ => {}
            }
            arguments.last_mut().unwrap().push(c);
        }
        found.push(arguments.iter().map(|a| a.trim().to_owned()).collect());
    }
    found
}

/// The text of `"X"` or `QStringLiteral("X")`.
fn literal(argument: &str) -> Option<String> {
    let inner = argument.strip_prefix("QStringLiteral(").unwrap_or(argument);
    Some(inner.strip_prefix('"')?.split('"').next()?.to_owned())
}

/// How many reads one client has, and those that do not fit the contract.
fn check(source: &str, contracts: &BTreeMap<String, Members>) -> (usize, Vec<String>) {
    let lines = source.lines().map(|l| l.split("//").next().unwrap());
    let code = lines.collect::<Vec<_>>().join("\n");
    let interface = code
        .split_once("const QString Interface = QStringLiteral(")
        .and_then(|(_, rest)| literal(rest));
    let members = interface.as_ref().and_then(|i| contracts.get(i));
    let (mut reads_seen, mut wrong) = (0, Vec::new());
    for function in code.split("\n}\n") {
        if HELPERS.iter().any(|h| function.contains(h)) {
            continue;
        }
        let named = NAMING
            .iter()
            .flat_map(|&(by, n)| calls(function, by).into_iter().map(move |a| (a, n)));
        let mut methods: Vec<String> = named
            .filter_map(|(arguments, n)| literal(arguments.get(n)?))
            .collect();
        // A helper that is given the name and has the number itself: for every name it is called with.
        let given = function
            .split_once("(const QString &method,")
            .and_then(|(before, _)| before.rsplit("::").next());
        if let (Some(helper), true) = (given, methods.is_empty()) {
            let callers = calls(&code, helper);
            methods.extend(callers.iter().filter_map(|a| literal(&a[0])));
        } else if methods.len() > 1 {
            methods.clear(); // which one the number is for cannot be told
        }
        for (reader, n, reads) in READERS {
            for arguments in calls(function, reader) {
                reads_seen += 1;
                let number = arguments.get(n).and_then(|a| a.parse::<usize>().ok());
                let (Some(number), false) = (number, methods.is_empty()) else {
                    wrong.push(format!("{reader}: no one number and method: {arguments:?}"));
                    continue;
                };
                for method in &methods {
                    let shape = members.and_then(|m| m.get(&format!("method {method}")));
                    let Some(there) = shape.map(|s| s.matches("out:").count()) else {
                        wrong.push(format!("no method {method} in {interface:?}"));
                        continue;
                    };
                    let fits = match reads {
                        Reads::Exactly => number == there,
                        Reads::AtLeast => number <= there,
                        Reads::Index => number < there,
                    };
                    if !fits {
                        wrong.push(format!(
                            "{method}: {reader} with {number}, the contract answers {there}"
                        ));
                    }
                }
            }
        }
    }
    (reads_seen, wrong)
}

fn contracts() -> BTreeMap<String, Members> {
    let files = std::fs::read_dir(contract_dir()).unwrap();
    let names = files.map(|f| f.unwrap().file_name().into_string().unwrap());
    names
        .filter(|name| name.ends_with(".xml"))
        .flat_map(|name| parse(&read_contract(&name)).unwrap())
        .collect()
}

/// `DBus*.cpp` below this folder.
fn clients(folder: &Path, into: &mut Vec<PathBuf>) {
    for entry in std::fs::read_dir(folder).unwrap() {
        let path = entry.unwrap().path();
        let name = path.file_name().unwrap().to_string_lossy().into_owned();
        if path.is_dir() {
            clients(&path, into);
        } else if name.starts_with("DBus") && name.ends_with(".cpp") {
            into.push(path);
        }
    }
}

#[test]
fn every_client_reads_as_many_values_as_the_contract_answers() {
    let contracts = contracts();
    let mut files = Vec::new();
    clients(&repo().join(SOURCES.join("/")), &mut files);
    let (mut reads_seen, mut wrong) = (0, Vec::new());
    for file in files {
        let (seen, bad) = check(&std::fs::read_to_string(&file).unwrap(), &contracts);
        reads_seen += seen;
        let name = file.file_name().unwrap().to_string_lossy().into_owned();
        wrong.extend(bad.iter().map(|w| format!("{name}: {w}")));
    }
    assert!(wrong.is_empty(), "{}", wrong.join("\n"));
    // A renamed reader is not found any more: it shows here.
    assert!(reads_seen >= 40, "only {reads_seen} reads found");
}

#[test]
fn a_wrong_number_a_wrong_name_and_a_second_method_are_found() {
    let contracts = contracts();
    let client = |body: &str| {
        let interface =
            "const QString Interface = QStringLiteral(\"org.ruyaos.Devices1.Storage\");";
        check(
            &format!("{interface}\nvoid X::y()\n{{\n{body}\n}}\n"),
            &contracts,
        )
    };
    let status = |method: &str, number: usize| {
        client(&format!(
            "call(\"{method}\", {{id, \"a, (b\"}}, [this](const QDBusMessage &reply) {{\n\
             done(ruya::dbus::statusOf(reply, {number})); // statusOf(reply, 9)\n}});"
        ))
    };
    assert_eq!(status("SaveReport", 2), (1, vec![]));
    let wrong = "SaveReport: statusOf with 1, the contract answers 2";
    assert_eq!(status("SaveReport", 1), (1, vec![wrong.to_owned()]));
    assert_eq!(status("SaveReports", 2).1.len(), 1);
    let two =
        "call(\"Eject\", {id}, done);\ncall(\"CancelScan\", {id}, done);\nstatusOf(reply, 1);";
    assert_eq!(client(two).1.len(), 1);
    let index = |number: usize| {
        let message = "QDBusMessage::createMethodCall(S, P, I, QStringLiteral(\"ListVolumes\"))";
        client(&format!(
            "ruya::readArgument(this, m_bus, {message}, {number}, a, b);"
        ))
    };
    assert_eq!(index(0), (1, vec![]));
    assert_eq!(index(1).1.len(), 1);
}
