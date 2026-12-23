//! RUY-458, ADR-063: an installed Flatpak's icon through the interface the service serves (its
//! rules, without a bus). The list never waits for the picture helper, and what the helper does
//! wrong costs an icon and nothing else. The image's files give the library its picture folder.

use std::collections::HashMap;
use std::path::Path;
use std::sync::mpsc::{channel, Receiver};
use std::sync::Arc;
use std::time::Duration;

use ruya_artvet_wire::client::{NoPicture, Why};
use ruya_contract_test::unit_files::{one, repo_file};
use ruya_library::dbus::{Dict, LibraryIface, Sources};
use ruya_library::pictures::{IconWorker, Vet, CACHE_DIR, FILE_MODE};

mod common;
use common::{full_deployment, listed, Lister, FULL_ROW};

const APP: &str = "org.example.App";
const ROW: &str = "org.example.App\tApp\tflathub\n";
const SOON: Duration = Duration::from_secs(30);

fn library(root: &Path, lister: Lister) -> (Arc<LibraryIface>, Receiver<()>) {
    let state = root.join("state");
    std::fs::create_dir_all(&state).unwrap();
    std::fs::create_dir_all(root.join("cache")).unwrap();
    let (wanted, queue) = channel();
    let lib = LibraryIface::new(Sources {
        lister: Box::new(lister),
        play_root: root.to_path_buf(),
        play_runners: root.join("runners"),
        choices_dir: state,
        systems: None,
    })
    .with_icon_worker(wanted);
    (Arc::new(lib), queue)
}

fn worker(root: &Path, vet: Vet) -> IconWorker {
    IconWorker::new(&root.join("cache"), root, &root.join("image"), vet)
}

/// One pass, as `main.rs` runs it; how often the served list changed.
fn pass(lib: &LibraryIface, worker: &mut IconWorker) -> usize {
    let (apps, complete) = lib.icons_wanted();
    let mut changed = 0;
    worker.pass(&apps, complete, &mut |icons| {
        changed += usize::from(lib.set_icons(icons));
    });
    changed
}

fn put_icon(root: &Path, bytes: &[u8]) {
    let folder = root.join("appstream/flathub/x86_64/active/icons/128x128");
    std::fs::create_dir_all(&folder).unwrap();
    std::fs::write(folder.join(format!("{APP}.png")), bytes).unwrap();
}

/// `art.icon` of each record ListItems serves, by id.
fn icons(lib: &LibraryIface) -> HashMap<String, Option<String>> {
    listed(lib, "")
        .iter()
        .map(|rec: &Dict| {
            let id = String::try_from(rec["id"].try_clone().unwrap()).unwrap();
            let art = HashMap::<String, String>::try_from(rec["art"].try_clone().unwrap()).unwrap();
            (id, art.get("icon").cloned())
        })
        .collect()
}

#[test]
fn the_list_answers_while_the_helper_hangs_and_a_failed_helper_costs_only_the_icon() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path();
    let item = format!("flatpak:{APP}");
    full_deployment(root);
    put_icon(root, b"a");
    let lister = Lister::default();
    lister.set(&format!("{ROW}{FULL_ROW}"));
    let (lib, queue) = library(root, lister);
    queue.try_recv().expect("the first scan asks for a pass");

    // A helper that has the picture and answers when the test says.
    let (has_it, asked) = channel();
    let (say, answer) = channel::<Result<Vec<u8>, NoPicture>>();
    let vet: Vet = Box::new(move |_, _| {
        has_it.send(()).unwrap();
        answer.recv_timeout(SOON).expect("the test answers")
    });
    let mut icon_worker = worker(root, vet);
    let theirs = lib.clone();
    let hanging = std::thread::spawn(move || {
        let changed = pass(&theirs, &mut icon_worker);
        (changed, icon_worker)
    });
    asked.recv_timeout(SOON).expect("the helper is asked");
    let list = icons(&lib);
    assert_eq!(list.len(), 2);
    assert_eq!(list[&item], None, "served without an icon meanwhile");
    assert!(!lib.refresh(), "a scan does not wait either");
    say.send(Err(NoPicture::Refused(Why::TooLong))).unwrap();
    let (changed, mut icon_worker) = hanging.join().unwrap();
    assert_eq!(changed, 0);
    assert_eq!(icons(&lib)[&item], None);

    // An update brings another picture: ItemsChanged, and the item has it.
    queue.try_recv().expect("the refresh asked for a pass");
    put_icon(root, b"b");
    say.send(Ok(b"webp".to_vec())).unwrap();
    assert_eq!(pass(&lib, &mut icon_worker), 1);
    let list = icons(&lib);
    let path = list[&item].as_deref().expect("an icon");
    assert_eq!(std::fs::read(path).unwrap(), b"webp");
    assert!(Path::new(path).starts_with(root.join("cache")));
    let play = &list["flatpak:play.com.example.starhopper"];
    assert!(
        play.as_deref().unwrap().ends_with("icon-512.webp"),
        "the package's own"
    );
}

