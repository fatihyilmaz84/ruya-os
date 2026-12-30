//! The virtual Switch Pro as the kernel's `hid-nintendo` sees it (06-input.md §5.5, RUY-2304), in its USB
//! form: SDL lets a silent Bluetooth one go. The driver starts it with commands that must be answered,
//! and is told the buttons, the sticks and three samples of the motion in one report. Pure bytes and
//! times; `matched` asks for them, `uhid` carries them, the router decides what the pad shows.
//!
//! The descriptor, the calibration and the rules for the times are our own, from what the driver was
//! seen to do (06 §1b and §5.5, measured on the Dell with `scripts/vm_uhid_pad.py`). Where a value lies
//! in a report is a fact of the protocol; no table or structure is copied.
//!
//! **The pad speaks all the time, also while it is held.** `hid-nintendo` counts on it: it sends a rumble
//! only after a report, and it makes the motion's clock from the time between reports, so after a silence
//! that clock runs many times too fast for seconds. So a report goes out for every 15 ms: with the motion
//! of the player's pad when it measures some, else a repeated one (`Voice::beat`). A repeated report is
//! no event of the buttons and sticks, and the motion node keeps no more than its last 0.1 s for a game
//! that does not read. Held, it says what a pad nobody ever touched says: nothing of the player.

use std::time::{Duration, Instant};

use crate::hid::*;
use crate::matched::{byte, Address, Ids, Motors, NodePart, Report};
use crate::pad::{PadAxis, PadButton, PadState};
use crate::sensors::{nearest, Sensors, ONE_G, PER_DEGREE};

pub const IDS: Ids = Ids {
    name: "Pro Controller",
    vendor: 0x057e,
    product: 0x2009,
    version: 0x0111,
};

/// What it can carry (`caps`): its triggers are buttons, and it has no touchpad.
pub const CARRIES: [&str; 6] = [
    "buttons",
    "sticks",
    "dpad",
    "gyro",
    "accelerometer",
    "rumble",
];

/// The nodes a game must be able to open: all the driver makes, but hidraw's.
pub const PARTS: [NodePart; 2] = [NodePart::Motion, NodePart::Pad];

/// What the pad says: its state with the motion, an answer to a subcommand (with the buttons and sticks,
/// without the motion), an answer to a USB command.
const STATE: u8 = 0x30;
const ANSWER: u8 = 0x21;
const USB_ANSWER: u8 = 0x81;
/// What it is told: a subcommand, a rumble, a USB command.
const SUBCOMMAND: u8 = 0x01;
const RUMBLE: u8 = 0x10;
const USB_COMMAND: u8 = 0x80;

/// The report descriptor: six reports of 63 bytes that no generic driver gives a meaning.
pub fn descriptor() -> Vec<u8> {
    let mut d = Vec::new();
    item(&mut d, USAGE_PAGE, 0x01);
    item(&mut d, USAGE, 0x05); // a gamepad
    item(&mut d, COLLECTION, 1);
    for (kind, usage, ids) in [
        (IN, 0x20, [STATE, ANSWER, USB_ANSWER]),
        (OUT, 0x21, [SUBCOMMAND, RUMBLE, USB_COMMAND]),
    ] {
        for id in ids {
            d.extend([REPORT_ID | 1, id]); // one byte also from 0x80 on
            vendor(&mut d, kind, usage, 8, 63);
        }
    }
    d.push(END_COLLECTION);
    d
}

// ---- buttons and sticks -------------------------------------------------------------------------

/// The bytes of a report the player moves: the buttons, then the two sticks.
type Controls = [u8; 9];

/// A stick at rest, and how far it goes each way: what our calibration says (`flash`).
const CENTRE: i32 = 0x800;
const REACH: i32 = 0x600;

/// Two numbers of 12 bits.
fn pair(x: i32, y: i32) -> [u8; 3] {
    let ([x, x_high, ..], [y, y_high, ..]) = (x.to_le_bytes(), (y << 4).to_le_bytes());
    [x, x_high | y, y_high]
}

/// How far each stick is from its centre, in the order of `matched::STICK_AXES`; down is positive.
fn offsets(state: &PadState) -> [i32; 4] {
    use PadAxis::*;
    [LeftX, LeftY, RightX, RightY].map(|a| {
        let (n, half) = (state.axis(a) * REACH, 1 << 14);
        (n + n.signum() * half) / (1 << 15)
    })
}

