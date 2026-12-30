//! The virtual DualSense as the kernel's `hid-playstation` sees it (06-input.md §5.5, RUY-2302): the
//! USB form's descriptor, input report, feature reports and the motor bytes of its output report.
//! Pure bytes; `matched` asks for them, `uhid` carries them, the router decides when.
//!
//! The descriptor and the calibration are our own, first written for the checks' stand-in
//! (`scripts/vm_uhid_pad.py`, proven with the driver and SDL on the Dell, 06 §1b): they declare the
//! reports the driver and SDL read, no more. Where a value lies in a report is a fact of the
//! protocol (the driver's parser shows it); no table or structure is copied.
//!
//! Motion and touch are the physical pad's (`sensors`, RUY-2332).

use crate::hid::*;
use crate::matched::{byte, Address, Ids, Motors, NodePart, Report};
use crate::pad::{PadAxis, PadButton, PadState};
use crate::sensors::{Contact, Sensors, ONE_G, PER_DEGREE};

pub const IDS: Ids = Ids {
    name: "DualSense Wireless Controller",
    vendor: 0x054c,
    product: 0x0ce6,
    // SDL picks its mapping by this number (with the driver's mark for its own layout): another one
    // gives it the mapping for hid-generic, whose right stick and triggers are swapped.
    version: 0x0111,
};

/// What it can carry (`caps`).
pub const CARRIES: [&str; 8] = [
    "buttons",
    "sticks",
    "analog_triggers",
    "dpad",
    "gyro",
    "accelerometer",
    "touchpad",
    "rumble",
];

/// The nodes a game must be able to open. The driver makes one more, the headset jack's.
pub const PARTS: [NodePart; 3] = [NodePart::Motion, NodePart::Touchpad, NodePart::Pad];

// ---- the descriptor -----------------------------------------------------------------------------

/// The report descriptor: input report 1 (63 bytes), output report 2 (47) and the feature reports.
pub fn descriptor() -> Vec<u8> {
    let d = &mut Vec::new();
    item(d, USAGE_PAGE, 0x01);
    item(d, USAGE, 0x05); // a gamepad
    item(d, COLLECTION, 1);
    item(d, REPORT_ID, u16::from(REPORT_IN));
    item(d, USAGE_PAGE, 0x01);
    for axis in [0x30, 0x31, 0x32, 0x35, 0x33, 0x34] {
        item(d, USAGE, axis);
    }
    item(d, LOGICAL_MIN, 0);
    item(d, LOGICAL_MAX, 255);
    fields(d, IN, 8, 6, VARIABLE);
    vendor(d, IN, 0x20, 8, 1);
    item(d, USAGE_PAGE, 0x01);
    item(d, USAGE, 0x39); // the hat
    item(d, LOGICAL_MIN, 0);
    item(d, LOGICAL_MAX, 7);
    fields(d, IN, 4, 1, NULLABLE);
    item(d, USAGE_PAGE, 0x09); // buttons 1 to 15
    item(d, USAGE_MIN, 1);
    item(d, USAGE_MAX, 15);
    item(d, LOGICAL_MIN, 0);
    item(d, LOGICAL_MAX, 1);
    fields(d, IN, 1, 15, VARIABLE);
    vendor(d, IN, 0x21, 1, 13);
    vendor(d, IN, 0x22, 8, 52);
    item(d, REPORT_ID, u16::from(REPORT_OUT));
    vendor(d, OUT, 0x23, 8, 47);
    for (id, size) in [
        (0x05, 40),
        (0x08, 47),
        (0x09, 19),
        (0x20, 63),
        (0x22, 63),
        (0x80, 63),
        (0x81, 63),
    ] {
        d.extend([REPORT_ID | 1, id]); // one byte also from 0x80 on
        vendor(d, FEATURE, 0x30 + u16::from(id & 0x0f), 8, size);
    }
    d.push(END_COLLECTION);
    std::mem::take(d)
}

// ---- what the pad says --------------------------------------------------------------------------

const REPORT_IN: u8 = 0x01;
const REPORT_OUT: u8 = 0x02;

/// The bytes of the report the player moves: six axes, then the hat and the buttons.
pub type Controls = [u8; 10];

/// The hat for a D-pad's direction (x, y; up is -1): 0 is up, clockwise; 8 is at rest.
fn hat(direction: (i32, i32)) -> u8 {
    match direction {
        (0, -1) => 0,
        (1, -1) => 1,
        (1, 0) => 2,
        (1, 1) => 3,
        (0, 1) => 4,
        (-1, 1) => 5,
        (-1, 0) => 6,
        (-1, -1) => 7,
        _ => 8,
    }
}

