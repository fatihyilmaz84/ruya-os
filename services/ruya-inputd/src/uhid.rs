//! `/dev/uhid` (linux/uhid.h) for the pads that match a controller (`matched`, RUY-2302): the events
//! that go over it and the loop that answers the kernel for one pad. The bytes and the rules are here,
//! behind `Port`, so they are tested on any host; opening, polling and the threads are in `linux`.
//!
//! The kernel asks while its driver starts (it gives up after 5 s, and its queue holds 32 events) and
//! may ask at any time later, also while the pad is held. So `serve` runs on a thread of its own and
//! never waits for the router.

use std::io;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Mutex, PoisonError};
use std::time::{Duration, Instant};

use crate::matched::{Device, Motors};
use crate::pad::VIRTUAL_BUS_USB;
use crate::udev::u32_at;

const DESTROY: u32 = 1;
const OUTPUT: u32 = 6;
const GET_REPORT: u32 = 9;
const GET_REPORT_REPLY: u32 = 10;
const CREATE2: u32 = 11;
const INPUT2: u32 = 12;
const SET_REPORT: u32 = 13;
const SET_REPORT_REPLY: u32 = 14;

const FEATURE_REPORT: u8 = 0;
const EIO: u16 = 5;

/// The longest report, and the size of `struct uhid_event`, which a read returns whole.
const DATA_MAX: usize = 4096;
pub const EVENT_LEN: usize = 4376;

/// How long the loop waits at most before it looks whether its pad is still there.
const LOOK: Duration = Duration::from_millis(200);

/// An open `/dev/uhid`: one call is one event.
pub trait Port: Send + Sync {
    /// Waits up to `wait` for an event of the kernel and reads it; 0 when there was none.
    fn receive(&self, event: &mut [u8], wait: Duration) -> io::Result<usize>;
    fn send(&self, event: &[u8]) -> io::Result<()>;
}

/// An event of the kernel the pad has to act on.
#[derive(Debug, PartialEq, Eq)]
enum Event<'a> {
    Output(&'a [u8]),
    GetReport {
        request: u32,
        number: u8,
        kind: u8,
    },
    SetReport {
        request: u32,
    },
    /// The driver started, stopped, opened or closed the device; or an event cut short.
    Other,
}

fn parse(event: &[u8]) -> Event<'_> {
    let parsed = || {
        Some(match u32_at(event, 0)? {
            OUTPUT => {
                let size = event.get(4 + DATA_MAX..6 + DATA_MAX)?;
                let size = usize::from(u16::from_ne_bytes([size[0], size[1]]));
                Event::Output(event.get(4..4 + size)?)
            }
            GET_REPORT => Event::GetReport {
                request: u32_at(event, 4)?,
                number: *event.get(8)?,
                kind: *event.get(9)?,
            },
            SET_REPORT => Event::SetReport {
                request: u32_at(event, 4)?,
            },
            _ => Event::Other,
        })
    };
    parsed().unwrap_or(Event::Other)
}

/// `text` in a field of `len` bytes, NUL-terminated.
fn text(out: &mut Vec<u8>, text: &str, len: usize) {
    let end = out.len() + len;
    out.extend(text.bytes().take(len - 1));
    out.resize(end, 0);
}

/// Makes the pad with this phys (`ruya-input/pad<n>`: `HID_PHYS`, by which the udev rules and
/// `ruya_pads::uhid` know it).
pub fn create(port: &dyn Port, phys: &str, device: &Device) -> io::Result<()> {
    let (ids, descriptor) = (device.kind.ids(), device.kind.descriptor());
    let mut ev = CREATE2.to_ne_bytes().to_vec();
    text(&mut ev, ids.name, 128);
    text(&mut ev, phys, 64);
    text(&mut ev, &device.address().to_string(), 64);
    ev.extend((descriptor.len() as u16).to_ne_bytes());
    ev.extend(VIRTUAL_BUS_USB.to_ne_bytes());
    for id in [ids.vendor, ids.product, ids.version, 0] {
        ev.extend(u32::from(id).to_ne_bytes()); // the last is the country
    }
    ev.extend(descriptor);
    port.send(&ev)
}

/// Removes the device; the kernel has taken its nodes away when this returns.
pub fn destroy(port: &dyn Port) -> io::Result<()> {
    port.send(&DESTROY.to_ne_bytes())
}

/// Hands the driver one input report.
pub fn input(port: &dyn Port, report: &[u8]) -> io::Result<()> {
    let mut ev = INPUT2.to_ne_bytes().to_vec();
    ev.extend((report.len() as u16).to_ne_bytes());
    ev.extend(report);
    port.send(&ev)
}

