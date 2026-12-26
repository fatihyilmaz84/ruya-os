//! The thread that reads the sensors of one physical pad (`crate::sensors`, RUY-2332), and its nodes.
//! It lives exactly as long as they are wanted (`Router::sync_sensors`): its nodes are closed with it,
//! so nothing queues up while a game is held.

use std::fs::File;
use std::io;
use std::os::fd::{AsRawFd, RawFd};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

use super::{sibling, sys, sys_devpath, MOTION, TOUCHPAD};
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

    fn end(&self) {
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
        let mut woken = true;
        loop {
            if woken {
                self.wake.clear();
                // Before a node is opened: it may have ended before its thread ran.
                if self.ended.load(Ordering::Relaxed) {
                    return;
                }
                self.open_missing(&mut reader, &mut send);
            }
            let fd = |node: Option<&EventNode>| node.map_or(sys::NO_FD, EventNode::fd);
            let fds = [self.wake.fd(), fd(reader.touchpad()), fd(reader.motion())];
            let (touched, moved);
            [woken, touched, moved] = sys::poll_in(fds, sys::FOREVER);
            // A touch goes out with the motion of the same moment.
            if touched {
                reader.read_touchpad(&mut send);
            }
            if moved {
                reader.read_motion(&mut send);
            }
            self.note_missing(&reader);
        }
    }

    fn open_missing(&self, reader: &mut Reader<EventNode>, send: &mut impl FnMut(Sensors, Beat)) {
        if reader.motion().is_none() {
            if let Some(node) = EventNode::open(&self.hid, MOTION) {
                reader.open_motion(node, send);
            }
        }
        if reader.touchpad().is_none() {
            if let Some(node) = EventNode::open(&self.hid, TOUCHPAD) {
                reader.open_touchpad(node);
            }
        }
        self.note_missing(reader);
    }

    fn note_missing(&self, reader: &Reader<EventNode>) {
        let missing = reader.motion().is_none() || reader.touchpad().is_none();
        self.missing.store(missing, Ordering::Relaxed);
    }
}

/// The owner's hold on a reading: it ends when this is dropped, whatever drops it.
pub struct Sensing(pub Arc<Reading>);

impl Drop for Sensing {
    fn drop(&mut self) {
        self.0.end();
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

    fn slots(&self, code: u16) -> io::Result<[i32; 2]> {
        sys::mt_slots(&self.0, code)
    }

    fn pressed(&self, key: u16) -> io::Result<bool> {
        sys::key_down(&self.0, key)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_reading_ends_with_its_owner_before_and_after_its_thread_starts() {
        for started in [false, true] {
            let reading = Arc::new(Reading::new("/nonexistent".into()).unwrap());
            let owner = Sensing(reading.clone());
            let run = move || reading.run(|_, _| panic!("there is no node"));
            if started {
                let thread = std::thread::spawn(run);
                drop(owner);
                thread.join().unwrap();
            } else {
                drop(owner);
                run();
            }
        }
    }
}