/// What the pad shows of `state`. The PS button (Guide is the console's) and the mute button are never
/// pressed; the touchpad's click comes with the sensors (`report`).
pub fn controls(state: &PadState) -> Controls {
    // -32768..32767 to 0..255; 0 is 128.
    let stick = |a| ((state.axis(a) + 32768) >> 8).clamp(0, 255) as u8;
    let (l2, r2) = (
        state.trigger_byte(PadAxis::LeftTrigger),
        state.trigger_byte(PadAxis::RightTrigger),
    );
    let on = |b| state.pressed(b);
    [
        stick(PadAxis::LeftX),
        stick(PadAxis::LeftY),
        stick(PadAxis::RightX),
        stick(PadAxis::RightY),
        l2,
        r2,
        hat(state.dpad())
            | byte([
                false,
                false,
                false,
                false,
                on(PadButton::West),
                on(PadButton::South),
                on(PadButton::East),
                on(PadButton::North),
            ]),
        byte([
            on(PadButton::L1),
            on(PadButton::R1),
            // The pad has a digital bit beside each trigger's axis: set while it is pulled at all.
            l2 > 0,
            r2 > 0,
            on(PadButton::Select),
            on(PadButton::Start),
            on(PadButton::L3),
            on(PadButton::R3),
        ]),
        0,
        0,
    ]
}

/// The sticks as `controls` puts them and the driver shows them. Until its first report the driver's
/// read 0, a stick pushed all the way.
pub fn sticks(state: &PadState) -> [i32; 4] {
    let c = controls(state);
    [c[0], c[1], c[2], c[3]].map(i32::from)
}

/// The touchpad's click, beside the PS button.
const CLICK: u8 = 1 << 1;

/// A place for a finger: its number and 12 bits each across and down.
fn point(finger: Option<Contact>) -> [u8; 4] {
    let Some(Contact { id, at: [x, y] }) = finger else {
        return [0x80, 0, 0, 0];
    };
    let [x, y] = [x.to_le_bytes(), (y << 4).to_le_bytes()];
    [id & 0x7f, x[0], x[1] | y[0], y[1]]
}

/// Charged (the high half) and full (the low half), so nothing warns about a battery nobody has.
const BATTERY_FULL: u8 = 0x2a;

/// The whole input report for `state` and `sensors`, the battery full. `seq` counts the reports,
/// `micros` is the pad's own clock.
pub fn report(state: &PadState, sensors: &Sensors, seq: u8, micros: u64) -> Report {
    let mut r = [0u8; 64];
    r[0] = REPORT_IN;
    let body = &mut r[1..];
    let c = controls(state);
    body[..6].copy_from_slice(&c[..6]);
    body[6] = seq;
    body[7..11].copy_from_slice(&c[6..]);
    // Flat on a table, one g on y, when the player's pad says nothing of it.
    let accel = sensors.accel.unwrap_or([0, ONE_G, 0]);
    for (i, v) in sensors.gyro.into_iter().chain(accel).enumerate() {
        body[15 + 2 * i..17 + 2 * i].copy_from_slice(&v.to_le_bytes());
    }
    // The clock counts thirds of a microsecond and wraps.
    body[27..31].copy_from_slice(&(micros.wrapping_mul(3) as u32).to_le_bytes());
    if sensors.touch.click {
        body[9] |= CLICK;
    }
    for (i, finger) in sensors.touch.fingers.into_iter().enumerate() {
        body[32 + 4 * i..36 + 4 * i].copy_from_slice(&point(finger));
    }
    body[52] = BATTERY_FULL;
    r
}

/// The answer to a feature request, its id first; `None` for one the pad does not have.
pub fn feature(id: u8, address: &Address) -> Option<Vec<u8>> {
    let mut d;
    match id {
        // Calibration: no bias; our units (`sensors`) as they are, told at 540 deg/s and one g.
        0x05 => {
            d = vec![0u8; 41];
            let speed = 540i16;
            let turn = speed * PER_DEGREE;
            let values = [
                [0, 0, 0].as_slice(),
                &[turn, -turn, turn, -turn, turn, -turn],
                &[speed, speed],
                &[ONE_G, -ONE_G, ONE_G, -ONE_G, ONE_G, -ONE_G],
            ];
            for (n, v) in values.concat().into_iter().enumerate() {
                d[1 + 2 * n..3 + 2 * n].copy_from_slice(&v.to_le_bytes());
            }
        }
        // The address, last byte first.
        0x09 => {
            d = vec![0u8; 20];
            for (to, from) in d[1..7].iter_mut().zip(address.bytes().iter().rev()) {
                *to = *from;
            }
        }
        // The firmware: only the version at 44 matters (the driver asks for the newer form of
        // rumble from 2.21 on). It only logs the hardware and firmware numbers at 24 and 28.
        0x20 => {
            d = vec![0u8; 64];
            d[24..28].copy_from_slice(&0x0100_0617u32.to_le_bytes());
            d[28..32].copy_from_slice(&0x0110_0030u32.to_le_bytes());
            d[44..46].copy_from_slice(&0x0630u16.to_le_bytes());
        }
        _ => return None,
    }
    d[0] = id;
    Some(d)
}

