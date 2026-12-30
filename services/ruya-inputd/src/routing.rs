//! The routing core (06-input.md §5.1-5.2): who receives the pads, the shell as navigation keys
//! or the focused app's profile as virtual pads. Pure: every device side effect goes through
//! `Backend`, time is passed in, and what the D-Bus adapter must announce comes out as `Notice`s.
//!
//! Rules:
//! - Routes `shell`, `overlay` and `locked` produce navigation keys; `app` produces only Guide
//!   (`KEY_HOMEPAGE`, always the shell's) and feeds the virtual pads.
//! - Only a seated pad (`seats`, ADR-017, RUY-121) has a virtual pad, and its number is its seat
//!   (`ruya-input/pad<slot>`, so pad1 is player 1); an unseated pad's input reaches no app. A
//!   profile change seats the new profile in seat 1 on the pad that signed it in and empties the
//!   other seats; a leave destroys the seat's virtual pad, a move binds it to the new pad. Of two
//!   connections with one stable id (twins) only one is the seat's pad (RUY-642).
//! - A seated pad that disconnects holds its seat for `SEAT_HOLD` (RUY-627, seat 1 too): its
//!   virtual pad stays (one neutral frame, its rumble dropped) and is bound to the pad that comes
//!   back, the same stable id or the one like pad (06 §4.1), so the app sees no pad go or come.
//!   When the hold runs out the seat is freed (seat 1 keeps its profile without a pad).
//! - A virtual pad keeps its number for its owner's whole life (RUY-681): a seat without a pad
//!   leaves it quiet (`idle`), the next pad seated in that number binds it (the same player or
//!   another), and only `LeavePlayer` of that number or the owner's end destroys it. A joining
//!   player takes the free seat of their own quiet pad, else one the game has no pad for.
//! - Virtual pads (one per seated pad, phys `ruya-input/pad<n>`) exist only while the route is
//!   `app` or `overlay` over the same app instance and profile, frozen or not (a Freeze by the Hub
//!   keeps them, RUY-541), and the `app` that follows it keeps the same devices. Any other route,
//!   another instance or another profile destroys them (lock, switch, run end, an overlay that
//!   names no app): a descriptor the app opened reads `ENODEV`, so nothing reaches it afterwards
//!   (an ACL change would not close it).
//! - `PreparePads` (RUY-837) makes them before the game starts, with no route change, for a game
//!   that opens its pad once at start-up: they wait, neutral, through `shell` and `overlay` of the
//!   profile, and the first `app` or `overlay` with that app id and profile binds them to its
//!   instance. `locked`, a profile change, `app` for another app, another preparation or
//!   `PREPARE_TTL` without that route destroy them. Its answer (`PadsPrepared`) waits until each
//!   pad is ready (ACL set) or its udev fallback ran.
//! - `overlay` over the pads' instance holds them in neutral (once); no input reaches them.
//! - Entering `app` for a new owner, every seated pad's virtual pad is made at once (RUY-681), pad1
//!   (the profile's active controller) first; the others' first ACL waits until pad1's ACL is set
//!   or its udev fallback ran, so pad1 is the first pad an app can open (RUY-541); a pad that
//!   arrives while pad1 waits waits too.
//! - Entering `app`, a button or axis already held is not forwarded until it is let go (no
//!   double input from the press that closed the overlay); leaving `shell`, every navigation key
//!   but Guide is released.
//! - A virtual pad's node gets one ACL entry, for the profile's user, after every udev event on
//!   it (logind's uaccess flushes it on a `change`), and is announced (`routed`) only then.
//! - The caller that set the route leaving the bus means `locked`.
//! - `/dev/uinput` names the signed-in profile's user only, nobody without one (RUY-1063,
//!   `origin`); its ACL is set again after every udev event on it. A device another process made
//!   there (foreign: parentless, not marked as ours or root's) is never read; its node names its
//!   profile's user while that profile is signed in, nobody otherwise.
//! - A virtual pad shows what the profile that applies to its pad makes of the physical pad
//!   (`engine`, 06 §7): the console profile's global profile when its `match` fits, else the
//!   built-in default. The pad of seat n uses the seated player's own profiles (RUY-643; a guest
//!   has none: the defaults). A change to a seated player's profiles applies at once, to that
//!   player's pads only.
//! - No call reads controller profiles from storage (RUY-2480). The route that signs a profile in, a
//!   join and a call about a profile that is not read ask for it with a `ReadProfiles` notice; until
//!   `profiles_loaded` has the result that player's pads have the defaults and the family's Confirm
//!   button. The end of the read is an edit like any other.
//! - Which pads a game gets is said by the call that makes them (`pads_for`, RUY-2339) and kept with the
//!   owner for its run, also while it is set aside: Xbox 360 ones, or matched ones, where a
//!   PlayStation pad's is a DualSense and a Nintendo pad's a Switch Pro (`matched`, 06 §5.5). The
//!   kernel's driver makes its nodes later: they are found by the address the pad was made with, in
//!   udev's events. It is ready when an app can open all of its kind's nodes and the pad's own shows the
//!   sticks as they are (`Kind::shows`). One that is not ready within `MATCH_DEADLINE` is replaced by
//!   the Xbox pad. A pad of another kind that takes a seat never gets the seat's device: that is
//!   destroyed, then its own is made.
//! - The sensors of a physical pad are read only while a game can use them: its virtual pad is a
//!   matched one and ready, and the route is `app` (RUY-2332, `sync_sensors`). Any other time their
//!   nodes are closed and the virtual pad is at rest. They are no input of the player: nothing is
//!   announced for them, and no profile changes them yet (RUY-46).

use std::collections::{BTreeMap, BTreeSet};
use std::sync::Arc;
use std::time::{Duration, Instant};

use crate::accounts::Accounts;
use crate::acl;
use crate::activity::ActivityGate;
use crate::battery::Reading;
use crate::book::{Book, Ended, Loaded, ProfileStore, SaveAnswer, Summary, Whose};
use crate::caps::{self, Capability};
use crate::engine::Engine;
use crate::mapping::{Axis, Button, Confirm, KeyBoard, KeyEvent, Mapper, NavKey};
use crate::matched::{Address, Clock, Kind, Motors, NodePart};
use crate::origin::{self, Foreign, Origin, UINPUT_NODE};
use crate::owners::Owners;
use crate::pad::{
    diff, OutEvent, PadAxis, PadButton, PadChoice, PadInput, PadKind, PadState, Rumble, TestEvent,
    ALL_AXES, PAD_PHYS_PREFIX, STICK_MAX, STICK_MIN, TRIGGER_MAX,
};
use crate::place::{Level, Running};
use crate::seats::{Joined, Player, Seats, SEATS};
use crate::sensors::{Beat, Sensors};
use crate::udev::UdevEvent;
use ruya_flatpak::{installation_for, valid_session_app_id, Installation};
use ruya_ids::{user_of, valid_profile_id};

pub type PadKey = u64;
pub type VirtualId = u64;

/// When no udev event arrives for a new virtual pad (the monitor is not working), the ACL is set
/// this long after creation anyway, and the journal says so.
pub const UDEV_FALLBACK: Duration = Duration::from_secs(2);

/// A matched virtual pad that an app cannot open this long after it was made is replaced by an Xbox pad.
/// It leaves time for that pad inside the shell's second for a start, of which Library1 may have taken its part first
/// (`LaunchPads.qml` `limitMs`, `askMs`).
/// On the Dell, with udev leaving our pads alone (`59-ruya-input-own.rules`), one pad was ready after
/// 66 ms at worst while games started; for four at once udev alone took up to 85 ms (06 §5.5, RUY-2442).
pub const MATCH_DEADLINE: Duration = Duration::from_millis(400);

/// How long a seat waits for its pad when the pad disconnects (RUY-627, ADR-017 point 9).
pub const SEAT_HOLD: Duration = Duration::from_secs(60);

/// How long pads made by `PreparePads` wait for the game's route (RUY-837): longer than a slow
/// start (the shell's splash says "still starting" after 20 s), short enough that a launch that
/// failed leaves nothing for long.
pub const PREPARE_TTL: Duration = Duration::from_secs(60);

/// `RUYA_SEAT_HOLD_SECS` (the VM checks only): a whole number of seconds, at least 1, else `None`.
pub fn seat_hold_from_env(value: Option<&str>) -> Option<Duration> {
    value
        .and_then(|v| v.trim().parse::<u64>().ok())
        .filter(|&s| s > 0)
        .map(Duration::from_secs)
}

/// A button test ends this long after its pad's last input (`Input1.StartTest`).
pub const TEST_IDLE: Duration = Duration::from_secs(120);
/// A button test sends one axis at most this often: 30 times a second.
pub const TEST_AXIS_INTERVAL: Duration = Duration::from_micros(33_334);

const ENODEV: i32 = 19;

/// The id of a matched virtual pad's one effect among a virtual pad's effects (`set_motors`).
const LEVEL_EFFECT: i16 = 0;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Route {
    Shell,
    App,
    Overlay,
    Locked,
}

impl Route {
    pub fn parse(s: &str) -> Option<Route> {
        Some(match s {
            "shell" => Route::Shell,
            "app" => Route::App,
            "overlay" => Route::Overlay,
            "locked" => Route::Locked,
            _ => return None,
        })
    }

    pub fn as_str(self) -> &'static str {
        match self {
            Route::Shell => "shell",
            Route::App => "app",
            Route::Overlay => "overlay",
            Route::Locked => "locked",
        }
    }
}

/// Status strings of `Input1` (stable API, the XML header).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Status {
    Ok,
    Invalid,
    UnknownProfile,
    UnknownDevice,
    NotAllowed,
    Busy,
    /// `JoinPlayer`: every seat is taken (RUY-121).
    Full,
    /// `SaveProfile`: the profile is larger than one may be as the console stores it.
    TooLarge,
    Failed,
}

impl Status {
    pub fn as_str(self) -> &'static str {
        match self {
            Status::Ok => "ok",
            Status::Invalid => "invalid",
            Status::UnknownProfile => "unknown-profile",
            Status::UnknownDevice => "unknown-device",
            Status::NotAllowed => "not-allowed",
            Status::Busy => "busy",
            Status::Full => "full",
            Status::TooLarge => "too-large",
            Status::Failed => "failed",
        }
    }
}

/// A physical pad as the Linux side found it.
#[derive(Debug, Clone, Default)]
pub struct PadInfo {
    pub id: String,
    pub name: String,
    pub family: String,
    pub connection: String,
    /// The model whose silhouette the shell draws (`identity::model`); "" = the family's.
    pub model: String,
    /// The drawing of the pad for the Button test (`identity::layout`); "" = the family's default.
    pub layout: String,
    /// The pad takes `FF_RUMBLE`: only then does its virtual pad declare it.
    pub rumble: bool,
    /// Its capability descriptor (`caps::describe`), as found when it connected.
    pub capabilities: Vec<Capability>,
    /// Its battery, read when it connected and again since (`Router::set_battery`).
    pub battery: Reading,
    /// The stable id names the USB port, not the pad: a USB pad without a serial
    /// (`identity::port_bound`). Such a pad may take a like pad's held seat (06 §4.1, RUY-627).
    pub port_bound: bool,
}

impl PadInfo {
    /// The kind of virtual pad it gets in a game that gets `pads`.
    fn kind(&self, pads: PadChoice) -> PadKind {
        let analog = |c: &Capability| c.name == "analog_triggers" && c.driver;
        PadKind::choose(&self.family, self.capabilities.iter().any(analog), pads)
    }
}

/// One row of `ListDevices` and the device signals.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DeviceRecord {
    pub id: String,
    pub instance: String,
    pub name: String,
    pub family: String,
    pub connection: String,
    pub model: String,
    pub layout: String,
    pub battery: i32,
    pub charging: bool,
    pub slot: u32,
    pub profile: String,
    /// The profile that last played on this pad ("" when none, or its account is gone; RUY-124).
    pub owner: String,
    pub routed: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Notice {
    DeviceAdded(DeviceRecord),
    DeviceChanged(DeviceRecord),
    DeviceRemoved {
        id: String,
        instance: String,
    },
    RouteChanged {
        route: String,
        instance: String,
    },
    /// One input of a running button test (`TestInput`).
    TestInput {
        /// The bus name that started the test: the signal goes to it alone.
        caller: String,
        device_id: String,
        input: String,
        value: i32,
        source: String,
    },
    /// A button test ended (`TestEnded`): "stopped" | "idle" | "route" | "gone" | "caller".
    TestEnded {
        caller: String,
        device_id: String,
        reason: String,
    },
    /// The controller profiles of a console profile changed (`ProfilesChanged`).
    ProfilesChanged {
        profile: String,
    },
    /// The `ConfirmButton` property changed: the active profile's mode (a switch or a set).
    ConfirmButtonChanged,
    /// The last press among the pads came from another device (`ActiveInputChanged`).
    ActiveInput {
        device_id: String,
        family: String,
    },
    /// A pad press or a stick or trigger move reached the app in front (`UserActive`, RUY-588);
    /// rate-limited by `ActivityGate`, carries nothing.
    UserActive,
    /// The seats changed (`PlayersChanged`, RUY-121): the whole list, once per change.
    PlayersChanged(Vec<Player>),
    /// A pad that does not navigate now asked for something (`ForeignInput`, RUY-38): `kind` is
    /// "press", "guide" or "player-guide" (06 §11.3).
    ForeignInput {
        device_id: String,
        kind: &'static str,
    },
    /// The preparation of `PreparePads` for `app_id`, `profile` and `pads` is over (RUY-837): its pads
    /// are ready (`Ok`), one could not get its ACL (`Failed`), or it ended before (`NotAllowed`).
    /// The bus answers the waiting `PreparePads` calls with it; it is no signal.
    PadsPrepared {
        app_id: String,
        profile: String,
        pads: PadChoice,
        status: Status,
    },
    /// The controller profiles of a console profile must be read: `book::read` with
    /// `profile_store`, not under the router's lock, and its result to `profiles_loaded`. No signal.
    ReadProfiles {
        profile: String,
    },
    /// That read is over: `false` when the files could not be read. What waits for the profiles asks
    /// again otherwise (they may have been forgotten meanwhile). No signal.
    ProfilesRead {
        profile: String,
        ok: bool,
    },
    /// A journal line (without the "ruya-inputd: " prefix).
    Journal(String),
}

/// The device a virtual pad is.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Made {
    Xbox360,
    /// Like the player's controller, with the address its nodes are found by.
    Matched(Kind, Address),
}

impl Made {
    fn kind(self) -> PadKind {
        match self {
            Made::Xbox360 => PadKind::Xbox360,
            Made::Matched(kind, _) => PadKind::Matched(kind),
        }
    }
}

/// What a virtual pad is made as.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct VirtualSpec {
    pub phys: String,
    /// The physical pad has rumble. Only an Xbox pad can say it has none.
    pub rumble: bool,
    pub made: Made,
}

/// A created virtual pad: its id and the input device's sysfs name (`input23`), which the udev
/// events of its node name in their `DEVPATH`. A matched pad has none yet: the kernel's driver makes
/// its input devices later (`Backend::uhid_node`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Created {
    pub id: VirtualId,
    pub sysname: Option<String>,
}

/// One node of a pad of ours made through uhid.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct UhidNode {
    /// The pad's address as sysfs has it (`HID_UNIQ`).
    pub address: String,
    pub part: NodePart,
}

/// The device side effects. Linux: `linux.rs`; tests: a fake that records every call.
pub trait Backend {
    /// Writes key transitions on the "RuyaOS Navigation" keyboard.
    fn nav_keys(&mut self, events: &[KeyEvent]);
    fn create_virtual(&mut self, pad: PadKey, spec: &VirtualSpec) -> Result<Created, String>;
    /// `UI_DEV_DESTROY`: every descriptor on the node reads `ENODEV` from now on.
    fn destroy_virtual(&mut self, id: VirtualId);
    fn write_virtual(&mut self, id: VirtualId, events: &[OutEvent]);
    /// Sends a matched virtual pad's whole report; `micros` is its clock.
    fn write_matched(&mut self, id: VirtualId, state: &PadState, sensors: &Sensors, micros: u64);
    /// Sends a report with `state` and the sensors at rest, and says whether the pad's node shows it
    /// now: a report sent while the driver still starts is lost. Never waits.
    fn shows(&mut self, id: VirtualId, node: &str, state: &PadState) -> bool;
    /// The node of a pad of ours made through uhid that an event device's devpath is; `None` for
    /// another device, a part no app needs, or one that is gone.
    fn uhid_node(&mut self, devpath: &str) -> Option<UhidNode>;
    /// The event node of an input device (`input23` -> `/dev/input/event17`), if it exists.
    fn node_of(&mut self, sysname: &str) -> Option<String>;
    fn read_acl(&mut self, node: &str) -> Option<Vec<u8>>;
    fn write_acl(&mut self, node: &str, acl: &[u8]) -> Result<(), String>;
    /// The service made the input device `sysname` (`input23`) and it still exists: its origin
    /// marker is there (`origin`, `marks`).
    fn is_own(&mut self, sysname: &str) -> bool;
    /// `sysname` is the "RuyaOS Navigation" keyboard.
    fn is_nav(&mut self, sysname: &str) -> bool;
    /// Destroys the navigation keyboard (its marker first) and makes it again; the new sysname.
    fn renew_nav(&mut self) -> Result<String, String>;
    /// Uploads a rumble effect to the physical pad (`physical_id` -1: a new one); its id there.
    fn ff_upload(&mut self, pad: PadKey, physical_id: i16, rumble: &Rumble) -> Result<i16, i32>;
    fn ff_play(&mut self, pad: PadKey, physical_id: i16, value: i32);
    fn ff_erase(&mut self, pad: PadKey, physical_id: i16);
    /// Reads the sensors of the physical pad from now on: `Router::sensors_at` gets their frames with
    /// this `run`. Never waits.
    fn start_sensors(&mut self, pad: PadKey, run: u64);
    /// Ends it; the nodes are closed, and a frame that is on its way may still come.
    fn stop_sensors(&mut self, pad: PadKey);
}

/// No devices at all: `--session` development, where the bus contract is what is tried out.
pub struct NullBackend;

impl Backend for NullBackend {
    fn nav_keys(&mut self, _: &[KeyEvent]) {}
    fn create_virtual(&mut self, _: PadKey, _: &VirtualSpec) -> Result<Created, String> {
        Err("no uinput in --session".into())
    }
    fn destroy_virtual(&mut self, _: VirtualId) {}
    fn write_virtual(&mut self, _: VirtualId, _: &[OutEvent]) {}
    fn write_matched(&mut self, _: VirtualId, _: &PadState, _: &Sensors, _: u64) {}
    fn shows(&mut self, _: VirtualId, _: &str, _: &PadState) -> bool {
        false
    }
    fn uhid_node(&mut self, _: &str) -> Option<UhidNode> {
        None
    }
    fn node_of(&mut self, _: &str) -> Option<String> {
        None
    }
    fn read_acl(&mut self, _: &str) -> Option<Vec<u8>> {
        None
    }
    fn write_acl(&mut self, _: &str, _: &[u8]) -> Result<(), String> {
        Err("no devices in --session".into())
    }
    fn is_own(&mut self, _: &str) -> bool {
        false
    }
    fn is_nav(&mut self, _: &str) -> bool {
        false
    }
    fn renew_nav(&mut self) -> Result<String, String> {
        Err("no uinput in --session".into())
    }
    fn ff_upload(&mut self, _: PadKey, _: i16, _: &Rumble) -> Result<i16, i32> {
        Err(ENODEV)
    }
    fn ff_play(&mut self, _: PadKey, _: i16, _: i32) {}
    fn ff_erase(&mut self, _: PadKey, _: i16) {}
    fn start_sensors(&mut self, _: PadKey, _: u64) {}
    fn stop_sensors(&mut self, _: PadKey) {}
}

/// The app instance and profile the virtual pads are made for.
#[derive(Debug, Clone, PartialEq, Eq)]
struct Owner {
    instance: String,
    profile: String,
    uid: u32,
    /// The app is a first-party UI app (`is_kit_app`, RUY-1789): its virtual pads run `default`,
    /// never a profile's remap. Made with the owner, so a set-aside owner (RUY-840) keeps its own.
    kit_ui: bool,
    /// Which pads the app gets, for its whole run (`pads_for`).
    pads: PadChoice,
    /// What the app runs: whose controls its pads have besides those of all games (06 §7.1).
    runs: Running,
    /// What it runs is a removed game whose controls were forgotten: its pads keep their engines
    /// until it ends or runs something else (RUY-2455).
    keeps_engines: bool,
}

/// An app of the image's own installation (every `org.ruyaos.*` id, ADR-048 A15.6): a kit UI app,
/// whose navigation a controller profile must never remap (06 §5, RUY-1789). The one rule that
/// decides it is `ruya_flatpak::installation_for`; `org.ruyaos` and `org.ruyaosx.*` are not.
fn is_kit_app(app_id: &str) -> bool {
    installation_for(app_id) == Installation::Image
}

/// The pads of the app `app_id` when its caller says `word`: `None` for a word the contract does not
/// have. A kit UI app always gets Xbox pads (RUY-2339): the kit finds its pads by their phys, which
/// the nodes of a DualSense do not have.
pub fn pads_for(app_id: &str, word: &str) -> Option<PadChoice> {
    PadChoice::parse(word).map(|pads| match is_kit_app(app_id) {
        true => PadChoice::Xbox,
        false => pads,
    })
}

/// An event node of a virtual pad.
#[derive(Debug)]
struct PadNode {
    part: NodePart,
    /// Its input device (`input23`).
    sysname: String,
    /// `/dev/input/event17`, once udev said so (or the fallback looked).
    node: Option<String>,
}

#[derive(Debug)]
struct Virtual {
    id: VirtualId,
    made: Made,
    /// The kind its physical pad asked for; `made` is the Xbox pad where a matched one failed. A pad
    /// that asks for another kind does not get this device.
    wanted: PadKind,
    /// Its nodes as far as they are known: an Xbox pad's one from the start.
    nodes: Vec<PadNode>,
    phys: String,
    n: u32,
    /// The profile seated on the pad when it was made: a seat taken by another profile is a new
    /// virtual pad (the player left, another joined).
    player: String,
    created: Instant,
    ready: bool,
    fallback_tried: bool,
    /// Its first ACL waits for pad1 (RUY-541, RUY-681): the reason it was due for.
    acl_due: Option<String>,
    /// Why this matched pad will never be ready: replaced at the next tick.
    trouble: Option<String>,
    /// What the virtual pad shows now.
    sent: PadState,
    /// What its sensors show (a matched pad's).
    sensors: Sensors,
    clock: Clock,
    /// Held when the route entered `app`: not forwarded until let go.
    masked_buttons: Vec<PadButton>,
    masked_axes: Vec<PadAxis>,
    /// The first input forwarded since the route entered `app` was journalled (`mask_held`
    /// starts a route entry, so a new route and a Thaw reset it together with the mask).
    first_input_logged: bool,
    /// The app's effect id -> the physical pad's.
    ff: BTreeMap<i16, i16>,
    /// The app's effects as it uploaded them: uploaded again to the pad it is bound to (RUY-627).
    effects: BTreeMap<i16, Rumble>,
    playing: BTreeSet<i16>,
    /// The profile that applies to this pad, compiled.
    engine: Engine,
    /// The physical pad has no left stick: its D-pad also moves the virtual left stick
    /// (RUY-832), so a game that steers with the stick can be played with it.
    mirror_dpad: bool,
}

/// Pads made before the game starts (`PreparePads`, RUY-837): the owner's instance is "" until
/// the first `SetRoute` "app" or "overlay" with this app id and the owner's profile binds them.
#[derive(Debug)]
struct Prepared {
    app_id: String,
    until: Instant,
    /// `PadsPrepared` was announced for this preparation.
    answered: bool,
}

/// A held game's virtual pads, set aside while a preparation for another game runs (RUY-840): the
/// same devices come back if the new game never takes the pads.
#[derive(Debug)]
struct Stash {
    owner: Owner,
    pads: BTreeMap<PadKey, Virtual>,
    idle: BTreeMap<u32, Virtual>,
}

/// What a held seat keeps of its gone pad (RUY-627): the virtual pad the app still has (`None`
/// when the route had none, or it was destroyed meanwhile) and what the like-pad rule needs.
#[derive(Debug)]
struct Parked {
    /// The key the gone pad had.
    key: PadKey,
    port_bound: bool,
    virt: Option<Virtual>,
}

/// The part of a serial-less USB pad's stable id that a like pad shares (`usb-<vid>-<pid>`).
fn like_key(id: &str) -> Option<&str> {
    id.rsplit_once('-')
        .map(|(prefix, _)| prefix)
        .filter(|p| p.starts_with("usb-"))
}

/// One axis of a button test: when it was last sent, and the newest value not sent yet.
#[derive(Debug)]
struct AxisSend {
    sent: Instant,
    pending: Option<(i32, String)>,
}

/// A running button test of one pad.
#[derive(Debug)]
struct ButtonTest {
    /// The bus name that started it: the test ends when it leaves the bus.
    caller: String,
    last_input: Instant,
    axes: BTreeMap<String, AxisSend>,
    /// The caller asked for the left stick's navigation keys to be held back while it runs.
    hold_left_stick: bool,
}

#[derive(Debug)]
struct Pad {
    info: PadInfo,
    instance: String,
    mapper: Mapper,
    state: PadState,
    virt: Option<Virtual>,
    /// Left-stick axes that do not navigate until they are back near neutral: a test that held
    /// the stick's keys ended while it was pushed.
    nav_masked: Vec<PadAxis>,
    /// The pad navigates the shell now (`Router::navigates`, 06 §11.3; RUY-38). Its mapper's keys
    /// are counted in the `KeyBoard` exactly while this is true.
    navigates: bool,
    /// When its last `ForeignInput` "press" was sent (at most one per `FOREIGN_PRESS_GAP`).
    foreign_press: Option<Instant>,
    /// Its sensors are read, in this run (`Router::sync_sensors`).
    sensing: Option<u64>,
}

impl Pad {
    /// Whether `input` is a left-stick value that must not reach the mapper: `hold` is a test
    /// of this pad holding the stick, or the axis still waits for neutral after one.
    fn stick_held_back(&mut self, input: PadInput, hold: bool) -> bool {
        let PadInput::Axis(axis @ (PadAxis::LeftX | PadAxis::LeftY), value) = input else {
            return false;
        };
        if hold {
            return true;
        }
        if self.nav_masked.contains(&axis) {
            if !axis_held(axis, value) {
                self.nav_masked.retain(|&a| a != axis);
            }
            return true;
        }
        false
    }
}

/// An axis this far from neutral when the route enters `app` counts as held.
fn axis_held(axis: PadAxis, value: i32) -> bool {
    let full = match axis {
        PadAxis::LeftTrigger | PadAxis::RightTrigger => TRIGGER_MAX,
        _ => STICK_MAX,
    };
    value.abs() >= full / 4
}

/// One input of a pad of `family` as navigation keys. This is the seam of the family: the
/// confirm setting reaches the shell's keys here and nowhere else (the virtual pads never see it),
/// and `family` is `PadInfo::family` (identity.rs), the same value `ActiveInputChanged` reports.
fn mapper_events(
    mapper: &mut Mapper,
    input: PadInput,
    family: &str,
    mode: Confirm,
) -> Vec<KeyEvent> {
    let button = |b| -> Option<Button> {
        Some(match b {
            PadButton::South => Button::South,
            PadButton::East => Button::East,
            PadButton::Start => Button::Start,
            PadButton::Guide => Button::Mode,
            PadButton::L1 => Button::ShoulderLeft,
            PadButton::R1 => Button::ShoulderRight,
            PadButton::DpadUp => Button::DpadUp,
            PadButton::DpadDown => Button::DpadDown,
            PadButton::DpadLeft => Button::DpadLeft,
            PadButton::DpadRight => Button::DpadRight,
            _ => return None,
        })
    };
    match input {
        PadInput::Button(b, pressed) => match button(b) {
            Some(b) => mapper.button_as(b, pressed, family, mode),
            None => Vec::new(),
        },
        PadInput::Axis(PadAxis::LeftX, v) => {
            mapper.stick(Axis::Horizontal, v, STICK_MIN, STICK_MAX)
        }
        PadInput::Axis(PadAxis::LeftY, v) => mapper.stick(Axis::Vertical, v, STICK_MIN, STICK_MAX),
        PadInput::Axis(..) => Vec::new(),
    }
}

/// Whether the pad's probe found no left stick (`ABS_X`/`ABS_Y`, `caps` "sticks"). A pad whose
/// descriptor does not say is taken to have one.
fn lacks_stick(info: &PadInfo) -> bool {
    info.capabilities
        .iter()
        .find(|c| c.name == "sticks")
        .is_some_and(|c| !c.driver)
}

impl Virtual {
    /// The nodes an app must be able to open, in the order they are opened to it; `None` while one
    /// is not known yet.
    fn node_paths(&self) -> Option<Vec<String>> {
        let parts = match self.made {
            Made::Xbox360 => &[NodePart::Pad][..],
            Made::Matched(kind, _) => kind.parts(),
        };
        parts
            .iter()
            .map(|&part| self.nodes.iter().find(|n| n.part == part)?.node.clone())
            .collect()
    }

    /// Its kind, for one that matches the player's controller.
    fn matched(&self) -> Option<Kind> {
        match self.made {
            Made::Xbox360 => None,
            Made::Matched(kind, _) => Some(kind),
        }
    }

    /// A matched pad no app can open yet.
    fn matched_settling(&self) -> bool {
        self.matched().is_some() && !self.ready
    }

    /// Makes the pad show `target`: only what differs from what it shows, nothing when nothing does.
    /// True when something was sent. The sensors stay as they are.
    fn show(&mut self, backend: &mut impl Backend, target: PadState) -> bool {
        self.show_all(backend, target, self.sensors)
    }

    /// The pad as nobody holds it: sticks centred, nothing pressed, the sensors at rest.
    fn show_rest(&mut self, backend: &mut impl Backend) {
        self.show_all(backend, PadState::default(), Sensors::REST);
    }

    fn show_all(&mut self, backend: &mut impl Backend, target: PadState, sensors: Sensors) -> bool {
        let sent = std::mem::replace(&mut self.sent, target);
        match self.made {
            Made::Xbox360 => {
                let events = diff(&sent, &self.sent);
                if !events.is_empty() {
                    backend.write_virtual(self.id, &events);
                }
                !events.is_empty()
            }
            Made::Matched(kind, _) => {
                let sensed = std::mem::replace(&mut self.sensors, sensors);
                let differs = sensed != self.sensors || !kind.same(&sent, &self.sent);
                if differs {
                    self.report(backend);
                }
                differs
            }
        }
    }

    /// Sends a matched pad's report as the pad is now.
    fn report(&self, backend: &mut impl Backend) {
        backend.write_matched(self.id, &self.sent, &self.sensors, self.clock.micros());
    }

    /// What the app may see of `state`: held-at-entry inputs and Guide masked out, then the
    /// profile's mapping (which never presses Guide either).
    fn target(&self, state: &PadState) -> PadState {
        let mut t = state.clone();
        for &b in &self.masked_buttons {
            t.apply(PadInput::Button(b, false));
        }
        for &a in &self.masked_axes {
            t.apply(PadInput::Axis(a, 0));
        }
        t.apply(PadInput::Button(PadButton::Guide, false));
        let mut out = self.engine.apply(&t);
        out.apply(PadInput::Button(PadButton::Guide, false));
        if self.mirror_dpad {
            let axis = |neg: PadButton, pos: PadButton| match (out.pressed(neg), out.pressed(pos)) {
                (true, false) => STICK_MIN,
                (false, true) => STICK_MAX,
                _ => 0,
            };
            let x = axis(PadButton::DpadLeft, PadButton::DpadRight);
            let y = axis(PadButton::DpadUp, PadButton::DpadDown);
            out.apply(PadInput::Axis(PadAxis::LeftX, x));
            out.apply(PadInput::Axis(PadAxis::LeftY, y));
        }
        out
    }

    fn mask_held(&mut self, state: &PadState) {
        self.masked_buttons = state.buttons().to_vec();
        self.masked_axes = ALL_AXES
            .into_iter()
            .filter(|&a| axis_held(a, state.axis(a)))
            .collect();
        self.first_input_logged = false;
    }

    fn unmask(&mut self, input: PadInput) {
        match input {
            PadInput::Button(b, false) => self.masked_buttons.retain(|&x| x != b),
            PadInput::Axis(a, v) if !axis_held(a, v) => self.masked_axes.retain(|&x| x != a),
            _ => {}
        }
    }
}

pub struct Router<B: Backend> {
    backend: B,
    accounts: Box<dyn Accounts>,
    route: Route,
    /// When the route last entered `app` (a new route or a Thaw), for the first-input journal line.
    app_entered: Option<Instant>,
    instance: String,
    app_id: String,
    profile: String,
    /// The bus name that set the route.
    caller: Option<String>,
    owner: Option<Owner>,
    /// The owner's pads were made by `PreparePads` and no route has bound them yet (RUY-837).
    prepared: Option<Prepared>,
    /// The held game's pads while `prepared` runs for another game (RUY-840).
    stash: Option<Stash>,
    pads: BTreeMap<PadKey, Pad>,
    board: KeyBoard,
    next_key: PadKey,
    next_instance: u64,
    notices: Vec<Notice>,
    /// Running button tests, by stable device id.
    tests: BTreeMap<String, ButtonTest>,
    /// The controller profiles of every console profile.
    book: Book,
    /// The stable id of the pad whose press was announced last (`ActiveInputChanged`).
    active_input: Option<String>,
    /// The players' seats (ADR-017, RUY-121). Seat 1's pad is the signed-in profile's active
    /// controller: the pad that gave the last input when the route first went to the profile (the
    /// sign-in), kept until the profile changes or `JoinPlayer` moves player 1 (06 5.1).
    seats: Seats,
    /// The stable id of the pad that pressed last since the profile last changed. Only such a pad can
    /// become the next profile's seat 1 pad; a keyboard sign-in leaves it `None` (ADR-017 am. 6b).
    pad_since_change: Option<String>,
    /// Pads whose record changed: one `DeviceChanged` each when the notices are taken.
    dirty: BTreeSet<PadKey>,
    /// The players as `PlayersChanged` last announced them.
    announced_players: Vec<Player>,
    /// When pad input in `app` is announced to the shell as activity (RUY-588).
    activity: ActivityGate,
    /// The owner's virtual pads whose seat has no pad now, by number (RUY-681): a hold ran out, or
    /// the seat's pad was unseated. They stay, quiet, until the seat gets a pad again (bound to it),
    /// its player leaves (`LeavePlayer`) or the owner ends (the game's run).
    idle: BTreeMap<u32, Virtual>,
    /// The held seats' leftovers, by the gone pad's stable id: an entry exactly while
    /// `seats.is_held` says so (RUY-627).
    holds: BTreeMap<String, Parked>,
    /// `SEAT_HOLD`, or what `RUYA_SEAT_HOLD_SECS` set.
    seat_hold: Duration,
    /// `SetNavigator` (RUY-38): the stable id of the only pad that navigates, and the bus name
    /// that set it (it is cleared when that name leaves the bus).
    navigator: Option<(String, String)>,
    /// The temporary guests that joined: kept, since `accounts` reads `/etc/passwd` at every question.
    guests: BTreeSet<String>,
    /// The last non-guest profile seated on each pad (RUY-124).
    owners: Owners,
    /// Who holds `/dev/uinput` and the foreign devices made through it (RUY-1063).
    foreign: Foreign,
    /// How often the navigation keyboard was made again since start (`NAV_RENEWALS` at most).
    nav_renewals: u32,
    /// How many addresses were given out (`Address::made`).
    addresses: u32,
    /// How often sensors were started to be read: the number of the last run.
    sensor_runs: u64,
}

/// The navigation keyboard is made again at most this often per start: udev that never sees its
/// marker would otherwise have it made and destroyed without end (RUY-1063 review).
pub const NAV_RENEWALS: u32 = 1;

/// An unseated pad's `ForeignInput` "press" is sent at most once per pad in this time (06 §11.3).
pub const FOREIGN_PRESS_GAP: Duration = Duration::from_secs(1);

impl<B: Backend> Router<B> {
    /// Starts in `shell` with no profile: navigation keys, no virtual pad (as before Input1). Only
    /// a seated pad ever gets a virtual pad (the seat gate, on since "Who's playing?", RUY-122).
    pub fn new(backend: B, accounts: Box<dyn Accounts>) -> Self {
        Router {
            backend,
            accounts,
            route: Route::Shell,
            app_entered: None,
            instance: String::new(),
            app_id: String::new(),
            profile: String::new(),
            caller: None,
            owner: None,
            prepared: None,
            stash: None,
            pads: BTreeMap::new(),
            board: KeyBoard::default(),
            next_key: 1,
            next_instance: 1,
            notices: Vec::new(),
            tests: BTreeMap::new(),
            book: Book::default(),
            active_input: None,
            activity: ActivityGate::default(),
            seats: Seats::default(),
            pad_since_change: None,
            dirty: BTreeSet::new(),
            announced_players: Vec::new(),
            idle: BTreeMap::new(),
            holds: BTreeMap::new(),
            seat_hold: SEAT_HOLD,
            navigator: None,
            guests: BTreeSet::new(),
            owners: Owners::in_memory(),
            foreign: Foreign::default(),
            nav_renewals: 0,
            addresses: 0,
            sensor_runs: 0,
        }
    }

    /// Shortens `SEAT_HOLD` (`RUYA_SEAT_HOLD_SECS`: the VM checks).
    pub fn set_seat_hold(&mut self, hold: Duration) {
        self.seat_hold = hold;
    }

    /// Where the controller profiles live (in memory until this is called).
    /// Shortens the 30 s between two `UserActive` (the VM checks run the shell's clock faster).
    pub fn set_activity_gap(&mut self, gap: Duration) {
        self.activity.set_gap(gap);
    }

    pub fn set_book(&mut self, book: Book) {
        self.book = book;
    }

    /// Where the pads' owners are kept (in memory until this is called).
    pub fn set_owners(&mut self, owners: Owners) {
        self.owners = owners;
        self.drain_owners();
    }

    pub fn backend(&self) -> &B {
        &self.backend
    }

    pub fn backend_mut(&mut self) -> &mut B {
        &mut self.backend
    }

    /// What to announce since the last call. A pad whose record changed is one `DeviceChanged`
    /// (with its record now), and a change of the seats is one `PlayersChanged`, at the end.
    pub fn take_notices(&mut self) -> Vec<Notice> {
        for key in std::mem::take(&mut self.dirty) {
            if let Some(pad) = self.pads.get(&key) {
                let rec = self.record(key, pad);
                self.notices.push(Notice::DeviceChanged(rec));
            }
        }
        let players = self.seats.players();
        if players != self.announced_players {
            self.announced_players = players.clone();
            self.notices.push(Notice::PlayersChanged(players));
        }
        std::mem::take(&mut self.notices)
    }

    pub fn route(&self) -> Route {
        self.route
    }

    pub fn route_instance(&self) -> &str {
        &self.instance
    }

    pub fn route_app_id(&self) -> &str {
        &self.app_id
    }

    fn journal(&mut self, line: String) {
        self.notices.push(Notice::Journal(line));
    }

    fn record(&self, key: PadKey, pad: &Pad) -> DeviceRecord {
        let (slot, profile) = self.seat_number(key).unwrap_or_default();
        DeviceRecord {
            id: pad.info.id.clone(),
            instance: pad.instance.clone(),
            name: pad.info.name.clone(),
            family: pad.info.family.clone(),
            connection: pad.info.connection.clone(),
            model: pad.info.model.clone(),
            layout: pad.info.layout.clone(),
            battery: pad.info.battery.percent,
            charging: pad.info.battery.charging,
            slot,
            profile,
            owner: self.owner_of(&pad.info.id),
            routed: pad.virt.as_ref().is_some_and(|v| v.ready),
        }
    }

    pub fn devices(&self) -> Vec<DeviceRecord> {
        self.pads.iter().map(|(&k, p)| self.record(k, p)).collect()
    }

    /// The seat (number, profile) of the connection `key`: its pad's seat, if it is the seat's
    /// connection. Of two connections with one stable id (twins, RUY-642) only one is: the one with
    /// the seat's virtual pad, else the first (the lowest key).
    fn seat_number(&self, key: PadKey) -> Option<(u32, String)> {
        let pad = self.pads.get(&key)?;
        let (n, profile) = self.seats.seat_of(&pad.info.id)?;
        let twins = || self.pads.iter().filter(|(_, p)| p.info.id == pad.info.id);
        let holder = twins()
            .find(|(_, p)| p.virt.as_ref().is_some_and(|v| v.n == n))
            .or_else(|| twins().next())
            .map(|(&k, _)| k);
        (holder == Some(key)).then(|| (n, profile.to_owned()))
    }

    /// The pad's record changed: announced once when the notices are taken.
    fn changed(&mut self, key: PadKey) {
        self.dirty.insert(key);
    }

    // ---- pads -------------------------------------------------------------------------------

    /// `add_pad_as` for a pad the backend need not know, for the tests.
    #[cfg(test)]
    pub fn add_pad(&mut self, info: PadInfo, now: Instant) -> PadKey {
        let key = self.new_key();
        self.add_pad_as(key, info, now);
        key
    }

    /// The key of the next pad. The backend must know the pad by it before `add_pad_as`, which may
    /// already use the pad: a held seat's effects are uploaded to it.
    pub fn new_key(&mut self) -> PadKey {
        let key = self.next_key;
        self.next_key += 1;
        key
    }

    pub fn add_pad_as(&mut self, key: PadKey, info: PadInfo, now: Instant) {
        let instance = format!("{}#{}", info.id, self.next_instance);
        self.next_instance += 1;
        let id = info.id.clone();
        let port_bound = info.port_bound;
        let pad = Pad {
            info,
            instance,
            mapper: Mapper::default(),
            state: PadState::default(),
            virt: None,
            nav_masked: Vec::new(),
            navigates: false,
            foreign_press: None,
            sensing: None,
        };
        self.pads.insert(key, pad);
        // A pad back within its seat's hold sits there again, on the virtual pad it had (RUY-627);
        // so does seat 1's pad after its hold ran out (ADR-017 point 9). Before the record is
        // built: it carries the slot, so the shell does not ask.
        self.take_held_seat(key, &id, port_bound);
        let rec = self.record(key, &self.pads[&key]);
        self.notices.push(Notice::DeviceAdded(rec));
        self.dirty.remove(&key);
        // Only a seated pad gets a virtual pad (RUY-121): a held seat's pad that came back without
        // one gets it now.
        self.make_missing(now);
        self.sync_navigation();
        self.sync_sensors();
    }

    /// `remove_pad_at` with the real clock, for the tests that do not care about time.
    #[cfg(test)]
    pub fn remove_pad(&mut self, key: PadKey) -> Vec<NavKey> {
        self.remove_pad_at(key, Instant::now())
    }

    /// The pad is gone: its navigation keys are released (the keys it held are returned for the
    /// journal). A seated pad's seat is held until `now` + the hold, its virtual pad kept in
    /// neutral (RUY-627); an unseated pad's virtual pad is destroyed.
    pub fn remove_pad_at(&mut self, key: PadKey, now: Instant) -> Vec<NavKey> {
        let seat = self.seat_number(key);
        let Some(mut pad) = self.pads.remove(&key) else {
            return Vec::new();
        };
        if self.active_input.as_deref() == Some(pad.info.id.as_str()) {
            let before = self.active_mode();
            self.active_input = None;
            if before != Confirm::Family {
                self.notices.push(Notice::ConfirmButtonChanged);
            }
        }
        if self.pad_since_change.as_deref() == Some(pad.info.id.as_str()) {
            self.pad_since_change = None;
        }
        if pad.sensing.is_some() {
            self.backend.stop_sensors(key);
        }
        let held = pad.mapper.held_keys();
        let keys = self.board.pad_gone(&mut pad.mapper);
        self.backend.nav_keys(&keys);
        let twin = self.pads.values().any(|p| p.info.id == pad.info.id);
        // A held game's stashed pad of this pad goes with it (RUY-840).
        if let Some(v) = self.stash.as_mut().and_then(|s| s.pads.remove(&key)) {
            self.drop_virtual(key, v);
        }
        let mut virt = pad.virt.take();
        if seat.is_some() {
            // The node is gone, and the effects the app played on it with it: nothing to erase.
            if let Some(v) = virt.as_mut() {
                v.ff.clear();
                v.playing.clear();
            }
        }
        match (seat, virt) {
            // Another connection with the same stable id is there (a twin): it is the seat's pad now.
            (Some(_), virt) if twin => {
                let spare = virt.map(|v| vec![(key, v)]).unwrap_or_default();
                self.sync_virtuals_with(now, spare);
            }
            (Some((slot, profile)), virt) => {
                let before = self.seats.clone();
                if self
                    .seats
                    .hold(&pad.info.id, now + self.seat_hold)
                    .is_some()
                {
                    let virt = virt.map(|mut v| {
                        self.neutral(&mut v);
                        v
                    });
                    self.journal(format!(
                        "player {slot} (ruya-{profile}) held for {} s: {} is gone",
                        self.seat_hold.as_secs(),
                        pad.info.id
                    ));
                    self.holds.insert(
                        pad.info.id.clone(),
                        Parked {
                            key,
                            port_bound: pad.info.port_bound,
                            virt,
                        },
                    );
                    self.seats_changed(&before);
                } else if let Some(v) = virt {
                    self.drop_virtual(key, v);
                }
            }
            (None, Some(v)) => self.drop_virtual(key, v),
            (None, None) => {}
        }
        self.end_test(&pad.info.id, "gone");
        if !twin
            && self
                .navigator
                .as_ref()
                .is_some_and(|(n, _)| *n == pad.info.id)
        {
            self.clear_navigator(&format!("{} is gone", pad.info.id));
        }
        // A pad1 that went before it was ready holds no other pad's ACL back.
        self.release_acls();
        self.sync_navigation();
        self.notices.push(Notice::DeviceRemoved {
            id: pad.info.id,
            instance: pad.instance,
        });
        held
    }

    /// `input_at` with the real clock, for the tests that do not care about time.
    #[cfg(test)]
    pub fn input(&mut self, key: PadKey, inputs: &[PadInput]) {
        self.input_at(key, inputs, Instant::now());
    }

    /// One batch of a pad's input (one evdev `SYN_REPORT`). In `app` the shell sees none of it, so
    /// it is announced as `UserActive` (at most once per 30 s); in the other routes it arrives as
    /// navigation keys, which the shell counts itself. Only a pad that navigates now gives the
    /// shell keys (06 §11.3, RUY-38); another pad's press or Guide is a `ForeignInput`.
    pub fn input_at(&mut self, key: PadKey, inputs: &[PadInput], now: Instant) {
        let app = self.route == Route::App;
        let Some(pad_id) = self.pads.get(&key).map(|p| p.info.id.clone()) else {
            return;
        };
        let signed_in = self.seats.active();
        let seat = self.seats.seat_of(&pad_id).map(|(n, _)| n);
        // The Confirm button of the pad the event came from (RUY-603).
        let mode = self.book.confirm_button(&self.profile, &pad_id);
        let Some(pad) = self.pads.get_mut(&key) else {
            return;
        };
        let family = pad.info.family.clone();
        let hold = self
            .tests
            .get(&pad.info.id)
            .is_some_and(|t| t.hold_left_stick);
        let navigates = pad.navigates;
        let mut nav = Vec::new();
        let mut pressed = false;
        let mut guide = false;
        let mut other_button = false;
        for &input in inputs {
            pad.state.apply(input);
            pressed |= matches!(input, PadInput::Button(_, true));
            guide |= input == PadInput::Button(PadButton::Guide, true);
            other_button |= matches!(input, PadInput::Button(b, true) if b != PadButton::Guide);
            let events = if pad.stick_held_back(input, hold) {
                Vec::new()
            } else {
                mapper_events(&mut pad.mapper, input, &family, mode)
            };
            if !navigates {
                // Not this pad's turn: its keys reach neither the shell nor the KeyBoard's count.
            } else if app {
                // Navigation stops while an app has the focus; Guide still reaches the shell.
                nav.extend(events.into_iter().filter(|&(k, _)| k == NavKey::Guide));
            } else {
                nav.extend(events);
            }
            if let Some(v) = pad.virt.as_mut() {
                v.unmask(input);
            }
        }
        // What a pad that does not navigate asks for (06 §11.3): seat 1's pad (a navigator is set)
        // asks for nothing; Guide of seats 2-4 is "player-guide"; an unseated pad's Guide is
        // "guide" and its other buttons "press", at most once a second.
        let foreign = match (signed_in && !navigates, seat) {
            (false, _) | (true, Some(1)) => None,
            (true, Some(_)) => guide.then_some("player-guide"),
            (true, None) if guide => Some("guide"),
            (true, None) if other_button => {
                let due = pad
                    .foreign_press
                    .is_none_or(|t| now.saturating_duration_since(t) >= FOREIGN_PRESS_GAP);
                if due {
                    pad.foreign_press = Some(now);
                }
                due.then_some("press")
            }
            (true, None) => None,
        };
        let id = pad.info.id.clone();
        let keys = self.board.route(&nav);
        self.backend.nav_keys(&keys);
        if let Some(kind) = foreign {
            self.notices.push(Notice::ForeignInput {
                device_id: id.clone(),
                kind,
            });
        }
        // Only a pad that navigates can sign the next profile in or be the active input (§11.4).
        let pressed = pressed && navigates;
        if pressed {
            self.pad_since_change = Some(id.clone());
        }
        if pressed && self.active_input.as_deref() != Some(id.as_str()) {
            let before = self.active_mode();
            self.active_input = Some(id.clone());
            self.notices.push(Notice::ActiveInput {
                device_id: id,
                family,
            });
            // ConfirmButton is the active pad's mode: another pad with another mode changes it.
            if self.active_mode() != before {
                self.notices.push(Notice::ConfirmButtonChanged);
            }
        }
        if !app {
            return;
        }
        if self.activity.note(inputs, now) {
            self.notices.push(Notice::UserActive);
        }
        let Some(pad) = self.pads.get_mut(&key) else {
            return;
        };
        if let Some(v) = pad.virt.as_mut() {
            let target = v.target(&pad.state);
            if v.show(&mut self.backend, target) {
                // The first input that reaches the game per pad and route entry: when, never what
                // (no button or axis: not a key logger).
                if !v.first_input_logged {
                    v.first_input_logged = true;
                    let ms = self
                        .app_entered
                        .map_or(0, |t| now.saturating_duration_since(t).as_millis());
                    let instance = self.owner.as_ref().map_or("", |o| o.instance.as_str());
                    let line = format!(
                        "first input forwarded to pad{} (instance {instance}, {ms} ms after the route)",
                        v.n
                    );
                    self.notices.push(Notice::Journal(line));
                }
            }
        }
    }

    // ---- virtual pads -----------------------------------------------------------------------

    fn create_virtual(&mut self, key: PadKey, now: Instant) {
        let Some(owner) = self.owner.clone() else {
            return;
        };
        // The number is the pad's seat: pad1 is player 1 (RUY-121). An unseated pad gets none.
        let Some((n, player)) = self.seat_number(key) else {
            return;
        };
        // The seat's number already has a device in this game (RUY-681): the pad takes it over, so
        // the game sees no new pad; unless it is another kind of controller.
        if let Some(v) = self.idle.remove(&n) {
            self.bind(key, v);
            if self.pads.get(&key).is_some_and(|p| p.virt.is_some()) {
                return;
            }
        }
        let Some(pad) = self.pads.get(&key) else {
            return;
        };
        let wanted = pad.info.kind(owner.pads);
        let pad_id = pad.info.id.clone();
        if let PadKind::Matched(kind) = wanted {
            self.addresses += 1;
            let made = Made::Matched(kind, Address::made(n, self.addresses));
            match self.make(key, &owner, (n, &player), wanted, made, now) {
                Ok(()) => return,
                Err(err) => self.journal(format!(
                    "virtual pad {PAD_PHYS_PREFIX}{n}: no {} ({err}): an Xbox pad instead",
                    kind.name()
                )),
            }
        }
        if let Err(err) = self.make(key, &owner, (n, &player), wanted, Made::Xbox360, now) {
            self.journal(format!("creating a virtual pad for {pad_id} failed: {err}"));
        }
    }

    /// Makes the device `made` for the pad `key` in the seat (number, player).
    fn make(
        &mut self,
        key: PadKey,
        owner: &Owner,
        (n, player): (u32, &str),
        wanted: PadKind,
        made: Made,
        now: Instant,
    ) -> Result<(), String> {
        let info = &self.pads.get(&key).ok_or("the pad is gone")?.info;
        let spec = VirtualSpec {
            phys: format!("{PAD_PHYS_PREFIX}{n}"),
            rumble: info.rumble,
            made,
        };
        let pad_id = info.id.clone();
        let family = info.family.clone();
        let mirror_dpad = lacks_stick(info);
        let engine = self.engine_for_seat(player, &family, &pad_id);
        let created = self.backend.create_virtual(key, &spec)?;
        let node = created.sysname.map(|sysname| PadNode {
            part: NodePart::Pad,
            sysname,
            node: None,
        });
        let mut v = Virtual {
            id: created.id,
            made,
            wanted,
            nodes: node.into_iter().collect(),
            phys: spec.phys.clone(),
            n,
            player: player.to_owned(),
            created: now,
            ready: false,
            fallback_tried: false,
            acl_due: None,
            trouble: None,
            sent: PadState::default(),
            sensors: Sensors::REST,
            clock: Clock::default(),
            masked_buttons: Vec::new(),
            masked_axes: Vec::new(),
            first_input_logged: false,
            ff: BTreeMap::new(),
            effects: BTreeMap::new(),
            playing: BTreeSet::new(),
            engine,
            mirror_dpad,
        };
        if let Some(pad) = self.pads.get_mut(&key) {
            v.mask_held(&pad.state);
            pad.virt = Some(v);
        }
        let kind = match made {
            Made::Xbox360 => String::new(),
            Made::Matched(kind, address) => format!(" as a {}, {address}", kind.name()),
        };
        self.journal(format!(
            "virtual pad {} created for ruya-{} ({pad_id}){kind}",
            spec.phys, owner.profile
        ));
        Ok(())
    }

    /// The matched pad of `key` cannot be opened by an app and will not be: the Xbox pad takes its
    /// place (RUY-2302), once it is gone.
    fn give_up_matched(&mut self, key: PadKey, now: Instant) {
        let Some(owner) = self.owner.clone() else {
            return;
        };
        let Some(v) = self.pads.get_mut(&key).and_then(|p| p.virt.take()) else {
            return;
        };
        let (parts, name) = v.matched().map_or((&[][..], ""), |k| (k.parts(), k.name()));
        let why = v.trouble.clone().unwrap_or_else(|| {
            let ms = now.saturating_duration_since(v.created).as_millis();
            let missing: Vec<&str> = parts
                .iter()
                .filter(|&&part| v.nodes.iter().all(|n| n.part != part))
                .map(|part| part.name())
                .collect();
            if missing.is_empty() {
                format!("its first report did not arrive in {ms} ms")
            } else {
                format!("no {} node from udev in {ms} ms", missing.join(", "))
            }
        });
        self.journal(format!(
            "virtual pad {}: no {name} ({why}): an Xbox pad instead",
            v.phys
        ));
        let (n, player, wanted) = (v.n, v.player.clone(), v.wanted);
        self.drop_virtual(key, v);
        if let Err(err) = self.make(key, &owner, (n, &player), wanted, Made::Xbox360, now) {
            self.journal(format!("creating a virtual pad for seat {n} failed: {err}"));
        }
    }

    /// Destroys a virtual pad: its rumble effects are erased on the physical pad first.
    fn drop_virtual(&mut self, key: PadKey, v: Virtual) {
        for &physical in v.ff.values() {
            self.backend.ff_erase(key, physical);
        }
        self.backend.destroy_virtual(v.id);
        self.journal(format!("virtual pad {} destroyed", v.phys));
    }

    /// A preparation for another game starts while a game of this profile is held (frozen behind
    /// Home): its virtual pads are set aside, not destroyed, so a failed launch gives them back
    /// (RUY-840). Held seats' parked pads are destroyed as before.
    fn stash_owner_pads(&mut self) {
        let Some(owner) = self.owner.clone() else {
            return;
        };
        let pads: BTreeMap<PadKey, Virtual> = self
            .pads
            .iter_mut()
            .filter_map(|(&k, p)| p.virt.take().map(|v| (k, v)))
            .collect();
        self.dirty
            .extend(pads.iter().filter(|(_, v)| v.ready).map(|(&k, _)| k));
        let idle = std::mem::take(&mut self.idle);
        self.journal(format!(
            "pads of instance '{}' set aside for the next game",
            owner.instance
        ));
        // Game B runs under the same uid: it must not be able to open the older pads (RUY-840).
        let nodes = self.nodes_of(pads.values().chain(idle.values()));
        self.set_stash_acls(&nodes, &acl::closed());
        self.stash = Some(Stash { owner, pads, idle });
    }

    /// The nodes of these virtual pads, as far as they are there.
    fn nodes_of<'a>(&mut self, pads: impl Iterator<Item = &'a Virtual>) -> Vec<String> {
        pads.flat_map(|v| &v.nodes)
            .filter_map(|n| n.node.clone().or_else(|| self.backend.node_of(&n.sysname)))
            .collect()
    }

    /// Writes `acl` on the nodes of the stashed virtual pads.
    fn set_stash_acls(&mut self, nodes: &[String], acl: &[u8]) {
        for node in nodes {
            if let Err(err) = self.backend.write_acl(node, acl) {
                self.journal(format!("setting the ACL of {node} failed: {err}"));
            }
        }
    }

    /// Ends the stash: its pads are destroyed.
    fn drop_stash(&mut self) {
        if let Some(st) = self.stash.take() {
            for (key, v) in st.pads {
                self.drop_virtual(key, v);
            }
            for (_, v) in st.idle {
                self.drop_virtual(0, v);
            }
        }
    }

    /// A preparation ends without a game taking the pads: the held game gets its pads back if it
    /// is still the one held behind Home (`overlay` with its instance), else they go (it exited).
    fn end_stash(&mut self, why: &str) {
        let held = self.stash.as_ref().is_some_and(|s| {
            self.route == Route::Overlay
                && self.instance == s.owner.instance
                && self.profile == s.owner.profile
        });
        if held {
            self.restore_stash(why);
        } else {
            self.destroy_all();
        }
    }

    /// The new game did not take the pads: its prepared pads go and the held game's come back,
    /// the same virtual devices (RUY-840). A pad that is gone or whose seat changed meanwhile
    /// loses its stashed pad; the route's `make_missing` makes a new one.
    fn restore_stash(&mut self, why: &str) {
        let Some(st) = self.stash.take() else {
            return;
        };
        self.destroy_all();
        let mut back = Vec::new();
        let nodes = self.nodes_of(st.pads.values().chain(st.idle.values()));
        self.set_stash_acls(&nodes, &acl::only_user(st.owner.uid));
        for (key, v) in st.pads {
            let fits = self.pads.get(&key).is_some_and(|p| p.virt.is_none())
                && self
                    .seat_number(key)
                    .is_some_and(|(n, p)| (v.n, v.player.as_str()) == (n, p.as_str()));
            if fits {
                back.push((key, v));
            } else {
                self.drop_virtual(key, v);
            }
        }
        for (key, v) in back {
            if v.ready {
                self.changed(key);
            }
            if let Some(p) = self.pads.get_mut(&key) {
                p.virt = Some(v);
            }
        }
        self.idle = st.idle;
        self.journal(format!(
            "pads of instance '{}' are the game's again: {why}",
            st.owner.instance
        ));
        self.owner = Some(st.owner);
        // The players' profiles may have been read, or changed, while the pads were aside.
        for key in self.pads.keys().copied().collect::<Vec<_>>() {
            self.renew_engine(key);
        }
    }

    /// The owner runs `runs` from now on: the pads' engines are made again, the devices stay. False
    /// when it ran just that.
    fn now_runs(&mut self, runs: Running) -> bool {
        let Some(owner) = self.owner.as_mut().filter(|o| o.runs != runs) else {
            return false;
        };
        owner.runs = runs;
        owner.keeps_engines = false;
        for key in self.pads.keys().copied().collect::<Vec<_>>() {
            self.renew_engine(key);
        }
        true
    }

    /// The engine of the pad's virtual pad, made again from the profiles of the player it is for;
    /// what the pad shows stays until its next `show`. False without a virtual pad, and for an
    /// owner that keeps its engines.
    fn renew_engine(&mut self, key: PadKey) -> bool {
        if self.owner.as_ref().is_some_and(|o| o.keeps_engines) {
            return false;
        }
        let Some((pad, v)) = self
            .pads
            .get(&key)
            .and_then(|p| p.virt.as_ref().map(|v| (p, v)))
        else {
            return false;
        };
        let engine = self.engine_for_seat(&v.player, &pad.info.family, &pad.info.id);
        if let Some(v) = self.pads.get_mut(&key).and_then(|p| p.virt.as_mut()) {
            v.engine = engine;
        }
        true
    }

    fn destroy_all(&mut self) {
        // A held seat keeps its hold, but not its virtual pad (RUY-627).
        let parked: Vec<(PadKey, Virtual)> = self
            .holds
            .values_mut()
            .filter_map(|p| p.virt.take().map(|v| (p.key, v)))
            .collect();
        for (key, v) in parked {
            self.drop_virtual(key, v);
        }
        let keys: Vec<PadKey> = self.pads.keys().copied().collect();
        for key in keys {
            let taken = self.pads.get_mut(&key).and_then(|p| p.virt.take());
            if let Some(v) = taken {
                let was_ready = v.ready;
                self.drop_virtual(key, v);
                if was_ready {
                    self.changed(key);
                }
            }
        }
        // The quiet pads of the game go with it (RUY-681).
        for (_, v) in std::mem::take(&mut self.idle) {
            self.drop_virtual(0, v);
        }
        // So do the pads a preparation set aside (RUY-840).
        self.drop_stash();
        // A preparation still waited on ends unready (RUY-837).
        if let (Some(p), Some(o)) = (self.prepared.take(), self.owner.as_ref()) {
            if !p.answered {
                self.notices.push(Notice::PadsPrepared {
                    app_id: p.app_id,
                    profile: o.profile.clone(),
                    pads: o.pads,
                    status: Status::NotAllowed,
                });
            }
        }
        self.owner = None;
    }

    /// Pad1 exists and an app cannot open it yet: its ACL is not set and its udev fallback has not
    /// run. The other pads' first ACL waits meanwhile, so a game that opens the first pad it is
    /// offered (SDL hot-plug, one pad) gets pad1 and not one whose ACL happened to be set first
    /// (RUY-541).
    fn pad1_settling(&self) -> bool {
        self.pads.values().any(|p| {
            p.virt
                .as_ref()
                .is_some_and(|v| v.n == 1 && !v.ready && !v.fallback_tried)
        })
    }

    /// Makes the virtual pad of every seated pad that has none, at once, by seat: player 1's pad
    /// (the profile's active controller) first, so it is pad1 (RUY-540, RUY-121, RUY-681). Only
    /// under `app` with an owner, or for a preparation (`PreparePads`, RUY-837); the ACLs of the
    /// others wait for pad1 (`open_pad`).
    fn make_missing(&mut self, now: Instant) {
        if (self.route != Route::App && self.prepared.is_none()) || self.owner.is_none() {
            return;
        }
        let missing: Vec<PadKey> = self
            .pads
            .iter()
            .filter(|(_, p)| p.virt.is_none())
            .map(|(&k, _)| k)
            .collect();
        let mut keys: Vec<(u32, PadKey)> = missing
            .into_iter()
            .filter_map(|k| self.seat_number(k).map(|(n, _)| (n, k)))
            .collect();
        keys.sort_unstable();
        for (_, key) in keys {
            if self.pads.get(&key).is_some_and(|p| p.virt.is_none()) {
                self.create_virtual(key, now);
            }
        }
        self.release_acls();
    }

    /// Sets the ACLs that waited for pad1 (in seat order), once pad1 does not hold them back: its
    /// ACL is set, its udev fallback ran, or there is no pad1 that waits.
    fn release_acls(&mut self) {
        if self.pad1_settling() {
            return;
        }
        let mut due: Vec<(u32, PadKey, String)> = self
            .pads
            .iter_mut()
            .filter_map(|(&k, p)| {
                let v = p.virt.as_mut()?;
                Some((v.n, k, v.acl_due.take()?))
            })
            .collect();
        due.sort_unstable();
        for (_, key, why) in due {
            self.open_pad(key, &why);
        }
    }

    /// After a change of the seats: a pad that lost its seat, or whose seat is another number or
    /// player now, loses its virtual pad; a pad that has a seat now takes that seat number's
    /// virtual pad if the game has one (a move, a held seat moved: RUY-627; a seat whose pad went
    /// or a new player in it: RUY-681), so the app keeps the device; the rest stay quiet (`idle`)
    /// while the owner lasts, else they are destroyed. Under `app` every seated pad still without
    /// one gets it. Under `overlay` they wait for the next `app`.
    fn sync_virtuals(&mut self, now: Instant) {
        self.sync_virtuals_with(now, Vec::new());
    }

    /// `sync_virtuals` with virtual pads that have lost their pad already (`spare`, each with the
    /// key of the pad it had, its rumble effects there dropped).
    fn sync_virtuals_with(&mut self, now: Instant, mut spare: Vec<(PadKey, Virtual)>) {
        // Holds that ended without their pad (a move, a leave, the deadline): spare too.
        let ended: Vec<String> = self
            .holds
            .keys()
            .filter(|d| !self.seats.is_held(d))
            .cloned()
            .collect();
        for device in ended {
            if let Some(Parked {
                key, virt: Some(v), ..
            }) = self.holds.remove(&device)
            {
                spare.push((key, v));
            }
        }
        let keys: Vec<PadKey> = self.pads.keys().copied().collect();
        let seats: BTreeMap<PadKey, Option<(u32, String)>> =
            keys.iter().map(|&k| (k, self.seat_number(k))).collect();
        for &key in &keys {
            let seat = &seats[&key];
            let Some(pad) = self.pads.get_mut(&key) else {
                continue;
            };
            // Stale: another seat or player, or unseated. Nobody else is renumbered.
            let stale = pad.virt.as_ref().is_some_and(|v| match seat {
                Some((n, p)) => (v.n, v.player.as_str()) != (*n, p.as_str()),
                None => true,
            });
            if !stale {
                continue;
            }
            if let Some(mut v) = pad.virt.take() {
                // The pad stays: its effects are erased on it, and go with the virtual pad.
                for physical in std::mem::take(&mut v.ff).into_values() {
                    self.backend.ff_erase(key, physical);
                }
                v.playing.clear();
                if v.ready {
                    self.changed(key);
                }
                spare.push((key, v));
            }
        }
        // A pad that has a seat and no virtual pad takes the one of the seat's number (RUY-681: also
        // when another player sits there now; the engine is compiled for that player).
        for &key in &keys {
            let Some((n, _)) = &seats[&key] else {
                continue;
            };
            if self.pads.get(&key).is_none_or(|p| p.virt.is_some()) {
                continue;
            }
            if let Some(i) = spare.iter().position(|(_, v)| v.n == *n) {
                let (_, v) = spare.remove(i);
                self.bind(key, v);
            } else if let Some(v) = self.idle.remove(n) {
                self.bind(key, v);
            }
        }
        // The rest go quiet for the game's life (RUY-681: a game may not survive a pad that goes and
        // comes back), or are destroyed when there is no game.
        for (key, v) in spare {
            self.park(key, v);
        }
        self.make_missing(now);
        self.sync_sensors();
    }

    /// A virtual pad whose seat has no pad now: kept quiet (one neutral frame, no rumble) under
    /// the owner it was made for, by its number, so the game keeps the device (RUY-681); with no
    /// owner it is destroyed.
    fn park(&mut self, key: PadKey, mut v: Virtual) {
        if self.owner.is_none() {
            self.drop_virtual(key, v);
            return;
        }
        for physical in std::mem::take(&mut v.ff).into_values() {
            self.backend.ff_erase(key, physical);
        }
        v.playing.clear();
        self.neutral(&mut v);
        self.journal(format!(
            "virtual pad {} stays quiet: its seat has no pad",
            v.phys
        ));
        if let Some(old) = self.idle.insert(v.n, v) {
            self.drop_virtual(0, old);
        }
    }

    /// Binds the virtual pad `v` to the pad `key` (RUY-627: the pad back within its hold, a like
    /// pad, a move, a twin): the same device and node, so the app sees no pad go or come. What the
    /// pad holds now waits for its release (`mask_held`), the profile is compiled for this pad,
    /// and the app's rumble effects are uploaded to it again. A pad of another kind than the one the
    /// device was made for does not get it: the device goes, and `make_missing` makes its own.
    fn bind(&mut self, key: PadKey, mut v: Virtual) {
        let (Some(pad), Some(owner)) = (self.pads.get(&key), self.owner.clone()) else {
            self.drop_virtual(key, v);
            return;
        };
        if v.wanted != pad.info.kind(owner.pads) {
            let line = format!(
                "virtual pad {}: {} is another kind of controller",
                v.phys, pad.info.id
            );
            self.journal(line);
            self.drop_virtual(key, v);
            return;
        }
        let pad_id = pad.info.id.clone();
        let family = pad.info.family.clone();
        let held = pad.state.clone();
        v.mirror_dpad = lacks_stick(&pad.info);
        // The seat's player, else the route owner (RUY-643); the seat's player owns it now.
        let who = self.seat_number(key).map_or(owner.profile, |(_, p)| p);
        if !(owner.keeps_engines && v.player == who) {
            v.engine = self.engine_for_seat(&who, &family, &pad_id);
        }
        v.player = who;
        v.mask_held(&held);
        v.ff.clear();
        v.playing.clear();
        let effects: Vec<(i16, Rumble)> = v.effects.iter().map(|(&e, &r)| (e, r)).collect();
        for (effect, rumble) in effects {
            match self.backend.ff_upload(key, -1, &rumble) {
                Ok(physical) => {
                    v.ff.insert(effect, physical);
                }
                Err(errno) => self.journal(format!(
                    "rumble effect {effect} of {} not uploaded to {pad_id}: errno {errno}",
                    v.phys
                )),
            }
        }
        // Whatever the pad it had left pressed goes up (the new pad's own presses are masked).
        let target = v.target(&held);
        v.show_all(&mut self.backend, target, Sensors::REST);
        v.clock.another_pad();
        self.journal(format!("virtual pad {} bound to {pad_id}", v.phys));
        let ready = v.ready;
        if let Some(pad) = self.pads.get_mut(&key) {
            pad.virt = Some(v);
        }
        if ready {
            self.changed(key);
            // A udev event on a node while it was parked was not answered: its one-entry ACL is
            // asserted again (a pad not ready yet still waits for its udev event or fallback).
            self.reassert(key, None, "rebind");
        }
    }

    /// One neutral frame on a virtual pad whose pad is gone.
    fn neutral(&mut self, v: &mut Virtual) {
        v.show_rest(&mut self.backend);
    }

    /// A pad that connects takes a held seat back (RUY-627): its own (the same stable id; also seat
    /// 1's remembered pad after its hold ran out, ADR-017 point 9) or, for a serial-less USB pad,
    /// the held seat of the one like pad (a serial-less USB pad with the same `vid:pid`, 06 §4.1;
    /// with two or more such seats it takes none). The virtual pad the seat kept, if any, is bound
    /// to it; after a hold ran out `make_missing` binds the seat number's quiet one (RUY-681).
    fn take_held_seat(&mut self, key: PadKey, id: &str, port_bound: bool) {
        let before = self.seats.clone();
        let old = if self.seats.resume(id).is_some() {
            id.to_owned()
        } else if self.holds.is_empty() {
            return;
        } else if let Some(like) = like_key(id).filter(|_| port_bound) {
            let candidates: Vec<String> = self
                .holds
                .iter()
                .filter(|(d, p)| p.port_bound && like_key(d) == Some(like))
                .map(|(d, _)| d.clone())
                .collect();
            match candidates.as_slice() {
                [old] if self.seats.take_over(old, id).is_some() => old.clone(),
                [] | [_] => return,
                many => {
                    self.journal(format!(
                        "{id} is like the pads of {} held seats: it takes none",
                        many.len()
                    ));
                    return;
                }
            }
        } else {
            return;
        };
        if let Some((slot, profile)) = self.seats.seat_of(id).map(|(n, p)| (n, p.to_owned())) {
            let like = if old == id {
                String::new()
            } else {
                format!(", a like pad of {old}")
            };
            self.journal(format!(
                "player {slot} (ruya-{profile}) is back on {id}{like}"
            ));
        }
        self.seats_changed(&before);
        if let Some(Parked { virt: Some(v), .. }) = self.holds.remove(&old) {
            self.bind(key, v);
        }
    }

    /// The holds that ran out at `now` (RUY-627): seats 2-4 are freed, seat 1 keeps its profile
    /// without a pad, and their virtual pads stay quiet for the game's life (RUY-681).
    fn expire_holds(&mut self, now: Instant) {
        if self.holds.is_empty() {
            return;
        }
        let before = self.seats.clone();
        let due = self.seats.expire(now);
        if due.is_empty() {
            return;
        }
        for (slot, device) in due {
            self.journal(format!(
                "player {slot}'s hold ran out: {device} did not come back"
            ));
        }
        self.seats_changed(&before);
        self.sync_virtuals(now);
    }

    /// A profile change: every hold ends with the seats, and the held virtual pads are destroyed.
    fn drop_holds(&mut self) {
        for (_, parked) in std::mem::take(&mut self.holds) {
            if let Some(v) = parked.virt {
                self.drop_virtual(parked.key, v);
            }
        }
    }

    /// The journal lines and the device records of a change of the seats from `before`.
    fn seats_changed(&mut self, before: &Seats) {
        let old = before.players();
        let new = self.seats.players();
        for slot in 1..=SEATS {
            let was = old.iter().find(|p| p.slot == slot);
            let now = new.iter().find(|p| p.slot == slot);
            match (was, now) {
                // A hold that starts or ends is not a new player (its own lines say so).
                (_, Some(p))
                    if was.map(|w| (&w.profile, &w.device_id))
                        != Some((&p.profile, &p.device_id)) =>
                {
                    let on = if p.device_id.is_empty() {
                        "no pad".to_owned()
                    } else {
                        p.device_id.clone()
                    };
                    self.journal(format!("player {slot} is ruya-{} on {on}", p.profile));
                }
                (Some(_), None) => self.journal(format!("player {slot} left")),
                _ => {}
            }
        }
        let moved: Vec<PadKey> = self
            .pads
            .iter()
            .filter(|(_, p)| before.seat_of(&p.info.id) != self.seats.seat_of(&p.info.id))
            .map(|(&k, _)| k)
            .collect();
        self.dirty.extend(moved);
    }

    /// Nobody holds a pad, rumble stopped: the overlay is in front.
    fn neutral_all(&mut self) {
        for (&key, pad) in self.pads.iter_mut() {
            let Some(v) = pad.virt.as_mut() else {
                continue;
            };
            v.show_rest(&mut self.backend);
            for effect in std::mem::take(&mut v.playing) {
                if let Some(&physical) = v.ff.get(&effect) {
                    self.backend.ff_play(key, physical, 0);
                }
            }
        }
    }

    /// Opens a virtual pad that is not ready to the app: the one-entry ACL on each of its nodes, once
    /// all are known (and, for a matched pad, the driver takes its reports), and it is ready.
    fn open_pad(&mut self, key: PadKey, why: &str) {
        let Some(owner) = self.owner.clone() else {
            return;
        };
        let pad1_settling = self.pad1_settling();
        let Some(v) = self.pads.get_mut(&key).and_then(|p| p.virt.as_mut()) else {
            return;
        };
        let Some(nodes) = v.node_paths().filter(|_| v.trouble.is_none()) else {
            return;
        };
        // The first ACL of pad2-4 waits while pad1 cannot be opened yet (RUY-541, RUY-681).
        if v.n != 1 && pad1_settling {
            v.acl_due = Some(why.to_owned());
            return;
        }
        // The pad's own node is the last one.
        let Some(node) = nodes.last() else {
            return;
        };
        let matched = v.matched_settling();
        if matched && !self.backend.shows(v.id, node, &v.sent) {
            return; // the next tick looks again
        }
        let phys = v.phys.clone();
        for node in &nodes {
            if let Err(err) = self.ensure_acl(node, &acl::only_user(owner.uid)) {
                self.journal(format!("setting the ACL of {phys} ({node}) failed: {err}"));
                if let Some(v) = self.pads.get_mut(&key).and_then(|p| p.virt.as_mut()) {
                    v.trouble = matched.then(|| format!("the ACL of {node}: {err}"));
                }
                return;
            }
        }
        if let Some(v) = self.pads.get_mut(&key).and_then(|p| p.virt.as_mut()) {
            v.ready = true;
        }
        self.journal(format!(
            "virtual pad {phys} ready for ruya-{} ({node}, {why})",
            owner.profile
        ));
        self.changed(key);
        self.sync_sensors();
    }

    /// Sets the one-entry ACL again on the nodes of a pad that is ready (`only`: on the node of this
    /// input device) where it is not exactly that any more.
    fn reassert(&mut self, key: PadKey, only: Option<&str>, why: &str) {
        let Some(owner) = self.owner.clone() else {
            return;
        };
        let Some(v) = self.pads.get(&key).and_then(|p| p.virt.as_ref()) else {
            return;
        };
        let phys = v.phys.clone();
        let nodes: Vec<String> = v
            .nodes
            .iter()
            .filter(|n| only.is_none_or(|s| n.sysname == s))
            .filter_map(|n| n.node.clone())
            .collect();
        for node in nodes {
            match self.ensure_acl(&node, &acl::only_user(owner.uid)) {
                Err(err) => {
                    self.journal(format!("setting the ACL of {phys} ({node}) failed: {err}"))
                }
                Ok(true) => self.journal(format!("ACL of {phys} ({node}) re-asserted after {why}")),
                Ok(false) => {}
            }
        }
    }

    fn node_found(&mut self, key: PadKey, sysname: &str, node: &str) {
        let v = self.pads.get_mut(&key).and_then(|p| p.virt.as_mut());
        if let Some(n) = v.and_then(|v| v.nodes.iter_mut().find(|n| n.sysname == sysname)) {
            n.node = Some(node.to_owned());
        }
    }

    /// udev has processed the event node `node` of the input device `sysname` of `key`'s virtual pad.
    fn node_event(&mut self, key: PadKey, sysname: &str, node: &str, why: &str) {
        self.node_found(key, sysname, node);
        let ready = self
            .pads
            .get(&key)
            .is_some_and(|p| p.virt.as_ref().is_some_and(|v| v.ready));
        if ready {
            self.reassert(key, Some(sysname), why);
        } else {
            self.open_pad(key, why);
        }
        self.release_acls();
        self.answer_prepared();
    }

    /// udev has processed a node of a pad of ours made through uhid: it belongs to the virtual pad
    /// with that address. No such pad (it was destroyed, or root made this one to look like ours):
    /// nobody gets an entry.
    fn uhid_node_event(&mut self, found: UhidNode, sysname: &str, node: &str, why: &str) {
        let is =
            |v: &Virtual| matches!(v.made, Made::Matched(_, a) if a.to_string() == found.address);
        let live = self.live(is).map(|(key, _)| key);
        let v = match live {
            Some(_) => self.live(is).map(|(_, v)| v),
            None => self.aside(is),
        };
        let Some(v) = v else {
            return;
        };
        v.nodes.retain(|n| n.part != found.part);
        v.nodes.push(PadNode {
            part: found.part,
            sysname: sysname.to_owned(),
            node: Some(node.to_owned()),
        });
        if let Some(key) = live {
            self.node_event(key, sysname, node, why);
        }
    }

    /// Each matched pad no app can open yet: tried again, and given up when it is too late or something
    /// failed. One that only waits for pad1 is not late.
    fn settle_matched(&mut self, now: Instant) {
        let mut settling: Vec<(u32, PadKey)> = self
            .pads
            .iter()
            .filter_map(|(&k, p)| Some((p.virt.as_ref().filter(|v| v.matched_settling())?.n, k)))
            .collect();
        settling.sort_unstable();
        for (_, key) in settling {
            self.open_pad(key, "its first report arrived");
            let failed = self
                .pads
                .get(&key)
                .and_then(|p| p.virt.as_ref())
                .is_some_and(|v| {
                    let late = now.saturating_duration_since(v.created) >= MATCH_DEADLINE;
                    !v.ready && v.acl_due.is_none() && (late || v.trouble.is_some())
                });
            if failed {
                self.give_up_matched(key, now);
            }
        }
    }

    /// A matched pad is on its way: the caller ticks fast, so that `MATCH_DEADLINE` holds.
    pub fn settling(&self) -> bool {
        self.pads
            .values()
            .any(|p| p.virt.as_ref().is_some_and(Virtual::matched_settling))
    }

    /// Gives `node` the ACL `want` unless it has exactly that already: `Ok(true)` when it wrote.
    fn ensure_acl(&mut self, node: &str, want: &[u8]) -> Result<bool, String> {
        let current = self.backend.read_acl(node);
        if current.as_deref().is_some_and(|a| acl::matches(a, want)) {
            return Ok(false);
        }
        self.backend.write_acl(node, want).map(|()| true)
    }

    // ---- /dev/uinput and the devices made through it (06 section 3 rule 1, RUY-1063) ---------

    /// Gives `/dev/uinput` its ACL: the signed-in profile's user only, nobody while nobody is
    /// signed in. At start, after each profile change and after each udev event on the node (udev
    /// sets its mode again, which masks the entry).
    pub fn assert_uinput(&mut self, why: &str) {
        let want = self.foreign.uinput_acl();
        let holder = match self.foreign.holder() {
            "" => "nobody (closed)".to_owned(),
            p => user_of(p),
        };
        match self.ensure_acl(UINPUT_NODE, &want) {
            Ok(true) => self.journal(format!("{UINPUT_NODE} for {holder} ({why})")),
            Ok(false) => {}
            Err(err) => self.journal(format!(
                "setting the ACL of {UINPUT_NODE} for {holder} failed ({why}): {err}"
            )),
        }
    }

    /// A udev event on a foreign device (parentless, unmarked: a pad, keyboard or mouse a profile
    /// made): its ACL, its profile's user while that profile is signed in (`Foreign::seen`). Never
    /// a device the service reads; the udev rules keep it from the shell.
    fn foreign_event(&mut self, sysname: &str, node: &str, why: &str, now: Instant) {
        let new = !self.foreign.knows(sysname);
        let want = self.foreign.seen(sysname, now);
        if new {
            let whose = self
                .foreign
                .attributed(sysname)
                .map_or_else(|| "nobody's: closed".to_owned(), user_of);
            self.journal(format!("foreign device {sysname} ({node}): {whose}"));
        }
        self.write_foreign_acl(sysname, node, &want, why);
    }

    fn write_foreign_acl(&mut self, sysname: &str, node: &str, want: &[u8], why: &str) {
        match self.ensure_acl(node, want) {
            Ok(true) => {
                let whose = if acl::matches(want, &acl::closed()) {
                    "closed".to_owned()
                } else {
                    self.foreign
                        .attributed(sysname)
                        .map_or_else(String::new, user_of)
                };
                self.journal(format!(
                    "ACL of foreign device {sysname} ({node}): {whose} ({why})"
                ));
            }
            Ok(false) => {}
            Err(err) => self.journal(format!(
                "setting the ACL of foreign device {sysname} ({node}) failed: {err}"
            )),
        }
    }

    /// At start: an event node that exists already (`devpath`, its node, udev's
    /// `RUYA_INPUT_ORIGIN`). A foreign one (made before this start; the foreign record went with the
    /// last run) is nobody's and closed now, so it keeps no profile's entry of an earlier run.
    pub fn found_at_start(&mut self, devpath: &str, node: &str, udev_origin: &str) {
        let backend = &mut self.backend;
        if origin::classify(devpath, udev_origin, |s| backend.is_own(s)) != Origin::Foreign {
            return;
        }
        let Some(sysname) = origin::parentless_input(devpath) else {
            return;
        };
        self.foreign.found_at_start(sysname);
        self.journal(format!(
            "foreign device {sysname} ({node}) found at start: nobody's"
        ));
        self.write_foreign_acl(sysname, node, &acl::closed(), "start");
    }

    /// The signed-in profile changed: `/dev/uinput` and every foreign device follow it.
    fn uinput_profile_changed(&mut self, profile: &str, uid: Option<u32>, now: Instant) {
        self.foreign.profile_changed(profile, uid, now);
        self.assert_uinput("the profile changed");
        for (sysname, want) in self.foreign.acls() {
            match self.backend.node_of(&sysname) {
                Some(node) => self.write_foreign_acl(&sysname, &node, &want, "the profile changed"),
                // Gone without a `remove` we heard: nothing to close.
                None => self.foreign.forget(&sysname),
            }
        }
    }

    /// `udev_event_at` with the real clock, for the tests that do not care about time.
    #[cfg(test)]
    pub fn udev_event(&mut self, ev: &UdevEvent) {
        self.udev_event_at(ev, Instant::now());
    }

    /// A processed udev event (the monitor): an `add` or `change` on one of our nodes sets the
    /// ACL again, because logind's uaccess builtin rewrites it on every event. Pad1 ready: the
    /// ACLs that waited for it are set. On `/dev/uinput` its ACL is set again; on a foreign device
    /// (`origin`) its ACL follows its profile; the navigation keyboard that udev processed before
    /// its marker is made again (RUY-1063).
    pub fn udev_event_at(&mut self, ev: &UdevEvent, now: Instant) {
        let why = format!("udev {}", ev.action);
        let processed = matches!(ev.action.as_str(), "add" | "change");
        if ev.is_uinput() {
            if processed {
                self.assert_uinput(&why);
            }
            return;
        }
        if !ev.is_event_node() {
            return;
        }
        let Some(sysname) = ev.parent_sysname() else {
            return;
        };
        if ev.action == "remove" {
            if self.foreign.knows(sysname) {
                self.foreign.forget(sysname);
                self.journal(format!("foreign device {sysname} ({}) gone", ev.devname));
            }
            return;
        }
        if !processed {
            return;
        }
        let key = self.pads.iter().find_map(|(&k, p)| {
            p.virt
                .as_ref()
                .is_some_and(|v| v.nodes.iter().any(|n| n.sysname == sysname))
                .then_some(k)
        });
        if let Some(key) = key {
            self.node_event(key, sysname, &ev.devname, &why);
            return;
        }
        let backend = &mut self.backend;
        match origin::classify(&ev.devpath, &ev.origin, |s| backend.is_own(s)) {
            // Ours (also when an earlier event, before its marker, made it foreign), or root's
            // (`Trusted`, below): not a foreign device any more.
            Origin::Own => {
                self.foreign.forget(sysname);
                if let Some(found) = self.backend.uhid_node(&ev.devpath) {
                    self.uhid_node_event(found, sysname, &ev.devname, &why);
                    return;
                }
                // libinput (the shell) reads a device at its `add` only: a navigation keyboard
                // that udev called foreign then never reaches the shell. A new one gets a new
                // `add`, after its marker. Only on udev's word "foreign": rules without the origin
                // (an older image) say nothing, and nothing is made again then.
                if ev.action == "add" && ev.origin == "foreign" && self.backend.is_nav(sysname) {
                    self.nav_renewals += 1;
                    if self.nav_renewals > NAV_RENEWALS {
                        if self.nav_renewals == NAV_RENEWALS + 1 {
                            self.journal(format!(
                                "udev does not see the origin marker of the navigation keyboard \
                                 {sysname}: not made again (the shell cannot read it)"
                            ));
                        }
                        return;
                    }
                    match self.backend.renew_nav() {
                        Ok(new) => self.journal(format!(
                            "navigation keyboard {sysname} was processed by udev before its marker \
                             (origin '{}'): made again as {new}",
                            ev.origin
                        )),
                        Err(err) => self.journal(format!(
                            "making the navigation keyboard {sysname} again failed: {err}"
                        )),
                    }
                }
            }
            Origin::Foreign => self.foreign_event(sysname, &ev.devname, &why, now),
            Origin::Trusted => self.foreign.forget(sysname),
            Origin::Physical | Origin::Unjudged => {}
        }
    }

    /// Timers: a matched pad that does not come up is replaced; an Xbox pad with no udev event after
    /// `UDEV_FALLBACK` gets its ACL anyway (then the ACLs that waited for pad1 are set, also when its
    /// ACL could not be set); a button test sends the axis values it held back and ends after
    /// `TEST_IDLE` without input.
    pub fn tick(&mut self, now: Instant) {
        self.tick_tests(now);
        self.expire_holds(now);
        self.expire_prepared(now);
        self.settle_matched(now);
        let mut due: Vec<(u32, PadKey, String)> = self
            .pads
            .iter_mut()
            .filter_map(|(&k, p)| {
                let v = p.virt.as_mut()?;
                let waits = v.made == Made::Xbox360 && !v.ready && !v.fallback_tried;
                if !waits || now.saturating_duration_since(v.created) < UDEV_FALLBACK {
                    return None;
                }
                v.fallback_tried = true;
                Some((v.n, k, v.nodes.first()?.sysname.clone()))
            })
            .collect();
        // By number: pads made together come due together, and pad1's ACL must be set first
        // (RUY-541), whatever the pads' keys.
        due.sort_unstable();
        for (_, key, sysname) in due {
            match self.backend.node_of(&sysname) {
                Some(node) => {
                    self.node_found(key, &sysname, &node);
                    self.open_pad(key, "no udev event in 2 s");
                }
                None => self.journal(format!("virtual pad {sysname} has no event node")),
            }
        }
        self.release_acls();
        self.answer_prepared();
    }

    // ---- pads before the game (RUY-837) -----------------------------------------------------

    /// `Input1.PreparePads(app_id, item, profile, pads)`: makes the virtual pads of every seated pad for
    /// `profile` now, before the game starts, with no route change. `PadsPrepared` follows once
    /// they are ready (at once when there are none). The next `SetRoute` "app" or "overlay" with
    /// this app id and profile binds them (`apply`).
    pub fn prepare_pads(
        &mut self,
        app_id: &str,
        item: &str,
        profile: &str,
        pads: &str,
        now: Instant,
    ) -> Status {
        if !valid_session_app_id(app_id) || item.is_empty() {
            return Status::Invalid;
        }
        let Some(runs) = Running::of(app_id, item) else {
            return Status::Invalid;
        };
        let Some(pads) = pads_for(app_id, pads) else {
            return Status::Invalid;
        };
        if !valid_profile_id(profile) {
            return Status::UnknownProfile;
        }
        let Some(uid) = self.accounts.account(profile).map(|a| a.uid) else {
            return Status::UnknownProfile;
        };
        if matches!(self.route, Route::Locked | Route::App) || self.profile != profile {
            return Status::NotAllowed;
        }
        let again = self.prepared.as_ref().is_some_and(|p| p.app_id == app_id)
            && self
                .owner
                .as_ref()
                .is_some_and(|o| o.profile == profile && o.pads == pads);
        if again {
            if let Some(p) = self.prepared.as_mut() {
                p.until = now + PREPARE_TTL;
                p.answered = false;
            }
            self.now_runs(runs);
        } else {
            // A held game (bound owner of this profile) keeps its pads aside meanwhile (RUY-840).
            if self.stash.is_some() {
                self.end_stash("another game is prepared");
            }
            let held = self.prepared.is_none()
                && self
                    .owner
                    .as_ref()
                    .is_some_and(|o| !o.instance.is_empty() && o.profile == profile);
            if held {
                self.stash_owner_pads();
            }
            // `destroy_all` ends a stash too: this one is only now made.
            let aside = self.stash.take();
            self.destroy_all();
            self.stash = aside;
            self.owner = Some(Owner {
                instance: String::new(),
                profile: profile.to_owned(),
                uid,
                kit_ui: is_kit_app(app_id),
                pads,
                runs,
                keeps_engines: false,
            });
            self.prepared = Some(Prepared {
                app_id: app_id.to_owned(),
                until: now + PREPARE_TTL,
                answered: false,
            });
            self.journal(format!("pads prepared for {app_id} (ruya-{profile})"));
            self.make_missing(now);
        }
        self.answer_prepared();
        Status::Ok
    }

    /// Announces the end of a preparation once each of its pads is ready or its udev fallback ran.
    fn answer_prepared(&mut self) {
        if self.prepared.as_ref().is_none_or(|p| p.answered) {
            return;
        }
        let virts: Vec<&Virtual> = self.pads.values().filter_map(|p| p.virt.as_ref()).collect();
        if !virts.iter().all(|v| v.ready || v.fallback_tried) {
            return;
        }
        let status = if virts.iter().all(|v| v.ready) {
            Status::Ok
        } else {
            Status::Failed
        };
        let Some((profile, pads)) = self.owner.as_ref().map(|o| (o.profile.clone(), o.pads)) else {
            return;
        };
        let Some(p) = self.prepared.as_mut() else {
            return;
        };
        p.answered = true;
        let app_id = p.app_id.clone();
        self.notices.push(Notice::PadsPrepared {
            app_id,
            profile,
            pads,
            status,
        });
    }

    /// A preparation no route took within `PREPARE_TTL`: its pads go.
    fn expire_prepared(&mut self, now: Instant) {
        let Some(p) = self.prepared.as_ref() else {
            return;
        };
        if now < p.until {
            return;
        }
        let line = format!(
            "prepared pads for {} were not used in {} s",
            p.app_id,
            PREPARE_TTL.as_secs()
        );
        self.journal(line);
        self.end_stash("the preparation expired");
    }

    // ---- routing ----------------------------------------------------------------------------

    /// `Input1.SetRoute`. `caller` is the bus name of the caller (the route falls back to
    /// `locked` when it leaves the bus).
    #[allow(clippy::too_many_arguments)] // the contract's argument list
    pub fn set_route(
        &mut self,
        route: &str,
        instance: &str,
        app_id: &str,
        item: &str,
        profile: &str,
        pads: &str,
        caller: &str,
        now: Instant,
    ) -> Status {
        let Some(r) = Route::parse(route) else {
            return Status::Invalid;
        };
        // "" exactly when no app is named.
        let item_ok = item.is_empty() == app_id.is_empty();
        let Some(runs) = Running::of(app_id, item).filter(|_| item_ok) else {
            return Status::Invalid;
        };
        let instance_ok = instance.len() <= 255 && !instance.chars().any(char::is_control);
        let app_ok = app_id.is_empty() || valid_session_app_id(app_id);
        let shape_ok = match r {
            Route::App => !instance.is_empty() && !app_id.is_empty() && !profile.is_empty(),
            Route::Overlay => !profile.is_empty() && (instance.is_empty() == app_id.is_empty()),
            Route::Shell => instance.is_empty() && app_id.is_empty(),
            Route::Locked => instance.is_empty() && app_id.is_empty() && profile.is_empty(),
        };
        let game_pads = pads_for(app_id, pads);
        // "" exactly when no app is named.
        let pads_ok = match instance {
            "" => pads.is_empty(),
            _ => game_pads.is_some(),
        };
        if !instance_ok || !app_ok || !shape_ok || !pads_ok {
            return Status::Invalid;
        }
        let uid = if profile.is_empty() {
            None
        } else {
            if !valid_profile_id(profile) {
                return Status::UnknownProfile;
            }
            match self.accounts.account(profile).map(|a| a.uid) {
                Some(uid) => Some(uid),
                None => return Status::UnknownProfile,
            }
        };
        self.caller = Some(caller.to_owned());
        self.apply(r, instance, app_id, runs, profile, uid, game_pads, now);
        Status::Ok
    }

    /// The bus name `name` has left the bus (`NameOwnerChanged` with no new owner).
    pub fn caller_left(&mut self, name: &str, now: Instant) {
        let theirs: Vec<String> = self
            .tests
            .iter()
            .filter(|(_, t)| t.caller == name)
            .map(|(id, _)| id.clone())
            .collect();
        for id in theirs {
            self.end_test(&id, "caller");
        }
        if self.navigator.as_ref().is_some_and(|(_, c)| c == name) {
            self.clear_navigator(&format!("its caller {name} left the bus"));
            self.sync_navigation();
        }
        if self.caller.as_deref() != Some(name) {
            return;
        }
        self.caller = None;
        if self.route != Route::Locked {
            self.journal(format!(
                "the route's caller {name} left the bus: route locked"
            ));
            let nothing = Running::default();
            self.apply(Route::Locked, "", "", nothing, "", None, None, now);
        }
    }

    /// The checked route. `uid` is the profile's; `pads` the app's: only an app that owns no pads yet
    /// is given them.
    #[allow(clippy::too_many_arguments)] // the contract's argument list
    fn apply(
        &mut self,
        r: Route,
        instance: &str,
        app_id: &str,
        runs: Running,
        profile: &str,
        uid: Option<u32>,
        pads: Option<PadChoice>,
        now: Instant,
    ) {
        let old = self.route;
        // Leaving navigation: every key but Guide goes up now.
        if old != Route::App && r == Route::App {
            let keys = self.board.release_except(NavKey::Guide);
            self.backend.nav_keys(&keys);
        }
        // The game's first route takes the pads prepared for it (RUY-837): the shell did not know its
        // instance at PreparePads. A run whose own pads are set aside is not that game, also when it
        // is the same app (RUY-2339): it gets its own back, below.
        let adopt = matches!(r, Route::App | Route::Overlay)
            && !instance.is_empty()
            && self
                .stash
                .as_ref()
                .is_none_or(|s| s.owner.instance != instance)
            && self.prepared.as_ref().is_some_and(|p| p.app_id == app_id)
            && self.owner.as_ref().is_some_and(|o| o.profile == profile);
        if adopt {
            // The new game owns the pads: the held game's set-aside ones go (RUY-840).
            self.drop_stash();
            if let (Some(p), Some(o)) = (self.prepared.take(), self.owner.as_mut()) {
                if !p.answered {
                    self.notices.push(Notice::PadsPrepared {
                        app_id: p.app_id,
                        profile: profile.to_owned(),
                        pads: o.pads,
                        status: Status::Ok,
                    });
                }
                o.instance = instance.to_owned();
            }
            self.journal(format!(
                "prepared pads for {app_id} bound to instance '{instance}'"
            ));
        }
        // The route is back to the held game: its own pads again, the prepared ones go (RUY-840).
        // Only `app`: the shell may send `overlay` for the held game while the launch runs.
        let back = !adopt
            && r == Route::App
            && self.stash.as_ref().is_some_and(|s| {
                !instance.is_empty() && s.owner.instance == instance && s.owner.profile == profile
            });
        if back {
            self.restore_stash("the route is back to it");
        }
        // A preparation waits through "shell" and "overlay" of its profile.
        let keep_prepared = self.prepared.is_some()
            && matches!(r, Route::Shell | Route::Overlay)
            && self.owner.as_ref().is_some_and(|o| o.profile == profile);
        let same_owner = self.owner.as_ref().is_some_and(|o| {
            !instance.is_empty() && o.instance == instance && o.profile == profile
        });
        // Another game of the same run (a ROM opened from the emulator): the same pads, its controls.
        // A held game that is set aside gets its item with the route that brings it back.
        let another_game = same_owner && self.now_runs(runs.clone());
        if another_game {
            let item = runs.levels().first().map_or("nothing", Level::scope);
            self.journal(format!(
                "instance '{instance}' has the controls of {item} now"
            ));
        }
        if self.profile != profile {
            // A sign-in or switch: the pad that pressed since the last change is this profile's
            // controller, seat 1; a keyboard or touch sign-in has none (ADR-017 am. 6b). Every
            // other seat is emptied: a joined player stays for the session (RUY-121).
            let pad = self.pad_since_change.take().unwrap_or_default();
            let before = self.seats.clone();
            self.seats.sign_in(profile, &pad);
            self.remember_owner(&pad, profile);
            self.drop_holds();
            self.seats_changed(&before);
            self.clear_navigator("the profile changed");
            self.uinput_profile_changed(profile, uid, now);
        }
        match r {
            Route::App if same_owner => {
                if old != Route::App || another_game {
                    self.app_entered = Some(now);
                    // Back from the overlay (the Hub, frozen or not: the same devices, RUY-541), or
                    // another game in front: what is held now waits for its release. In front its old
                    // target goes up at once; from the overlay everything is up already.
                    for pad in self.pads.values_mut() {
                        if let Some(v) = pad.virt.as_mut() {
                            v.mask_held(&pad.state);
                            if old == Route::App {
                                let target = v.target(&pad.state);
                                v.show(&mut self.backend, target);
                            }
                        }
                    }
                }
                // A pad connected under the overlay gets its virtual pad now (`make_missing`).
            }
            Route::App => {
                self.app_entered = Some(now);
                self.destroy_all();
                self.owner = uid.zip(pads).map(|(uid, pads)| Owner {
                    instance: instance.to_owned(),
                    profile: profile.to_owned(),
                    uid,
                    kit_ui: is_kit_app(app_id),
                    pads,
                    runs,
                    keeps_engines: false,
                });
                // Every seated pad's virtual pad is made at once, below (RUY-681), the profile's
                // active controller (the pad that signed it in) first, so it is `pad1` and SDL
                // index 0 (RUY-540); the others' ACLs follow once pad1 can be opened (RUY-541).
            }
            Route::Overlay if same_owner => self.neutral_all(),
            Route::Overlay | Route::Shell if keep_prepared => {}
            Route::Overlay | Route::Shell | Route::Locked => self.destroy_all(),
        }
        // A test goes on in `shell` and `overlay` (RUY-611: a game frozen or closing behind Home
        // keeps its pads, so the shell's route is `overlay` while the Controllers pages test).
        if matches!(r, Route::App | Route::Locked) {
            let running: Vec<String> = self.tests.keys().cloned().collect();
            for id in running {
                self.end_test(&id, "route");
            }
        }
        let profile_changed = self.profile != profile;
        let changed = self.route != r
            || self.instance != instance
            || self.app_id != app_id
            || profile_changed;
        self.route = r;
        self.instance = instance.to_owned();
        self.app_id = app_id.to_owned();
        self.profile = profile.to_owned();
        self.make_missing(now);
        self.sync_navigation();
        self.sync_sensors();
        if profile_changed {
            // The device records that changed (slot, profile) were marked by `seats_changed`.
            self.notices.push(Notice::ConfirmButtonChanged);
            if !profile.is_empty() {
                self.ask_read(profile);
            }
        }
        if changed {
            self.journal(format!(
                "route {} instance '{instance}' app '{app_id}' profile '{profile}'",
                r.as_str()
            ));
            self.notices.push(Notice::RouteChanged {
                route: r.as_str().to_owned(),
                instance: instance.to_owned(),
            });
        }
    }

    // ---- players (ADR-017, 06 §11.3; RUY-121) ----------------------------------------------

    /// `ListPlayers`: the seated players, by slot (none while nobody is signed in).
    pub fn players(&self) -> Vec<Player> {
        self.seats.players()
    }

    /// `JoinPlayer(device_id, profile)`: the status and the seat taken (0 unless ok). The rules
    /// are `Seats::join`; a move binds the seat's virtual pad to the new pad. A new player takes
    /// the free seat whose quiet pad was theirs in this game, else the lowest free seat the game
    /// has no pad for, else the lowest free seat (taking over its quiet pad; RUY-681).
    pub fn join_player(&mut self, device_id: &str, profile: &str, now: Instant) -> (Status, u32) {
        if !crate::profile::valid_device(device_id) {
            return (Status::Invalid, 0);
        }
        if !self.seats.active() {
            return (Status::NotAllowed, 0);
        }
        let account = self.accounts.account(profile);
        let Some(account) = account.filter(|_| valid_profile_id(profile)) else {
            return (Status::UnknownProfile, 0);
        };
        if !self.pads.values().any(|p| p.info.id == device_id) {
            return (Status::UnknownDevice, 0);
        }
        let before = self.seats.clone();
        let theirs = self
            .idle
            .values()
            .filter(|v| v.player == profile)
            .map(|v| v.n);
        let order: Vec<u32> = theirs
            .chain((2..=SEATS).filter(|n| !self.idle.contains_key(n)))
            .chain((2..=SEATS).filter(|n| self.idle.contains_key(n)))
            .collect();
        match self.seats.join_in_order(device_id, profile, &order) {
            Joined::Full => (Status::Full, 0),
            Joined::Seated { slot, changed } => {
                if account.guest {
                    self.guests.insert(profile.to_owned());
                }
                self.remember_owner(device_id, profile);
                self.ask_read(profile);
                if changed {
                    self.seats_changed(&before);
                    self.sync_virtuals(now);
                    self.sync_navigation();
                }
                (Status::Ok, slot)
            }
        }
    }

    /// `LeavePlayer(slot)`: seat `slot` (2..=4) is emptied, its pad unseated and its virtual pad
    /// destroyed, also a quiet one (RUY-681: the player left). "ok" also for an empty seat.
    pub fn leave_player(&mut self, slot: u32, now: Instant) -> Status {
        if slot == 0 || slot > SEATS {
            return Status::Invalid;
        }
        if !self.seats.active() || slot == 1 {
            return Status::NotAllowed;
        }
        let before = self.seats.clone();
        if self.seats.leave(slot).is_some() {
            self.seats_changed(&before);
            self.sync_virtuals(now);
            self.sync_navigation();
        }
        if let Some(v) = self.idle.remove(&slot) {
            self.drop_virtual(0, v);
        }
        Status::Ok
    }

    // ---- who drives the UI (ADR-017 points 2 and 9, 06 §11.3; RUY-38) -----------------------

    /// Whether the pad with the stable id `id` navigates the shell now: every pad while nobody is
    /// signed in; else only the navigator if one is set, or else only seat 1's pad (none while its
    /// seat is held or has no pad). The keyboard always navigates; the service does not see it.
    fn navigates(&self, id: &str) -> bool {
        if !self.seats.active() {
            return true;
        }
        match &self.navigator {
            Some((navigator, _)) => navigator == id,
            None => self.seats.player1_device() == Some(id) && !self.seats.is_held(id),
        }
    }

    /// Works out again which pads navigate. A pad that stops releases the keys it held through the
    /// `KeyBoard` (no key sticks); one that starts forgets what its mapper saw meanwhile, since
    /// none of it was counted, so its next release lets nothing up that another pad holds.
    fn sync_navigation(&mut self) {
        let keys: Vec<PadKey> = self.pads.keys().copied().collect();
        for key in keys {
            let Some(id) = self.pads.get(&key).map(|p| p.info.id.clone()) else {
                continue;
            };
            let navigates = self.navigates(&id);
            let Some(pad) = self.pads.get_mut(&key) else {
                continue;
            };
            if pad.navigates == navigates {
                continue;
            }
            pad.navigates = navigates;
            if navigates {
                pad.mapper.release_all();
            } else {
                let released = self.board.pad_gone(&mut pad.mapper);
                self.backend.nav_keys(&released);
            }
        }
    }

    // ---- the sensors (06 §5.5; RUY-2332) -----------------------------------------------------

    /// Starts and stops reading the pads' sensors: read is a pad whose virtual pad is a matched one an
    /// app can open, while the route is `app`. The one place that decides it.
    fn sync_sensors(&mut self) {
        let app = self.route == Route::App;
        for (&key, pad) in &mut self.pads {
            let matched = |v: &Virtual| v.matched().is_some() && v.ready;
            let wanted = app && pad.virt.as_ref().is_some_and(matched);
            if wanted == pad.sensing.is_some() {
                continue;
            }
            if wanted {
                self.sensor_runs += 1;
                pad.sensing = Some(self.sensor_runs);
                self.backend.start_sensors(key, self.sensor_runs);
            } else {
                pad.sensing = None;
                self.backend.stop_sensors(key);
            }
        }
    }

    /// What the sensors of the pad say at `now`, one frame of its motion node: one report, also when
    /// they say the same, because its time counts. A frame of a run that has ended is dropped.
    pub fn sensors_at(
        &mut self,
        key: PadKey,
        run: u64,
        sensors: Sensors,
        beat: Beat,
        now: Instant,
    ) {
        let pad = self.pads.get_mut(&key).filter(|p| p.sensing == Some(run));
        if let Some(v) = pad.and_then(|p| p.virt.as_mut()) {
            v.clock.beat(beat, now);
            v.sensors = sensors;
            v.report(&mut self.backend);
        }
    }

    fn clear_navigator(&mut self, why: &str) {
        if self.navigator.take().is_some() {
            self.journal(format!("navigator cleared ({why})"));
        }
    }

    /// `SetNavigator(device_id)`: only that connected pad navigates until it is cleared ("", its
    /// removal, a profile change, its caller leaving the bus); it is the active input at once.
    pub fn set_navigator(&mut self, device_id: &str, caller: &str) -> Status {
        if device_id.is_empty() {
            self.clear_navigator("SetNavigator \"\"");
            self.sync_navigation();
            return Status::Ok;
        }
        if !self.seats.active() {
            return Status::NotAllowed;
        }
        let Some(family) = self
            .pads
            .values()
            .find(|p| p.info.id == device_id)
            .map(|p| p.info.family.clone())
        else {
            return Status::UnknownDevice;
        };
        self.navigator = Some((device_id.to_owned(), caller.to_owned()));
        self.journal(format!("navigator {device_id}"));
        self.sync_navigation();
        // The hint bar shows the navigator's glyphs and its own Confirm choice (RUY-603).
        let before = self.active_mode();
        self.active_input = Some(device_id.to_owned());
        self.notices.push(Notice::ActiveInput {
            device_id: device_id.to_owned(),
            family,
        });
        if self.active_mode() != before {
            self.notices.push(Notice::ConfirmButtonChanged);
        }
        Status::Ok
    }

    // ---- the confirm button (06 §11.2) ------------------------------------------------------

    /// The mode of the active controller (the pad of the last press) for the signed-in profile;
    /// `Family` with no profile or no active pad (RUY-603).
    fn active_mode(&self) -> Confirm {
        self.active_input
            .as_ref()
            .map_or(Confirm::Family, |device| {
                self.book.confirm_button(&self.profile, device)
            })
    }

    /// The `ConfirmButton` property: the active controller's mode for the signed-in profile
    /// ("family" with no profile, no active pad or no choice for it).
    pub fn confirm_button(&self) -> &'static str {
        self.active_mode().as_str()
    }

    /// `GetConfirmButtons`: the console profile's choices, device id -> "south" | "east".
    pub fn confirm_buttons(&self, profile: &str) -> (Status, BTreeMap<String, String>) {
        if !self.console_ok(profile) {
            return (Status::UnknownProfile, BTreeMap::new());
        }
        let answer = self.book.confirm_buttons(profile);
        match answer {
            Ok(map) => (
                Status::Ok,
                map.into_iter()
                    .map(|(d, m)| (d, m.as_str().to_owned()))
                    .collect(),
            ),
            Err(status) => (status, BTreeMap::new()),
        }
    }

    /// `SetConfirmButton`: `mode` is "family" | "south" | "east" for one controller (`device`, a
    /// stable id; it need not be connected) of a profile account (RUY-603). It applies from that
    /// pad's next press on; a key held now is released as it was pressed.
    pub fn set_confirm_button(&mut self, profile: &str, device: &str, mode: &str) -> Status {
        if !self.console_ok(profile) {
            return Status::UnknownProfile;
        }
        let Some(mode) = Confirm::parse(mode) else {
            return Status::Invalid;
        };
        if !crate::profile::valid_device(device) {
            return Status::Invalid;
        }
        let before = self.active_mode();
        let status = self.book.set_confirm_button(profile, device, mode);
        self.drain_book();
        if status == Status::Ok {
            self.journal(format!(
                "confirm button of ruya-{profile} on {device}: {}",
                mode.as_str()
            ));
            if profile == self.profile && self.active_mode() != before {
                self.notices.push(Notice::ConfirmButtonChanged);
            }
        }
        status
    }

    // ---- controller profiles (06 §7) --------------------------------------------------------

    /// Asks for the controller profiles of `profile`, unless they are read or a read is under way.
    fn ask_read(&mut self, profile: &str) {
        if self.book.begin_read(profile) {
            self.notices.push(Notice::ReadProfiles {
                profile: profile.to_owned(),
            });
        }
    }

    /// Whether a call about the controller profiles of `profile` must wait: they are not read, and
    /// `ProfilesRead` follows. False for what is no profile account: the call refuses it.
    pub fn awaits_profiles(&mut self, profile: &str) -> bool {
        if !self.console_ok(profile) || self.book.is_read(profile) {
            return false;
        }
        self.ask_read(profile);
        true
    }

    /// Where `ReadProfiles` reads.
    pub fn profile_store(&self) -> Arc<dyn ProfileStore> {
        self.book.store()
    }

    /// The end of the read that `ReadProfiles` asked for: an edit of that console profile's controls
    /// (`profiles_changed`), and the Confirm button's change when the active pad has another one than
    /// the family's. A read that failed changes nothing and is no signal, so no client asks again
    /// because of it; one whose console profile was forgotten meanwhile brings nothing either.
    pub fn profiles_loaded(&mut self, profile: &str, read: Loaded) {
        let before = self.active_mode();
        let ended = self.book.end_read(profile, read);
        self.drain_book();
        match ended {
            Ended::Read => {
                self.profiles_changed(profile);
                if self.active_mode() != before {
                    self.notices.push(Notice::ConfirmButtonChanged);
                }
            }
            Ended::Dropped { again: true } => self.ask_read(profile),
            Ended::Dropped { again: false } | Ended::Failed => {}
        }
        self.notices.push(Notice::ProfilesRead {
            profile: profile.to_owned(),
            ok: ended != Ended::Failed,
        });
    }

    fn drain_book(&mut self) {
        for line in self.book.take_journal() {
            self.journal(line);
        }
    }

    /// The engine of a virtual pad seated with `player`: the controls of what the owner runs over the
    /// player's own for all games (`whose`), except in a first-party UI app, whose pads run
    /// `default` for every seat (RUY-1789): its navigation is never remapped, as the shell's is not
    /// (06 §5). The one place a virtual pad's engine is chosen.
    fn engine_for_seat(&self, player: &str, family: &str, pad_id: &str) -> Engine {
        match self.owner.as_ref().filter(|o| !o.kit_ui) {
            None => Engine::default(),
            Some(o) => {
                let whose = Whose::seat(player, self.guests.contains(player), &o.profile);
                self.book.engine_for(whose, &o.runs, family, pad_id)
            }
        }
    }

    /// The pad's recorded owner, "" when none or when it is no longer a (non-guest) profile account.
    fn owner_of(&self, pad: &str) -> String {
        self.owners
            .get(pad)
            .filter(|who| self.accounts.account(who).is_some_and(|a| !a.guest))
            .unwrap_or_default()
            .to_owned()
    }

    /// `profile` played on `pad` (a sign-in or a JoinPlayer): the pad's owner, unless it is a
    /// temporary guest or the player has no pad (RUY-124).
    fn remember_owner(&mut self, pad: &str, profile: &str) {
        if pad.is_empty() || profile.is_empty() {
            return;
        }
        let Some(account) = self.accounts.account(profile) else {
            return;
        };
        if account.guest {
            return;
        }
        let accounts = &self.accounts;
        let live = |who: &str| accounts.account(who).is_some();
        if self.owners.record(pad, profile, &live) {
            self.owner_changed(pad);
        }
        self.drain_owners();
    }

    /// The owner of the pad with stable id `pad` changed: its record is announced.
    fn owner_changed(&mut self, pad: &str) {
        let marked: Vec<PadKey> = self
            .pads
            .iter()
            .filter(|(_, p)| p.info.id == pad)
            .map(|(&k, _)| k)
            .collect();
        self.dirty.extend(marked);
    }

    fn drain_owners(&mut self) {
        for line in self.owners.take_journal() {
            self.journal(line);
        }
    }

    /// A console profile's controller profiles exist only for a profile account.
    fn console_ok(&self, profile: &str) -> bool {
        valid_profile_id(profile) && self.accounts.account(profile).is_some()
    }

    /// The profiles of `profile` changed: the signal, and the owner's pads take the new mapping
    /// now (in `app`; held in neutral in `overlay`, they show it from the next input on).
    fn profiles_changed(&mut self, profile: &str) {
        self.notices.push(Notice::ProfilesChanged {
            profile: profile.to_owned(),
        });
        let Some(lead) = self.owner.as_ref().map(|o| o.profile.clone()) else {
            return;
        };
        let app = self.route == Route::App;
        let keys: Vec<PadKey> = self.pads.keys().copied().collect();
        let mut updated = 0;
        for key in keys {
            // Only the seats that use this profile are rebuilt (RUY-643): its own, and for the
            // game's owner the guests'.
            let uses = self.seat_number(key).is_some_and(|(_, who)| {
                who == profile || (lead == profile && self.guests.contains(&who))
            });
            if !uses {
                continue;
            }
            if !self.renew_engine(key) {
                continue;
            }
            updated += 1;
            let Some(pad) = self.pads.get_mut(&key).filter(|_| app) else {
                continue;
            };
            if let Some(v) = pad.virt.as_mut() {
                let target = v.target(&pad.state);
                v.show(&mut self.backend, target);
            }
        }
        if updated > 0 {
            self.journal(format!(
                "controller profiles of ruya-{profile} changed: {updated} virtual pad(s) updated"
            ));
        }
    }

    /// `Input1.ListProfiles`.
    pub fn list_profiles(&self, profile: &str) -> (Status, Vec<Summary>) {
        if !self.console_ok(profile) {
            return (Status::UnknownProfile, Vec::new());
        }
        let out = self.book.list(profile);
        match out {
            Ok(list) => (Status::Ok, list),
            Err(status) => (status, Vec::new()),
        }
    }

    /// `Input1.GetProfile`.
    pub fn get_profile(&self, profile: &str, profile_id: &str) -> (Status, String) {
        if !self.console_ok(profile) {
            return (Status::UnknownProfile, String::new());
        }
        let out = self.book.get(profile, profile_id);
        match out {
            Ok(json) => (Status::Ok, json),
            Err(status) => (status, String::new()),
        }
    }

    /// `Input1.ValidateProfile`: the file alone (schema and service rules).
    pub fn validate_profile(json: &str) -> (Status, Vec<String>) {
        Book::validate(json)
    }

    /// `Input1.SaveProfile`.
    pub fn save_profile(&mut self, profile: &str, json: &str) -> SaveAnswer {
        if !self.console_ok(profile) {
            return (Status::UnknownProfile, String::new(), Vec::new());
        }
        let answer = self.book.save(profile, json);
        self.drain_book();
        if answer.0 == Status::Ok {
            self.journal(format!(
                "controller profile {} of ruya-{profile} saved",
                answer.1
            ));
            self.profiles_changed(profile);
        }
        answer
    }

    /// `Input1.DeleteProfile`.
    pub fn delete_profile(&mut self, profile: &str, profile_id: &str) -> Status {
        if !self.console_ok(profile) {
            return Status::UnknownProfile;
        }
        let status = self.book.delete(profile, profile_id);
        self.drain_book();
        if status == Status::Ok {
            self.journal(format!(
                "controller profile {profile_id} of ruya-{profile} deleted"
            ));
            self.profiles_changed(profile);
        }
        status
    }

    /// `Input1.ForgetConsoleProfile` (RUY-468): the console profile (deleted, or a guest that went)
    /// loses its controller profiles. Not a profile account check: the account is gone by now; the
    /// id rule alone keeps the removal inside the state directory. A pad still seated with it takes
    /// `default`, as a profile without files does, and a read under way brings nothing back; one
    /// `ProfilesChanged` (also after a failure: what was read of it is dropped either way).
    pub fn forget_console_profile(&mut self, profile: &str) -> Status {
        if !valid_profile_id(profile) {
            return Status::Invalid;
        }
        let status = self.book.forget(profile);
        self.drain_book();
        if status == Status::Ok {
            self.journal(format!("controller profiles of ruya-{profile} removed"));
        }
        // A pad that remembered this profile now reads no owner: one `DeviceChanged` each.
        let orphaned: Vec<String> = self
            .pads
            .values()
            .map(|p| p.info.id.clone())
            .filter(|id| self.owners.get(id) == Some(profile) && self.owner_of(id).is_empty())
            .collect();
        for id in orphaned {
            self.owner_changed(&id);
        }
        self.guests.remove(profile);
        self.profiles_changed(profile);
        status
    }

    /// `Input1.StoredConsoleProfiles`: the console profiles with a directory of controller
    /// profiles (the shell's start sweep, RUY-468).
    pub fn stored_console_profiles(&mut self) -> (Status, Vec<String>) {
        let out = self.book.stored_consoles();
        self.drain_book();
        match out {
            Ok(list) => (Status::Ok, list),
            Err(status) => (status, Vec::new()),
        }
    }

    /// `Input1.AssignProfile`: for all games, or for one item (`Level::parse`).
    pub fn assign_profile(
        &mut self,
        profile: &str,
        scope: &str,
        scope_id: &str,
        profile_id: &str,
    ) -> Status {
        if !self.console_ok(profile) {
            return Status::UnknownProfile;
        }
        let status = self.book.assign(profile, scope, scope_id, profile_id);
        self.drain_book();
        if status == Status::Ok {
            let slot = if scope_id.is_empty() {
                "all controllers"
            } else {
                scope_id
            };
            self.journal(format!(
                "{}'s {scope} controller profile for {slot} is '{profile_id}'",
                user_of(profile)
            ));
            self.profiles_changed(profile);
        }
        status
    }

    /// Before the controls of a removed game go (`ForgetItemControls` with profile ""): a game that
    /// is running or held and runs `item`, itself or as the app that runs it, keeps the engines it
    /// has (06 §7.1). "invalid" for what is no item id.
    pub fn keep_engines_of(&mut self, item: &str) -> Status {
        if ruya_ids::parse_item(item).is_none() {
            return Status::Invalid;
        }
        let held = self.stash.as_mut().map(|s| &mut s.owner);
        for owner in self.owner.iter_mut().chain(held) {
            if owner.runs.levels().iter().any(|l| l.scope() == item) {
                owner.keeps_engines = true;
            }
        }
        Status::Ok
    }

    /// Those of `consoles` (the directories) that are a profile account's, signed in or not.
    pub fn player_consoles(&self, mut consoles: Vec<String>) -> Vec<String> {
        consoles.retain(|c| self.console_ok(c));
        consoles
    }

    /// The items `profile` has controls for (`StoredItems`), once its profiles are read.
    pub fn console_items(&self, profile: &str) -> Result<BTreeSet<String>, Status> {
        self.book.items(profile)
    }

    /// `Input1.ForgetItemControls`: the controls of one item go, for every slot. One `ProfilesChanged`
    /// when there was something.
    pub fn forget_item_controls(&mut self, profile: &str, item: &str) -> Status {
        if !self.console_ok(profile) {
            return Status::UnknownProfile;
        }
        if ruya_ids::parse_item(item).is_none() {
            return Status::Invalid;
        }
        let (status, changed) = self.book.forget_item(profile, item);
        self.drain_book();
        if changed {
            let user = user_of(profile);
            self.journal(format!("{user}'s controls for {item} removed"));
            self.profiles_changed(profile);
        }
        status
    }

    /// Whose controls the pads of `player` have, seated or not, with the signed-in profile's games;
    /// `None` when it is no profile account. One account lookup.
    pub fn whose<'a>(&'a self, player: &'a str) -> Option<Whose<'a>> {
        let account = Some(player)
            .filter(|p| valid_profile_id(p))
            .and_then(|p| self.accounts.account(p))?;
        Some(Whose::seat(player, account.guest, &self.profile))
    }

    /// `Input1.GetEffectiveProfile`: what applies to a connected pad (`device_id`, or "" for a pad that
    /// no `match` names) in the game `item` of `app_id`; `item` "" is what a game of that app stands
    /// on, both "" all games. "failed" only while the profiles it needs are not read.
    pub fn effective_profile(
        &self,
        profile: &str,
        device_id: &str,
        app_id: &str,
        item: &str,
    ) -> (Status, String, Vec<String>) {
        let Some(whose) = self.whose(profile) else {
            return (Status::UnknownProfile, String::new(), Vec::new());
        };
        let app_ok = app_id.is_empty() || valid_session_app_id(app_id);
        let Some(running) = Running::of(app_id, item).filter(|_| app_ok) else {
            return (Status::Invalid, String::new(), Vec::new());
        };
        let family = if device_id.is_empty() {
            String::new()
        } else {
            match self.pads.values().find(|p| p.info.id == device_id) {
                Some(p) => p.info.family.clone(),
                None => return (Status::UnknownDevice, String::new(), Vec::new()),
            }
        };
        // A first-party app's pads run `default` whatever is assigned (RUY-1789): the Controllers
        // pages answer what the engine does, as `engine_for_seat` decides.
        let out = if is_kit_app(app_id) {
            self.book.effective_default(profile)
        } else {
            self.book.effective(whose, &running, &family, device_id)
        };
        match out {
            Ok((json, chain)) => (Status::Ok, json, chain),
            Err(status) => (status, String::new(), Vec::new()),
        }
    }

    // ---- capabilities and the button test ---------------------------------------------------

    /// `Input1.GetCapabilities`. What an app gets of them follows the virtual pad it can open now: one
    /// that is not ready may still become another kind.
    pub fn capabilities(&self, device_id: &str) -> (Status, Vec<Capability>) {
        match self.pads.values().find(|p| p.info.id == device_id) {
            Some(pad) => {
                let ready = pad.virt.as_ref().filter(|v| v.ready);
                let kind = ready.map_or(PadKind::Xbox360, |v| v.made.kind());
                let found = pad.info.capabilities.clone();
                (Status::Ok, caps::with_output(found, kind))
            }
            None => (Status::UnknownDevice, Vec::new()),
        }
    }

    /// The power supply of the pad `key` says `now`: its record and capability change, and
    /// `DeviceChanged` follows, only when something differs.
    pub fn set_battery(&mut self, key: PadKey, now: Reading) {
        let Some(pad) = self.pads.get_mut(&key) else {
            return;
        };
        if pad.info.battery == now {
            return;
        }
        pad.info.battery = now;
        caps::with_battery(&mut pad.info.capabilities, now.part);
        self.changed(key);
    }

    /// Whether a button test runs (the Linux loop then ticks often enough for the axis rate).
    pub fn testing(&self) -> bool {
        !self.tests.is_empty()
    }

    /// `Input1.StartTest`: only while the route is `shell` or `overlay`, one test per device. With
    /// `hold_left_stick` the pad's left stick sends no navigation key until the test ends (its
    /// D-pad and buttons still navigate), and a direction it holds now is released once.
    pub fn start_test(
        &mut self,
        device_id: &str,
        hold_left_stick: bool,
        caller: &str,
        now: Instant,
    ) -> Status {
        if !self.pads.values().any(|p| p.info.id == device_id) {
            return Status::UnknownDevice;
        }
        if !matches!(self.route, Route::Shell | Route::Overlay) {
            return Status::NotAllowed;
        }
        if self.tests.contains_key(device_id) {
            return Status::Busy;
        }
        self.tests.insert(
            device_id.to_owned(),
            ButtonTest {
                caller: caller.to_owned(),
                last_input: now,
                axes: BTreeMap::new(),
                hold_left_stick,
            },
        );
        if hold_left_stick {
            if let Some(pad) = self.pads.values_mut().find(|p| p.info.id == device_id) {
                let released = pad.mapper.release_sticks();
                let keys = self.board.route(&released);
                self.backend.nav_keys(&keys);
            }
        }
        self.journal(format!("button test started for {device_id}"));
        Status::Ok
    }

    /// `Input1.StopTest`: "ok" also when no test runs for a connected device.
    pub fn stop_test(&mut self, device_id: &str) -> Status {
        if self.tests.contains_key(device_id) {
            self.end_test(device_id, "stopped");
            return Status::Ok;
        }
        if self.pads.values().any(|p| p.info.id == device_id) {
            Status::Ok
        } else {
            Status::UnknownDevice
        }
    }

    fn end_test(&mut self, device_id: &str, reason: &str) {
        let Some(test) = self.tests.remove(device_id) else {
            return;
        };
        if test.hold_left_stick {
            // A stick still pushed does not navigate until it has been neutral.
            if let Some(pad) = self.pads.values_mut().find(|p| p.info.id == device_id) {
                pad.nav_masked = [PadAxis::LeftX, PadAxis::LeftY]
                    .into_iter()
                    .filter(|&a| axis_held(a, pad.state.axis(a)))
                    .collect();
            }
        }
        self.journal(format!("button test for {device_id} ended: {reason}"));
        self.notices.push(Notice::TestEnded {
            caller: test.caller,
            device_id: device_id.to_owned(),
            reason: reason.to_owned(),
        });
    }

    /// The button test's view of one batch of a pad's input: buttons go out at once, an axis at
    /// most every `TEST_AXIS_INTERVAL` (a newer value waits for `tick`).
    pub fn test_input(&mut self, key: PadKey, events: &[TestEvent], now: Instant) {
        if events.is_empty() {
            return;
        }
        let Some(id) = self.pads.get(&key).map(|p| p.info.id.clone()) else {
            return;
        };
        let Some(test) = self.tests.get_mut(&id) else {
            return;
        };
        test.last_input = now;
        let mut out = Vec::new();
        for ev in events {
            let (name, value, source) = (ev.name(), ev.test_value(), ev.source());
            if ev.is_axis() {
                match test.axes.get_mut(&name) {
                    Some(axis) if now.duration_since(axis.sent) < TEST_AXIS_INTERVAL => {
                        axis.pending = Some((value, source));
                        continue;
                    }
                    Some(axis) => {
                        axis.sent = now;
                        axis.pending = None;
                    }
                    None => {
                        test.axes.insert(
                            name.clone(),
                            AxisSend {
                                sent: now,
                                pending: None,
                            },
                        );
                    }
                }
            }
            out.push(Notice::TestInput {
                caller: test.caller.clone(),
                device_id: id.clone(),
                input: name,
                value,
                source,
            });
        }
        self.notices.extend(out);
    }

    fn tick_tests(&mut self, now: Instant) {
        let idle: Vec<String> = self
            .tests
            .iter()
            .filter(|(_, t)| now.duration_since(t.last_input) >= TEST_IDLE)
            .map(|(id, _)| id.clone())
            .collect();
        for id in idle {
            self.end_test(&id, "idle");
        }
        let mut out = Vec::new();
        for (id, test) in self.tests.iter_mut() {
            for (name, axis) in test.axes.iter_mut() {
                if now.duration_since(axis.sent) < TEST_AXIS_INTERVAL {
                    continue;
                }
                if let Some((value, source)) = axis.pending.take() {
                    axis.sent = now;
                    out.push(Notice::TestInput {
                        caller: test.caller.clone(),
                        device_id: id.clone(),
                        input: name.clone(),
                        value,
                        source,
                    });
                }
            }
        }
        self.notices.extend(out);
    }

    // ---- rumble -----------------------------------------------------------------------------

    /// The virtual pad of a physical pad that is there.
    fn live(&mut self, is: impl Fn(&Virtual) -> bool) -> Option<(PadKey, &mut Virtual)> {
        self.pads
            .iter_mut()
            .find_map(|(&k, p)| p.virt.as_mut().filter(|v| is(v)).map(|v| (k, v)))
    }

    fn virtual_pad(&mut self, id: VirtualId) -> Option<(PadKey, &mut Virtual)> {
        self.live(|v| v.id == id)
    }

    /// A held seat's virtual pad (RUY-627) or a quiet one (RUY-681): its pad is gone; or one of a
    /// held game, set aside (RUY-840).
    fn aside(&mut self, is: impl Fn(&Virtual) -> bool) -> Option<&mut Virtual> {
        self.holds
            .values_mut()
            .find_map(|p| p.virt.as_mut().filter(|v| is(v)))
            .or_else(|| self.idle.values_mut().find(|v| is(v)))
            .or_else(|| {
                let st = self.stash.as_mut()?;
                st.pads
                    .values_mut()
                    .chain(st.idle.values_mut())
                    .find(|v| is(v))
            })
    }

    fn parked_pad(&mut self, id: VirtualId) -> Option<&mut Virtual> {
        self.aside(|v| v.id == id)
    }

    /// The app uploaded (or updated) rumble effect `effect` on virtual pad `id`. On a held seat's
    /// or a quiet virtual pad it is kept for the pad that comes back.
    pub fn ff_upload(&mut self, id: VirtualId, effect: i16, rumble: &Rumble) -> Result<(), i32> {
        if let Some(v) = self.parked_pad(id) {
            v.effects.insert(effect, *rumble);
            return Ok(());
        }
        let Some((key, v)) = self.virtual_pad(id) else {
            return Err(ENODEV);
        };
        let physical = v.ff.get(&effect).copied().unwrap_or(-1);
        let new = self.backend.ff_upload(key, physical, rumble)?;
        if let Some((_, v)) = self.virtual_pad(id) {
            v.ff.insert(effect, new);
            v.effects.insert(effect, *rumble);
        }
        Ok(())
    }

    /// The app plays (`value` > 0, the repeat count) or stops (0) an effect: forwarded only while
    /// the route is `app`.
    pub fn ff_play(&mut self, id: VirtualId, effect: i16, value: i32) {
        if self.route != Route::App {
            return;
        }
        let Some((key, v)) = self.virtual_pad(id) else {
            return;
        };
        let Some(&physical) = v.ff.get(&effect) else {
            return;
        };
        if value > 0 {
            v.playing.insert(effect);
        } else {
            v.playing.remove(&effect);
        }
        self.backend.ff_play(key, physical, value);
    }

    pub fn ff_erase(&mut self, id: VirtualId, effect: i16) {
        if let Some(v) = self.parked_pad(id) {
            v.effects.remove(&effect);
            return;
        }
        let Some((key, v)) = self.virtual_pad(id) else {
            return;
        };
        v.effects.remove(&effect);
        v.playing.remove(&effect);
        if let Some(physical) = v.ff.remove(&effect) {
            self.backend.ff_erase(key, physical);
        }
    }

    /// An app set the motors of the matched virtual pad `id` to this level, which holds until the next
    /// one: one effect of the physical pad that never ends by itself. Only while the route is `app`;
    /// a level set before is stopped with every other effect when the route leaves it.
    pub fn set_motors(&mut self, id: VirtualId, level: Motors) {
        if self.route != Route::App {
            return;
        }
        let Some((_, v)) = self.virtual_pad(id) else {
            return;
        };
        let playing = v.playing.contains(&LEVEL_EFFECT);
        if level == Motors::default() {
            if playing {
                self.ff_play(id, LEVEL_EFFECT, 0);
            }
            return;
        }
        // 0..255 to 0..65535; length 0 plays until it is stopped.
        let rumble = Rumble {
            strong: u16::from(level.strong) * 257,
            weak: u16::from(level.weak) * 257,
            length_ms: 0,
            delay_ms: 0,
        };
        if playing && v.effects.get(&LEVEL_EFFECT) == Some(&rumble) {
            return;
        }
        // The kernel's drivers go on with an effect that is changed while it plays.
        if self.ff_upload(id, LEVEL_EFFECT, &rumble).is_ok() && !playing {
            self.ff_play(id, LEVEL_EFFECT, 1);
        }
    }
}

/// Tests: a route or a preparation of an app that is its own item, as every Flatpak game is.
#[cfg(test)]
impl<B: Backend> Router<B> {
    #[allow(clippy::too_many_arguments)] // set_route's
    pub(crate) fn route_app(
        &mut self,
        route: &str,
        instance: &str,
        app_id: &str,
        profile: &str,
        pads: &str,
        caller: &str,
        now: Instant,
    ) -> Status {
        let item = match app_id {
            "" => String::new(),
            app_id => ruya_ids::flatpak_item(app_id),
        };
        self.set_route(route, instance, app_id, &item, profile, pads, caller, now)
    }

    fn prepare_app(&mut self, app_id: &str, profile: &str, pads: &str, now: Instant) -> Status {
        self.prepare_pads(app_id, &ruya_ids::flatpak_item(app_id), profile, pads, now)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::accounts::FixedAccounts;
    use crate::book::{MemStore, ASSIGNMENTS, SETTINGS};
    use crate::dualsense;
    use crate::pad::code;
    use crate::sensors::{Contact, Touch};
    use std::collections::HashMap;
    use std::io;

    #[derive(Debug, Clone, PartialEq, Eq)]
    enum Call {
        Nav(Vec<KeyEvent>),
        Create(PadKey, VirtualSpec),
        Destroy(VirtualId),
        Write(VirtualId, Vec<OutEvent>),
        /// A matched pad's report: what the player presses (written as a DualSense's, whatever its
        /// kind), the sensors, its clock.
        Report(VirtualId, dualsense::Controls, Sensors, u64),
        StartSensors(PadKey, u64),
        StopSensors(PadKey),
        WriteAcl(String),
        RenewNav,
        FfUpload(PadKey, i16, Rumble),
        FfPlay(PadKey, i16, i32),
        FfErase(PadKey, i16),
    }

    /// A fake uinput and filesystem: records every call, keeps one ACL per node.
    struct Fake {
        calls: Vec<Call>,
        next: VirtualId,
        alive: BTreeSet<VirtualId>,
        acls: HashMap<String, Vec<u8>>,
        acl_fails: bool,
        next_ff: i16,
        /// The sysnames of the devices it made and has not destroyed (their markers).
        own: BTreeSet<String>,
        /// The navigation keyboard's sysname (`input1` until `renew_nav`) and how often it was renewed.
        nav: String,
        navs: u32,
        /// `/dev/uhid` cannot be opened.
        no_uhid: bool,
        /// The driver has not started: it takes no report.
        deaf: bool,
        /// The address of each matched pad there is.
        uhid: BTreeMap<VirtualId, String>,
        /// Those of the Switch Pros.
        switches: BTreeSet<String>,
    }

    impl Fake {
        fn take(&mut self) -> Vec<Call> {
            std::mem::take(&mut self.calls)
        }
    }

    impl Default for Fake {
        fn default() -> Self {
            Fake {
                calls: Vec::new(),
                next: 0,
                alive: BTreeSet::new(),
                acls: HashMap::new(),
                acl_fails: false,
                next_ff: 0,
                own: BTreeSet::from(["input1".to_owned()]),
                nav: "input1".to_owned(),
                navs: 0,
                no_uhid: false,
                deaf: false,
                uhid: BTreeMap::new(),
                switches: BTreeSet::new(),
            }
        }
    }

    impl Backend for Fake {
        fn nav_keys(&mut self, events: &[KeyEvent]) {
            if !events.is_empty() {
                self.calls.push(Call::Nav(events.to_vec()));
            }
        }
        fn create_virtual(&mut self, pad: PadKey, spec: &VirtualSpec) -> Result<Created, String> {
            if self.no_uhid && spec.made != Made::Xbox360 {
                return Err("Permission denied".into());
            }
            self.next += 1;
            self.alive.insert(self.next);
            self.calls.push(Call::Create(pad, spec.clone()));
            if let Made::Matched(kind, address) = spec.made {
                if kind == Kind::SwitchPro {
                    self.switches.insert(address.to_string());
                }
                self.uhid.insert(self.next, address.to_string());
                return Ok(Created {
                    id: self.next,
                    sysname: None,
                });
            }
            let sysname = format!("input{}", 100 + self.next);
            self.own.insert(sysname.clone());
            Ok(Created {
                id: self.next,
                sysname: Some(sysname),
            })
        }
        fn destroy_virtual(&mut self, id: VirtualId) {
            self.alive.remove(&id);
            self.uhid.remove(&id);
            self.own.remove(&format!("input{}", 100 + id));
            self.calls.push(Call::Destroy(id));
        }
        fn write_virtual(&mut self, id: VirtualId, events: &[OutEvent]) {
            assert!(self.alive.contains(&id), "write to a destroyed pad {id}");
            self.calls.push(Call::Write(id, events.to_vec()));
        }
        fn write_matched(&mut self, id: VirtualId, state: &PadState, s: &Sensors, micros: u64) {
            assert!(self.alive.contains(&id), "report to a destroyed pad {id}");
            self.calls
                .push(Call::Report(id, dualsense::controls(state), *s, micros));
        }
        fn shows(&mut self, id: VirtualId, _: &str, state: &PadState) -> bool {
            self.write_matched(id, state, &Sensors::REST, 0);
            !self.deaf
        }
        /// The tests' uhid nodes are named by what sysfs would say: `.../<address>/<part>/eventN`.
        fn uhid_node(&mut self, devpath: &str) -> Option<UhidNode> {
            let mut parts = devpath.strip_prefix(UHID)?.split('/');
            let address = parts.next()?.replace('-', ":");
            let part = match parts.next()? {
                "motion" => NodePart::Motion,
                "touchpad" => NodePart::Touchpad,
                "pad" => NodePart::Pad,
                _ => return None,
            };
            Some(UhidNode { address, part })
        }
        fn node_of(&mut self, sysname: &str) -> Option<String> {
            Some(format!("/dev/input/event-{sysname}"))
        }
        fn read_acl(&mut self, node: &str) -> Option<Vec<u8>> {
            self.acls.get(node).cloned()
        }
        fn write_acl(&mut self, node: &str, acl: &[u8]) -> Result<(), String> {
            if self.acl_fails {
                return Err("Operation not permitted".into());
            }
            self.acls.insert(node.to_owned(), acl.to_vec());
            self.calls.push(Call::WriteAcl(node.to_owned()));
            Ok(())
        }
        fn is_own(&mut self, sysname: &str) -> bool {
            self.own.contains(sysname)
        }
        fn is_nav(&mut self, sysname: &str) -> bool {
            self.nav == sysname
        }
        fn renew_nav(&mut self) -> Result<String, String> {
            self.own.remove(&self.nav);
            self.navs += 1;
            self.nav = format!("input{}", 900 + self.navs);
            self.own.insert(self.nav.clone());
            self.calls.push(Call::RenewNav);
            Ok(self.nav.clone())
        }
        fn ff_upload(&mut self, pad: PadKey, physical: i16, r: &Rumble) -> Result<i16, i32> {
            self.calls.push(Call::FfUpload(pad, physical, *r));
            if physical >= 0 {
                return Ok(physical);
            }
            self.next_ff += 1;
            Ok(self.next_ff)
        }
        fn ff_play(&mut self, pad: PadKey, physical: i16, value: i32) {
            self.calls.push(Call::FfPlay(pad, physical, value));
        }
        fn ff_erase(&mut self, pad: PadKey, physical: i16) {
            self.calls.push(Call::FfErase(pad, physical));
        }
        fn start_sensors(&mut self, pad: PadKey, run: u64) {
            self.calls.push(Call::StartSensors(pad, run));
        }
        fn stop_sensors(&mut self, pad: PadKey) {
            self.calls.push(Call::StopSensors(pad));
        }
    }

    const P1_UID: u32 = 1001;
    const P2_UID: u32 = 1002;
    const STK: &str = "net.supertuxkart.SuperTuxKart";
    const RACER: &str = "org.ruyaos.Racer";
    const OTHER: &str = "org.example.Other";
    const SHELL: &str = ":1.5";

    /// A router that has read everybody's controller profiles.
    fn router() -> Router<Fake> {
        with_book(Book::default())
    }

    /// A router on `book`, with everybody's profiles read.
    fn with_book(book: Book) -> Router<Fake> {
        let mut r = unread(book);
        for profile in ["p1", "p2", "p3", "p4", "p5"] {
            r.book.read_now(profile);
        }
        r
    }

    /// A router on `book` that has read nothing yet.
    fn unread(book: Book) -> Router<Fake> {
        let mut r = Router::new(
            Fake::default(),
            Box::new(FixedAccounts(vec![
                ("p1".into(), P1_UID),
                ("p2".into(), P2_UID),
                ("p3".into(), 1003),
                ("p4".into(), 1004),
                ("p5".into(), 1005),
            ])),
        );
        r.set_book(book);
        r
    }

    fn pad(id: &str) -> PadInfo {
        PadInfo {
            id: id.into(),
            name: "DualSense Wireless Controller".into(),
            family: "playstation".into(),
            connection: "bluetooth".into(),
            model: "dualsense".into(),
            layout: String::new(),
            rumble: true,
            capabilities: Vec::new(),
            port_bound: false,
            battery: Reading::default(),
        }
    }

    /// The read the router asked for ends: what the store has.
    fn finish_read(r: &mut Router<Fake>, profile: &str) {
        let read = crate::book::read(&*r.profile_store(), profile);
        r.profiles_loaded(profile, read);
    }

    /// The profiles the router asks to be read, in order, and what it said else.
    fn asked(r: &mut Router<Fake>) -> (Vec<String>, Vec<Notice>) {
        let mut reads = Vec::new();
        let mut rest = Vec::new();
        for n in r.take_notices() {
            match n {
                Notice::ReadProfiles { profile } => reads.push(profile),
                other => rest.push(other),
            }
        }
        (reads, rest)
    }

    /// The input device of an Xbox pad.
    fn sysname_of(v: &Virtual) -> String {
        v.nodes[0].sysname.clone()
    }

    fn t0() -> Instant {
        Instant::now()
    }

    fn press(b: PadButton) -> PadInput {
        PadInput::Button(b, true)
    }

    fn release(b: PadButton) -> PadInput {
        PadInput::Button(b, false)
    }

    /// An app comes to the front; it gets `pads`.
    fn game(r: &mut Router<Fake>, instance: &str, app_id: &str, profile: &str, pads: &str) {
        assert_eq!(
            r.route_app("app", instance, app_id, profile, pads, SHELL, t0()),
            Status::Ok
        );
    }

    fn app(r: &mut Router<Fake>, instance: &str, app_id: &str, profile: &str) {
        game(r, instance, app_id, profile, "xbox");
    }

    /// Pad1's udev fallback runs: the pads that waited for it are made now (RUY-541).
    fn settle(r: &mut Router<Fake>) {
        r.tick(Instant::now() + UDEV_FALLBACK);
    }

    /// The pad presses and lets go (Accept on the picker): the next profile change seats the new
    /// profile on it (seat 1, RUY-121).
    fn tap(r: &mut Router<Fake>, key: PadKey) {
        r.input(key, &[press(PadButton::South), release(PadButton::South)]);
    }

    /// The pad signs `profile` in (its press, then the route `shell` with the profile), so it is
    /// seat 1 and gets pad1 in an app (RUY-121). What that recorded is dropped.
    fn sign_in(r: &mut Router<Fake>, key: PadKey, profile: &str) {
        tap(r, key);
        assert_eq!(
            r.route_app("shell", "", "", profile, "", SHELL, t0()),
            Status::Ok
        );
        assert_eq!(
            r.seats.player1_device(),
            Some(r.pads[&key].info.id.as_str())
        );
        r.backend_mut().take();
        r.take_notices();
    }

    /// `JoinPlayer` for the pad: "ok", the seat it took.
    fn join(r: &mut Router<Fake>, key: PadKey, profile: &str) -> u32 {
        let id = r.pads[&key].info.id.clone();
        let (status, slot) = r.join_player(&id, profile, t0());
        assert_eq!(status, Status::Ok, "join {id} as {profile}");
        slot
    }

    fn created(calls: &[Call]) -> Vec<VirtualSpec> {
        calls
            .iter()
            .filter_map(|c| match c {
                Call::Create(_, s) => Some(s.clone()),
                _ => None,
            })
            .collect()
    }

    fn destroyed(calls: &[Call]) -> Vec<VirtualId> {
        calls
            .iter()
            .filter_map(|c| match c {
                Call::Destroy(id) => Some(*id),
                _ => None,
            })
            .collect()
    }

    fn writes(calls: &[Call]) -> Vec<(VirtualId, Vec<OutEvent>)> {
        calls
            .iter()
            .filter_map(|c| match c {
                Call::Write(id, e) => Some((*id, e.clone())),
                _ => None,
            })
            .collect()
    }

    fn nav(calls: &[Call]) -> Vec<KeyEvent> {
        calls
            .iter()
            .filter_map(|c| match c {
                Call::Nav(e) => Some(e.clone()),
                _ => None,
            })
            .flatten()
            .collect()
    }

    fn udev(action: &str, sysname: &str) -> UdevEvent {
        UdevEvent {
            action: action.into(),
            subsystem: "input".into(),
            devpath: format!("/devices/virtual/input/{sysname}/event17"),
            devname: "/dev/input/event17".into(),
            ..UdevEvent::default()
        }
    }

    fn journal(r: &mut Router<Fake>) -> Vec<String> {
        r.take_notices()
            .into_iter()
            .filter_map(|n| match n {
                Notice::Journal(l) => Some(l),
                _ => None,
            })
            .collect()
    }

    // ---- the route -------------------------------------------------------------------------

    #[test]
    fn the_route_starts_as_shell() {
        let r = router();
        assert_eq!(r.route(), Route::Shell);
        assert_eq!(r.route_instance(), "");
    }

    #[test]
    fn set_route_validates_its_arguments() {
        let mut r = router();
        let mut say = |route: &str, inst: &str, app: &str, prof: &str, pads: &str| {
            r.route_app(route, inst, app, prof, pads, SHELL, t0())
        };
        // The word for the pads: one of two, and only with an app.
        for word in ["", "auto", "Match", "xbox ", "playstation"] {
            let said = say("app", "i1", STK, "p1", word);
            assert_eq!(said, Status::Invalid, "{word:?}");
            let said = say("overlay", "i1", "org.ruyaos.RomManager", "p1", word);
            assert_eq!(said, Status::Invalid, "{word:?}");
        }
        assert_eq!(say("overlay", "", "", "p1", "xbox"), Status::Invalid);
        assert_eq!(say("shell", "", "", "p1", "match"), Status::Invalid);
        assert_eq!(say("locked", "", "", "", "xbox"), Status::Invalid);
        assert_eq!(say("app", "i0", STK, "p1", "match"), Status::Ok);
        let mut s = |route, inst: &str, app, prof| {
            say(
                route,
                inst,
                app,
                prof,
                if inst.is_empty() { "" } else { "xbox" },
            )
        };
        assert_eq!(s("game", "", "", ""), Status::Invalid);
        assert_eq!(s("app", "", STK, "p1"), Status::Invalid); // no instance
        assert_eq!(s("app", "i1", "", "p1"), Status::Invalid); // no app id
        assert_eq!(s("app", "i1", "supertuxkart", "p1"), Status::Invalid); // not an app id
        assert_eq!(s("app", "i1", STK, ""), Status::Invalid); // nobody signed in
        assert_eq!(s("app", "i\n1", STK, "p1"), Status::Invalid);
        assert_eq!(s("overlay", "i1", "", "p1"), Status::Invalid);
        assert_eq!(s("shell", "i1", "", "p1"), Status::Invalid);
        assert_eq!(s("locked", "", "", "p1"), Status::Invalid);
        assert_eq!(s("app", "i1", STK, "shell"), Status::UnknownProfile);
        assert_eq!(s("app", "i1", STK, "../p1"), Status::UnknownProfile);
        assert_eq!(s("shell", "", "", "p9"), Status::UnknownProfile);
        assert_eq!(s("overlay", "", "", "p1"), Status::Ok); // over a frozen app
        assert_eq!(s("shell", "", "", ""), Status::Ok);
        assert_eq!(s("locked", "", "", ""), Status::Ok);
        assert_eq!(s("app", "i1", STK, "p1"), Status::Ok);
    }

    #[test]
    fn a_refused_route_changes_nothing() {
        let mut r = router();
        r.add_pad(pad("a"), t0());
        r.take_notices();
        assert_eq!(
            r.route_app("app", "i1", STK, "p9", "xbox", SHELL, t0()),
            Status::UnknownProfile
        );
        assert_eq!(r.route(), Route::Shell);
        assert!(r.backend_mut().take().is_empty());
        assert!(r.take_notices().is_empty());
    }

    #[test]
    fn route_changes_are_announced_once() {
        let mut r = router();
        app(&mut r, "i1", STK, "p1");
        let n = r.take_notices();
        assert!(n.contains(&Notice::RouteChanged {
            route: "app".into(),
            instance: "i1".into()
        }));
        app(&mut r, "i1", STK, "p1");
        assert!(!r
            .take_notices()
            .iter()
            .any(|n| matches!(n, Notice::RouteChanged { .. })));
        assert_eq!(r.route_app_id(), STK);
    }

    // ---- navigation keys -------------------------------------------------------------------

    fn user_active(r: &mut Router<Fake>) -> usize {
        r.take_notices()
            .iter()
            .filter(|n| matches!(n, Notice::UserActive))
            .count()
    }

    #[test]
    fn pad_input_to_an_app_is_announced_as_activity_once_per_gap() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        app(&mut r, "i1", STK, "p1");
        let t = t0();
        r.take_notices();
        r.input_at(a, &[press(PadButton::South)], t);
        assert_eq!(user_active(&mut r), 1);
        r.input_at(a, &[press(PadButton::East)], t + Duration::from_secs(5));
        assert_eq!(user_active(&mut r), 0);
        r.input_at(a, &[press(PadButton::East)], t + Duration::from_secs(31));
        assert_eq!(user_active(&mut r), 1);
    }

    #[test]
    fn stick_noise_to_an_app_is_not_activity() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        app(&mut r, "i1", STK, "p1");
        r.take_notices();
        r.input_at(a, &[PadInput::Axis(PadAxis::LeftX, 500)], t0());
        assert_eq!(user_active(&mut r), 0);
    }

    #[test]
    fn input_outside_an_app_is_not_announced() {
        // The shell, the overlay and the lock screen get navigation keys, which the shell counts.
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        r.input_at(a, &[press(PadButton::South)], t0());
        assert_eq!(user_active(&mut r), 0);
    }

    #[test]
    fn the_shell_gets_navigation_keys() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        r.input(a, &[press(PadButton::South)]);
        assert_eq!(nav(&r.backend_mut().take()), vec![(NavKey::Accept, true)]);
    }

    #[test]
    fn no_navigation_key_while_an_app_has_the_focus_except_guide() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        // Seated (player 1), so it has a virtual pad and its Guide reaches the shell (RUY-38).
        sign_in(&mut r, a, "p1");
        app(&mut r, "i1", STK, "p1");
        r.backend_mut().take();
        r.input(a, &[press(PadButton::South), press(PadButton::DpadDown)]);
        r.input(a, &[PadInput::Axis(PadAxis::LeftX, STICK_MIN)]);
        r.input(a, &[press(PadButton::Guide)]);
        let calls = r.backend_mut().take();
        assert_eq!(nav(&calls), vec![(NavKey::Guide, true)]);
        // The game gets the pad (the control), but Guide is never forwarded to the virtual pad.
        let sent = writes(&calls);
        assert!(
            sent.iter()
                .any(|(_, e)| e.iter().any(|e| e.1 == code::BTN_SOUTH)),
            "{sent:?}"
        );
        for (_, events) in sent {
            assert!(!events.iter().any(|e| e.1 == code::BTN_MODE), "{events:?}");
        }
        r.input(a, &[release(PadButton::Guide)]);
        assert_eq!(nav(&r.backend_mut().take()), vec![(NavKey::Guide, false)]);
    }

    fn foreign(notices: &[Notice]) -> Vec<(String, &'static str)> {
        notices
            .iter()
            .filter_map(|n| match n {
                Notice::ForeignInput { device_id, kind } => Some((device_id.clone(), *kind)),
                _ => None,
            })
            .collect()
    }

    /// RUY-11, changed by RUY-38 (06 §11.3): before a sign-in any pad's Guide is the shell's;
    /// after it only player 1's, a seated player's Guide is `player-guide` and an unseated pad's
    /// `guide`. No virtual pad ever sees Guide: each seated one's "no BTN_MODE" is checked against
    /// its BTN_SOUTH; the unseated pad has none (the seat gate, RUY-122), so its game sees nothing.
    #[test]
    fn guide_reaches_the_shell_from_any_pad_before_a_sign_in_and_from_player_1_after_it() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        let b = r.add_pad(pad("b"), t0());
        let c = r.add_pad(pad("c"), t0());
        for pad_key in [a, b, c] {
            r.input(pad_key, &[press(PadButton::Guide)]);
            r.input(pad_key, &[release(PadButton::Guide)]);
            let calls = r.backend_mut().take();
            assert_eq!(
                nav(&calls),
                vec![(NavKey::Guide, true), (NavKey::Guide, false)],
                "before a sign-in"
            );
            assert!(foreign(&r.take_notices()).is_empty());
        }
        sign_in(&mut r, a, "p1");
        assert_eq!(join(&mut r, b, "p2"), 2);
        app(&mut r, "i1", STK, "p1");
        settle(&mut r);
        assert_eq!(phys_of(&r, c), None, "the unseated c has no virtual pad");
        r.backend_mut().take();
        r.take_notices();
        for (pad_key, id, shell, kind, game) in [
            (a, "a", true, None, true),
            (b, "b", false, Some("player-guide"), true),
            (c, "c", false, Some("guide"), false),
        ] {
            r.input(pad_key, &[press(PadButton::South), press(PadButton::Guide)]);
            let calls = r.backend_mut().take();
            let want: Vec<KeyEvent> = if shell {
                vec![(NavKey::Guide, true)]
            } else {
                Vec::new()
            };
            assert_eq!(nav(&calls), want, "{id}");
            let sent = writes(&calls);
            assert_eq!(
                sent.iter()
                    .any(|(_, e)| e.iter().any(|e| e.1 == code::BTN_SOUTH)),
                game,
                "{id}: the game gets the pad (seated pads only): {sent:?}"
            );
            for (_, events) in sent {
                assert!(!events.iter().any(|e| e.1 == code::BTN_MODE), "{events:?}");
            }
            let asked: Vec<(String, &str)> = kind.map(|k| (id.to_owned(), k)).into_iter().collect();
            assert_eq!(foreign(&r.take_notices()), asked, "{id}");
            r.input(
                pad_key,
                &[release(PadButton::Guide), release(PadButton::South)],
            );
            let calls = r.backend_mut().take();
            let want: Vec<KeyEvent> = if shell {
                vec![(NavKey::Guide, false)]
            } else {
                Vec::new()
            };
            assert_eq!(nav(&calls), want, "{id}");
            for (_, events) in writes(&calls) {
                assert!(!events.iter().any(|e| e.1 == code::BTN_MODE), "{events:?}");
            }
            assert!(
                foreign(&r.take_notices()).is_empty(),
                "a release asks nothing"
            );
        }
    }

    // ---- who drives the UI (06 §11.3, RUY-38) ----------------------------------------------

    /// Pads a and b; a signs p1 in, so it is player 1 and b is unseated.
    fn a_signed_in() -> (Router<Fake>, PadKey, PadKey) {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        let b = r.add_pad(pad("b"), t0());
        sign_in(&mut r, a, "p1");
        (r, a, b)
    }

    fn active_inputs(notices: &[Notice]) -> Vec<String> {
        notices
            .iter()
            .filter_map(|n| match n {
                Notice::ActiveInput { device_id, .. } => Some(device_id.clone()),
                _ => None,
            })
            .collect()
    }

    #[test]
    fn an_unseated_pads_press_navigates_nothing_and_asks_at_most_once_a_second() {
        let (mut r, _a, b) = a_signed_in();
        let t = t0();
        let down = [press(PadButton::DpadDown)];
        let up = [release(PadButton::DpadDown)];
        r.input_at(b, &down, t);
        assert!(nav(&r.backend_mut().take()).is_empty(), "no navigation key");
        let notices = r.take_notices();
        assert_eq!(foreign(&notices), vec![("b".to_owned(), "press")]);
        assert!(
            active_inputs(&notices).is_empty(),
            "b is not the active input"
        );
        r.input_at(b, &up, t + Duration::from_millis(100));
        assert!(
            foreign(&r.take_notices()).is_empty(),
            "a release asks nothing"
        );
        r.input_at(b, &down, t + Duration::from_millis(900));
        r.input_at(b, &up, t + Duration::from_millis(950));
        assert!(foreign(&r.take_notices()).is_empty(), "within a second");
        r.input_at(b, &[press(PadButton::South)], t + FOREIGN_PRESS_GAP);
        assert_eq!(foreign(&r.take_notices()), vec![("b".to_owned(), "press")]);
        assert!(nav(&r.backend_mut().take()).is_empty());
    }

    #[test]
    fn an_unseated_pads_stick_gives_nothing() {
        let (mut r, _a, b) = a_signed_in();
        r.input_at(b, &[PadInput::Axis(PadAxis::LeftX, STICK_MAX)], t0());
        r.input_at(b, &[PadInput::Axis(PadAxis::LeftY, STICK_MIN)], t0());
        r.input_at(b, &[PadInput::Axis(PadAxis::LeftX, 0)], t0());
        assert!(nav(&r.backend_mut().take()).is_empty());
        assert!(foreign(&r.take_notices()).is_empty(), "never for an axis");
    }

    #[test]
    fn an_unseated_pads_guide_asks_and_is_no_homepage() {
        let (mut r, _a, b) = a_signed_in();
        r.input_at(b, &[press(PadButton::Guide)], t0());
        r.input_at(b, &[release(PadButton::Guide)], t0());
        assert!(nav(&r.backend_mut().take()).is_empty(), "no KEY_HOMEPAGE");
        assert_eq!(foreign(&r.take_notices()), vec![("b".to_owned(), "guide")]);
    }

    #[test]
    fn player_1s_pad_navigates_and_asks_nothing() {
        let (mut r, a, _b) = a_signed_in();
        r.input_at(a, &[press(PadButton::DpadDown)], t0());
        r.input_at(a, &[press(PadButton::Guide)], t0());
        assert_eq!(
            nav(&r.backend_mut().take()),
            vec![(NavKey::Down, true), (NavKey::Guide, true)]
        );
        assert!(foreign(&r.take_notices()).is_empty());
    }

    #[test]
    fn a_seated_players_guide_is_player_guide_and_its_buttons_ask_nothing() {
        let (mut r, _a, b) = a_signed_in();
        assert_eq!(join(&mut r, b, "p2"), 2);
        r.take_notices();
        r.input_at(b, &[press(PadButton::DpadDown)], t0());
        assert!(
            foreign(&r.take_notices()).is_empty(),
            "a seated pad's press"
        );
        r.input_at(b, &[press(PadButton::Guide)], t0());
        assert!(nav(&r.backend_mut().take()).is_empty());
        assert_eq!(
            foreign(&r.take_notices()),
            vec![("b".to_owned(), "player-guide")]
        );
    }

    #[test]
    fn before_any_sign_in_every_pad_navigates_and_asks_nothing() {
        let mut r = router();
        let _a = r.add_pad(pad("a"), t0());
        let b = r.add_pad(pad("b"), t0());
        for route in ["shell", "locked"] {
            r.route_app(route, "", "", "", "", SHELL, t0());
            r.backend_mut().take();
            r.input_at(b, &[press(PadButton::DpadDown)], t0());
            r.input_at(b, &[release(PadButton::DpadDown)], t0());
            assert_eq!(
                nav(&r.backend_mut().take()),
                vec![(NavKey::Down, true), (NavKey::Down, false)],
                "{route}"
            );
            assert!(foreign(&r.take_notices()).is_empty(), "{route}");
        }
    }

    #[test]
    fn the_navigator_navigates_and_player_1_gives_nothing_not_even_guide() {
        let (mut r, a, b) = a_signed_in();
        assert_eq!(r.set_navigator("b", SHELL), Status::Ok);
        assert_eq!(
            active_inputs(&r.take_notices()),
            vec!["b".to_owned()],
            "announced at the call"
        );
        r.backend_mut().take();
        r.input_at(
            b,
            &[press(PadButton::DpadDown), press(PadButton::Guide)],
            t0(),
        );
        assert_eq!(
            nav(&r.backend_mut().take()),
            vec![(NavKey::Down, true), (NavKey::Guide, true)]
        );
        assert!(
            foreign(&r.take_notices()).is_empty(),
            "the navigator asks nothing"
        );
        r.input_at(a, &[press(PadButton::South), press(PadButton::Guide)], t0());
        assert!(
            nav(&r.backend_mut().take()).is_empty(),
            "player 1 is silent"
        );
        let notices = r.take_notices();
        assert!(foreign(&notices).is_empty(), "seat 1 asks nothing");
        assert!(
            active_inputs(&notices).is_empty(),
            "nor is it the active input"
        );
        // Cleared: a navigates again, b asks again.
        assert_eq!(r.set_navigator("", SHELL), Status::Ok);
        r.backend_mut().take();
        r.take_notices();
        r.input_at(a, &[release(PadButton::South)], t0());
        r.input_at(a, &[press(PadButton::DpadUp)], t0());
        assert_eq!(nav(&r.backend_mut().take()), vec![(NavKey::Up, true)]);
        r.input_at(b, &[press(PadButton::South)], t0() + FOREIGN_PRESS_GAP);
        assert!(nav(&r.backend_mut().take()).is_empty());
        assert_eq!(foreign(&r.take_notices()), vec![("b".to_owned(), "press")]);
    }

    #[test]
    fn the_navigators_confirm_choice_is_the_property_at_the_call() {
        let (mut r, _a, _b) = a_signed_in();
        assert_eq!(r.set_confirm_button("p1", "b", "east"), Status::Ok);
        r.take_notices();
        assert_eq!(r.set_navigator("b", SHELL), Status::Ok);
        assert_eq!(r.confirm_button(), "east");
        assert!(property_changed(&mut r));
    }

    #[test]
    fn a_key_player_1_held_is_released_when_the_navigator_is_set_and_back() {
        let (mut r, a, b) = a_signed_in();
        r.input_at(a, &[press(PadButton::DpadDown)], t0());
        assert_eq!(nav(&r.backend_mut().take()), vec![(NavKey::Down, true)]);
        assert_eq!(r.set_navigator("b", SHELL), Status::Ok);
        assert_eq!(
            nav(&r.backend_mut().take()),
            vec![(NavKey::Down, false)],
            "released at the call"
        );
        // The navigator holds a key; the clear lets it go, and a's late release sends nothing.
        r.input_at(b, &[press(PadButton::DpadLeft)], t0());
        r.backend_mut().take();
        assert_eq!(r.set_navigator("", SHELL), Status::Ok);
        assert_eq!(nav(&r.backend_mut().take()), vec![(NavKey::Left, false)]);
        r.input_at(a, &[release(PadButton::DpadDown)], t0());
        assert!(
            nav(&r.backend_mut().take()).is_empty(),
            "nothing released twice"
        );
    }

    #[test]
    fn a_held_key_is_released_when_player_1_moves_to_another_pad() {
        let (mut r, a, b) = a_signed_in();
        r.input_at(a, &[press(PadButton::DpadDown)], t0());
        r.backend_mut().take();
        join(&mut r, b, "p1");
        assert_eq!(nav(&r.backend_mut().take()), vec![(NavKey::Down, false)]);
        r.input_at(b, &[press(PadButton::DpadUp)], t0());
        assert_eq!(nav(&r.backend_mut().take()), vec![(NavKey::Up, true)]);
    }

    #[test]
    fn the_navigator_goes_with_its_pad_its_caller_and_a_profile_change() {
        const PROMPT: &str = ":1.9";
        for how in ["gone", "caller", "profile"] {
            let (mut r, a, b) = a_signed_in();
            assert_eq!(r.set_navigator("b", PROMPT), Status::Ok);
            let mut player1 = a;
            match how {
                "gone" => {
                    r.remove_pad_at(b, t0());
                }
                "caller" => r.caller_left(PROMPT, t0()),
                _ => {
                    // A Hub switch pressed on the navigator signs p2 in with it as player 1.
                    r.input_at(b, &[press(PadButton::South)], t0());
                    r.route_app("shell", "", "", "p2", "", SHELL, t0());
                    assert_eq!(r.players()[0].device_id, "b");
                    // a is unseated now and silent.
                    r.backend_mut().take();
                    r.input_at(a, &[press(PadButton::DpadUp)], t0());
                    assert!(nav(&r.backend_mut().take()).is_empty(), "{how}");
                    player1 = b;
                }
            }
            assert!(
                journal(&mut r)
                    .iter()
                    .any(|l| l.starts_with("navigator cleared")),
                "{how}"
            );
            r.backend_mut().take();
            r.input_at(player1, &[press(PadButton::DpadDown)], t0());
            assert_eq!(
                nav(&r.backend_mut().take()),
                vec![(NavKey::Down, true)],
                "{how}: player 1 navigates again"
            );
        }
    }

    #[test]
    fn set_navigator_answers_ok_not_allowed_or_unknown_device() {
        let mut r = router();
        let _a = r.add_pad(pad("a"), t0());
        assert_eq!(
            r.set_navigator("a", SHELL),
            Status::NotAllowed,
            "nobody signed in"
        );
        assert_eq!(
            r.set_navigator("", SHELL),
            Status::Ok,
            "clearing is always ok"
        );
        signed_in(&mut r, "p1");
        assert_eq!(r.set_navigator("zz", SHELL), Status::UnknownDevice);
        assert_eq!(r.set_navigator("Bad Id", SHELL), Status::UnknownDevice);
        assert_eq!(r.set_navigator("a", SHELL), Status::Ok);
        assert!(journal(&mut r).contains(&"navigator a".to_owned()));
    }

    /// RUY-122 (the gate on, RUY-38's interim fallback gone): seat 1 lost its pad for good (the
    /// hold ran out), and an unseated pad's press only asks (`ForeignInput` "press": the shell opens
    /// "Who's playing?"). Its "Join as player 1" (`JoinPlayer` with player 1's profile) makes it seat
    /// 1's pad: it navigates from then on, and back in the app its virtual pad is pad1.
    #[test]
    fn after_the_hold_a_pad_asks_and_its_join_as_player_1_takes_seat_1() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        let b = r.add_pad(pad("b"), t0());
        sign_in(&mut r, a, "p1");
        app(&mut r, "i1", STK, "p1");
        settle(&mut r);
        let t = t0();
        r.remove_pad_at(a, t);
        // The Hub opened over the game (the shell's lost-pad pause): the route is overlay.
        r.route_app("overlay", "i1", STK, "p1", "xbox", SHELL, t);
        r.tick(t + SEAT_HOLD + Duration::from_secs(1));
        assert_eq!(r.players()[0].device_id, "", "the hold ran out");
        r.backend_mut().take();
        r.take_notices();
        let later = t + SEAT_HOLD + Duration::from_secs(2);
        r.input_at(
            b,
            &[press(PadButton::South), release(PadButton::South)],
            later,
        );
        assert_eq!(r.players()[0].device_id, "", "a press takes no seat");
        assert!(nav(&r.backend_mut().take()).is_empty(), "nor navigates");
        assert_eq!(foreign(&r.take_notices()), vec![("b".to_owned(), "press")]);
        assert_eq!(join(&mut r, b, "p1"), 1, "Join as player 1");
        assert_eq!(seats_of(&r), vec![seat(1, "p1", "b")]);
        r.backend_mut().take();
        r.input_at(b, &[press(PadButton::South)], later);
        assert_eq!(
            nav(&r.backend_mut().take()),
            vec![(NavKey::Accept, true)],
            "b navigates"
        );
        assert!(foreign(&r.take_notices()).is_empty(), "and asks nothing");
        app(&mut r, "i1", STK, "p1");
        settle(&mut r);
        assert_eq!(phys_of(&r, b).as_deref(), Some("ruya-input/pad1"));
    }

    #[test]
    fn after_a_keyboard_sign_in_join_as_player_1_gives_seat_1_a_pad() {
        let mut r = router();
        let b = r.add_pad(pad("b"), t0());
        signed_in(&mut r, "p1");
        assert_eq!(r.players()[0].device_id, "");
        assert_eq!(join(&mut r, b, "p1"), 1);
        assert_eq!(r.players()[0].device_id, "b");
        r.backend_mut().take();
        r.input_at(b, &[press(PadButton::DpadDown)], t0());
        assert_eq!(nav(&r.backend_mut().take()), vec![(NavKey::Down, true)]);
    }

    /// A player in seat 2 who presses while seat 1 has no pad keeps their seat and asks nothing but
    /// with Guide (`player-guide`).
    #[test]
    fn a_seated_players_press_does_not_take_a_padless_seat_1() {
        let mut r = router();
        let b = r.add_pad(pad("b"), t0());
        signed_in(&mut r, "p1");
        assert_eq!(join(&mut r, b, "p2"), 2);
        r.backend_mut().take();
        r.take_notices();
        r.input_at(
            b,
            &[press(PadButton::South), release(PadButton::South)],
            t0(),
        );
        assert_eq!(
            seats_of(&r),
            vec![seat(1, "p1", ""), seat(2, "p2", "b")],
            "seat 1 stays padless, b stays player 2"
        );
        assert!(nav(&r.backend_mut().take()).is_empty(), "no navigation key");
        let notices = r.take_notices();
        assert!(players_signals(&notices).is_empty(), "no PlayersChanged");
        assert!(
            foreign(&notices).is_empty(),
            "a seated pad's press asks nothing"
        );
        r.input_at(b, &[press(PadButton::Guide)], t0());
        assert_eq!(
            foreign(&r.take_notices()),
            vec![("b".to_owned(), "player-guide")]
        );
    }

    /// The seat gate (RUY-122): a press takes no seat; the prompt's Join as player 1 (or, with
    /// RUY-628, its Move) is the path.
    #[test]
    fn gate_on_no_pad_takes_a_padless_seat_1() {
        // A keyboard sign-in.
        let mut r = router();
        let b = r.add_pad(pad("b"), t0());
        signed_in(&mut r, "p1");
        r.backend_mut().take();
        r.input_at(b, &[press(PadButton::DpadDown)], t0());
        assert_eq!(r.players()[0].device_id, "");
        assert!(nav(&r.backend_mut().take()).is_empty());
        assert_eq!(foreign(&r.take_notices()), vec![("b".to_owned(), "press")]);
        // A hold that ran out.
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        let b = r.add_pad(pad("b"), t0());
        sign_in(&mut r, a, "p1");
        let t = t0();
        r.remove_pad_at(a, t);
        r.tick(t + SEAT_HOLD + Duration::from_secs(1));
        assert_eq!(r.players()[0].device_id, "");
        r.backend_mut().take();
        r.input_at(b, &[press(PadButton::South)], t);
        assert_eq!(r.players()[0].device_id, "");
        assert!(nav(&r.backend_mut().take()).is_empty());
    }

    #[test]
    fn while_seat_1_is_held_no_pad_navigates() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        let b = r.add_pad(pad("b"), t0());
        let c = r.add_pad(pad("c"), t0());
        sign_in(&mut r, a, "p1");
        assert_eq!(join(&mut r, c, "p2"), 2);
        r.remove_pad_at(a, t0());
        assert!(r.players()[0].held_until.is_some(), "seat 1 is held");
        r.backend_mut().take();
        r.take_notices();
        for key in [b, c] {
            r.input_at(
                key,
                &[press(PadButton::DpadDown), press(PadButton::Guide)],
                t0(),
            );
        }
        assert!(nav(&r.backend_mut().take()).is_empty(), "only the keyboard");
        assert_eq!(
            foreign(&r.take_notices()),
            vec![("b".to_owned(), "guide"), ("c".to_owned(), "player-guide")]
        );
        // a back within the hold drives the shell again.
        let a = r.add_pad(pad("a"), t0());
        r.input_at(a, &[press(PadButton::DpadUp)], t0());
        assert_eq!(nav(&r.backend_mut().take()), vec![(NavKey::Up, true)]);
    }

    #[test]
    fn entering_an_app_releases_held_navigation_keys_once() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        r.input(a, &[press(PadButton::DpadDown), press(PadButton::South)]);
        r.backend_mut().take();
        app(&mut r, "i1", STK, "p1");
        assert_eq!(
            nav(&r.backend_mut().take()),
            vec![(NavKey::Down, false), (NavKey::Accept, false)]
        );
        // The release that follows in the app changes nothing on the keyboard.
        r.input(a, &[release(PadButton::DpadDown)]);
        assert!(nav(&r.backend_mut().take()).is_empty());
        // Back in the shell, a fresh press navigates once.
        r.route_app("shell", "", "", "p1", "", SHELL, t0());
        r.input(a, &[press(PadButton::DpadDown)]);
        assert_eq!(nav(&r.backend_mut().take()), vec![(NavKey::Down, true)]);
    }

    #[test]
    fn a_held_key_does_not_move_the_shell_again_after_the_app() {
        // Down held from inside the game through the switch back to the shell: no extra move.
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        app(&mut r, "i1", STK, "p1");
        r.input(a, &[press(PadButton::DpadDown)]);
        r.route_app("overlay", "i1", STK, "p1", "xbox", SHELL, t0());
        r.backend_mut().take();
        r.input(a, &[release(PadButton::DpadDown)]);
        assert!(nav(&r.backend_mut().take()).is_empty());
    }

    // ---- virtual pads ----------------------------------------------------------------------

    #[test]
    fn the_active_pad_becomes_pad1_and_is_created_first() {
        let creations = |calls: &[Call]| -> Vec<(PadKey, String)> {
            calls
                .iter()
                .filter_map(|c| match c {
                    Call::Create(k, s) => Some((*k, s.phys.clone())),
                    _ => None,
                })
                .collect()
        };
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        let b = r.add_pad(pad("b"), t0());
        let c = r.add_pad(pad("c"), t0());
        // The second pad in key order signs the profile in.
        r.input(b, &[press(PadButton::South)]);
        r.route_app("shell", "", "", "p1", "", SHELL, t0());
        // A later press on another pad does not move the profile's active controller.
        r.input(c, &[press(PadButton::South)]);
        // The others join (RUY-121): their seats are their numbers.
        assert_eq!(join(&mut r, c, "p3"), 2);
        assert_eq!(join(&mut r, a, "p2"), 3);
        r.backend_mut().take();
        app(&mut r, "i1", STK, "p1");
        settle(&mut r);
        assert_eq!(
            creations(&r.backend_mut().take()),
            vec![
                (b, "ruya-input/pad1".to_owned()),
                (c, "ruya-input/pad2".to_owned()),
                (a, "ruya-input/pad3".to_owned()),
            ]
        );
        // A pad plugged in during the app is not seated: no virtual pad until it joins, then the
        // number of its seat at once.
        let d = r.add_pad(pad("d"), t0());
        assert!(creations(&r.backend_mut().take()).is_empty());
        assert_eq!(join(&mut r, d, "p4"), 4);
        assert_eq!(
            creations(&r.backend_mut().take()),
            vec![(d, "ruya-input/pad4".to_owned())]
        );
        // No pad known at sign-in (the keyboard): seat 1 has no pad, so there is no pad1, and a
        // pad that joins gets its seat's number at once.
        let mut r = router();
        let _a = r.add_pad(pad("a"), t0());
        let b = r.add_pad(pad("b"), t0());
        r.backend_mut().take();
        app(&mut r, "i1", STK, "p1");
        settle(&mut r);
        assert!(creations(&r.backend_mut().take()).is_empty());
        assert_eq!(join(&mut r, b, "p2"), 2);
        assert_eq!(
            creations(&r.backend_mut().take()),
            vec![(b, "ruya-input/pad2".to_owned())]
        );
    }

    #[test]
    fn a_profile_switch_captures_the_pad_that_signed_the_new_profile_in() {
        let pad_of = |calls: &[Call], phys: &str| -> Option<PadKey> {
            calls.iter().find_map(|c| match c {
                Call::Create(k, s) if s.phys == phys => Some(*k),
                _ => None,
            })
        };
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        let b = r.add_pad(pad("b"), t0());
        r.input(a, &[press(PadButton::South)]);
        r.route_app("shell", "", "", "p1", "", SHELL, t0());
        r.backend_mut().take();
        app(&mut r, "i1", STK, "p1");
        assert_eq!(pad_of(&r.backend_mut().take(), "ruya-input/pad1"), Some(a));
        // Switch: lock, then b signs p2 in.
        r.route_app("locked", "", "", "", "", SHELL, t0());
        r.input(b, &[press(PadButton::South)]);
        r.route_app("shell", "", "", "p2", "", SHELL, t0());
        r.input(a, &[press(PadButton::South)]);
        r.backend_mut().take();
        app(&mut r, "i2", STK, "p2");
        assert_eq!(pad_of(&r.backend_mut().take(), "ruya-input/pad1"), Some(b));
    }

    fn pad1_of(calls: &[Call]) -> Option<PadKey> {
        calls.iter().find_map(|c| match c {
            Call::Create(k, s) if s.phys == "ruya-input/pad1" => Some(*k),
            _ => None,
        })
    }

    #[test]
    fn a_keyboard_sign_in_does_not_inherit_the_previous_profiles_pad() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        let b = r.add_pad(pad("b"), t0());
        // Pad b signs p1 in and is the last to press.
        r.input(b, &[press(PadButton::South)]);
        r.route_app("shell", "", "", "p1", "", SHELL, t0());
        // Lock; p2 signs in from the keyboard: no pad pressed since the change.
        r.route_app("locked", "", "", "", "", SHELL, t0());
        r.route_app("shell", "", "", "p2", "", SHELL, t0());
        r.backend_mut().take();
        app(&mut r, "i2", STK, "p2");
        // Seat 1 has no pad (RUY-121): neither b (p1's) nor a gets a virtual pad.
        assert_eq!(r.players()[0].device_id, "");
        assert!(created(&r.backend_mut().take()).is_empty());
        let _ = a;
    }

    #[test]
    fn a_pad_sign_in_makes_that_pad_pad1() {
        let mut r = router();
        let _a = r.add_pad(pad("a"), t0());
        let b = r.add_pad(pad("b"), t0());
        r.route_app("locked", "", "", "", "", SHELL, t0());
        r.input(b, &[press(PadButton::South)]);
        r.route_app("shell", "", "", "p1", "", SHELL, t0());
        r.backend_mut().take();
        app(&mut r, "i1", STK, "p1");
        assert_eq!(pad1_of(&r.backend_mut().take()), Some(b));
    }

    #[test]
    fn a_hub_switch_pressed_on_a_pad_makes_that_pad_pad1() {
        let mut r = router();
        let _a = r.add_pad(pad("a"), t0());
        let b = r.add_pad(pad("b"), t0());
        let c = r.add_pad(pad("c"), t0());
        r.input(b, &[press(PadButton::South)]);
        r.route_app("shell", "", "", "p1", "", SHELL, t0());
        // In the Hub, pad c presses Switch profile: p1 goes straight to p2. Since RUY-38 only a
        // pad that navigates can: c drives the prompt (SetNavigator).
        assert_eq!(r.set_navigator("c", SHELL), Status::Ok);
        r.input(c, &[press(PadButton::South)]);
        r.route_app("shell", "", "", "p2", "", SHELL, t0());
        r.backend_mut().take();
        app(&mut r, "i2", STK, "p2");
        assert_eq!(pad1_of(&r.backend_mut().take()), Some(c));
    }

    /// RUY-38: a pad that does not navigate presses nothing in the shell, so its press does not
    /// make it the next profile's seat 1 either; player 1's pad does.
    #[test]
    fn a_press_of_a_pad_that_does_not_navigate_signs_nobody_in() {
        let mut r = router();
        let b = r.add_pad(pad("b"), t0());
        let c = r.add_pad(pad("c"), t0());
        r.input(b, &[press(PadButton::South), release(PadButton::South)]);
        r.route_app("shell", "", "", "p1", "", SHELL, t0());
        // Player 1 (b) presses Switch; c presses after it, which changes nothing.
        r.input(b, &[press(PadButton::South), release(PadButton::South)]);
        r.input(c, &[press(PadButton::South), release(PadButton::South)]);
        r.route_app("shell", "", "", "p2", "", SHELL, t0());
        assert_eq!(r.players()[0].device_id, "b");
    }

    #[test]
    fn a_virtual_pad_per_pad_exists_only_in_app() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        let b = r.add_pad(pad("b"), t0());
        assert!(created(&r.backend_mut().take()).is_empty());
        sign_in(&mut r, a, "p1");
        join(&mut r, b, "p2");
        r.route_app("overlay", "", "", "p1", "", SHELL, t0());
        assert!(created(&r.backend_mut().take()).is_empty());
        app(&mut r, "i1", STK, "p1");
        settle(&mut r);
        let specs = created(&r.backend_mut().take());
        assert_eq!(
            specs,
            vec![
                VirtualSpec {
                    phys: "ruya-input/pad1".into(),
                    rumble: true,
                    made: Made::Xbox360,
                },
                VirtualSpec {
                    phys: "ruya-input/pad2".into(),
                    rumble: true,
                    made: Made::Xbox360,
                },
            ]
        );
    }

    #[test]
    fn a_pad_press_reaches_the_virtual_pad_only_while_the_app_has_the_focus() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        r.input(a, &[press(PadButton::South), release(PadButton::South)]);
        assert!(writes(&r.backend_mut().take()).is_empty());
        app(&mut r, "i1", STK, "p1");
        r.backend_mut().take();
        r.input(a, &[press(PadButton::South)]);
        assert_eq!(
            writes(&r.backend_mut().take()),
            vec![(1, vec![(code::EV_KEY, code::BTN_SOUTH, 1)])]
        );
        r.input(a, &[release(PadButton::South)]);
        r.route_app("overlay", "i1", STK, "p1", "xbox", SHELL, t0());
        r.backend_mut().take();
        r.input(
            a,
            &[
                press(PadButton::South),
                PadInput::Axis(PadAxis::LeftX, 9000),
            ],
        );
        assert!(writes(&r.backend_mut().take()).is_empty());
    }

    #[test]
    fn the_overlay_sends_neutral_once() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        sign_in(&mut r, a, "p1");
        app(&mut r, "i1", STK, "p1");
        r.input(
            a,
            &[
                press(PadButton::East),
                PadInput::Axis(PadAxis::RightTrigger, TRIGGER_MAX),
            ],
        );
        r.backend_mut().take();
        r.route_app("overlay", "i1", STK, "p1", "xbox", SHELL, t0());
        let calls = r.backend_mut().take();
        assert_eq!(
            writes(&calls),
            vec![(
                1,
                vec![
                    (code::EV_KEY, code::BTN_EAST, 0),
                    (code::EV_ABS, code::ABS_RZ, 0)
                ]
            )]
        );
        assert!(destroyed(&calls).is_empty(), "the overlay keeps the pads");
        // Again: nothing more to send.
        r.route_app("overlay", "i1", STK, "p1", "xbox", SHELL, t0());
        assert!(writes(&r.backend_mut().take()).is_empty());
    }

    #[test]
    fn a_press_held_through_the_overlay_does_not_reach_the_app() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        sign_in(&mut r, a, "p1");
        app(&mut r, "i1", STK, "p1");
        r.route_app("overlay", "i1", STK, "p1", "xbox", SHELL, t0());
        // A closes the overlay ("Resume") and is still down when the app is back in front.
        r.input(a, &[press(PadButton::South)]);
        r.input(a, &[PadInput::Axis(PadAxis::LeftTrigger, TRIGGER_MAX)]);
        app(&mut r, "i1", STK, "p1");
        r.backend_mut().take();
        r.input(a, &[PadInput::Axis(PadAxis::LeftTrigger, TRIGGER_MAX - 5)]);
        r.input(a, &[release(PadButton::South)]);
        assert!(writes(&r.backend_mut().take()).is_empty());
        // The next press is the app's.
        r.input(a, &[press(PadButton::South)]);
        r.input(a, &[PadInput::Axis(PadAxis::LeftTrigger, 0)]);
        r.input(a, &[PadInput::Axis(PadAxis::LeftTrigger, TRIGGER_MAX)]);
        assert_eq!(
            writes(&r.backend_mut().take()),
            vec![
                (1, vec![(code::EV_KEY, code::BTN_SOUTH, 1)]),
                (1, vec![(code::EV_ABS, code::ABS_Z, 255)])
            ]
        );
    }

    #[test]
    fn lock_switch_run_end_and_an_overlay_naming_no_app_destroy_the_virtual_pads() {
        // Lock.
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        sign_in(&mut r, a, "p1");
        app(&mut r, "i1", STK, "p1");
        r.backend_mut().take();
        r.route_app("locked", "", "", "", "", SHELL, t0());
        assert_eq!(destroyed(&r.backend_mut().take()), vec![1]);
        // Profile switch: p1's pad goes, p2 gets a new one (a signs each in, RUY-121).
        tap(&mut r, a);
        app(&mut r, "i1", STK, "p1");
        r.backend_mut().take();
        tap(&mut r, a);
        app(&mut r, "i9", STK, "p2");
        let calls = r.backend_mut().take();
        assert_eq!(destroyed(&calls), vec![2]);
        assert_eq!(created(&calls).len(), 1);
        // Another app of the same profile: the first app's descriptor must go dead too.
        app(&mut r, "i10", RACER, "p2");
        assert_eq!(destroyed(&r.backend_mut().take()), vec![3]);
        // Run end: the shell is in front.
        r.route_app("shell", "", "", "p2", "", SHELL, t0());
        assert_eq!(destroyed(&r.backend_mut().take()), vec![4]);
        // An overlay that names no app (the shell sent it over a frozen game before RUY-541):
        // nobody owns the pads, so they go.
        app(&mut r, "i11", RACER, "p2");
        r.backend_mut().take();
        r.route_app("overlay", "", "", "p2", "", SHELL, t0());
        assert_eq!(destroyed(&r.backend_mut().take()), vec![5]);
        // Back in the app: fresh pads.
        app(&mut r, "i11", RACER, "p2");
        assert_eq!(created(&r.backend_mut().take()).len(), 1);
    }

    /// The journal lines that say a virtual pad was made or destroyed.
    fn pad_lines(r: &mut Router<Fake>) -> Vec<String> {
        journal(r)
            .into_iter()
            .filter(|l| l.contains(" created for ") || l.ends_with(" destroyed"))
            .collect()
    }

    /// The journal lines about the first input forwarded to a virtual pad (RUY-602).
    fn first_input_lines(r: &mut Router<Fake>) -> Vec<String> {
        journal(r)
            .into_iter()
            .filter(|l| l.starts_with("first input forwarded"))
            .collect()
    }

    #[test]
    fn the_first_forwarded_input_is_journalled_once_per_pad_and_route() {
        let ms = Duration::from_millis;
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        let b = r.add_pad(pad("b"), t0());
        sign_in(&mut r, a, "p1");
        join(&mut r, b, "p2");
        let t = t0();
        r.route_app("app", "i1", STK, "p1", "xbox", SHELL, t);
        // Guide and a button held at the entry are not forwarded: no line for them.
        r.input_at(
            a,
            &[press(PadButton::Guide), release(PadButton::Guide)],
            t + ms(10),
        );
        assert!(first_input_lines(&mut r).is_empty());
        r.input_at(a, &[press(PadButton::South)], t + ms(20));
        r.input_at(
            a,
            &[release(PadButton::South), press(PadButton::East)],
            t + ms(30),
        );
        r.input_at(a, &[release(PadButton::East)], t + ms(40));
        // Pad b gets its own line; its later batches none.
        r.input_at(b, &[PadInput::Axis(PadAxis::LeftX, 20000)], t + ms(250));
        r.input_at(b, &[PadInput::Axis(PadAxis::LeftX, 0)], t + ms(260));
        assert_eq!(
            first_input_lines(&mut r),
            vec![
                "first input forwarded to pad1 (instance i1, 20 ms after the route)",
                "first input forwarded to pad2 (instance i1, 250 ms after the route)",
            ]
        );
        // A new route entry starts over.
        let t2 = t + ms(1000);
        r.route_app("app", "i2", STK, "p1", "xbox", SHELL, t2);
        r.input_at(a, &[press(PadButton::South)], t2 + ms(5));
        r.input_at(a, &[release(PadButton::South)], t2 + ms(6));
        assert_eq!(
            first_input_lines(&mut r),
            vec!["first input forwarded to pad1 (instance i2, 5 ms after the route)"]
        );
        // The Hub and back (a Thaw) starts over too; a button held at the Thaw does not count.
        r.route_app("overlay", "i2", STK, "p1", "xbox", SHELL, t2 + ms(100));
        let t3 = t2 + ms(500);
        r.input_at(a, &[press(PadButton::North)], t3 - ms(100));
        r.route_app("app", "i2", STK, "p1", "xbox", SHELL, t3);
        r.input_at(a, &[release(PadButton::North)], t3 + ms(1));
        assert!(first_input_lines(&mut r).is_empty());
        r.input_at(a, &[press(PadButton::West)], t3 + ms(7));
        assert_eq!(
            first_input_lines(&mut r),
            vec!["first input forwarded to pad1 (instance i2, 7 ms after the route)"]
        );
    }

    #[test]
    fn the_first_input_line_names_no_button_or_axis() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        sign_in(&mut r, a, "p1");
        let t = t0();
        r.route_app("app", "i1", STK, "p1", "xbox", SHELL, t);
        r.input_at(
            a,
            &[
                press(PadButton::South),
                PadInput::Axis(PadAxis::RightX, 30000),
            ],
            t + Duration::from_millis(3),
        );
        assert_eq!(
            first_input_lines(&mut r),
            vec!["first input forwarded to pad1 (instance i1, 3 ms after the route)"]
        );
    }

    #[test]
    fn a_hub_freeze_keeps_the_same_virtual_pads_through_overlay_and_back() {
        // RUY-541: the Hub over the game, frozen, sends the overlay with the game's instance.
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        let b = r.add_pad(pad("b"), t0());
        sign_in(&mut r, a, "p1");
        join(&mut r, b, "p2");
        app(&mut r, "i1", STK, "p1");
        settle(&mut r);
        let sysnames = |r: &Router<Fake>| -> Vec<String> {
            r.pads
                .values()
                .filter_map(|p| p.virt.as_ref().map(sysname_of))
                .collect()
        };
        let before = sysnames(&r);
        assert_eq!(before.len(), 2, "both pads have a virtual pad");
        r.input(a, &[press(PadButton::South)]);
        r.backend_mut().take();
        r.take_notices();
        r.route_app("overlay", "i1", STK, "p1", "xbox", SHELL, t0());
        // Under the overlay (the game frozen): the one neutral frame, then nothing is written.
        assert_eq!(
            writes(&r.backend_mut().take()),
            vec![(1, vec![(code::EV_KEY, code::BTN_SOUTH, 0)])]
        );
        r.input(a, &[release(PadButton::South), press(PadButton::East)]);
        r.input(b, &[PadInput::Axis(PadAxis::LeftX, 20000)]);
        // A pad that connects and joins under the overlay gets no virtual pad yet.
        let c = r.add_pad(pad("c"), t0());
        join(&mut r, c, "p3");
        let calls = r.backend_mut().take();
        assert!(writes(&calls).is_empty(), "nothing reaches a frozen game");
        assert!(created(&calls).is_empty());
        // The Thaw: the same devices, nothing destroyed or made for a and b.
        app(&mut r, "i1", STK, "p1");
        let calls = r.backend_mut().take();
        assert!(destroyed(&calls).is_empty(), "{calls:?}");
        assert_eq!(
            created(&calls),
            vec![VirtualSpec {
                phys: "ruya-input/pad3".into(),
                rumble: true,
                made: Made::Xbox360,
            }],
            "only the pad that joined under the overlay is made"
        );
        assert_eq!(
            pad_lines(&mut r),
            vec!["virtual pad ruya-input/pad3 created for ruya-p1 (c)"]
        );
        let after: Vec<String> = sysnames(&r).into_iter().take(2).collect();
        assert_eq!(after, before, "the same event nodes");
        // What is held at the Thaw is masked until it is let go.
        r.input(a, &[PadInput::Axis(PadAxis::LeftX, 0)]);
        r.input(b, &[PadInput::Axis(PadAxis::LeftX, 21000)]);
        r.input(a, &[release(PadButton::East)]);
        assert!(
            writes(&r.backend_mut().take()).is_empty(),
            "held buttons stay masked"
        );
        r.input(a, &[press(PadButton::South)]);
        assert_eq!(
            writes(&r.backend_mut().take()),
            vec![(1, vec![(code::EV_KEY, code::BTN_SOUTH, 1)])]
        );
        let _ = c;
    }

    #[test]
    fn lock_and_a_profile_switch_still_make_new_pads_after_the_app() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        sign_in(&mut r, a, "p1");
        app(&mut r, "i1", STK, "p1");
        r.take_notices();
        // app -> locked -> app: destroyed and made again.
        r.route_app("locked", "", "", "", "", SHELL, t0());
        tap(&mut r, a);
        app(&mut r, "i1", STK, "p1");
        assert_eq!(
            pad_lines(&mut r),
            vec![
                "virtual pad ruya-input/pad1 destroyed",
                "virtual pad ruya-input/pad1 created for ruya-p1 (a)"
            ]
        );
        assert_eq!(destroyed(&r.backend_mut().take()), vec![1]);
        // app -> another profile -> app: p1's pad goes and p2 gets a new one.
        tap(&mut r, a);
        r.route_app("shell", "", "", "p2", "", SHELL, t0());
        app(&mut r, "i1", STK, "p2");
        assert_eq!(
            pad_lines(&mut r),
            vec![
                "virtual pad ruya-input/pad1 destroyed",
                "virtual pad ruya-input/pad1 created for ruya-p2 (a)"
            ]
        );
        assert_eq!(destroyed(&r.backend_mut().take()), vec![2]);
        // An overlay of the same instance but under the old profile is not the owner: destroyed.
        r.route_app("overlay", "i1", STK, "p1", "xbox", SHELL, t0());
        assert_eq!(destroyed(&r.backend_mut().take()), vec![3]);
    }

    /// The order of the creations (pad key) and the pad nodes' ACL writes (node) in `calls`; the
    /// ACL of `/dev/uinput` follows the profile (RUY-1063), not a pad: `uinput_writes` has it.
    fn order(calls: &[Call]) -> Vec<String> {
        calls
            .iter()
            .filter_map(|c| match c {
                Call::Create(k, s) => Some(format!("create {k} {}", s.phys)),
                Call::WriteAcl(node) if node != UINPUT_NODE => Some(format!("acl {node}")),
                _ => None,
            })
            .collect()
    }

    /// The pad nodes' ACLs: every node but `/dev/uinput`.
    fn pad_acls(r: &mut Router<Fake>) -> Vec<String> {
        let mut nodes: Vec<String> = r
            .backend()
            .acls
            .keys()
            .filter(|n| n.as_str() != UINPUT_NODE)
            .cloned()
            .collect();
        nodes.sort();
        nodes
    }

    /// The calls without the writes of `/dev/uinput`'s ACL.
    fn pad_calls(calls: Vec<Call>) -> Vec<Call> {
        calls
            .into_iter()
            .filter(|c| c != &Call::WriteAcl(UINPUT_NODE.into()))
            .collect()
    }

    /// A udev event on the node `devname` of the input device `sysname`.
    fn udev_node(action: &str, sysname: &str, devname: &str) -> UdevEvent {
        UdevEvent {
            devname: devname.into(),
            ..udev(action, sysname)
        }
    }

    #[test]
    fn every_seated_pad_is_made_at_once_and_opened_only_after_pad1() {
        // RUY-681: on `app` every seated pad's virtual pad is made at once, pad1 first (RUY-540);
        // the others' first ACL waits until pad1's is set (RUY-541), so pad1 is the first pad an
        // app can open.
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        let b = r.add_pad(pad("b"), t0());
        let c = r.add_pad(pad("c"), t0());
        r.input(b, &[press(PadButton::South)]);
        r.route_app("shell", "", "", "p1", "", SHELL, t0());
        join(&mut r, a, "p2");
        join(&mut r, c, "p3");
        r.backend_mut().take();
        app(&mut r, "i1", STK, "p1");
        assert_eq!(
            order(&r.backend_mut().take()),
            vec![
                format!("create {b} ruya-input/pad1"),
                format!("create {a} ruya-input/pad2"),
                format!("create {c} ruya-input/pad3"),
            ]
        );
        // pad2's and pad3's udev events come first: neither is opened before pad1.
        r.udev_event(&udev_node("add", "input102", "/dev/input/event22"));
        r.udev_event(&udev_node("add", "input103", "/dev/input/event23"));
        assert!(order(&r.backend_mut().take()).is_empty());
        // A pad that joins while pad1 is not ready is made at once and waits too.
        let d = r.add_pad(pad("d"), t0());
        join(&mut r, d, "p4");
        assert_eq!(
            order(&r.backend_mut().take()),
            vec![format!("create {d} ruya-input/pad4")]
        );
        r.udev_event(&udev_node("add", "input104", "/dev/input/event24"));
        r.udev_event(&udev_node("add", "input101", "/dev/input/event21"));
        assert_eq!(
            order(&r.backend_mut().take()),
            vec![
                "acl /dev/input/event21",
                "acl /dev/input/event22",
                "acl /dev/input/event23",
                "acl /dev/input/event24",
            ]
        );
        let lines = journal(&mut r);
        let ready = |n: u32| {
            lines
                .iter()
                .position(|l| l.starts_with(&format!("virtual pad ruya-input/pad{n} ready")))
        };
        assert!(ready(1).is_some() && ready(1) < ready(2), "{lines:?}");
        assert!(r.devices().iter().all(|d| d.routed));
        // pad2's own ACL does not hold anything back; a pad that joins now is made and opened at
        // once, with the number of the seat it takes (seat 3, which c left).
        assert_eq!(r.leave_player(3, t0()), Status::Ok);
        let e = r.add_pad(pad("e"), t0());
        assert_eq!(join(&mut r, e, "p5"), 3);
        r.udev_event(&udev_node("add", "input105", "/dev/input/event25"));
        assert_eq!(
            order(&r.backend_mut().take()),
            vec![
                format!("create {e} ruya-input/pad3"),
                "acl /dev/input/event25".to_owned()
            ]
        );

        // No udev event: the others' ACLs follow pad1's fallback, also when its ACL write fails.
        let mut r = router();
        let start = t0();
        let a = r.add_pad(pad("a"), start);
        let b = r.add_pad(pad("b"), start);
        sign_in(&mut r, a, "p1");
        join(&mut r, b, "p2");
        assert_eq!(
            r.route_app("app", "i1", STK, "p1", "xbox", SHELL, start),
            Status::Ok
        );
        assert_eq!(
            order(&r.backend_mut().take()),
            vec![
                format!("create {a} ruya-input/pad1"),
                format!("create {b} ruya-input/pad2")
            ]
        );
        r.take_notices();
        r.backend_mut().acl_fails = true;
        r.tick(start + UDEV_FALLBACK / 2);
        assert!(journal(&mut r).is_empty(), "nothing before the fallback");
        r.tick(start + UDEV_FALLBACK);
        let tried: Vec<String> = journal(&mut r)
            .into_iter()
            .filter(|l| l.starts_with("setting the ACL of"))
            .map(|l| l.split(' ').nth(4).unwrap_or_default().to_owned())
            .collect();
        assert_eq!(tried, vec!["ruya-input/pad1", "ruya-input/pad2"]);

        // pad1 vanishes before it is ready: the others' ACLs are set at once (seat 1 is held,
        // with no pad, so no pad1 holds them back).
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        let b = r.add_pad(pad("b"), t0());
        let c = r.add_pad(pad("c"), t0());
        sign_in(&mut r, a, "p1");
        join(&mut r, b, "p2");
        join(&mut r, c, "p3");
        app(&mut r, "i1", STK, "p1");
        r.udev_event(&udev_node("add", "input103", "/dev/input/event23"));
        r.udev_event(&udev_node("add", "input102", "/dev/input/event22"));
        r.backend_mut().take();
        r.remove_pad(a);
        assert_eq!(
            order(&r.backend_mut().take()),
            vec!["acl /dev/input/event22", "acl /dev/input/event23"]
        );
    }

    #[test]
    fn fallbacks_due_together_set_pad1s_acl_first_whatever_the_keys() {
        // a has the lower key but joins as player 2; b signs in, so pad1 is on the higher key.
        let mut r = router();
        let start = t0();
        let a = r.add_pad(pad("a"), start);
        let b = r.add_pad(pad("b"), start);
        sign_in(&mut r, b, "p1");
        join(&mut r, a, "p2");
        assert_eq!(
            r.route_app("app", "i1", STK, "p1", "xbox", SHELL, start),
            Status::Ok
        );
        assert_eq!(
            order(&r.backend_mut().take()),
            vec![
                format!("create {b} ruya-input/pad1"),
                format!("create {a} ruya-input/pad2")
            ]
        );
        // No udev event at all: both fallbacks come due on one tick, pad1's ACL first.
        r.tick(start + UDEV_FALLBACK);
        assert_eq!(
            order(&r.backend_mut().take()),
            vec![
                "acl /dev/input/event-input101",
                "acl /dev/input/event-input102"
            ]
        );
    }

    #[test]
    fn a_lock_while_acls_wait_for_pad1_leaves_nothing_for_the_next_profile() {
        // p1's app: b is pad1, a and c are made with it and wait for its ACL.
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        let b = r.add_pad(pad("b"), t0());
        let c = r.add_pad(pad("c"), t0());
        r.input(b, &[press(PadButton::South)]);
        r.route_app("shell", "", "", "p1", "", SHELL, t0());
        join(&mut r, a, "p2");
        join(&mut r, c, "p3");
        app(&mut r, "i1", STK, "p1");
        r.udev_event(&udev_node("add", "input102", "/dev/input/event22"));
        assert_eq!(
            order(&r.backend_mut().take()),
            vec![
                format!("create {b} ruya-input/pad1"),
                format!("create {a} ruya-input/pad2"),
                format!("create {c} ruya-input/pad3"),
            ]
        );
        // Locked before pad1 is ready; c signs p2 in, and p2's app makes c pad1 first: what p1's
        // app left waiting (a's ACL) is gone with its pads.
        r.route_app("locked", "", "", "", "", SHELL, t0());
        let mut gone = destroyed(&r.backend_mut().take());
        gone.sort_unstable();
        assert_eq!(gone, vec![1, 2, 3]);
        r.input(c, &[press(PadButton::South)]);
        r.route_app("shell", "", "", "p2", "", SHELL, t0());
        // The lock emptied the seats: only b joins p2's session (RUY-121).
        assert_eq!(join(&mut r, b, "p1"), 2);
        r.backend_mut().take();
        app(&mut r, "i2", STK, "p2");
        assert_eq!(
            order(&r.backend_mut().take()),
            vec![
                format!("create {c} ruya-input/pad1"),
                format!("create {b} ruya-input/pad2")
            ],
            "a, unseated now, is not made"
        );
        // pad1's udev event sets its ACL alone: pad2 waits for its own event, not a's old one.
        r.udev_event(&udev_node("add", "input104", "/dev/input/event24"));
        assert_eq!(
            order(&r.backend_mut().take()),
            vec!["acl /dev/input/event24"]
        );
        let _ = a;
    }

    #[test]
    fn another_profile_never_inherits_a_pad_even_with_the_same_instance() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        sign_in(&mut r, a, "p1");
        app(&mut r, "i1", STK, "p1");
        r.udev_event(&udev("add", "input101"));
        r.backend_mut().take();
        tap(&mut r, a);
        app(&mut r, "i1", STK, "p2");
        let calls = r.backend_mut().take();
        assert_eq!(destroyed(&calls), vec![1]);
        assert_eq!(created(&calls).len(), 1);
        // Back to p1's overlay with p2's pads: the profile differs, so they go too.
        r.route_app("overlay", "i1", STK, "p1", "xbox", SHELL, t0());
        assert_eq!(destroyed(&r.backend_mut().take()), vec![2]);
    }

    #[test]
    fn nothing_is_written_to_a_destroyed_pad() {
        // The fake asserts on a write to a destroyed id; drive input around every destroy.
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        sign_in(&mut r, a, "p1");
        app(&mut r, "i1", STK, "p1");
        r.input(a, &[press(PadButton::South)]);
        r.route_app("locked", "", "", "", "", SHELL, t0());
        r.input(a, &[release(PadButton::South), press(PadButton::North)]);
        let calls = r.backend_mut().take();
        assert!(writes(&calls)
            .iter()
            .all(|(id, _)| *id == 1 && calls.contains(&Call::Destroy(1))));
        assert!(writes(&calls).len() == 1, "only the press before the lock");
    }

    #[test]
    fn a_vanished_pad_keeps_its_virtual_pad_until_the_game_ends() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        let b = r.add_pad(pad("b"), t0());
        sign_in(&mut r, a, "p1");
        join(&mut r, b, "p2");
        app(&mut r, "i1", STK, "p1");
        settle(&mut r);
        r.backend_mut().take();
        r.take_notices();
        // A seated pad's virtual pad stays through the hold (RUY-627) and after it (RUY-681).
        let t = t0();
        r.remove_pad_at(a, t);
        assert!(destroyed(&r.backend_mut().take()).is_empty(), "held");
        assert!(r.take_notices().contains(&Notice::DeviceRemoved {
            id: "a".into(),
            instance: "a#1".into()
        }));
        r.tick(t + SEAT_HOLD);
        assert!(destroyed(&r.backend_mut().take()).is_empty(), "quiet");
        // Player 1 moves to a pad connected while the app is in front: it gets the same pad1.
        let c = r.add_pad(pad("c"), t0());
        assert!(created(&r.backend_mut().take()).is_empty());
        assert_eq!(join(&mut r, c, "p1"), 1);
        assert_eq!(phys_of(&r, c).as_deref(), Some("ruya-input/pad1"));
        assert_eq!(virtual_id(&r, c), Some(1));
        assert!(created(&r.backend_mut().take()).is_empty());
        assert_eq!(r.devices().len(), 2);
        // The game ends (Home, no game held): pad1 and pad2 go with it.
        r.route_app("shell", "", "", "p1", "", SHELL, t0());
        let mut gone = destroyed(&r.backend_mut().take());
        gone.sort_unstable();
        assert_eq!(gone, vec![1, 2]);
        let _ = b;
    }

    #[test]
    fn a_device_record_carries_the_pads_model() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        let _ = a;
        assert_eq!(r.devices()[0].model, "dualsense");
    }

    #[test]
    fn a_vanished_pad_releases_its_navigation_keys() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        r.input(a, &[press(PadButton::DpadDown)]);
        r.backend_mut().take();
        assert_eq!(r.remove_pad(a), vec![NavKey::Down]);
        assert_eq!(nav(&r.backend_mut().take()), vec![(NavKey::Down, false)]);
    }

    // ---- the ACL ---------------------------------------------------------------------------

    #[test]
    fn the_acl_names_the_profile_user_after_udev_and_then_the_pad_is_routed() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        sign_in(&mut r, a, "p1");
        app(&mut r, "i1", STK, "p1");
        assert!(!r.devices()[0].routed, "not announced before udev");
        r.take_notices();
        r.udev_event(&udev("add", "input101"));
        let acl = r.backend_mut().acls["/dev/input/event17"].clone();
        assert!(acl::is_only_user(&acl, P1_UID));
        assert!(r.devices()[0].routed);
        let n = r.take_notices();
        assert!(n
            .iter()
            .any(|n| matches!(n, Notice::DeviceChanged(d) if d.routed)));
        assert!(n
            .iter()
            .any(|n| matches!(n, Notice::Journal(l) if l.contains("ready for ruya-p1"))));
    }

    #[test]
    fn an_acl_wiped_by_a_change_event_is_reasserted() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        sign_in(&mut r, a, "p1");
        app(&mut r, "i1", STK, "p1");
        r.udev_event(&udev("add", "input101"));
        r.backend_mut().take();
        // logind's uaccess builtin on a `change`: the seat user only.
        r.backend_mut()
            .acls
            .insert("/dev/input/event17".into(), acl::only_user(990));
        r.udev_event(&udev("change", "input101"));
        assert!(acl::is_only_user(
            &r.backend_mut().acls["/dev/input/event17"],
            P1_UID
        ));
        assert!(journal(&mut r).iter().any(|l| l.contains("re-asserted")));
        // An event that left the ACL alone writes nothing.
        r.backend_mut().take();
        r.udev_event(&udev("change", "input101"));
        assert!(r.backend_mut().take().is_empty());
    }

    #[test]
    fn the_acl_target_follows_the_profile_switch() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        sign_in(&mut r, a, "p1");
        app(&mut r, "i1", STK, "p1");
        r.udev_event(&udev("add", "input101"));
        tap(&mut r, a);
        app(&mut r, "i2", STK, "p2");
        // The new pad (input102) is p2's; an event on p1's old node gives p1 nothing (the device
        // is gone and no longer ours: since RUY-1063 it would be a foreign device, never p1's
        // within the 2 s after the switch).
        r.backend_mut().acls.clear();
        r.udev_event(&udev("change", "input101"));
        assert!(r.backend().acls.values().all(|a| !acl::named_users(a)
            .unwrap_or_default()
            .contains(&(P1_UID, 6))));
        assert!(!r.devices()[0].routed);
        r.udev_event(&udev("add", "input102"));
        assert!(acl::is_only_user(
            &r.backend_mut().acls["/dev/input/event17"],
            P2_UID
        ));
    }

    #[test]
    fn udev_events_of_other_devices_are_ignored() {
        let mut r = router();
        r.add_pad(pad("a"), t0());
        app(&mut r, "i1", STK, "p1");
        // Another device (hardware; a parentless one is a foreign device since RUY-1063).
        r.udev_event(&UdevEvent {
            devpath: "/devices/pci0000:00/usb1/1-2/1-2:1.0/input/input7/event17".into(),
            ..udev("add", "input7")
        });
        r.udev_event(&udev("remove", "input101"));
        assert!(pad_acls(&mut r).is_empty());
        assert!(!r.devices()[0].routed);
    }

    #[test]
    fn without_a_udev_event_the_acl_is_set_after_the_fallback_time() {
        let mut r = router();
        let start = t0();
        let a = r.add_pad(pad("a"), start);
        sign_in(&mut r, a, "p1");
        r.route_app("app", "i1", STK, "p1", "xbox", SHELL, start);
        r.tick(start + Duration::from_millis(500));
        assert!(pad_acls(&mut r).is_empty());
        r.tick(start + UDEV_FALLBACK);
        assert!(acl::is_only_user(
            &r.backend_mut().acls["/dev/input/event-input101"],
            P1_UID
        ));
        assert!(r.devices()[0].routed);
        assert!(journal(&mut r).iter().any(|l| l.contains("no udev event")));
    }

    #[test]
    fn a_failed_acl_write_is_not_routed() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        sign_in(&mut r, a, "p1");
        app(&mut r, "i1", STK, "p1");
        r.backend_mut().acl_fails = true;
        r.udev_event(&udev("add", "input101"));
        assert!(!r.devices()[0].routed);
        assert!(journal(&mut r).iter().any(|l| l.contains("failed")));
    }

    // ---- the caller ------------------------------------------------------------------------

    #[test]
    fn the_route_falls_back_to_locked_when_its_caller_leaves() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        sign_in(&mut r, a, "p1");
        app(&mut r, "i1", STK, "p1");
        r.backend_mut().take();
        r.caller_left(":1.99", t0()); // someone else
        assert_eq!(r.route(), Route::App);
        r.caller_left(SHELL, t0());
        assert_eq!(r.route(), Route::Locked);
        assert_eq!(destroyed(&r.backend_mut().take()), vec![1]);
        assert!(r.take_notices().contains(&Notice::RouteChanged {
            route: "locked".into(),
            instance: "".into()
        }));
    }

    // ---- capabilities and the button test ----------------------------------------------------

    fn tested(notices: &[Notice]) -> Vec<(String, i32)> {
        notices
            .iter()
            .filter_map(|n| match n {
                Notice::TestInput { input, value, .. } => Some((input.clone(), *value)),
                _ => None,
            })
            .collect()
    }

    fn ended(notices: &[Notice]) -> Vec<(String, String)> {
        notices
            .iter()
            .filter_map(|n| match n {
                Notice::TestEnded {
                    device_id, reason, ..
                } => Some((device_id.clone(), reason.clone())),
                _ => None,
            })
            .collect()
    }

    fn ev(input: PadInput) -> TestEvent {
        let (ev_type, c) = match input {
            PadInput::Button(..) => (code::EV_KEY, code::BTN_SOUTH),
            PadInput::Axis(..) => (code::EV_ABS, code::ABS_X),
        };
        TestEvent {
            input: Some(input),
            ev_type,
            code: c,
            value: 0,
        }
    }

    #[test]
    fn get_capabilities_returns_the_pads_descriptor() {
        use crate::caps::{describe, model, Part, Probe};
        let mut r = router();
        let caps = describe(
            model(0x054c, 0x0ce6),
            &Probe {
                buttons: true,
                rumble: true,
                motion: Part::Missing,
                ..Probe::default()
            },
        );
        r.add_pad(
            PadInfo {
                capabilities: caps.clone(),
                ..pad("a")
            },
            t0(),
        );
        assert_eq!(r.capabilities("a"), (Status::Ok, caps));
        assert_eq!(r.capabilities("nope"), (Status::UnknownDevice, Vec::new()));
    }

    #[test]
    fn a_second_caller_gets_busy_and_the_stream_stays_with_the_first() {
        let mut r = router();
        let now = t0();
        let a = r.add_pad(pad("a"), now);
        assert_eq!(r.start_test("a", false, SHELL, now), Status::Ok);
        assert_eq!(r.start_test("a", false, ":1.77", now), Status::Busy);
        r.take_notices();
        r.test_input(a, &[ev(press(PadButton::South))], now);
        r.caller_left(SHELL, now);
        let told: Vec<String> = r
            .take_notices()
            .into_iter()
            .filter_map(|n| match n {
                Notice::TestInput { caller, .. } | Notice::TestEnded { caller, .. } => Some(caller),
                _ => None,
            })
            .collect();
        assert_eq!(told, vec![SHELL.to_owned(), SHELL.to_owned()]);
    }

    #[test]
    fn a_battery_that_changed_is_announced_once_and_an_unchanged_one_not_at_all() {
        use crate::caps::{describe, Part, Probe};
        let mut r = router();
        let probe = Probe {
            buttons: true,
            ..Probe::default()
        };
        let key = r.add_pad(
            PadInfo {
                capabilities: describe(None, &probe),
                ..pad("a")
            },
            t0(),
        );
        r.take_notices();
        assert_eq!(r.devices()[0].battery, -1);
        let half = Reading {
            part: Part::Usable,
            percent: 50,
            charging: true,
        };
        r.set_battery(key, half);
        let changed: Vec<(i32, bool)> = r
            .take_notices()
            .iter()
            .filter_map(|n| match n {
                Notice::DeviceChanged(d) => Some((d.battery, d.charging)),
                _ => None,
            })
            .collect();
        assert_eq!(changed, vec![(50, true)]);
        // A supply that starts to report after the pad connected is available from then on.
        let (_, capabilities) = r.capabilities("a");
        let battery = capabilities.iter().find(|c| c.name == "battery").unwrap();
        assert!(battery.hardware && battery.driver && battery.available);
        r.set_battery(key, half);
        assert!(r.take_notices().is_empty(), "nothing changed");
    }

    #[test]
    fn the_test_starts_only_in_the_shell_or_an_overlay_and_once_per_device() {
        let mut r = router();
        let now = t0();
        r.add_pad(pad("a"), now);
        assert_eq!(
            r.start_test("nope", false, SHELL, now),
            Status::UnknownDevice
        );
        app(&mut r, "i1", STK, "p1");
        assert_eq!(r.start_test("a", false, SHELL, now), Status::NotAllowed);
        assert_eq!(
            r.route_app("shell", "", "", "p1", "", SHELL, now),
            Status::Ok
        );
        assert_eq!(r.start_test("a", false, SHELL, now), Status::Ok);
        assert!(r.testing());
        assert_eq!(r.start_test("a", false, SHELL, now), Status::Busy);
        // RUY-611: a game frozen behind Home keeps its pads under `overlay`; the Controllers pages
        // test there. The picker (`locked`) and an app in front still refuse.
        r.stop_test("a");
        assert_eq!(
            r.route_app("overlay", "i1", STK, "p1", "xbox", SHELL, now),
            Status::Ok
        );
        assert_eq!(r.start_test("a", false, SHELL, now), Status::Ok);
        assert_eq!(
            r.route_app("locked", "", "", "", "", SHELL, now),
            Status::Ok
        );
        assert!(!r.testing(), "locked ends the test");
        assert_eq!(r.start_test("a", false, SHELL, now), Status::NotAllowed);
    }

    #[test]
    fn the_live_stream_starts_on_open_and_stops_on_close() {
        let mut r = router();
        let now = t0();
        let a = r.add_pad(pad("a"), now);
        // No test: input reaches no stream.
        r.test_input(a, &[ev(press(PadButton::South))], now);
        assert!(tested(&r.take_notices()).is_empty());
        assert_eq!(r.start_test("a", false, SHELL, now), Status::Ok);
        r.test_input(a, &[ev(press(PadButton::South))], now);
        let notices = r.take_notices();
        assert_eq!(tested(&notices), vec![("south".to_owned(), 1)]);
        assert!(notices.contains(&Notice::TestInput {
            caller: SHELL.into(),
            device_id: "a".into(),
            input: "south".into(),
            value: 1,
            source: "raw:pad:1:304".into(),
        }));
        assert_eq!(r.stop_test("a"), Status::Ok);
        assert_eq!(
            ended(&r.take_notices()),
            vec![("a".to_owned(), "stopped".to_owned())]
        );
        assert!(!r.testing());
        r.test_input(a, &[ev(release(PadButton::South))], now);
        assert!(tested(&r.take_notices()).is_empty());
        // Stopping again is fine; an unknown device is not.
        assert_eq!(r.stop_test("a"), Status::Ok);
        assert_eq!(r.stop_test("nope"), Status::UnknownDevice);
    }

    #[test]
    fn axes_are_sent_at_most_30_times_a_second_and_the_last_value_arrives() {
        let mut r = router();
        let now = t0();
        let a = r.add_pad(pad("a"), now);
        r.start_test("a", false, SHELL, now);
        r.take_notices();
        // 100 stick values within one second (every 10 ms) and a button in the middle.
        for i in 0..100u32 {
            let t = now + Duration::from_millis(10 * u64::from(i));
            r.test_input(a, &[ev(PadInput::Axis(PadAxis::LeftX, i as i32))], t);
            if i == 50 {
                r.test_input(a, &[ev(press(PadButton::East))], t);
            }
        }
        let sent = tested(&r.take_notices());
        let axis: Vec<i32> = sent
            .iter()
            .filter(|(n, _)| n == "left_x")
            .map(|&(_, v)| v)
            .collect();
        assert!(axis.len() <= 30, "{} axis values in one second", axis.len());
        assert!(axis.len() >= 25, "{} axis values in one second", axis.len());
        // Buttons are never held back.
        assert!(sent.contains(&("east".to_owned(), 1)));
        // The newest value waits for the tick, then goes out once.
        r.tick(now + Duration::from_millis(1100));
        let flushed = tested(&r.take_notices());
        assert_eq!(flushed, vec![("left_x".to_owned(), 99)]);
        r.tick(now + Duration::from_millis(1200));
        assert!(tested(&r.take_notices()).is_empty());
    }

    #[test]
    fn the_test_ends_after_two_idle_minutes() {
        let mut r = router();
        let now = t0();
        let a = r.add_pad(pad("a"), now);
        r.start_test("a", false, SHELL, now);
        r.test_input(
            a,
            &[ev(press(PadButton::South))],
            now + Duration::from_secs(60),
        );
        r.take_notices();
        r.tick(now + Duration::from_secs(179));
        assert!(ended(&r.take_notices()).is_empty(), "input 119 s ago");
        r.tick(now + Duration::from_secs(180));
        assert_eq!(
            ended(&r.take_notices()),
            vec![("a".to_owned(), "idle".to_owned())]
        );
        assert!(!r.testing());
    }

    #[test]
    fn the_test_ends_on_a_route_change_a_vanished_pad_and_a_vanished_caller() {
        let mut r = router();
        let now = t0();
        let a = r.add_pad(pad("a"), now);
        r.add_pad(pad("b"), now);
        r.add_pad(pad("c"), now);
        r.start_test("a", false, SHELL, now);
        r.start_test("b", false, ":1.77", now);
        r.take_notices();
        r.caller_left(":1.77", now);
        assert_eq!(
            ended(&r.take_notices()),
            vec![("b".to_owned(), "caller".to_owned())]
        );
        r.remove_pad(a);
        assert_eq!(
            ended(&r.take_notices()),
            vec![("a".to_owned(), "gone".to_owned())]
        );
        r.start_test("c", false, SHELL, now);
        // A sign-in keeps the route "shell": the test goes on.
        assert_eq!(
            r.route_app("shell", "", "", "p1", "", SHELL, now),
            Status::Ok
        );
        assert!(ended(&r.take_notices()).is_empty());
        // RUY-611: an overlay (a game's pads held behind Home) keeps it too; the app route ends it.
        r.route_app("overlay", "i1", STK, "p1", "xbox", SHELL, now);
        assert!(ended(&r.take_notices()).is_empty());
        assert!(r.testing());
        r.route_app("app", "i1", STK, "p1", "xbox", SHELL, now);
        assert_eq!(
            ended(&r.take_notices()),
            vec![("c".to_owned(), "route".to_owned())]
        );
        assert!(!r.testing());
    }

    // ---- the left stick held out of navigation (RUY-479) -------------------------------------

    fn lx(v: i32) -> PadInput {
        PadInput::Axis(PadAxis::LeftX, v)
    }

    #[test]
    fn a_held_test_sends_no_stick_key_but_still_streams_it_and_the_dpad_navigates() {
        let mut r = router();
        let now = t0();
        let a = r.add_pad(pad("a"), now);
        assert_eq!(r.start_test("a", true, SHELL, now), Status::Ok);
        r.take_notices();
        r.backend_mut().take();
        r.input(
            a,
            &[lx(STICK_MAX), PadInput::Axis(PadAxis::LeftY, STICK_MIN)],
        );
        r.test_input(a, &[ev(lx(STICK_MAX))], now);
        assert!(
            nav(&r.backend_mut().take()).is_empty(),
            "no arrow from the stick"
        );
        assert_eq!(
            tested(&r.take_notices()),
            vec![("left_x".to_owned(), STICK_MAX)]
        );
        // The right stick and the D-pad are not held.
        r.input(a, &[press(PadButton::DpadDown)]);
        assert_eq!(nav(&r.backend_mut().take()), vec![(NavKey::Down, true)]);
        r.input(a, &[release(PadButton::DpadDown), lx(0)]);
        assert_eq!(nav(&r.backend_mut().take()), vec![(NavKey::Down, false)]);
    }

    #[test]
    fn without_the_flag_the_stick_navigates_during_a_test() {
        let mut r = router();
        let now = t0();
        let a = r.add_pad(pad("a"), now);
        r.start_test("a", false, SHELL, now);
        r.input(a, &[lx(STICK_MIN)]);
        assert_eq!(nav(&r.backend_mut().take()), vec![(NavKey::Left, true)]);
        r.input(a, &[lx(0)]);
        assert_eq!(nav(&r.backend_mut().take()), vec![(NavKey::Left, false)]);
    }

    #[test]
    fn a_stick_held_when_the_hold_starts_is_released_once() {
        let mut r = router();
        let now = t0();
        let a = r.add_pad(pad("a"), now);
        r.input(a, &[lx(STICK_MIN)]);
        assert_eq!(nav(&r.backend_mut().take()), vec![(NavKey::Left, true)]);
        r.start_test("a", true, SHELL, now);
        assert_eq!(nav(&r.backend_mut().take()), vec![(NavKey::Left, false)]);
        // Letting go afterwards sends no second release.
        r.input(a, &[lx(0)]);
        assert!(nav(&r.backend_mut().take()).is_empty());
    }

    #[test]
    fn after_the_test_a_pushed_stick_waits_for_neutral_and_a_resting_one_navigates() {
        // Every way a test ends: the stick is pushed (no key, no stray key at its next value),
        // then neutral, then it navigates again.
        for how in ["stopped", "idle", "route", "gone", "caller"] {
            let mut r = router();
            let now = t0();
            let a = r.add_pad(pad("a"), now);
            r.start_test("a", true, SHELL, now);
            r.input(a, &[lx(STICK_MAX)]);
            match how {
                "stopped" => {
                    r.stop_test("a");
                }
                "idle" => r.tick(now + Duration::from_secs(121)),
                "route" => {
                    // RUY-611: an overlay no longer ends a test; `locked` and `app` do.
                    r.route_app("locked", "", "", "", "", SHELL, now);
                    // The pad signs p1 in, so it is player 1's and still navigates (RUY-38).
                    tap(&mut r, a);
                    r.route_app("shell", "", "", "p1", "", SHELL, now);
                }
                "gone" => {
                    r.remove_pad(a);
                }
                _ => r.caller_left(SHELL, now),
            }
            assert!(!r.testing(), "{how}");
            if how == "gone" {
                continue;
            }
            r.backend_mut().take();
            r.input(a, &[lx(STICK_MAX - 100)]);
            r.input(a, &[lx(STICK_MAX)]);
            assert!(
                nav(&r.backend_mut().take()).is_empty(),
                "{how}: no stray key"
            );
            r.input(a, &[lx(0)]);
            assert!(
                nav(&r.backend_mut().take()).is_empty(),
                "{how}: neutral sends nothing"
            );
            r.input(a, &[lx(STICK_MAX)]);
            assert_eq!(
                nav(&r.backend_mut().take()),
                vec![(NavKey::Right, true)],
                "{how}"
            );
        }
    }

    #[test]
    fn a_stick_at_rest_navigates_at_once_after_the_test() {
        let mut r = router();
        let now = t0();
        let a = r.add_pad(pad("a"), now);
        r.start_test("a", true, SHELL, now);
        r.input(a, &[lx(STICK_MAX), lx(0)]);
        r.stop_test("a");
        r.backend_mut().take();
        r.input(a, &[lx(STICK_MIN)]);
        assert_eq!(nav(&r.backend_mut().take()), vec![(NavKey::Left, true)]);
    }

    // ---- records ---------------------------------------------------------------------------

    #[test]
    fn records_carry_the_owner_profile_and_instances_count_up() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        assert_eq!(r.devices()[0].profile, "");
        assert_eq!(r.devices()[0].instance, "a#1");
        // The pad signs p1 in: it is seated, so its record names p1 and seat 1 (RUY-121).
        tap(&mut r, a);
        r.route_app("shell", "", "", "p1", "", SHELL, t0());
        assert_eq!(r.devices()[0].profile, "p1");
        assert_eq!(r.devices()[0].slot, 1);
        assert!(r
            .take_notices()
            .iter()
            .any(|n| matches!(n, Notice::DeviceChanged(d) if d.profile == "p1" && d.slot == 1)));
        // A second connection with the same id that goes does not unseat the first.
        let a2 = r.add_pad(pad("a"), t0());
        r.remove_pad(a2);
        assert_eq!(r.devices()[0].slot, 1);
        let a3 = r.add_pad(pad("a"), t0());
        let _ = a3;
        assert_eq!(r.devices()[1].instance, "a#3");
    }

    // ---- the confirm button (06 section 11.2) -----------------------------------------------

    fn family_pad(id: &str, family: &str) -> PadInfo {
        PadInfo {
            family: family.into(),
            ..pad(id)
        }
    }

    /// The shell route with `profile` signed in.
    fn signed_in(r: &mut Router<Fake>, profile: &str) {
        assert_eq!(
            r.route_app("shell", "", "", profile, "", SHELL, t0()),
            Status::Ok
        );
    }

    fn keys_of(r: &mut Router<Fake>) -> Vec<KeyEvent> {
        nav(&r.backend_mut().take())
    }

    fn wii_remote(id: &str) -> (PadInfo, crate::pad::Normalizer) {
        let info = PadInfo {
            name: "Nintendo Wii Remote".into(),
            model: "wii_remote".into(),
            ..family_pad(id, "nintendo")
        };
        let n = crate::pad::Normalizer::new(crate::pad::PadLayout {
            keys: crate::pad::model_keys("wii_remote"),
            ..Default::default()
        });
        (info, n)
    }

    /// Evdev presses and releases of `keys`, one frame each, through the remote's normaliser.
    fn wii_taps(r: &mut Router<Fake>, a: PadKey, n: &mut crate::pad::Normalizer, keys: &[u16]) {
        for &k in keys {
            for v in [1, 0] {
                for f in n.frames([(code::EV_KEY, k, v), (code::EV_SYN, code::SYN_REPORT, 0)]) {
                    r.input(a, &f.inputs);
                }
            }
        }
    }

    #[test]
    fn a_wii_remote_reaches_a_game_as_a_normal_pad() {
        let mut r = router();
        let (info, mut n) = wii_remote("w");
        let a = r.add_pad(info, t0());
        sign_in(&mut r, a, "p1");
        app(&mut r, "i1", STK, "p1");
        r.backend_mut().take();
        wii_taps(&mut r, a, &mut n, &[code::KEY_UP, code::BTN_2]);
        assert_eq!(
            writes(&r.backend_mut().take()),
            vec![
                (1, vec![(code::EV_ABS, code::ABS_HAT0X, -1)]),
                (1, vec![(code::EV_ABS, code::ABS_HAT0X, 0)]),
                (1, vec![(code::EV_KEY, code::BTN_EAST, 1)]),
                (1, vec![(code::EV_KEY, code::BTN_EAST, 0)]),
            ]
        );
    }

    fn stickless_wii(id: &str) -> (PadInfo, crate::pad::Normalizer) {
        let (mut info, n) = wii_remote(id);
        info.capabilities = vec![crate::caps::Capability {
            name: "sticks",
            hardware: false,
            driver: false,
            available: false,
            output: false,
        }];
        (info, n)
    }

    /// Evdev frames: `k` goes down (`v` 1) or up (0).
    fn wii_key(r: &mut Router<Fake>, a: PadKey, n: &mut crate::pad::Normalizer, k: u16, v: i32) {
        for f in n.frames([(code::EV_KEY, k, v), (code::EV_SYN, code::SYN_REPORT, 0)]) {
            r.input(a, &f.inputs);
        }
    }

    fn hat_x(v: i32) -> OutEvent {
        (code::EV_ABS, code::ABS_HAT0X, v)
    }
    fn abs_x(v: i32) -> OutEvent {
        (code::EV_ABS, code::ABS_X, v)
    }
    fn abs_y(v: i32) -> OutEvent {
        (code::EV_ABS, code::ABS_Y, v)
    }

    fn flat(calls: &[Call]) -> Vec<OutEvent> {
        writes(calls).into_iter().flat_map(|(_, e)| e).collect()
    }

    #[test]
    fn a_pad_without_a_stick_also_moves_the_left_stick_with_its_dpad() {
        let mut r = router();
        let (info, mut n) = stickless_wii("w");
        let a = r.add_pad(info, t0());
        sign_in(&mut r, a, "p1");
        app(&mut r, "i1", STK, "p1");
        r.backend_mut().take();
        // Held sideways, the remote's KEY_UP is the D-pad's left and KEY_RIGHT its up.
        wii_key(&mut r, a, &mut n, code::KEY_UP, 1);
        let got = flat(&r.backend_mut().take());
        assert!(
            got.contains(&hat_x(-1)) && got.contains(&abs_x(STICK_MIN)),
            "{got:?}"
        );
        wii_key(&mut r, a, &mut n, code::KEY_UP, 0);
        let got = flat(&r.backend_mut().take());
        assert!(
            got.contains(&hat_x(0)) && got.contains(&abs_x(0)),
            "{got:?}"
        );
        // Up and right together.
        wii_key(&mut r, a, &mut n, code::KEY_RIGHT, 1);
        wii_key(&mut r, a, &mut n, code::KEY_DOWN, 1);
        let got = flat(&r.backend_mut().take());
        assert!(
            got.contains(&abs_y(STICK_MIN)) && got.contains(&abs_x(STICK_MAX)),
            "{got:?}"
        );
    }

    #[test]
    fn a_seat_that_moves_between_a_pad_with_and_one_without_a_stick_follows_the_pad() {
        let mut r = router();
        let (info, mut n) = stickless_wii("w");
        let w = r.add_pad(info, t0());
        sign_in(&mut r, w, "p1");
        app(&mut r, "i1", STK, "p1");
        let a = r.add_pad(pad("a"), t0());
        join(&mut r, a, "p1");
        r.backend_mut().take();
        r.input(a, &[PadInput::Axis(PadAxis::LeftX, STICK_MAX)]);
        assert_eq!(flat(&r.backend_mut().take()), vec![abs_x(STICK_MAX)]);
        r.input(a, &[PadInput::Axis(PadAxis::LeftX, 0)]);
        join(&mut r, w, "p1");
        r.backend_mut().take();
        wii_key(&mut r, w, &mut n, code::KEY_UP, 1);
        let got = flat(&r.backend_mut().take());
        assert!(got.contains(&abs_x(STICK_MIN)), "{got:?}");
    }

    #[test]
    fn a_pad_with_sticks_sends_only_the_hat_for_its_dpad() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        sign_in(&mut r, a, "p1");
        app(&mut r, "i1", STK, "p1");
        r.backend_mut().take();
        r.input(a, &[press(PadButton::DpadLeft)]);
        assert_eq!(flat(&r.backend_mut().take()), vec![hat_x(-1)]);
        // A pad whose probe found sticks (Xbox 360, Wii U Pro) behaves the same.
        let mut info = pad("b");
        info.capabilities = vec![crate::caps::Capability {
            name: "sticks",
            hardware: true,
            driver: true,
            available: true,
            output: true,
        }];
        let b = r.add_pad(info, t0());
        join(&mut r, b, "p2");
        r.backend_mut().take();
        r.input(b, &[press(PadButton::DpadLeft)]);
        let got = flat(&r.backend_mut().take());
        assert!(
            got.contains(&hat_x(-1)) && !got.iter().any(|e| e.1 == code::ABS_X),
            "{got:?}"
        );
    }

    #[test]
    fn the_mirrored_stick_is_centred_by_neutral_and_by_a_pad_leaving() {
        let mut r = router();
        let (info, mut n) = stickless_wii("w");
        let a = r.add_pad(info, t0());
        sign_in(&mut r, a, "p1");
        app(&mut r, "i1", STK, "p1");
        wii_key(&mut r, a, &mut n, code::KEY_UP, 1);
        r.backend_mut().take();
        // The overlay (the Hub) neutralises the virtual pad.
        assert_eq!(
            r.route_app("overlay", "i1", STK, "p1", "xbox", SHELL, t0()),
            Status::Ok
        );
        let got = flat(&r.backend_mut().take());
        assert!(
            got.contains(&abs_x(0)) && got.contains(&hat_x(0)),
            "{got:?}"
        );
        // A pad that goes while the stick is pushed (let go first: a press held at entry is masked).
        wii_key(&mut r, a, &mut n, code::KEY_UP, 0);
        app(&mut r, "i1", STK, "p1");
        wii_key(&mut r, a, &mut n, code::KEY_UP, 1);
        r.backend_mut().take();
        r.remove_pad(a);
        let got = flat(&r.backend_mut().take());
        assert!(got.contains(&abs_x(0)), "{got:?}");
    }

    #[test]
    fn a_wii_remote_navigates_the_shell() {
        let mut r = router();
        let (info, mut n) = wii_remote("w");
        let a = r.add_pad(info, t0());
        sign_in(&mut r, a, "p1");
        wii_taps(&mut r, a, &mut n, &[code::KEY_UP, code::BTN_2]);
        assert_eq!(
            keys_of(&mut r),
            vec![
                (NavKey::Left, true),
                (NavKey::Left, false),
                (NavKey::Accept, true),
                (NavKey::Accept, false)
            ]
        );
    }

    #[test]
    fn a_nintendo_pad_confirms_with_its_right_button() {
        let mut r = router();
        let a = r.add_pad(family_pad("n", "nintendo"), t0());
        sign_in(&mut r, a, "p1");
        r.input(a, &[press(PadButton::East), release(PadButton::East)]);
        assert_eq!(
            keys_of(&mut r),
            vec![(NavKey::Accept, true), (NavKey::Accept, false)]
        );
        r.input(a, &[press(PadButton::South), release(PadButton::South)]);
        assert_eq!(
            keys_of(&mut r),
            vec![(NavKey::Back, true), (NavKey::Back, false)]
        );
    }

    #[test]
    fn the_setting_swaps_per_family_and_unknown_families_stay_positional() {
        let mut r = router();
        let ps = r.add_pad(family_pad("ps", "playstation"), t0());
        let nin = r.add_pad(family_pad("nin", "nintendo"), t0());
        let odd = r.add_pad(family_pad("odd", "unheard-of"), t0());
        signed_in(&mut r, "p1");
        // Each pad in turn is player 1's (a move), the one pad that navigates (06 §11.3).
        let south_of = |r: &mut Router<Fake>, pad| {
            join(r, pad, "p1");
            r.backend_mut().take();
            r.input(pad, &[press(PadButton::South), release(PadButton::South)]);
            keys_of(r)[0].0
        };
        let set_all = |r: &mut Router<Fake>, mode: &str| {
            for id in ["ps", "nin", "odd"] {
                assert_eq!(r.set_confirm_button("p1", id, mode), Status::Ok);
            }
        };
        assert_eq!(south_of(&mut r, ps), NavKey::Accept);
        assert_eq!(south_of(&mut r, nin), NavKey::Back);
        assert_eq!(south_of(&mut r, odd), NavKey::Accept);
        set_all(&mut r, "east");
        assert_eq!(south_of(&mut r, ps), NavKey::Back, "Circle confirms");
        assert_eq!(south_of(&mut r, nin), NavKey::Back);
        assert_eq!(south_of(&mut r, odd), NavKey::Back);
        set_all(&mut r, "south");
        assert_eq!(south_of(&mut r, ps), NavKey::Accept);
        assert_eq!(
            south_of(&mut r, nin),
            NavKey::Accept,
            "Bottom on a Nintendo pad"
        );
        set_all(&mut r, "family");
        assert_eq!(south_of(&mut r, nin), NavKey::Back);
    }

    /// RUY-603: each pad of one profile confirms with its own choice.
    #[test]
    fn two_pads_of_one_profile_confirm_each_with_its_own_setting() {
        let mut r = router();
        let a = r.add_pad(family_pad("xa", "xbox"), t0());
        let b = r.add_pad(family_pad("xb", "xbox"), t0());
        signed_in(&mut r, "p1");
        assert_eq!(r.set_confirm_button("p1", "xa", "east"), Status::Ok);
        assert_eq!(r.set_confirm_button("p1", "xb", "south"), Status::Ok);
        // Each pad in turn is player 1's (a move), the one pad that navigates (06 §11.3).
        let keys = |r: &mut Router<Fake>, pad, button| {
            join(r, pad, "p1");
            r.backend_mut().take();
            r.input(pad, &[press(button), release(button)]);
            keys_of(r)[0].0
        };
        assert_eq!(keys(&mut r, a, PadButton::East), NavKey::Accept, "A: right");
        assert_eq!(keys(&mut r, a, PadButton::South), NavKey::Back);
        assert_eq!(
            keys(&mut r, b, PadButton::South),
            NavKey::Accept,
            "B: bottom"
        );
        assert_eq!(keys(&mut r, b, PadButton::East), NavKey::Back);
        // Back to "as on the controller" for one pad leaves the other's choice.
        assert_eq!(r.set_confirm_button("p1", "xa", "family"), Status::Ok);
        assert_eq!(keys(&mut r, a, PadButton::South), NavKey::Accept);
        assert_eq!(keys(&mut r, b, PadButton::South), NavKey::Accept);
        let (status, map) = r.confirm_buttons("p1");
        assert_eq!(status, Status::Ok);
        assert_eq!(
            map,
            BTreeMap::from([("xb".to_owned(), "south".to_owned())]),
            "family is no entry"
        );
    }

    /// RUY-603: one pad takes the choice of whoever is signed in.
    #[test]
    fn one_pad_takes_each_profiles_own_setting() {
        let mut r = router();
        let n = r.add_pad(family_pad("n", "nintendo"), t0());
        assert_eq!(r.set_confirm_button("p1", "n", "south"), Status::Ok);
        assert_eq!(r.set_confirm_button("p2", "n", "east"), Status::Ok);
        let south_of = |r: &mut Router<Fake>| {
            r.backend_mut().take();
            r.input(n, &[press(PadButton::South), release(PadButton::South)]);
            keys_of(r)[0].0
        };
        sign_in(&mut r, n, "p1");
        assert_eq!(south_of(&mut r), NavKey::Accept, "p1: Bottom");
        sign_in(&mut r, n, "p2");
        assert_eq!(south_of(&mut r), NavKey::Back, "p2: Right");
        assert_eq!(
            r.confirm_buttons("p1").1,
            BTreeMap::from([("n".to_owned(), "south".to_owned())])
        );
        assert_eq!(
            r.confirm_buttons("p2").1,
            BTreeMap::from([("n".to_owned(), "east".to_owned())])
        );
    }

    #[test]
    fn a_held_button_is_released_as_it_was_pressed_after_the_setting_changes() {
        let mut r = router();
        let a = r.add_pad(family_pad("x", "xbox"), t0());
        sign_in(&mut r, a, "p1");
        r.input(a, &[press(PadButton::South)]);
        assert_eq!(keys_of(&mut r), vec![(NavKey::Accept, true)]);
        assert_eq!(r.set_confirm_button("p1", "x", "east"), Status::Ok);
        r.input(a, &[release(PadButton::South)]);
        assert_eq!(keys_of(&mut r), vec![(NavKey::Accept, false)]);
        // Held across a profile switch too: p2 has "family", p1 "east".
        r.input(a, &[press(PadButton::South)]);
        assert_eq!(keys_of(&mut r), vec![(NavKey::Back, true)]);
        signed_in(&mut r, "p2");
        r.input(a, &[release(PadButton::South)]);
        assert_eq!(keys_of(&mut r), vec![(NavKey::Back, false)]);
    }

    #[test]
    fn a_pad_that_vanishes_mid_press_leaves_no_key_down() {
        let mut r = router();
        let a = r.add_pad(family_pad("n", "nintendo"), t0());
        sign_in(&mut r, a, "p1");
        r.input(a, &[press(PadButton::East)]);
        assert_eq!(r.set_confirm_button("p1", "n", "south"), Status::Ok);
        assert_eq!(r.remove_pad(a), vec![NavKey::Accept]);
        assert_eq!(
            keys_of(&mut r),
            vec![(NavKey::Accept, true), (NavKey::Accept, false)]
        );
    }

    fn property_changed(r: &mut Router<Fake>) -> bool {
        r.take_notices()
            .iter()
            .any(|n| matches!(n, Notice::ConfirmButtonChanged))
    }

    #[test]
    fn the_setting_is_per_console_profile_and_follows_the_switch() {
        let mut r = router();
        let a = r.add_pad(family_pad("x", "xbox"), t0());
        assert_eq!(r.confirm_button(), "family", "no profile");
        sign_in(&mut r, a, "p1");
        r.input(a, &[press(PadButton::DpadUp), release(PadButton::DpadUp)]);
        assert_eq!(r.set_confirm_button("p1", "x", "east"), Status::Ok);
        assert_eq!(r.confirm_button(), "east");
        r.take_notices();
        signed_in(&mut r, "p2");
        assert_eq!(r.confirm_button(), "family");
        assert!(property_changed(&mut r), "a switch announces the property");
        // A set for the signed-in profile's active pad announces the property.
        assert_eq!(r.set_confirm_button("p2", "x", "south"), Status::Ok);
        assert!(
            property_changed(&mut r),
            "a set for the active pad announces the property"
        );
        assert_eq!(r.set_confirm_button("p2", "x", "family"), Status::Ok);
        r.take_notices();
        // Another profile's change is not the active profile's property.
        assert_eq!(r.set_confirm_button("p1", "x", "south"), Status::Ok);
        assert!(
            !property_changed(&mut r),
            "another profile's change is not the property"
        );
        r.backend_mut().take();
        r.input(a, &[press(PadButton::South)]);
        assert_eq!(keys_of(&mut r), vec![(NavKey::Accept, true)]);
        signed_in(&mut r, "p1");
        assert_eq!(r.confirm_button(), "south");
    }

    /// RUY-603: ConfirmButton is the mode of the pad that pressed last.
    #[test]
    fn the_property_follows_the_active_pad() {
        let mut r = router();
        let a = r.add_pad(family_pad("xa", "xbox"), t0());
        let b = r.add_pad(family_pad("xb", "xbox"), t0());
        let c = r.add_pad(family_pad("xc", "xbox"), t0());
        signed_in(&mut r, "p1");
        assert_eq!(r.set_confirm_button("p1", "xa", "east"), Status::Ok);
        assert_eq!(r.set_confirm_button("p1", "xc", "east"), Status::Ok);
        assert_eq!(r.confirm_button(), "family", "no pad has pressed yet");
        r.take_notices();
        // Each pad in turn is player 1's (a move), the one pad that navigates (06 §11.3).
        let tap = |r: &mut Router<Fake>, pad| {
            join(r, pad, "p1");
            r.input(pad, &[press(PadButton::DpadUp), release(PadButton::DpadUp)]);
        };
        tap(&mut r, a);
        assert_eq!(r.confirm_button(), "east");
        assert!(property_changed(&mut r), "the active pad's mode differs");
        tap(&mut r, b);
        assert_eq!(r.confirm_button(), "family");
        assert!(property_changed(&mut r), "back to family");
        tap(&mut r, c);
        r.take_notices();
        tap(&mut r, a);
        assert_eq!(r.confirm_button(), "east");
        assert!(!property_changed(&mut r), "another pad with the same mode");
        // A set for a pad that is not the active one is not the property.
        assert_eq!(r.set_confirm_button("p1", "xb", "south"), Status::Ok);
        assert!(!property_changed(&mut r), "not the active pad");
        assert_eq!(r.confirm_button(), "east");
        // The active pad going takes the property back to family.
        r.remove_pad(a);
        assert_eq!(r.confirm_button(), "family");
        assert!(property_changed(&mut r), "the active pad went");
    }

    #[test]
    fn set_confirm_button_answers_ok_invalid_unknown_profile_or_failed() {
        let mut r = router();
        assert_eq!(r.set_confirm_button("p1", "x", "Right"), Status::Invalid);
        assert_eq!(r.set_confirm_button("p1", "x", ""), Status::Invalid);
        assert_eq!(r.set_confirm_button("p1", "", "east"), Status::Invalid);
        assert_eq!(r.set_confirm_button("p1", "Pad 1", "east"), Status::Invalid);
        assert_eq!(
            r.set_confirm_button("nobody", "x", "east"),
            Status::UnknownProfile
        );
        assert_eq!(
            r.set_confirm_button("", "x", "east"),
            Status::UnknownProfile
        );
        assert_eq!(
            r.set_confirm_button("root", "x", "east"),
            Status::UnknownProfile
        );
        assert_eq!(r.confirm_buttons("root").0, Status::UnknownProfile);
        // A pad that is not connected may be set (its controller page can outlive it).
        assert_eq!(r.set_confirm_button("p1", "x", "east"), Status::Ok);
        let store = MemStore::default();
        store.refuse_writes();
        let mut r = with_book(Book::new(Arc::new(store)));
        let a = r.add_pad(family_pad("x", "xbox"), t0());
        signed_in(&mut r, "p1");
        r.input(a, &[press(PadButton::DpadUp), release(PadButton::DpadUp)]);
        assert_eq!(r.set_confirm_button("p1", "x", "east"), Status::Failed);
        assert_eq!(
            r.confirm_button(),
            "family",
            "a refused write changes nothing"
        );
        assert_eq!(r.confirm_buttons("p1"), (Status::Ok, BTreeMap::new()));
    }

    #[test]
    fn the_setting_is_read_from_the_state_directory() {
        let store = MemStore::default()
            .with(
                "p1",
                SETTINGS,
                r#"{"confirm_buttons":{"x":"east","y":"family","z":"sideways","Bad Id":"east"}}"#,
            )
            .with("p2", SETTINGS, r#"{"confirm_buttons":"east"}"#);
        let mut r = unread(Book::new(Arc::new(store)));
        let x = r.add_pad(family_pad("x", "xbox"), t0());
        signed_in(&mut r, "p1");
        finish_read(&mut r, "p1");
        assert_eq!(
            r.confirm_buttons("p1"),
            (
                Status::Ok,
                BTreeMap::from([("x".to_owned(), "east".to_owned())])
            ),
            "only good entries, family is no entry"
        );
        join(&mut r, x, "p1");
        r.input(x, &[press(PadButton::DpadUp), release(PadButton::DpadUp)]);
        assert_eq!(r.confirm_button(), "east");
        let lines = journal(&mut r);
        assert!(lines.iter().any(|l| l.contains("sideways")), "{lines:?}");
        assert!(lines.iter().any(|l| l.contains("Bad Id")), "{lines:?}");
        signed_in(&mut r, "p2");
        finish_read(&mut r, "p2");
        assert_eq!(r.confirm_button(), "family", "not a map: not used");
        assert!(journal(&mut r).iter().any(|l| l.contains("not a map")));
        // The settings file is no profile.
        let (_, list) = r.list_profiles("p1");
        assert!(list.iter().all(|s| s.id != "_settings"), "{list:?}");
    }

    #[test]
    fn the_virtual_pad_never_sees_the_confirm_setting() {
        let events_for = |mode: &str| {
            let mut r = router();
            let a = r.add_pad(family_pad("n", "nintendo"), t0());
            sign_in(&mut r, a, "p1");
            assert_eq!(r.save_profile("p1", SWAP).0, Status::Ok);
            assert_eq!(r.assign_profile("p1", "global", "", "swap"), Status::Ok);
            assert_eq!(r.set_confirm_button("p1", "n", mode), Status::Ok);
            app(&mut r, "i1", STK, "p1");
            r.backend_mut().take();
            r.input(a, &[press(PadButton::South), press(PadButton::East)]);
            let calls = r.backend_mut().take();
            assert!(nav(&calls).is_empty(), "no navigation key under an app");
            writes(&calls)
        };
        let family = events_for("family");
        assert!(!family.is_empty());
        assert_eq!(family, events_for("east"));
        assert_eq!(family, events_for("south"));
    }

    #[test]
    fn the_active_input_is_announced_when_another_pad_presses() {
        let active = |r: &mut Router<Fake>| -> Vec<(String, String)> {
            r.take_notices()
                .into_iter()
                .filter_map(|n| match n {
                    Notice::ActiveInput { device_id, family } => Some((device_id, family)),
                    _ => None,
                })
                .collect()
        };
        let mut r = router();
        let a = r.add_pad(family_pad("a", "playstation"), t0());
        let b = r.add_pad(family_pad("b", "nintendo"), t0());
        r.take_notices();
        r.input(a, &[PadInput::Axis(PadAxis::LeftX, 100)]);
        assert!(active(&mut r).is_empty(), "no press, no change");
        r.input(a, &[press(PadButton::South)]);
        r.input(a, &[release(PadButton::South), press(PadButton::East)]);
        assert_eq!(
            active(&mut r),
            vec![("a".to_owned(), "playstation".to_owned())]
        );
        r.input(b, &[press(PadButton::East)]);
        assert_eq!(
            active(&mut r),
            vec![("b".to_owned(), "nintendo".to_owned())]
        );
        r.input(a, &[release(PadButton::East)]);
        assert!(active(&mut r).is_empty(), "a release is no press");
    }

    // ---- rumble ----------------------------------------------------------------------------

    const RUMBLE: Rumble = Rumble {
        strong: 40000,
        weak: 20000,
        length_ms: 500,
        delay_ms: 0,
    };

    #[test]
    fn rumble_is_forwarded_to_the_physical_pad() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        sign_in(&mut r, a, "p1");
        app(&mut r, "i1", STK, "p1");
        r.backend_mut().take();
        assert_eq!(r.ff_upload(1, 0, &RUMBLE), Ok(()));
        r.ff_play(1, 0, 1);
        // An update keeps the physical effect id.
        assert_eq!(r.ff_upload(1, 0, &RUMBLE), Ok(()));
        r.ff_play(1, 0, 0);
        r.ff_erase(1, 0);
        assert_eq!(
            r.backend_mut().take(),
            vec![
                Call::FfUpload(a, -1, RUMBLE),
                Call::FfPlay(a, 1, 1),
                Call::FfUpload(a, 1, RUMBLE),
                Call::FfPlay(a, 1, 0),
                Call::FfErase(a, 1),
            ]
        );
        assert_eq!(r.ff_upload(77, 0, &RUMBLE), Err(ENODEV));
    }

    #[test]
    fn rumble_stops_at_the_overlay_and_its_effects_go_with_the_pad() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        sign_in(&mut r, a, "p1");
        app(&mut r, "i1", STK, "p1");
        r.ff_upload(1, 0, &RUMBLE).expect("uploaded");
        r.ff_play(1, 0, 1);
        r.backend_mut().take();
        r.route_app("overlay", "i1", STK, "p1", "xbox", SHELL, t0());
        assert_eq!(r.backend_mut().take(), vec![Call::FfPlay(a, 1, 0)]);
        r.ff_play(1, 0, 1); // the app plays again under the overlay: not forwarded
        assert!(r.backend_mut().take().is_empty());
        r.route_app("locked", "", "", "", "", SHELL, t0());
        let calls = pad_calls(r.backend_mut().take());
        assert_eq!(calls[0], Call::FfErase(a, 1));
        assert_eq!(destroyed(&calls), vec![1]);
    }

    // ---- /dev/uinput and foreign devices (RUY-1063) -----------------------------------------

    fn uinput_acl(r: &Router<Fake>) -> Option<Vec<u8>> {
        r.backend().acls.get(UINPUT_NODE).cloned()
    }

    fn misc_uinput(action: &str) -> UdevEvent {
        UdevEvent {
            action: action.into(),
            subsystem: "misc".into(),
            devpath: "/devices/virtual/misc/uinput".into(),
            devname: UINPUT_NODE.into(),
            ..UdevEvent::default()
        }
    }

    /// A udev event on the event node of a parentless device another process made.
    fn foreign_udev(action: &str, sysname: &str, devname: &str) -> UdevEvent {
        UdevEvent {
            origin: "foreign".into(),
            ..udev_node(action, sysname, devname)
        }
    }

    #[test]
    fn uinput_names_the_signed_in_profile_and_nobody_after_lock_or_the_callers_end() {
        let mut r = router();
        r.assert_uinput("start");
        assert_eq!(uinput_acl(&r), Some(acl::closed()), "nobody at start");
        r.route_app("shell", "", "", "p1", "", SHELL, t0());
        assert!(acl::is_only_user(&uinput_acl(&r).expect("acl"), P1_UID));
        assert!(journal(&mut r)
            .iter()
            .any(|l| l == "/dev/uinput for ruya-p1 (the profile changed)"));
        // A switch moves it to p2: p1's user is not named any more.
        r.route_app("shell", "", "", "p2", "", SHELL, t0());
        let acl = uinput_acl(&r).expect("acl");
        assert!(acl::is_only_user(&acl, P2_UID));
        assert_eq!(acl::named_users(&acl), Some(vec![(P2_UID, 6)]));
        r.route_app("locked", "", "", "", "", SHELL, t0());
        assert_eq!(uinput_acl(&r), Some(acl::closed()));
        // The shell gone from the bus: locked, closed.
        r.route_app("shell", "", "", "p1", "", SHELL, t0());
        r.caller_left(SHELL, t0());
        assert_eq!(uinput_acl(&r), Some(acl::closed()));
        assert!(journal(&mut r)
            .iter()
            .any(|l| l == "/dev/uinput for nobody (closed) (the profile changed)"));
    }

    #[test]
    fn uinputs_acl_is_set_again_after_a_udev_event_on_it() {
        let mut r = router();
        r.route_app("shell", "", "", "p1", "", SHELL, t0());
        r.backend_mut().take();
        journal(&mut r);
        // udev's MODE on the event masked the entry: the service writes it again.
        r.backend_mut()
            .acls
            .insert(UINPUT_NODE.into(), acl::closed());
        r.udev_event(&misc_uinput("change"));
        assert!(acl::is_only_user(&uinput_acl(&r).expect("acl"), P1_UID));
        assert_eq!(
            journal(&mut r),
            vec!["/dev/uinput for ruya-p1 (udev change)".to_owned()]
        );
        // Already right: nothing written.
        r.backend_mut().take();
        r.udev_event(&misc_uinput("add"));
        assert!(r.backend_mut().take().is_empty());
        // A remove writes nothing.
        r.backend_mut()
            .acls
            .insert(UINPUT_NODE.into(), acl::closed());
        r.udev_event(&misc_uinput("remove"));
        assert_eq!(uinput_acl(&r), Some(acl::closed()));
    }

    #[test]
    fn a_foreign_pad_is_its_profiles_while_signed_in_and_never_read() {
        let mut r = router();
        let start = t0();
        r.route_app("shell", "", "", "p1", "", SHELL, start);
        r.backend_mut().take();
        journal(&mut r);
        let later = start + origin::HANDOVER;
        r.udev_event_at(&foreign_udev("add", "input40", "/dev/input/event30"), later);
        assert!(acl::is_only_user(
            &r.backend().acls["/dev/input/event30"],
            P1_UID
        ));
        assert!(journal(&mut r)
            .iter()
            .any(|l| l == "foreign device input40 (/dev/input/event30): ruya-p1"));
        // Never a pad the service reads or makes a virtual pad for.
        assert!(r.devices().is_empty());
        assert!(created(&r.backend_mut().take()).is_empty());
        // A change (logind, udev's MODE) masked it: written again.
        r.backend_mut()
            .acls
            .insert("/dev/input/event30".into(), acl::closed());
        r.udev_event_at(
            &foreign_udev("change", "input40", "/dev/input/event30"),
            later,
        );
        assert!(acl::is_only_user(
            &r.backend().acls["/dev/input/event30"],
            P1_UID
        ));
        // A switch to p2 closes it (node_of names the node then); back to p1 opens it again.
        r.route_app("shell", "", "", "p2", "", SHELL, later);
        assert_eq!(r.backend().acls["/dev/input/event-input40"], acl::closed());
        r.route_app("shell", "", "", "p1", "", SHELL, later);
        assert!(acl::is_only_user(
            &r.backend().acls["/dev/input/event-input40"],
            P1_UID
        ));
        r.route_app("locked", "", "", "", "", SHELL, later);
        assert_eq!(r.backend().acls["/dev/input/event-input40"], acl::closed());
        // Gone: forgotten, a later profile change writes nothing for it.
        r.udev_event_at(
            &foreign_udev("remove", "input40", "/dev/input/event30"),
            later,
        );
        r.backend_mut().take();
        r.route_app("shell", "", "", "p1", "", SHELL, later);
        assert!(!r
            .backend_mut()
            .take()
            .contains(&Call::WriteAcl("/dev/input/event-input40".into())));
    }

    #[test]
    fn a_foreign_pad_within_two_seconds_of_a_switch_stays_closed() {
        let mut r = router();
        let start = t0();
        r.route_app("shell", "", "", "p1", "", SHELL, start);
        let switch = start + origin::HANDOVER * 2;
        r.route_app("shell", "", "", "p2", "", SHELL, switch);
        let soon = switch + Duration::from_millis(1500);
        r.udev_event_at(&foreign_udev("add", "input41", "/dev/input/event31"), soon);
        assert_eq!(r.backend().acls["/dev/input/event31"], acl::closed());
        assert!(journal(&mut r)
            .iter()
            .any(|l| l == "foreign device input41 (/dev/input/event31): nobody's: closed"));
        // Not p1's either, when p1 comes back.
        r.route_app(
            "shell",
            "",
            "",
            "p1",
            "",
            SHELL,
            switch + origin::HANDOVER * 3,
        );
        assert_eq!(r.backend().acls["/dev/input/event-input41"], acl::closed());
    }

    #[test]
    fn a_foreign_keyboard_is_its_profiles_like_a_pad() {
        // Criterion 7: a keyboard p1 made reaches no reader (the udev rules), its node names p1.
        let mut r = router();
        let start = t0();
        r.route_app("shell", "", "", "p1", "", SHELL, start);
        r.udev_event_at(
            &foreign_udev("add", "input42", "/dev/input/event32"),
            start + origin::HANDOVER,
        );
        let acl = r.backend().acls["/dev/input/event32"].clone();
        assert_eq!(acl::named_users(&acl), Some(vec![(P1_UID, 6)]));
        assert!(r.devices().is_empty());
    }

    #[test]
    fn our_own_devices_roots_and_hardware_are_not_foreign() {
        let mut r = router();
        let start = t0();
        r.route_app("shell", "", "", "p1", "", SHELL, start);
        r.backend_mut().take();
        let later = start + origin::HANDOVER;
        // The navigation keyboard (marked): ours, never foreign, even if udev called it so.
        r.udev_event_at(
            &foreign_udev("change", "input1", "/dev/input/event3"),
            later,
        );
        // Hardware: not this rule's.
        let usb = UdevEvent {
            devpath: "/devices/pci0000:00/usb1/1-2/1-2:1.0/input/input5/event4".into(),
            devname: "/dev/input/event4".into(),
            ..udev("add", "input5")
        };
        r.udev_event_at(&usb, later);
        // What root vouched for: hardware too.
        r.udev_event_at(
            &UdevEvent {
                origin: "trusted".into(),
                ..foreign_udev("add", "input43", "/dev/input/event33")
            },
            later,
        );
        assert!(r.backend_mut().take().is_empty());
    }

    #[test]
    fn a_device_marked_after_udev_called_it_foreign_is_ours_at_the_next_event() {
        let mut r = router();
        let start = t0();
        r.route_app("shell", "", "", "p1", "", SHELL, start);
        let later = start + origin::HANDOVER;
        r.udev_event_at(&foreign_udev("add", "input44", "/dev/input/event34"), later);
        assert!(r.backend().acls.contains_key("/dev/input/event34"));
        // Its marker appears: the next event finds it ours and it leaves the foreign pads.
        r.backend_mut().own.insert("input44".into());
        r.udev_event_at(
            &foreign_udev("change", "input44", "/dev/input/event34"),
            later,
        );
        r.backend_mut().take();
        r.route_app("shell", "", "", "p2", "", SHELL, later);
        assert!(!r
            .backend_mut()
            .take()
            .contains(&Call::WriteAcl("/dev/input/event-input44".into())));
    }

    #[test]
    fn the_navigation_keyboard_udev_processed_before_its_marker_is_made_again() {
        let mut r = router();
        // Its add processed as foreign: libinput never reads it again, so a new one is made.
        r.udev_event(&foreign_udev("add", "input1", "/dev/input/event3"));
        assert_eq!(r.backend_mut().take(), vec![Call::RenewNav]);
        assert!(journal(&mut r).iter().any(|l| l
            == "navigation keyboard input1 was processed by udev before its marker \
                (origin 'foreign'): made again as input901"));
        // The new one's add processed as own: nothing more. A change never renews.
        let own = UdevEvent {
            origin: "own".into(),
            ..udev_node("add", "input901", "/dev/input/event3")
        };
        r.udev_event(&own);
        r.udev_event(&foreign_udev("change", "input901", "/dev/input/event3"));
        // Rules that set no origin at all (an older image): no endless renewal.
        r.udev_event(&udev_node("add", "input901", "/dev/input/event3"));
        assert!(r.backend_mut().take().is_empty());
        // A virtual pad processed as foreign keeps working (the same udev treatment): no renew.
        let a = r.add_pad(pad("a"), t0());
        sign_in(&mut r, a, "p1");
        app(&mut r, "i1", STK, "p1");
        r.backend_mut().take();
        r.udev_event(&foreign_udev("add", "input101", "/dev/input/event17"));
        let calls = r.backend_mut().take();
        assert!(!calls.contains(&Call::RenewNav));
        assert!(calls.contains(&Call::WriteAcl("/dev/input/event17".into())));
    }

    #[test]
    fn a_foreign_device_found_at_start_is_closed_and_stays_nobodys() {
        let mut r = router();
        // An earlier run left p1's entry on it.
        r.backend_mut()
            .acls
            .insert("/dev/input/event30".into(), acl::only_user(P1_UID));
        r.found_at_start(
            "/devices/virtual/input/input40/event30",
            "/dev/input/event30",
            "foreign",
        );
        assert_eq!(r.backend().acls["/dev/input/event30"], acl::closed());
        // Ours (the navigation keyboard), root's and hardware are left alone.
        r.found_at_start(
            "/devices/virtual/input/input1/event3",
            "/dev/input/event3",
            "foreign",
        );
        r.found_at_start(
            "/devices/virtual/input/input43/event33",
            "/dev/input/event33",
            "trusted",
        );
        r.found_at_start(
            "/devices/pci0000:00/usb1/1-2/1-2:1.0/input/input5/event4",
            "/dev/input/event4",
            "",
        );
        assert_eq!(pad_acls(&mut r), vec!["/dev/input/event30".to_owned()]);
        // p1 signs in: it is not p1's (nobody's for its life).
        r.route_app("shell", "", "", "p1", "", SHELL, t0());
        r.udev_event_at(
            &foreign_udev("change", "input40", "/dev/input/event30"),
            t0() + origin::HANDOVER * 2,
        );
        assert_eq!(r.backend().acls["/dev/input/event30"], acl::closed());
    }

    #[test]
    fn the_navigation_keyboard_is_made_again_once_per_start_at_most() {
        let mut r = router();
        r.udev_event(&foreign_udev("add", "input1", "/dev/input/event3"));
        assert_eq!(r.backend_mut().take(), vec![Call::RenewNav]);
        journal(&mut r);
        // The new one is foreign at its add too (udev never sees the marker): one line, no remake.
        r.udev_event(&foreign_udev("add", "input901", "/dev/input/event3"));
        r.udev_event(&foreign_udev("add", "input901", "/dev/input/event3"));
        assert!(r.backend_mut().take().is_empty());
        assert_eq!(
            journal(&mut r),
            vec![
                "udev does not see the origin marker of the navigation keyboard input901: \
                  not made again (the shell cannot read it)"
                    .to_owned()
            ]
        );
    }

    // ---- controller profiles ----------------------------------------------------------------

    const SWAP: &str = r#"{"schema_version":1,"id":"swap","name":"Swap","scope":{"type":"global"},
        "mappings":[{"from":"south","to":{"type":"button","code":"east"}},
                    {"from":"guide","to":{"type":"button","code":"south"}}]}"#;

    fn profiles_changed(r: &mut Router<Fake>) -> Vec<String> {
        r.take_notices()
            .into_iter()
            .filter_map(|n| match n {
                Notice::ProfilesChanged { profile } => Some(profile),
                _ => None,
            })
            .collect()
    }

    // ---- the profiles are read elsewhere (RUY-2480) ---------------------------------------------

    /// p1 has South as East on every pad, and Confirm on East for the pad a; nobody read it yet.
    fn stored() -> Router<Fake> {
        unread(Book::new(Arc::new(
            MemStore::default()
                .with("p1", "swap.json", SWAP)
                .with("p1", ASSIGNMENTS, r#"{"global":{"all":"swap"}}"#)
                .with("p1", SETTINGS, r#"{"confirm_buttons":{"a":"east"}}"#),
        )))
    }

    const fn key(code: u16, value: i32) -> OutEvent {
        (code::EV_KEY, code, value)
    }

    #[test]
    fn the_end_of_the_read_is_an_edit_of_the_controls() {
        let mut r = stored();
        let a = r.add_pad(pad("a"), t0());
        tap(&mut r, a);
        signed_in(&mut r, "p1");
        assert_eq!(asked(&mut r).0, ["p1"], "the sign-in asks");
        r.input(a, &[press(PadButton::West)]);
        app(&mut r, "i1", STK, "p1");
        r.backend_mut().take();
        r.input(a, &[press(PadButton::South)]);
        assert_eq!(
            writes(&r.backend_mut().take()),
            [(1, vec![key(code::BTN_SOUTH, 1)])],
            "the defaults until then"
        );
        let (reads, _) = asked(&mut r);
        assert!(reads.is_empty(), "neither route nor input asks: {reads:?}");
        finish_read(&mut r, "p1");
        let calls = r.backend_mut().take();
        // South goes up, its new target down; West was held at the entry and stays silent.
        assert_eq!(
            writes(&calls),
            [(1, vec![key(code::BTN_SOUTH, 0), key(code::BTN_EAST, 1)])]
        );
        assert_eq!(
            writes(&calls).len(),
            calls.len(),
            "the pad stays: {calls:?}"
        );
        let (reads, said) = asked(&mut r);
        assert!(reads.is_empty());
        let changed = Notice::ProfilesChanged {
            profile: "p1".into(),
        };
        assert_eq!(said.iter().filter(|n| **n == changed).count(), 1);
        r.input(a, &[release(PadButton::West), release(PadButton::South)]);
        assert_eq!(
            writes(&r.backend_mut().take()),
            [(1, vec![key(code::BTN_EAST, 0)])]
        );
    }

    #[test]
    fn a_stored_confirm_button_is_announced_at_the_end_of_the_read() {
        let confirms = |said: &[Notice]| {
            let is = |n: &&Notice| **n == Notice::ConfirmButtonChanged;
            said.iter().filter(is).count()
        };
        let mut r = stored();
        let a = r.add_pad(pad("a"), t0());
        tap(&mut r, a);
        signed_in(&mut r, "p1");
        assert_eq!(r.confirm_button(), "family");
        asked(&mut r);
        finish_read(&mut r, "p1");
        assert_eq!(confirms(&asked(&mut r).1), 1, "with no press");
        assert_eq!(r.confirm_button(), "east");
        // A profile whose pad keeps the family's button announces none.
        signed_in(&mut r, "p2");
        asked(&mut r);
        finish_read(&mut r, "p2");
        assert_eq!(confirms(&asked(&mut r).1), 0);
        // p1 again: read once, nothing is asked.
        signed_in(&mut r, "p1");
        assert!(asked(&mut r).0.is_empty());
        assert_eq!(r.confirm_button(), "east");
    }

    #[test]
    fn a_sign_in_without_a_pad_and_a_join_ask_once() {
        let mut r = stored();
        let b = r.add_pad(pad("b"), t0());
        signed_in(&mut r, "p2");
        assert_eq!(asked(&mut r).0, ["p2"], "a keyboard sign-in");
        assert_eq!(join(&mut r, b, "p1"), 2);
        assert_eq!(asked(&mut r).0, ["p1"]);
        // Under way: neither a call nor another join asks for a second one.
        assert!(r.awaits_profiles("p1") && r.awaits_profiles("p2"));
        join(&mut r, b, "p1");
        assert!(asked(&mut r).0.is_empty());
        app(&mut r, "i1", STK, "p2");
        settle(&mut r);
        finish_read(&mut r, "p1");
        assert!(!r.awaits_profiles("p1") && r.awaits_profiles("p2"));
        assert_eq!(south_tap_events(&mut r, b)[0], (code::BTN_EAST, 1));
        assert!(!r.awaits_profiles("nobody"), "the call itself refuses it");
    }

    #[test]
    fn the_end_of_a_read_leaves_the_devices_and_their_deadlines_alone() {
        let start = t0();
        let mut r = stored();
        let a = r.add_pad(pad("a"), start);
        tap(&mut r, a);
        signed_in(&mut r, "p1");
        let b = r.add_pad(pad("b"), start);
        join(&mut r, b, "p2");
        assert_eq!(r.prepare_app(STK, "p1", "match", start), Status::Ok);
        // pad1 has all its nodes but no report yet; pad2 waits for pad1.
        let state = |r: &Router<Fake>| {
            [a, b].map(|k| {
                let v = r.pads[&k].virt.as_ref().expect("a virtual pad");
                let due = v.acl_due.clone();
                (v.id, v.made, v.created, v.ready, v.fallback_tried, due)
            })
        };
        let before = state(&r);
        assert!(before.iter().all(|v| matches!(v.1, Made::Matched(..))));
        r.backend_mut().take();
        r.tick(start + MATCH_DEADLINE - Duration::from_millis(100));
        finish_read(&mut r, "p1");
        finish_read(&mut r, "p2");
        assert_eq!(state(&r), before);
        assert!(r.backend_mut().take().is_empty(), "nothing is sent or made");
        assert!(prepared(&mut r).is_empty(), "nor answered");
        r.tick(start + MATCH_DEADLINE);
        assert!(state(&r).iter().all(|v| v.1 == Made::Xbox360), "still 400");
    }

    #[test]
    fn a_waiting_acl_stays_due_at_the_end_of_a_read() {
        let mut r = stored();
        let a = r.add_pad(pad("a"), t0());
        tap(&mut r, a);
        signed_in(&mut r, "p1");
        let b = r.add_pad(pad("b"), t0());
        join(&mut r, b, "p2");
        app(&mut r, "i1", STK, "p1");
        let second = sysname_of(r.pads[&b].virt.as_ref().unwrap());
        r.udev_event(&udev("add", &second));
        let due = |r: &Router<Fake>| r.pads[&b].virt.as_ref().unwrap().acl_due.clone();
        assert!(due(&r).is_some(), "pad2 waits for pad1");
        let before = due(&r);
        finish_read(&mut r, "p1");
        finish_read(&mut r, "p2");
        assert_eq!(due(&r), before);
        assert!(!r.pads[&b].virt.as_ref().unwrap().ready);
    }

    #[test]
    fn a_failed_read_says_nothing_and_only_a_call_asks_again() {
        let mut r = stored();
        let a = r.add_pad(pad("a"), t0());
        tap(&mut r, a);
        signed_in(&mut r, "p1");
        asked(&mut r);
        r.profiles_loaded("p1", Loaded::failed(io::Error::other("the disk is gone")));
        let (reads, said) = asked(&mut r);
        assert!(reads.is_empty(), "no loop");
        assert_eq!(
            said,
            [
                Notice::Journal("reading the profiles of p1 failed: the disk is gone".into()),
                Notice::ProfilesRead {
                    profile: "p1".into(),
                    ok: false
                }
            ]
        );
        app(&mut r, "i1", STK, "p1");
        assert_eq!(south_tap_events(&mut r, a)[0], (code::BTN_SOUTH, 1));
        assert!(asked(&mut r).0.is_empty(), "nor a route or an input");
        assert_eq!(
            r.assign_profile("p1", "global", "", "nintendo"),
            Status::Failed
        );
        assert!(r.awaits_profiles("p1"));
        assert_eq!(asked(&mut r).0, ["p1"]);
        finish_read(&mut r, "p1");
        assert_eq!(south_tap_events(&mut r, a)[0], (code::BTN_EAST, 1));
    }

    #[test]
    fn a_forgotten_profiles_late_read_brings_nothing_back() {
        for asked_again in [false, true] {
            let mut r = stored();
            let a = r.add_pad(pad("a"), t0());
            tap(&mut r, a);
            signed_in(&mut r, "p1");
            app(&mut r, "i1", STK, "p1");
            let late = crate::book::read(&*r.profile_store(), "p1");
            assert_eq!(r.forget_console_profile("p1"), Status::Ok);
            assert_eq!(profiles_changed(&mut r), ["p1"], "the forget's own");
            if asked_again {
                assert!(r.awaits_profiles("p1"));
                assert!(asked(&mut r).0.is_empty(), "one read at a time");
            }
            r.profiles_loaded("p1", late);
            let (reads, said) = asked(&mut r);
            assert!(!said
                .iter()
                .any(|n| matches!(n, Notice::ProfilesChanged { .. })));
            assert_eq!(reads.len(), usize::from(asked_again), "{reads:?}");
            assert_eq!(south_tap_events(&mut r, a)[0], (code::BTN_SOUTH, 1));
            assert_eq!(r.confirm_button(), "family");
        }
    }

    #[test]
    fn a_game_set_aside_during_the_read_has_the_controls_when_it_is_back() {
        let start = t0();
        let mut r = stored();
        let a = r.add_pad(pad("a"), start);
        tap(&mut r, a);
        signed_in(&mut r, "p1");
        app(&mut r, "i1", STK, "p1");
        settle(&mut r);
        let held = virtual_id(&r, a);
        r.route_app("overlay", "i1", STK, "p1", "xbox", SHELL, start);
        assert_eq!(r.prepare_app(OTHER, "p1", "xbox", start), Status::Ok);
        assert_ne!(virtual_id(&r, a), held);
        finish_read(&mut r, "p1");
        app(&mut r, "i1", STK, "p1");
        assert_eq!(virtual_id(&r, a), held, "the same device");
        assert_eq!(south_tap_events(&mut r, a)[0], (code::BTN_EAST, 1));
    }

    #[test]
    fn a_remap_changes_what_the_virtual_pad_emits_at_once() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        sign_in(&mut r, a, "p1");
        app(&mut r, "i1", STK, "p1");
        r.input(a, &[press(PadButton::South)]);
        r.backend_mut().take();
        r.take_notices();
        // South is held when the profile changes: the virtual pad lets go of South, presses East.
        assert_eq!(r.save_profile("p1", SWAP).0, Status::Ok);
        assert!(
            writes(&r.backend_mut().take()).is_empty(),
            "saved, not assigned yet"
        );
        assert_eq!(r.assign_profile("p1", "global", "", "swap"), Status::Ok);
        assert_eq!(
            writes(&r.backend_mut().take()),
            vec![(
                1,
                vec![
                    (code::EV_KEY, code::BTN_SOUTH, 0),
                    (code::EV_KEY, code::BTN_EAST, 1)
                ]
            )]
        );
        assert_eq!(
            profiles_changed(&mut r),
            ["p1", "p1"],
            "the save and the assignment"
        );
        r.input(a, &[release(PadButton::South)]);
        assert_eq!(
            writes(&r.backend_mut().take()),
            vec![(1, vec![(code::EV_KEY, code::BTN_EAST, 0)])]
        );
        // The next press on the same virtual pad follows the profile too (RUY-493).
        r.input(a, &[press(PadButton::South)]);
        assert_eq!(
            writes(&r.backend_mut().take()),
            vec![(1, vec![(code::EV_KEY, code::BTN_EAST, 1)])]
        );
        r.input(a, &[release(PadButton::South)]);
        assert_eq!(
            writes(&r.backend_mut().take()),
            vec![(1, vec![(code::EV_KEY, code::BTN_EAST, 0)])]
        );
        // Guide stays the console's whatever the profile says.
        r.input(a, &[press(PadButton::Guide)]);
        let calls = r.backend_mut().take();
        assert!(
            writes(&calls).is_empty(),
            "Guide mapped to south reached the pad: {calls:?}"
        );
        assert_eq!(nav(&calls), vec![(NavKey::Guide, true)]);
        r.input(a, &[release(PadButton::Guide)]);
        // A new virtual pad (the next app) is made with the profile.
        app(&mut r, "i2", STK, "p1");
        r.backend_mut().take();
        r.input(a, &[press(PadButton::South)]);
        assert_eq!(
            writes(&r.backend_mut().take()),
            vec![(2, vec![(code::EV_KEY, code::BTN_EAST, 1)])]
        );
        // Removing the assignment gives the built-in default back.
        r.input(a, &[release(PadButton::South)]);
        r.assign_profile("p1", "global", "", "");
        r.backend_mut().take();
        r.input(a, &[press(PadButton::South)]);
        assert_eq!(
            writes(&r.backend_mut().take()),
            vec![(2, vec![(code::EV_KEY, code::BTN_SOUTH, 1)])]
        );
    }

    // RUY-1789: a first-party (image installation) app's virtual pads run `default`, whatever the
    // profile assigned: its navigation is never remapped, as the shell's is not.

    const KIT: &str = "org.ruyaos.RomManager";
    const NO_SOUTH: &str = r#"{"schema_version":1,"id":"nosouth","name":"No south",
        "scope":{"type":"global"},"mappings":[{"from":"south","to":{"type":"none"}}]}"#;

    /// Saves `json` (when given) and puts the profile `id` in the all-controllers slot of p1.
    fn assign_all(r: &mut Router<Fake>, json: &str, id: &str) {
        if !json.is_empty() {
            assert_eq!(r.save_profile("p1", json).0, Status::Ok);
        }
        assert_eq!(r.assign_profile("p1", "global", "", id), Status::Ok);
    }

    /// What the pad sends for a press and a release of South: (button code, value), in order.
    fn south_tap_events(r: &mut Router<Fake>, key: PadKey) -> Vec<(u16, i32)> {
        r.backend_mut().take();
        let mut out = Vec::new();
        for input in [press(PadButton::South), release(PadButton::South)] {
            r.input(key, &[input]);
            for (_, events) in writes(&r.backend_mut().take()) {
                out.extend(events.into_iter().map(|(_, c, v)| (c, v)));
            }
        }
        out
    }

    /// A router where `p1` has `id` in the all-controllers slot and `app_id` in front.
    fn assigned_app(json: &str, id: &str, app_id: &str) -> (Router<Fake>, PadKey) {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        sign_in(&mut r, a, "p1");
        assign_all(&mut r, json, id);
        app(&mut r, "i1", app_id, "p1");
        settle(&mut r);
        (r, a)
    }

    #[test]
    fn a_kit_app_runs_the_default_mapping_whatever_profile_is_assigned() {
        for (json, id, stk) in [
            // The built-in Nintendo layout swaps south and east.
            (
                "",
                "nintendo",
                vec![(code::BTN_EAST, 1), (code::BTN_EAST, 0)],
            ),
            // A global profile that takes south away.
            (NO_SOUTH, "nosouth", Vec::new()),
        ] {
            let (mut r, a) = assigned_app(json, id, KIT);
            assert_eq!(
                south_tap_events(&mut r, a),
                vec![(code::BTN_SOUTH, 1), (code::BTN_SOUTH, 0)],
                "{id}: the kit app's pad is not remapped"
            );
            // The control: the same press in a game follows the profile.
            let (mut r, a) = assigned_app(json, id, STK);
            assert_eq!(south_tap_events(&mut r, a), stk, "{id}: a game's pad is");
        }
    }

    #[test]
    fn changing_profiles_in_front_of_a_kit_app_writes_nothing_to_its_pad() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        sign_in(&mut r, a, "p1");
        app(&mut r, "i1", KIT, "p1");
        r.input(a, &[press(PadButton::South)]);
        r.backend_mut().take();
        // South is held: the live rebuild would swap it to East in a game (the test above).
        assert_eq!(r.save_profile("p1", SWAP).0, Status::Ok);
        assert_eq!(r.assign_profile("p1", "global", "", "swap"), Status::Ok);
        assert!(
            writes(&r.backend_mut().take()).is_empty(),
            "the kit app's pad changed with the assignment"
        );
        r.input(a, &[release(PadButton::South)]);
        assert_eq!(
            writes(&r.backend_mut().take()),
            vec![(1, vec![(code::EV_KEY, code::BTN_SOUTH, 0)])],
            "South is let go as it went down"
        );
        // The shell still hears of both changes.
        assert_eq!(profiles_changed(&mut r), ["p1", "p1"]);
        // A new kit app (new pads) is made default too.
        app(&mut r, "i2", KIT, "p1");
        assert_eq!(south_tap_events(&mut r, a)[0], (code::BTN_SOUTH, 1));
    }

    #[test]
    fn pads_prepared_for_a_kit_app_run_default_when_its_route_takes_them() {
        for (app_id, first) in [(KIT, code::BTN_SOUTH), (STK, code::BTN_EAST)] {
            let mut r = router();
            let a = r.add_pad(pad("a"), t0());
            sign_in(&mut r, a, "p1");
            assign_all(&mut r, "", "nintendo");
            assert_eq!(r.prepare_app(app_id, "p1", "xbox", t0()), Status::Ok);
            r.udev_event(&udev_node("add", "input101", "/dev/input/event21"));
            assert_eq!(prepared(&mut r), done(app_id, Status::Ok));
            let made = created(&r.backend_mut().take());
            app(&mut r, "i1", app_id, "p1");
            assert!(
                created(&r.backend_mut().take()).is_empty() && made.len() == 1,
                "the route took the prepared pad: {made:?}"
            );
            assert_eq!(south_tap_events(&mut r, a)[0], (first, 1), "{app_id}");
        }
    }

    /// What a game's pad sends for a South tap with `nintendo` assigned, reached after a kit app
    /// was in front by `to_game` (RUY-1801): the flag of the kit app's owner must not stay on.
    fn game_south_tap_after_kit_app(to_game: impl FnOnce(&mut Router<Fake>)) -> Vec<(u16, i32)> {
        let (mut r, a) = assigned_app("", "nintendo", KIT);
        assert_eq!(
            south_tap_events(&mut r, a)[0],
            (code::BTN_SOUTH, 1),
            "the control: the kit app's pad is not remapped"
        );
        to_game(&mut r);
        settle(&mut r);
        south_tap_events(&mut r, a)
    }

    const NINTENDO_SOUTH_TAP: [(u16, i32); 2] = [(code::BTN_EAST, 1), (code::BTN_EAST, 0)];

    #[test]
    fn a_game_after_a_kit_app_follows_the_profile() {
        let tap = game_south_tap_after_kit_app(|r| app(r, "i2", STK, "p1"));
        assert_eq!(tap, NINTENDO_SOUTH_TAP, "the route straight to the game");
    }

    #[test]
    fn a_game_after_a_kit_app_through_the_shell_follows_the_profile() {
        let tap = game_south_tap_after_kit_app(|r| {
            assert_eq!(
                r.route_app("shell", "", "", "p1", "", SHELL, t0()),
                Status::Ok
            );
            app(r, "i2", STK, "p1");
        });
        assert_eq!(tap, NINTENDO_SOUTH_TAP, "kit app, shell, game");
    }

    #[test]
    fn a_game_after_a_kit_app_with_prepared_pads_follows_the_profile() {
        let tap = game_south_tap_after_kit_app(|r| {
            assert_eq!(
                r.route_app("shell", "", "", "p1", "", SHELL, t0()),
                Status::Ok
            );
            assert_eq!(r.prepare_app(STK, "p1", "xbox", t0()), Status::Ok);
            // The kit app's pad was the first virtual one (input101): this is the second.
            r.udev_event(&udev_node("add", "input102", "/dev/input/event22"));
            assert_eq!(prepared(r), done(STK, Status::Ok));
            let made = created(&r.backend_mut().take());
            app(r, "i2", STK, "p1");
            assert!(
                created(&r.backend_mut().take()).is_empty() && made.len() == 1,
                "the route took the prepared pad: {made:?}"
            );
        });
        assert_eq!(tap, NINTENDO_SOUTH_TAP, "kit app, shell, PreparePads, game");
    }

    #[test]
    fn a_pad_moved_or_bound_in_a_kit_app_keeps_the_default_mapping() {
        for (app_id, first) in [(KIT, code::BTN_SOUTH), (STK, code::BTN_EAST)] {
            let mut r = router();
            let a = r.add_pad(pad("a"), t0());
            let b = r.add_pad(pad("b"), t0());
            sign_in(&mut r, a, "p1");
            assign_all(&mut r, "", "nintendo");
            app(&mut r, "i1", app_id, "p1");
            settle(&mut r);
            // Player 1 moves to pad b: the same virtual pad is bound to it (RUY-627).
            assert_eq!(r.join_player("b", "p1", t0()), (Status::Ok, 1));
            assert_eq!(virtual_id(&r, b), Some(1), "bound, not made again");
            assert_eq!(south_tap_events(&mut r, b)[0], (first, 1), "{app_id}");
        }
    }

    #[test]
    fn the_effective_profile_of_a_kit_app_is_the_default_one() {
        let mut r = router();
        r.add_pad(pad("a"), t0());
        let default = r.effective_profile("p1", "a", "", "");
        assert_eq!(
            (default.0, default.2.as_slice()),
            (Status::Ok, ["default".to_owned()].as_slice())
        );
        assign_all(&mut r, "", "nintendo");
        let nintendo = r.effective_profile("p1", "a", "", "");
        assert_eq!(nintendo.2, ["nintendo", "default"]);
        assert_eq!(
            r.effective_profile("p1", "a", STK, ""),
            nintendo,
            "a game's"
        );
        assert_eq!(
            r.effective_profile("p1", "a", KIT, ""),
            default,
            "the kit app's"
        );
        assert_eq!(r.effective_profile("p1", "", KIT, ""), default, "any pad");
        assert_eq!(
            r.effective_profile("p1", "b", KIT, "").0,
            Status::UnknownDevice
        );
        assert_eq!(
            r.effective_profile("p9", "a", KIT, "").0,
            Status::UnknownProfile
        );
    }

    #[test]
    fn a_kit_app_is_an_app_id_in_the_images_namespace() {
        assert!(is_kit_app("org.ruyaos.RomManager"));
        assert!(is_kit_app("org.ruyaos.X"));
        assert!(!is_kit_app("org.ruyaos"), "no dot: not the namespace");
        assert!(!is_kit_app("org.ruyaosx.Y"));
        assert!(!is_kit_app(STK));
        assert!(!is_kit_app(""));
    }

    // RUY-468: a console profile that goes takes its controller profiles with it; a pad still
    // seated with it emits as `default` at once, and one ProfilesChanged tells the shell.
    #[test]
    fn a_forgotten_console_profile_leaves_its_pads_on_default() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        sign_in(&mut r, a, "p1");
        app(&mut r, "i1", STK, "p1");
        assert_eq!(r.save_profile("p1", SWAP).0, Status::Ok);
        assert_eq!(r.assign_profile("p1", "global", "", "swap"), Status::Ok);
        r.input(a, &[press(PadButton::South)]);
        r.backend_mut().take();
        r.take_notices();
        assert_eq!(
            r.stored_console_profiles(),
            (Status::Ok, vec!["p1".to_owned()])
        );
        // South is held as East: the virtual pad presses South and lets go of East (by code).
        assert_eq!(r.forget_console_profile("p1"), Status::Ok);
        assert_eq!(
            writes(&r.backend_mut().take()),
            vec![(
                1,
                vec![
                    (code::EV_KEY, code::BTN_SOUTH, 1),
                    (code::EV_KEY, code::BTN_EAST, 0)
                ]
            )]
        );
        assert_eq!(profiles_changed(&mut r), ["p1"], "one ProfilesChanged");
        assert_eq!(r.stored_console_profiles(), (Status::Ok, vec![]));
        r.book.read_now("p1");
        let (status, list) = r.list_profiles("p1");
        assert_eq!(status, Status::Ok);
        assert!(
            list.iter().all(|s| s.id != "swap" && !s.assigned),
            "{list:?}"
        );
        r.input(a, &[release(PadButton::South)]);
        r.backend_mut().take();
        r.input(a, &[press(PadButton::South)]);
        assert_eq!(
            writes(&r.backend_mut().take()),
            vec![(1, vec![(code::EV_KEY, code::BTN_SOUTH, 1)])]
        );
        // Not a profile account (a guest that went): still forgotten, by the id rule alone.
        assert_eq!(r.forget_console_profile("gone"), Status::Ok);
        assert_eq!(profiles_changed(&mut r), ["gone"]);
    }

    #[test]
    fn forget_refuses_a_hostile_id_without_a_signal() {
        let mut r = router();
        assert_eq!(r.save_profile("p1", SWAP).0, Status::Ok);
        r.take_notices();
        let long = "a".repeat(33);
        for id in ["", "..", "../etc", "a/b", ".", long.as_str(), "p3\n"] {
            assert_eq!(r.forget_console_profile(id), Status::Invalid, "{id:?}");
        }
        assert!(profiles_changed(&mut r).is_empty());
        assert_eq!(
            r.stored_console_profiles(),
            (Status::Ok, vec!["p1".to_owned()])
        );
        // A store that fails: "failed", and the signal still goes (what was read is dropped).
        let store = MemStore::default();
        store.refuse_writes();
        r.set_book(Book::new(Arc::new(store)));
        assert_eq!(r.forget_console_profile("p1"), Status::Failed);
        let notices = r.take_notices();
        let signals: Vec<&Notice> = notices
            .iter()
            .filter(|n| matches!(n, Notice::ProfilesChanged { .. }))
            .collect();
        assert_eq!(
            signals,
            [&Notice::ProfilesChanged {
                profile: "p1".into()
            }]
        );
        assert!(notices.iter().any(|n| matches!(n, Notice::Journal(l)
            if l.contains("removing the controller profiles of p1 failed"))));
    }

    #[test]
    fn a_release_and_a_press_in_separate_frames_both_reach_the_virtual_pad() {
        // The router sees one `input` call per evdev frame (`Normalizer::frames`): the release and
        // the press of a held button after a profile swap are two calls, two writes.
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        sign_in(&mut r, a, "p1");
        app(&mut r, "i1", STK, "p1");
        r.input(a, &[press(PadButton::South)]);
        r.save_profile("p1", SWAP);
        r.assign_profile("p1", "global", "", "swap");
        r.backend_mut().take();
        r.input(a, &[release(PadButton::South)]);
        r.input(a, &[press(PadButton::South)]);
        assert_eq!(
            writes(&r.backend_mut().take()),
            vec![
                (1, vec![(code::EV_KEY, code::BTN_EAST, 0)]),
                (1, vec![(code::EV_KEY, code::BTN_EAST, 1)])
            ]
        );
    }

    #[test]
    fn another_profiles_change_does_not_touch_the_pads() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        sign_in(&mut r, a, "p1");
        app(&mut r, "i1", STK, "p1");
        r.backend_mut().take();
        r.save_profile("p2", SWAP);
        r.assign_profile("p2", "global", "", "swap");
        assert_eq!(profiles_changed(&mut r), ["p2", "p2"]);
        r.input(a, &[press(PadButton::South)]);
        assert_eq!(
            writes(&r.backend_mut().take()),
            vec![(1, vec![(code::EV_KEY, code::BTN_SOUTH, 1)])]
        );
    }

    #[test]
    fn the_stick_settings_reach_the_virtual_pad() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        sign_in(&mut r, a, "p1");
        app(&mut r, "i1", STK, "p1");
        r.backend_mut().take();
        // Inside the default 8 % dead zone: nothing moves.
        r.input(a, &[PadInput::Axis(PadAxis::LeftX, 2000)]);
        assert!(writes(&r.backend_mut().take()).is_empty());
        let none = r#"{"schema_version":1,"id":"raw","name":"Raw","scope":{"type":"global"},
            "settings":{"left_stick":{"inner_deadzone":0,"outer_deadzone":0,"invert_x":true}}}"#;
        r.save_profile("p1", none);
        r.assign_profile("p1", "global", "", "raw");
        assert_eq!(
            writes(&r.backend_mut().take()),
            vec![(1, vec![(code::EV_ABS, code::ABS_X, -2000)])]
        );
    }

    #[test]
    fn under_the_overlay_a_profile_change_sends_nothing() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        app(&mut r, "i1", STK, "p1");
        r.input(a, &[press(PadButton::South)]);
        r.route_app("overlay", "i1", STK, "p1", "xbox", SHELL, t0());
        r.backend_mut().take();
        r.save_profile("p1", SWAP);
        r.assign_profile("p1", "global", "", "swap");
        assert!(writes(&r.backend_mut().take()).is_empty());
    }

    #[test]
    fn profile_calls_need_a_profile_account() {
        let mut r = router();
        assert_eq!(r.list_profiles("p9").0, Status::UnknownProfile);
        assert_eq!(r.list_profiles("../etc").0, Status::UnknownProfile);
        assert_eq!(r.get_profile("shell", "default").0, Status::UnknownProfile);
        assert_eq!(r.save_profile("", SWAP).0, Status::UnknownProfile);
        assert_eq!(r.delete_profile("p9", "swap"), Status::UnknownProfile);
        assert_eq!(
            r.assign_profile("p9", "global", "", "default"),
            Status::UnknownProfile
        );
        assert_eq!(
            r.effective_profile("p9", "", "", "").0,
            Status::UnknownProfile
        );
        assert_eq!(r.list_profiles("p1").0, Status::Ok);
        assert_eq!(r.get_profile("p1", "nope").0, Status::UnknownProfile);
        assert!(profiles_changed(&mut r).is_empty(), "nothing changed");
    }

    #[test]
    fn the_effective_profile_follows_the_pad() {
        let mut r = router();
        r.add_pad(pad("a"), t0());
        let ps = SWAP.replace(
            r#""scope":{"type":"global"},"#,
            r#""scope":{"type":"global"},"match":{"family":"playstation"},"#,
        );
        assert_eq!(r.save_profile("p1", &ps).0, Status::Ok);
        // The slot its match names (RUY-545; all controllers' slot refuses it).
        assert_eq!(
            r.assign_profile("p1", "global", "", "swap"),
            Status::Invalid
        );
        assert_eq!(
            r.assign_profile("p1", "global", "family:playstation", "swap"),
            Status::Ok
        );
        let (status, json, chain) = r.effective_profile("p1", "a", "", "");
        assert_eq!(
            (status, chain.as_slice()),
            (
                Status::Ok,
                ["swap".to_owned(), "default".to_owned()].as_slice()
            )
        );
        assert!(json.contains("\"east\""));
        assert_eq!(
            r.effective_profile("p1", "", "", "").2,
            ["default"],
            "no family: the match does not fit"
        );
        assert_eq!(
            r.effective_profile("p1", "b", "", "").0,
            Status::UnknownDevice
        );
        assert_eq!(
            r.effective_profile("p1", "a", "no spaces", "").0,
            Status::Invalid
        );
        assert_eq!(r.effective_profile("p1", "a", RACER, "").0, Status::Ok);
    }

    // ---- controls for one game (RUY-2452) ------------------------------------------------------

    const STK_ITEM: &str = "flatpak:net.supertuxkart.SuperTuxKart";

    /// A profile of `item` that makes South `to`.
    fn item_profile(id: &str, item: &str, to: &str) -> String {
        format!(
            r#"{{"schema_version":1,"id":"{id}","name":"N","scope":{{"type":"game","game_id":"{item}"}},
                "mappings":[{{"from":"south","to":{{"type":"button","code":"{to}"}}}}]}}"#
        )
    }

    fn assign_item(r: &mut Router<Fake>, item: &str, id: &str, to: &str) {
        let text = item_profile(id, item, to);
        assert_eq!(r.save_profile("p1", &text).0, Status::Ok);
        assert_eq!(r.assign_profile("p1", item, "", id), Status::Ok);
    }

    #[test]
    fn the_effective_profile_of_a_game_and_what_is_no_game_of_the_app() {
        let (mut r, _) = owner_router(vec!["g1"]);
        for who in ["p1", "p2", "g1"] {
            r.book.read_now(who);
        }
        let a = r.add_pad(pad("a"), t0());
        sign_in(&mut r, a, "p1");
        assign_item(&mut r, STK_ITEM, "stk", "l1");
        let chain = |r: &Router<Fake>, who: &str, app: &str, item: &str| {
            let (status, _, chain) = r.effective_profile(who, "a", app, item);
            (status, chain.join(" "))
        };
        let game = (Status::Ok, "stk default".to_owned());
        assert_eq!(chain(&r, "p1", STK, STK_ITEM), game);
        assert_eq!(chain(&r, "p1", STK, ""), game);
        assert_eq!(chain(&r, "g1", STK, STK_ITEM), game, "a guest: player 1's");
        let none = (Status::Ok, "default".to_owned());
        assert_eq!(chain(&r, "p2", STK, STK_ITEM), none, "a player: its own");
        assert_eq!(chain(&r, "p1", "", ""), none);
        for (app, item) in [("", STK_ITEM), (RACER, STK_ITEM), (STK, "quake")] {
            assert_eq!(chain(&r, "p1", app, item).0, Status::Invalid, "{item}");
        }
    }

    /// Two games of the emulator OTHER: South is L1 in the first and R1 in the second.
    const ROMS: [&str; 2] = [
        "rom:0123456789abcdef0123456789abcdef",
        "rom:fedcba9876543210fedcba9876543210",
    ];
    const L1_TAP: [(u16, i32); 2] = [(code::BTN_TL, 1), (code::BTN_TL, 0)];
    const R1_TAP: [(u16, i32); 2] = [(code::BTN_TR, 1), (code::BTN_TR, 0)];

    /// p1 on pad a, with controls of its own for both games.
    fn two_games(start: Instant) -> (Router<Fake>, PadKey) {
        let mut r = router();
        let a = r.add_pad(pad("a"), start);
        sign_in(&mut r, a, "p1");
        assign_item(&mut r, ROMS[0], "first", "l1");
        assign_item(&mut r, ROMS[1], "second", "r1");
        (r, a)
    }

    /// The emulator's run `i1` has `item` in front, or behind `route`.
    fn emulator(r: &mut Router<Fake>, route: &str, item: &str, pads: &str) {
        let status = r.set_route(route, "i1", OTHER, item, "p1", pads, SHELL, t0());
        assert_eq!(status, Status::Ok);
    }

    #[test]
    fn a_route_names_the_item_that_runs() {
        let (mut r, _) = two_games(t0());
        let mut status = |instance: &str, app: &str, item: &str| {
            let route = r.set_route("overlay", instance, app, item, "p1", "xbox", SHELL, t0());
            let prepare = r.prepare_pads(app, item, "p1", "xbox", t0());
            (route, prepare)
        };
        for item in ["", "quake", STK_ITEM] {
            let refused = (Status::Invalid, Status::Invalid);
            assert_eq!(status("i1", OTHER, item), refused, "{item:?}");
        }
        assert_eq!(status("", "", ROMS[0]).0, Status::Invalid, "no app");
        for item in [ROMS[0], "flatpak:org.example.Other", "steam:70"] {
            assert_eq!(
                status("i1", OTHER, item),
                (Status::Ok, Status::Ok),
                "{item}"
            );
        }
    }

    /// The first route alone (a restarted service gets no more) has the game's controls, and another
    /// game of the run has its own at once: what is held goes up once and is silent until let go.
    #[test]
    fn another_game_of_the_run_has_its_controls_on_the_same_pad() {
        let (mut r, a) = two_games(t0());
        emulator(&mut r, "app", ROMS[0], "xbox");
        settle(&mut r);
        assert_eq!(south_tap_events(&mut r, a), L1_TAP);
        r.input(a, &[press(PadButton::South)]);
        let id = virtual_id(&r, a).unwrap();
        r.backend_mut().take();
        journal(&mut r);
        emulator(&mut r, "app", ROMS[1], "xbox");
        let line = format!("instance 'i1' has the controls of {} now", ROMS[1]);
        assert_eq!(journal(&mut r), [line]);
        let calls = r.backend_mut().take();
        let up = vec![(id, vec![(code::EV_KEY, code::BTN_TL, 0)])];
        assert_eq!(writes(&calls), up, "its old target, once");
        assert!(created(&calls).is_empty() && destroyed(&calls).is_empty());
        r.input(a, &[release(PadButton::South)]);
        assert!(writes(&r.backend_mut().take()).is_empty(), "the release");
        assert_eq!(south_tap_events(&mut r, a), R1_TAP);
        // The same game said again, with a button held: nothing.
        r.input(a, &[press(PadButton::South)]);
        r.backend_mut().take();
        journal(&mut r);
        emulator(&mut r, "app", ROMS[1], "xbox");
        assert!(writes(&r.backend_mut().take()).is_empty());
        assert!(journal(&mut r).is_empty());
        r.input(a, &[release(PadButton::South)]);
        // Under the Hub, then back.
        emulator(&mut r, "overlay", ROMS[0], "xbox");
        emulator(&mut r, "app", ROMS[0], "xbox");
        assert_eq!(south_tap_events(&mut r, a), L1_TAP);
        assert_eq!(virtual_id(&r, a), Some(id));
    }

    /// Another game changes no deadline of the pads: a DualSense that does not come is an Xbox pad
    /// at the same moment.
    #[test]
    fn another_game_moves_no_deadline() {
        let start = t0();
        let (mut r, a) = two_games(start);
        let begins = r.set_route("app", "i1", OTHER, ROMS[0], "p1", "match", SHELL, start);
        assert_eq!(begins, Status::Ok);
        let made = |r: &Router<Fake>| r.pads[&a].virt.as_ref().unwrap().made;
        assert!(matches!(made(&r), Made::Matched(..)));
        let late = start + MATCH_DEADLINE * 3 / 4;
        let next = r.set_route("app", "i1", OTHER, ROMS[1], "p1", "match", SHELL, late);
        assert_eq!(next, Status::Ok);
        r.tick(start + MATCH_DEADLINE);
        assert_eq!(made(&r), Made::Xbox360);
        settle(&mut r);
        assert_eq!(south_tap_events(&mut r, a), R1_TAP);
    }

    /// PreparePads for the other game: the same pads, its controls, and the first route changes
    /// nothing.
    #[test]
    fn a_preparation_for_another_game_of_the_app_keeps_the_pads() {
        let (mut r, a) = two_games(t0());
        for item in ROMS {
            let status = r.prepare_pads(OTHER, item, "p1", "xbox", t0());
            assert_eq!(status, Status::Ok);
            let prepared_for = r.owner.as_ref().map(|o| o.runs.clone());
            assert_eq!(prepared_for, Running::of(OTHER, item));
        }
        let calls = r.backend_mut().take();
        assert_eq!(created(&calls).len(), 1, "{calls:?}");
        assert!(destroyed(&calls).is_empty());
        emulator(&mut r, "app", ROMS[1], "xbox");
        let calls = r.backend_mut().take();
        assert!(created(&calls).is_empty() && destroyed(&calls).is_empty());
        settle(&mut r);
        assert_eq!(south_tap_events(&mut r, a), R1_TAP);
    }

    /// The emulator's first game is held under the overlay, its second prepared.
    fn held_and_prepared(start: Instant) -> (Router<Fake>, PadKey) {
        let (mut r, a) = two_games(start);
        emulator(&mut r, "app", ROMS[0], "xbox");
        settle(&mut r);
        emulator(&mut r, "overlay", ROMS[0], "xbox");
        let status = r.prepare_pads(OTHER, ROMS[1], "p1", "xbox", start);
        assert_eq!(status, Status::Ok);
        (r, a)
    }

    /// A held game and a prepared one, both of the emulator: what the shell says of the held one
    /// stays with it, and an edit meanwhile counts for both.
    #[test]
    fn a_held_game_and_a_prepared_one_keep_their_own_controls() {
        for taken in [true, false] {
            let start = t0();
            let (mut r, a) = held_and_prepared(start);
            emulator(&mut r, "overlay", ROMS[0], "xbox");
            let prepared_for = r.owner.as_ref().map(|o| o.runs.clone());
            assert_eq!(
                prepared_for,
                Running::of(OTHER, ROMS[1]),
                "not the held one's"
            );
            if taken {
                let next = r.set_route("app", "i2", OTHER, ROMS[1], "p1", "xbox", SHELL, start);
                assert_eq!(next, Status::Ok);
                settle(&mut r);
                assert_eq!(south_tap_events(&mut r, a), R1_TAP, "the prepared one's");
                continue;
            }
            assign_item(&mut r, ROMS[0], "first", "select");
            r.tick(start + PREPARE_TTL);
            emulator(&mut r, "app", ROMS[0], "xbox");
            let select = [(code::BTN_SELECT, 1), (code::BTN_SELECT, 0)];
            assert_eq!(
                south_tap_events(&mut r, a),
                select,
                "the held one's, edited"
            );
        }
    }

    const SOUTH_TAP: [(u16, i32); 2] = [(code::BTN_SOUTH, 1), (code::BTN_SOUTH, 0)];

    /// Both of p1's games run in turn; the one that is gone is `gone`.
    fn removed(r: &mut Router<Fake>, gone: &str) {
        assert_eq!(r.keep_engines_of(gone), Status::Ok);
        assert_eq!(r.forget_item_controls("p1", gone), Status::Ok);
    }

    /// RUY-2455: a removed game that runs keeps its controls, also on a pad bound anew, until the
    /// run has another game.
    #[test]
    fn a_running_game_keeps_its_controls_when_it_is_removed() {
        let (mut r, a) = two_games(t0());
        assert_eq!(r.keep_engines_of("quake"), Status::Invalid);
        emulator(&mut r, "app", ROMS[0], "xbox");
        settle(&mut r);
        removed(&mut r, ROMS[0]);
        assert_eq!(south_tap_events(&mut r, a), L1_TAP, "kept");
        let b = r.add_pad(pad("b"), t0());
        assert_eq!(join(&mut r, b, "p1"), 1);
        settle(&mut r);
        assert_eq!(south_tap_events(&mut r, b), L1_TAP, "the pad it moved to");
        emulator(&mut r, "app", ROMS[1], "xbox");
        assert_eq!(south_tap_events(&mut r, b), R1_TAP);
        emulator(&mut r, "app", ROMS[0], "xbox");
        assert_eq!(south_tap_events(&mut r, b), SOUTH_TAP, "gone for the next");
    }

    #[test]
    fn the_game_of_a_removed_app_keeps_its_controls() {
        let (mut r, a) = two_games(t0());
        let emu = ruya_ids::flatpak_item(OTHER);
        assign_item(&mut r, &emu, "emu", "r1");
        emulator(&mut r, "app", ROMS[0], "xbox");
        settle(&mut r);
        removed(&mut r, &emu);
        removed(&mut r, ROMS[0]);
        assert_eq!(south_tap_events(&mut r, a), L1_TAP);
    }

    #[test]
    fn a_removed_game_that_does_not_run_changes_the_running_one_as_an_edit() {
        let (mut r, a) = two_games(t0());
        emulator(&mut r, "app", ROMS[0], "xbox");
        settle(&mut r);
        removed(&mut r, ROMS[1]);
        assert_eq!(r.forget_item_controls("p1", ROMS[0]), Status::Ok);
        assert_eq!(south_tap_events(&mut r, a), SOUTH_TAP);
    }

    #[test]
    fn a_held_game_keeps_its_controls_when_it_is_removed() {
        let start = t0();
        let (mut r, a) = held_and_prepared(start);
        removed(&mut r, ROMS[0]);
        r.tick(start + PREPARE_TTL);
        emulator(&mut r, "app", ROMS[0], "xbox");
        assert_eq!(south_tap_events(&mut r, a), L1_TAP);
    }

    /// A guest has player 1's controls of the game, but those for one device, and follows an edit.
    #[test]
    fn a_guests_pad_follows_player_1s_controls_of_the_game() {
        for (who, expected) in [("g1", code::BTN_TL), ("p2", code::BTN_SOUTH)] {
            let (mut r, _x, y) = coop(who);
            for profile in ["p1", who] {
                finish_read(&mut r, profile);
            }
            assign_item(&mut r, STK_ITEM, "stk", "l1");
            let own = item_profile("own", STK_ITEM, "r1");
            let own = own.replace(r#""mappings""#, r#""match":{"device":"y"},"mappings""#);
            assert_eq!(r.save_profile("p1", &own).0, Status::Ok);
            let assigned = r.assign_profile("p1", STK_ITEM, "device:y", "own");
            assert_eq!(assigned, Status::Ok);
            let tap = south_tap_events(&mut r, y);
            assert_eq!(tap, [(expected, 1), (expected, 0)], "{who}");
        }
    }

    #[test]
    fn forgetting_a_games_controls_is_one_change() {
        let mut r = router();
        assign_item(&mut r, STK_ITEM, "stk", "l1");
        profiles_changed(&mut r);
        assert_eq!(r.forget_item_controls("p1", "quake"), Status::Invalid);
        for who in ["", "p9"] {
            let status = r.forget_item_controls(who, STK_ITEM);
            assert_eq!(status, Status::UnknownProfile, "{who:?}");
        }
        assert!(profiles_changed(&mut r).is_empty());
        assert_eq!(r.forget_item_controls("p1", STK_ITEM), Status::Ok);
        assert_eq!(profiles_changed(&mut r), ["p1"]);
        assert_eq!(r.effective_profile("p1", "", STK, "").2, ["default"]);
        assert_eq!(r.forget_item_controls("p1", STK_ITEM), Status::Ok);
        assert!(profiles_changed(&mut r).is_empty(), "nothing was there");
    }

    // RUY-545: a DualSense with its own profile and a Nintendo pad with its family's, both in the
    // game; each virtual pad follows its own, and emptying one slot changes only that pad.
    #[test]
    fn each_pad_takes_its_own_slot_at_once() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        let b = r.add_pad(family_pad("b", "nintendo"), t0());
        sign_in(&mut r, a, "p1");
        join(&mut r, b, "p2");
        app(&mut r, "i1", STK, "p1");
        settle(&mut r);
        let own = SWAP.replace(r#""id":"swap""#, r#""id":"own""#).replace(
            r#""scope":{"type":"global"},"#,
            r#""scope":{"type":"global"},"match":{"device":"a"},"#,
        );
        let family = r#"{"schema_version":1,"id":"fam","name":"Fam","scope":{"type":"global"},
            "match":{"family":"nintendo"},"mappings":[{"from":"south","to":{"type":"button","code":"l1"}}]}"#;
        assert_eq!(r.save_profile("p1", &own).0, Status::Ok);
        // Pad b is player 2's (RUY-643): its family's profile is player 2's.
        assert_eq!(r.save_profile("p2", family).0, Status::Ok);
        assert_eq!(
            r.assign_profile("p1", "global", "device:a", "own"),
            Status::Ok
        );
        assert_eq!(
            r.assign_profile("p2", "global", "family:nintendo", "fam"),
            Status::Ok
        );
        r.backend_mut().take();
        let tap = |r: &mut Router<Fake>, key: PadKey| {
            r.input(key, &[press(PadButton::South)]);
            let out = writes(&r.backend_mut().take());
            r.input(key, &[release(PadButton::South)]);
            r.backend_mut().take();
            assert_eq!(out.len(), 1, "{out:?}");
            out[0].clone()
        };
        let (va, ea) = tap(&mut r, a);
        let (vb, eb) = tap(&mut r, b);
        assert_ne!(va, vb, "each pad has its own virtual pad");
        assert_eq!(ea, vec![(code::EV_KEY, code::BTN_EAST, 1)], "A: its own");
        assert_eq!(eb, vec![(code::EV_KEY, code::BTN_TL, 1)], "B: its family's");
        assert_eq!(
            r.effective_profile("p1", "a", "", "").2,
            ["own".to_owned(), "default".to_owned()]
        );
        assert_eq!(
            r.effective_profile("p2", "b", "", "").2,
            ["fam".to_owned(), "default".to_owned()]
        );
        // Emptying the family's slot: B gets the default, A keeps its own.
        assert_eq!(
            r.assign_profile("p2", "global", "family:nintendo", ""),
            Status::Ok
        );
        assert_eq!(
            tap(&mut r, b),
            (vb, vec![(code::EV_KEY, code::BTN_SOUTH, 1)])
        );
        assert_eq!(
            tap(&mut r, a),
            (va, vec![(code::EV_KEY, code::BTN_EAST, 1)])
        );
    }

    // ---- players (ADR-017, 06 §11.3; RUY-121) ----------------------------------------------

    fn seats_of(r: &Router<Fake>) -> Vec<(u32, String, String)> {
        r.players()
            .into_iter()
            .map(|p| (p.slot, p.profile, p.device_id))
            .collect()
    }

    fn seat(slot: u32, profile: &str, device: &str) -> (u32, String, String) {
        (slot, profile.to_owned(), device.to_owned())
    }

    /// The phys of the pad's virtual pad now, if it has one.
    fn phys_of(r: &Router<Fake>, key: PadKey) -> Option<String> {
        r.pads[&key].virt.as_ref().map(|v| v.phys.clone())
    }

    fn players_signals(notices: &[Notice]) -> Vec<Vec<(u32, String, String)>> {
        notices
            .iter()
            .filter_map(|n| match n {
                Notice::PlayersChanged(list) => Some(
                    list.iter()
                        .map(|p| (p.slot, p.profile.clone(), p.device_id.clone()))
                        .collect(),
                ),
                _ => None,
            })
            .collect()
    }

    /// The (device id, slot, profile) of every DeviceChanged in `notices`.
    fn device_changes(notices: &[Notice]) -> Vec<(String, u32, String)> {
        notices
            .iter()
            .filter_map(|n| match n {
                Notice::DeviceChanged(d) => Some((d.id.clone(), d.slot, d.profile.clone())),
                _ => None,
            })
            .collect()
    }

    /// Three pads, a signs p1 in, b and c join as p2 and p3, the app is in front and every
    /// virtual pad is made: pad1, pad2, pad3.
    fn three_players() -> (Router<Fake>, PadKey, PadKey, PadKey) {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        let b = r.add_pad(pad("b"), t0());
        let c = r.add_pad(pad("c"), t0());
        sign_in(&mut r, a, "p1");
        assert_eq!(join(&mut r, b, "p2"), 2);
        assert_eq!(join(&mut r, c, "p3"), 3);
        app(&mut r, "i1", STK, "p1");
        settle(&mut r);
        assert_eq!(phys_of(&r, c).as_deref(), Some("ruya-input/pad3"));
        r.backend_mut().take();
        r.take_notices();
        (r, a, b, c)
    }

    #[test]
    fn a_pad_sign_in_seats_player_1_on_that_pad_and_a_keyboard_sign_in_on_no_pad() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        let b = r.add_pad(pad("b"), t0());
        assert!(r.players().is_empty(), "no seats before a sign-in");
        tap(&mut r, a);
        r.route_app("shell", "", "", "p1", "", SHELL, t0());
        assert_eq!(seats_of(&r), vec![seat(1, "p1", "a")]);
        app(&mut r, "i1", STK, "p1");
        settle(&mut r);
        assert_eq!(phys_of(&r, a).as_deref(), Some("ruya-input/pad1"));
        assert_eq!(phys_of(&r, b), None);
        // Lock: no seats. p2 signs in from the keyboard: seat 1 has no pad, no pad reaches p2's app.
        r.route_app("locked", "", "", "", "", SHELL, t0());
        assert!(r.players().is_empty());
        r.route_app("shell", "", "", "p2", "", SHELL, t0());
        assert_eq!(seats_of(&r), vec![seat(1, "p2", "")]);
        r.backend_mut().take();
        app(&mut r, "i2", STK, "p2");
        settle(&mut r);
        assert!(created(&r.backend_mut().take()).is_empty());
    }

    #[test]
    fn join_a_player_1_moves_to_another_pad_and_pad1_follows_it() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        let b = r.add_pad(pad("b"), t0());
        sign_in(&mut r, a, "p1");
        app(&mut r, "i1", STK, "p1");
        settle(&mut r);
        r.backend_mut().take();
        assert_eq!(r.join_player("b", "p1", t0()), (Status::Ok, 1));
        assert_eq!(seats_of(&r), vec![seat(1, "p1", "b")]);
        assert_eq!(phys_of(&r, a), None, "the old pad is unseated");
        assert_eq!(phys_of(&r, b).as_deref(), Some("ruya-input/pad1"));
        // RUY-627: pad1 is bound to b, the same device: the game sees no pad go or come.
        let calls = r.backend_mut().take();
        assert!(destroyed(&calls).is_empty(), "{calls:?}");
        assert!(created(&calls).is_empty(), "{calls:?}");
        assert_eq!(virtual_id(&r, b), Some(1));
        // a reaches no app now; b is pad1.
        r.input(a, &[press(PadButton::South)]);
        assert!(writes(&r.backend_mut().take()).is_empty());
        r.input(b, &[press(PadButton::South)]);
        assert_eq!(
            writes(&r.backend_mut().take()),
            vec![(1, vec![(code::EV_KEY, code::BTN_SOUTH, 1)])]
        );
    }

    #[test]
    fn join_b_a_player_moves_to_another_pad_and_keeps_its_seat_and_number() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        let b = r.add_pad(pad("b"), t0());
        sign_in(&mut r, a, "p1");
        join(&mut r, b, "p2");
        app(&mut r, "i1", STK, "p1");
        settle(&mut r);
        let c = r.add_pad(pad("c"), t0());
        r.backend_mut().take();
        assert_eq!(r.join_player("c", "p2", t0()), (Status::Ok, 2));
        assert_eq!(seats_of(&r), vec![seat(1, "p1", "a"), seat(2, "p2", "c")]);
        assert_eq!(phys_of(&r, b), None, "the old pad is unseated");
        assert_eq!(phys_of(&r, c).as_deref(), Some("ruya-input/pad2"));
        assert_eq!(phys_of(&r, a).as_deref(), Some("ruya-input/pad1"));
        // RUY-627: pad2 is bound to c, not destroyed and made again.
        let calls = r.backend_mut().take();
        assert!(destroyed(&calls).is_empty(), "{calls:?}");
        assert!(created(&calls).is_empty(), "{calls:?}");
        assert_eq!(virtual_id(&r, c), Some(2));
    }

    #[test]
    fn join_c_a_pad_seated_as_another_profile_leaves_that_seat_first() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        let b = r.add_pad(pad("b"), t0());
        sign_in(&mut r, a, "p1");
        join(&mut r, b, "p2");
        app(&mut r, "i1", STK, "p1");
        settle(&mut r);
        r.backend_mut().take();
        // b was p2's: p2 leaves seat 2 and p3 takes it, on the same pad2 (RUY-681: the game keeps
        // its device; before, another player meant a new pad2, which a game like SuperTuxKart
        // does not survive).
        assert_eq!(r.join_player("b", "p3", t0()), (Status::Ok, 2));
        assert_eq!(seats_of(&r), vec![seat(1, "p1", "a"), seat(2, "p3", "b")]);
        let calls = r.backend_mut().take();
        assert!(destroyed(&calls).is_empty() && created(&calls).is_empty());
        assert_eq!(phys_of(&r, b).as_deref(), Some("ruya-input/pad2"));
        assert_eq!(virtual_id(&r, b), Some(2));
        assert_eq!(
            r.pads[&b].virt.as_ref().map(|v| v.player.as_str()),
            Some("p3")
        );
        // Player 1's pad joins as p4: player 1 stays, without a pad (pad1 stays quiet), and a is
        // pad3 now.
        assert_eq!(r.join_player("a", "p4", t0()), (Status::Ok, 3));
        assert_eq!(
            seats_of(&r),
            vec![seat(1, "p1", ""), seat(2, "p3", "b"), seat(3, "p4", "a")]
        );
        assert_eq!(phys_of(&r, a).as_deref(), Some("ruya-input/pad3"));
        assert!(destroyed(&r.backend_mut().take()).is_empty());
        // Player 1 on a new pad takes pad1 back.
        let c = r.add_pad(pad("c"), t0());
        assert_eq!(join(&mut r, c, "p1"), 1);
        assert_eq!(virtual_id(&r, c), Some(1));
    }

    #[test]
    fn join_d_takes_the_lowest_free_seat_and_live_pads_keep_their_numbers() {
        let (mut r, _a, b, c) = three_players();
        let c_virtual = r.pads[&c].virt.as_ref().map(|v| v.id);
        assert_eq!(r.leave_player(2, t0()), Status::Ok);
        assert_eq!(phys_of(&r, b), None);
        assert_eq!(destroyed(&r.backend_mut().take()), vec![2]);
        // pad3 stays, the same device, still c's.
        assert_eq!(r.pads[&c].virt.as_ref().map(|v| v.id), c_virtual);
        assert_eq!(phys_of(&r, c).as_deref(), Some("ruya-input/pad3"));
        // p3 moves to a new pad: it keeps seat 3, so the new pad is pad3, not the free pad2.
        let d = r.add_pad(pad("d"), t0());
        assert_eq!(join(&mut r, d, "p3"), 3);
        assert_eq!(phys_of(&r, d).as_deref(), Some("ruya-input/pad3"));
        // The next join takes the lowest free seat, 2, and is pad2.
        let e = r.add_pad(pad("e"), t0());
        assert_eq!(join(&mut r, e, "p4"), 2);
        assert_eq!(phys_of(&r, e).as_deref(), Some("ruya-input/pad2"));
    }

    #[test]
    fn join_e_the_same_pad_and_profile_again_change_nothing_and_send_nothing() {
        let (mut r, _a, _b, _c) = three_players();
        // Seat 2 is free: p3 on c again keeps seat 3 (it does not leave and take the lowest seat).
        assert_eq!(r.leave_player(2, t0()), Status::Ok);
        r.backend_mut().take();
        r.take_notices();
        assert_eq!(r.join_player("c", "p3", t0()), (Status::Ok, 3));
        assert_eq!(r.join_player("a", "p1", t0()), (Status::Ok, 1));
        assert_eq!(seats_of(&r), vec![seat(1, "p1", "a"), seat(3, "p3", "c")]);
        assert!(r.backend_mut().take().is_empty());
        let n = r.take_notices();
        assert!(n.is_empty(), "no signal, no journal line: {n:?}");
    }

    #[test]
    fn the_fourth_join_is_full_and_changes_nothing() {
        let (mut r, _a, _b, _c) = three_players();
        let d = r.add_pad(pad("d"), t0());
        let e = r.add_pad(pad("e"), t0());
        assert_eq!(join(&mut r, d, "p4"), 4);
        r.backend_mut().take();
        r.take_notices();
        let before = seats_of(&r);
        assert_eq!(r.join_player("e", "p5", t0()), (Status::Full, 0));
        assert_eq!(seats_of(&r), before);
        assert_eq!(phys_of(&r, e), None);
        assert!(r.backend_mut().take().is_empty());
        assert!(players_signals(&r.take_notices()).is_empty());
    }

    #[test]
    fn join_and_leave_answer_their_statuses() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        // Nobody signed in: the route is shell with "" now, then locked.
        assert_eq!(r.join_player("a", "p1", t0()), (Status::NotAllowed, 0));
        r.route_app("locked", "", "", "", "", SHELL, t0());
        assert_eq!(r.join_player("a", "p1", t0()), (Status::NotAllowed, 0));
        assert_eq!(r.leave_player(2, t0()), Status::NotAllowed);
        // A malformed device id is invalid first, also while locked.
        assert_eq!(r.join_player("", "p1", t0()), (Status::Invalid, 0));
        assert_eq!(r.join_player("A B", "p1", t0()), (Status::Invalid, 0));
        let long = "a".repeat(65);
        assert_eq!(r.join_player(&long, "p1", t0()), (Status::Invalid, 0));
        sign_in(&mut r, a, "p1");
        // Not a profile account: root, ruya-shell, an unknown id, a malformed one.
        for profile in ["root", "shell", "p9", "../p1", ""] {
            assert_eq!(
                r.join_player("a", profile, t0()),
                (Status::UnknownProfile, 0),
                "{profile}"
            );
        }
        assert_eq!(r.join_player("zz", "p2", t0()), (Status::UnknownDevice, 0));
        // LeavePlayer: 0 and 5 are invalid, seat 1 is not allowed, an empty seat is ok.
        assert_eq!(r.leave_player(0, t0()), Status::Invalid);
        assert_eq!(r.leave_player(5, t0()), Status::Invalid);
        assert_eq!(r.leave_player(1, t0()), Status::NotAllowed);
        r.take_notices();
        assert_eq!(r.leave_player(3, t0()), Status::Ok);
        assert!(r.take_notices().is_empty(), "an empty seat: no signal");
        assert_eq!(seats_of(&r), vec![seat(1, "p1", "a")]);
    }

    #[test]
    fn lock_and_a_profile_switch_clear_every_seat_and_destroy_the_virtual_pads() {
        let (mut r, a, b, c) = three_players();
        r.route_app("locked", "", "", "", "", SHELL, t0());
        assert!(r.players().is_empty());
        assert_eq!(destroyed(&r.backend_mut().take()).len(), 3);
        assert_eq!(players_signals(&r.take_notices()), vec![vec![]]);
        // b signs p2 in; a joins; the app; then a Hub switch to p3 pressed on c.
        sign_in(&mut r, b, "p2");
        join(&mut r, a, "p1");
        app(&mut r, "i2", STK, "p2");
        settle(&mut r);
        assert_eq!(phys_of(&r, a).as_deref(), Some("ruya-input/pad2"));
        r.backend_mut().take();
        r.take_notices();
        // c drives the prompt (RUY-38): only a pad that navigates can press Switch.
        assert_eq!(r.set_navigator("c", SHELL), Status::Ok);
        tap(&mut r, c);
        r.route_app("shell", "", "", "p3", "", SHELL, t0());
        assert_eq!(seats_of(&r), vec![seat(1, "p3", "c")]);
        assert_eq!(destroyed(&r.backend_mut().take()).len(), 2);
        assert_eq!(phys_of(&r, a), None);
        assert_eq!(phys_of(&r, b), None);
        assert_eq!(
            players_signals(&r.take_notices()),
            vec![vec![seat(1, "p3", "c")]],
            "one PlayersChanged for the switch"
        );
    }

    #[test]
    fn only_seated_pads_get_a_virtual_pad() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        let b = r.add_pad(pad("b"), t0());
        sign_in(&mut r, a, "p1");
        app(&mut r, "i1", STK, "p1");
        settle(&mut r);
        let calls = r.backend_mut().take();
        assert_eq!(
            created(&calls),
            vec![VirtualSpec {
                phys: "ruya-input/pad1".into(),
                rumble: true,
                made: Made::Xbox360,
            }]
        );
        assert_eq!(pad1_of(&calls), Some(a));
        // The unseated pad's input reaches no app; its record says so.
        r.input(
            b,
            &[
                press(PadButton::South),
                PadInput::Axis(PadAxis::LeftX, 20000),
            ],
        );
        assert!(writes(&r.backend_mut().take()).is_empty());
        let rec = r.devices().into_iter().find(|d| d.id == "b").expect("b");
        assert_eq!((rec.slot, rec.profile.as_str(), rec.routed), (0, "", false));
    }

    #[test]
    fn a_pad_that_joins_under_the_overlay_gets_pad2_at_the_next_app() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        sign_in(&mut r, a, "p1");
        app(&mut r, "i1", STK, "p1");
        settle(&mut r);
        r.route_app("overlay", "i1", STK, "p1", "xbox", SHELL, t0());
        r.backend_mut().take();
        let b = r.add_pad(pad("b"), t0());
        assert_eq!(join(&mut r, b, "p2"), 2);
        assert!(
            created(&r.backend_mut().take()).is_empty(),
            "not under the overlay"
        );
        app(&mut r, "i1", STK, "p1");
        let calls = r.backend_mut().take();
        assert!(destroyed(&calls).is_empty());
        assert_eq!(
            created(&calls),
            vec![VirtualSpec {
                phys: "ruya-input/pad2".into(),
                rumble: true,
                made: Made::Xbox360,
            }]
        );
        assert_eq!(phys_of(&r, b).as_deref(), Some("ruya-input/pad2"));
    }

    #[test]
    fn the_device_record_follows_the_seat_with_one_device_changed_each() {
        let (mut r, _a, _b, _c) = three_players();
        let d = r.add_pad(pad("d"), t0());
        r.take_notices();
        // p2 moves from b (pad2, ready) to d: one DeviceChanged for each of the two pads.
        assert_eq!(join(&mut r, d, "p2"), 2);
        let n = r.take_notices();
        let mut changes = device_changes(&n);
        changes.sort();
        assert_eq!(
            changes,
            vec![("b".into(), 0, String::new()), ("d".into(), 2, "p2".into())]
        );
        assert_eq!(players_signals(&n).len(), 1);
        let rec = r.devices().into_iter().find(|x| x.id == "b").expect("b");
        assert_eq!((rec.slot, rec.profile.as_str(), rec.routed), (0, "", false));
        // Leaving: one for d.
        assert_eq!(r.leave_player(2, t0()), Status::Ok);
        assert_eq!(
            device_changes(&r.take_notices()),
            vec![("d".into(), 0, String::new())]
        );
    }

    #[test]
    fn players_changed_carries_the_whole_list_once_per_change() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        let b = r.add_pad(pad("b"), t0());
        tap(&mut r, a);
        r.route_app("shell", "", "", "p1", "", SHELL, t0());
        assert_eq!(
            players_signals(&r.take_notices()),
            vec![vec![seat(1, "p1", "a")]]
        );
        join(&mut r, b, "p2");
        assert_eq!(
            players_signals(&r.take_notices()),
            vec![vec![seat(1, "p1", "a"), seat(2, "p2", "b")]]
        );
        // A route change that keeps the profile changes no seat.
        app(&mut r, "i1", STK, "p1");
        assert!(players_signals(&r.take_notices()).is_empty());
    }

    #[test]
    fn a_seated_pad_that_disconnects_frees_its_seat_and_seat_1_keeps_its_profile() {
        // Since RUY-627 that happens when the hold runs out: at 61 s.
        let (mut r, a, b, c) = three_players();
        let t = t0();
        r.remove_pad_at(b, t);
        r.remove_pad_at(a, t);
        r.tick(t + Duration::from_secs(59));
        assert_eq!(
            seats_of(&r),
            vec![seat(1, "p1", "a"), seat(2, "p2", "b"), seat(3, "p3", "c")]
        );
        r.backend_mut().take();
        journal(&mut r);
        r.tick(t + Duration::from_secs(61));
        assert_eq!(seats_of(&r), vec![seat(1, "p1", ""), seat(3, "p3", "c")]);
        let lines = journal(&mut r);
        assert!(lines.contains(&"player 2 left".to_owned()), "{lines:?}");
        assert!(lines.contains(&"player 1 is ruya-p1 on no pad".to_owned()));
        // Seat 2's pad2 and seat 1's pad1 stay, quiet, for the game (RUY-681); pad3 stays c's.
        assert!(destroyed(&r.backend_mut().take()).is_empty());
        assert_eq!(r.idle.keys().copied().collect::<Vec<_>>(), vec![1, 2]);
        assert_eq!(phys_of(&r, c).as_deref(), Some("ruya-input/pad3"));
        // Seat 1's own pad back after the hold sits there again (ADR-017 point 9, RUY-1542): on
        // pad1, the quiet device the game kept, so nothing is created; seat 2's b is not seated.
        let v1 = r.idle[&1].id;
        let a2 = r.add_pad(pad("a"), t + Duration::from_secs(62));
        assert_eq!(seats_of(&r)[0], seat(1, "p1", "a"));
        assert_eq!(phys_of(&r, a2).as_deref(), Some("ruya-input/pad1"));
        assert_eq!(virtual_id(&r, a2), Some(v1));
        assert_eq!(r.idle.keys().copied().collect::<Vec<_>>(), vec![2]);
        assert!(created(&r.backend_mut().take()).is_empty());
        assert!(journal(&mut r).contains(&"player 1 (ruya-p1) is back on a".to_owned()));
        let b2 = r.add_pad(pad("b"), t + Duration::from_secs(63));
        assert_eq!(phys_of(&r, b2), None);
        assert_eq!(seats_of(&r), vec![seat(1, "p1", "a"), seat(3, "p3", "c")]);
    }

    #[test]
    fn seat_1_s_pad_back_after_the_hold_carries_slot_1_in_its_device_added() {
        // The shell asks nobody about a pad whose record has a slot (WhosPlaying.mayAsk).
        let (mut r, a, _b, _c) = three_players();
        let t = t0();
        r.remove_pad_at(a, t);
        r.tick(t + Duration::from_secs(61));
        r.take_notices();
        r.add_pad(pad("a"), t + Duration::from_secs(62));
        let n = r.take_notices();
        let added: Vec<(String, u32, String)> = n
            .iter()
            .filter_map(|x| match x {
                Notice::DeviceAdded(d) => Some((d.id.clone(), d.slot, d.profile.clone())),
                _ => None,
            })
            .collect();
        assert_eq!(added, vec![("a".into(), 1, "p1".into())]);
        assert_eq!(players_signals(&n).len(), 1);
        // A different pad is not seated.
        r.take_notices();
        let z = r.add_pad(pad("z"), t + Duration::from_secs(63));
        assert_eq!(phys_of(&r, z), None);
        assert_eq!(
            r.devices()
                .into_iter()
                .find(|d| d.id == "z")
                .expect("z")
                .slot,
            0
        );
    }

    #[test]
    fn seat_1_s_pad_back_after_the_hold_under_the_overlay_gets_pad1_at_the_next_app() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        sign_in(&mut r, a, "p1");
        app(&mut r, "i1", STK, "p1");
        settle(&mut r);
        let v1 = virtual_id(&r, a).expect("pad1");
        let t = t0();
        r.remove_pad_at(a, t);
        r.tick(t + Duration::from_secs(61));
        r.route_app(
            "overlay",
            "i1",
            STK,
            "p1",
            "xbox",
            SHELL,
            t + Duration::from_secs(62),
        );
        r.backend_mut().take();
        let a2 = r.add_pad(pad("a"), t + Duration::from_secs(63));
        assert_eq!(seats_of(&r), vec![seat(1, "p1", "a")]);
        assert_eq!(phys_of(&r, a2), None, "not under the overlay");
        app(&mut r, "i1", STK, "p1");
        let calls = r.backend_mut().take();
        assert!(created(&calls).is_empty());
        assert!(destroyed(&calls).is_empty());
        assert_eq!(virtual_id(&r, a2), Some(v1));
        assert_eq!(phys_of(&r, a2).as_deref(), Some("ruya-input/pad1"));
    }

    #[test]
    fn a_new_sign_in_forgets_seat_1_s_pad() {
        let (mut r, a, _b, _c) = three_players();
        let t = t0();
        r.remove_pad_at(a, t);
        r.tick(t + Duration::from_secs(61));
        r.route_app(
            "shell",
            "",
            "",
            "p2",
            "",
            SHELL,
            t + Duration::from_secs(62),
        );
        r.route_app(
            "shell",
            "",
            "",
            "p1",
            "",
            SHELL,
            t + Duration::from_secs(62),
        );
        r.add_pad(pad("a"), t + Duration::from_secs(63));
        assert_eq!(seats_of(&r), vec![seat(1, "p1", "")]);
        assert_eq!(
            r.devices()
                .into_iter()
                .find(|d| d.id == "a")
                .expect("a")
                .slot,
            0
        );
    }

    // ---- the seat hold (RUY-627) ----------------------------------------------------------

    fn held_of(r: &Router<Fake>) -> Vec<(u32, bool)> {
        r.players()
            .into_iter()
            .map(|p| (p.slot, p.held_until.is_some()))
            .collect()
    }

    #[test]
    fn removing_a_seated_pad_holds_its_seat_and_keeps_its_virtual_pad_in_neutral() {
        let (mut r, a, b, _c) = three_players();
        let vb = virtual_id(&r, b);
        r.input(
            b,
            &[
                press(PadButton::South),
                PadInput::Axis(PadAxis::LeftX, 30000),
            ],
        );
        r.backend_mut().take();
        let t = t0();
        r.remove_pad_at(b, t);
        // The seat keeps b's id, held, with the seconds left.
        assert_eq!(
            seats_of(&r),
            vec![seat(1, "p1", "a"), seat(2, "p2", "b"), seat(3, "p3", "c")]
        );
        assert_eq!(held_of(&r), vec![(1, false), (2, true), (3, false)]);
        assert_eq!(r.players()[1].held_secs(t), 60);
        // pad2 stays: not destroyed, one neutral frame and nothing more.
        let calls = r.backend_mut().take();
        assert!(destroyed(&calls).is_empty(), "{calls:?}");
        let vb = vb.expect("b had pad2");
        assert_eq!(
            writes(&calls),
            vec![(
                vb,
                vec![
                    (code::EV_KEY, code::BTN_SOUTH, 0),
                    (code::EV_ABS, code::ABS_X, 0)
                ]
            )]
        );
        let n = r.take_notices();
        assert_eq!(
            players_signals(&n).len(),
            1,
            "one PlayersChanged as it starts"
        );
        let lines = journal_of(&n);
        assert!(lines.contains(&"player 2 (ruya-p2) held for 60 s: b is gone".to_owned()));
        assert!(
            !lines.iter().any(|l| l.starts_with("player 2 is")),
            "a hold is not a new player: {lines:?}"
        );
        // Nothing while it counts down; seat 1 is held the same way.
        r.tick(t + Duration::from_secs(30));
        assert!(players_signals(&r.take_notices()).is_empty());
        r.remove_pad_at(a, t);
        assert_eq!(held_of(&r), vec![(1, true), (2, true), (3, false)]);
        assert!(destroyed(&r.backend_mut().take()).is_empty());
    }

    fn journal_of(notices: &[Notice]) -> Vec<String> {
        notices
            .iter()
            .filter_map(|n| match n {
                Notice::Journal(l) => Some(l.clone()),
                _ => None,
            })
            .collect()
    }

    #[test]
    fn a_pad_back_within_the_hold_gets_its_seat_and_the_same_virtual_pad() {
        let (mut r, a, b, _c) = three_players();
        let (va, vb) = (virtual_id(&r, a), virtual_id(&r, b));
        let t = t0();
        r.remove_pad_at(b, t);
        r.remove_pad_at(a, t);
        r.backend_mut().take();
        r.take_notices();
        // b is back at 59 s.
        let at = t + Duration::from_secs(59);
        r.tick(at);
        let b2 = r.add_pad(pad("b"), at);
        assert_eq!(held_of(&r), vec![(1, true), (2, false), (3, false)]);
        assert_eq!(virtual_id(&r, b2), vb, "the same virtual pad");
        let calls = r.backend_mut().take();
        assert!(created(&calls).is_empty(), "{calls:?}");
        assert!(destroyed(&calls).is_empty(), "{calls:?}");
        let n = r.take_notices();
        assert_eq!(
            players_signals(&n).len(),
            1,
            "one PlayersChanged as it ends"
        );
        assert!(journal_of(&n).contains(&"player 2 (ruya-p2) is back on b".to_owned()));
        let rec = r.devices().into_iter().find(|d| d.id == "b").expect("b");
        assert_eq!((rec.slot, rec.profile.as_str()), (2, "p2"));
        // A button held through the reconnect was pressed before the node was opened: only its
        // release arrives, which changes nothing on pad2. The next press reaches it.
        let vb = vb.expect("b had pad2");
        r.input(b2, &[release(PadButton::South)]);
        assert!(writes(&r.backend_mut().take()).is_empty());
        r.input(b2, &[press(PadButton::East)]);
        assert_eq!(
            writes(&r.backend_mut().take()),
            vec![(vb, vec![(code::EV_KEY, code::BTN_EAST, 1)])]
        );
        // Seat 1 the same: a is player 1's pad again, on pad1.
        let a2 = r.add_pad(pad("a"), at);
        assert_eq!(virtual_id(&r, a2), va);
        assert_eq!(r.seats.player1_device(), Some("a"));
        assert!(r.players().iter().all(|p| p.held_until.is_none()));
        // The hold has ended: its deadline frees nothing.
        r.tick(t + Duration::from_secs(61));
        assert!(destroyed(&r.backend_mut().take()).is_empty());
        assert_eq!(seats_of(&r).len(), 3);
    }

    fn usb_pad(id: &str) -> PadInfo {
        PadInfo {
            connection: "usb".into(),
            port_bound: true,
            ..pad(id)
        }
    }

    const X1: &str = "usb-045e-028e-000000000001";
    const X2: &str = "usb-045e-028e-000000000002";
    const X3: &str = "usb-045e-028e-000000000003";

    #[test]
    fn a_like_pad_in_another_socket_takes_the_one_held_seat_of_its_model() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        let x = r.add_pad(usb_pad(X1), t0());
        sign_in(&mut r, a, "p1");
        assert_eq!(join(&mut r, x, "p2"), 2);
        app(&mut r, "i1", STK, "p1");
        settle(&mut r);
        let vx = virtual_id(&r, x);
        let t = t0();
        r.remove_pad_at(x, t);
        r.backend_mut().take();
        // Another model, a pad with a serial, and a Bluetooth pad of the same model take nothing.
        let other = r.add_pad(usb_pad("usb-054c-0ce6-000000000009"), t);
        let serial = r.add_pad(
            PadInfo {
                port_bound: false,
                ..usb_pad("usb-045e-028e-00000000000a")
            },
            t,
        );
        let bt = r.add_pad(pad("bluetooth-045e-028e-00000000000b"), t);
        assert_eq!(held_of(&r), vec![(1, false), (2, true)]);
        for k in [other, serial, bt] {
            assert_eq!(phys_of(&r, k), None);
        }
        // The same model, serial-less, in another socket: seat 2 is its now, on the same pad2.
        let y = r.add_pad(usb_pad(X2), t + Duration::from_secs(10));
        assert_eq!(seats_of(&r), vec![seat(1, "p1", "a"), seat(2, "p2", X2)]);
        assert_eq!(held_of(&r), vec![(1, false), (2, false)]);
        assert_eq!(virtual_id(&r, y), vx);
        let calls = r.backend_mut().take();
        assert!(created(&calls).is_empty() && destroyed(&calls).is_empty());
        assert!(journal(&mut r).contains(&format!(
            "player 2 (ruya-p2) is back on {X2}, a like pad of {X1}"
        )));
    }

    #[test]
    fn a_like_pad_never_takes_the_held_seat_of_a_pad_with_a_serial() {
        // Player 2's USB pad has a serial (its id is the pad's, not the socket's) and drops; a
        // serial-less pad of the same model plugged in is someone else's.
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        let x = r.add_pad(
            PadInfo {
                port_bound: false,
                ..usb_pad(X1)
            },
            t0(),
        );
        sign_in(&mut r, a, "p1");
        assert_eq!(join(&mut r, x, "p2"), 2);
        app(&mut r, "i1", STK, "p1");
        settle(&mut r);
        let t = t0();
        r.remove_pad_at(x, t);
        let y = r.add_pad(usb_pad(X2), t);
        assert_eq!(seats_of(&r), vec![seat(1, "p1", "a"), seat(2, "p2", X1)]);
        assert_eq!(held_of(&r), vec![(1, false), (2, true)]);
        assert_eq!(phys_of(&r, y), None);
    }

    #[test]
    fn the_rebind_asserts_the_virtual_pads_acl_again() {
        let (mut r, _a, b, _c) = three_players();
        // pad2's own udev fallback runs: it is ready, with its one-entry ACL.
        r.tick(Instant::now() + Duration::from_secs(10));
        let sysname = r.pads[&b].virt.as_ref().map(sysname_of).expect("pad2");
        let node = format!("/dev/input/event-{sysname}");
        assert!(r.pads[&b].virt.as_ref().is_some_and(|v| v.ready));
        let t = t0();
        r.remove_pad_at(b, t);
        // A udev change while the seat is held wipes the ACL (logind's uaccess); nobody answers it.
        r.backend_mut().acls.insert(node.clone(), Vec::new());
        r.backend_mut().take();
        r.add_pad(pad("b"), t);
        let calls = r.backend_mut().take();
        assert!(calls.contains(&Call::WriteAcl(node.clone())), "{calls:?}");
        assert!(acl::is_only_user(&r.backend().acls[&node], P1_UID));
    }

    #[test]
    fn a_like_pad_with_two_held_seats_of_its_model_takes_none() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        let x1 = r.add_pad(usb_pad(X1), t0());
        let x2 = r.add_pad(usb_pad(X2), t0());
        sign_in(&mut r, a, "p1");
        join(&mut r, x1, "p2");
        join(&mut r, x2, "p3");
        let t = t0();
        r.remove_pad_at(x1, t);
        r.remove_pad_at(x2, t);
        r.take_notices();
        let y = r.add_pad(usb_pad(X3), t);
        assert_eq!(
            seats_of(&r),
            vec![seat(1, "p1", "a"), seat(2, "p2", X1), seat(3, "p3", X2)]
        );
        assert_eq!(held_of(&r), vec![(1, false), (2, true), (3, true)]);
        let rec = r.devices().into_iter().find(|d| d.id == X3).expect("y");
        assert_eq!(rec.slot, 0, "an unseated pad: RUY-38/122 ask who plays");
        assert!(journal(&mut r).contains(&format!(
            "{X3} is like the pads of 2 held seats: it takes none"
        )));
        // The same ids back still take their own seats.
        let x1b = r.add_pad(usb_pad(X1), t);
        assert_eq!(held_of(&r), vec![(1, false), (2, false), (3, true)]);
        let _ = (y, x1b);
    }

    #[test]
    fn a_move_of_a_held_seat_binds_its_virtual_pad_to_the_new_pad_and_ends_the_hold() {
        let (mut r, _a, b, _c) = three_players();
        let vb = virtual_id(&r, b);
        let d = r.add_pad(pad("d"), t0());
        let t = t0();
        r.remove_pad_at(b, t);
        // d still holds the South that answered "Who's playing?" when the join comes.
        r.input(d, &[press(PadButton::South)]);
        r.backend_mut().take();
        assert_eq!(join(&mut r, d, "p2"), 2);
        assert_eq!(held_of(&r), vec![(1, false), (2, false), (3, false)]);
        assert_eq!(virtual_id(&r, d), vb);
        let calls = r.backend_mut().take();
        assert!(created(&calls).is_empty() && destroyed(&calls).is_empty());
        assert!(
            writes(&calls).is_empty(),
            "the held South is masked: {calls:?}"
        );
        // East reaches pad2 at once; South only once it was let go and pressed again.
        let vb = vb.expect("b had pad2");
        r.input(d, &[press(PadButton::East)]);
        assert_eq!(
            writes(&r.backend_mut().take()),
            vec![(vb, vec![(code::EV_KEY, code::BTN_EAST, 1)])]
        );
        r.input(d, &[release(PadButton::South)]);
        r.input(d, &[press(PadButton::South)]);
        assert_eq!(
            writes(&r.backend_mut().take()),
            vec![(vb, vec![(code::EV_KEY, code::BTN_SOUTH, 1)])]
        );
        // b back now is an unseated pad, and the old deadline frees nothing.
        let b2 = r.add_pad(pad("b"), t);
        assert_eq!(phys_of(&r, b2), None);
        r.tick(t + Duration::from_secs(61));
        assert_eq!(seats_of(&r)[1], seat(2, "p2", "d"));
        assert!(destroyed(&r.backend_mut().take()).is_empty());
    }

    /// What pad `key` sends for a press of South: the button code of its virtual pad.
    fn south_code(r: &mut Router<Fake>, key: PadKey) -> (u64, u16) {
        r.backend_mut().take();
        r.input(key, &[press(PadButton::South)]);
        let w = writes(&r.backend_mut().take());
        r.input(key, &[release(PadButton::South)]);
        r.backend_mut().take();
        assert_eq!(w.len(), 1, "{w:?}");
        assert_eq!(w[0].1.len(), 1, "{w:?}");
        (w[0].0, w[0].1[0].1)
    }

    #[test]
    fn seat_2_uses_player_2s_own_profile_and_a_guest_seat_the_defaults() {
        let (mut r, a, b, c) = three_players();
        let (v1, v2, v3) = (
            virtual_id(&r, a).unwrap(),
            virtual_id(&r, b).unwrap(),
            virtual_id(&r, c).unwrap(),
        );
        // Player 2 swaps A and B in their own profile; player 1 and p3 (no profile files: the
        // defaults, as a guest) keep the standard layout.
        assert_eq!(r.save_profile("p2", SWAP).0, Status::Ok);
        assert_eq!(r.assign_profile("p2", "global", "", "swap"), Status::Ok);
        assert_eq!(south_code(&mut r, b), (v2, code::BTN_EAST));
        assert_eq!(south_code(&mut r, a), (v1, code::BTN_SOUTH));
        assert_eq!(south_code(&mut r, c), (v3, code::BTN_SOUTH));
        // Player 1's own change leaves seat 2 alone.
        r.save_profile("p1", SWAP);
        r.assign_profile("p1", "global", "", "swap");
        assert_eq!(south_code(&mut r, a), (v1, code::BTN_EAST));
        assert_eq!(south_code(&mut r, b), (v2, code::BTN_EAST));
    }

    #[test]
    fn seat_2_pad_is_made_with_player_2s_profile() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        let b = r.add_pad(pad("b"), t0());
        sign_in(&mut r, a, "p1");
        assert_eq!(r.save_profile("p2", SWAP).0, Status::Ok);
        assert_eq!(r.assign_profile("p2", "global", "", "swap"), Status::Ok);
        assert_eq!(join(&mut r, b, "p2"), 2);
        app(&mut r, "i1", STK, "p1");
        settle(&mut r);
        let (v1, v2) = (virtual_id(&r, a).unwrap(), virtual_id(&r, b).unwrap());
        assert_eq!(south_code(&mut r, b), (v2, code::BTN_EAST));
        assert_eq!(south_code(&mut r, a), (v1, code::BTN_SOUTH));
    }

    #[test]
    fn seat_2_keeps_its_profile_after_a_hold_and_a_move() {
        let (mut r, _a, b, _c) = three_players();
        assert_eq!(r.save_profile("p2", SWAP).0, Status::Ok);
        assert_eq!(r.assign_profile("p2", "global", "", "swap"), Status::Ok);
        let vb = virtual_id(&r, b).unwrap();
        r.remove_pad_at(b, t0());
        // The same pad back within the hold: rebound, still player 2's mapping.
        let b2 = r.add_pad(pad("b"), t0());
        assert_eq!(virtual_id(&r, b2), Some(vb));
        assert_eq!(south_code(&mut r, b2), (vb, code::BTN_EAST));
        // A move to another pad keeps it too.
        let d = r.add_pad(pad("d"), t0());
        assert_eq!(join(&mut r, d, "p2"), 2);
        assert_eq!(south_code(&mut r, d), (vb, code::BTN_EAST));
    }

    #[test]
    fn a_leave_of_a_held_seat_destroys_its_virtual_pad() {
        let (mut r, _a, b, _c) = three_players();
        let vb = virtual_id(&r, b).expect("pad2");
        r.remove_pad_at(b, t0());
        r.backend_mut().take();
        assert_eq!(r.leave_player(2, t0()), Status::Ok);
        assert_eq!(destroyed(&r.backend_mut().take()), vec![vb]);
        let b2 = r.add_pad(pad("b"), t0());
        assert_eq!(phys_of(&r, b2), None);
    }

    #[test]
    fn lock_during_a_hold_clears_it_and_destroys_the_held_virtual_pads() {
        let (mut r, a, b, _c) = three_players();
        let t = t0();
        r.remove_pad_at(b, t);
        r.remove_pad_at(a, t);
        r.backend_mut().take();
        r.route_app("locked", "", "", "", "", SHELL, t);
        assert!(r.players().is_empty());
        assert!(r.holds.is_empty(), "the holds end with the seats");
        let mut gone = destroyed(&r.backend_mut().take());
        gone.sort_unstable();
        assert_eq!(gone, vec![1, 2, 3], "the held pad1 and pad2 and c's pad3");
        // p1 again: the pads that come back are not seated.
        let a2 = r.add_pad(pad("a"), t);
        let b2 = r.add_pad(pad("b"), t);
        signed_in(&mut r, "p1");
        assert_eq!(seats_of(&r), vec![seat(1, "p1", "")]);
        app(&mut r, "i2", STK, "p1");
        settle(&mut r);
        assert!(created(&r.backend_mut().take()).is_empty());
        let _ = (a2, b2);
    }

    #[test]
    fn a_hold_without_a_virtual_pad_gets_one_when_the_pad_is_back_in_the_app() {
        // The pad went in the shell: no virtual pad to keep; back in the app it is made with its seat.
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        let b = r.add_pad(pad("b"), t0());
        sign_in(&mut r, a, "p1");
        join(&mut r, b, "p2");
        let t = t0();
        r.remove_pad_at(b, t);
        assert_eq!(held_of(&r), vec![(1, false), (2, true)]);
        app(&mut r, "i1", STK, "p1");
        settle(&mut r);
        assert_eq!(created(&r.backend_mut().take()).len(), 1, "pad1 only");
        let b2 = r.add_pad(pad("b"), t);
        assert_eq!(phys_of(&r, b2).as_deref(), Some("ruya-input/pad2"));
    }

    #[test]
    fn rumble_after_the_rebind_reaches_the_new_pad() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        sign_in(&mut r, a, "p1");
        app(&mut r, "i1", STK, "p1");
        settle(&mut r);
        let strong = Rumble {
            strong: 40000,
            weak: 20000,
            length_ms: 500,
            delay_ms: 0,
        };
        let soft = Rumble {
            strong: 1000,
            ..strong
        };
        assert_eq!(r.ff_upload(1, 0, &strong), Ok(()));
        r.ff_play(1, 0, 1);
        r.backend_mut().take();
        let t = t0();
        r.remove_pad_at(a, t);
        let calls = r.backend_mut().take();
        assert!(
            !calls
                .iter()
                .any(|c| matches!(c, Call::FfPlay(..) | Call::FfErase(..))),
            "nothing goes to the gone pad: {calls:?}"
        );
        // While the pad is gone the game uploads another effect and plays: kept, nothing sent.
        assert_eq!(r.ff_upload(1, 1, &soft), Ok(()));
        r.ff_play(1, 1, 1);
        assert!(r.backend_mut().take().is_empty());
        // Back: both effects are uploaded to the new pad, and a play reaches it.
        let a2 = r.add_pad(pad("a"), t + Duration::from_secs(5));
        let uploads: Vec<Call> = r
            .backend_mut()
            .take()
            .into_iter()
            .filter(|c| matches!(c, Call::FfUpload(..)))
            .collect();
        assert_eq!(
            uploads,
            vec![Call::FfUpload(a2, -1, strong), Call::FfUpload(a2, -1, soft)]
        );
        r.ff_play(1, 0, 1);
        assert_eq!(r.backend_mut().take(), vec![Call::FfPlay(a2, 2, 1)]);
    }

    #[test]
    fn twin_connections_of_one_seated_id_give_the_seat_to_one_of_them() {
        // RUY-642: two connections with one stable id (two serial-less pads in one socket path).
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        let b1 = r.add_pad(pad("b"), t0());
        let b2 = r.add_pad(pad("b"), t0());
        sign_in(&mut r, a, "p1");
        assert_eq!(join(&mut r, b1, "p2"), 2);
        app(&mut r, "i1", STK, "p1");
        settle(&mut r);
        assert_eq!(phys_of(&r, b1).as_deref(), Some("ruya-input/pad2"));
        assert_eq!(phys_of(&r, b2), None, "one pad2 only");
        let slots: Vec<u32> = r
            .devices()
            .into_iter()
            .filter(|d| d.id == "b")
            .map(|d| d.slot)
            .collect();
        assert_eq!(slots, vec![2, 0]);
        // The seat's connection goes: the twin is the seat's pad now, on the same pad2, no hold.
        let vb = virtual_id(&r, b1);
        r.backend_mut().take();
        r.remove_pad_at(b1, t0());
        assert_eq!(virtual_id(&r, b2), vb);
        assert_eq!(held_of(&r), vec![(1, false), (2, false)]);
        let calls = r.backend_mut().take();
        assert!(created(&calls).is_empty() && destroyed(&calls).is_empty());
    }

    #[test]
    fn a_pad_that_connects_during_a_hold_gets_no_virtual_pad() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        let b = r.add_pad(pad("b"), t0());
        sign_in(&mut r, a, "p1");
        join(&mut r, b, "p2");
        app(&mut r, "i1", STK, "p1");
        settle(&mut r);
        let t = t0();
        r.remove_pad_at(b, t);
        // An unseated pad that connects during the hold gets nothing, not the held pad2.
        r.backend_mut().take();
        let c = r.add_pad(pad("c"), t);
        assert_eq!(phys_of(&r, c), None);
        assert!(created(&r.backend_mut().take()).is_empty());
        // It holds no seat when it vanishes; the held pad back takes its pad2 again.
        r.remove_pad_at(c, t);
        assert_eq!(held_of(&r), vec![(1, false), (2, true)]);
        let b2 = r.add_pad(pad("b"), t);
        assert_eq!(phys_of(&r, b2).as_deref(), Some("ruya-input/pad2"));
    }

    #[test]
    fn the_hold_is_60_s_and_the_test_setting_shortens_it() {
        assert_eq!(SEAT_HOLD, Duration::from_secs(60));
        assert_eq!(seat_hold_from_env(None), None);
        assert_eq!(seat_hold_from_env(Some("")), None);
        assert_eq!(seat_hold_from_env(Some("0")), None);
        assert_eq!(seat_hold_from_env(Some("-5")), None);
        assert_eq!(seat_hold_from_env(Some("abc")), None);
        assert_eq!(
            seat_hold_from_env(Some(" 5 ")),
            Some(Duration::from_secs(5))
        );
        let (mut r, _a, b, _c) = three_players();
        r.set_seat_hold(Duration::from_secs(5));
        let t = t0();
        r.remove_pad_at(b, t);
        r.tick(t + Duration::from_secs(5));
        assert_eq!(seats_of(&r).len(), 2, "seat 2 is free after 5 s");
    }

    #[test]
    fn the_journal_names_players_by_id_only() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        let b = r.add_pad(pad("b"), t0());
        tap(&mut r, a);
        r.take_notices();
        r.route_app("shell", "", "", "p1", "", SHELL, t0());
        let player = |r: &mut Router<Fake>| -> Vec<String> {
            journal(r)
                .into_iter()
                .filter(|l| l.starts_with("player "))
                .collect()
        };
        assert_eq!(player(&mut r), vec!["player 1 is ruya-p1 on a"]);
        join(&mut r, b, "p2");
        assert_eq!(player(&mut r), vec!["player 2 is ruya-p2 on b"]);
        r.leave_player(2, t0());
        assert_eq!(player(&mut r), vec!["player 2 left"]);
        r.route_app("locked", "", "", "", "", SHELL, t0());
        assert_eq!(player(&mut r), vec!["player 1 left"]);
    }

    // ---- the seat gate (on since RUY-122; RUY-121 round 2 ran with it off) ------------------

    fn virtual_id(r: &Router<Fake>, key: PadKey) -> Option<VirtualId> {
        r.pads[&key].virt.as_ref().map(|v| v.id)
    }

    #[test]
    fn an_unseated_pad_reaches_no_app() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        let b = r.add_pad(pad("b"), t0());
        // b signs in, so the seated b is pad1; the unseated a gets no virtual pad.
        sign_in(&mut r, b, "p1");
        app(&mut r, "i1", STK, "p1");
        settle(&mut r);
        let creations: Vec<(PadKey, String)> = r
            .backend_mut()
            .take()
            .iter()
            .filter_map(|c| match c {
                Call::Create(k, s) => Some((*k, s.phys.clone())),
                _ => None,
            })
            .collect();
        assert_eq!(creations, vec![(b, "ruya-input/pad1".to_owned())]);
        assert_eq!(seats_of(&r), vec![seat(1, "p1", "b")]);
        let rec = r.devices().into_iter().find(|d| d.id == "a").expect("a");
        assert_eq!((rec.slot, rec.profile.as_str()), (0, ""));
        // Its input reaches no virtual pad.
        r.input(a, &[press(PadButton::South)]);
        assert!(writes(&r.backend_mut().take()).is_empty());
        // Neither does a pad connected while the app is in front.
        let c = r.add_pad(pad("c"), t0());
        assert_eq!(phys_of(&r, c), None);
    }

    #[test]
    fn a_join_gives_a_seat_its_pad_and_a_leave_takes_it() {
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        let b = r.add_pad(pad("b"), t0());
        let c = r.add_pad(pad("c"), t0());
        sign_in(&mut r, a, "p1");
        app(&mut r, "i1", STK, "p1");
        settle(&mut r);
        assert_eq!((phys_of(&r, b), phys_of(&r, c)), (None, None));
        let va = virtual_id(&r, a);
        r.backend_mut().take();
        // c joins: it becomes pad2; a keeps its device, b still has none.
        assert_eq!(join(&mut r, c, "p2"), 2);
        assert_eq!(phys_of(&r, c).as_deref(), Some("ruya-input/pad2"));
        assert_eq!((virtual_id(&r, a), phys_of(&r, b)), (va, None));
        assert!(destroyed(&r.backend_mut().take()).is_empty());
        // c leaves: pad2 goes and c has none again; a is untouched.
        let vc = virtual_id(&r, c).expect("pad2");
        assert_eq!(r.leave_player(2, t0()), Status::Ok);
        assert_eq!(destroyed(&r.backend_mut().take()), vec![vc]);
        assert_eq!(phys_of(&r, c), None);
        assert_eq!(virtual_id(&r, a), va);
        assert_eq!(seats_of(&r), vec![seat(1, "p1", "a")]);
    }

    #[test]
    fn the_image_runs_with_the_seat_gate_on() {
        // RUY-122: "Who's playing?" seats a new pad, so the production router (the only one) keeps
        // an unseated pad from the game; local co-op is a join through the prompt.
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        let b = r.add_pad(pad("b"), t0());
        sign_in(&mut r, a, "p1");
        app(&mut r, "i1", STK, "p1");
        settle(&mut r);
        assert_eq!(phys_of(&r, a).as_deref(), Some("ruya-input/pad1"));
        assert_eq!(phys_of(&r, b), None);
    }

    // ---- a pad remembers its player (RUY-124) -------------------------------------------------

    /// Accounts that change under the test: the profiles that still exist, and the guests.
    struct Live {
        profiles: std::sync::Arc<std::sync::Mutex<Vec<&'static str>>>,
        guests: Vec<&'static str>,
        /// How many times the router asked (each is one `/etc/passwd` read in production).
        lookups: std::sync::Arc<std::sync::atomic::AtomicUsize>,
    }

    impl Accounts for Live {
        fn account(&self, profile: &str) -> Option<crate::accounts::Account> {
            self.lookups
                .fetch_add(1, std::sync::atomic::Ordering::SeqCst);
            self.profiles
                .lock()
                .expect("lock")
                .iter()
                .position(|p| *p == profile)
                .map(|i| crate::accounts::Account {
                    uid: 1001 + i as u32,
                    guest: self.guests.contains(&profile),
                })
        }
    }

    type Profiles = std::sync::Arc<std::sync::Mutex<Vec<&'static str>>>;

    type Lookups = std::sync::Arc<std::sync::atomic::AtomicUsize>;

    fn owner_router(guests: Vec<&'static str>) -> (Router<Fake>, Profiles) {
        let (r, profiles, _) = counted_router(guests);
        (r, profiles)
    }

    fn counted_router(guests: Vec<&'static str>) -> (Router<Fake>, Profiles, Lookups) {
        let profiles: Profiles =
            std::sync::Arc::new(std::sync::Mutex::new(vec!["p1", "p2", "p3", "g1"]));
        let lookups = Lookups::default();
        let r = Router::new(
            Fake::default(),
            Box::new(Live {
                profiles: profiles.clone(),
                guests,
                lookups: lookups.clone(),
            }),
        );
        (r, profiles, lookups)
    }

    fn owner_of(r: &Router<Fake>, key: PadKey) -> String {
        r.devices()
            .into_iter()
            .find(|d| d.id == r.pads[&key].info.id)
            .expect("record")
            .owner
    }

    #[test]
    fn a_pad_sign_in_and_a_join_record_the_pads_owner() {
        let (mut r, _) = owner_router(vec![]);
        let a = r.add_pad(pad("a"), t0());
        let b = r.add_pad(pad("b"), t0());
        assert_eq!(owner_of(&r, a), "");
        sign_in(&mut r, a, "p1");
        assert_eq!(owner_of(&r, a), "p1", "the sign-in");
        assert_eq!(owner_of(&r, b), "");
        assert_eq!(join(&mut r, b, "p2"), 2);
        assert_eq!(owner_of(&r, b), "p2", "the join");
        // The record is announced as it changes.
        assert!(r
            .take_notices()
            .iter()
            .any(|n| matches!(n, Notice::DeviceChanged(d) if d.id == "b" && d.owner == "p2")));
        // The last one wins, and a keyboard sign-in (no pad) records nothing.
        assert_eq!(join(&mut r, b, "p3"), 2);
        assert_eq!(owner_of(&r, b), "p3");
        r.route_app("locked", "", "", "", "", SHELL, t0());
        r.route_app("shell", "", "", "p2", "", SHELL, t0());
        assert_eq!(owner_of(&r, a), "p1");
        assert_eq!(owner_of(&r, b), "p3");
    }

    #[test]
    fn a_guest_is_never_a_pads_owner() {
        let (mut r, _) = owner_router(vec!["g1"]);
        let a = r.add_pad(pad("a"), t0());
        let b = r.add_pad(pad("b"), t0());
        sign_in(&mut r, a, "p1");
        assert_eq!(join(&mut r, b, "g1"), 2);
        assert_eq!(r.owners.get("b"), None, "not recorded");
        assert_eq!(owner_of(&r, b), "");
        // A guest signing in on a pad is not recorded either, and the earlier owner stays.
        let before = r.owners.get("a").map(str::to_owned);
        tap(&mut r, a);
        r.route_app("shell", "", "", "g1", "", SHELL, t0());
        assert_eq!(r.owners.get("a").map(str::to_owned), before);
    }

    /// Pad a was signed in as p1 and pad b joined as p2: each remembers its player.
    fn two_owned_pads() -> (Router<Fake>, Profiles, PadKey, PadKey) {
        let (mut r, profiles) = owner_router(vec![]);
        let a = r.add_pad(pad("a"), t0());
        let b = r.add_pad(pad("b"), t0());
        sign_in(&mut r, a, "p1");
        assert_eq!(join(&mut r, b, "p2"), 2);
        (r, profiles, a, b)
    }

    #[test]
    fn an_owner_whose_account_is_gone_reads_empty_and_is_dropped_at_the_next_write() {
        let (mut r, profiles, a, b) = two_owned_pads();
        profiles.lock().expect("lock").retain(|p| *p != "p2");
        assert_eq!(owner_of(&r, b), "", "p2 was deleted");
        assert_eq!(
            r.owners.get("b"),
            Some("p2"),
            "still in the list until a write"
        );
        assert_eq!(join(&mut r, a, "p3"), 3);
        assert_eq!(r.owners.get("b"), None, "dropped by that write");
        assert_eq!(owner_of(&r, a), "p3");
    }

    #[test]
    fn forgetting_a_profile_announces_each_pad_that_remembered_it() {
        let (mut r, profiles, _, b) = two_owned_pads();
        r.take_notices();
        // The account is deleted, then the shell forgets the profile (RUY-468).
        profiles.lock().expect("lock").retain(|p| *p != "p1");
        assert_eq!(r.forget_console_profile("p1"), Status::Ok);
        let changed: Vec<(String, String)> = r
            .take_notices()
            .into_iter()
            .filter_map(|n| match n {
                Notice::DeviceChanged(d) => Some((d.id, d.owner)),
                _ => None,
            })
            .collect();
        assert_eq!(
            changed,
            vec![("a".into(), "".into())],
            "one for the pad p1 owned, owner empty; b (p2) is untouched"
        );
        assert_eq!(owner_of(&r, b), "p2");
    }

    #[test]
    fn forgetting_a_profile_whose_account_is_still_there_changes_no_owner() {
        let (mut r, _) = owner_router(vec![]);
        let a = r.add_pad(pad("a"), t0());
        sign_in(&mut r, a, "p1");
        r.take_notices();
        assert_eq!(r.forget_console_profile("p1"), Status::Ok);
        assert!(!r
            .take_notices()
            .iter()
            .any(|n| matches!(n, Notice::DeviceChanged(_))));
        assert_eq!(owner_of(&r, a), "p1");
    }

    #[test]
    fn an_owner_is_read_from_the_accounts_once_per_record() {
        let (mut r, _, lookups) = counted_router(vec![]);
        let a = r.add_pad(pad("a"), t0());
        sign_in(&mut r, a, "p1");
        let before = lookups.load(std::sync::atomic::Ordering::SeqCst);
        let _ = owner_of(&r, a);
        assert_eq!(
            lookups.load(std::sync::atomic::Ordering::SeqCst) - before,
            1,
            "uid and guest come from one lookup"
        );
    }

    #[test]
    fn the_owners_survive_a_restart_of_the_service() {
        let dir = tempfile::tempdir().expect("dir");
        let (mut r, _) = owner_router(vec![]);
        r.set_owners(Owners::load(dir.path().to_path_buf()));
        let a = r.add_pad(pad("a"), t0());
        let b = r.add_pad(pad("b"), t0());
        sign_in(&mut r, a, "p1");
        assert_eq!(join(&mut r, b, "p2"), 2);
        let (mut again, _) = owner_router(vec![]);
        again.set_owners(Owners::load(dir.path().to_path_buf()));
        let b2 = again.add_pad(pad("b"), t0());
        assert_eq!(owner_of(&again, b2), "p2");
    }

    // ---- split-screen co-op under a game (RUY-681) -------------------------------------------

    /// The Dell of RUY-681: x (a Wii U Pro) signs p1 in, y (a DualSense) joins as `seat2`
    /// ("g1" is a temporary guest), and p1's game is in front with every pad made.
    fn coop(seat2: &str) -> (Router<Fake>, PadKey, PadKey) {
        let (mut r, _) = owner_router(vec!["g1"]);
        let x = r.add_pad(
            PadInfo {
                name: "Nintendo Wii Remote Pro Controller".into(),
                family: "nintendo".into(),
                model: String::new(),
                ..pad("x")
            },
            t0(),
        );
        let y = r.add_pad(pad("y"), t0());
        sign_in(&mut r, x, "p1");
        assert_eq!(join(&mut r, y, seat2), 2);
        app(&mut r, "i1", STK, "p1");
        settle(&mut r);
        r.take_notices();
        (r, x, y)
    }

    /// A press and a full stick on seat 2's pad reach pad2's device as they are (the defaults:
    /// a guest has no controller profiles, nor has p2 here), never pad1; the game's user can
    /// open pad2, and its record says it is routed to seat 2.
    fn seat_2_reaches_pad2(seat2: &str) {
        let (mut r, x, y) = coop(seat2);
        assert_eq!(phys_of(&r, x).as_deref(), Some("ruya-input/pad1"));
        assert_eq!(phys_of(&r, y).as_deref(), Some("ruya-input/pad2"));
        let (v1, v2) = (virtual_id(&r, x).unwrap(), virtual_id(&r, y).unwrap());
        r.backend_mut().take();
        r.input(
            y,
            &[
                press(PadButton::South),
                PadInput::Axis(PadAxis::LeftX, STICK_MAX),
            ],
        );
        assert_eq!(
            writes(&r.backend_mut().take()),
            vec![(
                v2,
                vec![
                    (code::EV_KEY, code::BTN_SOUTH, 1),
                    (code::EV_ABS, code::ABS_X, STICK_MAX)
                ]
            )]
        );
        r.input(x, &[press(PadButton::East)]);
        assert_eq!(
            writes(&r.backend_mut().take()),
            vec![(v1, vec![(code::EV_KEY, code::BTN_EAST, 1)])]
        );
        // pad2's node, once udev announced it, carries the one ACL entry of the game's user (p1,
        // uid 1001), so the game can open it.
        let sysname = sysname_of(r.pads[&y].virt.as_ref().unwrap());
        r.udev_event(&udev("add", &sysname));
        let acl = r.backend().acls.get("/dev/input/event17").cloned();
        let acl = acl.unwrap_or_default();
        assert!(acl::is_only_user(&acl, 1001), "pad2's ACL is p1's");
        let rec = r.devices().into_iter().find(|d| d.id == "y").expect("y");
        assert_eq!(
            (rec.slot, rec.profile.as_str(), rec.routed),
            (2, seat2, true)
        );
    }

    #[test]
    fn a_temporary_guest_in_seat_2_reaches_pad2_under_the_game() {
        seat_2_reaches_pad2("g1");
    }

    #[test]
    fn a_kept_profile_in_seat_2_reaches_pad2_under_the_game() {
        seat_2_reaches_pad2("p2");
    }

    #[test]
    fn every_seat_has_its_pad_when_the_game_comes_in_front_and_a_focus_change_makes_none() {
        let (mut r, _) = owner_router(vec!["g1"]);
        let x = r.add_pad(pad("x"), t0());
        let y = r.add_pad(pad("y"), t0());
        let z = r.add_pad(pad("z"), t0());
        sign_in(&mut r, x, "p1");
        join(&mut r, y, "g1");
        join(&mut r, z, "p2");
        // The SetRoute "app" for the new instance makes every seat's pad, before any udev event.
        app(&mut r, "i1", STK, "p1");
        let made: Vec<String> = created(&r.backend_mut().take())
            .into_iter()
            .map(|s| s.phys)
            .collect();
        assert_eq!(
            made,
            vec!["ruya-input/pad1", "ruya-input/pad2", "ruya-input/pad3"]
        );
        // The Hub over the game and the game in front again (the focus moving away and back) make
        // and destroy nothing.
        settle(&mut r);
        r.backend_mut().take();
        r.route_app("overlay", "i1", STK, "p1", "xbox", SHELL, t0());
        app(&mut r, "i1", STK, "p1");
        let calls = r.backend_mut().take();
        assert!(created(&calls).is_empty() && destroyed(&calls).is_empty());
    }

    #[test]
    fn a_seat_whose_pad_goes_keeps_its_virtual_pad_past_the_hold_until_the_game_ends() {
        // The Dell of RUY-681: the DualSense powers off mid-race and stays off past the hold.
        let (mut r, x, y) = coop("g1");
        let (v1, v2) = (virtual_id(&r, x).unwrap(), virtual_id(&r, y).unwrap());
        r.input(y, &[press(PadButton::South)]);
        r.backend_mut().take();
        let t = t0();
        r.remove_pad_at(y, t);
        r.tick(t + SEAT_HOLD + Duration::from_secs(1));
        // The seat ends (the player is gone), pad2 does not: one neutral frame and nothing else.
        assert_eq!(seats_of(&r), vec![seat(1, "p1", "x")]);
        let calls = r.backend_mut().take();
        assert!(destroyed(&calls).is_empty(), "{calls:?}");
        assert_eq!(
            writes(&calls),
            vec![(v2, vec![(code::EV_KEY, code::BTN_SOUTH, 0)])]
        );
        assert!(r.backend().alive.contains(&v2));
        let lines = journal(&mut r);
        assert!(
            lines.contains(&"virtual pad ruya-input/pad2 stays quiet: its seat has no pad".into()),
            "{lines:?}"
        );
        // The game's rumble on the quiet pad is kept, nothing reaches a pad.
        let rumble = Rumble {
            strong: 1000,
            weak: 1000,
            length_ms: 100,
            delay_ms: 0,
        };
        assert_eq!(r.ff_upload(v2, 0, &rumble), Ok(()));
        r.ff_play(v2, 0, 1);
        assert!(r.backend_mut().take().is_empty());
        // The Hub over the game and back: still there.
        r.route_app("overlay", "i1", STK, "p1", "xbox", SHELL, t0());
        app(&mut r, "i1", STK, "p1");
        r.tick(t + SEAT_HOLD * 3);
        assert!(destroyed(&r.backend_mut().take()).is_empty());
        // The game ends: pad1 and pad2 go with it.
        r.route_app("shell", "", "", "p1", "", SHELL, t0());
        let mut gone = destroyed(&r.backend_mut().take());
        gone.sort_unstable();
        assert_eq!(gone, vec![v1, v2]);
        assert!(r.idle.is_empty());
    }

    #[test]
    fn pad_numbers_stay_across_a_hold_its_end_and_a_rejoin() {
        let (mut r, _a, b, c) = three_players();
        let (vb, vc) = (virtual_id(&r, b).unwrap(), virtual_id(&r, c).unwrap());
        let t = t0();
        r.remove_pad_at(b, t);
        r.remove_pad_at(c, t);
        r.tick(t + SEAT_HOLD);
        assert_eq!(seats_of(&r), vec![seat(1, "p1", "a")]);
        r.backend_mut().take();
        // p3 is back first: seat 3 and its own pad3 again, not the lowest free seat (2).
        let c2 = r.add_pad(pad("c"), t + SEAT_HOLD);
        assert_eq!(join(&mut r, c2, "p3"), 3);
        assert_eq!(virtual_id(&r, c2), Some(vc));
        // A newcomer gets the next number the game has no pad for (4): one hotplug.
        let d = r.add_pad(pad("d"), t + SEAT_HOLD);
        assert_eq!(join(&mut r, d, "p4"), 4);
        assert_eq!(phys_of(&r, d).as_deref(), Some("ruya-input/pad4"));
        let calls = r.backend_mut().take();
        assert_eq!(created(&calls).len(), 1, "{calls:?}");
        // p2 back: seat 2 and its pad2; a press reaches it.
        let b2 = r.add_pad(pad("b"), t + SEAT_HOLD);
        assert_eq!(join(&mut r, b2, "p2"), 2);
        assert_eq!(virtual_id(&r, b2), Some(vb));
        assert_eq!(south_code(&mut r, b2), (vb, code::BTN_SOUTH));
        assert!(destroyed(&r.backend_mut().take()).is_empty());
        // With every free seat's number taken by a quiet pad, a newcomer takes one over (its own
        // controller profiles), rather than a new device.
        r.remove_pad_at(b2, t + SEAT_HOLD);
        r.tick(t + SEAT_HOLD * 2);
        assert_eq!(r.idle.keys().copied().collect::<Vec<_>>(), vec![2]);
        assert_eq!(r.save_profile("p5", SWAP).0, Status::Ok);
        assert_eq!(r.assign_profile("p5", "global", "", "swap"), Status::Ok);
        let e = r.add_pad(pad("e"), t + SEAT_HOLD * 2);
        assert_eq!(join(&mut r, e, "p5"), 2);
        assert_eq!(virtual_id(&r, e), Some(vb));
        assert_eq!(south_code(&mut r, e), (vb, code::BTN_EAST));
        let calls = r.backend_mut().take();
        assert!(created(&calls).is_empty() && destroyed(&calls).is_empty());
        // Leaving through the Hub (LeavePlayer) destroys the seat's pad, also a quiet one.
        r.remove_pad_at(e, t + SEAT_HOLD * 2);
        r.tick(t + SEAT_HOLD * 3);
        r.backend_mut().take();
        assert_eq!(r.leave_player(2, t0()), Status::Ok);
        assert_eq!(destroyed(&r.backend_mut().take()), vec![vb]);
        assert!(r.idle.is_empty());
    }

    // ---- PreparePads (RUY-837) ----------------------------------------------------------------

    /// The `PadsPrepared` notices since the last call (the rest is dropped).
    fn prepared(r: &mut Router<Fake>) -> Vec<(String, String, Status)> {
        r.take_notices()
            .into_iter()
            .filter_map(|n| match n {
                Notice::PadsPrepared {
                    app_id,
                    profile,
                    status,
                    ..
                } => Some((app_id, profile, status)),
                _ => None,
            })
            .collect()
    }

    fn done(app_id: &str, status: Status) -> Vec<(String, String, Status)> {
        vec![(app_id.to_owned(), "p1".to_owned(), status)]
    }

    #[test]
    fn prepared_pads_are_ready_before_the_game_and_its_first_route_keeps_them() {
        // Neverball opens its pad once at start-up (the Dell, 0.0.90): the pads and their ACLs
        // must be there before the game runs, while the shell is still in front.
        let mut r = router();
        let a = r.add_pad(pad("a"), t0());
        let b = r.add_pad(pad("b"), t0());
        sign_in(&mut r, a, "p1");
        join(&mut r, b, "p2");
        r.backend_mut().take();
        r.take_notices();
        assert_eq!(r.prepare_app(STK, "p1", "xbox", t0()), Status::Ok);
        assert_eq!(
            order(&r.backend_mut().take()),
            vec![
                format!("create {a} ruya-input/pad1"),
                format!("create {b} ruya-input/pad2"),
            ]
        );
        // No route change, and no answer before the ACLs are set.
        assert_eq!(r.route(), Route::Shell);
        let notices = r.take_notices();
        assert!(
            !notices
                .iter()
                .any(|n| matches!(n, Notice::RouteChanged { .. } | Notice::PadsPrepared { .. })),
            "{notices:?}"
        );
        r.udev_event(&udev_node("add", "input101", "/dev/input/event21"));
        assert!(prepared(&mut r).is_empty(), "pad2 is not ready yet");
        r.udev_event(&udev_node("add", "input102", "/dev/input/event22"));
        assert_eq!(
            order(&r.backend_mut().take()),
            vec!["acl /dev/input/event21", "acl /dev/input/event22"]
        );
        assert_eq!(prepared(&mut r), done(STK, Status::Ok));
        assert!(acl::is_only_user(
            &r.backend().acls["/dev/input/event21"],
            P1_UID
        ));
        // Pad input still navigates the shell, and reaches no virtual pad.
        r.input(a, &[press(PadButton::South)]);
        r.input(a, &[release(PadButton::South)]);
        let calls = r.backend_mut().take();
        assert!(!nav(&calls).is_empty(), "{calls:?}");
        assert!(
            !calls.iter().any(|c| matches!(c, Call::Write(..))),
            "{calls:?}"
        );
        // The shell, an overlay over another game, then the game's own window: the same devices.
        let (va, vb) = (virtual_id(&r, a), virtual_id(&r, b));
        assert_eq!(
            r.route_app("shell", "", "", "p1", "", SHELL, t0()),
            Status::Ok
        );
        assert_eq!(
            r.route_app("overlay", "old", RACER, "p1", "xbox", SHELL, t0()),
            Status::Ok
        );
        assert_eq!(
            r.route_app("overlay", "", "", "p1", "", SHELL, t0()),
            Status::Ok
        );
        app(&mut r, "i1", STK, "p1");
        let calls = r.backend_mut().take();
        assert!(
            created(&calls).is_empty() && destroyed(&calls).is_empty(),
            "{calls:?}"
        );
        assert_eq!((virtual_id(&r, a), virtual_id(&r, b)), (va, vb));
        assert!(journal(&mut r)
            .iter()
            .any(|l| l == &format!("prepared pads for {STK} bound to instance 'i1'")));
        assert_eq!(south_code(&mut r, a).0, va.expect("pad1"));
        // Bound: they are the instance's pads now, gone with it as before.
        assert_eq!(
            r.route_app("shell", "", "", "p1", "", SHELL, t0()),
            Status::Ok
        );
        assert_eq!(destroyed(&r.backend_mut().take()).len(), 2);
    }

    #[test]
    fn preparing_pads_is_refused_outside_the_shell_and_answers_at_once_with_no_pad() {
        let mut r = router();
        // Nobody signed in: the route's profile is "".
        assert_eq!(r.prepare_app(STK, "p1", "xbox", t0()), Status::NotAllowed);
        assert_eq!(
            r.prepare_app("neverball", "p1", "xbox", t0()),
            Status::Invalid
        );
        for word in ["", "auto", "XBOX"] {
            assert_eq!(r.prepare_app(STK, "p1", word, t0()), Status::Invalid);
        }
        assert_eq!(
            r.prepare_app(STK, "root", "xbox", t0()),
            Status::UnknownProfile
        );
        assert_eq!(
            r.prepare_app(STK, "Bad!", "xbox", t0()),
            Status::UnknownProfile
        );
        // A keyboard sign-in: no seated pad, nothing to wait for.
        assert_eq!(
            r.route_app("shell", "", "", "p1", "", SHELL, t0()),
            Status::Ok
        );
        r.take_notices();
        assert_eq!(
            r.prepare_app(STK, "p2", "xbox", t0()),
            Status::NotAllowed,
            "not the route's"
        );
        assert_eq!(r.prepare_app(STK, "p1", "xbox", t0()), Status::Ok);
        assert_eq!(prepared(&mut r), done(STK, Status::Ok));
        // Again: answered again, nothing made.
        assert_eq!(r.prepare_app(STK, "p1", "xbox", t0()), Status::Ok);
        assert_eq!(prepared(&mut r), done(STK, Status::Ok));
        app(&mut r, "i1", STK, "p1");
        assert_eq!(
            r.prepare_app(RACER, "p1", "xbox", t0()),
            Status::NotAllowed,
            "a game is in front"
        );
        assert_eq!(
            r.route_app("locked", "", "", "", "", SHELL, t0()),
            Status::Ok
        );
        assert_eq!(r.prepare_app(STK, "p1", "xbox", t0()), Status::NotAllowed);
    }

    #[test]
    fn a_preparation_ends_with_a_lock_another_game_or_its_time() {
        let start = t0();
        let mut r = router();
        let a = r.add_pad(pad("a"), start);
        sign_in(&mut r, a, "p1");
        // A lock before the ACL: the waiting call learns it, the pad goes.
        assert_eq!(r.prepare_app(STK, "p1", "xbox", start), Status::Ok);
        assert_eq!(
            r.route_app("locked", "", "", "", "", SHELL, start),
            Status::Ok
        );
        assert_eq!(prepared(&mut r), done(STK, Status::NotAllowed));
        assert_eq!(destroyed(&r.backend_mut().take()).len(), 1);
        // Another game prepared: the first one's answer, then new pads for the second.
        sign_in(&mut r, a, "p1");
        assert_eq!(r.prepare_app(STK, "p1", "xbox", start), Status::Ok);
        assert_eq!(r.prepare_app(RACER, "p1", "xbox", start), Status::Ok);
        assert_eq!(prepared(&mut r), done(STK, Status::NotAllowed));
        let calls = r.backend_mut().take();
        assert_eq!((created(&calls).len(), destroyed(&calls).len()), (2, 1));
        // Another app comes to the front: its own pads, the prepared ones go.
        app(&mut r, "i9", STK, "p1");
        assert_eq!(prepared(&mut r), done(RACER, Status::NotAllowed));
        let calls = r.backend_mut().take();
        assert_eq!((created(&calls).len(), destroyed(&calls).len()), (1, 1));
        // No route takes them: they go after PREPARE_TTL.
        assert_eq!(
            r.route_app("shell", "", "", "p1", "", SHELL, start),
            Status::Ok
        );
        r.backend_mut().take();
        assert_eq!(r.prepare_app(STK, "p1", "xbox", start), Status::Ok);
        r.udev_event(&udev_node("add", "input105", "/dev/input/event25"));
        assert_eq!(prepared(&mut r), done(STK, Status::Ok));
        r.tick(start + PREPARE_TTL - Duration::from_secs(1));
        assert!(destroyed(&r.backend_mut().take()).is_empty());
        r.tick(start + PREPARE_TTL);
        assert_eq!(destroyed(&r.backend_mut().take()).len(), 1);
        assert!(journal(&mut r)
            .iter()
            .any(|l| l == &format!("prepared pads for {STK} were not used in 60 s")));
        app(&mut r, "i1", STK, "p1");
        assert_eq!(
            created(&r.backend_mut().take()).len(),
            1,
            "made again for the game"
        );
        // An ACL that cannot be set: answered "failed" once the udev fallback ran.
        assert_eq!(
            r.route_app("shell", "", "", "p1", "", SHELL, start),
            Status::Ok
        );
        r.backend_mut().acl_fails = true;
        r.take_notices();
        assert_eq!(r.prepare_app(STK, "p1", "xbox", start), Status::Ok);
        r.tick(start + UDEV_FALLBACK - Duration::from_millis(1));
        assert!(prepared(&mut r).is_empty());
        r.tick(start + UDEV_FALLBACK);
        assert_eq!(prepared(&mut r), done(STK, Status::Failed));
    }

    // ---- a held game's pads during a preparation (RUY-840) ------------------------------------

    /// Game `i1` (STK) runs with pad a and is held behind Home (`overlay`); RACER is prepared.
    fn held_then_prepared(start: Instant) -> (Router<Fake>, PadKey, VirtualId) {
        let mut r = router();
        let a = r.add_pad(pad("a"), start);
        sign_in(&mut r, a, "p1");
        app(&mut r, "i1", STK, "p1");
        settle(&mut r);
        let va = virtual_id(&r, a).expect("the held game's pad");
        assert_eq!(
            r.route_app("overlay", "i1", STK, "p1", "xbox", SHELL, start),
            Status::Ok
        );
        r.backend_mut().take();
        r.take_notices();
        assert_eq!(r.prepare_app(RACER, "p1", "xbox", start), Status::Ok);
        let calls = r.backend_mut().take();
        assert!(destroyed(&calls).is_empty(), "{calls:?}");
        assert_eq!(created(&calls).len(), 1);
        assert_ne!(virtual_id(&r, a), Some(va));
        (r, a, va)
    }

    #[test]
    fn a_failed_launch_gives_the_held_game_its_pads_back() {
        let start = t0();
        let (mut r, a, va) = held_then_prepared(start);
        assert_eq!(prepared(&mut r).len(), 0);
        // The shell may say `overlay` for the held game meanwhile: the preparation waits on.
        assert_eq!(
            r.route_app("overlay", "i1", STK, "p1", "xbox", SHELL, start),
            Status::Ok
        );
        assert!(r.stash.is_some() && r.prepared.is_some());
        assert_eq!(
            r.route_app("app", "i1", STK, "p1", "xbox", SHELL, start),
            Status::Ok
        );
        assert_eq!(prepared(&mut r), done(RACER, Status::NotAllowed));
        let calls = r.backend_mut().take();
        assert!(created(&calls).is_empty(), "{calls:?}");
        assert_eq!(
            destroyed(&calls).len(),
            1,
            "only the prepared pad: {calls:?}"
        );
        assert!(!destroyed(&calls).contains(&va));
        assert_eq!(virtual_id(&r, a), Some(va));
        assert_eq!(south_code(&mut r, a).0, va);
        assert!(r.stash.is_none());
    }

    #[test]
    fn the_new_games_first_route_destroys_the_held_pads_and_binds_the_prepared_ones() {
        let start = t0();
        let (mut r, a, va) = held_then_prepared(start);
        let vb = virtual_id(&r, a).unwrap();
        app(&mut r, "i2", RACER, "p1");
        let calls = r.backend_mut().take();
        assert_eq!(destroyed(&calls), vec![va], "{calls:?}");
        assert!(created(&calls).is_empty());
        assert_eq!(virtual_id(&r, a), Some(vb));
        assert!(r.stash.is_none());
        assert_eq!(south_code(&mut r, a).0, vb);
        // Gone with the new game, nothing else left.
        assert_eq!(
            r.route_app("shell", "", "", "p1", "", SHELL, start),
            Status::Ok
        );
        assert_eq!(destroyed(&r.backend_mut().take()), vec![vb]);
    }

    #[test]
    fn an_unused_preparation_expires_and_the_held_game_has_its_pads_again() {
        let start = t0();
        let (mut r, a, va) = held_then_prepared(start);
        r.tick(start + PREPARE_TTL);
        let calls = r.backend_mut().take();
        assert_eq!(destroyed(&calls).len(), 1, "{calls:?}");
        assert!(created(&calls).is_empty());
        assert_eq!(virtual_id(&r, a), Some(va));
        let lines = journal(&mut r);
        assert!(lines
            .iter()
            .any(|l| l == &format!("prepared pads for {RACER} were not used in 60 s")));
        assert!(lines
            .iter()
            .any(|l| l == "pads of instance 'i1' are the game's again: the preparation expired"));
        app(&mut r, "i1", STK, "p1");
        assert_eq!(south_code(&mut r, a).0, va);
    }

    #[test]
    fn a_third_game_prepared_gives_the_held_pads_back_and_sets_them_aside_again() {
        let start = t0();
        let (mut r, a, va) = held_then_prepared(start);
        assert_eq!(
            r.prepare_app("org.ruyaos.Third", "p1", "xbox", start),
            Status::Ok
        );
        let calls = r.backend_mut().take();
        assert_eq!(destroyed(&calls).len(), 1, "{calls:?}");
        assert_eq!(created(&calls).len(), 1);
        assert!(!destroyed(&calls).contains(&va));
        // The held game is still the one to get them back.
        assert_eq!(
            r.route_app("app", "i1", STK, "p1", "xbox", SHELL, start),
            Status::Ok
        );
        assert_eq!(virtual_id(&r, a), Some(va));
    }

    #[test]
    fn a_lock_or_a_profile_switch_leaves_no_set_aside_pad() {
        let start = t0();
        for (route, profile) in [("locked", ""), ("shell", "p2")] {
            let (mut r, _a, va) = held_then_prepared(start);
            assert_eq!(
                r.route_app(route, "", "", profile, "", SHELL, start),
                Status::Ok
            );
            let calls = r.backend_mut().take();
            assert_eq!(destroyed(&calls).len(), 2, "{route}: {calls:?}");
            assert!(destroyed(&calls).contains(&va), "{route}");
            assert!(r.stash.is_none(), "{route}");
            assert!(r.pads.values().all(|p| p.virt.is_none()) && r.idle.is_empty());
        }
    }

    #[test]
    fn a_preparation_with_no_held_game_sets_nothing_aside() {
        let start = t0();
        let mut r = router();
        let a = r.add_pad(pad("a"), start);
        sign_in(&mut r, a, "p1");
        assert_eq!(r.prepare_app(STK, "p1", "xbox", start), Status::Ok);
        assert!(r.stash.is_none());
        // An owner with no instance (a preparation) is not a held game either.
        assert_eq!(r.prepare_app(RACER, "p1", "xbox", start), Status::Ok);
        assert!(r.stash.is_none());
    }

    #[test]
    fn set_aside_pads_cannot_be_opened_by_the_new_game_and_open_again_on_return() {
        let start = t0();
        let (mut r, a, va) = held_then_prepared(start);
        let sysname = sysname_of(&r.stash.as_ref().unwrap().pads[&a]);
        let node_a = format!("/dev/input/event-{sysname}");
        let _ = va;
        // The held game's node was opened for the profile; set aside it is closed.
        assert_eq!(r.backend().acls[&node_a], acl::closed());
        assert!(!acl::is_only_user(&r.backend().acls[&node_a], P1_UID));
        r.route_app("app", "i1", STK, "p1", "xbox", SHELL, start);
        assert!(acl::is_only_user(&r.backend().acls[&node_a], P1_UID));
    }

    #[test]
    fn a_preparation_that_ends_after_the_held_game_exited_leaves_no_pad() {
        let start = t0();
        let (mut r, _a, _va) = held_then_prepared(start);
        assert_eq!(
            r.route_app("shell", "", "", "p1", "", SHELL, start),
            Status::Ok
        );
        r.backend_mut().take();
        r.tick(start + PREPARE_TTL);
        assert!(r.stash.is_none() && r.prepared.is_none());
        assert!(r.pads.values().all(|p| p.virt.is_none()) && r.idle.is_empty());
        let calls = r.backend_mut().take();
        assert!(created(&calls).is_empty(), "{calls:?}");
    }

    #[test]
    fn a_pad_unplugged_while_set_aside_loses_its_held_pad() {
        let start = t0();
        let (mut r, a, va) = held_then_prepared(start);
        r.remove_pad_at(a, start);
        let calls = r.backend_mut().take();
        assert!(destroyed(&calls).contains(&va), "{calls:?}");
        assert!(r.stash.as_ref().is_some_and(|s| s.pads.is_empty()));
    }

    // ---- pads that match their controller (RUY-2302) ----------------------------------------

    /// Where the tests' uhid pads are: `<UHID><address with dashes>/<part>/inputN/eventN`.
    const UHID: &str = "/devices/virtual/misc/uhid/0003:";

    /// STK comes to the front for p1 as a game that gets matched pads.
    fn matched(r: &mut Router<Fake>, instance: &str) {
        game(r, instance, STK, "p1", "match");
    }

    fn xbox_pad(id: &str) -> PadInfo {
        PadInfo {
            name: "Xbox Wireless Controller".into(),
            family: "xbox".into(),
            model: String::new(),
            ..pad(id)
        }
    }

    fn switch_pad(id: &str) -> PadInfo {
        PadInfo {
            name: "Pro Controller".into(),
            family: "nintendo".into(),
            model: "switch_pro".into(),
            ..pad(id)
        }
    }

    /// The udev event of the node `event<n>` that is `part` of the pad with `address`.
    fn part_event(action: &str, address: &str, part: &str, n: u32) -> UdevEvent {
        UdevEvent {
            action: action.into(),
            subsystem: "input".into(),
            devpath: format!(
                "{UHID}{}/{part}/input{n}/event{n}",
                address.replace(':', "-")
            ),
            devname: format!("/dev/input/event{n}"),
            origin: "own".into(),
        }
    }

    /// The address of the DualSense that `key` has.
    fn address_of(r: &Router<Fake>, key: PadKey) -> String {
        r.backend().uhid[&virtual_id(r, key).expect("a virtual pad")].clone()
    }

    /// udev processes the nodes of the pad with `address`, in the order the driver makes them, from
    /// `event<n>` (the pad) on: motion, and a DualSense's touchpad and headset jack.
    fn nodes_appear(r: &mut Router<Fake>, address: &str, n: u32, now: Instant) {
        let parts = ["pad", "motion", "touchpad", "jack"];
        let some = if r.backend().switches.contains(address) {
            2
        } else {
            4
        };
        for (i, part) in parts[..some].iter().enumerate() {
            r.udev_event_at(&part_event("add", address, part, n + i as u32), now);
        }
    }

    /// The nodes whose ACL was written, in order.
    fn acl_writes(calls: &[Call]) -> Vec<String> {
        calls
            .iter()
            .filter_map(|c| match c {
                Call::WriteAcl(node) => Some(node.clone()),
                _ => None,
            })
            .collect()
    }

    fn reports(calls: &[Call]) -> Vec<(VirtualId, dualsense::Controls)> {
        calls
            .iter()
            .filter_map(|c| match c {
                Call::Report(id, c, ..) => Some((*id, *c)),
                _ => None,
            })
            .collect()
    }

    /// What became of the devices: `+D`, `+S` and `+X` made (a DualSense, a Switch Pro, an Xbox pad), `-`
    /// destroyed.
    fn makes(calls: &[Call]) -> String {
        calls
            .iter()
            .filter_map(|c| match c {
                Call::Create(_, s) => Some(match s.made {
                    Made::Matched(Kind::DualSense, _) => "+D",
                    Made::Matched(Kind::SwitchPro, _) => "+S",
                    Made::Xbox360 => "+X",
                }),
                Call::Destroy(_) => Some("-"),
                _ => None,
            })
            .collect()
    }

    /// A PlayStation pad in a game, its DualSense (the address) made and none of its nodes there yet.
    fn coming_up(r: Router<Fake>, start: Instant) -> (Router<Fake>, PadKey, String) {
        coming_up_as(r, pad("a"), start)
    }

    fn coming_up_as(
        mut r: Router<Fake>,
        info: PadInfo,
        start: Instant,
    ) -> (Router<Fake>, PadKey, String) {
        let a = r.add_pad(info, start);
        sign_in(&mut r, a, "p1");
        matched(&mut r, "i1");
        let address = address_of(&r, a);
        (r, a, address)
    }

    /// A PlayStation pad in a game with its DualSense ready; its journal and calls are dropped.
    fn in_game(start: Instant) -> (Router<Fake>, PadKey, VirtualId) {
        in_game_as(pad("a"), start)
    }

    fn in_game_as(info: PadInfo, start: Instant) -> (Router<Fake>, PadKey, VirtualId) {
        let (mut r, a, address) = coming_up_as(router(), info, start);
        nodes_appear(&mut r, &address, 20, start);
        let id = virtual_id(&r, a).expect("a virtual pad");
        assert!(r.pads[&a].virt.as_ref().is_some_and(|v| v.ready));
        r.backend_mut().take();
        r.take_notices();
        (r, a, id)
    }

    #[test]
    fn a_playstation_pad_is_a_dualsense_only_in_a_game_that_gets_matched_pads() {
        let play = |app_id: &str, pads: &str, info: PadInfo| {
            let mut r = router();
            let a = r.add_pad(info, t0());
            sign_in(&mut r, a, "p1");
            game(&mut r, "i1", app_id, "p1", pads);
            let routed = makes(&r.backend_mut().take());
            assert_eq!(
                r.route_app("shell", "", "", "p1", "", SHELL, t0()),
                Status::Ok
            );
            r.backend_mut().take();
            assert_eq!(r.prepare_app(app_id, "p1", pads, t0()), Status::Ok);
            assert_eq!(makes(&r.backend_mut().take()), routed, "prepared");
            routed
        };
        assert_eq!(play(STK, "match", pad("a")), "+D");
        assert_eq!(play(STK, "xbox", pad("a")), "+X");
        assert_eq!(play(STK, "match", xbox_pad("a")), "+X");
        // The kit finds its pads by a phys that a DualSense's nodes do not have.
        assert_eq!(play("org.ruyaos.RomManager", "match", pad("a")), "+X");
        // A Nintendo pad is a Switch Pro in the same places,
        assert_eq!(play(STK, "match", switch_pad("a")), "+S");
        assert_eq!(play(STK, "xbox", switch_pad("a")), "+X");
        assert_eq!(
            play("org.ruyaos.RomManager", "match", switch_pad("a")),
            "+X"
        );
        // but not one whose triggers would be lost on it.
        let gamecube = |analog_triggers| PadInfo {
            capabilities: crate::caps::describe(
                None,
                &crate::caps::Probe {
                    analog_triggers,
                    ..Default::default()
                },
            ),
            ..switch_pad("a")
        };
        assert_eq!(play(STK, "match", gamecube(true)), "+X");
        assert_eq!(play(STK, "match", gamecube(false)), "+S");
    }

    #[test]
    fn a_switch_pro_is_ready_with_its_two_nodes_and_its_motion_is_read() {
        let start = t0();
        let (mut r, a, address) = coming_up_as(router(), switch_pad("a"), start);
        r.udev_event_at(&part_event("add", &address, "pad", 20), start);
        assert!(r.settling());
        assert!(acl_writes(&r.backend_mut().take()).is_empty());
        r.udev_event_at(&part_event("add", &address, "motion", 21), start);
        assert!(!r.settling());
        let calls = r.backend_mut().take();
        assert_eq!(
            acl_writes(&calls),
            ["/dev/input/event21", "/dev/input/event20"],
            "the pad's own node last"
        );
        assert_eq!(sensing(&calls), format!("+{a}:1"));
        turn(&mut r, a, TURNING, 1_000);
        let said = whole_reports(&r.backend_mut().take());
        assert!(matches!(said[..], [(_, _, TURNING, _)]), "{said:?}");
        // Held: once at rest. The device goes on from there by itself (`switchpro::Voice`).
        r.route_app("overlay", "i1", STK, "p1", "match", SHELL, start);
        r.route_app("overlay", "i1", STK, "p1", "match", SHELL, start);
        let said = whole_reports(&r.backend_mut().take());
        assert!(matches!(said[..], [(_, _, Sensors::REST, _)]), "{said:?}");
    }

    #[test]
    fn a_button_reaches_a_switch_pro_by_its_own_report() {
        // Two pulls that are the same to a pad whose triggers are buttons.
        let (mut r, a, id) = in_game_as(switch_pad("a"), t0());
        r.input(a, &[PadInput::Axis(PadAxis::LeftTrigger, TRIGGER_MAX)]);
        assert_eq!(reports(&r.backend_mut().take()).len(), 1);
        r.input(a, &[PadInput::Axis(PadAxis::LeftTrigger, TRIGGER_MAX / 2)]);
        assert!(reports(&r.backend_mut().take()).is_empty());
        r.input(a, &[press(PadButton::Guide)]);
        assert!(reports(&r.backend_mut().take()).is_empty());
        r.input(a, &[press(PadButton::South)]);
        let said = reports(&r.backend_mut().take());
        assert!(matches!(said[..], [(i, _)] if i == id), "{said:?}");
    }

    #[test]
    fn a_game_keeps_its_pads_whatever_a_later_call_says() {
        let start = t0();
        let (mut r, a, id) = in_game(start);
        // The same run: back from the overlay, and under it.
        for route in ["app", "overlay", "app"] {
            assert_eq!(
                r.route_app(route, "i1", STK, "p1", "xbox", SHELL, start),
                Status::Ok
            );
        }
        assert_eq!(makes(&r.backend_mut().take()), "");
        assert_eq!(virtual_id(&r, a), Some(id));
        // A pad that joins it now is matched too.
        let b = r.add_pad(pad("b"), start);
        assert_eq!(join(&mut r, b, "p2"), 2);
        assert_eq!(makes(&r.backend_mut().take()), "+D");
        // Set aside for a game with Xbox pads, and back.
        r.route_app("overlay", "i1", STK, "p1", "xbox", SHELL, start);
        assert_eq!(r.prepare_app(OTHER, "p1", "xbox", start), Status::Ok);
        assert_eq!(makes(&r.backend_mut().take()), "+X+X");
        app(&mut r, "i1", STK, "p1");
        assert_eq!(virtual_id(&r, a), Some(id));
        r.backend_mut().take();
        r.remove_pad_at(b, start);
        let c = r.add_pad(pad("c"), start);
        assert_eq!(join(&mut r, c, "p2"), 2);
        assert_eq!(makes(&r.backend_mut().take()), "", "the seat's DualSense");
        // Prepared pads: the route that takes them does not change them.
        r.route_app("shell", "", "", "p1", "", SHELL, start);
        assert_eq!(r.prepare_app(STK, "p1", "xbox", start), Status::Ok);
        r.backend_mut().take();
        matched(&mut r, "i2");
        let d = r.add_pad(pad("d"), start);
        assert_eq!(join(&mut r, d, "p3"), 3);
        assert_eq!(makes(&r.backend_mut().take()), "+X", "only the new one");
    }

    #[test]
    fn preparing_the_same_game_with_other_pads_makes_them_anew() {
        let start = t0();
        let mut r = router();
        let a = r.add_pad(pad("a"), start);
        sign_in(&mut r, a, "p1");
        for (pads, made) in [
            ("xbox", "+X"),
            ("match", "-+D"),
            ("match", ""),
            ("xbox", "-+X"),
        ] {
            assert_eq!(r.prepare_app(STK, "p1", pads, start), Status::Ok);
            assert_eq!(makes(&r.backend_mut().take()), made, "{pads}");
        }
        assert_eq!(
            r.prepare_app("org.ruyaos.RomManager", "p1", "match", start),
            Status::Ok
        );
        r.backend_mut().take();
        // The same pads for an app that always gets Xbox ones.
        assert_eq!(
            r.prepare_app("org.ruyaos.RomManager", "p1", "xbox", start),
            Status::Ok
        );
        assert_eq!(makes(&r.backend_mut().take()), "");
    }

    #[test]
    fn what_an_app_gets_of_a_pad_follows_the_virtual_pad_it_can_open() {
        use crate::caps::{describe, model, Part, Probe};
        let found = describe(
            model(0x054c, 0x0ce6),
            &Probe {
                buttons: true,
                motion: Part::Usable,
                touchpad: Part::Usable,
                ..Probe::default()
            },
        );
        let start = t0();
        let mut r = router();
        let info = PadInfo {
            capabilities: found,
            ..pad("a")
        };
        let a = r.add_pad(info, start);
        sign_in(&mut r, a, "p1");
        let outputs = |r: &Router<Fake>| -> Vec<&str> {
            let (status, caps) = r.capabilities("a");
            assert_eq!(status, Status::Ok);
            caps.iter().filter(|c| c.output).map(|c| c.name).collect()
        };
        // Each time it changes the device record is announced.
        let announced = |r: &mut Router<Fake>| {
            let said = r.take_notices();
            said.iter().any(|n| matches!(n, Notice::DeviceChanged(_)))
        };
        let all = ["buttons", "gyro", "accelerometer", "touchpad"];
        assert_eq!(outputs(&r), ["buttons"], "no virtual pad");
        matched(&mut r, "i1");
        r.take_notices();
        assert_eq!(outputs(&r), ["buttons"], "it may still become an Xbox pad");
        let address = address_of(&r, a);
        nodes_appear(&mut r, &address, 20, start);
        assert_eq!(outputs(&r), all);
        assert!(announced(&mut r));
        r.route_app("overlay", "i1", STK, "p1", "match", SHELL, start);
        assert_eq!(outputs(&r), all, "held");
        r.take_notices();
        assert_eq!(r.prepare_app(OTHER, "p1", "xbox", start), Status::Ok);
        assert_eq!(outputs(&r), ["buttons"], "set aside");
        assert!(announced(&mut r));
        matched(&mut r, "i1");
        assert_eq!(outputs(&r), all, "back");
        assert!(announced(&mut r));
        app(&mut r, "i2", OTHER, "p1");
        assert_eq!(outputs(&r), ["buttons"], "a game with Xbox pads");
        assert!(announced(&mut r));
    }

    /// The devices a game can open or find a player on: never two for one seat, and no other device
    /// is there. Gives what each seat has, by number.
    fn one_each(r: &Router<Fake>) -> String {
        let of = |pads: &mut dyn Iterator<Item = &Virtual>| -> BTreeMap<u32, (VirtualId, &str)> {
            let mut seats = BTreeMap::new();
            for v in pads {
                let kind = match v.made {
                    Made::Matched(Kind::DualSense, _) => "D",
                    Made::Matched(Kind::SwitchPro, _) => "S",
                    Made::Xbox360 => "X",
                };
                let two = seats.insert(v.n, (v.id, kind));
                assert_eq!(two, None, "seat {} has two devices", v.n);
            }
            seats
        };
        let held = r.holds.values().filter_map(|p| p.virt.as_ref());
        let live = r.pads.values().filter_map(|p| p.virt.as_ref());
        let now = of(&mut live.chain(r.idle.values()).chain(held));
        let aside = r.stash.as_ref().map_or_else(BTreeMap::new, |s| {
            of(&mut s.pads.values().chain(s.idle.values()))
        });
        // No device but these, and none of a set-aside game open to anyone.
        let known: BTreeSet<VirtualId> = now.values().chain(aside.values()).map(|v| v.0).collect();
        assert_eq!(known, r.backend().alive);
        let shut = r.stash.iter().flat_map(|s| s.pads.values());
        for node in shut.flat_map(|v| &v.nodes).filter_map(|n| n.node.as_ref()) {
            // One that came while its game was aside has no entry of ours: closed as udev made it.
            let entry = r.backend().acls.get(node);
            assert!(entry.is_none_or(|e| *e == acl::closed()), "{node}");
        }
        now.iter()
            .map(|(n, (_, kind))| format!("{n}{kind}"))
            .collect()
    }

    #[test]
    fn a_player_never_has_two_controllers_in_a_game() {
        let start = t0();
        let mut r = router();
        let a = r.add_pad(pad("a"), start);
        let b = r.add_pad(pad("b"), start);
        sign_in(&mut r, a, "p1");
        assert_eq!(join(&mut r, b, "p2"), 2);
        assert_eq!(r.prepare_app(STK, "p1", "match", start), Status::Ok);
        assert_eq!(one_each(&r), "1D2D", "prepared");
        // Player 1's comes up, player 2's does not.
        let address = address_of(&r, a);
        nodes_appear(&mut r, &address, 20, start);
        r.tick(start + MATCH_DEADLINE);
        assert_eq!(one_each(&r), "1D2X", "one fell back");
        matched(&mut r, "i1");
        assert_eq!(one_each(&r), "1D2X", "bound");
        r.remove_pad_at(b, start);
        assert_eq!(one_each(&r), "1D2X", "its seat is held");
        let b = r.add_pad(pad("b"), start);
        assert_eq!(one_each(&r), "1D2X", "it is back");
        r.remove_pad_at(b, start);
        r.tick(start + SEAT_HOLD);
        assert_eq!(one_each(&r), "1D2X", "its seat is quiet");
        let c = r.add_pad(xbox_pad("c"), start);
        assert_eq!(join(&mut r, c, "p2"), 2);
        assert_eq!(one_each(&r), "1D2X", "another family");
        let d = r.add_pad(pad("d"), start);
        assert_eq!(join(&mut r, d, "p2"), 2);
        assert_eq!(one_each(&r), "1D2D", "and back");
        r.route_app("overlay", "i1", STK, "p1", "match", SHELL, start);
        assert_eq!(r.prepare_app(OTHER, "p1", "xbox", start), Status::Ok);
        assert_eq!(one_each(&r), "1X2X", "the held game's are set aside");
        matched(&mut r, "i1");
        assert_eq!(one_each(&r), "1D2D", "the held game is back");
        r.route_app("overlay", "i1", STK, "p1", "match", SHELL, start);
        assert_eq!(r.prepare_app(OTHER, "p1", "xbox", start), Status::Ok);
        app(&mut r, "i2", OTHER, "p1");
        assert_eq!(one_each(&r), "1X2X", "the next game");
        r.route_app("shell", "", "", "p1", "", SHELL, start);
        assert_eq!(one_each(&r), "", "Home");
    }

    #[test]
    fn a_held_game_never_takes_the_pads_of_a_second_start_of_its_app() {
        let start = t0();
        for overlay_between in [false, true] {
            let (mut r, a, id) = in_game(start);
            r.route_app("overlay", "i1", STK, "p1", "match", SHELL, start);
            r.take_notices();
            assert_eq!(r.prepare_app(STK, "p1", "xbox", start), Status::Ok);
            assert_eq!(makes(&r.backend_mut().take()), "+X");
            if overlay_between {
                r.route_app("overlay", "i1", STK, "p1", "match", SHELL, start);
                assert_eq!(makes(&r.backend_mut().take()), "", "both wait");
                assert_eq!(one_each(&r), "1X");
            }
            matched(&mut r, "i1");
            // The prepared pad goes, and who waits for it hears so.
            assert_eq!(makes(&r.backend_mut().take()), "-");
            let said = prepared(&mut r);
            assert_eq!(said, done(STK, Status::NotAllowed));
            assert_eq!((virtual_id(&r, a), one_each(&r)), (Some(id), "1D".into()));
            // The next start finds nothing of it: with nothing prepared it gets pads of its own.
            assert!(r.prepared.is_none() && r.stash.is_none());
            app(&mut r, "i2", STK, "p1");
            assert_eq!(makes(&r.backend_mut().take()), "-+X");
        }
    }

    #[test]
    fn a_second_start_of_a_held_games_app_takes_the_pads_prepared_for_it() {
        let start = t0();
        let (mut r, a, id) = in_game(start);
        r.route_app("overlay", "i1", STK, "p1", "match", SHELL, start);
        assert_eq!(r.prepare_app(STK, "p1", "xbox", start), Status::Ok);
        let made = virtual_id(&r, a);
        r.backend_mut().take();
        app(&mut r, "i2", STK, "p1");
        assert_eq!(destroyed(&r.backend_mut().take()), [id]);
        assert_eq!(virtual_id(&r, a), made);
        // One that never comes: its pads go in their time, and the held game has its own again.
        let (mut r, a, id) = in_game(start);
        r.route_app("overlay", "i1", STK, "p1", "match", SHELL, start);
        assert_eq!(r.prepare_app(STK, "p1", "xbox", start), Status::Ok);
        r.backend_mut().take();
        r.tick(start + PREPARE_TTL);
        assert_eq!(makes(&r.backend_mut().take()), "-");
        assert_eq!(virtual_id(&r, a), Some(id));
        assert!(r.prepared.is_none() && r.stash.is_none());
    }

    /// The runs that have pads now, set aside or not, and which pads each gets.
    fn runs(r: &Router<Fake>) -> BTreeMap<String, PadChoice> {
        let aside = r.stash.as_ref().map(|s| &s.owner);
        let owners = r.owner.iter().chain(aside);
        let bound = owners.filter(|o| !o.instance.is_empty());
        bound.map(|o| (o.instance.clone(), o.pads)).collect()
    }

    #[test]
    fn whatever_happens_a_player_has_one_controller_and_a_run_keeps_its_pads() {
        for seed in 0..1500_u32 {
            // The generator of the C standard's example: the same walks at every run.
            let mut state = seed;
            let mut pick = |n: u32| {
                state = state.wrapping_mul(1_103_515_245).wrapping_add(12_345);
                (state >> 16) % n
            };
            let mut now = t0();
            let mut r = router();
            let first = r.add_pad(pad("a"), now);
            sign_in(&mut r, first, "p1");
            let mut node = 100;
            let mut walk = Vec::new();
            for _ in 0..40 {
                let before = runs(&r);
                let id = ["a", "b", "c"][pick(3) as usize];
                let key = r
                    .pads
                    .iter()
                    .find(|(_, p)| p.info.id == id)
                    .map(|(&k, _)| k);
                let word = ["match", "xbox"][pick(2) as usize];
                let app_id = [STK, OTHER][pick(2) as usize];
                // Two runs of the one app, one of the other.
                let run = [("i1", STK), ("i2", STK), ("i3", OTHER)][pick(3) as usize];
                let step = pick(8);
                walk.push((step, id, word, app_id, run.0));
                match (step, key) {
                    (0, Some(key)) => {
                        r.remove_pad_at(key, now);
                    }
                    (0, None) => {
                        let info = [pad, xbox_pad, switch_pad][pick(3) as usize](id);
                        r.add_pad(info, now);
                    }
                    (1, _) => {
                        let who = ["p2", "p3"][pick(2) as usize];
                        r.join_player(id, who, now);
                    }
                    (2, _) => {
                        r.leave_player(2 + pick(2), now);
                    }
                    (3, _) => {
                        r.prepare_app(app_id, "p1", word, now);
                    }
                    (4 | 5, _) => {
                        let route = if step == 4 { "app" } else { "overlay" };
                        r.route_app(route, run.0, run.1, "p1", word, SHELL, now);
                    }
                    (6, _) => {
                        if pick(4) == 0 {
                            r.route_app("shell", "", "", "p1", "", SHELL, now);
                        }
                        let waits = [UDEV_FALLBACK, MATCH_DEADLINE, PREPARE_TTL, SEAT_HOLD];
                        now += waits[pick(4) as usize];
                        r.tick(now);
                    }
                    _ => {
                        // The driver has made the nodes of every matched pad.
                        let all: Vec<String> = r.backend().uhid.values().cloned().collect();
                        for address in all {
                            nodes_appear(&mut r, &address, node, now);
                            node += 4;
                        }
                    }
                }
                let told = format!("seed {seed}: {walk:?}");
                let has = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| one_each(&r)));
                let has = has.unwrap_or_else(|_| panic!("{told}"));
                if r.route == Route::App {
                    let here = |p: &Player| p.held_until.is_none() && !p.device_id.is_empty();
                    for player in r.seats.players().into_iter().filter(here) {
                        let seat = player.slot.to_string();
                        assert!(has.contains(&seat), "player {seat} has no pad, {told}");
                    }
                }
                for (run, pads) in runs(&r) {
                    let had = before.get(&run).copied().unwrap_or(pads);
                    assert_eq!(had, pads, "run {run}, {told}");
                }
            }
        }
    }

    #[test]
    fn after_a_fallback_the_next_game_gets_a_dualsense_again() {
        let start = t0();
        let mut r = router();
        r.backend_mut().no_uhid = true;
        let a = r.add_pad(pad("a"), start);
        sign_in(&mut r, a, "p1");
        matched(&mut r, "i1");
        r.backend_mut().no_uhid = false;
        matched(&mut r, "i1");
        assert_eq!(makes(&r.backend_mut().take()), "+X", "this run keeps it");
        matched(&mut r, "i2");
        assert_eq!(makes(&r.backend_mut().take()), "-+D");
    }

    #[test]
    fn a_dualsense_is_ready_when_all_three_nodes_are_open_to_the_profile() {
        let start = t0();
        let mut r = router();
        let a = r.add_pad(pad("a"), start);
        sign_in(&mut r, a, "p1");
        assert_eq!(r.prepare_app(STK, "p1", "match", start), Status::Ok);
        let address = address_of(&r, a);
        assert!(r.settling());
        // The jack is no part of it, and two nodes are not enough.
        r.udev_event_at(&part_event("add", &address, "pad", 20), start);
        r.udev_event_at(&part_event("add", &address, "jack", 23), start);
        r.udev_event_at(&part_event("add", &address, "touchpad", 22), start);
        r.tick(start);
        assert!(acl_writes(&r.backend_mut().take()).is_empty());
        assert!(prepared(&mut r).is_empty());
        r.udev_event_at(&part_event("add", &address, "motion", 21), start);
        // The pad's own node last: a game that opens it finds the others open.
        let nodes = [
            "/dev/input/event21",
            "/dev/input/event22",
            "/dev/input/event20",
        ];
        assert_eq!(acl_writes(&r.backend_mut().take()), nodes);
        for node in nodes {
            assert!(acl::is_only_user(&r.backend().acls[node], P1_UID), "{node}");
        }
        assert!(!r.backend().acls.contains_key("/dev/input/event23"));
        assert_eq!(prepared(&mut r), done(STK, Status::Ok));
        assert!(!r.settling());
        // The game takes the same device.
        matched(&mut r, "i1");
        r.tick(start + UDEV_FALLBACK);
        assert_eq!(makes(&r.backend_mut().take()), "");
    }

    #[test]
    fn each_node_gets_its_entry_again_after_an_event_and_only_that_one() {
        let start = t0();
        let (mut r, a, _) = in_game(start);
        let address = address_of(&r, a);
        for (part, n) in [("pad", 20), ("motion", 21), ("touchpad", 22)] {
            let node = format!("/dev/input/event{n}");
            // logind's uaccess builtin rewrote it.
            r.backend_mut().acls.insert(node.clone(), acl::closed());
            r.udev_event_at(&part_event("change", &address, part, n), start);
            assert_eq!(acl_writes(&r.backend_mut().take()), [node.as_str()]);
            assert!(acl::is_only_user(&r.backend().acls[&node], P1_UID));
        }
        r.udev_event_at(&part_event("change", &address, "jack", 23), start);
        assert!(acl_writes(&r.backend_mut().take()).is_empty());
    }

    #[test]
    fn a_pad_with_an_address_of_no_pad_here_is_open_to_nobody() {
        let start = t0();
        let (mut r, _, _) = in_game(start);
        nodes_appear(&mut r, "02:52:09:00:00:01", 40, start);
        assert!(acl_writes(&r.backend_mut().take()).is_empty());
        assert!(journal(&mut r).is_empty());
    }

    /// Two players in a game, a PlayStation pad each; no node of their DualSenses is there yet.
    fn two_matched(start: Instant) -> (Router<Fake>, PadKey, PadKey) {
        let mut r = router();
        let a = r.add_pad(pad("a"), start);
        let b = r.add_pad(pad("b"), start);
        sign_in(&mut r, a, "p1");
        assert_eq!(join(&mut r, b, "p2"), 2);
        matched(&mut r, "i1");
        (r, a, b)
    }

    #[test]
    fn two_players_nodes_are_told_apart_by_address_and_pad2_waits_for_pad1() {
        let start = t0();
        let (mut r, a, b) = two_matched(start);
        let (one, two) = (address_of(&r, a), address_of(&r, b));
        assert_ne!(one, two);
        r.backend_mut().take();
        nodes_appear(&mut r, &two, 30, start);
        // Pad1 is not there yet: pad2 waits, and is not given up for it.
        assert!(acl_writes(&r.backend_mut().take()).is_empty());
        r.udev_event_at(&part_event("add", &one, "pad", 20), start);
        r.udev_event_at(&part_event("add", &one, "motion", 21), start);
        r.udev_event_at(&part_event("add", &one, "touchpad", 22), start);
        assert_eq!(
            acl_writes(&r.backend_mut().take()),
            [21, 22, 20, 31, 32, 30].map(|n| format!("/dev/input/event{n}"))
        );
        r.tick(start + MATCH_DEADLINE);
        assert_eq!(makes(&r.backend_mut().take()), "");
    }

    #[test]
    fn a_dualsense_whose_driver_takes_no_report_yet_is_not_ready() {
        // Until its first report the driver's node says that both sticks are pushed up and left.
        let start = t0();
        let mut r = router();
        r.backend_mut().deaf = true;
        let (mut r, _, address) = coming_up(r, start);
        nodes_appear(&mut r, &address, 20, start);
        assert!(acl_writes(&r.backend_mut().take()).is_empty());
        r.tick(start + MATCH_DEADLINE / 2);
        assert!(r.settling());
        r.backend_mut().deaf = false;
        r.tick(start + MATCH_DEADLINE / 2);
        assert_eq!(acl_writes(&r.backend_mut().take()).len(), 3);
        assert!(!r.settling());
        // Never: the Xbox pad.
        let mut r = router();
        r.backend_mut().deaf = true;
        let (mut r, _, address) = coming_up(r, start);
        nodes_appear(&mut r, &address, 20, start);
        r.tick(Instant::now() + MATCH_DEADLINE);
        assert_eq!(makes(&r.backend_mut().take()), "+D-+X");
        assert!(journal(&mut r)
            .iter()
            .any(|l| l.contains("no DualSense (its first report did not arrive in 400 ms)")));
    }

    #[test]
    fn a_matched_pad_that_never_comes_up_is_an_xbox_pad_inside_the_shells_second() {
        // No driver (no node at all), hid-generic (one node), a sensor missing.
        type Info = fn(&str) -> PadInfo;
        let d = (pad as Info, "DualSense", "+D");
        let s = (switch_pad as Info, "Switch Pro", "+S");
        for ((info, kind, made), parts, said) in [
            (d, &[][..], "no motion, touchpad, pad node"),
            (d, &["pad"], "no motion, touchpad node"),
            (d, &["pad", "touchpad"], "no motion node"),
            (d, &["pad", "motion"], "no touchpad node"),
            (s, &[], "no motion, pad node"),
            (s, &["pad"], "no motion node"),
            (s, &["motion"], "no pad node"),
        ] {
            let start = t0();
            let mut r = router();
            let a = r.add_pad(info("a"), start);
            sign_in(&mut r, a, "p1");
            assert_eq!(r.prepare_app(STK, "p1", "match", start), Status::Ok);
            let address = address_of(&r, a);
            for (i, part) in parts.iter().enumerate() {
                r.udev_event_at(&part_event("add", &address, part, 20 + i as u32), start);
            }
            r.tick(start + MATCH_DEADLINE - Duration::from_millis(1));
            assert_eq!(makes(&r.backend_mut().take()), made);
            r.take_notices();
            // The loop comes by a little after the deadline: the journal says when.
            let late = start + MATCH_DEADLINE + Duration::from_millis(12);
            r.tick(late);
            // Never two devices in one seat: the old one goes first.
            assert_eq!(makes(&r.backend_mut().take()), "-+X");
            let lines = journal(&mut r);
            let line = format!(
                "virtual pad ruya-input/pad1: no {kind} ({said} from udev in 412 ms): an Xbox pad instead"
            );
            assert_eq!(lines.iter().filter(|&l| *l == line).count(), 1, "{lines:?}");
            let sysname = sysname_of(r.pads[&a].virt.as_ref().unwrap());
            r.udev_event_at(&udev("add", &sysname), late);
            assert_eq!(prepared(&mut r), done(STK, Status::Ok));
            assert_eq!(phys_of(&r, a).as_deref(), Some("ruya-input/pad1"));
            // It stays so for this game: no second try, also when the pad comes back.
            r.tick(late + MATCH_DEADLINE);
            assert!(!journal(&mut r)
                .iter()
                .any(|l| l.contains("an Xbox pad instead")));
            matched(&mut r, "i1");
            r.remove_pad_at(a, late);
            r.add_pad(info("a"), late);
            assert_eq!(makes(&r.backend_mut().take()), "");
        }
    }

    #[test]
    fn a_uhid_that_does_not_open_gives_the_xbox_pad_at_once() {
        for (info, kind) in [(pad("a"), "DualSense"), (switch_pad("a"), "Switch Pro")] {
            let mut r = router();
            r.backend_mut().no_uhid = true;
            let a = r.add_pad(info, t0());
            sign_in(&mut r, a, "p1");
            matched(&mut r, "i1");
            assert_eq!(makes(&r.backend_mut().take()), "+X");
            let line = format!("no {kind} (Permission denied): an Xbox pad instead");
            assert!(journal(&mut r).iter().any(|l| l.contains(&line)));
            assert!(!r.settling());
        }
    }

    #[test]
    fn a_dualsense_whose_acl_cannot_be_set_is_replaced_at_the_next_tick() {
        let start = t0();
        let (mut r, a, address) = coming_up(router(), start);
        r.backend_mut().acl_fails = true;
        nodes_appear(&mut r, &address, 20, start);
        assert!(!r.pads[&a].virt.as_ref().unwrap().ready);
        r.backend_mut().acl_fails = false;
        r.take_notices();
        r.tick(start);
        assert_eq!(makes(&r.backend_mut().take()), "+D-+X");
        let lines = journal(&mut r);
        assert!(
            lines.iter().any(|l| l.contains("no DualSense (the ACL of")),
            "{lines:?}"
        );
    }

    #[test]
    fn a_dualsense_gets_whole_reports_with_the_remaps_and_never_the_guide_button() {
        let (mut r, a, id) = in_game(t0());
        r.input(a, &[press(PadButton::South)]);
        let mut want = dualsense::controls(&PadState::default());
        want[6] |= 1 << 5;
        assert_eq!(reports(&r.backend_mut().take()), [(id, want)]);
        r.input(a, &[release(PadButton::South)]);
        r.backend_mut().take();
        r.input(a, &[press(PadButton::Guide)]);
        r.input(a, &[release(PadButton::Guide)]);
        assert!(reports(&r.backend_mut().take()).is_empty());
        r.save_profile("p1", SWAP);
        r.assign_profile("p1", "global", "", "swap");
        r.backend_mut().take();
        r.input(a, &[press(PadButton::South)]);
        want[6] = 8 | 1 << 6;
        assert_eq!(reports(&r.backend_mut().take()), [(id, want)]);
    }

    #[test]
    fn a_held_dualsense_says_neutral_once_and_then_nothing() {
        let (mut r, a, id) = in_game(t0());
        r.input(a, &[press(PadButton::South)]);
        r.backend_mut().take();
        r.route_app("overlay", "i1", STK, "p1", "xbox", SHELL, t0());
        let rest = dualsense::controls(&PadState::default());
        assert_eq!(reports(&r.backend_mut().take()), [(id, rest)]);
        r.input(a, &[PadInput::Axis(PadAxis::LeftX, STICK_MAX)]);
        r.tick(t0() + UDEV_FALLBACK);
        r.route_app("overlay", "i1", STK, "p1", "xbox", SHELL, t0());
        let calls = r.backend_mut().take();
        assert!(reports(&calls).is_empty(), "{calls:?}");
        assert_eq!(makes(&calls), "");
    }

    #[test]
    fn a_games_rumble_is_one_effect_that_holds_until_the_next_level() {
        let (mut r, a, id) = in_game(t0());
        let level = |strong, weak| Motors { strong, weak };
        let effect = |strong: u16, weak: u16| Rumble {
            strong: strong * 257,
            weak: weak * 257,
            length_ms: 0,
            delay_ms: 0,
        };
        let ff = |r: &mut Router<Fake>| -> Vec<Call> {
            let calls = r.backend_mut().take().into_iter();
            calls
                .filter(|c| matches!(c, Call::FfUpload(..) | Call::FfPlay(..)))
                .collect()
        };
        r.set_motors(id, Motors::default());
        assert!(ff(&mut r).is_empty(), "nothing to stop");
        r.set_motors(id, level(255, 1));
        let calls = ff(&mut r);
        let [Call::FfUpload(pad, -1, first), Call::FfPlay(_, physical, 1)] = calls[..] else {
            panic!("{calls:?}");
        };
        assert_eq!((pad, first), (a, effect(255, 1)));
        r.set_motors(id, level(255, 1));
        assert!(ff(&mut r).is_empty(), "the driver repeats itself");
        // A new level changes the effect that plays.
        r.set_motors(id, level(10, 0));
        assert_eq!(ff(&mut r), [Call::FfUpload(a, physical, effect(10, 0))]);
        r.set_motors(id, Motors::default());
        assert_eq!(ff(&mut r), [Call::FfPlay(a, physical, 0)]);
        // Held: what plays stops, and what the game says is dropped.
        r.set_motors(id, level(10, 0));
        ff(&mut r);
        r.route_app("overlay", "i1", STK, "p1", "xbox", SHELL, t0());
        assert_eq!(ff(&mut r), [Call::FfPlay(a, physical, 0)]);
        r.set_motors(id, level(200, 200));
        assert!(ff(&mut r).is_empty());
        // Back in the game the same level plays again.
        matched(&mut r, "i1");
        r.backend_mut().take();
        r.set_motors(id, level(10, 0));
        assert_eq!(ff(&mut r).last(), Some(&Call::FfPlay(a, physical, 1)));
    }

    /// Seat 2 of a game, its pad `b` a PlayStation one with its DualSense ready.
    fn seat_2_matched(start: Instant) -> (Router<Fake>, PadKey, VirtualId) {
        let mut r = router();
        let a = r.add_pad(xbox_pad("a"), start);
        let b = r.add_pad(pad("b"), start);
        sign_in(&mut r, a, "p1");
        assert_eq!(join(&mut r, b, "p2"), 2);
        matched(&mut r, "i1");
        assert_eq!(makes(&r.backend_mut().take()), "+X+D");
        let sysname = sysname_of(r.pads[&a].virt.as_ref().unwrap());
        r.udev_event_at(&udev("add", &sysname), start);
        let address = address_of(&r, b);
        nodes_appear(&mut r, &address, 20, start);
        let id = virtual_id(&r, b).expect("pad2");
        assert!(r.pads[&b].virt.as_ref().is_some_and(|v| v.ready));
        r.backend_mut().take();
        (r, b, id)
    }

    #[test]
    fn a_pad_of_another_kind_that_takes_a_moved_seat_gets_its_own_device() {
        let (mut r, _, _) = seat_2_matched(t0());
        let c = r.add_pad(xbox_pad("c"), t0());
        assert_eq!(join(&mut r, c, "p2"), 2);
        assert_eq!(makes(&r.backend_mut().take()), "-+X");
        assert_eq!(phys_of(&r, c).as_deref(), Some("ruya-input/pad2"));
        // And back: a new DualSense.
        let d = r.add_pad(pad("d"), t0());
        assert_eq!(join(&mut r, d, "p2"), 2);
        assert_eq!(makes(&r.backend_mut().take()), "-+D");
        // Two kinds that match are two kinds; a like pad keeps the device.
        for (id, info, made) in [
            ("e", switch_pad("e"), "-+S"),
            ("f", switch_pad("f"), ""),
            ("g", pad("g"), "-+D"),
        ] {
            let key = r.add_pad(info, t0());
            assert_eq!(join(&mut r, key, "p2"), 2);
            assert_eq!(makes(&r.backend_mut().take()), made, "{id}");
        }
    }

    #[test]
    fn a_pad_of_another_kind_that_takes_a_quiet_seat_gets_its_own_device() {
        let start = t0();
        let (mut r, b, _) = seat_2_matched(start);
        r.remove_pad_at(b, start);
        r.tick(start + SEAT_HOLD);
        assert!(r.idle.contains_key(&2));
        assert_eq!(makes(&r.backend_mut().take()), "");
        let c = r.add_pad(xbox_pad("c"), t0());
        assert_eq!(join(&mut r, c, "p2"), 2);
        assert_eq!(makes(&r.backend_mut().take()), "-+X");
        assert!(r.idle.is_empty());
    }

    #[test]
    fn a_held_seat_taken_back_by_a_pad_of_another_kind_gets_its_own_device() {
        // One stable id, another family: a pad switched to another mode.
        let start = t0();
        let (mut r, b, _) = seat_2_matched(start);
        r.remove_pad_at(b, start);
        r.backend_mut().take();
        let b = r.add_pad(xbox_pad("b"), start);
        assert_eq!(makes(&r.backend_mut().take()), "-+X");
        assert_eq!(phys_of(&r, b).as_deref(), Some("ruya-input/pad2"));
        assert!(r.holds.is_empty());
    }

    #[test]
    fn a_pad_of_the_same_kind_takes_the_seats_dualsense() {
        let start = t0();
        let (mut r, b, id) = seat_2_matched(start);
        let address = address_of(&r, b);
        r.remove_pad_at(b, start);
        // An event on a node while the seat has no pad: answered when a pad is back.
        r.backend_mut()
            .acls
            .insert("/dev/input/event22".into(), acl::closed());
        r.udev_event_at(&part_event("change", &address, "touchpad", 22), start);
        let b = r.add_pad(pad("b"), start);
        assert_eq!(virtual_id(&r, b), Some(id));
        assert!(acl::is_only_user(
            &r.backend().acls["/dev/input/event22"],
            P1_UID
        ));
        let d = r.add_pad(pad("d"), start);
        assert_eq!(join(&mut r, d, "p2"), 2);
        assert_eq!(virtual_id(&r, d), Some(id));
        assert_eq!(makes(&r.backend_mut().take()), "");
    }

    #[test]
    fn a_node_that_appears_while_the_seat_has_no_pad_is_not_lost() {
        let start = t0();
        let mut r = router();
        let a = r.add_pad(pad("a"), start);
        sign_in(&mut r, a, "p1");
        matched(&mut r, "i1");
        let (id, address) = (virtual_id(&r, a), address_of(&r, a));
        r.remove_pad_at(a, start);
        nodes_appear(&mut r, &address, 20, start);
        assert!(acl_writes(&r.backend_mut().take()).is_empty());
        let a = r.add_pad(pad("a"), start);
        r.tick(start);
        assert_eq!(virtual_id(&r, a), id);
        assert!(r.pads[&a].virt.as_ref().is_some_and(|v| v.ready));
    }

    #[test]
    fn all_nodes_of_a_set_aside_dualsense_are_closed_and_open_again_on_return() {
        let start = t0();
        let (mut r, a, id) = in_game(start);
        let nodes = [20, 21, 22].map(|n| format!("/dev/input/event{n}"));
        r.route_app("overlay", "i1", STK, "p1", "xbox", SHELL, start);
        assert_eq!(r.prepare_app(RACER, "p1", "xbox", start), Status::Ok);
        assert_ne!(virtual_id(&r, a), Some(id));
        for node in &nodes {
            assert_eq!(r.backend().acls[node], acl::closed(), "{node}");
        }
        r.route_app("app", "i1", STK, "p1", "xbox", SHELL, start);
        assert_eq!(virtual_id(&r, a), Some(id));
        for node in &nodes {
            assert!(acl::is_only_user(&r.backend().acls[node], P1_UID), "{node}");
        }
    }

    // ---- the sensors on a matched pad (RUY-2332) ---------------------------------------------

    const TURNING: Sensors = Sensors {
        gyro: [1600, -3, 0],
        accel: Some([100, 8000, -100]),
        touch: Touch {
            fingers: [Some(Contact { id: 3, at: [9, 8] }), None],
            click: true,
        },
    };

    /// The starts (`+` pad:run) and stops (`-` pad) of reading sensors.
    fn sensing(calls: &[Call]) -> String {
        let said = calls.iter().filter_map(|c| match c {
            Call::StartSensors(pad, run) => Some(format!("+{pad}:{run}")),
            Call::StopSensors(pad) => Some(format!("-{pad}")),
            _ => None,
        });
        said.collect::<Vec<_>>().join(" ")
    }

    /// The whole reports: what is pressed, the sensors, the clock.
    fn whole_reports(calls: &[Call]) -> Vec<(VirtualId, dualsense::Controls, Sensors, u64)> {
        let whole = calls.iter().filter_map(|c| match c {
            Call::Report(id, c, s, micros) => Some((*id, *c, *s, *micros)),
            _ => None,
        });
        whole.collect()
    }

    /// The run in which the sensors of the pad are read now.
    fn run_of(r: &Router<Fake>, key: PadKey) -> u64 {
        r.pads[&key].sensing.expect("its sensors are read")
    }

    /// A frame of the pad's sensors at its time `micros`, as its reader thread hands it on.
    fn turn(r: &mut Router<Fake>, key: PadKey, sensors: Sensors, micros: u32) {
        let run = run_of(r, key);
        r.sensors_at(key, run, sensors, Beat::Stamp(micros), t0());
    }

    #[test]
    fn sensors_are_read_only_while_an_app_can_use_them() {
        let start = t0();
        let (mut r, a, address) = coming_up(router(), start);
        r.udev_event_at(&part_event("add", &address, "pad", 20), start);
        r.udev_event_at(&part_event("add", &address, "motion", 21), start);
        assert_eq!(sensing(&r.backend_mut().take()), "", "not ready");
        r.udev_event_at(&part_event("add", &address, "touchpad", 22), start);
        assert_eq!(sensing(&r.backend_mut().take()), "+1:1", "ready");
        r.udev_event_at(&part_event("change", &address, "touchpad", 22), start);
        matched(&mut r, "i1");
        r.tick(start + MATCH_DEADLINE);
        assert_eq!(sensing(&r.backend_mut().take()), "", "already read");
        r.route_app("overlay", "i1", STK, "p1", "xbox", SHELL, start);
        r.route_app("overlay", "i1", STK, "p1", "xbox", SHELL, start);
        assert_eq!(sensing(&r.backend_mut().take()), "-1", "held");
        matched(&mut r, "i1");
        assert_eq!(sensing(&r.backend_mut().take()), "+1:2", "back in the game");
        r.route_app("shell", "", "", "p1", "", SHELL, start);
        assert_eq!(sensing(&r.backend_mut().take()), "-1", "Home");
        matched(&mut r, "i1");
        assert_eq!(sensing(&r.backend_mut().take()), "", "its new pad comes up");
        let address = address_of(&r, a);
        nodes_appear(&mut r, &address, 30, start);
        r.caller_left(SHELL, start);
        assert_eq!(sensing(&r.backend_mut().take()), "+1:3 -1", "locked");
    }

    #[test]
    fn no_sensors_are_read_for_an_xbox_pad_or_a_prepared_one() {
        let start = t0();
        // A game with Xbox pads, and another family: no thread, no node opened.
        let xbox = |mut r: Router<Fake>, info: PadInfo, pads: &str| {
            let a = r.add_pad(info, start);
            sign_in(&mut r, a, "p1");
            game(&mut r, "i1", STK, "p1", pads);
            let sysname = sysname_of(r.pads[&a].virt.as_ref().unwrap());
            r.udev_event_at(&udev("add", &sysname), start);
            assert!(r.pads[&a].virt.as_ref().is_some_and(|v| v.ready));
            sensing(&r.backend_mut().take())
        };
        assert_eq!(xbox(router(), pad("a"), "xbox"), "");
        assert_eq!(xbox(router(), xbox_pad("a"), "match"), "");
        // The Xbox pad that takes the place of a DualSense.
        let mut r = router();
        r.backend_mut().no_uhid = true;
        assert_eq!(xbox(r, pad("a"), "match"), "");
        // Prepared: ready, and no game yet.
        let mut r = router();
        let a = r.add_pad(pad("a"), start);
        sign_in(&mut r, a, "p1");
        assert_eq!(r.prepare_app(STK, "p1", "match", start), Status::Ok);
        let address = address_of(&r, a);
        nodes_appear(&mut r, &address, 20, start);
        assert_eq!(sensing(&r.backend_mut().take()), "");
        matched(&mut r, "i1");
        assert_eq!(sensing(&r.backend_mut().take()), "+1:1");
        // A pad without a seat has no virtual pad.
        r.add_pad(pad("b"), start);
        assert_eq!(sensing(&r.backend_mut().take()), "");
    }

    #[test]
    fn each_frame_is_one_report_with_the_latest_buttons_and_the_pads_time() {
        let (mut r, a, id) = in_game(t0());
        let rest = dualsense::controls(&PadState::default());
        let run = run_of(&r, a);
        r.sensors_at(a, run, Sensors::REST, Beat::Host, t0());
        r.backend_mut().take();
        turn(&mut r, a, TURNING, 1_000);
        let first = whole_reports(&r.backend_mut().take());
        let [(_, _, _, from)] = first[..] else {
            panic!("{first:?}");
        };
        assert_eq!(first, [(id, rest, TURNING, from)]);
        // The same values again: the pad still turns, so the time counts.
        turn(&mut r, a, TURNING, 5_000);
        assert_eq!(
            whole_reports(&r.backend_mut().take()),
            [(id, rest, TURNING, from + 4_000)]
        );
        // A button goes out at once, with the last turn rate and no new time.
        r.input(a, &[press(PadButton::South)]);
        let south = pressed_south();
        assert_eq!(
            whole_reports(&r.backend_mut().take()),
            [(id, south, TURNING, from + 4_000)]
        );
        turn(&mut r, a, Sensors::REST, 9_000);
        assert_eq!(
            whole_reports(&r.backend_mut().take()),
            [(id, south, Sensors::REST, from + 8_000)]
        );
    }

    fn pressed_south() -> dualsense::Controls {
        let mut held = PadState::default();
        held.apply(press(PadButton::South));
        dualsense::controls(&held)
    }

    #[test]
    fn a_held_pad_that_turned_says_rest_once_and_a_late_frame_changes_nothing() {
        let (mut r, a, id) = in_game(t0());
        turn(&mut r, a, TURNING, 1_000);
        let old = run_of(&r, a);
        r.backend_mut().take();
        r.route_app("overlay", "i1", STK, "p1", "xbox", SHELL, t0());
        let said = whole_reports(&r.backend_mut().take());
        let rest = dualsense::controls(&PadState::default());
        assert!(
            matches!(said[..], [(i, c, Sensors::REST, _)] if (i, c) == (id, rest)),
            "{said:?}"
        );
        // Its thread was in the middle of a frame.
        r.sensors_at(a, old, TURNING, Beat::Stamp(5_000), t0());
        r.route_app("overlay", "i1", STK, "p1", "xbox", SHELL, t0());
        r.tick(t0());
        assert!(whole_reports(&r.backend_mut().take()).is_empty());
        // Also when it comes after the game is back: nothing old reaches it.
        matched(&mut r, "i1");
        r.sensors_at(a, old, TURNING, Beat::Stamp(9_000), t0());
        r.input(a, &[press(PadButton::South)]);
        let said = whole_reports(&r.backend_mut().take());
        assert!(
            matches!(said[..], [(_, c, Sensors::REST, _)] if c == pressed_south()),
            "{said:?}"
        );
    }

    #[test]
    fn a_pad_that_goes_and_comes_back_starts_its_own_run() {
        let start = t0();
        let (mut r, a, id) = in_game(start);
        turn(&mut r, a, TURNING, 1_000);
        let old = run_of(&r, a);
        r.backend_mut().take();
        r.remove_pad_at(a, start);
        let calls = r.backend_mut().take();
        assert_eq!(sensing(&calls), format!("-{a}"));
        assert!(matches!(
            whole_reports(&calls)[..],
            [(i, _, Sensors::REST, _)] if i == id
        ));
        r.sensors_at(a, old, TURNING, Beat::Stamp(5_000), start);
        let b = r.add_pad(pad("a"), start);
        let calls = r.backend_mut().take();
        assert_eq!(sensing(&calls), format!("+{b}:{}", old + 1));
        assert!(whole_reports(&calls).is_empty());
        r.sensors_at(b, old, TURNING, Beat::Stamp(5_000), start);
        assert!(whole_reports(&r.backend_mut().take()).is_empty());
        turn(&mut r, b, TURNING, 9_000);
        assert_eq!(whole_reports(&r.backend_mut().take()).len(), 1);
    }

    #[test]
    fn a_seat_that_goes_to_another_pad_takes_its_sensors_and_its_time() {
        let start = t0();
        let (mut r, b, id) = seat_2_matched(start);
        turn(&mut r, b, TURNING, 4_000_000_000);
        r.backend_mut().take();
        let c = r.add_pad(pad("c"), start);
        assert_eq!(join(&mut r, c, "p2"), 2);
        let calls = r.backend_mut().take();
        assert!(
            sensing(&calls).starts_with(&format!("-{b} +{c}:")),
            "{calls:?}"
        );
        let said = whole_reports(&calls);
        let [(_, _, Sensors::REST, before)] = said[..] else {
            panic!("the turn of the old pad stays: {said:?}");
        };
        // Its first frame has a time that means nothing beside the other pad's.
        turn(&mut r, c, TURNING, 4_100_000_000);
        let said = whole_reports(&r.backend_mut().take());
        assert!(
            matches!(said[..], [(i, _, TURNING, t)] if i == id && t - before < 60_000_000),
            "{said:?}"
        );
    }

    #[test]
    fn two_pads_sensors_do_not_mix() {
        let start = t0();
        let (mut r, a, b) = two_matched(start);
        for (key, n) in [(a, 20), (b, 30)] {
            let address = address_of(&r, key);
            nodes_appear(&mut r, &address, n, start);
        }
        assert_eq!(sensing(&r.backend_mut().take()), format!("+{a}:1 +{b}:2"));
        turn(&mut r, b, TURNING, 1_000);
        turn(&mut r, a, Sensors::REST, 1_000);
        let said: Vec<_> = whole_reports(&r.backend_mut().take())
            .into_iter()
            .map(|(id, _, s, _)| (id, s))
            .collect();
        let of = |key| virtual_id(&r, key).expect("a virtual pad");
        assert_eq!(said, [(of(b), TURNING), (of(a), Sensors::REST)]);
        // Player 2 leaves: only their pad's stops.
        assert_eq!(r.leave_player(2, start), Status::Ok);
        assert_eq!(sensing(&r.backend_mut().take()), format!("-{b}"));
    }

    #[test]
    fn a_turning_pad_is_nobodys_input() {
        let (mut r, a, _) = in_game(t0());
        turn(&mut r, a, TURNING, 1_000);
        turn(&mut r, a, Sensors::REST, 5_000);
        assert_eq!(r.take_notices(), []);
    }

    #[test]
    fn a_pads_key_is_given_out_before_the_pad_is_added() {
        // The backend knows the pad by then: a held seat's effect is uploaded to it at once.
        let start = t0();
        let (mut r, a, id) = in_game(start);
        assert_eq!(r.ff_upload(id, 3, &Rumble::default()), Ok(()));
        r.remove_pad_at(a, start);
        r.backend_mut().take();
        let key = r.new_key();
        r.add_pad_as(key, pad("a"), start);
        let calls = r.backend_mut().take();
        assert!(calls.contains(&Call::FfUpload(key, -1, Rumble::default())));
        assert_ne!(r.new_key(), key);
    }
}