fn get_report_reply(request: u32, answer: Option<&[u8]>) -> Vec<u8> {
    let data = answer.unwrap_or_default();
    let mut ev = GET_REPORT_REPLY.to_ne_bytes().to_vec();
    ev.extend(request.to_ne_bytes());
    ev.extend((if answer.is_some() { 0 } else { EIO }).to_ne_bytes());
    ev.extend((data.len() as u16).to_ne_bytes());
    ev.extend(data);
    ev
}

fn set_report_reply(request: u32) -> Vec<u8> {
    let mut ev = SET_REPORT_REPLY.to_ne_bytes().to_vec();
    ev.extend(request.to_ne_bytes());
    ev.extend(0u16.to_ne_bytes());
    ev
}

/// Answers the kernel for the pad `device` until `alive` is false or the port fails; every
/// level an app sets for the motors goes to `motors`. A pad that speaks of itself does it here too.
pub fn serve(port: &dyn Port, device: &Device, alive: &AtomicBool, mut motors: impl FnMut(Motors)) {
    let mut buf = vec![0u8; EVENT_LEN];
    while alive.load(Ordering::Relaxed) {
        let next = device.beat(Instant::now(), |report| input(port, report));
        let Ok(n) = port.receive(&mut buf, next.map_or(LOOK, |next| next.min(LOOK))) else {
            return;
        };
        let reply = match parse(&buf[..n]) {
            Event::Output(report) => {
                if let Some(level) = device.told(report, |answer| input(port, answer)) {
                    motors(level);
                }
                continue;
            }
            Event::GetReport {
                request,
                number,
                kind,
            } => {
                let answer = (kind == FEATURE_REPORT)
                    .then(|| device.feature(number))
                    .flatten();
                get_report_reply(request, answer.as_deref())
            }
            Event::SetReport { request } => set_report_reply(request),
            Event::Other => continue,
        };
        // Refused only when the device went meanwhile; the next receive says so.
        let _ = port.send(&reply);
    }
}

/// The motors' newest level on its way to the router. An app may set levels faster than they are
/// taken: the older one is replaced, never queued.
#[derive(Debug, Default)]
pub struct Latest(Mutex<Option<Motors>>);

impl Latest {
    /// True when the taker must be told: there was none waiting.
    pub fn put(&self, level: Motors) -> bool {
        self.slot().replace(level).is_none()
    }

    pub fn take(&self) -> Option<Motors> {
        self.slot().take()
    }

    fn slot(&self) -> std::sync::MutexGuard<'_, Option<Motors>> {
        self.0.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::matched::{Address, Kind};
    use std::collections::VecDeque;

    /// A fake uhid: hands out the scripted events, then ends the loop as a closed device does.
    #[derive(Default)]
    struct Fake {
        events: Mutex<VecDeque<Vec<u8>>>,
        sent: Mutex<Vec<Vec<u8>>>,
        /// How long each receive may wait.
        waits: Mutex<Vec<Duration>>,
    }

    impl Fake {
        fn with(events: Vec<Vec<u8>>) -> Fake {
            Fake {
                events: Mutex::new(events.into()),
                ..Fake::default()
            }
        }

        fn sent(&self) -> Vec<Vec<u8>> {
            std::mem::take(&mut self.sent.lock().unwrap())
        }
    }

    impl Port for Fake {
        fn receive(&self, event: &mut [u8], wait: Duration) -> io::Result<usize> {
            self.waits.lock().unwrap().push(wait);
            let next = self.events.lock().unwrap().pop_front();
            let next = next.ok_or(io::ErrorKind::BrokenPipe)?;
            event[..next.len()].copy_from_slice(&next);
            Ok(next.len())
        }
        fn send(&self, event: &[u8]) -> io::Result<()> {
            self.sent.lock().unwrap().push(event.to_vec());
            Ok(())
        }
    }

    /// An event as the kernel hands it over: always the whole structure.
    fn event(kind: u32, body: &[u8]) -> Vec<u8> {
        let mut ev = kind.to_ne_bytes().to_vec();
        ev.extend(body);
        ev.resize(EVENT_LEN, 0);
        ev
    }

    fn get_report(request: u32, number: u8, kind: u8) -> Vec<u8> {
        let mut body = request.to_ne_bytes().to_vec();
        body.extend([number, kind]);
        event(GET_REPORT, &body)
    }

