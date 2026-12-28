//! The image's catalogue, and the shell's copy of its colours.

use ruya_contract_test::unit_files::repo_file;
use ruya_looks::{Looks, LOOKS_FILE};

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
