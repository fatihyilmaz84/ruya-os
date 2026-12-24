//! How long the helper takes on a large archive (RUY-1397): the unit has `RuntimeMaxSec=1h` and
//! the limits allow 32 GiB unpacked from one archive (`MAX_ARCHIVE_BYTES`), which is 9.1 MB/s
//! sustained. Run by hand, in release, on the host or the Dell; the numbers go in the ticket:
//!
//! ```text
//! cargo test --release -p ruya-romimport --test bench -- --ignored --nocapture
//! ```
//!
//! `RUYA_BENCH_MIB` (default 256) sets the size of the data inside the archive, `RUYA_BENCH_DIR`
//! where the archive and the staged files are written (default the system's temp folder). The
//! archive is generated here, on disk; the job is `import::run` over a drive whose files open as
//! `BufReader<File>`, as the helper's own drive does (`main.rs`, `FdDrive::open`), and a staging
//! folder of real files, so the read, the decode, the hashes and the writes are all counted.

use std::fs::{self, File};
use std::io::{self, BufReader, Read, Write};
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use ruya_fs::walk::{list_capped, Listing, Meta, ScanSource};
use ruya_fs::Kind;
use ruya_romimport::import::{self, Drive, Ended};
use ruya_romimport::stage::Stage;
use ruya_romimport::wire::Message;

mod common;

/// What the bytes are like.
#[derive(Clone, Copy)]
enum Data {
    /// Blocks of skewed random bytes and copies of earlier blocks (about 2:1 under LZMA).
    Rom,
    /// Full-entropy bytes (a game already compressed inside: the slowest to decode per byte).
    Random,
}

/// The bytes of a game, made on the fly so a gigabyte needs no memory.
struct Rom {
    data: Data,
    rng: u64,
    left: u64,
    history: Vec<u8>,
    block: Vec<u8>,
    at: usize,
}

const BLOCK: usize = 4096;
const HISTORY: usize = 1 << 20;

impl Rom {
    fn new(len: u64, data: Data) -> Rom {
        Rom {
            data,
            rng: 0x9E37_79B9_7F4A_7C15,
            left: len,
            history: Vec::with_capacity(HISTORY),
            block: Vec::new(),
            at: 0,
        }
    }

    fn next(&mut self) -> u64 {
        self.rng ^= self.rng << 13;
        self.rng ^= self.rng >> 7;
        self.rng ^= self.rng << 17;
        self.rng
    }

    fn refill(&mut self) {
        let copy = matches!(self.data, Data::Rom)
            && self.history.len() >= HISTORY
            && self.next().is_multiple_of(2);
        self.block = if matches!(self.data, Data::Random) {
            (0..BLOCK).map(|_| (self.next() >> 24) as u8).collect()
        } else if copy {
            let from = (self.next() as usize % (HISTORY / BLOCK)) * BLOCK;
            self.history[from..from + BLOCK].to_vec()
        } else {
            (0..BLOCK)
                .map(|_| (self.next() & (self.next() >> 8)) as u8)
                .collect()
        };
        if self.history.len() < HISTORY {
            self.history.extend_from_slice(&self.block);
        } else {
            let to = (self.next() as usize % (HISTORY / BLOCK)) * BLOCK;
            self.history[to..to + BLOCK].copy_from_slice(&self.block);
        }
        self.at = 0;
    }
}

impl Read for Rom {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        if self.left == 0 {
            return Ok(0);
        }
        if self.at >= self.block.len() {
            self.refill();
        }
        let n = buf
            .len()
            .min(self.block.len() - self.at)
            .min(usize::try_from(self.left).unwrap_or(usize::MAX));
        buf[..n].copy_from_slice(&self.block[self.at..self.at + n]);
        self.at += n;
        self.left -= n as u64;
        Ok(n)
    }
}

/// A folder of the host, opened the way the helper opens a drive file.
struct DiskDrive(PathBuf);

impl ScanSource for DiskDrive {
    fn list(&self, dir: &str, max: usize, stop: &dyn Fn() -> bool) -> Result<Listing, String> {
        let names: Vec<io::Result<std::ffi::OsString>> = fs::read_dir(self.0.join(dir))
            .map_err(|e| e.to_string())?
            .map(|e| e.map(|e| e.file_name()))
            .collect();
        Ok(list_capped(names, max, stop))
    }

    fn stat(&self, path: &str) -> Result<Meta, String> {
        let m = fs::metadata(self.0.join(path)).map_err(|e| e.to_string())?;
        Ok(Meta {
            kind: if m.is_dir() { Kind::Dir } else { Kind::File },
            bytes: m.len(),
            size: m.len(),
            dev: 1,
            ino: 1 + path.len() as u64,
            links: 1,
            modified: 0,
            changed: 0,
        })
    }
}

impl Drive for DiskDrive {
    type File = BufReader<File>;

    fn open(&self, rel: &str) -> io::Result<BufReader<File>> {
        Ok(BufReader::new(File::open(self.0.join(rel))?))
    }
}

/// The job's staging folder: real files.
struct DiskStage(PathBuf);