// ---- what the pad is told -----------------------------------------------------------------------
/// The motors' level in an output report (its id first). `None` for a report that does not set them:
/// lights, sound, or not this pad's report at all. The driver sends some of those by itself.
pub fn motors(report: &[u8]) -> Option<Motors> {
    let (&REPORT_OUT, body) = report.split_first()? else {
        return None;
    };
    // The older form of rumble, and the newer one our firmware's version asks for.
    let (older, newer) = (body.first()? & 1 != 0, body.get(38)? & 4 != 0);
    (older || newer).then(|| Motors {
        strong: body[3],
        weak: body[2],
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::pad::{PadInput, STICK_MAX, STICK_MIN, TRIGGER_MAX};
    use crate::sensors::{Touch, TOUCH_MAX};

    /// What `scripts/vm_uhid_pad.py` sends, which the driver and SDL took on the Dell (06 §1b).
    const DESCRIPTOR: &str = "05010905a10185010501093009310932093509330934150026ff007508950681020600ff0920150026ff00750895018102050109391500250775049501814205091901290f150025017501950f81020600ff0921150026ff007501950d81020600ff0922150026ff0075089534810285020600ff0923150026ff007508952f910285050600ff0935150026ff0075089528b10285080600ff0938150026ff007508952fb10285090600ff0939150026ff0075089513b10285200600ff0930150026ff007508953fb10285220600ff0932150026ff007508953fb10285800600ff0930150026ff007508953fb10285810600ff0931150026ff007508953fb102c0";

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

    fn pressed(b: PadButton) -> Controls {
        controls(&state(&[PadInput::Button(b, true)]))
    }

    #[test]
    fn the_descriptor_is_the_one_the_driver_took() {
        assert_eq!(hex(&descriptor()), DESCRIPTOR);
    }

    #[test]
    fn the_neutral_report_is_a_pad_nobody_holds() {
        let r = report(&PadState::default(), &Sensors::REST, 7, 1_000_000);
        let mut want = [0u8; 64];
        want[0] = 1;
        want[1..5].fill(128);
        want[7] = 7;
        want[8] = 8;
        want[24..26].copy_from_slice(&[0x00, 0x20]);
        want[28..32].copy_from_slice(&3_000_000u32.to_le_bytes());
        want[33] = 0x80;
        want[37] = 0x80;
        want[53] = 0x2a;
        assert_eq!(r, want);
    }

    #[test]
    fn every_button_has_its_own_bit() {
        use PadButton::*;
        for (button, byte, bit) in [
            (West, 6, 4),
            (South, 6, 5),
            (East, 6, 6),
            (North, 6, 7),
            (L1, 7, 0),
            (R1, 7, 1),
            (Select, 7, 4),
            (Start, 7, 5),
            (L3, 7, 6),
            (R3, 7, 7),
        ] {
            let mut want = controls(&PadState::default());
            want[byte] |= 1 << bit;
            assert_eq!(pressed(button), want, "{button:?}");
        }
        assert_eq!(pressed(Guide), controls(&PadState::default()));
    }

    #[test]
    fn the_dpad_is_a_hat_that_runs_clockwise_from_up() {
        use PadButton::*;
        for (n, held) in [
            [DpadUp].as_slice(),
            &[DpadUp, DpadRight],
            &[DpadRight],
            &[DpadRight, DpadDown],
            &[DpadDown],
            &[DpadDown, DpadLeft],
            &[DpadLeft],
            &[DpadLeft, DpadUp],
            &[DpadLeft, DpadRight],
        ]
        .into_iter()
        .enumerate()
        {
            let s = state(
                &held
                    .iter()
                    .map(|&b| PadInput::Button(b, true))
                    .collect::<Vec<_>>(),
            );
            assert_eq!(usize::from(controls(&s)[6]), n, "{held:?}");
        }
    }

    #[test]
    fn sticks_rest_at_128_and_triggers_carry_their_digital_bit() {
        use PadAxis::*;
        let c = controls(&state(&[
            PadInput::Axis(LeftX, STICK_MIN),
            PadInput::Axis(LeftY, STICK_MAX),
            PadInput::Axis(LeftTrigger, TRIGGER_MAX),
        ]));
        assert_eq!(c[..6], [0, 255, 128, 128, 255, 0]);
        assert_eq!(c[7], 1 << 2);
        let c = controls(&state(&[PadInput::Axis(RightTrigger, TRIGGER_MAX / 2)]));
        assert_eq!((c[5], c[7]), (127, 1 << 3));
        // A pull too small for the axis' 256 steps is none.
        assert_eq!(
            controls(&state(&[PadInput::Axis(RightTrigger, 100)]))[5..8],
            [0, 8, 0]
        );
    }

    #[test]
    fn the_pads_clock_wraps() {
        let at = |micros| report(&PadState::default(), &Sensors::REST, 0, micros)[28..32].to_vec();
        assert_eq!(at(1), 3u32.to_le_bytes());
        assert_eq!(at((1 << 32) + 1), 3u32.to_le_bytes());
    }

    #[test]
    fn the_sensors_are_in_the_report_beside_the_buttons() {
        let sensors = Sensors {
            gyro: [0x0102, -2, 3],
            accel: Some([-4, 0x0506, i16::MIN]),
            touch: Touch {
                fingers: [
                    Some(Contact {
                        id: 5,
                        at: [0x123, 0x456],
                    }),
                    Some(Contact {
                        id: 127,
                        at: TOUCH_MAX,
                    }),
                ],
                click: true,
            },
        };
        let r = report(
            &state(&[PadInput::Button(PadButton::South, true)]),
            &sensors,
            0,
            0,
        );
        assert_eq!(hex(&r[16..28]), "0201feff0300fcff06050080");
        assert_eq!(hex(&r[33..41]), "052361457f7f7743");
        let mut rest = report(&PadState::default(), &Sensors::REST, 0, 0);
        rest[8] |= 1 << 5;
        rest[10] = 1 << 1;
        rest[16..28].copy_from_slice(&r[16..28]);
        rest[33..41].copy_from_slice(&r[33..41]);
        assert_eq!(r, rest, "nothing else moves");
    }

    /// What the driver makes of our turn rates: raw x (1080 x 1024) / (what +540 and -540 deg/s are).
    #[test]
    fn the_calibration_gives_our_units_back_without_a_remainder() {
        let d = feature(5, &Address::made(1, 1)).expect("calibration");
        let at = |i: usize| i64::from(i16::from_le_bytes([d[i], d[i + 1]]));
        for axis in 0..3 {
            let span = at(7 + 4 * axis) - at(9 + 4 * axis);
            let speed = at(19) + at(21);
            assert_eq!((speed * 1024 % span, speed * 1024 / span), (0, 64));
            assert_eq!(at(23 + 4 * axis) - at(25 + 4 * axis), 2 * 8192);
        }
    }

    #[test]
    fn feature_reports_have_the_length_and_values_the_driver_asks_for() {
        let a = Address::made(1, 7);
        assert_eq!(a.to_string(), "02:52:01:00:00:07");
        // Calibration as the stand-in's.
        assert_eq!(
            hex(&feature(5, &a).expect("calibration")),
            "05000000000000c02140dec02140dec02140de1c021c02002000e0002000e0002000e0000000000000"
        );
        let address = feature(9, &a).expect("address");
        assert_eq!(address.len(), 20);
        assert_eq!(address[..7], [9, 7, 0, 0, 1, 0x52, 2]);
        let firmware = feature(0x20, &a).expect("firmware");
        assert_eq!((firmware.len(), firmware[0]), (64, 0x20));
        assert!(u16::from_le_bytes([firmware[44], firmware[45]]) >= 0x0215);
        assert_eq!(feature(0x22, &a), None);
    }

    #[test]
    fn only_a_report_that_sets_the_motors_gives_a_level() {
        let out = |flag0: u8, flag2: u8, left: u8, right: u8| {
            let mut r = [0u8; 63];
            r[0] = 2;
            r[1] = flag0;
            r[3] = right;
            r[4] = left;
            r[39] = flag2;
            r
        };
        let level = Some(Motors {
            strong: 200,
            weak: 30,
        });
        assert_eq!(motors(&out(0x03, 0, 200, 30)), level, "the older form");
        assert_eq!(motors(&out(0x02, 4, 200, 30)), level, "the newer form");
        assert_eq!(motors(&out(0x01, 0, 0, 0)), Some(Motors::default()));
        // The lights and the sound the driver sets by itself, zeros where the motors are.
        assert_eq!(motors(&out(0x80, 2, 0, 0)), None);
        // Cut short, another report, nothing.
        assert_eq!(motors(&out(0x01, 0, 9, 9)[..30]), None);
        assert_eq!(motors(&[0x31; 63]), None);
        assert_eq!(motors(&[]), None);
    }
}
