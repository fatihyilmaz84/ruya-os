//! A seekable device whose checked regions are read once (RUY-1387, RUY-1397). Everything a
//! container's reader trusts (a header, a central directory, a data descriptor) is read from the
//! device a single time, checked, and then served from those checked bytes: a hostile device that
//! answers a second read of the same region differently is never asked, so what a parser sees is
//! what the check saw. The 7z header check of `ruya-romimport` and [`crate::ZipSource`] use it.
//!
//! The rest of the device (the packed or member data) is read from the device as the caller asks;
//! its own checksums and sizes are the caller's to enforce on every read.

use std::collections::BTreeMap;
use std::io::{self, Read, Seek, SeekFrom};

/// What [`Pinned::pin`] returns: the way back to the bytes it kept.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Pin {
    at: u64,
    len: u64,
}

/// The device behind the checks: what was pinned is kept, and a read where a pin lies is served
/// from it. Pins never overlap, so a region cannot be asked of the device twice.
pub struct Pinned<R> {
    inner: R,
    pos: u64,
    len: u64,
    /// Where the device is, when known: it is seeked only when a read is elsewhere (a buffered
    /// device drops its buffer on every seek, and a coder may read a byte at a time).
    device_at: Option<u64>,
    /// Offset to bytes; never overlapping, never empty.
    pins: BTreeMap<u64, Vec<u8>>,
}

impl<R: Read + Seek> Pinned<R> {
    /// Measure `inner`; the position is the start.
    pub fn new(mut inner: R) -> io::Result<Self> {
        let len = inner.seek(SeekFrom::End(0))?;
        Ok(Pinned {
            inner,
            pos: 0,
            len,
            device_at: None,
            pins: BTreeMap::new(),
        })
    }

    /// The device's length.
    pub fn size(&self) -> u64 {
        self.len
    }

    /// Read `n` bytes at `at` from the device, once, and keep them. An error when the region is
    /// not wholly in the device, was read already (it overlaps a pin), or cannot be read.
    pub fn pin(&mut self, at: u64, n: u64) -> io::Result<Pin> {
        let end = at
            .checked_add(n)
            .filter(|&end| end <= self.len)
            .ok_or_else(|| io::Error::new(io::ErrorKind::UnexpectedEof, "outside the file"))?;
        if n == 0 {
            return Ok(Pin { at, len: 0 });
        }
        let before = self.pins.range(..end).next_back();
        if before.is_some_and(|(a, b)| a + b.len() as u64 > at) {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "the region was read already",
            ));
        }
        let mut buf = vec![0u8; usize::try_from(n).map_err(io::Error::other)?];
        self.device_to(at)?;
        self.device_at = None;
        self.inner.read_exact(&mut buf)?;
        self.device_at = Some(end);
        self.pins.insert(at, buf);
        Ok(Pin { at, len: n })
    }

    /// The bytes of a pin.
    pub fn pinned(&self, pin: Pin) -> &[u8] {
        if pin.len == 0 {
            return &[];
        }
        self.pins.get(&pin.at).map_or(&[], Vec::as_slice)
    }

    /// Drop the bytes kept, for a caller that will not read those regions again: a region is no
    /// longer guarded, but it is not asked either.
    pub fn forget_pins(&mut self) {
        self.pins.clear();
    }

    /// The device at `pos`, seeking only when it is not there already.
    fn device_to(&mut self, pos: u64) -> io::Result<()> {
        if self.device_at != Some(pos) {
            self.device_at = None;
            self.inner.seek(SeekFrom::Start(pos))?;
            self.device_at = Some(pos);
        }
        Ok(())
    }
}

impl<R: Read + Seek> Read for Pinned<R> {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        if buf.is_empty() || self.pos >= self.len {
            return Ok(0);
        }
        let pos = self.pos;
        let held = self
            .pins
            .range(..=pos)
            .next_back()
            .filter(|(at, b)| pos < **at + b.len() as u64);
        let n = if let Some((at, bytes)) = held {
            let from = (pos - at) as usize;
            let n = buf.len().min(bytes.len() - from);
            buf[..n].copy_from_slice(&bytes[from..from + n]);
            n
        } else {
            // Up to the next pin, so that what is read here never lies in one.
            let next = self.pins.range(pos + 1..).next().map(|(at, _)| *at);
            let want = next.map_or(buf.len() as u64, |at| (buf.len() as u64).min(at - pos));
            self.device_to(pos)?;
            self.device_at = None;
            let n = self.inner.read(&mut buf[..want as usize])?;
            self.device_at = Some(pos + n as u64);
            n
        };
        self.pos += n as u64;
        Ok(n)
    }
}

impl<R: Read + Seek> Seek for Pinned<R> {
    fn seek(&mut self, to: SeekFrom) -> io::Result<u64> {
        let (base, delta) = match to {
            SeekFrom::Start(p) => (0, p as i64),
            SeekFrom::End(d) => (self.len, d),
            SeekFrom::Current(d) => (self.pos, d),
        };
        self.pos = base
            .checked_add_signed(delta)
            .ok_or_else(|| io::Error::other("seek before the start"))?;
        Ok(self.pos)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Cursor;

    fn device() -> Pinned<Cursor<Vec<u8>>> {
        Pinned::new(Cursor::new((0u8..100).collect())).expect("measure")
    }

    #[test]
    fn a_region_is_pinned_once_and_an_overlap_is_refused() {
        let mut p = device();
        let a = p.pin(10, 10).expect("pin");
        assert_eq!(p.pinned(a), (10u8..20).collect::<Vec<_>>());
        // Next to it is fine.
        p.pin(20, 5).expect("adjacent after");
        p.pin(0, 10).expect("adjacent before");
        // Over any part of a pin is not (it would be read again).
        for (at, n) in [(10, 10), (5, 6), (19, 3), (0, 11), (12, 2), (8, 30)] {
            let mut p = device();
            p.pin(10, 10).expect("pin");
            assert!(p.pin(at, n).is_err(), "{at}+{n} overlaps");
        }
        assert!(p.pin(95, 6).is_err(), "past the end");
        assert!(p.pin(u64::MAX, 2).is_err(), "overflow");
    }

    #[test]
    fn an_empty_pin_is_empty_and_overlaps_nothing() {
        let mut p = device();
        let a = p.pin(10, 10).expect("pin");
        let e = p.pin(10, 0).expect("empty at a pin's start");
        assert_eq!(p.pinned(e), b"");
        assert_eq!(p.pinned(a).len(), 10, "the other pin is untouched");
    }

    #[test]
    fn reads_are_served_from_the_pins_and_stop_at_the_next_one() {
        let mut p = device();
        p.pin(10, 10).expect("pin");
        p.pin(30, 5).expect("pin");
        let mut got = Vec::new();
        p.seek(SeekFrom::Start(5)).expect("seek");
        let mut buf = [0u8; 8];
        loop {
            let n = p.read(&mut buf).expect("read");
            if n == 0 {
                break;
            }
            got.extend_from_slice(&buf[..n]);
        }
        assert_eq!(got, (5u8..100).collect::<Vec<_>>());
        // A read that starts before a pin does not run into it (the pin's bytes are served as such).
        p.seek(SeekFrom::Start(8)).expect("seek");
        assert_eq!(p.read(&mut [0u8; 8]).expect("read"), 2);
    }

    #[test]
    fn forgetting_the_pins_frees_the_regions() {
        let mut p = device();
        p.pin(10, 10).expect("pin");
        assert!(p.pin(10, 10).is_err());
        p.forget_pins();
        p.pin(10, 10).expect("after forgetting");
    }
}
