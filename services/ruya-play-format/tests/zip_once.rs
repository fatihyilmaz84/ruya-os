//! A zip's structure is read from the device once (RUY-1397; the 7z header's rule of RUY-1387).
//! A hostile device may answer the same region differently the second time: the end record, the
//! ZIP64 locator, the central directory, a local header and a data descriptor are each read once,
//! and the reader works on those checked bytes. The device here answers every byte it serves a
//! second time with the bytes flipped, and counts them.

mod common;

use common::*;
use ruya_play_format::{codes, ReadFault, Source, ZipSource};
use std::cell::Cell;
use std::io::{self, Cursor, Read, Seek, SeekFrom};
use std::rc::Rc;

/// A device whose second answer for any byte is wrong, and which counts the second answers.
struct Liar {
    data: Cursor<Vec<u8>>,
    served: Vec<bool>,
    again: Rc<Cell<u64>>,
}

impl Liar {
    fn new(bytes: Vec<u8>) -> (Liar, Rc<Cell<u64>>) {
        let again = Rc::new(Cell::new(0));
        let served = vec![false; bytes.len()];
        let device = Liar {
            data: Cursor::new(bytes),
            served,
            again: Rc::clone(&again),
        };
        (device, again)
    }
}

impl Read for Liar {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        let at = self.data.position() as usize;
        let n = self.data.read(buf)?;
        for (i, b) in buf[..n].iter_mut().enumerate() {
            if self.served[at + i] {
                *b ^= 0xFF;
                self.again.set(self.again.get() + 1);
            } else {
                self.served[at + i] = true;
            }
        }
        Ok(n)
    }
}

impl Seek for Liar {
    fn seek(&mut self, to: SeekFrom) -> io::Result<u64> {
        self.data.seek(to)
    }
}

fn entries(descriptors: bool) -> Vec<ZE> {
    let mut z = vec![
        ZE::dir("d"),
        ZE::file("d/a.bin", b"alpha alpha alpha".to_vec()),
        ZE::file("d/b.bin", b"bravo bravo bravo bravo".to_vec()).deflated(),
        ZE::file("c.bin", b"charlie".to_vec()),
        ZE::file("e.bin", b"echo echo echo echo echo".to_vec()).deflated(),
    ];
    if descriptors {
        for e in z.iter_mut().filter(|e| !e.name.ends_with('/')) {
            e.flags |= 8;
        }
    }
    z
}

fn read_all(src: &dyn Source, path: &str) -> io::Result<Vec<u8>> {
    let mut out = Vec::new();
    src.open(path)?.read_to_end(&mut out)?;
    Ok(out)
}

/// Every layout the reader has a region for: plain, ZIP64 (the locator), and data descriptors
/// (each one lies against the next local header or the central directory).
#[test]
fn a_zip_is_read_from_the_device_once() {
    for (zip64, descriptors) in [(false, false), (true, false), (false, true), (true, true)] {
        let z = entries(descriptors);
        let (device, again) = Liar::new(write_zip_opts(&z, zip64));
        let src = ZipSource::new(device)
            .unwrap_or_else(|p| panic!("zip64 {zip64} descriptors {descriptors}: {p:?}"));
        assert_eq!(
            again.get(),
            0,
            "zip64 {zip64} descriptors {descriptors}: bytes read twice while opening"
        );
        assert_eq!(listing(&src).len(), z.len());
        for e in z.iter().filter(|e| !e.name.ends_with('/')) {
            assert_eq!(
                read_all(&src, &e.name).expect("content"),
                e.data,
                "{}",
                e.name
            );
        }
        assert_eq!(
            again.get(),
            0,
            "zip64 {zip64} descriptors {descriptors}: bytes read twice while reading"
        );
    }
}

/// A member's data is not kept (it can be a gigabyte), so what a second read of it answers is
/// caught where it is read: against the size and CRC the checked directory declares.
#[test]
fn a_member_read_a_second_time_is_checked_against_the_directory() {
    for method in [0, 8] {
        let mut e = ZE::file("m.bin", b"member member member member".to_vec());
        e.method = method;
        let (device, _) = Liar::new(write_zip(&[e.clone()]));
        let src = ZipSource::new(device).expect("opens");
        assert_eq!(read_all(&src, "m.bin").expect("the first read"), e.data);
        let err = read_all(&src, "m.bin").expect_err("the second read lies");
        let code = ReadFault::from_io(&err).map(|p| p.code.as_str());
        assert!(
            matches!(code, Some(codes::ZIP_CRC_MISMATCH | codes::ZIP_MALFORMED)),
            "method {method}: {err:?}"
        );
    }
}
