//! The Linux side of Ruya Input: one thread per physical pad (evdev), the navigation keyboard
//! and the virtual pads (uinput), the udev monitor, rumble requests, the watchdog, and the bus.
//! Every rule is in `routing`; this file only moves events and performs side effects.

pub mod rfkill;
mod sensing;
mod sys;

use std::collections::{HashMap, HashSet};
use std::fs::File;
use std::io::{self, Read};
use std::os::fd::{AsRawFd, BorrowedFd};
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{mpsc, Arc, Mutex, OnceLock};
use std::thread;
use std::time::{Duration, Instant};

use evdev::uinput::{VirtualDevice, VirtualDeviceBuilder};
use evdev::{AbsoluteAxisType, AttributeSet, Device, EventType, FFEffectType, InputEvent, Key};
use futures_lite::future::block_on;
use ruya_bus::notify::{watchdog_interval, Notifier};

use crate::accounts::PasswdAccounts;
use crate::acl;
use crate::battery;
use crate::book::{Book, DirStore};
use crate::caps::{self, Part, Probe};
use crate::dbus::{first_look, instance, serve, DynBackend, Look, Opened, Shared};
use crate::identity::{self, Hardware};
use crate::mapping::{KeyEvent, NavKey};
use crate::marks::Marks;
use crate::matched::{self, Address, Kind};
use crate::nodes::{Ignored, Node};
use crate::origin::{self, ORIGIN_PROPERTY, OWN_DIR};
use crate::owners::Owners;
use crate::pad::{code, Normalizer, OutEvent, PadLayout, PadState, Range, Rumble};
use crate::routing::{
    Backend, Created, Made, Notice, PadInfo, PadKey, Router, UhidNode, VirtualId, VirtualSpec,
};
use crate::sensors::Sensors;
use crate::udev::{database_properties, parse_monitor_message};
use crate::uhid::{self, Latest};
use ruya_pads::uhid::UhidDevice;
use sensing::{Reading, Sensing};
use sys::{UhidPort, UinputPad};

const RESCAN_INTERVAL: Duration = Duration::from_secs(2);
/// How long the start waits for the bus to say whether another process serves Input1. A running bus says it in
/// milliseconds; at boot the socket is there before the bus is (`After=dbus.socket`), and a bus can hang.
const FIRST_LOOK: Duration = Duration::from_secs(1);
const TICK: Duration = Duration::from_millis(500);
/// The tick while a button test runs: held-back axis values go out within half their interval.
const TEST_TICK: Duration = Duration::from_millis(16);
/// The tick while a matched virtual pad is on its way: it is looked at again, or replaced in time.
const SETTLING_TICK: Duration = Duration::from_millis(20);
const NAV_NAME: &str = "RuyaOS Navigation";
const STATE_DIR: &str = "/var/lib/ruya-input";

fn nav_to_key(key: NavKey) -> Key {
    // The codes (and why Menu is KEY_COMPOSE, not KEY_MENU) are in `NavKey::evdev_code`.
    Key::new(key.evdev_code())
}

fn build_nav_keyboard() -> io::Result<VirtualDevice> {
    let mut keys = AttributeSet::<Key>::new();
    for nav in [
        NavKey::Up,
        NavKey::Down,
        NavKey::Left,
        NavKey::Right,
        NavKey::Accept,
        NavKey::Back,
        NavKey::Menu,
        NavKey::Guide,
        NavKey::PrevTab,
        NavKey::NextTab,
    ] {
        keys.insert(nav_to_key(nav));
    }
    // No phys: marked as ours, the navigation keyboard keeps uaccess, so the shell's session
    // can read it (06 section 3).
    VirtualDeviceBuilder::new()?
        .name(NAV_NAME)
        .with_keys(&keys)?
        .build()
}

/// Makes the navigation keyboard and marks it as ours; its input device's name.
fn make_nav(marks: &Marks) -> io::Result<(VirtualDevice, String)> {
    marks.make(
        || {
            let mut nav = build_nav_keyboard()?;
            let syspath = nav.get_syspath()?;
            let sysname = syspath
                .file_name()
                .and_then(|n| n.to_str())
                .unwrap_or_default()
                .to_owned();
            Ok((nav, sysname))
        },
        drop,
    )
}

/// A physical pad as the backend needs it.
struct Physical {
    /// A dup of the pump thread's descriptor, for rumble.
    file: Option<File>,
    /// Its HID device in sysfs, where its sensors are.
    hid: Option<PathBuf>,
    /// Its sensors are read now; gone with the pad, also when that goes without `stop_sensors`.
    reading: Option<Sensing>,
}

type Physicals = Arc<Mutex<HashMap<PadKey, Physical>>>;

/// The descriptor of a pad's node, for rumble.
fn rumble_of(physicals: &HashMap<PadKey, Physical>, pad: PadKey) -> Option<&File> {
    physicals.get(&pad)?.file.as_ref()
}

