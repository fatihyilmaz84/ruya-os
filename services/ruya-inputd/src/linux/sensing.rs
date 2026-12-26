//! The thread that reads the sensors of one physical pad (`crate::sensors`, RUY-2332), and its nodes.
//! It lives exactly as long as they are wanted (`Router::sync_sensors`): its nodes are closed with it,
//! so nothing queues up while a game is held.

use std::fs::File;
use std::io;
use std::os::fd::{AsRawFd, RawFd};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};

use super::{sibling, sys, sys_devpath, MOTION};
use crate::sensors::{Axis, Beat, Event, Node, Reader, Sensors};

/// The pad's own node comes first: the sensors' may follow after the pad is in use, or be there
/// without udev's entry for us.
pub struct Reading {
    /// The pad's HID device in sysfs.
    hid: PathBuf,
    wake: sys::EventFd,
    ended: AtomicBool,
    /// A node is missing: `look_again` is worth a wake-up.
    missing: AtomicBool,
}

impl Reading {
    pub fn new(hid: PathBuf) -> io::Result<Reading> {
        Ok(Reading {
            hid,
            wake: sys::EventFd::new()?,
            ended: AtomicBool::new(false),
            missing: AtomicBool::new(false),
        })
    }

    pub fn end(&self) {
        self.ended.store(true, Ordering::Relaxed);
        self.wake.signal();
    }

    /// Devices came: a node that was missing may be there now.
    pub fn look_again(&self) {
        if self.missing.load(Ordering::Relaxed) {
            self.wake.signal();
        }
    }

    /// Hands on every frame of the sensors until `end`.
    pub fn run(&self, mut send: impl FnMut(Sensors, Beat)) {
        let mut reader = Reader::default();
        self.open_missing(&mut reader, &mut send);
        loop {
            let motion = reader.motion().map_or(sys::NO_FD, EventNode::fd);
            let [woken, moved] = sys::poll_in([self.wake.fd(), motion], sys::FOREVER);
            if woken {
                self.wake.clear();
                if self.ended.load(Ordering::Relaxed) {
                    return;
                }
                self.open_missing(&mut reader, &mut send);
            }
            if moved {
                reader.read_motion(&mut send);
                self.note_missing(&reader);
            }
        }
    }

    fn open_missing(&self, reader: &mut Reader<EventNode>, send: &mut impl FnMut(Sensors, Beat)) {
        if reader.motion().is_none() {
            if let Some(node) = EventNode::open(&self.hid, MOTION) {
                reader.open_motion(node, send);
            }
        }
        self.note_missing(reader);
    }

    fn note_missing(&self, reader: &Reader<EventNode>) {
        self.missing
            .store(reader.motion().is_none(), Ordering::Relaxed);
    }
}

/// An event node of a pad, open for reading.
struct EventNode(File);

impl EventNode {
    /// The node below `hid` with the udev property `prop`.
    fn open(hid: &Path, prop: &str) -> Option<EventNode> {
        let found = sibling(Some(hid), prop)?;
        let file = sys::open_nonblocking(found.node.to_str()?).ok()?;
        // The kernel gives event numbers again: is it still the pad's?
        (sys_devpath(&found.node)? == found.devpath).then_some(EventNode(file))
    }

    fn fd(&self) -> RawFd {
        self.0.as_raw_fd()
    }
}

impl Node for EventNode {
    fn events(&mut self) -> io::Result<Vec<Event>> {
        let events = sys::read_events(&self.0)?;
        Ok(events.iter().map(|e| (e.kind, e.code, e.value)).collect())
    }

    fn axis(&self, code: u16) -> io::Result<Axis> {
        let info = sys::abs_info(&self.0, code)?;
        Ok(Axis {
            value: info.value,
            maximum: info.maximum,
            resolution: info.resolution,
        })
    }
}
