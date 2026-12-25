//! /usr/libexec/ruya-romimport: one import job, scan or check of `ruya-gamedata` on the connection the
//! socket unit accepted (`ruya-romimport.socket`, `Accept=yes`, `StandardInput=socket`), the steps
//! of `serve.rs`, one journal line, exit. It runs as `ruya-romimport` with no capability, no bus
//! and no network (`ruya-romimport@.service`), on the folder descriptors it was handed, and reads
//! the image's systems file (`ruya_systems::SYSTEMS_FILE`, through `ruya-systems`). It starts no
//! program and is not dumpable (`image/security-baseline.json` `no_exec`, held by
//! `scripts/lint-private-state.ps1` rule 7).

fn main() {
    #[cfg(target_os = "linux")]
    std::process::exit(linux::run());
    #[cfg(not(target_os = "linux"))]
    {
        eprintln!("ruya-romimport: Linux only");
        std::process::exit(1);
    }
}

#[cfg(target_os = "linux")]
mod linux {
    use std::fs::File;
    use std::io::{self, BufReader, Write};
    use std::os::fd::{AsFd, BorrowedFd, OwnedFd};
    use std::path::Path;
    use std::time::Instant;

    use rustix::process::{set_dumpable_behavior, DumpableBehavior};
    use ruya_fs::walk::{DirSource, Listing, Meta, ScanSource};
    use ruya_fs::Dir;
    use ruya_romimport::import::{self, Drive};
    use ruya_romimport::serve::{describe, serve, Connection, Received};
    use ruya_romimport::stage::{NoStage, Stage, STAGED_MODE};
    use ruya_romimport::wire::{Request, MAX_REQUEST, MAX_REQUEST_FDS, PEER_USER};
    use ruya_systems::{Systems, SYSTEMS_FILE};

    /// More descriptors than a request has, so a request with three is seen (and refused).
    const MAX_FDS: usize = MAX_REQUEST_FDS + 2;

    pub fn run() -> i32 {
        // No core dump of a drive's bytes, and no peer of the same uid opens /proc/<pid>/mem.
        let _ = set_dumpable_behavior(DumpableBehavior::NotDumpable);
        let stdin = io::stdin();
        let mut conn = Socket { fd: stdin.as_fd() };
        let started = Instant::now();
        let now = move || started.elapsed();
        // The image's file, never the drive's: what is a game (ADR-048 A16 point 3).
        let systems = match Systems::read(Path::new(SYSTEMS_FILE)) {
            Ok(systems) => Some(systems),
            Err(err) => {
                eprintln!("ruya-romimport: {err}");
                None
            }
        };
        // The one peer answered is the collection's user, looked up by name, never assumed.
        let served = serve(
            &mut conn,
            ruya_users::uid_of(PEER_USER),
            systems.as_ref(),
            &mut |line| eprintln!("ruya-romimport: {line}"),
            |request, fds, systems, sink| {
                let mut fds = fds.into_iter();
                let drive = FdDrive::new(fds.next()?, &request).ok()?;
                Some(match request {
                    Request::Scan { .. } | Request::Check(_) => {
                        import::run(&drive, systems, &request, &mut NoStage, sink, &now)
                    }
                    Request::Import { .. } => {
                        let mut stage = FdStage::new(fds.next()?).ok()?;
                        import::run(&drive, systems, &request, &mut stage, sink, &now)
                    }
                })
            },
        );
        match served {
            Ok(served) => {
                eprintln!("ruya-romimport: {}", describe(&served));
                0
            }
            Err(err) => {
                // The kind only: the error text could name a path.
                eprintln!("ruya-romimport: the connection failed ({:?})", err.kind());
                1
            }
        }
    }

