//! The motion sensors and the touchpad of a physical pad on their way to a matched virtual pad
//! (06-input.md §4.2, §5.5, RUY-2332): what the pad's two nodes say, in the units of `Sensors`, and the
//! reader that keeps it up to date. Pure: a node is behind `Node`, the thread and the opens are in
//! `linux::sensing`.
//!
//! The kernel's driver makes a node for the motion, with one frame per report of the pad, also when the
//! pad lies still, and one for the touchpad, which says something only when it is touched. So motion is
//! the beat, and a touch goes out with it. Scale and range come from the node (`EVIOCGABS`), never from
//! a table of models. A node sends only what changed, so after an open, or after events were lost, its
//! state is asked for.

use std::io;

use crate::pad::{code, scale, Range};

/// Our units of the accelerometer in one g.
pub const ONE_G: i16 = 8192;
/// Our units of the gyroscope in one degree per second.
pub const PER_DEGREE: i16 = 16;

/// The touch surface runs from 0 to these, as the DualSense's does.
pub const TOUCH_MAX: [u16; 2] = [1919, 1079];

/// A finger on the touchpad.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Contact {
    /// 0 to 127: another touch has another one.
    pub id: u8,
    /// Across, from the left, and down, from the top (`TOUCH_MAX`).
    pub at: [u16; 2],
}

/// What the touchpad says.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Touch {
    pub fingers: [Option<Contact>; 2],
    /// It is pressed down.
    pub click: bool,
}

impl Touch {
    pub const NONE: Touch = Touch {
        fingers: [None; 2],
        click: false,
    };

    /// Which touches there are, wherever they are.
    fn down(&self) -> ([Option<u8>; 2], bool) {
        (self.fingers.map(|f| f.map(|f| f.id)), self.click)
    }
}

/// What the sensors of a pad say, in the frame of the kernel's driver of its family, which goes on as it
/// is: the virtual pad is of the same family. A PlayStation pad that lies flat has one g on y.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Sensors {
    /// Turn rate about x, y, z: `PER_DEGREE` to one degree per second.
    pub gyro: [i16; 3],
    /// Acceleration along x, y, z: `ONE_G` to one g. `None` when nothing measures it: the virtual pad
    /// then lies flat, in the frame of its own driver.
    pub accel: Option<[i16; 3]>,
    pub touch: Touch,
}

impl Sensors {
    /// A pad that lies still, untouched: also what a pad without sensors says.
    pub const REST: Sensors = Sensors {
        gyro: [0; 3],
        accel: None,
        touch: Touch::NONE,
    };
}

/// How far a change of the sensors moves the pad's clock (`matched::Clock`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Beat {
    /// Not at all: nothing was measured.
    Still,
    /// By our own clock: the first frame after a gap, or a pad that sends no time.
    Host,
    /// To this time of the pad's own clock, in microseconds; it wraps.
    Stamp(u32),
}

/// An evdev event: type, code, value.
pub type Event = (u16, u16, i32);

/// What a node says about one of its axes; all zero for one it does not have.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct Axis {
    pub value: i32,
    pub maximum: i32,
    /// Units per g or per degree a second.
    pub resolution: i32,
}

/// An open event node.
pub trait Node {
    /// Some of the events that wait; none when nothing waits. Never waits itself.
    fn events(&mut self) -> io::Result<Vec<Event>>;
    fn axis(&self, code: u16) -> io::Result<Axis>;
    /// The value of the axis `code` in the first two slots.
    fn slots(&self, code: u16) -> io::Result<[i32; 2]>;
    fn pressed(&self, key: u16) -> io::Result<bool>;
}

/// `value` of an axis with `resolution` in units of which `per` make one g or degree a second.
fn scaled(value: i32, resolution: i32, per: i16) -> i16 {
    nearest(i64::from(value) * i64::from(per), i64::from(resolution))
}

/// `n / d` to the nearest one, halves away from zero: cut off towards zero, a slow turn would be none.
pub fn nearest(n: i64, d: i64) -> i16 {
    let nearest = (2 * n + n.signum() * d) / (2 * d);
    nearest.clamp(i16::MIN.into(), i16::MAX.into()) as i16
}

/// Three axes that belong together.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct Triple {
    values: [i32; 3],
    resolutions: [i32; 3],
}

