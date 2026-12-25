//! Why `Inspect` refuses a package (RUY-2268): the code the shell picks its sentence by comes first,
//! and the journal says the code and the path.

mod common;

use common::*;
use ruya_play::{InspectReport, JobStatus, MethodStatus};
use ruya_play_format::FolderSource;
use std::sync::Arc;

fn inspect(pkg: Pkg) -> InspectReport {
    let mut setup = Setup::with(pkg);
    setup.art = Box::new(PassArt);
    let (status, report) = setup.build().importer.inspect(&pkg_path("game.play"));
    assert_eq!(status, MethodStatus::Ok);
    report.unwrap()
}

/// The folder a maker has before `ruya-pack build`: whole, without `play.files`.
#[test]
fn a_package_that_was_never_built_says_so_first() {
    let dir = tempfile::tempdir().unwrap();
    let fx = game();
    for (path, bytes) in &fx.files {
        let file = dir.path().join(path);
        std::fs::create_dir_all(file.parent().unwrap()).unwrap();
        std::fs::write(file, bytes).unwrap();
    }
    std::fs::write(dir.path().join("play.json"), fx.manifest.to_string()).unwrap();
    let read = || {
        let root = dir.path().to_path_buf();
        inspect(Pkg::Custom(Arc::new(move || {
            Box::new(FolderSource::new(&root))
        })))
    };
    let report = read();
    assert_eq!(report.verdict, JobStatus::InvalidPackage);
    assert_eq!(report.problems[0].code, "package.no_table");
    assert_eq!(
        report.log_lines("inspect-1")[0],
        "ruya-play: inspect-1 invalid-package: package.no_table play.files: The package has no play.files at its root."
    );

    // A signature says that it was built: this copy lost its table, so it is damaged (RUY-2280).
    std::fs::write(dir.path().join("play.sig"), b"{}").unwrap();
    let report = read();
    assert_eq!(report.verdict, JobStatus::InvalidPackage);
    assert_eq!(report.problems[0].code, "package.missing_file");
    assert_eq!(report.problems[0].path, "play.files");
}

#[test]
fn an_incomplete_copy_names_the_file_and_a_good_package_logs_nothing() {
    let mut fx = game();
    fx.table_override = Some(fx.table());
    let at = fx.files.iter().position(|(p, _)| p.starts_with("payload/"));
    let (path, _) = fx.files.remove(at.unwrap());
    let report = inspect(Pkg::signed(&fx));
    assert_eq!(report.verdict, JobStatus::InvalidPackage);
    let lines = report.log_lines("inspect-2");
    let start = format!("ruya-play: inspect-2 invalid-package: package.missing_file {path}: ");
    assert!(lines[0].starts_with(&start), "{lines:?}");

    let good = inspect(Pkg::signed(&game()));
    assert_eq!(good.verdict, JobStatus::Ok);
    assert!(good.log_lines("inspect-3").is_empty());
}