/// Point 5: the folder is the library's only new writable path, and the shell reads it through the
/// group its setgid bit gives.
#[test]
fn the_image_gives_the_library_its_picture_folder_and_nothing_else() {
    let unit = repo_file("image/rootfs/usr/lib/systemd/system/ruya-library.service");
    // "-": a missing folder never stops Library1 (RUY-2119).
    assert_eq!(one(&unit, "ReadWritePaths"), format!("-{CACHE_DIR}"));
    assert_eq!(one(&unit, "ProtectSystem"), "strict");
    assert_eq!(one(&unit, "RestrictAddressFamilies"), "AF_UNIX");
    assert_eq!(one(&unit, "StateDirectory"), "ruyaos/library");
    let tmpfiles = repo_file("image/rootfs/usr/lib/tmpfiles.d/ruyaos.conf");
    let want = format!("d {CACHE_DIR} 2750 ruya-library ruya-shell -");
    assert!(tmpfiles.lines().any(|l| l == want), "no '{want}'");
    assert_eq!(FILE_MODE, 0o640);
}

/// Every name the sources take from `ruya_play_art`, the crate that has the decoders; the crate
/// itself, taken under another name, is "".
fn play_art_names(code: &str) -> Vec<String> {
    let word = |c: char| c.is_alphanumeric() || c == '_' || c == '*';
    code.split("ruya_play_art")
        .skip(1)
        .flat_map(|rest| {
            let taken = rest.strip_prefix("::").unwrap_or("");
            match taken.strip_prefix('{') {
                Some(group) => group.split('}').next().unwrap().split(',').collect(),
                None => vec![taken.split(|c| !word(c)).next().unwrap()],
            }
        })
        .map(|name| name.trim().to_owned())
        .collect()
}

/// Point 1: the library decodes no picture. Of `ruya-play-art` it takes the roles, their limits and
/// the names of a package's files, never a vetting function, and it has no decoder of its own.
#[test]
fn the_library_calls_no_vetting_function_and_has_no_decoder() {
    let allowed = ["Role", "art_roles", "MAX_SCREENSHOTS"];
    let src = Path::new(env!("CARGO_MANIFEST_DIR")).join("src");
    let mut seen = Vec::new();
    for file in std::fs::read_dir(src).unwrap() {
        let path = file.unwrap().path();
        assert!(path.is_file(), "{}: read it here too", path.display());
        let text = std::fs::read_to_string(&path).unwrap();
        let code: Vec<&str> = text
            .lines()
            .filter(|l| !l.trim_start().starts_with("//"))
            .collect();
        for name in play_art_names(&code.join("\n")) {
            assert!(
                allowed.contains(&name.as_str()),
                "{} takes ruya_play_art::{name}",
                path.display()
            );
            seen.push(name);
        }
    }
    assert!(seen.iter().any(|n| n == "Role"), "the scan finds the uses");
    let manifest = include_str!("../Cargo.toml");
    for decoder in ["image", "png", "image-webp", "moxcms", "ruya-artvet"] {
        let has = manifest.lines().any(|l| {
            l.split(['=', '.'])
                .next()
                .is_some_and(|n| n.trim() == decoder)
        });
        assert!(!has, "ruya-library depends on {decoder}");
    }
}

#[test]
fn the_scan_sees_every_way_to_take_a_name() {
    for (code, names) in [
        ("use ruya_play_art::vet_role;", vec!["vet_role"]),
        (
            "use ruya_play_art::{Role, vet_role};",
            vec!["Role", "vet_role"],
        ),
        ("ruya_play_art::vet_thumbnail(b)", vec!["vet_thumbnail"]),
        ("use ruya_play_art::*;", vec!["*"]),
        ("use ruya_play_art as art;", vec![""]),
    ] {
        assert_eq!(play_art_names(code), names, "{code}");
    }
}
