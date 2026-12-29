//! The image's catalogue, and the shell's copy of its colours, guest grey and avatars.

use ruya_contract_test::unit_files::repo_file;
use ruya_looks::{Looks, GUEST_GREY, LOOKS_FILE};

fn image() -> Looks {
    Looks::parse(&repo_file(&format!("image/rootfs{LOOKS_FILE}"))).unwrap()
}

/// The relative luminance of `#rrggbb` (WCAG 2).
fn luminance(value: &str) -> f64 {
    let part = |at: usize| {
        let c = f64::from(u8::from_str_radix(&value[at..at + 2], 16).unwrap()) / 255.0;
        if c <= 0.04045 {
            c / 12.92
        } else {
            ((c + 0.055) / 1.055).powf(2.4)
        }
    };
    0.2126 * part(1) + 0.7152 * part(3) + 0.0722 * part(5)
}

#[test]
fn the_image_has_the_ten_colours_and_the_light_ink_reads_on_each() {
    let looks = image();
    assert_eq!(looks.colors().len(), 10);
    let ink = luminance("#f2f4f8");
    for color in looks.colors() {
        let contrast = (ink + 0.05) / (luminance(&color.value) + 0.05);
        assert!(contrast >= 4.5, "{}: {contrast:.2}", color.id);
    }
}

/// The shell draws the colours from a table of its own (it has no TOML reader): the same ids and
/// values in the same order.
#[test]
fn the_shell_has_the_same_colours() {
    let header = repo_file("shell/src/profiles/ProfileColors.h");
    let shell: Vec<[String; 2]> = header
        .lines()
        .filter_map(|l| l.trim().strip_prefix("{\""))
        .map(|l| {
            let mut quoted = l.split('"');
            let id = quoted.next().unwrap().to_owned();
            [id, quoted.nth(1).unwrap().to_owned()]
        })
        .collect();
    let looks = image();
    let ours: Vec<[String; 2]> = looks
        .colors()
        .iter()
        .map(|c| [c.id.clone(), c.value.clone()])
        .collect();
    assert_eq!(shell, ours);
}

#[test]
fn the_shell_draws_a_guest_in_the_same_grey() {
    let theme = repo_file("shell/kit/qml/Theme.qml");
    let line = format!("readonly property color guestGrey: \"#{GUEST_GREY:06x}\"");
    assert!(theme.contains(&line), "Theme.qml has no `{line}`");
}

/// The Turkish of the context "Avatars" in the shell's translations, by source text.
fn turkish_names() -> Vec<[String; 2]> {
    fn between<'a>(text: &'a str, open: &str, close: &str) -> Option<&'a str> {
        let rest = &text[text.find(open)? + open.len()..];
        Some(&rest[..rest.find(close)?])
    }
    let ts = repo_file("shell/i18n/ruyashell_tr.ts");
    let context = ts
        .split("</context>")
        .find(|c| c.contains("<name>Avatars</name>"))
        .expect("no context Avatars in ruyashell_tr.ts");
    context
        .split("</message>")
        .filter_map(|m| {
            let source = between(m, "<source>", "</source>")?;
            let tr = between(m, "<translation>", "</translation>")?;
            Some([source.to_owned(), tr.to_owned()])
        })
        .collect()
}

/// The shell lists the avatars from a table of its own: the same ids and spoken names in the same
/// order, and the catalogue's Turkish names in the shell's translations.
#[test]
fn the_shell_has_the_same_avatars() {
    let header = repo_file("shell/src/profiles/ProfileAvatars.h");
    let shell: Vec<[String; 2]> = header
        .lines()
        .filter_map(|l| l.trim().strip_prefix("{\""))
        .map(|l| {
            let mut quoted = l.split('"');
            let id = quoted.next().unwrap().to_owned();
            [id, quoted.nth(3).unwrap().to_owned()]
        })
        .collect();
    let looks = image();
    let ours: Vec<[String; 2]> = looks
        .avatars()
        .iter()
        .map(|a| [a.id.clone(), a.name.clone()])
        .collect();
    assert_eq!(shell, ours);
    let mut turkish = turkish_names();
    let mut wanted: Vec<[String; 2]> = looks
        .avatars()
        .iter()
        .map(|a| [a.name.clone(), a.name_tr.clone()])
        .collect();
    turkish.sort();
    wanted.sort();
    assert_eq!(turkish, wanted);
}
