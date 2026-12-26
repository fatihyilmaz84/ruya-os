//! RUY-2325: the sound cards stay PipeWire's when the compositor's session ends, so their nodes belong
//! to a group whose one member is ruya-shell. The rule and the group are files of the image.

use ruya_contract_test::unit_files::repo_file;

fn lines_of<'a>(text: &'a str, with: &str) -> Vec<&'a str> {
    text.lines()
        .filter(|l| !l.starts_with('#') && l.contains(with))
        .collect()
}

#[test]
fn every_node_of_a_sound_card_is_the_groups() {
    let rule = repo_file("image/rootfs/usr/lib/udev/rules.d/71-ruya-sound.rules");
    assert_eq!(
        lines_of(&rule, ""),
        [
            r#"SUBSYSTEM=="sound", GROUP="ruya-sound", OPTIONS+="static_node=snd/seq", OPTIONS+="static_node=snd/timer""#
        ]
    );
}

#[test]
fn the_shell_is_the_one_member_of_the_group() {
    let sysusers = repo_file("image/rootfs/usr/lib/sysusers.d/ruyaos.conf");
    assert_eq!(
        lines_of(&sysusers, "ruya-sound"),
        ["g ruya-sound -", "m ruya-shell ruya-sound"]
    );
}
