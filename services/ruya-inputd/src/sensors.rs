//! The motion sensors of a physical pad on their way to a virtual DualSense (06-input.md §4.2, §5.5,
//! RUY-2332): what the pad's motion node says, in the units of `Sensors`, and the reader that keeps it
//! up to date. Pure: a node is behind `Node`, the thread and the opens are in `linux::sensing`.
//!
//! The kernel's driver makes a node of its own for the sensors, with one frame per report of the pad,
//! also when the pad lies still. Scale and range come from the node (`EVIOCGABS`), never from a table
//! of models. A node sends only what changed, so after an open, or after events were lost, its state
//! is asked for.

use std::io;

use crate::pad::code;

/// Our units of the accelerometer in one g.
pub const ONE_G: i16 = 8192;
/// Our units of the gyroscope in one degree per second.
pub const PER_DEGREE: i16 = 16;

/// What the sensors of a pad say, in the frame of the kernel's PlayStation driver, which goes on as it
/// is: a pad that lies flat has one g on y.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Sensors {
    /// Turn rate about x, y, z: `PER_DEGREE` to one degree per second.
    pub gyro: [i16; 3],
    /// Acceleration along x, y, z: `ONE_G` to one g.
    pub accel: [i16; 3],
}

impl Sensors {
    /// A pad that lies still: also what a pad without sensors says.
    pub const REST: Sensors = Sensors {
        gyro: [0; 3],
        accel: [0, ONE_G, 0],
    };
}

/// How far a change of the sensors moves the pad's clock (`dualsense::Clock`).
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
}

/// `value` of an axis with `resolution` in units of which `per` make one g or degree a second.
fn scaled(value: i32, resolution: i32, per: i16) -> i16 {
    let (n, d) = (i64::from(value) * i64::from(per), i64::from(resolution));
    // To the nearest one, halves away from zero: cut off towards zero, a slow turn would be none.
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
        sensors.accel = self.accel.scaled(ONE_G).unwrap_or(Sensors::REST.accel);
        sensors.gyro = self.gyro.scaled(PER_DEGREE).unwrap_or(Sensors::REST.gyro);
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

/// Follows the sensors of one physical pad and hands on every change of what they say.
#[derive(Debug)]
pub struct Reader<N> {
    motion: Option<(N, Motion)>,
    now: Sensors,
}

impl<N> Default for Reader<N> {
    fn default() -> Self {
        Reader {
            motion: None,
            now: Sensors::REST,
        }
    }
}

impl<N: Node> Reader<N> {
    pub fn motion(&self) -> Option<&N> {
        self.motion.as_ref().map(|(node, _)| node)
    }

    /// From now on `node` is read, from the state it has. One that fails at once is not taken.
    pub fn open_motion(&mut self, node: N, send: &mut impl FnMut(Sensors, Beat)) {
        if let Ok(state) = Motion::read(&node) {
            self.motion = Some((node, state));
            state.put(&mut self.now);
            send(self.now, Beat::Host);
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
                        send(self.now, beat);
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
            send(self.now, Beat::Still);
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
            accel: [8192, -4096, 1],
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
            accel: [-4060, 8192, 0],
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
            accel: [0, 8000, 0],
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
                Some(vec![abs(code::ABS_RX, 192), SYN]),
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
}