    /// The accepted connection on stdin.
    struct Socket<'a> {
        fd: BorrowedFd<'a>,
    }

    impl Connection for Socket<'_> {
        type Fd = OwnedFd;

        fn peer_uid(&self) -> Option<u32> {
            ruya_seqpacket::peer_uid(self.fd)
        }

        fn receive(&mut self) -> io::Result<Received<OwnedFd>> {
            let msg = ruya_seqpacket::receive(self.fd, MAX_REQUEST, MAX_FDS)?;
            Ok(Received {
                data: msg.data,
                fds: msg.fds,
                truncated: msg.truncated,
            })
        }

        fn send(&mut self, message: &[u8]) -> io::Result<()> {
            ruya_seqpacket::send(self.fd, message)
        }
    }

    /// The drive's folder: the walk reads below one handle of it, files are opened below another
    /// (both `ruya-fs`: never through a link, regular files only).
    struct FdDrive {
        source: DirSource,
        dir: Dir,
        /// Files on another mount than the folder's are not opened.
        on_mount: bool,
    }

    impl FdDrive {
        /// The drive of `request`. A location's sets are read on its drive's own mount only, as
        /// ruya-gamedata reads them.
        fn new(fd: OwnedFd, request: &Request) -> io::Result<FdDrive> {
            let second = fd.try_clone()?;
            Ok(FdDrive {
                source: DirSource::new(Dir::from_fd(fd)?),
                dir: Dir::from_fd(second)?,
                on_mount: matches!(request, Request::Check(_)),
            })
        }
    }

    impl ScanSource for FdDrive {
        fn list(&self, dir: &str, max: usize, stop: &dyn Fn() -> bool) -> Result<Listing, String> {
            self.source.list(dir, max, stop)
        }

        fn stat(&self, path: &str) -> Result<Meta, String> {
            self.source.stat(path)
        }
    }

    impl Drive for FdDrive {
        type File = BufReader<File>;

        fn open(&self, rel: &str) -> io::Result<BufReader<File>> {
            let rel = Path::new(rel);
            let file = match self.on_mount {
                true => self.dir.open_file_on_mount(rel)?,
                false => self.dir.open_file(rel)?,
            };
            Ok(BufReader::new(file))
        }
    }

    /// The job's staging folder `<job>/`: files created there by number, its free space from
    /// `fstatvfs` of the folder itself.
    struct FdStage {
        dir: Dir,
    }

    impl FdStage {
        fn new(fd: OwnedFd) -> io::Result<FdStage> {
            Ok(FdStage {
                dir: Dir::from_fd(fd)?,
            })
        }
    }

    impl Stage for FdStage {
        fn create(&mut self, id: u32) -> io::Result<Box<dyn Write>> {
            Ok(Box::new(self.dir.create_new(&id.to_string(), STAGED_MODE)?))
        }

        fn remove(&mut self, id: u32) -> io::Result<()> {
            self.dir.remove(Path::new(&id.to_string()), 0)
        }

        fn free_bytes(&self) -> io::Result<u64> {
            Ok(self.dir.space()?.free)
        }
    }

    /// The real drive, over folders of this machine.
    #[cfg(test)]
    mod tests {
        use std::os::unix::fs::symlink;
        use std::sync::mpsc;
        use std::time::Duration;

        use rustix::fs::{mknodat, FileType, Mode, CWD};
        use ruya_fs::{unique_mount_ids, Kind, OtherMount};
        use ruya_romimport::problem::Problem;
        use ruya_romimport::wire::{CheckProblem, CheckSet, Message, Wanted};

        use super::*;

        const ID: &str = "0123456789abcdef0123456789abcdef";

        fn check() -> Request {
            Request::Check(vec![CheckSet {
                folder: "nes".to_owned(),
                id: ID.to_owned(),
            }])
        }

        fn drive(at: &Path, request: &Request) -> FdDrive {
            FdDrive::new(File::open(at).expect("the folder").into(), request).expect("a drive")
        }

        /// The one answer of [`check`] on `drive`.
        fn answer<D: Drive>(drive: &D) -> Message {
            let systems = Systems::parse(ruya_systems::IMAGE_SYSTEMS).expect("the image's file");
            let mut sent: Vec<Message> = Vec::new();
            let now = || Duration::ZERO;
            import::run(drive, &systems, &check(), &mut NoStage, &mut sent, &now).expect("sent");
            sent.retain(|m| !matches!(m, Message::Progress { .. } | Message::Done(_)));
            assert_eq!(sent.len(), 1, "{sent:?}");
            sent.remove(0)
        }

        fn refused(problem: Problem, name: &str) -> Message {
            Message::CheckProblem(CheckProblem {
                set: 0,
                problem,
                name: name.to_owned(),
            })
        }

        /// The real drive, whose files become FIFOs between their listing and their open.
        struct Swaps(FdDrive, std::path::PathBuf);

        impl ScanSource for Swaps {
            fn list(
                &self,
                dir: &str,
                max: usize,
                stop: &dyn Fn() -> bool,
            ) -> Result<Listing, String> {
                self.0.list(dir, max, stop)
            }

            fn stat(&self, path: &str) -> Result<Meta, String> {
                self.0.stat(path)
            }
        }

        impl Drive for Swaps {
            type File = BufReader<File>;

            fn open(&self, rel: &str) -> io::Result<Self::File> {
                assert_eq!(self.0.stat(rel).expect("listed").kind, Kind::File);
                let path = self.1.join(rel);
                std::fs::remove_file(&path).expect("removed");
                let mode = Mode::from_raw_mode(0o600);
                mknodat(CWD, &path, FileType::Fifo, mode, 0).expect("a FIFO");
                self.0.open(rel)
            }
        }

        /// A file that is a FIFO when it is opened is not read, and the open does not wait for a writer.
        #[test]
        fn a_file_swapped_for_a_fifo_is_unreadable() {
            let (tx, rx) = mpsc::channel();
            std::thread::spawn(move || {
                let tmp = tempfile::tempdir().expect("tmp");
                let set = tmp.path().join("nes").join(ID);
                std::fs::create_dir_all(&set).expect("the set");
                std::fs::write(set.join("g.nes"), b"").expect("the game");
                let real = drive(tmp.path(), &check());
                let _ = tx.send(answer(&Swaps(real, tmp.path().to_owned())));
            });
            let got = rx.recv_timeout(Duration::from_secs(10));
            assert_eq!(
                got.expect("the open blocked"),
                refused(Problem::Unreadable, "g.nes")
            );
        }

        /// A check, and only a check, opens nothing on another mount than its folder's.
        #[test]
        fn only_a_check_stays_on_the_folders_mount() {
            let import = Request::Import {
                wanted: Wanted::Every,
                leave_out: false,
            };
            for request in [import, Request::Scan { leave_out: false }] {
                let opened = drive(Path::new("/"), &request).open("proc/version");
                assert!(opened.is_ok(), "{request:?}: {:?}", opened.err());
            }
            let opened = drive(Path::new("/"), &check()).open("proc/version");
            let err = opened.map(drop).expect_err("on another mount");
            match unique_mount_ids() {
                true => assert!(OtherMount::of(&err).is_some(), "{err}"),
                // Linux before 6.8: every open is refused.
                false => assert_eq!(err.kind(), io::ErrorKind::Unsupported, "{err}"),
            }
        }

        /// A link where the system's folder belongs is named as one, and not followed.
        #[test]
        fn a_link_as_the_systems_folder_is_link_or_device() {
            let tmp = tempfile::tempdir().expect("tmp");
            let set = tmp.path().join("aside").join(ID);
            std::fs::create_dir_all(&set).expect("the set");
            std::fs::write(set.join("g.nes"), b"game").expect("the game");
            let home = tmp.path().join("home");
            std::fs::create_dir(&home).expect("the folder");
            symlink("../aside", home.join("nes")).expect("a link");
            let got = answer(&drive(&home, &check()));
            assert_eq!(got, refused(Problem::LinkOrDevice, ""));
        }
    }
}