/// What the pad shows of `state`, by the place of a button: South is its B. Home (Guide is the
/// console's) and Capture are never pressed.
fn controls(state: &PadState) -> Controls {
    use PadButton::*;
    let on = |b| state.pressed(b);
    // Its triggers are buttons: down while they are pulled at all.
    let pulled = |a| state.trigger_byte(a) > 0;
    let (x, y) = state.dpad();
    let [lx, ly, rx, ry] = offsets(state);
    // It counts up as more.
    let [l, r] = [
        pair(CENTRE + lx, CENTRE - ly),
        pair(CENTRE + rx, CENTRE - ry),
    ];
    [
        byte([
            on(West),
            on(North),
            on(South),
            on(East),
            false,
            false,
            on(R1),
            pulled(PadAxis::RightTrigger),
        ]),
        byte([
            on(Select),
            on(Start),
            on(R3),
            on(L3),
            false,
            false,
            false,
            false,
        ]),
        byte([
            y > 0,
            y < 0,
            x > 0,
            x < 0,
            false,
            false,
            on(L1),
            pulled(PadAxis::LeftTrigger),
        ]),
        l[0],
        l[1],
        l[2],
        r[0],
        r[1],
        r[2],
    ]
}

/// Whether a report says the same of `a` and `b`.
pub fn same(a: &PadState, b: &PadState) -> bool {
    controls(a) == controls(b)
}

/// The driver's own fuzz: it may leave an axis this far from where it is.
const FUZZ: i32 = 250;

/// Whether the driver's `sticks` are those of `state`. Before the first report they read 0, the centre, so
/// for a pad nobody touches this is true as soon as the node is there: the driver makes it last, when
/// every answer it needs has come.
pub fn shows(state: &PadState, sticks: [i32; 4]) -> bool {
    let want = offsets(state).map(|o| o * 0x7fff / REACH);
    want.into_iter()
        .zip(sticks)
        .all(|(want, is)| (want - is).abs() <= FUZZ)
}

// ---- what the pad has written down --------------------------------------------------------------

/// The driver's units, which no calibration changes: one g, and a thousand degrees a second.
const RAW_ONE_G: i64 = 4096;
const RAW_PER_1000_DEGREES: i64 = 14_247;

/// Where the calibration of the left stick, the right one and the motion is written.
const LEFT_STICK: u32 = 0x603d;
const RIGHT_STICK: u32 = 0x6046;
const MOTION: u32 = 0x6020;

/// `size` bytes of its memory from `from` on. What is not written reads 0xff: the player never calibrated
/// it, and it has no colours of its own.
fn flash(from: u32, size: u8) -> Vec<u8> {
    let (centre, reach) = (pair(CENTRE, CENTRE), pair(REACH, REACH));
    // No bias; how much is one step of the pad's own. The driver takes what we send as its units.
    let motion = [[0i16; 3], [16384; 3], [0; 3], [13371; 3]].concat();
    let written = [
        (LEFT_STICK, [reach, centre, reach].concat()), // the way up first
        (RIGHT_STICK, [centre, reach, reach].concat()),
        (
            MOTION,
            motion.into_iter().flat_map(i16::to_le_bytes).collect(),
        ),
    ];
    let at = |address: u32| {
        written.iter().find_map(|(start, bytes)| {
            let offset = usize::try_from(address.checked_sub(*start)?).ok()?;
            bytes.get(offset).copied()
        })
    };
    (0..u32::from(size))
        .map(|n| from.checked_add(n).and_then(at).unwrap_or(0xff))
        .collect()
}

/// The most it reads out at once: what an answer has room for.
const FLASH_MAX: u8 = 0x1d;

// ---- the motion, in the driver's time -------------------------------------------------------------

/// The driver counts a report as the whole milliseconds that lie between reports on average, 300 of them
/// at a time, and rounds down. It starts with 15; so a little more than that, or it takes 14.
const PERIOD: Duration = Duration::from_micros(3 * SAMPLE);
/// How much of it each of the three samples stands for, in microseconds.
const SAMPLE: u64 = 5_017;
/// While the player's pad measures, its motion makes the reports; this long without one and they are
/// repeated. A Bluetooth pad sends every 8 ms, a USB one every 15.
const LATE: Duration = Duration::from_millis(40);
/// The most reports made up for at once.
const CATCH_UP: u32 = 4;

/// Along x, y, z and about them, in the order of a report; first in our units (`sensors`).
type Motion = [i16; 6];

