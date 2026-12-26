//! RUY-2340: GetControllerChoice, SetControllerChoice and ControllerChoiceChanged of Library1 as a
//! caller has them, over a connected pair without a bus. The rule itself is `controller.rs`'.

use std::path::Path;

use futures_lite::{future, StreamExt};
use ruya_library::dbus::{LibraryIface, Sources, OBJECT_PATH};
use ruya_library::flatpak::FixtureLister;
use zbus::{Connection, MessageStream};

mod common;
use common::{choice_files, files, full_deployment, put, served, FULL_ROW};

const PLAY: &str = "flatpak:play.com.example.starhopper";
const EMULATOR: &str = "flatpak:org.example.Emu";
const PLAIN: &str = "flatpak:org.example.App";

/// The full `.play` app of `common` with `run.runner` and, when `hint` says so, `controller_pads`, an
/// emulator and a plain app.
fn library(root: &Path, state: &Path, runner: &str, hint: Option<&str>) -> LibraryIface {
    full_deployment(root);
    let mut manifest: serde_json::Value = serde_json::from_str(common::PLAY_JSON).unwrap();
    manifest["run"] = serde_json::json!({ "runner": runner });
    if let Some(hint) = hint {
        manifest["controller_pads"] = hint.into();
    }
    put(
        &files(root, "com.example.starhopper").join("play.json"),
        manifest.to_string().as_bytes(),
    );
    let rows = format!("org.example.App\tApp\tflathub\norg.example.Emu\tEmu\tflathub\n{FULL_ROW}");
    let systems = ruya_systems::Systems::parse(
        "[[system]]\nid = \"psx\"\nname = \"PlayStation\"\nlibretro = \"P\"\n",
    )
    .unwrap();
    let metainfo =
        r#"<component><custom><value key="x-ruya-systems">psx</value></custom></component>"#;
    LibraryIface::new(Sources {
        lister: Box::new(FixtureLister::new(&rows).with_metainfo("org.example.Emu", metainfo)),
        play_root: root.to_path_buf(),
        play_runners: root.join("runners"),
        choices_dir: state.to_path_buf(),
        systems: Some(systems),
    })
}

async fn get(caller: &Connection, profile: &str, id: &str) -> [String; 4] {
    let reply = caller
        .call_method(
            None::<&str>,
            OBJECT_PATH,
            Some("org.ruyaos.Library1"),
            "GetControllerChoice",
            &(profile, id),
        )
        .await
        .unwrap();
    let (status, choice, pads, why) = reply.body().deserialize().unwrap();
    [status, choice, pads, why]
}

async fn set(caller: &Connection, profile: &str, id: &str, choice: &str) -> String {
    caller
        .call_method(
            None::<&str>,
            OBJECT_PATH,
            Some("org.ruyaos.Library1"),
            "SetControllerChoice",
            &(profile, id, choice),
        )
        .await
        .unwrap()
        .body()
        .deserialize()
        .unwrap()
}

/// What ControllerChoiceChanged said since the last look: it is sent before the call's answer.
async fn changes(messages: &mut MessageStream) -> Vec<(String, String, String)> {
    let mut said = Vec::new();
    while let Some(Some(message)) = future::poll_once(messages.next()).await {
        let message = message.unwrap();
        if message
            .header()
            .member()
            .is_some_and(|m| m == "ControllerChoiceChanged")
        {
            said.push(message.body().deserialize().unwrap());
        }
    }
    said
}

#[test]
fn the_choice_is_per_profile_told_and_survives_a_restart() {
    let (root, state) = (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
    future::block_on(async {
        let lib = library(root.path(), state.path(), "proton", None);
        let (_server, caller) = served(lib).await;
        let mut messages = MessageStream::from(&caller);
        assert_eq!(
            get(&caller, "p1", PLAY).await,
            ["ok", "auto", "xbox", "kind"]
        );
        assert_eq!(set(&caller, "p1", PLAY, "auto").await, "ok");
        assert!(changes(&mut messages).await.is_empty(), "it was auto");

        assert_eq!(set(&caller, "p1", PLAY, "match").await, "ok");
        let told = ("p1".to_owned(), PLAY.to_owned(), "match".to_owned());
        assert_eq!(changes(&mut messages).await, [told]);
        assert_eq!(set(&caller, "p1", PLAY, "match").await, "ok");
        assert!(changes(&mut messages).await.is_empty(), "no change");
        assert_eq!(set(&caller, "p2", EMULATOR, "match").await, "ok");
        assert_eq!(
            get(&caller, "p2", PLAY).await,
            ["ok", "auto", "xbox", "kind"]
        );
    });
    future::block_on(async {
        let lib = library(root.path(), state.path(), "proton", None);
        let (_server, caller) = served(lib).await;
        assert_eq!(
            get(&caller, "p1", PLAY).await,
            ["ok", "match", "match", "player"]
        );
        assert_eq!(
            get(&caller, "p2", EMULATOR).await,
            ["ok", "match", "match", "player"]
        );
        for (profile, id) in [("p1", PLAY), ("p2", EMULATOR)] {
            assert_eq!(set(&caller, profile, id, "auto").await, "ok");
        }
        assert_eq!(choice_files(state.path()), 0, "nothing is left to store");
        assert_eq!(
            get(&caller, "p2", EMULATOR).await,
            ["ok", "auto", "xbox", "kind"]
        );
    });
}

/// The installed package's own word, read from its play.json; one the console does not know is none.
#[test]
fn the_package_says_which_controller_and_the_player_goes_first() {
    let answer = |runner: &str, hint: Option<&str>, choice: &str| {
        let (root, state) = (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
        future::block_on(async {
            let lib = library(root.path(), state.path(), runner, hint);
            let (_server, caller) = served(lib).await;
            assert_eq!(set(&caller, "p1", PLAY, choice).await, "ok");
            get(&caller, "p1", PLAY).await
        })
    };
    let rows = [
        ("native", None, "auto", ["match", "kind"]),
        ("wine", None, "auto", ["xbox", "kind"]),
        ("native", Some("xbox"), "auto", ["xbox", "package"]),
        ("wine", Some("match"), "auto", ["match", "package"]),
        ("wine", Some("match"), "xbox", ["xbox", "player"]),
        ("native", Some("dualsense"), "auto", ["match", "kind"]),
    ];
    for (runner, hint, choice, [pads, why]) in rows {
        assert_eq!(
            answer(runner, hint, choice),
            ["ok", choice, pads, why],
            "{runner} {hint:?} {choice}"
        );
    }
}

#[test]
fn what_has_no_choice_is_refused_and_nothing_is_stored() {
    let (root, state) = (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
    future::block_on(async {
        let lib = library(root.path(), state.path(), "native", None);
        let (_server, caller) = served(lib).await;
        let mut messages = MessageStream::from(&caller);
        let rows = [
            ("p1", PLAIN, "match", "no_choice"),
            ("p1", "steam:220", "match", "no_choice"),
            ("p1", "flatpak:org.example.Gone", "match", "unknown"),
            ("../x", PLAY, "match", "invalid"),
            ("", PLAY, "match", "invalid"),
        ];
        for (profile, id, choice, status) in rows {
            assert_eq!(set(&caller, profile, id, choice).await, status, "{id}");
            assert_eq!(
                get(&caller, profile, id).await,
                [status, "", "", ""],
                "{id}"
            );
        }
        for choice in ["", "Match", "dualsense", "package"] {
            assert_eq!(set(&caller, "p1", PLAY, choice).await, "invalid");
        }
        assert!(changes(&mut messages).await.is_empty());
        assert_eq!(choice_files(state.path()), 0);
    });
}