    fn output(report: &[u8]) -> Vec<u8> {
        let mut body = report.to_vec();
        body.resize(DATA_MAX, 0);
        body.extend((report.len() as u16).to_ne_bytes());
        body.push(1);
        event(OUTPUT, &body)
    }

    fn rumble(strong: u8, weak: u8) -> Vec<u8> {
        let mut r = [0u8; 63];
        (r[0], r[3], r[4], r[39]) = (2, weak, strong, 4);
        output(&r)
    }

    fn dualsense(count: u32) -> Device {
        Device::new(Kind::DualSense, Address::made(1, count), Instant::now())
    }

    fn run(events: Vec<Vec<u8>>) -> (Vec<Vec<u8>>, Vec<Motors>) {
        let port = Fake::with(events);
        let mut levels = Vec::new();
        serve(&port, &dualsense(7), &AtomicBool::new(true), |level| {
            levels.push(level)
        });
        (port.sent(), levels)
    }

    #[test]
    fn create_names_the_pad_its_phys_and_its_address() {
        let port = Fake::default();
        create(&port, "ruya-input/pad1", &dualsense(7)).expect("sent");
        let ev = port.sent().remove(0);
        let field = |at: usize, len: usize| {
            let f = &ev[at..at + len];
            let end = f.iter().position(|&b| b == 0).expect("terminated");
            String::from_utf8(f[..end].to_vec()).expect("text")
        };
        assert_eq!(ev[..4], CREATE2.to_ne_bytes());
        assert_eq!(field(4, 128), "DualSense Wireless Controller");
        assert_eq!(field(132, 64), "ruya-input/pad1");
        assert_eq!(field(196, 64), "02:52:01:00:00:07");
        let d = Kind::DualSense.descriptor();
        assert_eq!(ev[260..262], (d.len() as u16).to_ne_bytes());
        assert_eq!(ev[262..264], 3u16.to_ne_bytes(), "the USB bus");
        let ids: Vec<u32> = (0..4).map(|n| u32_at(&ev, 264 + 4 * n).unwrap()).collect();
        assert_eq!(ids, [0x054c, 0x0ce6, 0x0111, 0]);
        assert_eq!(ev[280..], d);
    }

    #[test]
    fn a_text_field_is_cut_and_stays_terminated() {
        let mut out = Vec::new();
        text(&mut out, "abcdef", 4);
        assert_eq!(out, b"abc\0");
    }

    #[test]
    fn the_drivers_three_requests_are_answered_and_any_other_refused() {
        let (sent, _) = run(vec![
            event(2, &[]), // start
            get_report(11, 0x09, 0),
            get_report(12, 0x20, 0),
            get_report(13, 0x05, 0),
            get_report(14, 0x22, 0),
            get_report(15, 0x05, 2),
        ]);
        let head = |ev: &Vec<u8>| {
            let short = |at| u16::from_ne_bytes([ev[at], ev[at + 1]]);
            (u32_at(ev, 0), u32_at(ev, 4), short(8), short(10))
        };
        let reply = Some(GET_REPORT_REPLY);
        assert_eq!(
            sent.iter().map(head).collect::<Vec<_>>(),
            [
                (reply, Some(11), 0, 20),
                (reply, Some(12), 0, 64),
                (reply, Some(13), 0, 41),
                (reply, Some(14), EIO, 0),
                (reply, Some(15), EIO, 0),
            ]
        );
        assert_eq!(sent[0][12..], dualsense(7).feature(9).unwrap());
    }

    #[test]
    fn a_write_of_a_report_is_acknowledged() {
        let mut body = 21u32.to_ne_bytes().to_vec();
        body.extend([0x80, 0, 1, 0]);
        let (sent, levels) = run(vec![event(SET_REPORT, &body)]);
        assert_eq!(sent, [set_report_reply(21)]);
        assert!(levels.is_empty());
    }

    #[test]
    fn rumble_reaches_the_caller_and_lights_do_not() {
        let mut lights = [0u8; 63];
        (lights[0], lights[2]) = (2, 4);
        let (sent, levels) = run(vec![rumble(200, 30), output(&lights), rumble(0, 0)]);
        let level = Motors {
            strong: 200,
            weak: 30,
        };
        assert_eq!(levels, [level, Motors::default()]);
        assert!(sent.is_empty(), "an output report has no answer");
    }