impl Triple {
    fn read(node: &impl Node, codes: [u16; 3]) -> io::Result<Triple> {
        let mut t = Triple {
            values: [0; 3],
            resolutions: [0; 3],
        };
        for (i, code) in codes.into_iter().enumerate() {
            let axis = node.axis(code)?;
            t.values[i] = axis.value;
            t.resolutions[i] = axis.resolution;
        }
        Ok(t)
    }

    /// `None` when the node lacks one of the axes or does not say what its unit is.
    fn scaled(&self, per: i16) -> Option<[i16; 3]> {
        let known = self.resolutions.iter().all(|&r| r > 0);
        known.then(|| std::array::from_fn(|i| scaled(self.values[i], self.resolutions[i], per)))
    }
}

/// The state of a motion node.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct Motion {
    accel: Triple,
    gyro: Triple,
    stamp: Option<u32>,
}

impl Motion {
    fn read(node: &impl Node) -> io::Result<Motion> {
        Ok(Motion {
            accel: Triple::read(node, [code::ABS_X, code::ABS_Y, code::ABS_Z])?,
            gyro: Triple::read(node, [code::ABS_RX, code::ABS_RY, code::ABS_RZ])?,
            stamp: None,
        })
    }

    /// Takes one event; the frame's time when it ends one.
    fn event(&mut self, (kind, code, value): Event) -> Option<Beat> {
        match (kind, code) {
            (code::EV_ABS, code::ABS_X..=code::ABS_Z) => {
                self.accel.values[usize::from(code - code::ABS_X)] = value;
            }
            (code::EV_ABS, code::ABS_RX..=code::ABS_RZ) => {
                self.gyro.values[usize::from(code - code::ABS_RX)] = value;
            }
            (code::EV_MSC, code::MSC_TIMESTAMP) => self.stamp = Some(value as u32),
            (code::EV_SYN, code::SYN_REPORT) => {
                return Some(self.stamp.take().map_or(Beat::Host, Beat::Stamp));
            }
            _ => {}
        }
        None
    }

    fn put(&self, sensors: &mut Sensors) {
        sensors.accel = self.accel.scaled(ONE_G);
        sensors.gyro = self.gyro.scaled(PER_DEGREE).unwrap_or(Sensors::REST.gyro);
    }
}

/// No touch, as a tracking id.
const NO_TOUCH: i32 = -1;

/// One slot of a touchpad node.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct Slot {
    tracking: i32,
    at: [i32; 2],
    /// The number the game sees for the touch it sees.
    shown: Option<(i32, u8)>,
    /// The touch that was there when the node was opened: not the game's, until it is lifted.
    before: i32,
}

/// The state of a touchpad node.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct Touchpad {
    slots: [Slot; 2],
    /// The slot the next events are about.
    current: i32,
    maximum: [i32; 2],
    click: bool,
    /// Pressed since before the node was opened.
    click_before: bool,
    /// The number of the next touch.
    next: u8,
}

impl Touchpad {
    fn open(node: &impl Node) -> io::Result<Touchpad> {
        let empty = Slot {
            tracking: NO_TOUCH,
            at: [0; 2],
            shown: None,
            before: NO_TOUCH,
        };
        let mut pad = Touchpad {
            slots: [empty; 2],
            current: 0,
            maximum: [
                node.axis(code::ABS_MT_POSITION_X)?.maximum,
                node.axis(code::ABS_MT_POSITION_Y)?.maximum,
            ],
            click: false,
            click_before: false,
            next: 0,
        };
        pad.read(node)?;
        for slot in &mut pad.slots {
            slot.before = slot.tracking;
        }
        pad.click_before = pad.click;
        Ok(pad)
    }

    /// Takes over the state the node has.
    fn read(&mut self, node: &impl Node) -> io::Result<()> {
        let tracking = node.slots(code::ABS_MT_TRACKING_ID)?;
        let x = node.slots(code::ABS_MT_POSITION_X)?;
        let y = node.slots(code::ABS_MT_POSITION_Y)?;
        for (i, slot) in self.slots.iter_mut().enumerate() {
            slot.tracking = tracking[i];
            slot.at = [x[i], y[i]];
        }
        self.current = node.axis(code::ABS_MT_SLOT)?.value;
        self.click = node.pressed(code::BTN_LEFT)?;
        Ok(())
    }