fn lock<T>(m: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// A rumble request from a virtual pad's reader thread to the router.
enum FfCall {
    Upload {
        id: VirtualId,
        effect: i16,
        rumble: Rumble,
        reply: mpsc::SyncSender<Result<(), i32>>,
    },
    Play {
        id: VirtualId,
        effect: i16,
        value: i32,
    },
    Erase {
        id: VirtualId,
        effect: i16,
    },
    /// An app set a matched virtual pad's motors: the newest level waits in `level`.
    Motors {
        id: VirtualId,
        level: Arc<Latest>,
    },
}

/// Why the main loop wakes before its tick.
enum Wake {
    /// A new event node (udev has processed it, its ACL is set).
    Scan,
    /// A matched virtual pad was made: from now on the loop ticks fast.
    Tick,
    /// The sensors of a physical pad are wanted: the loop starts their thread, which needs the router.
    Sensors {
        pad: PadKey,
        run: u64,
        reading: Arc<Reading>,
    },
}

enum Handle {
    Uinput {
        pad: Arc<UinputPad>,
        sysname: String,
    },
    Uhid {
        port: Arc<UhidPort>,
        device: Arc<matched::Device>,
    },
}

struct VirtualPad {
    handle: Handle,
    /// Ends its reader thread.
    alive: Arc<AtomicBool>,
}

pub struct LinuxBackend {
    nav: VirtualDevice,
    nav_sysname: String,
    /// The origin markers of every device made here (`/run/ruya-input/own`).
    marks: Marks,
    pads: HashMap<VirtualId, VirtualPad>,
    next: VirtualId,
    physicals: Physicals,
    ff: mpsc::Sender<FfCall>,
    wake: mpsc::Sender<Wake>,
}

impl LinuxBackend {
    fn make_xbox(&mut self, spec: &VirtualSpec) -> io::Result<Created> {
        let (pad, sysname) = self.marks.make(
            || UinputPad::create(&spec.phys, spec.rumble),
            |pad| pad.destroy(),
        )?;
        let pad = Arc::new(pad);
        let handle = Handle::Uinput {
            pad: pad.clone(),
            sysname: sysname.clone(),
        };
        let (id, alive) = self.keep(handle);
        if spec.rumble {
            let ff = self.ff.clone();
            thread::spawn(move || ff_reader(id, pad, alive, ff));
        }
        Ok(Created {
            id,
            sysname: Some(sysname),
        })
    }

    /// Asks the kernel for the device and returns: its driver starts in the kernel's time, with the
    /// answers of the pad's own thread. It needs no marker (`ruya_pads::uhid`).
    fn make_matched(
        &mut self,
        spec: &VirtualSpec,
        kind: Kind,
        address: Address,
    ) -> io::Result<Created> {
        let port = Arc::new(UhidPort::open()?);
        let device = Arc::new(matched::Device::new(kind, address, Instant::now()));
        uhid::create(&*port, &spec.phys, &device)?;
        let (id, alive) = self.keep(Handle::Uhid {
            port: port.clone(),
            device: device.clone(),
        });
        let ff = self.ff.clone();
        thread::spawn(move || {
            let latest = Arc::new(Latest::default());
            uhid::serve(&*port, &device, &alive, |level| {
                if latest.put(level) {
                    let level = latest.clone();
                    let _ = ff.send(FfCall::Motors { id, level });
                }
            })
        });
        let _ = self.wake.send(Wake::Tick);
        Ok(Created { id, sysname: None })
    }

    fn keep(&mut self, handle: Handle) -> (VirtualId, Arc<AtomicBool>) {
        self.next += 1;
        let alive = Arc::new(AtomicBool::new(true));
        let pad = VirtualPad {
            handle,
            alive: alive.clone(),
        };
        self.pads.insert(self.next, pad);
        (self.next, alive)
    }
}

/// Reads an app's rumble requests from one virtual pad until it is destroyed.
fn ff_reader(id: VirtualId, pad: Arc<UinputPad>, alive: Arc<AtomicBool>, ff: mpsc::Sender<FfCall>) {
    while alive.load(Ordering::Relaxed) {
        for ev in pad.read() {
            match (ev.kind, ev.code) {
                (sys::EV_UINPUT, sys::UI_FF_UPLOAD) => {
                    let Ok(mut up) = pad.begin_upload(ev.value as u32) else {
                        continue;
                    };
                    up.retval = match up.effect.rumble() {
                        Some(rumble) => {
                            let (reply, answer) = mpsc::sync_channel(1);
                            let call = FfCall::Upload {
                                id,
                                effect: up.effect.id,
                                rumble,
                                reply,
                            };
                            let answer = ff
                                .send(call)
                                .ok()
                                .and_then(|_| answer.recv_timeout(Duration::from_secs(1)).ok());
                            match answer {
                                Some(Ok(())) => 0,
                                Some(Err(errno)) => -errno,
                                None => -libc::EIO,
                            }
                        }
                        None => -libc::EINVAL,
                    };
                    pad.end_upload(up);
                }
                (sys::EV_UINPUT, sys::UI_FF_ERASE) => {
                    let Ok(mut er) = pad.begin_erase(ev.value as u32) else {
                        continue;
                    };
                    let _ = ff.send(FfCall::Erase {
                        id,
                        effect: er.effect_id as i16,
                    });
                    er.retval = 0;
                    pad.end_erase(er);
                }
                (k, c) if k == code::EV_FF && c < sys::FF_GAIN => {
                    let _ = ff.send(FfCall::Play {
                        id,
                        effect: c as i16,
                        value: ev.value,
                    });
                }
                _ => {}
            }
        }
    }
}

impl Backend for LinuxBackend {
    fn nav_keys(&mut self, events: &[KeyEvent]) {
        if events.is_empty() {
            return;
        }
        let batch: Vec<InputEvent> = events
            .iter()
            .map(|&(key, pressed)| {
                InputEvent::new(EventType::KEY, nav_to_key(key).code(), pressed as i32)
            })
            .collect();
        if let Err(err) = self.nav.emit(&batch) {
            eprintln!("ruya-inputd: emit failed: {err}");
        }
    }

    fn create_virtual(&mut self, _pad: PadKey, spec: &VirtualSpec) -> Result<Created, String> {
        match spec.made {
            Made::Xbox360 => self.make_xbox(spec),
            Made::Matched(kind, address) => self.make_matched(spec, kind, address),
        }
        .map_err(|e| e.to_string())
    }

    fn destroy_virtual(&mut self, id: VirtualId) {
        let Some(v) = self.pads.remove(&id) else {
            return;
        };
        v.alive.store(false, Ordering::Relaxed);
        match v.handle {
            Handle::Uinput { pad, sysname } => self.marks.unmake(&sysname, || pad.destroy()),
            Handle::Uhid { port, .. } => {
                if let Err(err) = uhid::destroy(&*port) {
                    eprintln!("ruya-inputd: removing virtual pad {id} failed: {err}");
                }
            }
        }
    }

    fn write_virtual(&mut self, id: VirtualId, events: &[OutEvent]) {
        if let Some(Handle::Uinput { pad, .. }) = self.pads.get(&id).map(|v| &v.handle) {
            if let Err(err) = pad.write(events) {
                eprintln!("ruya-inputd: writing to virtual pad {id} failed: {err}");
            }
        }
    }

    fn write_matched(&mut self, id: VirtualId, state: &PadState, sensors: &Sensors, micros: u64) {
        if let Some(Handle::Uhid { port, device }) = self.pads.get(&id).map(|v| &v.handle) {
            let said = device.say(state, sensors, micros, Instant::now(), |r| {
                uhid::input(&**port, r)
            });
            if let Err(err) = said {
                eprintln!("ruya-inputd: writing to virtual pad {id} failed: {err}");
            }
        }
    }

    fn shows(&mut self, id: VirtualId, node: &str, state: &PadState) -> bool {
        let Some(Handle::Uhid { device, .. }) = self.pads.get(&id).map(|v| &v.handle) else {
            return false;
        };
        let kind = device.kind;
        self.write_matched(id, state, &Sensors::REST, 0);
        // The kernel handed the report on before the write returned.
        let Ok(file) = sys::open_nonblocking(node) else {
            return false;
        };
        let shown = matched::STICK_AXES.map(|a| sys::abs_info(&file, a).ok().map(|i| i.value));
        // The kernel takes 8 to 16 ms to close a node nobody else has open (RUY-2442): not here, where
        // the router waits.
        thread::spawn(move || drop(file));
        let [Some(x), Some(y), Some(rx), Some(ry)] = shown else {
            return false;
        };
        kind.shows(state, [x, y, rx, ry])
    }

    fn uhid_node(&mut self, devpath: &str) -> Option<UhidNode> {
        let input = Path::new("/sys").join(Path::new(devpath).parent()?.strip_prefix("/").ok()?);
        let device = UhidDevice::read(&input).filter(UhidDevice::is_ours)?;
        let bits = |file: &str| std::fs::read_to_string(input.join(file)).unwrap_or_default();
        Some(UhidNode {
            address: device.address().to_owned(),
            part: matched::part_of(
                &bits("capabilities/key"),
                &bits("capabilities/abs"),
                &bits("properties"),
            )?,
        })
    }

    fn node_of(&mut self, sysname: &str) -> Option<String> {
        let dir = std::fs::read_dir(Path::new("/sys/devices/virtual/input").join(sysname)).ok()?;
        dir.filter_map(|e| e.ok())
            .filter_map(|e| e.file_name().into_string().ok())
            .find(|n| n.starts_with("event"))
            .map(|n| format!("/dev/input/{n}"))
    }

    fn read_acl(&mut self, node: &str) -> Option<Vec<u8>> {
        sys::read_xattr(node, acl::XATTR_NAME)
    }

    fn write_acl(&mut self, node: &str, value: &[u8]) -> Result<(), String> {
        sys::write_xattr(node, acl::XATTR_NAME, value).map_err(|e| e.to_string())
    }

    fn is_own(&mut self, sysname: &str) -> bool {
        self.marks.is_marked(sysname)
    }

    fn is_nav(&mut self, sysname: &str) -> bool {
        self.nav_sysname == sysname
    }

    fn renew_nav(&mut self) -> Result<String, String> {
        // The old one never reached the shell: the new one first, then the old one goes.
        let (nav, sysname) = make_nav(&self.marks).map_err(|e| e.to_string())?;
        let old = std::mem::replace(&mut self.nav, nav);
        let old_sysname = std::mem::replace(&mut self.nav_sysname, sysname.clone());
        self.marks.unmake(&old_sysname, || drop(old));
        Ok(sysname)
    }

    fn ff_upload(&mut self, pad: PadKey, physical_id: i16, rumble: &Rumble) -> Result<i16, i32> {
        let physicals = lock(&self.physicals);
        let file = rumble_of(&physicals, pad).ok_or(libc::ENODEV)?;
        sys::ff_upload(file, physical_id, rumble)
    }

    fn ff_play(&mut self, pad: PadKey, physical_id: i16, value: i32) {
        if let Some(file) = rumble_of(&lock(&self.physicals), pad) {
            if let Err(err) = sys::ff_play(file, physical_id, value) {
                eprintln!("ruya-inputd: rumble on pad {pad} failed: {err}");
            }
        }
    }

    fn ff_erase(&mut self, pad: PadKey, physical_id: i16) {
        if let Some(file) = rumble_of(&lock(&self.physicals), pad) {
            sys::ff_erase(file, physical_id);
        }
    }

    fn start_sensors(&mut self, pad: PadKey, run: u64) {
        let mut physicals = lock(&self.physicals);
        let Some(physical) = physicals.get_mut(&pad) else {
            return;
        };
        let Some(hid) = physical.hid.clone() else {
            return;
        };
        match Reading::new(hid).map(Arc::new) {
            Ok(reading) => {
                physical.reading = Some(Sensing(reading.clone()));
                let _ = self.wake.send(Wake::Sensors { pad, run, reading });
            }
            Err(err) => eprintln!("ruya-inputd: no motion from pad {pad}: {err}"),
        }
    }

    fn stop_sensors(&mut self, pad: PadKey) {
        if let Some(physical) = lock(&self.physicals).get_mut(&pad) {
            physical.reading = None;
        }
    }
}

fn is_gamepad(device: &Device) -> bool {
    device
        .supported_keys()
        .is_some_and(|keys| keys.contains(Key::BTN_SOUTH))
}

/// The sysfs devpath of an event node's device (`/devices/virtual/input/input23/event17`), read
/// from `/sys/class/input/eventN`: the device that has the node's number now.
fn sys_devpath(path: &Path) -> Option<String> {
    let node = path.file_name()?;
    let real = std::fs::canonicalize(Path::new("/sys/class/input").join(node)).ok()?;
    real.to_str()?.strip_prefix("/sys").map(str::to_owned)
}

fn driver_of(path: &Path) -> String {
    let Some(node) = path.file_name() else {
        return String::new();
    };
    let link = Path::new("/sys/class/input")
        .join(node)
        .join("device/device/driver");
    std::fs::read_link(link)
        .ok()
        .and_then(|l| l.file_name().map(|n| n.to_string_lossy().into_owned()))
        .unwrap_or_default()
}

/// The udev database properties of a device node.
fn udev_properties(path: &Path) -> HashMap<String, String> {
    let Ok(meta) = std::fs::metadata(path) else {
        return HashMap::new();
    };
    let rdev = meta.rdev();
    let (major, minor) = (libc::major(rdev), libc::minor(rdev));
    std::fs::read_to_string(format!("/run/udev/data/c{major}:{minor}"))
        .map(|t| database_properties(&t))
        .unwrap_or_default()
}

fn hardware(device: &Device, path: &Path) -> Hardware {
    let id = device.input_id();
    let props = udev_properties(path);
    let prop = |k: &str| props.get(k).cloned().unwrap_or_default();
    Hardware {
        bus: id.bus_type().0,
        vendor: id.vendor(),
        product: id.product(),
        uniq: device.unique_name().unwrap_or_default().to_owned(),
        serial: prop("ID_SERIAL_SHORT"),
        port_path: prop("ID_PATH"),
        phys: device.physical_path().unwrap_or_default().to_owned(),
        driver: driver_of(path),
    }
}

/// The pad's HID parent in sysfs (`/sys/class/input/eventN/device/device`), whose `input/` holds
/// the pad's sibling nodes and whose `power_supply/` its battery.
fn hid_parent(path: &Path) -> Option<PathBuf> {
    let node = path.file_name()?;
    std::fs::canonicalize(
        Path::new("/sys/class/input")
            .join(node)
            .join("device/device"),
    )
    .ok()
}

/// The udev properties of a pad's other nodes (06 §3 rule 2 gives `ruya-input` their ACL).
const MOTION: &str = "ID_INPUT_ACCELEROMETER";
const TOUCHPAD: &str = "ID_INPUT_TOUCHPAD";

/// An event node of a pad beside the one it is read by.
struct Sibling {
    node: PathBuf,
    /// Its `sys_devpath` when it was found.
    devpath: String,
}

/// The sibling event node of the pad with the udev property `prop`.
fn sibling(parent: Option<&Path>, prop: &str) -> Option<Sibling> {
    for input in std::fs::read_dir(parent?.join("input")).ok()?.flatten() {
        let Ok(children) = std::fs::read_dir(input.path()) else {
            continue;
        };
        for child in children.flatten() {
            let name = child.file_name();
            let Some(name) = name.to_str().filter(|n| n.starts_with("event")) else {
                continue;
            };
            let node = Path::new("/dev/input").join(name);
            if udev_properties(&node).get(prop).is_some_and(|v| v == "1") {
                let path = child.path();
                let devpath = path.to_str()?.strip_prefix("/sys")?.to_owned();
                return Some(Sibling { node, devpath });
            }
        }
    }
    None
}

/// What the kernel shows of the pad's sibling node: usable when it opens.
fn sibling_part(parent: Option<&Path>, prop: &str) -> Part {
    match sibling(parent, prop) {
        None => Part::Missing,
        Some(s) if File::open(&s.node).is_ok() => Part::Usable,
        Some(_) => Part::Present,
    }
}

/// What the kernel shows of a pad here (06 §4.3 `driver` and `available`).
fn probe(device: &Device, path: &Path) -> Probe {
    let abs = device.supported_absolute_axes();
    let has_abs = |a| abs.is_some_and(|s| s.contains(a));
    let parent = hid_parent(path);
    Probe {
        buttons: is_gamepad(device),
        sticks: has_abs(AbsoluteAxisType::ABS_X) && has_abs(AbsoluteAxisType::ABS_Y),
        analog_triggers: has_abs(AbsoluteAxisType::ABS_Z) || has_abs(AbsoluteAxisType::ABS_RZ),
        dpad: has_abs(AbsoluteAxisType::ABS_HAT0X)
            || device
                .supported_keys()
                .is_some_and(|k| k.contains(Key::BTN_DPAD_UP)),
        rumble: device
            .supported_ff()
            .is_some_and(|ff| ff.contains(FFEffectType::FF_RUMBLE)),
        motion: sibling_part(parent.as_deref(), MOTION),
        touchpad: sibling_part(parent.as_deref(), TOUCHPAD),
        battery: battery::read(parent.as_deref()),
    }
}

fn layout(device: &Device, hw: &Hardware, name: &str) -> PadLayout {
    let mut ranges = Vec::new();
    if let (Some(axes), Ok(info)) = (device.supported_absolute_axes(), device.get_abs_state()) {
        for abs in [
            AbsoluteAxisType::ABS_X,
            AbsoluteAxisType::ABS_Y,
            AbsoluteAxisType::ABS_Z,
            AbsoluteAxisType::ABS_RX,
            AbsoluteAxisType::ABS_RY,
            AbsoluteAxisType::ABS_RZ,
        ] {
            if axes.contains(abs) {
                let i = &info[abs.0 as usize];
                ranges.push((
                    abs.0,
                    Range {
                        min: i.minimum,
                        max: i.maximum,
                    },
                ));
            }
        }
    }
    PadLayout {
        xbox_xy: hw.driver == "xpad" || hw.vendor == 0x045e,
        keys: crate::pad::model_keys(identity::model(hw, name)),
        ranges,
    }
}

/// Takes a pad out of the router (and its path out of the served set) however its thread ends:
/// a read error, the node gone, or a panic unwinding the thread.
struct Serving {
    shared: Arc<Shared>,
    physicals: Physicals,
    active: Arc<Mutex<HashSet<PathBuf>>>,
    path: PathBuf,
    key: PadKey,
    name: String,
    gone: String,
}

impl Drop for Serving {
    fn drop(&mut self) {
        lock(&self.physicals).remove(&self.key);
        let held = self
            .shared
            .with(|r| r.remove_pad_at(self.key, Instant::now()));
        // What the pad held; a key another pad still holds stays down on the keyboard.
        let released = if held.is_empty() {
            "nothing".to_owned()
        } else {
            held.iter()
                .map(|key| format!("{key:?}"))
                .collect::<Vec<_>>()
                .join(", ")
        };
        eprintln!(
            "ruya-inputd: {} gone: {}; released {released}",
            self.name, self.gone
        );
        lock(&self.active).remove(&self.path);
    }
}

/// Reads one gamepad until it disappears (unplug -> read error).
fn pump(mut device: Device, mut normalizer: Normalizer, mut serving: Serving) {
    loop {
        let events = match device.fetch_events() {
            Ok(events) => events,
            Err(err) => {
                serving.gone = err.to_string();
                return;
            }
        };
        // One router call per SYN_REPORT frame: a read can hold several, and a release and a press
        // of one button in one call would cancel out on the virtual pad (RUY-493).
        let frames = normalizer.frames(
            events
                .into_iter()
                .map(|ev| (ev.event_type().0, ev.code(), ev.value())),
        );
        for frame in frames {
            serving.shared.with(|r| {
                if !frame.inputs.is_empty() {
                    r.input_at(serving.key, &frame.inputs, Instant::now());
                }
                r.test_input(serving.key, &frame.tests, Instant::now());
            });
        }
    }
}

/// The event nodes with their inodes. A node that vanishes between the listing and the stat is
/// left out (the next scan sees what is there).
fn event_nodes() -> Vec<Node> {
    let Ok(dir) = std::fs::read_dir("/dev/input") else {
        return Vec::new();
    };
    dir.filter_map(|entry| entry.ok().map(|e| e.path()))
        .filter(|p| {
            p.file_name()
                .and_then(|n| n.to_str())
                .is_some_and(|n| n.starts_with("event"))
        })
        .filter_map(|path| {
            let ino = std::fs::metadata(&path).ok()?.ino();
            Some(Node { path, ino })
        })
        .collect()
}

struct Scanner {
    shared: Arc<Shared>,
    physicals: Physicals,
    salt: Vec<u8>,
    /// Paths served by a pump thread; a thread removes its path when it exits.
    active: Arc<Mutex<HashSet<PathBuf>>>,
    /// Nodes (path and inode) checked and found not to be physical gamepads: a new device on a
    /// reused path has a new inode and is looked at again (RUY-624).
    ignored: Ignored,
    /// Wakes `watch_batteries`: a new pad may have one.
    batteries: mpsc::Sender<()>,
}

impl Scanner {
    fn scan(&mut self) {
        let active = self.active.clone();
        let todo = self
            .ignored
            .to_open(event_nodes(), |path| lock(&active).contains(path));
        for node in todo {
            // A parentless device (made through uinput: ours, a profile's, Steam's) is never read
            // as a physical pad, whatever its phys, unless root vouched for it (06 section 3 rule 1,
            // `origin`), nor is a pad of ours made through uhid. Not remembered: root's marker, or
            // udev's verdict on a uhid pad, may come with a later event.
            let Some(devpath) = sys_devpath(&node.path) else {
                continue;
            };
            let props = udev_properties(&node.path);
            let udev_origin = props.get(ORIGIN_PROPERTY).map_or("", String::as_str);
            if !origin::reads_as_physical(&devpath, udev_origin) {
                continue;
            }
            match Device::open(&node.path) {
                // The node's number went to another device between the look and the open (the
                // kernel reuses event numbers, never input device names): the next scan looks.
                Ok(_) if sys_devpath(&node.path).as_deref() != Some(devpath.as_str()) => {}
                Ok(device) if is_gamepad(&device) => self.serve(device, node.path),
                // The inode was read before the open: a node replaced in between is looked at
                // again at the next scan.
                Ok(_) => self.ignored.insert(&node),
                // Not (yet) ours to open (the udev rule's ACL comes with the add event) or a
                // node that vanished mid-scan: retry at the next scan.
                Err(_) => {}
            }
        }
    }

    fn serve(&mut self, device: Device, path: PathBuf) {
        let hw = hardware(&device, &path);
        let name = device.name().unwrap_or("unknown").to_owned();
        let probed = probe(&device, &path);
        let info = PadInfo {
            capabilities: caps::describe(caps::model(hw.vendor, hw.product), &probed),
            id: identity::stable_id(&hw, &self.salt),
            name: name.clone(),
            family: identity::family(&hw, &name).to_owned(),
            connection: identity::connection(&hw).to_owned(),
            model: identity::model(&hw, &name).to_owned(),
            layout: identity::layout(&hw).to_owned(),
            rumble: device
                .supported_ff()
                .is_some_and(|ff| ff.contains(FFEffectType::FF_RUMBLE)),
            port_bound: identity::port_bound(&hw),
            battery: probed.battery,
        };
        let normalizer = Normalizer::new(layout(&device, &hw, &name));
        // SAFETY: the descriptor belongs to `device`, which outlives this borrow.
        let fd = unsafe { BorrowedFd::borrow_raw(device.as_raw_fd()) };
        let dup = fd
            .try_clone_to_owned()
            .map(File::from)
            .map_err(|e| eprintln!("ruya-inputd: no rumble for {name}: {e}"))
            .ok();
        eprintln!(
            "ruya-inputd: using {name} ({}, {}, {})",
            path.display(),
            info.id,
            info.family
        );
        lock(&self.active).insert(path.clone());
        let physicals = self.physicals.clone();
        let physical = Physical {
            file: dup,
            hid: hid_parent(&path),
            reading: None,
        };
        let key = self.shared.with(|r| {
            let key = r.new_key();
            lock(&physicals).insert(key, physical);
            r.add_pad_as(key, info, Instant::now());
            key
        });
        let _ = self.batteries.send(());
        let serving = Serving {
            shared: self.shared.clone(),
            physicals,
            active: self.active.clone(),
            path,
            key,
            name,
            gone: "thread ended".to_owned(),
        };
        thread::spawn(move || pump(device, normalizer, serving));
    }
}

/// The unit's StateDirectory (`/var/lib/ruya-input`, 0700, owned by ruya-input).
fn state_dir() -> PathBuf {
    std::env::var_os("STATE_DIRECTORY")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from(STATE_DIR))
}