    #[test]
    fn a_stop_and_short_reads_are_ignored_and_the_pad_answers_on() {
        let cut = |ev: Vec<u8>, len: usize| ev[..len].to_vec();
        let mut long = output(&[2]);
        long[4 + DATA_MAX..6 + DATA_MAX].copy_from_slice(&u16::MAX.to_ne_bytes());
        let (sent, levels) = run(vec![
            Vec::new(), // nothing came
            cut(get_report(1, 5, 0), 2),
            cut(get_report(1, 5, 0), 9),
            cut(rumble(9, 9), 100),
            long,
            event(3, &[]), // stop
            get_report(2, 5, 0),
        ]);
        assert_eq!(sent.len(), 1);
        assert_eq!(u32_at(&sent[0], 4), Some(2));
        assert!(levels.is_empty());
    }

    #[test]
    fn the_loop_ends_with_its_pad() {
        let long_ago = Instant::now() - Duration::from_millis(100);
        for kind in [Kind::DualSense, Kind::SwitchPro] {
            let port = Fake::with(vec![get_report(1, 5, 0)]);
            let device = Device::new(kind, Address::made(1, 1), long_ago);
            serve(&port, &device, &AtomicBool::new(false), |_| {});
            // Nor a report that was due.
            assert!(port.sent().is_empty(), "{kind:?}");
        }
    }

    /// The input reports that were sent, but the ones a slow test lets the pad say of itself.
    fn answers(sent: &[Vec<u8>]) -> Vec<&[u8]> {
        assert!(sent.iter().all(|ev| ev[..4] == INPUT2.to_ne_bytes()));
        let reports = sent.iter().map(|ev| &ev[6..]);
        reports.filter(|r| r[0] != 0x30).collect()
    }

    #[test]
    fn a_switch_pro_answers_commands_with_input_reports_and_has_no_feature_reports() {
        let device = Device::new(Kind::SwitchPro, Address::made(1, 7), Instant::now());
        let mut lights = [0u8; 12];
        (lights[0], lights[10], lights[11]) = (1, 0x30, 1);
        let mut rumble = [0u8; 10];
        rumble[0] = 0x10;
        rumble[2..].copy_from_slice(&[0, 0xc9, 0x40, 0x72, 0, 1, 0x40, 0x40]);
        let port = Fake::with(vec![
            output(&[0x80, 0x02]),
            output(&lights),
            output(&rumble),
        ]);
        let mut levels = Vec::new();
        let level = |level| levels.push(level);
        serve(&port, &device, &AtomicBool::new(true), level);
        let sent = port.sent();
        let said = answers(&sent);
        assert_eq!(said.len(), 2, "a rumble has no answer");
        assert_eq!((said[0].len(), &said[0][..2]), (64, &[0x81, 0x02][..]));
        assert_eq!((said[1][0], &said[1][13..15]), (0x21, &[0x80, 0x30][..]));
        let (strong, weak) = (255, 0);
        assert_eq!(levels, [Motors { strong, weak }]);
        assert_eq!(device.feature(9), None);
    }

    #[test]
    fn a_switch_pro_speaks_of_itself_and_the_loop_wakes_for_it_in_time() {
        let run = |kind| {
            let port = Fake::with(vec![event(2, &[])]);
            let long_ago = Instant::now() - Duration::from_millis(100);
            let device = Device::new(kind, Address::made(1, 7), long_ago);
            serve(&port, &device, &AtomicBool::new(true), |_| {});
            let waits = port.waits.lock().unwrap().clone();
            (port.sent(), waits)
        };
        let (sent, waits) = run(Kind::SwitchPro);
        assert!(!sent.is_empty() && answers(&sent).is_empty());
        assert!(
            waits.iter().all(|&w| w <= Duration::from_millis(16)),
            "{waits:?}"
        );
        let (sent, waits) = run(Kind::DualSense);
        assert!(sent.is_empty());
        assert!(waits.iter().all(|&w| w == LOOK));
    }

    #[test]
    fn input_and_destroy_are_one_event_each() {
        let port = Fake::default();
        input(&port, &[1, 2, 3]).expect("sent");
        destroy(&port).expect("sent");
        let sent = port.sent();
        assert_eq!(sent[0][..4], INPUT2.to_ne_bytes());
        assert_eq!(sent[0][4..6], 3u16.to_ne_bytes());
        assert_eq!(sent[0][6..], [1, 2, 3]);
        assert_eq!(sent[1], DESTROY.to_ne_bytes());
    }

    #[test]
    fn the_newest_level_replaces_the_one_that_waits() {
        let level = |strong| Motors { strong, weak: 0 };
        let latest = Latest::default();
        assert!(latest.put(level(1)), "the taker is told");
        assert!(!latest.put(level(2)), "once");
        assert_eq!(latest.take(), Some(level(2)));
        assert_eq!(latest.take(), None);
        assert!(latest.put(level(3)));
    }
}