impl Stage for DiskStage {
    fn create(&mut self, id: u32) -> io::Result<Box<dyn Write>> {
        Ok(Box::new(File::create(self.0.join(id.to_string()))?))
    }

    fn remove(&mut self, id: u32) -> io::Result<()> {
        fs::remove_file(self.0.join(id.to_string()))
    }

    fn free_bytes(&self) -> io::Result<u64> {
        Ok(1 << 50)
    }
}

fn mib() -> u64 {
    std::env::var("RUYA_BENCH_MIB")
        .ok()
        .and_then(|v| v.parse().ok())
        .unwrap_or(256)
}

fn work_dir(name: &str) -> PathBuf {
    let base = std::env::var_os("RUYA_BENCH_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(std::env::temp_dir);
    let dir = base.join(format!("ruya-romimport-bench-{name}"));
    let _ = fs::remove_dir_all(&dir);
    fs::create_dir_all(dir.join("drive")).expect("the drive folder");
    fs::create_dir_all(dir.join("stage")).expect("the staging folder");
    dir
}

/// Run the job over `<dir>/drive` and print what it cost; the staged bytes must be the member's.
fn bench(label: &str, dir: &Path, archive: &Path, data_bytes: u64) {
    let packed = fs::metadata(archive).expect("the archive").len();
    let drive = DiskDrive(dir.join("drive"));
    let mut stage = DiskStage(dir.join("stage"));
    let mut messages: Vec<Message> = Vec::new();
    let start = Instant::now();
    let ended = import::run(
        &drive,
        &common::systems(),
        &common::every(),
        &mut stage,
        &mut messages,
        &|| start.elapsed(),
    )
    .expect("sink");
    let took = start.elapsed();
    let Ended::Done(done) = ended else {
        panic!("{label}: the job did not finish: {ended:?}");
    };
    assert_eq!(done.bytes, data_bytes, "{label}: bytes staged");
    assert_eq!(done.problems, 0, "{label}: problems");
    let secs = took.as_secs_f64();
    let rate = data_bytes as f64 / secs;
    // The unit's runtime is 1 h; the most one archive may unpack is MAX_ARCHIVE_BYTES.
    let cap = ruya_romimport::limits::MAX_ARCHIVE_BYTES as f64;
    let at_cap = Duration::from_secs_f64(cap / rate);
    eprintln!(
        "BENCH {label}: archive {packed} B ({:.1} MiB), unpacked {data_bytes} B ({:.1} MiB), {secs:.1} s, {:.1} MB/s unpacked ({:.1} MB/s of archive); \
         the {} GiB cap would take {:.0} s of the 3600 s the unit has ({:.1}x margin)",
        packed as f64 / 1048576.0,
        data_bytes as f64 / 1048576.0,
        rate / 1e6,
        packed as f64 / secs / 1e6,
        ruya_romimport::limits::MAX_ARCHIVE_BYTES >> 30,
        at_cap.as_secs_f64(),
        3600.0 / at_cap.as_secs_f64(),
    );
    let _ = fs::remove_dir_all(dir);
}

#[test]
#[ignore = "a benchmark: run by hand, in release (see the file's header)"]
fn a_large_lzma1_7z_through_the_helpers_drive() {
    lzma1_7z("LZMA1 7z", Data::Rom);
}

#[test]
#[ignore = "a benchmark: run by hand, in release (see the file's header)"]
fn an_incompressible_lzma1_7z_through_the_helpers_drive() {
    lzma1_7z("LZMA1 7z, incompressible", Data::Random);
}

fn lzma1_7z(label: &str, data: Data) {
    use sevenz_rust2::encoder_options::{EncoderOptions, LzmaOptions};
    use sevenz_rust2::{
        ArchiveEntry, ArchiveWriter, EncoderConfiguration, EncoderMethod, SourceReader,
    };
    let dir = work_dir("7z");
    let archive = dir.join("drive").join("big.7z");
    let bytes = mib() << 20;
    let mut w = ArchiveWriter::create(&archive).expect("writer");
    w.set_content_methods(vec![EncoderConfiguration::new(EncoderMethod::LZMA)
        .with_options(EncoderOptions::Lzma(LzmaOptions::from_level(6)))]);
    w.push_archive_entry(
        ArchiveEntry::new_file("game.bin"),
        Some(SourceReader::new(Rom::new(bytes, data))),
    )
    .expect("entry");
    w.finish().expect("finish");
    bench(label, &dir, &archive, bytes);
}

#[test]
#[ignore = "a benchmark: run by hand, in release (see the file's header)"]
fn a_large_zip_through_the_helpers_drive() {
    let dir = work_dir("zip");
    let archive = dir.join("drive").join("big.zip");
    let bytes = mib() << 20;
    let mut data = Vec::new();
    Rom::new(bytes, Data::Rom)
        .read_to_end(&mut data)
        .expect("data");
    let zip = common::zip(&[common::Z::file("game.bin", data)]);
    fs::write(&archive, zip).expect("write the zip");
    bench("deflate zip", &dir, &archive, bytes);
}