fn salt() -> Vec<u8> {
    let dir = state_dir();
    let loaded =
        File::open("/dev/urandom").and_then(|mut r| identity::load_or_create_salt(&dir, &mut r));
    match loaded {
        Ok(salt) => salt,
        Err(err) => {
            // Never overwrite a salt we cannot read: the ids are not stable this run.
            eprintln!(
                "ruya-inputd: machine salt in {} unusable ({err}); device ids are not stable until it is fixed",
                dir.display()
            );
            let mut buf = vec![0u8; identity::SALT_LEN];
            if let Err(err) = File::open("/dev/urandom").and_then(|mut r| r.read_exact(&mut buf)) {
                eprintln!("ruya-inputd: no random salt either: {err}");
            }
            buf
        }
    }
}

/// Every event node of a parentless input device now: its sysfs devpath and its node.
fn parentless_event_nodes() -> Vec<(String, String)> {
    let Ok(inputs) = std::fs::read_dir("/sys/devices/virtual/input") else {
        return Vec::new();
    };
    let mut found = Vec::new();
    for input in inputs.flatten() {
        let Ok(children) = std::fs::read_dir(input.path()) else {
            continue;
        };
        for child in children.flatten() {
            let name = child.file_name().to_string_lossy().into_owned();
            if !name.starts_with("event") {
                continue;
            }
            let devpath = format!(
                "/devices/virtual/input/{}/{name}",
                input.file_name().to_string_lossy()
            );
            found.push((devpath, format!("/dev/input/{name}")));
        }
    }
    found
}