    /// Takes one event; true when it ends a frame.
    fn event(&mut self, (kind, code, value): Event) -> bool {
        match (kind, code) {
            (code::EV_ABS, code::ABS_MT_SLOT) => self.current = value,
            (code::EV_ABS, _) => {
                let current = usize::try_from(self.current).ok();
                // A third finger is not the game's.
                if let Some(slot) = current.and_then(|i| self.slots.get_mut(i)) {
                    match code {
                        code::ABS_MT_TRACKING_ID => slot.tracking = value,
                        code::ABS_MT_POSITION_X => slot.at[0] = value,
                        code::ABS_MT_POSITION_Y => slot.at[1] = value,
                        _ => {}
                    }
                }
            }
            (code::EV_KEY, code::BTN_LEFT) => self.click = value != 0,
            (code::EV_SYN, code::SYN_REPORT) => return true,
            _ => {}
        }
        false
    }

    /// What the game sees now. Where one touch took the place of another, first the lift between them:
    /// the driver of the virtual pad knows a new touch only by that.
    fn frame(&mut self) -> (Option<Touch>, Touch) {
        self.click_before &= self.click;
        let (mut lifted, mut replaced) = ([false; 2], false);
        for (i, slot) in self.slots.iter_mut().enumerate() {
            if slot.before != slot.tracking {
                slot.before = NO_TOUCH;
            }
            let new = (slot.tracking >= 0 && slot.tracking != slot.before).then_some(slot.tracking);
            if new == slot.shown.map(|(tracking, _)| tracking) {
                continue;
            }
            lifted[i] = slot.shown.is_some() && new.is_some();
            replaced |= lifted[i];
            slot.shown = new.map(|tracking| (tracking, self.next));
            if new.is_some() {
                self.next = (self.next + 1) & 0x7f;
            }
        }
        let now = Touch {
            fingers: self.slots.map(|slot| {
                let (_, id) = slot.shown?;
                let at = |i: usize| {
                    let range = Range {
                        min: 0,
                        max: self.maximum[i],
                    };
                    scale(slot.at[i], range, 0, i32::from(TOUCH_MAX[i])) as u16
                };
                Some(Contact {
                    id,
                    at: [at(0), at(1)],
                })
            }),
            click: self.click && !self.click_before,
        };
        let lift = replaced.then(|| Touch {
            fingers: std::array::from_fn(|i| now.fingers[i].filter(|_| !lifted[i])),
            ..now
        });
        (lift, now)
    }
}

/// What one read of a node brought.
enum Taken {
    Events(Vec<Event>),
    /// The kernel dropped events: only the node's state is right.
    Lost,
    Gone,
}

fn take(node: &mut impl Node) -> Taken {
    let lost = |e: &Event| (e.0, e.1) == (code::EV_SYN, code::SYN_DROPPED);
    match node.events() {
        Err(_) => Taken::Gone,
        Ok(events) if events.iter().any(lost) => loop {
            // What waits is older than the state that is asked for next.
            match node.events() {
                Ok(rest) if rest.is_empty() => return Taken::Lost,
                Ok(_) => {}
                Err(_) => return Taken::Gone,
            }
        },
        Ok(events) => Taken::Events(events),
    }
}

/// Follows the sensors of one physical pad and hands on every change of what they say. A touch waits
/// for the next frame of the motion node, so one report of the pad stays one report.
#[derive(Debug)]
pub struct Reader<N> {
    motion: Option<(N, Motion)>,
    touchpad: Option<(N, Touchpad)>,
    now: Sensors,
    /// The touch in `now` was not handed on yet.
    waiting: bool,
}

impl<N> Default for Reader<N> {
    fn default() -> Self {
        Reader {
            motion: None,
            touchpad: None,
            now: Sensors::REST,
            waiting: false,
        }
    }
}

impl<N: Node> Reader<N> {
    pub fn motion(&self) -> Option<&N> {
        self.motion.as_ref().map(|(node, _)| node)
    }

    pub fn touchpad(&self) -> Option<&N> {
        self.touchpad.as_ref().map(|(node, _)| node)
    }

    fn hand_on(&mut self, beat: Beat, send: &mut impl FnMut(Sensors, Beat)) {
        self.waiting = false;
        send(self.now, beat);
    }

    /// From now on `node` is read, from the state it has. One that fails at once is not taken.
    pub fn open_motion(&mut self, node: N, send: &mut impl FnMut(Sensors, Beat)) {
        if let Ok(state) = Motion::read(&node) {
            self.motion = Some((node, state));
            state.put(&mut self.now);
            self.hand_on(Beat::Host, send);
        }
    }

