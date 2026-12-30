//! A pad that matches the player's controller (06-input.md §5.5, RUY-2302, RUY-2304): what every kind of
//! it has in common, and the questions each kind answers. The kernel's own driver makes its nodes from
//! what we say over `/dev/uhid` (`uhid`); the router decides when. The bytes of a kind are in its module
//! (`dualsense`, `switchpro`). Pure.

use std::fmt;
use std::io;
use std::sync::{Mutex, PoisonError};
use std::time::{Duration, Instant};

use ruya_pads::bits::Bits;

use crate::dualsense;
use crate::pad::{code, PadState};
use crate::sensors::{Beat, Sensors};
use crate::switchpro;

/// The controllers the service can make like the player's own.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Kind {
    DualSense,
    SwitchPro,
}

/// What the driver and SDL know a kind by.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Ids {
    pub name: &'static str,
    pub vendor: u16,
    pub product: u16,
    pub version: u16,
}

impl Kind {
    /// Its name in the journal.
    pub fn name(self) -> &'static str {
        match self {
            Kind::DualSense => "DualSense",
            Kind::SwitchPro => "Switch Pro",
        }
    }

    pub fn ids(self) -> Ids {
        match self {
            Kind::DualSense => dualsense::IDS,
            Kind::SwitchPro => switchpro::IDS,
        }
    }

    pub fn descriptor(self) -> Vec<u8> {
        match self {
            Kind::DualSense => dualsense::descriptor(),
            Kind::SwitchPro => switchpro::descriptor(),
        }
    }

    /// The nodes a game must be able to open, in the order they are opened to it: the pad last, so a game
    /// that opens it at once finds the others open.
    pub fn parts(self) -> &'static [NodePart] {
        match self {
            Kind::DualSense => &dualsense::PARTS,
            Kind::SwitchPro => &switchpro::PARTS,
        }
    }

    /// Whether it can carry the capability `name` (`caps`).
    pub fn carries(self, name: &str) -> bool {
        match self {
            Kind::DualSense => dualsense::CARRIES.contains(&name),
            Kind::SwitchPro => switchpro::CARRIES.contains(&name),
        }
    }

    /// Whether its report says the same of `a` and `b`.
    pub fn same(self, a: &PadState, b: &PadState) -> bool {
        match self {
            Kind::DualSense => dualsense::controls(a) == dualsense::controls(b),
            Kind::SwitchPro => switchpro::same(a, b),
        }
    }

    /// Whether the pad's node shows the sticks of `state`; `sticks` is what it has, by `STICK_AXES`.
    pub fn shows(self, state: &PadState, sticks: [i32; 4]) -> bool {
        match self {
            Kind::DualSense => dualsense::sticks(state) == sticks,
            Kind::SwitchPro => switchpro::shows(state, sticks),
        }
    }
}

/// The driver's axes of the pad's node for the sticks, the same for every kind.
pub const STICK_AXES: [u16; 4] = [code::ABS_X, code::ABS_Y, code::ABS_RX, code::ABS_RY];

/// A report with its id: every kind's is this long.
pub type Report = [u8; 64];

/// Eight switches as a byte, the first one lowest.
pub fn byte(switches: [bool; 8]) -> u8 {
    let bits = switches.into_iter().enumerate();
    bits.fold(0, |byte, (n, on)| byte | u8::from(on) << n)
}

/// What a kind keeps between its reports.
#[derive(Debug)]
enum Voice {
    DualSense {
        /// The next report's number.
        seq: u8,
    },
    SwitchPro(switchpro::Voice),
}

/// One pad there is: what it says to its driver, and what it is told. The router and the pad's own
/// thread both speak through it, so a report never overtakes an older one.
#[derive(Debug)]
pub struct Device {
    pub kind: Kind,
    address: Address,
    voice: Mutex<Voice>,
}

impl Device {
    /// Made at `now`.
    pub fn new(kind: Kind, address: Address, now: Instant) -> Device {
        let voice = match kind {
            Kind::DualSense => Voice::DualSense { seq: 0 },
            Kind::SwitchPro => Voice::SwitchPro(switchpro::Voice::new(now)),
        };
        Device {
            kind,
            address,
            voice: Mutex::new(voice),
        }
    }

    pub fn address(&self) -> &Address {
        &self.address
    }