/// Opened before the first device is made, so the processed `add` of the navigation keyboard is
/// heard (`Router::udev_event_at` makes it again when udev called it foreign).
fn open_monitor() -> Option<sys::Monitor> {
    sys::Monitor::open()
        .map_err(|err| {
            eprintln!(
                "ruya-inputd: no udev monitor ({err}): virtual pads get their ACL after {} s only",
                crate::routing::UDEV_FALLBACK.as_secs()
            )
        })
        .ok()
}

fn watch_udev(
    monitor: sys::Monitor,
    shared: Arc<Shared>,
    wake: mpsc::Sender<Wake>,
    batteries: mpsc::Sender<()>,
) {
    loop {
        let msg = match monitor.recv() {
            Ok(m) => m,
            Err(err) => {
                eprintln!("ruya-inputd: udev monitor: {err}");
                thread::sleep(Duration::from_secs(1));
                continue;
            }
        };
        let Some(ev) = parse_monitor_message(&msg) else {
            continue;
        };
        if ev.subsystem == "power_supply" {
            let _ = batteries.send(());
            continue;
        }
        if !ev.is_event_node() && !ev.is_uinput() {
            continue;
        }
        shared.with(|r| r.udev_event_at(&ev, Instant::now()));
        if ev.action == "add" {
            let _ = wake.send(Wake::Scan);
        }
    }
}