    /// The same for the touchpad. What touches it now is not the game's until it is lifted.
    pub fn open_touchpad(&mut self, node: N) {
        self.touchpad = Touchpad::open(&node).ok().map(|state| (node, state));
    }

    fn touched(&mut self, touch: Touch, send: &mut impl FnMut(Sensors, Beat)) {
        if touch == self.now.touch {
            return;
        }
        // Two frames in one read: a finger that came or went in the first is not passed over.
        if self.waiting && touch.down() != self.now.touch.down() {
            self.hand_on(Beat::Still, send);
        }
        self.now.touch = touch;
        self.waiting = true;
    }

    /// The touchpad has something. To be called before `read_motion` when both have.
    pub fn read_touchpad(&mut self, send: &mut impl FnMut(Sensors, Beat)) {
        let Some((mut node, mut state)) = self.touchpad.take() else {
            return;
        };
        let mut frame = |state: &mut Touchpad| {
            let (lift, now) = state.frame();
            for touch in lift.into_iter().chain([now]) {
                self.touched(touch, send);
            }
        };
        let there = match take(&mut node) {
            Taken::Events(events) => {
                for event in events {
                    if state.event(event) {
                        frame(&mut state);
                    }
                }
                true
            }
            Taken::Lost => {
                let read = state.read(&node).is_ok();
                if read {
                    frame(&mut state);
                }
                read
            }
            Taken::Gone => false,
        };
        if there {
            self.touchpad = Some((node, state));
        } else {
            self.touched(Touch::NONE, send);
        }
        if self.waiting && self.motion.is_none() {
            self.hand_on(Beat::Still, send);
        }
    }