/// What the pad keeps between its reports.
#[derive(Debug)]
pub struct Voice {
    /// The next report's number.
    counter: u8,
    controls: Controls,
    motion: Motion,
    /// The time of the player's pad up to here (`matched::Clock`).
    micros: u64,
    /// The sample being filled: each value times the microseconds it held, and how many those are. The
    /// turn between two samples is the same however the frames of the player's pad lie.
    sum: [i64; 6],
    filled: u64,
    /// The samples of the next report.
    samples: Vec<Motion>,
    /// When the last report with motion went out, or should have.
    said: Instant,
    /// When the player's pad last measured something.
    measured: Option<Instant>,
    /// Repeated reports stand for the time since then.
    repeated: bool,
}

impl Voice {
    pub fn new(now: Instant) -> Voice {
        Voice {
            counter: 0,
            controls: controls(&PadState::default()),
            motion: motion_of(&Sensors::REST),
            micros: 0,
            sum: [0; 6],
            filled: 0,
            samples: Vec::with_capacity(3),
            said: now,
            measured: None,
            repeated: true,
        }
    }

    /// The pad is as `state` and `sensors` say; `micros` moves with each frame its sensors measured. A
    /// button goes out at once, in a report without motion: one with it would count as 15 ms.
    pub fn say(
        &mut self,
        state: &PadState,
        sensors: &Sensors,
        micros: u64,
        now: Instant,
    ) -> Vec<Report> {
        let controls = controls(state);
        let moved = std::mem::replace(&mut self.controls, controls) != controls;
        let passed = micros.saturating_sub(self.micros);
        self.micros = self.micros.max(micros);
        self.motion = motion_of(sensors);
        if passed == 0 && *sensors == Sensors::REST {
            self.drop_unsent(); // held from here on
        }
        let mut out = Vec::new();
        if passed > 0 {
            self.measured = Some(now);
            // The time before it was told already.
            let most = if std::mem::take(&mut self.repeated) {
                SAMPLE
            } else {
                u64::from(CATCH_UP) * 3 * SAMPLE
            };
            out = self.pass(passed.min(most));
            if !out.is_empty() {
                self.said = now;
            }
        }
        if moved && out.is_empty() {
            out.push(self.answer(0x80, NOTHING, &[]));
        }
        out
    }

    /// What is due at `now` without anything new, and how long until the next time.
    pub fn beat(&mut self, now: Instant) -> (Vec<Report>, Duration) {
        let since = |then| now.saturating_duration_since(then);
        let measures = self.measured.is_some_and(|at| since(at) < LATE);
        let wait = if measures { LATE } else { PERIOD };
        let silent = since(self.said);
        if silent < wait {
            return (Vec::new(), wait - silent);
        }
        let missed = (silent.as_micros() / PERIOD.as_micros()) as u32;
        let count = missed.clamp(1, CATCH_UP);
        // From where it should have been, so that the average holds; not after a long stop.
        self.said = if missed > CATCH_UP {
            now
        } else {
            self.said + PERIOD * count
        };
        self.repeated = true;
        if self.motion == motion_of(&Sensors::REST) {
            // One whose sensors were at rest already is held without a word of it (`say`).
            self.drop_unsent();
        }
        let out = self.pass(u64::from(count) * 3 * SAMPLE);
        (out, PERIOD.saturating_sub(since(self.said)))
    }

    /// Forgets the end of a turn that no report has taken: it is the player's, and a held pad says
    /// nothing of the player.
    fn drop_unsent(&mut self) {
        (self.sum, self.filled) = ([0; 6], 0);
        self.samples.clear();
    }

    /// The motion stays as it is for `micros`: the reports that fill up with it.
    fn pass(&mut self, mut micros: u64) -> Vec<Report> {
        let mut out = Vec::new();
        while micros > 0 {
            let part = micros.min(SAMPLE - self.filled);
            for (sum, v) in self.sum.iter_mut().zip(self.motion) {
                *sum += i64::from(v) * part as i64;
            }
            self.filled += part;
            micros -= part;
            if self.filled < SAMPLE {
                break;
            }
            let sum = std::mem::take(&mut self.sum);
            self.filled = 0;
            self.samples.push(raw(sum));
            if self.samples.len() == 3 {
                out.push(self.state());
            }
        }
        out
    }