/// Reads the pads' batteries again: when woken (a new pad, a `power_supply` uevent) and every
/// `battery::READ_EVERY` while a connected pad has a power supply. With none it only sleeps. It
/// reads outside the router's lock: a HID battery may be asked from the pad.
fn watch_batteries(shared: Arc<Shared>, physicals: Physicals, wake: mpsc::Receiver<()>) {
    loop {
        let pads: Vec<(PadKey, PathBuf)> = lock(&physicals)
            .iter()
            .filter_map(|(&key, pad)| Some((key, pad.hid.clone()?)))
            .collect();
        let mut supplied = false;
        for (key, hid) in pads {
            let reading = battery::read(Some(&hid));
            supplied |= reading.part != Part::Missing;
            shared.with(|r| r.set_battery(key, reading));
        }
        let woken = if supplied {
            !matches!(
                wake.recv_timeout(battery::READ_EVERY),
                Err(mpsc::RecvTimeoutError::Disconnected)
            )
        } else {
            wake.recv().is_ok()
        };
        if !woken {
            return;
        }
        // One read answers every wake that waits.
        while wake.try_recv().is_ok() {}
    }
}

fn run_ff(shared: Arc<Shared>, calls: mpsc::Receiver<FfCall>) {
    for call in calls {
        match call {
            FfCall::Upload {
                id,
                effect,
                rumble,
                reply,
            } => {
                let result = shared.with(|r| r.ff_upload(id, effect, &rumble));
                let _ = reply.send(result);
            }
            FfCall::Play { id, effect, value } => shared.with(|r| r.ff_play(id, effect, value)),
            FfCall::Erase { id, effect } => shared.with(|r| r.ff_erase(id, effect)),
            FfCall::Motors { id, level } => {
                if let Some(level) = level.take() {
                    shared.with(|r| r.set_motors(id, level));
                }
            }
        }
    }
}