    /// The motion node has something: every frame goes on, none is left out or averaged.
    pub fn read_motion(&mut self, send: &mut impl FnMut(Sensors, Beat)) {
        let Some((mut node, mut state)) = self.motion.take() else {
            return;
        };
        match take(&mut node) {
            Taken::Events(events) => {
                for event in events {
                    if let Some(beat) = state.event(event) {
                        state.put(&mut self.now);
                        self.hand_on(beat, send);
                    }
                }
                self.motion = Some((node, state));
            }
            Taken::Lost => self.open_motion(node, send),
            Taken::Gone => {}
        }
        if self.motion.is_none() {
            self.now.gyro = Sensors::REST.gyro;
            self.now.accel = Sensors::REST.accel;
            self.hand_on(Beat::Still, send);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::{HashMap, VecDeque};

    /// A node that answers what the test put into it.
    #[derive(Debug, Default)]
    struct Fake {
        axes: HashMap<u16, Axis>,
        slots: HashMap<u16, [i32; 2]>,
        click: bool,
        /// What each read brings; an error ends the node.
        reads: VecDeque<Option<Vec<Event>>>,
    }

    impl Node for Fake {
        fn events(&mut self) -> io::Result<Vec<Event>> {
            match self.reads.pop_front() {
                Some(Some(events)) => Ok(events),
                Some(None) => Err(io::Error::other("ENODEV")),
                None => Ok(Vec::new()),
            }
        }
        fn axis(&self, code: u16) -> io::Result<Axis> {
            Ok(self.axes.get(&code).copied().unwrap_or_default())
        }
        fn slots(&self, code: u16) -> io::Result<[i32; 2]> {
            Ok(self.slots[&code])
        }
        fn pressed(&self, key: u16) -> io::Result<bool> {
            Ok(self.click && key == code::BTN_LEFT)
        }
    }

    const SYN: Event = (code::EV_SYN, code::SYN_REPORT, 0);
    const DROPPED: Event = (code::EV_SYN, code::SYN_DROPPED, 0);

    fn abs(code: u16, value: i32) -> Event {
        (code::EV_ABS, code, value)
    }

    fn stamp(micros: u32) -> Event {
        (code::EV_MSC, code::MSC_TIMESTAMP, micros as i32)
    }

    /// The motion node of a pad with these units per g and per degree a second, 0 for none.
    fn node(per_g: i32, per_degree: i32) -> Fake {
        let axis = |resolution| Axis {
            resolution,
            ..Axis::default()
        };
        let mut axes = HashMap::new();
        axes.extend([code::ABS_X, code::ABS_Y, code::ABS_Z].map(|c| (c, axis(per_g))));
        axes.extend([code::ABS_RX, code::ABS_RY, code::ABS_RZ].map(|c| (c, axis(per_degree))));
        Fake {
            axes,
            ..Fake::default()
        }
    }

    fn dualsense() -> Fake {
        node(8192, 1024)
    }

    type Sent = Vec<(Sensors, Beat)>;

    /// A reader on `node`, with what it handed on for it.
    fn opened(node: Fake) -> (Reader<Fake>, Sent) {
        let mut reader = Reader::default();
        let mut sent = Vec::new();
        reader.open_motion(node, &mut |s, b| sent.push((s, b)));
        (reader, sent)
    }

    /// What the reader hands on when its motion node brings `reads`.
    fn moved(reader: &mut Reader<Fake>, reads: Vec<Option<Vec<Event>>>) -> Sent {
        let mut sent = Vec::new();
        reader.motion.as_mut().expect("a motion node").0.reads = reads.into();
        reader.read_motion(&mut |s, b| sent.push((s, b)));
        sent
    }

    #[test]
    fn each_pads_own_units_become_ours() {
        // DualSense and DualShock 4: 1024 to a degree a second, 8192 to a g.
        let (mut r, _) = opened(dualsense());
        let sent = moved(
            &mut r,
            vec![Some(vec![
                abs(code::ABS_RX, 100 * 1024),
                abs(code::ABS_RY, -2048 * 1024),
                abs(code::ABS_RZ, 64),
                abs(code::ABS_X, 8192),
                abs(code::ABS_Y, -4096),
                abs(code::ABS_Z, 1),
                stamp(5),
                SYN,
            ])],
        );
        let want = Sensors {
            gyro: [1600, i16::MIN, 1],
            accel: Some([8192, -4096, 1]),
            ..Sensors::REST
        };
        assert_eq!(sent, [(want, Beat::Stamp(5))]);
        // DualShock 3: 113 to a g, no gyroscope, no time.
        let (mut r, sent) = opened(node(113, 0));
        assert_eq!(sent[0].0.gyro, [0; 3]);
        let sent = moved(
            &mut r,
            vec![Some(vec![
                abs(code::ABS_Y, 113),
                abs(code::ABS_X, -56),
                SYN,
            ])],
        );
        let want = Sensors {
            gyro: [0; 3],
            accel: Some([-4060, 8192, 0]),
            ..Sensors::REST
        };
        assert_eq!(sent, [(want, Beat::Host)]);
    }

    #[test]
    fn values_go_to_the_nearest_unit_and_stay_in_range() {
        // 64 of the node are one of ours: symmetric around zero, halves away from it.
        for (value, want) in [
            (31, 0),
            (32, 1),
            (95, 1),
            (96, 2),
            (-31, 0),
            (-32, -1),
            (-96, -2),
            (2048 * 1024, i16::MAX),
            (i32::MAX, i16::MAX),
            (i32::MIN, i16::MIN),
        ] {
            assert_eq!(scaled(value, 1024, PER_DEGREE), want, "{value}");
        }
    }

    #[test]
    fn a_part_without_a_unit_is_at_rest() {
        let (mut r, sent) = opened(node(0, 1024));
        assert_eq!(sent, [(Sensors::REST, Beat::Host)]);
        let sent = moved(
            &mut r,
            vec![Some(vec![
                abs(code::ABS_X, 500),
                abs(code::ABS_RX, 64),
                SYN,
            ])],
        );
        assert_eq!(sent[0].0.accel, Sensors::REST.accel);
        assert_eq!(sent[0].0.gyro, [1, 0, 0]);
        // One axis of the three missing: the part says nothing useful.
        let mut half = dualsense();
        half.axes.remove(&code::ABS_RZ);
        let (_, sent) = opened(half);
        assert_eq!(sent[0].0.gyro, [0; 3]);
    }

    #[test]
    fn a_node_starts_with_the_state_it_has() {
        let mut still = dualsense();
        still.axes.get_mut(&code::ABS_Y).unwrap().value = 8000;
        let (mut r, sent) = opened(still);
        let mut want = Sensors {
            gyro: [0; 3],
            accel: Some([0, 8000, 0]),
            ..Sensors::REST
        };
        assert_eq!(sent, [(want, Beat::Host)]);
        // The kernel sends only what changed: the rest is still known.
        want.gyro[0] = 1;
        let sent = moved(
            &mut r,
            vec![Some(vec![abs(code::ABS_RX, 64), stamp(1), SYN])],
        );
        assert_eq!(sent, [(want, Beat::Stamp(1))]);
    }

    #[test]
    fn every_frame_goes_on_with_its_own_time() {
        let (mut r, _) = opened(dualsense());
        // A pad that lies still sends its time alone; the third frame comes in two reads.
        let sent = moved(
            &mut r,
            vec![Some(vec![
                stamp(4000),
                SYN,
                abs(code::ABS_RX, 640),
                stamp(8000),
                SYN,
                abs(code::ABS_RX, 1280),
            ])],
        );
        let beats: Vec<_> = sent.iter().map(|(s, b)| (s.gyro[0], *b)).collect();
        assert_eq!(beats, [(0, Beat::Stamp(4000)), (10, Beat::Stamp(8000))]);
        let sent = moved(&mut r, vec![Some(vec![stamp(12000), SYN])]);
        assert_eq!((sent[0].0.gyro[0], sent[0].1), (20, Beat::Stamp(12000)));
        assert!(moved(&mut r, vec![]).is_empty());
    }

    #[test]
    fn after_lost_events_the_nodes_state_counts() {
        let (mut r, _) = opened(dualsense());
        let axes = &mut r.motion.as_mut().unwrap().0.axes;
        axes.get_mut(&code::ABS_RX).unwrap().value = 6400;
        let sent = moved(
            &mut r,
            vec![
                Some(vec![
                    abs(code::ABS_RX, 64),
                    SYN,
                    DROPPED,
                    abs(code::ABS_RX, 128),
                ]),
                // More than one read's worth waited.
                Some(vec![abs(code::ABS_RX, 192), SYN]),
                Some(vec![abs(code::ABS_RX, 256), SYN]),
            ],
        );
        // One frame, and the pad's time starts anew: how much was lost is not known.
        assert_eq!(sent.len(), 1);
        assert_eq!((sent[0].0.gyro[0], sent[0].1), (100, Beat::Host));
        assert!(r.motion.as_ref().unwrap().0.reads.is_empty());
    }

    #[test]
    fn a_node_that_goes_leaves_the_pad_at_rest() {
        for reads in [vec![None], vec![Some(vec![DROPPED]), None]] {
            let (mut r, _) = opened(dualsense());
            moved(&mut r, vec![Some(vec![abs(code::ABS_RX, 6400), SYN])]);
            assert_eq!(moved(&mut r, reads), [(Sensors::REST, Beat::Still)]);
            assert!(r.motion().is_none());
            r.read_motion(&mut |_, _| panic!("there is no node"));
        }
    }

    // ---- touch ------------------------------------------------------------------------------

    /// A touchpad of this size with these touches (tracking id, x, y).
    fn touchpad(maximum: [i32; 2], touches: [(i32, i32, i32); 2]) -> Fake {
        let axis = |maximum| Axis {
            maximum,
            ..Axis::default()
        };
        let mut fake = Fake::default();
        let [x, y] = maximum;
        fake.axes.insert(code::ABS_MT_POSITION_X, axis(x));
        fake.axes.insert(code::ABS_MT_POSITION_Y, axis(y));
        place(&mut fake, touches);
        fake
    }

    fn place(fake: &mut Fake, touches: [(i32, i32, i32); 2]) {
        fake.slots = HashMap::from([
            (code::ABS_MT_TRACKING_ID, touches.map(|t| t.0)),
            (code::ABS_MT_POSITION_X, touches.map(|t| t.1)),
            (code::ABS_MT_POSITION_Y, touches.map(|t| t.2)),
        ]);
    }

    const NOBODY: (i32, i32, i32) = (NO_TOUCH, 0, 0);

    fn slot(n: i32) -> Event {
        abs(code::ABS_MT_SLOT, n)
    }

    /// The events of a touch with this tracking id in the current slot.
    fn finger(tracking: i32, x: i32, y: i32) -> [Event; 3] {
        [
            abs(code::ABS_MT_TRACKING_ID, tracking),
            abs(code::ABS_MT_POSITION_X, x),
            abs(code::ABS_MT_POSITION_Y, y),
        ]
    }

    fn contact(id: u8, x: u16, y: u16) -> Option<Contact> {
        Some(Contact { id, at: [x, y] })
    }

    const LIFT: Event = (code::EV_ABS, code::ABS_MT_TRACKING_ID, NO_TOUCH);

    /// What a pad with only the touchpad `node` hands on for these reads.
    struct Alone(Reader<Fake>);

    impl Alone {
        fn on(node: Fake) -> Alone {
            let mut reader = Reader::default();
            reader.open_touchpad(node);
            Alone(reader)
        }

        fn reads(&mut self, reads: Vec<Option<Vec<Event>>>) -> Vec<Touch> {
            touched(&mut self.0, reads)
                .into_iter()
                .map(|(s, beat)| {
                    assert_eq!(beat, Beat::Still, "a touch measures no time");
                    s.touch
                })
                .collect()
        }

        fn events(&mut self, events: &[&[Event]]) -> Vec<Touch> {
            self.reads(vec![Some(events.concat())])
        }
    }

    fn touched(reader: &mut Reader<Fake>, reads: Vec<Option<Vec<Event>>>) -> Sent {
        let mut sent = Vec::new();
        reader.touchpad.as_mut().expect("a touchpad").0.reads = reads.into();
        reader.read_touchpad(&mut |s, b| sent.push((s, b)));
        sent
    }

    fn fingers(sent: &[Touch]) -> Vec<[Option<Contact>; 2]> {
        assert!(sent.iter().all(|t| !t.click));
        sent.iter().map(|t| t.fingers).collect()
    }

    #[test]
    fn two_fingers_come_move_and_go() {
        let mut pad = Alone::on(touchpad([1919, 1079], [NOBODY; 2]));
        let sent = pad.events(&[&finger(40, 1919, 1079), &[SYN]]);
        assert_eq!(fingers(&sent), [[contact(0, 1919, 1079), None]]);
        let sent = pad.events(&[&[slot(1)], &finger(41, 7, 0), &[SYN]]);
        assert_eq!(fingers(&sent), [[contact(0, 1919, 1079), contact(1, 7, 0)]]);
        // Only what changed is said: the first finger moves down, the second is where it was.
        let sent = pad.events(&[&[slot(0), abs(code::ABS_MT_POSITION_Y, 500), SYN]]);
        assert_eq!(fingers(&sent), [[contact(0, 1919, 500), contact(1, 7, 0)]]);
        let sent = pad.events(&[&[LIFT, SYN]]);
        assert_eq!(fingers(&sent), [[None, contact(1, 7, 0)]]);
        // A new touch in the slot is another one; a third finger is nobody's.
        let sent = pad.events(&[&finger(42, 1, 2), &[slot(2)], &finger(43, 9, 9), &[SYN]]);
        assert_eq!(fingers(&sent), [[contact(2, 1, 2), contact(1, 7, 0)]]);
        assert!(pad.events(&[&[abs(code::ABS_X, 5), SYN]]).is_empty());
    }

    #[test]
    fn a_smaller_touchpad_fills_the_whole_surface() {
        // The DualShock 4's.
        let mut pad = Alone::on(touchpad([1919, 941], [NOBODY; 2]));
        let sent = pad.events(&[
            &finger(1, 1919, 941),
            &[slot(1)],
            &finger(2, 960, 470),
            &[SYN],
        ]);
        assert_eq!(
            fingers(&sent),
            [[contact(0, 1919, 1079), contact(1, 960, 538)]]
        );
    }

    #[test]
    fn the_touchpads_click_is_its_left_button() {
        let mut pad = Alone::on(touchpad([1919, 1079], [NOBODY; 2]));
        let button = |value| [(code::EV_KEY, code::BTN_LEFT, value), SYN];
        let clicks = |sent: Vec<Touch>| sent.iter().map(|t| t.click).collect::<Vec<_>>();
        assert_eq!(clicks(pad.events(&[&button(1)])), [true]);
        assert_eq!(clicks(pad.events(&[&button(0)])), [false]);
        // Both in one read: the press still arrives.
        assert_eq!(clicks(pad.events(&[&button(1), &button(0)])), [true, false]);
    }

    #[test]
    fn a_tap_inside_one_read_is_not_passed_over() {
        let mut pad = Alone::on(touchpad([1919, 1079], [NOBODY; 2]));
        let sent = pad.events(&[
            &finger(1, 10, 10),
            &[SYN, abs(code::ABS_MT_POSITION_X, 12), SYN, LIFT, SYN],
        ]);
        assert_eq!(fingers(&sent), [[contact(0, 12, 10), None], [None; 2]]);
    }

    #[test]
    fn a_touch_that_took_the_place_of_another_is_a_lift_first() {
        let mut pad = Alone::on(touchpad([1919, 1079], [NOBODY; 2]));
        pad.events(&[&finger(1, 10, 10), &[slot(1)], &finger(2, 20, 20), &[SYN]]);
        // Lost events: the finger was lifted and is back in the same slot, the other one moved.
        place(
            &mut pad.0.touchpad.as_mut().unwrap().0,
            [(3, 30, 30), (2, 25, 25)],
        );
        let sent = pad.reads(vec![Some(vec![DROPPED, SYN]), Some(vec![LIFT, SYN])]);
        let other = contact(1, 25, 25);
        assert_eq!(fingers(&sent), [[None, other], [contact(2, 30, 30), other]]);
        // The node's own slot counts from then on, which was 0.
        let sent = pad.events(&[&[LIFT, SYN]]);
        assert_eq!(fingers(&sent), [[None, other]]);
    }

    #[test]
    fn what_touched_the_pad_before_waits_until_it_is_lifted() {
        let mut held = touchpad([1919, 1079], [(5, 10, 10), NOBODY]);
        held.click = true;
        let mut pad = Alone::on(held);
        // The thumb that closed the overlay moves and still presses; another finger is a new one.
        let moves = [abs(code::ABS_MT_POSITION_X, 50), SYN];
        assert!(pad.events(&[&moves]).is_empty());
        let sent = pad.events(&[&[slot(1)], &finger(6, 7, 7), &[SYN]]);
        assert_eq!(fingers(&sent), [[None, contact(0, 7, 7)]]);
        // Lost events do not make the old ones new.
        place(
            &mut pad.0.touchpad.as_mut().unwrap().0,
            [(5, 60, 60), NOBODY],
        );
        let sent = pad.reads(vec![Some(vec![DROPPED, SYN])]);
        assert_eq!(fingers(&sent), [[None; 2]]);
        let up = [LIFT, (code::EV_KEY, code::BTN_LEFT, 0), SYN];
        assert!(pad.events(&[&[slot(0)], &up]).is_empty());
        let down = [(code::EV_KEY, code::BTN_LEFT, 1), SYN];
        let sent = pad.events(&[&finger(7, 60, 60), &down]);
        assert_eq!(sent[0].fingers, [contact(1, 60, 60), None]);
        assert!(sent[0].click);
    }

    #[test]
    fn numbers_of_touches_stay_below_128() {
        let mut pad = Alone::on(touchpad([1919, 1079], [NOBODY; 2]));
        for n in 0..=128 {
            let sent = pad.events(&[&finger(n, 1, 1), &[SYN]]);
            let [first, _] = sent[0].fingers;
            assert_eq!(first.map(|c| i32::from(c.id)), Some(n % 128));
            pad.events(&[&[LIFT, SYN]]);
        }
    }

    #[test]
    fn a_touch_goes_out_with_the_next_motion_frame() {
        let (mut r, _) = opened(dualsense());
        r.open_touchpad(touchpad([1919, 1079], [NOBODY; 2]));
        let down = [&finger(1, 10, 10)[..], &[SYN]].concat();
        assert!(touched(&mut r, vec![Some(down)]).is_empty(), "it waits");
        let sent = moved(&mut r, vec![Some(vec![stamp(9), SYN, stamp(13), SYN])]);
        assert_eq!(sent.len(), 2);
        assert_eq!(sent[0].0.touch.fingers, [contact(0, 10, 10), None]);
        assert_eq!(sent[0].1, Beat::Stamp(9));
        // The motion node goes: the touchpad goes on by itself.
        moved(&mut r, vec![None]);
        let sent = touched(&mut r, vec![Some(vec![LIFT, SYN])]);
        assert_eq!(sent, [(Sensors::REST, Beat::Still)]);
    }

    #[test]
    fn a_touchpad_that_goes_lifts_its_fingers() {
        let mut pad = Alone::on(touchpad([1919, 1079], [NOBODY; 2]));
        pad.events(&[&finger(1, 10, 10), &[SYN]]);
        assert_eq!(pad.reads(vec![None]), [Touch::NONE]);
        assert!(pad.0.touchpad().is_none());
        pad.0.read_touchpad(&mut |_, _| panic!("there is no node"));
    }
}