    fn voice(&self) -> std::sync::MutexGuard<'_, Voice> {
        self.voice.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// The pad is as `state` and `sensors` say, `micros` on its clock (`Clock`: it moved when the sensors
    /// measured): hands `send` what goes out for it.
    pub fn say(
        &self,
        state: &PadState,
        sensors: &Sensors,
        micros: u64,
        now: Instant,
        mut send: impl FnMut(&Report) -> io::Result<()>,
    ) -> io::Result<()> {
        match &mut *self.voice() {
            Voice::DualSense { seq } => {
                let report = dualsense::report(state, sensors, *seq, micros);
                *seq = seq.wrapping_add(1);
                send(&report)
            }
            Voice::SwitchPro(voice) => voice
                .say(state, sensors, micros, now)
                .iter()
                .try_for_each(send),
        }
    }

    /// Hands `send` what the pad says at `now` of itself, and says when to ask again; `None` for a kind
    /// that only speaks when something changes. One that cannot be sent is lost: the next says as much.
    pub fn beat(
        &self,
        now: Instant,
        mut send: impl FnMut(&Report) -> io::Result<()>,
    ) -> Option<Duration> {
        match &mut *self.voice() {
            Voice::DualSense { .. } => None,
            Voice::SwitchPro(voice) => {
                let (reports, next) = voice.beat(now);
                for report in &reports {
                    let _ = send(report);
                }
                Some(next)
            }
        }
    }

    /// The answer to a feature request, its id first; `None` for one the pad does not have.
    pub fn feature(&self, id: u8) -> Option<Vec<u8>> {
        match self.kind {
            Kind::DualSense => dualsense::feature(id, &self.address),
            Kind::SwitchPro => None,
        }
    }

    /// Takes an output report of the driver, and hands `send` the answer it wants: the motors' level when
    /// it sets one.
    pub fn told(
        &self,
        report: &[u8],
        mut send: impl FnMut(&Report) -> io::Result<()>,
    ) -> Option<Motors> {
        match &mut *self.voice() {
            Voice::DualSense { .. } => dualsense::motors(report),
            Voice::SwitchPro(voice) => {
                if let Some(answer) = voice.answer_to(report, &self.address) {
                    // Refused only when the device went meanwhile.
                    let _ = send(&answer);
                }
                switchpro::motors(report)
            }
        }
    }
}

/// The address of one virtual pad, which the driver reads from it and shows as `HID_UNIQ`. The driver
/// refuses a second pad with the same one, and the service finds a pad's nodes by it, so each device
/// made has its own: `02` (locally administered: no maker's), a byte of ours, the seat, a counter.
/// Never the physical pad's.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Address([u8; 6]);

impl Address {
    /// Its bytes, the first one first.
    pub fn bytes(&self) -> [u8; 6] {
        self.0
    }

    /// The `count`th made in this run, for seat `seat`.
    pub fn made(seat: u32, count: u32) -> Address {
        let [_, a, b, c] = count.to_be_bytes();
        Address([0x02, 0x52, seat as u8, a, b, c])
    }
}

impl fmt::Display for Address {
    /// As the driver writes it in `HID_UNIQ`: `02:52:01:00:00:07`.
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let [a, b, c, d, e, g] = self.0;
        write!(f, "{a:02x}:{b:02x}:{c:02x}:{d:02x}:{e:02x}:{g:02x}")
    }
}

/// The event nodes of a pad that a game must be able to open (`Kind::parts`). A driver makes more of
/// them, hidraw's and a headset jack's, which no profile gets.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum NodePart {
    Motion,
    Touchpad,
    /// Buttons, sticks, triggers and rumble: the one a game opens first.
    Pad,
}

impl NodePart {
    /// Its name in the journal.
    pub fn name(self) -> &'static str {
        match self {
            NodePart::Motion => "motion",
            NodePart::Touchpad => "touchpad",
            NodePart::Pad => "pad",
        }
    }
}

/// `INPUT_PROP_ACCELEROMETER` (linux/input-event-codes.h).
const PROP_ACCELEROMETER: usize = 0x06;

/// Which node an input device of the pad has, from its sysfs bitmaps (`capabilities/key`,
/// `capabilities/abs`, `properties`), never from its name; `None` for the headset jack.
pub fn part_of(key: &str, abs: &str, properties: &str) -> Option<NodePart> {
    if Bits::parse(properties).has(PROP_ACCELEROMETER) {
        Some(NodePart::Motion)
    } else if Bits::parse(abs).has(usize::from(code::ABS_MT_POSITION_X)) {
        Some(NodePart::Touchpad)
    } else if Bits::parse(key).has(usize::from(code::BTN_SOUTH)) {
        Some(NodePart::Pad)
    } else {
        None
    }
}