/// Why Input1 is not served, when only a new process can help: another one has the name, or the bus is lost.
fn is_final(why: &ruya_bus::Error) -> bool {
    use ruya_bus::Error::{AlreadyRunning, Bus, Lost};
    match why {
        AlreadyRunning(_) | Lost(_) => true,
        Bus(_) => false,
    }
}

/// Serves Input1, once the first look has its answer. A bus that cannot be used is asked again: the navigation keys
/// need none. Another process of the name ends this one, however late the bus says so.
fn serve_input1(
    first: Result<Opened, Look>,
    shared: &Arc<Shared>,
    notices: &async_channel::Receiver<Notice>,
) -> ! {
    let mut opened = first.unwrap_or_else(block_on);
    loop {
        let why = match opened {
            Ok(instance) => block_on(serve(&instance, shared.clone(), notices.clone())),
            Err(why) => why,
        };
        if is_final(&why) {
            eprintln!("ruya-inputd: fatal: {why}");
            std::process::exit(1);
        }
        eprintln!("ruya-inputd: Input1 not served: {why}; retrying in 5 s");
        thread::sleep(Duration::from_secs(5));
        opened = block_on(instance(false));
    }
}

pub fn run() -> io::Result<()> {
    // Before the first thread: a stop waits for the writes under way (06 §7.1).
    let stop: Arc<OnceLock<Arc<Shared>>> = Arc::default();
    let stopping = stop.clone();
    ruya_bus::stop::on_stop(move || {
        if let Some(shared) = stopping.get() {
            shared.finish_writes();
        }
        std::process::exit(0);
    })?;
    // First of all: the wipe below would take the devices' marks from a running service.
    let first = block_on(first_look(Box::pin(instance(false)), FIRST_LOOK));
    match &first {
        Ok(Err(why)) if is_final(why) => return Err(io::Error::other(why.to_string())),
        Ok(_) => {}
        Err(_) => {
            eprintln!("ruya-inputd: the bus does not answer; the navigation keys start without it")
        }
    }
    let notifier = Notifier::from_env();
    let (ff_tx, ff_rx) = mpsc::channel();
    let (wake_tx, wake_rx) = mpsc::channel();
    let physicals: Physicals = Arc::default();
    // No marker of an earlier run is left: its devices went with its descriptors.
    let marks = Marks::wipe(OWN_DIR)?;
    let monitor = open_monitor();
    let (nav, nav_sysname) = make_nav(&marks)?;
    let backend = LinuxBackend {
        nav,
        nav_sysname,
        marks,
        pads: HashMap::new(),
        next: 0,
        physicals: physicals.clone(),
        ff: ff_tx,
        wake: wake_tx.clone(),
    };
    let backend: DynBackend = Box::new(backend);
    let mut router = Router::new(backend, Box::new(PasswdAccounts));
    // Nobody is signed in yet: nobody but ruya-input may make an input device.
    router.assert_uinput("start");
    // Foreign devices made before this start keep no profile's entry (RUY-1063).
    for (devpath, node) in parentless_event_nodes() {
        let props = udev_properties(Path::new(&node));
        let udev_origin = props.get(ORIGIN_PROPERTY).map_or("", String::as_str);
        router.found_at_start(&devpath, &node, udev_origin);
    }
    // Controller profiles (06 section 7): <state>/profiles/<console profile>/<id>.json.
    router.set_book(Book::new(Arc::new(DirStore::new(
        state_dir().join("profiles"),
    ))));
    // The pads' owners (RUY-124): <state>/owners.json.
    router.set_owners(Owners::load(state_dir()));
    // RUYA_IDLE_DIVISOR (a debug aid, as for the shell's idle times) shortens the UserActive gap too.
    if let Some(divisor) = std::env::var("RUYA_IDLE_DIVISOR")
        .ok()
        .and_then(|v| v.trim().parse::<f64>().ok())
        .filter(|d| *d > 1.0)
    {
        router.set_activity_gap(
            crate::activity::MIN_GAP
                .div_f64(divisor)
                .max(Duration::from_millis(500)),
        );
    }
    // RUYA_SEAT_HOLD_SECS (the VM checks only) shortens the 60 s a seat waits for its pad (RUY-627).
    let hold = std::env::var("RUYA_SEAT_HOLD_SECS").ok();
    if let Some(hold) = crate::routing::seat_hold_from_env(hold.as_deref()) {
        eprintln!(
            "ruya-inputd: RUYA_SEAT_HOLD_SECS: a seat is held {} s, not 60 (a test setting)",
            hold.as_secs()
        );
        router.set_seat_hold(hold);
    }
    let (shared, notices) = Shared::new(router);
    let _ = stop.set(shared.clone());
    // The navigation keyboard exists: the shell can navigate as soon as pads are found.
    notifier.send("READY=1");

    let (battery_tx, battery_rx) = mpsc::channel();
    if let Some(monitor) = monitor {
        let shared = shared.clone();
        let batteries = battery_tx.clone();
        thread::spawn(move || watch_udev(monitor, shared, wake_tx, batteries));
    }
    {
        let shared = shared.clone();
        let physicals = physicals.clone();
        thread::spawn(move || watch_batteries(shared, physicals, battery_rx));
    }
    {
        let shared = shared.clone();
        thread::spawn(move || run_ff(shared, ff_rx));
    }
    {
        let shared = shared.clone();
        thread::spawn(move || serve_input1(first, &shared, &notices));
    }

    let mut scanner = Scanner {
        shared: shared.clone(),
        physicals,
        salt: salt(),
        active: Arc::default(),
        ignored: Ignored::default(),
        batteries: battery_tx,
    };
    let ping = watchdog_interval(std::env::var("WATCHDOG_USEC").ok().as_deref());
    let mut last_scan: Option<Instant> = None;
    let mut last_ping = Instant::now();
    loop {
        let now = Instant::now();
        if last_scan.is_none_or(|t| now.duration_since(t) >= RESCAN_INTERVAL) {
            scanner.scan();
            for pad in lock(&scanner.physicals).values() {
                if let Some(reading) = &pad.reading {
                    reading.0.look_again();
                }
            }
            last_scan = Some(now);
        }
        // Takes the router lock: the watchdog ping below proves the loop and the lock are alive.
        shared.with(|r| r.tick(now));
        if ping.is_some_and(|p| now.duration_since(last_ping) >= p) {
            notifier.send("WATCHDOG=1");
            last_ping = now;
        }
        let tick = shared.with(|r| match (r.testing(), r.settling()) {
            (true, _) => TEST_TICK,
            (_, true) => SETTLING_TICK,
            _ => TICK,
        });
        match wake_rx.recv_timeout(tick) {
            Ok(Wake::Scan) => last_scan = None,
            Ok(Wake::Sensors { pad, run, reading }) => {
                let shared = shared.clone();
                thread::spawn(move || {
                    reading.run(|sensors, beat| {
                        shared.with(|r| r.sensors_at(pad, run, sensors, beat, Instant::now()))
                    })
                });
            }
            Ok(Wake::Tick) | Err(mpsc::RecvTimeoutError::Timeout) => {}
            Err(mpsc::RecvTimeoutError::Disconnected) => thread::sleep(TICK),
        }
    }
}
