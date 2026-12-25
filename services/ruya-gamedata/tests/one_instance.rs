//! `ruya-gamedata` runs once, and a call that is not a start starts nothing (RUY-2270).

use std::path::Path;

use ruya_contract_test::one_instance::{assert_one_instance, Service};

#[test]
fn it_runs_once_and_ends_when_the_bus_is_lost() {
    assert_one_instance(&Service {
        program: env!("CARGO_BIN_EXE_ruya-gamedata"),
        bus_name: "org.ruyaos.GameData1",
        env: |state| {
            let image = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../image/rootfs");
            vec![
                (
                    "RUYA_GAMEDATA_SYSTEMS",
                    image.join("usr/share/ruyaos/systems.toml"),
                ),
                ("RUYA_GAMEDATA_STATE", state.join("state")),
                ("RUYA_GAMEDATA_COLLECTION", state.join("roms")),
                ("RUYA_GAMEDATA_STAGE", state.join("stage")),
                ("RUYA_GAMEDATA_ART", state.join("art")),
                ("RUYA_GAMEDATA_VIEW", state.join("view")),
                ("RUYA_GAMEDATA_ART_VIEW", state.join("art-view")),
                ("RUYA_GAMEDATA_MEDIA", state.join("media")),
                ("RUYA_GAMEDATA_ROMFETCH", state.join("romfetch.sock")),
                ("RUYA_GAMEDATA_ROMIMPORT", state.join("romimport.sock")),
            ]
        },
    });
}