    /// A report's first bytes: battery full and on the cable, then the player's.
    fn head(&mut self, id: u8) -> Report {
        let mut r = [0u8; 64];
        r[..3].copy_from_slice(&[id, self.counter, 0x81]);
        r[3..12].copy_from_slice(&self.controls);
        r[12] = 0x0c; // the driver repeats a rumble only to a pad whose motors say something
        self.counter = self.counter.wrapping_add(1);
        r
    }

    fn state(&mut self) -> Report {
        let mut r = self.head(STATE);
        let values = self.samples.drain(..).flatten();
        for (to, v) in r[13..].chunks_exact_mut(2).zip(values) {
            to.copy_from_slice(&v.to_le_bytes());
        }
        r
    }

    fn answer(&mut self, ack: u8, command: u8, data: &[u8]) -> Report {
        let mut r = self.head(ANSWER);
        r[13..15].copy_from_slice(&[ack, command]);
        r[15..15 + data.len()].copy_from_slice(data);
        r
    }

    /// The answer to what the driver sends; `None` for a rumble and what the pad does not know.
    pub fn answer_to(&mut self, report: &[u8], address: &Address) -> Option<Report> {
        match *report.first()? {
            USB_COMMAND => Some(usb_answer(*report.get(1)?, address)),
            SUBCOMMAND => {
                let (command, data) = report.get(10..)?.split_first()?;
                Some(match *command {
                    DEVICE_INFO => {
                        let [a, b, c, d, e, f] = address.bytes();
                        // Firmware 4.33, a Pro Controller.
                        let info = [0x04, 0x21, 0x03, 0x02, a, b, c, d, e, f, 0x01, 0x01];
                        self.answer(0x82, DEVICE_INFO, &info)
                    }
                    READ_FLASH => {
                        let &[a, b, c, d, size, ..] = data else {
                            return None;
                        };
                        let size = size.min(FLASH_MAX);
                        let read = flash(u32::from_le_bytes([a, b, c, d]), size);
                        let answer = [&[a, b, c, d, size][..], &read].concat();
                        self.answer(0x90, READ_FLASH, &answer)
                    }
                    // How it reports, what is switched on, its lights: done.
                    other => self.answer(0x80, other, &[]),
                })
            }
            _ => None,
        }
    }
}

/// The subcommands that ask for something; and the one that asks for nothing but the buttons.
const NOTHING: u8 = 0x00;
const DEVICE_INFO: u8 = 0x02;
const READ_FLASH: u8 = 0x10;

/// The USB command that asks for the address, and the kind the answer names.
const USB_STATUS: u8 = 0x01;
const PRO_CONTROLLER: u8 = 0x03;

/// A real pad does not answer the last one of the start ("no timeout"), and the driver waits for it twice,
/// 100 ms each: most of its start. It takes an answer as well.
fn usb_answer(command: u8, address: &Address) -> Report {
    let mut r = [0u8; 64];
    r[..2].copy_from_slice(&[USB_ANSWER, command]);
    if command == USB_STATUS {
        r[3] = PRO_CONTROLLER;
        for (to, from) in r[4..10].iter_mut().zip(address.bytes().iter().rev()) {
            *to = *from;
        }
    }
    r
}

/// Flat on a table, one g on z, when nothing measures it.
fn motion_of(sensors: &Sensors) -> Motion {
    let [x, y, z] = sensors.accel.unwrap_or([0, 0, ONE_G]);
    let [rx, ry, rz] = sensors.gyro;
    [x, y, z, rx, ry, rz]
}

/// The average of a full sample in the driver's units.
fn raw(sum: [i64; 6]) -> Motion {
    let full = SAMPLE as i64;
    let g = |v: i64| nearest(v * RAW_ONE_G, full * i64::from(ONE_G));
    let turn = |v: i64| {
        nearest(
            v * RAW_PER_1000_DEGREES,
            full * i64::from(PER_DEGREE) * 1000,
        )
    };
    let [x, y, z, rx, ry, rz] = sum;
    [g(x), g(y), g(z), turn(rx), turn(ry), turn(rz)]
}

// ---- rumble -------------------------------------------------------------------------------------

/// The motors' level in a rumble report. The driver repeats it every 50 ms while it lasts, and says
/// nothing for a while at its end.
pub fn motors(report: &[u8]) -> Option<Motors> {
    let (&RUMBLE, rest) = report.split_first()? else {
        return None;
    };
    Some(Motors {
        strong: level(rest.get(1..5)?),
        weak: level(rest.get(5..9)?),
    })
}