/// The virtual pad's own clock, which a game divides turns by. It moves with the frames of the
/// physical pad's sensors, by that pad's own time, so a frame that reaches us late does not count as a
/// longer one; a report without a frame repeats it. It never goes back: the driver would take that for
/// a wrap, some 24 minutes forward.
#[derive(Debug, Clone, Copy, Default)]
pub struct Clock {
    micros: u64,
    /// When the last frame came.
    at: Option<Instant>,
    /// Its time on the physical pad's clock.
    stamp: Option<u32>,
}

impl Clock {
    pub fn micros(&self) -> u64 {
        self.micros
    }

    /// A frame of the sensors came at `now`.
    pub fn beat(&mut self, beat: Beat, now: Instant) {
        let stamp = match beat {
            Beat::Still => return,
            Beat::Host => None,
            Beat::Stamp(s) => Some(s),
        };
        let since = stamp
            .zip(self.stamp)
            .map(|(now, last)| now.wrapping_sub(last))
            // More than half the clock's range ahead is a step back.
            .filter(|&d| d <= u32::MAX / 2);
        self.micros += match since {
            Some(d) => u64::from(d),
            None => self
                .at
                .map_or(0, |at| now.saturating_duration_since(at).as_micros() as u64),
        };
        self.at = Some(now);
        self.stamp = stamp;
    }

    /// Another physical pad moves the clock from now on.
    pub fn another_pad(&mut self) {
        self.stamp = None;
    }
}

/// The level of the two motors.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct Motors {
    /// The left one, heavy.
    pub strong: u8,
    /// The right one, light.
    pub weak: u8,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_clock_follows_the_physical_pads_and_never_goes_back() {
        let start = Instant::now();
        let after = |ms| start + Duration::from_millis(ms);
        let mut c = Clock::default();
        let mut at = |beat, ms| {
            c.beat(beat, after(ms));
            c.micros()
        };
        assert_eq!(at(Beat::Host, 0), 0);
        // The pad's time is not known yet: ours.
        assert_eq!(at(Beat::Stamp(u32::MAX - 999), 4), 4_000);
        // From here on the pad's own, across its wrap, however late the frame comes.
        assert_eq!(at(Beat::Stamp(3_000), 30), 8_000);
        assert_eq!(at(Beat::Stamp(7_000), 31), 12_000);
        // Nothing measured: it stands still.
        assert_eq!(at(Beat::Still, 33), 12_000);
        assert_eq!(at(Beat::Stamp(11_000), 35), 16_000);
        // A gap (held): our own time since the last frame, not the pad's.
        assert_eq!(at(Beat::Host, 1_035), 1_016_000);
        assert_eq!(at(Beat::Stamp(500_000), 1_039), 1_020_000);
        // A step back of the pad's clock is not a step of an hour.
        assert_eq!(at(Beat::Stamp(400_000), 1_043), 1_024_000);
        // Another pad's time has nothing to do with this one's.
        c.another_pad();
        c.beat(Beat::Stamp(90_000_000), after(1_050));
        assert_eq!(c.micros(), 1_031_000);
    }

    #[test]
    fn each_device_made_has_its_own_address() {
        assert_ne!(Address::made(1, 1), Address::made(1, 2));
        assert_ne!(Address::made(1, 1), Address::made(2, 1));
        assert_eq!(
            Address::made(4, 0x0001_0203).to_string(),
            "02:52:04:01:02:03"
        );
    }

    #[test]
    fn the_parts_are_told_by_what_they_can_do() {
        // As hid-playstation declares them: buttons and sticks; motion; touch and a left button;
        // the headset jack, a switch only.
        assert_eq!(
            part_of("7fdb000000000000 0 0 0 0", "3003f", "0"),
            Some(NodePart::Pad)
        );
        assert_eq!(part_of("0", "3f", "40"), Some(NodePart::Motion));
        assert_eq!(
            part_of("2420 10000 0 0 0 0", "260800000000003", "5"),
            Some(NodePart::Touchpad)
        );
        assert_eq!(part_of("0", "0", "0"), None);
    }
}