/// The level of one side. It has a high and a low tone, each with a strength from 0 to 100; a level of the
/// game is the same in both.
fn level(side: &[u8]) -> u8 {
    let high = side[1] >> 1;
    let low = side[3].saturating_sub(0x40).saturating_mul(2) | side[2] >> 7;
    strength(high.max(low).min(100))
}

/// How strong 0 to 100 is. The steps are even to the hand, not in the motor: an exponential, but for the
/// lowest. From the driver's answers to 221 levels on the Dell (2026-12-30).
fn strength(step: u8) -> u8 {
    const LOWEST: [u8; 16] = [0, 2, 3, 3, 4, 5, 6, 7, 8, 9, 11, 13, 16, 19, 23, 27];
    let n = f32::from(step);
    match LOWEST.get(usize::from(step)) {
        Some(&level) => level,
        None if step <= 32 => ((n / 16.0).exp2() / 17.0 * 255.0).round() as u8,
        None => ((n / 32.0).exp2() / 8.7 * 255.0).round() as u8,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::pad::{PadInput, ALL_AXES, ALL_BUTTONS, STICK_MAX, STICK_MIN, TRIGGER_MAX};

    /// What `scripts/vm_uhid_pad.py` sends, which the driver and SDL took on the Dell (06 §1b).
    const DESCRIPTOR: &str = "05010905a10185300600ff0920150026ff007508953f810285210600ff0920150026ff007508953f810285810600ff0920150026ff007508953f810285010600ff0921150026ff007508953f910285100600ff0921150026ff007508953f910285800600ff0921150026ff007508953f9102c0";

    fn hex(bytes: &[u8]) -> String {
        bytes.iter().map(|b| format!("{b:02x}")).collect()
    }

    fn state(inputs: &[PadInput]) -> PadState {
        let mut s = PadState::default();
        for &i in inputs {
            s.apply(i);
        }
        s
    }

    fn turning(z: i16) -> Sensors {
        Sensors {
            gyro: [0, 0, z],
            ..Sensors::REST
        }
    }

    /// The turn about z in the three samples of a report.
    fn turns(report: &Report) -> [i16; 3] {
        [23, 35, 47].map(|at| i16::from_le_bytes([report[at], report[at + 1]]))
    }

    #[test]
    fn the_descriptor_is_the_one_the_driver_took() {
        assert_eq!(hex(&descriptor()), DESCRIPTOR);
    }

    #[test]
    fn a_pad_nobody_holds_says_so_every_period() {
        let start = Instant::now();
        let mut v = Voice::new(start);
        let early = start + PERIOD - Duration::from_millis(1);
        assert_eq!(v.beat(early), (vec![], Duration::from_millis(1)));
        let (said, next) = v.beat(start + PERIOD);
        assert_eq!(next, PERIOD);
        let mut want = [0u8; 64];
        want[0] = 0x30;
        want[2] = 0x81;
        want[6..13].copy_from_slice(&[0, 8, 0x80, 0, 8, 0x80, 0x0c]);
        for z in [17, 29, 41] {
            want[z..z + 2].copy_from_slice(&4096i16.to_le_bytes());
        }
        assert_eq!(said, [want]);
    }

    #[test]
    fn every_button_has_its_own_bit() {
        use PadButton::*;
        let rest = controls(&PadState::default());
        let mut inputs: Vec<(PadInput, usize, u8)> = [
            (West, 0, 0),
            (North, 0, 1),
            (South, 0, 2),
            (East, 0, 3),
            (R1, 0, 6),
            (Select, 1, 0),
            (Start, 1, 1),
            (R3, 1, 2),
            (L3, 1, 3),
            (DpadDown, 2, 0),
            (DpadUp, 2, 1),
            (DpadRight, 2, 2),
            (DpadLeft, 2, 3),
            (L1, 2, 6),
        ]
        .map(|(b, byte, bit)| (PadInput::Button(b, true), byte, bit))
        .to_vec();
        for pull in [TRIGGER_MAX, TRIGGER_MAX / 2] {
            inputs.push((PadInput::Axis(PadAxis::RightTrigger, pull), 0, 7));
            inputs.push((PadInput::Axis(PadAxis::LeftTrigger, pull), 2, 7));
        }
        for (input, byte, bit) in inputs {
            let mut want = rest;
            want[byte] |= 1 << bit;
            assert_eq!(controls(&state(&[input])), want, "{input:?}");
        }
        assert_eq!(controls(&state(&[PadInput::Button(Guide, true)])), rest);
    }

    #[test]
    fn the_driver_shows_the_sticks_as_they_are() {
        use PadAxis::*;
        let axis = |a, v| state(&[PadInput::Axis(a, v)]);
        let c = |s: &PadState| hex(&controls(s)[3..]);
        assert_eq!(c(&PadState::default()), "000880000880");
        assert_eq!(c(&axis(LeftX, STICK_MAX)), "000e80000880");
        assert_eq!(c(&axis(LeftX, STICK_MIN)), "000280000880");
        // Down is more for us and less for the pad.
        assert_eq!(c(&axis(RightY, STICK_MAX)), "000880000820");
        // What its node said of raw values 1536, -1536, 100 and 1 beside the centre (Dell, 2026-12-30).
        for (raw, node) in [(1536, 32767), (-1536, -32767), (100, 2133), (1, 21)] {
            let v = (raw * 32768 / 1536).min(STICK_MAX);
            assert_eq!(offsets(&axis(LeftX, v))[0], raw);
            assert!(shows(&axis(LeftX, v), [node, 0, 0, 0]));
            assert!(shows(&axis(RightY, v), [0, 0, 0, node]));
        }
        // Its fuzz may leave an axis a little beside, not more.
        assert!(shows(&PadState::default(), [0, 250, 0, -250]));
        assert!(!shows(&PadState::default(), [0, 251, 0, 0]));
        assert!(!shows(&axis(LeftX, STICK_MAX), [0; 4]));
        assert!(!shows(&PadState::default(), [0, 0, -32767, 0]));
    }

    #[test]
    fn every_command_of_the_drivers_start_is_answered() {
        let address = Address::made(1, 7);
        let mut v = Voice::new(Instant::now());
        // As it sent them on the Dell: a subcommand has its number at 10, what it needs after it.
        for command in [2u8, 3, 2, 4] {
            let answer = v.answer_to(&[0x80, command], &address).expect("an answer");
            assert_eq!(answer[..2], [0x81, command]);
        }
        let status = v.answer_to(&[0x80, 1], &address).expect("an answer");
        assert_eq!(hex(&status[..10]), "81010003070000015202");
        let mut ask = |command: u8, data: &[u8]| {
            let mut report = vec![1, 0, 0, 1, 0x40, 0x40, 0, 1, 0x40, 0x40, command];
            report.extend(data);
            let answer = v.answer_to(&report, &address).expect("an answer");
            assert_eq!((answer[0], answer[14]), (0x21, command));
            assert!(answer[13] & 0x80 != 0, "{command:#x} refused");
            answer
        };
        // The address in its order: the driver writes it to the nodes' uniq.
        assert_eq!(hex(&ask(2, &[])[15..27]), "042103020252010000070101");
        // The player's own calibration: none.
        for from in [0x8010u16, 0x801b, 0x8026] {
            let [a, b] = from.to_le_bytes();
            let answer = ask(0x10, &[a, b, 0, 0, 2]);
            assert_eq!(answer[15..22], [a, b, 0, 0, 2, 0xff, 0xff]);
        }
        let read = |answer: Report, len: usize| hex(&answer[20..20 + len]);
        assert_eq!(
            read(ask(0x10, &[0x3d, 0x60, 0, 0, 9]), 9),
            "000660000880000660"
        );
        assert_eq!(
            read(ask(0x10, &[0x46, 0x60, 0, 0, 9]), 9),
            "000880000660000660"
        );
        let motion = read(ask(0x10, &[0x20, 0x60, 0, 0, 24]), 24);
        assert_eq!(motion, "0000000000000040004000400000000000003b343b343b34");
        for command in [0x40, 3, 0x48, 0x30, 0x38] {
            ask(command, &[1]);
        }
    }

    #[test]
    fn a_command_cut_short_or_too_big_does_no_harm() {
        let address = Address::made(1, 7);
        let mut v = Voice::new(Instant::now());
        let mut read = [0u8; 16];
        (read[0], read[10], read[15]) = (1, READ_FLASH, 0xff);
        read[11..15].fill(0xff);
        let answer = v.answer_to(&read, &address).expect("an answer");
        assert_eq!(answer[19], FLASH_MAX);
        for cut in [&read[..15], &read[..10], &[0x80], &[0x33, 1], &[]] {
            assert_eq!(v.answer_to(cut, &address), None, "{cut:?}");
        }
    }

    #[test]
    fn a_button_goes_out_at_once_and_is_no_time_of_the_motion() {
        let start = Instant::now();
        let mut v = Voice::new(start);
        let held = state(&[PadInput::Button(PadButton::South, true)]);
        let said = v.say(&held, &Sensors::REST, 0, start);
        assert_eq!(said.len(), 1);
        assert_eq!((said[0][0], said[0][3]), (ANSWER, 1 << 2));
        assert_eq!(said[0][13..], [&[0x80, 0][..], &[0; 49]].concat());
        assert!(v.say(&held, &Sensors::REST, 0, start).is_empty(), "no news");
        // And it is in every report from then on.
        let (said, _) = v.beat(start + PERIOD);
        assert_eq!((said.len(), said[0][3]), (1, 1 << 2));
    }

    /// Plays frames of a turn (`rate` at the microseconds since the start), `each` apart in bursts of three
    /// as a Nintendo pad's node gives them, for `micros`; the pad's own thread looks when it is due.
    fn play(each: u64, micros: u64, rate: impl Fn(u64) -> i16) -> Vec<Report> {
        let start = Instant::now();
        let at = |us| start + Duration::from_micros(us);
        let mut v = Voice::new(start);
        // It has measured before.
        (v.repeated, v.measured) = (false, Some(start));
        let (mut said, mut due, mut now) = (Vec::new(), start, 0);
        while now < micros {
            now += 3 * each;
            while due < at(now) {
                let (reports, next) = v.beat(due);
                said.extend(reports);
                due += next.max(Duration::from_micros(1));
            }
            for frame in [now - 2 * each, now - each, now] {
                let sensors = turning(rate(frame));
                said.extend(v.say(&PadState::default(), &sensors, frame, at(now)));
            }
        }
        said
    }

    #[test]
    fn the_angle_is_right_whatever_the_rate_of_the_frames() {
        const LONG: u64 = 6_000_000;
        // Over USB, over Bluetooth, and a pad of another make.
        for each in [5_000, 2_667, 4_000, 7_000] {
            // Ninety degrees a second: one value, and as many reports as periods.
            let said = play(each, LONG, |_| 90 * PER_DEGREE);
            let periods = LONG as f64 / PERIOD.as_micros() as f64;
            let off = said.len() as f64 - periods;
            assert!(off.abs() <= 2.0, "{each}: {off} too many");
            assert!(said.iter().all(|r| turns(r) == [1282; 3]), "{each}");
            // A turn that starts, stops and goes back: nothing of it is lost.
            let rate = |us: u64| match us / 100_000 % 4 {
                0 => 8_000,
                2 => -2_000,
                _ => 0,
            };
            let said = play(each, LONG, rate);
            let told: i64 = said.iter().flat_map(turns).map(i64::from).sum();
            let degrees = told as f64 / 14.247 * SAMPLE as f64 / 1e6;
            let want = 15.0 * 0.1 * (8_000.0 - 2_000.0) / 16.0;
            assert!(
                (degrees - want).abs() < want / 50.0,
                "{each}: {degrees} of {want}"
            );
        }
    }

    #[test]
    fn a_held_pad_goes_on_at_rest_and_the_game_that_returns_gets_no_burst() {
        let start = Instant::now();
        let mut v = Voice::new(start);
        // Held in the middle of a turn, everything pressed and pushed; two samples and a part of the third
        // are not sent yet.
        let mut inputs = ALL_BUTTONS.map(|b| PadInput::Button(b, true)).to_vec();
        inputs.extend(ALL_AXES.map(|a| PadInput::Axis(a, TRIGGER_MAX)));
        let mut sensors = turning(800);
        sensors.accel = Some([ONE_G, -ONE_G, 0]);
        v.say(&state(&inputs), &sensors, 0, start);
        assert!(v.say(&state(&inputs), &sensors, 13_000, start).is_empty());
        let said = v.say(&PadState::default(), &Sensors::REST, 13_000, start);
        assert_eq!((said.len(), said[0][0]), (1, ANSWER));
        // From the first repeated report on it says what a pad nobody ever touched says.
        let rest = Voice::new(start).beat(start + PERIOD).0[0];
        assert_eq!(said[0][3..12], rest[3..12]);
        // Ten minutes, the thread a little late each time.
        let (mut now, mut count) = (start, 0);
        let hold = Duration::from_secs(600);
        while now < start + hold {
            let (said, next) = v.beat(now);
            for r in &said {
                assert_eq!((r[0], &r[3..]), (STATE, &rest[3..]), "report {count}");
            }
            count += said.len();
            now += next + Duration::from_micros(400);
        }
        let periods = (hold.as_micros() / PERIOD.as_micros()) as usize;
        assert!(count.abs_diff(periods) <= 1, "{count} of {periods}");
        // The first frame after it says that ten minutes passed; they were told already.
        let said = v.say(&PadState::default(), &turning(800), 600_005_000, now);
        assert!(said.len() <= 1, "{}", said.len());
    }

    #[test]
    fn a_turn_that_no_report_took_ends_with_the_hold() {
        let start = Instant::now();
        let still = PadState::default();
        let turned = || {
            let mut v = Voice::new(start);
            v.say(&still, &turning(800), 0, start);
            assert!(v.say(&still, &turning(800), 13_000, start).is_empty());
            v
        };
        // Held for less than a beat: nothing of the turn comes after the return.
        let mut v = turned();
        assert!(v.say(&still, &Sensors::REST, 13_000, start).is_empty());
        let said = v.say(&still, &turning(0), 60_000, start);
        assert!(!said.is_empty());
        assert!(said.iter().all(|r| turns(r) == [0; 3]), "{said:?}");
        // Still as at rest when it is held, so the hold changes nothing and is not said.
        let mut v = turned();
        assert!(v.say(&still, &Sensors::REST, 13_001, start).is_empty());
        let (said, _) = v.beat(start + LATE);
        assert!(!said.is_empty());
        assert!(said.iter().all(|r| turns(r) == [0; 3]), "{said:?}");
    }

    #[test]
    fn a_thread_that_stood_still_makes_up_for_little() {
        let start = Instant::now();
        let mut v = Voice::new(start);
        let (said, next) = v.beat(start + PERIOD * 3);
        assert_eq!((said.len(), next), (3, PERIOD));
        let (said, next) = v.beat(start + PERIOD * 3 + Duration::from_secs(9));
        assert_eq!((said.len(), next), (CATCH_UP as usize, PERIOD));
    }

    #[test]
    fn a_nintendo_pads_motion_comes_out_as_it_went_in() {
        let through = |ours: [i16; 6]| raw(ours.map(|v| i64::from(v) * SAMPLE as i64));
        // Its node has 1000 units for each step of the pad and 14247 for a degree a second (`sensors`).
        for step in (-29_000i16..=29_000).step_by(7) {
            let ours = nearest(i64::from(step) * 1000 * i64::from(PER_DEGREE), 14_247);
            assert_eq!(through([0, 0, 0, ours, 0, 0])[3], step);
        }
        assert_eq!(
            through([ONE_G, -ONE_G, 2, i16::MAX, i16::MIN, 0]),
            [4096, -4096, 1, 29_177, -29_178, 0]
        );
    }

    #[test]
    fn a_rumble_is_as_strong_as_the_game_said_and_ends() {
        let motors_of = |sides: &str| {
            let mut report = vec![RUMBLE, 7];
            report
                .extend((0..8).map(|n| u8::from_str_radix(&sides[2 * n..2 * n + 2], 16).unwrap()));
            motors(&report).expect("a rumble")
        };
        // What the driver sent for the levels of a game, 0 to 65535 (Dell, 2026-12-30).
        for (strong, weak, sides) in [
            (0, 65535, "0001404000c94072"),
            (6553, 58982, "001fc04700c14070"),
            (19660, 45875, "005bc05600a9406a"),
            (32767, 32768, "0089406200894062"),
            (65535, 0, "00c9407200014040"),
        ] {
            let m = motors_of(sides);
            for (is, want) in [(m.strong, strong), (m.weak, weak)] {
                let off = i32::from(is) * 257 - want;
                assert!(off.abs() < 1500, "{sides}: {m:?}");
            }
        }
        // Silence, as it says it and in the first report it sends.
        for none in ["0001404000014040", "0000000000000000"] {
            assert_eq!(motors_of(none), Motors::default());
        }
        assert!((1..=100).all(|n| strength(n) >= strength(n - 1)));
        assert_eq!((strength(1), strength(100)), (2, 255));
        // Another report, and one cut short.
        assert_eq!(motors(&[SUBCOMMAND; 12]), None);
        assert_eq!(motors(&[RUMBLE; 9]), None);
        assert_eq!(motors(&[]), None);
    }
}
