//! org.ruyaos.Devices1.Audio, .Network, .Bluetooth, .Storage, .Batteries, .Thermal, .Time, .Display and .System on D-Bus. Thin adapter: the rules live in
//! `audio.rs`, `network.rs`, `bluetooth.rs`, `storage.rs`, `battery.rs` and `thermal.rs`.

use std::collections::{BTreeMap, HashMap};
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{Duration, Instant};

use blocking::unblock;
#[cfg(target_os = "linux")]
use futures_lite::future;
use futures_lite::StreamExt;
use ruya_bus::call::{ask_within, within};
use zbus::message::Header;
use zbus::object_server::SignalEmitter;
use zbus::{fdo, interface, Connection, MatchRule, MessageStream};
use zbus::{Array, Dict, OwnedVariant, Signature, Variant};

use crate::audio::{Audio, Changes, OutputRow};
use crate::backlight::{Backlight, Change};
use crate::battery::{Batteries, UPower};
use crate::bluetooth::{self, Bluetooth, Bluez, BtError};
use crate::debounce;
use crate::display::{Display, DynDrm, Mode, OutputView};
use crate::drive_scan::{self, Begin, Job, ScanSource, Scans};
use crate::format::{self, Admin, EraseError, Formats, Profile, RawDrive, Table};
use crate::idle_pads::IdleReport;
#[cfg(target_os = "linux")]
use crate::input::GamepadEvent;
use crate::input::InputPresence;
use crate::log;
use crate::network::{self, Network, NetworkManager};
use crate::performance::Performance;
use crate::report;
use crate::storage::{self, Storage, Udisks};
use crate::sysinfo::SystemInfo;
use crate::sysusage::{MonotonicClock, Refresh, SystemSource, SystemUsage};
use crate::thermal::{self, Monitor, Source};
use crate::time::{self, ProfileState, Time, Timedate};
use crate::volume_files;

/// Chosen at runtime: `wpctl` on Linux, a fake in `--session` development.
pub type DynPipeWire = Box<dyn crate::audio::PipeWire>;

impl crate::audio::PipeWire for DynPipeWire {
    fn snapshot(&mut self) -> Result<crate::audio::Snapshot, String> {
        (**self).snapshot()
    }
    fn set_default(&mut self, id: &str) -> Result<(), String> {
        (**self).set_default(id)
    }
    fn card_profile(&mut self, card: &str) -> Result<String, String> {
        (**self).card_profile(card)
    }
    fn switch_to(&mut self, output: &crate::output_policy::Output) -> Result<String, String> {
        (**self).switch_to(output)
    }
    fn restore_profile(&mut self, card: &str, state: &str) -> Result<(), String> {
        (**self).restore_profile(card, state)
    }
    fn play_tone(&mut self, node: &str) -> Result<(), String> {
        (**self).play_tone(node)
    }
    fn set_volume(&mut self, volume: u32) -> Result<(), String> {
        (**self).set_volume(volume)
    }
    fn set_muted(&mut self, muted: bool) -> Result<(), String> {
        (**self).set_muted(muted)
    }
    fn set_default_source(&mut self, id: &str) -> Result<(), String> {
        (**self).set_default_source(id)
    }
    fn set_source_muted(&mut self, muted: bool) -> Result<(), String> {
        (**self).set_source_muted(muted)
    }
}

pub const BUS_NAME: &str = "org.ruyaos.Devices1";
pub const OBJECT_PATH: &str = "/org/ruyaos/Devices1";
pub type Shared = Arc<Mutex<Audio<DynPipeWire>>>;

fn lock(shared: &Shared) -> MutexGuard<'_, Audio<DynPipeWire>> {
    // A poisoned lock only means another call panicked; the state itself is plain data.
    shared.lock().unwrap_or_else(|e| e.into_inner())
}

/// Runs `f` on the audio state off the D-Bus executor (T-347): a card switch or a PipeWire read
/// blocks for seconds, and the executor serves every Devices1 interface.
pub async fn with_audio<T: Send + 'static>(
    audio: &Shared,
    f: impl FnOnce(&mut Audio<DynPipeWire>) -> T + Send + 'static,
) -> T {
    let audio = audio.clone();
    unblock(move || f(&mut lock(&audio))).await
}

pub struct AudioIface {
    audio: Shared,
    /// What the getters answer from: never behind the `Audio` lock, which a card switch holds
    /// for seconds (T-360).
    view: crate::audio::SharedView,
}

impl AudioIface {
    pub fn new(audio: Shared) -> Self {
        let view = lock(&audio).view();
        AudioIface { audio, view }
    }

    fn view(&self) -> crate::audio::View {
        self.view.lock().unwrap_or_else(|e| e.into_inner()).clone()
    }

    /// Runs a command on the audio state and announces everything it changed.
    async fn act<T: Send + 'static>(
        &self,
        emitter: &SignalEmitter<'_>,
        f: impl FnOnce(&mut Audio<DynPipeWire>) -> T + Send + 'static,
    ) -> T {
        let (out, changes, due) = with_audio(&self.audio, |audio| {
            let before = audio.current();
            let out = f(audio);
            let mut changes = Changes::between(&before, &audio.current());
            changes.ended = audio.take_ended();
            (out, changes, audio.arm())
        })
        .await;
        if let Some(due) = due {
            tick_at(emitter.connection(), due);
        }
        if let Err(err) = self.announce(emitter, &changes).await {
            log::warn(&format!("emitting signals failed: {err}"));
        }
        out
    }

    /// The signals for `changes`. How a change of output ended comes first: the client then
    /// knows why the sound moves.
    async fn announce(&self, emitter: &SignalEmitter<'_>, changes: &Changes) -> zbus::Result<()> {
        if let Some(ended) = changes.ended {
            let rows = self.view().outputs;
            let now = rows.iter().find(|r| r.is_default);
            let name = now.map_or("", |r| r.output.name.as_str());
            Self::output_change_ended(emitter, ended.as_str(), name).await?;
        }
        if changes.pending {
            self.pending_output_changed(emitter).await?;
        }
        if changes.revision {
            self.outputs_revision_changed(emitter).await?;
        }
        if changes.sinks {
            Self::sinks_changed(emitter).await?;
        }
        if changes.outputs {
            Self::outputs_changed(emitter).await?;
        }
        if let Some(id) = &changes.default {
            Self::default_sink_changed(emitter, id.clone()).await?;
        }
        if changes.inputs {
            Self::inputs_changed(emitter).await?;
        }
        if changes.input_props {
            self.input_muted_changed(emitter).await?;
        }
        if changes.props {
            self.master_volume_changed(emitter).await?;
            self.muted_changed(emitter).await?;
            self.playing_changed(emitter).await?;
        }
        Ok(())
    }

    /// `Muted`'s write: whether it changed the mute.
    async fn mute_sound(&self, muted: bool) -> bool {
        let (status, changed) = with_audio(&self.audio, move |audio| {
            let changed = audio.muted() != muted;
            (audio.set_muted(muted), changed)
        })
        .await;
        if status != crate::Status::Ok {
            log::warn("setting mute failed");
            return false;
        }
        changed
    }

    /// `InputMuted`'s write: whether it changed the mute.
    async fn mute_input(&self, muted: bool) -> fdo::Result<bool> {
        let (status, changed) = with_audio(&self.audio, move |audio| {
            let changed = audio.input_muted() != muted;
            (audio.set_input_muted(muted), changed)
        })
        .await;
        if status == crate::Status::Ok {
            Ok(changed)
        } else {
            log::warn("setting the microphone mute failed");
            Err(fdo::Error::Failed(
                "no microphone, or PipeWire refused".to_owned(),
            ))
        }
    }
}

#[interface(name = "org.ruyaos.Devices1.Audio")]
impl AudioIface {
    fn list_sinks(&self) -> Vec<HashMap<String, OwnedVariant>> {
        self.view()
            .sinks
            .into_iter()
            .map(|(s, is_default)| {
                let own = |v: Variant<'_>| OwnedVariant::try_from(v).ok();
                [
                    ("id", own(Variant::from(s.id.clone()))),
                    ("name", own(Variant::from(s.name.clone()))),
                    ("kind", own(Variant::from(s.kind.as_str()))),
                    ("is_default", own(Variant::from(is_default))),
                ]
                .into_iter()
                .filter_map(|(k, v)| v.map(|v| (k.to_owned(), v)))
                .collect()
            })
            .collect()
    }

    fn list_outputs(&self) -> Vec<HashMap<String, OwnedVariant>> {
        self.view().outputs.iter().map(output_record).collect()
    }

    fn list_inputs(&self) -> Vec<HashMap<String, OwnedVariant>> {
        self.view()
            .sources
            .into_iter()
            .map(|(s, is_default)| {
                let own = |v: Variant<'_>| OwnedVariant::try_from(v).ok();
                [
                    ("id", own(Variant::from(s.id.clone()))),
                    ("name", own(Variant::from(s.name.clone()))),
                    ("kind", own(Variant::from(s.kind.as_str()))),
                    ("available", own(Variant::from(s.available.as_str()))),
                    ("is_default", own(Variant::from(is_default))),
                ]
                .into_iter()
                .filter_map(|(k, v)| v.map(|v| (k.to_owned(), v)))
                .collect()
            })
            .collect()
    }

    async fn set_input(
        &self,
        id: &str,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> String {
        let id = id.to_owned();
        let status = self.act(&emitter, move |audio| audio.set_input(&id)).await;
        status.as_str().to_owned()
    }

    async fn set_output(
        &self,
        id: &str,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> String {
        let id = id.to_owned();
        let status = self.act(&emitter, move |audio| audio.set_output(&id)).await;
        status.as_str().to_owned()
    }

    async fn keep_output(&self, #[zbus(signal_emitter)] emitter: SignalEmitter<'_>) -> String {
        let status = self.act(&emitter, Audio::keep_output).await;
        status.as_str().to_owned()
    }

    async fn revert_output(
        &self,
        no_sound: bool,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> String {
        let status = self
            .act(&emitter, move |audio| audio.revert_output(no_sound))
            .await;
        status.as_str().to_owned()
    }

    async fn test_output(&self, id: &str) -> String {
        let id = id.to_owned();
        with_audio(&self.audio, move |audio| audio.test_output(&id))
            .await
            .as_str()
            .to_owned()
    }

    async fn reset_output_choice(
        &self,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> String {
        let status = self.act(&emitter, Audio::reset_choice).await;
        status.as_str().to_owned()
    }

    async fn set_channel_volume(
        &self,
        channel: &str,
        value: u32,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> String {
        let channel = channel.to_owned();
        let status = with_audio(&self.audio, move |audio| audio.set_channel(&channel, value)).await;
        if status == crate::Status::Ok {
            let _ = self.channel_volumes_changed(&emitter).await;
        }
        status.as_str().to_owned()
    }

    #[zbus(property)]
    fn master_volume(&self) -> u32 {
        self.view().volume
    }

    #[zbus(property)]
    async fn set_master_volume(&mut self, value: u32) {
        let status = with_audio(&self.audio, move |audio| audio.set_volume(value)).await;
        if status != crate::Status::Ok {
            log::warn("setting the volume failed");
        }
    }

    #[zbus(property)]
    fn muted(&self) -> bool {
        self.view().muted
    }

    #[zbus(property)]
    fn playing(&self) -> bool {
        self.view().playing
    }

    #[zbus(property)]
    async fn set_muted(
        &mut self,
        value: bool,
        #[zbus(header)] header: Option<Header<'_>>,
        #[zbus(connection)] connection: &Connection,
    ) {
        if self.mute_sound(value).await {
            log::mute("sound", value, &asked_by(header.as_ref(), connection).await);
        }
    }

    #[zbus(property)]
    fn outputs_revision(&self) -> u32 {
        self.view().revision
    }

    #[zbus(property)]
    fn pending_output(&self) -> HashMap<String, OwnedVariant> {
        self.view()
            .pending
            .map(|p| pending_record(&p, Instant::now()))
            .unwrap_or_default()
    }

    #[zbus(property)]
    fn input_muted(&self) -> bool {
        self.view().input_muted
    }

    #[zbus(property)]
    async fn set_input_muted(
        &mut self,
        value: bool,
        #[zbus(header)] header: Option<Header<'_>>,
        #[zbus(connection)] connection: &Connection,
    ) -> zbus::fdo::Result<()> {
        if self.mute_input(value).await? {
            let by = asked_by(header.as_ref(), connection).await;
            log::mute("microphone", value, &by);
        }
        Ok(())
    }

    #[zbus(property)]
    fn channel_volumes(&self) -> HashMap<String, u32> {
        self.view().channels.into_iter().collect()
    }

    #[zbus(signal)]
    async fn inputs_changed(emitter: &SignalEmitter<'_>) -> zbus::Result<()>;

    #[zbus(signal)]
    async fn outputs_changed(emitter: &SignalEmitter<'_>) -> zbus::Result<()>;

    #[zbus(signal)]
    async fn sinks_changed(emitter: &SignalEmitter<'_>) -> zbus::Result<()>;

    #[zbus(signal)]
    async fn default_sink_changed(emitter: &SignalEmitter<'_>, id: String) -> zbus::Result<()>;

    #[zbus(signal)]
    async fn output_change_ended(
        emitter: &SignalEmitter<'_>,
        result: &str,
        name: &str,
    ) -> zbus::Result<()>;
}

/// One output as `ListOutputs` returns it.
pub fn output_record(row: &OutputRow) -> HashMap<String, OwnedVariant> {
    let o = &row.output;
    [
        ("id", Variant::from(o.id.clone())),
        ("name", Variant::from(o.name.clone())),
        ("kind", Variant::from(o.kind.as_str())),
        ("card", Variant::from(o.card.clone())),
        ("port", Variant::from(o.port.clone())),
        ("available", Variant::from(o.available.as_str())),
        ("active", Variant::from(o.node.is_some())),
        ("is_default", Variant::from(row.is_default)),
        ("is_saved", Variant::from(row.is_saved)),
        ("no_sound", Variant::from(row.no_sound)),
    ]
    .into_iter()
    .filter_map(|(k, v)| Some((k.to_owned(), OwnedVariant::try_from(v).ok()?)))
    .collect()
}

/// `PendingOutput` of a change that is waiting.
pub fn pending_record(p: &crate::audio::Pending, now: Instant) -> HashMap<String, OwnedVariant> {
    [
        ("output", Variant::from(p.output.clone())),
        ("name", Variant::from(p.name.clone())),
        ("before_name", Variant::from(p.before_name.clone())),
        ("seconds_left", Variant::from(p.seconds_left(now))),
    ]
    .into_iter()
    .filter_map(|(k, v)| Some((k.to_owned(), OwnedVariant::try_from(v).ok()?)))
    .collect()
}

/// Calls `Audio::tick` at `due`: a change nobody answered, a read or a switch to try again.
fn tick_at(connection: &Connection, due: Instant) {
    let owned = connection.clone();
    zruntime::spawn(async move {
        async_io::Timer::at(due).await;
        let server = owned.object_server();
        let Ok(iface) = server.interface::<_, AudioIface>(OBJECT_PATH).await else {
            return;
        };
        let emitter = iface.signal_emitter();
        iface.get().await.act(emitter, Audio::tick).await;
    })
    .detach();
}

/// Follows PipeWire by events (`pw-dump --monitor`, restarted with a back-off when it dies) and
/// turns what changed into signals. Runs forever; nothing runs while the graph is quiet.
#[cfg(target_os = "linux")]
pub async fn watch(connection: Connection, audio: Shared) {
    crate::events::follow(
        crate::events::PwMonitor::start,
        |delay| async move {
            async_io::Timer::after(delay).await;
        },
        std::time::Instant::now,
        || async {
            refresh_audio(&connection, &audio).await;
            true
        },
    )
    .await;
}

/// Reads PipeWire once and emits the signals for what changed.
#[cfg(target_os = "linux")]
async fn refresh_audio(connection: &Connection, audio: &Shared) {
    let (result, due) = with_audio(audio, |audio| (audio.refresh(), audio.arm())).await;
    if let Some(due) = due {
        tick_at(connection, due);
    }
    match result {
        Ok(changes) if changes.any() => {
            if let Err(err) = announce(connection, &changes).await {
                log::warn(&format!("emitting signals failed: {err}"));
            }
        }
        Ok(_) => {}
        Err(err) => log::warn(&format!("reading PipeWire failed: {err}")),
    }
}

#[cfg(target_os = "linux")]
async fn announce(connection: &Connection, changes: &Changes) -> zbus::Result<()> {
    let iface = connection
        .object_server()
        .interface::<_, AudioIface>(OBJECT_PATH)
        .await?;
    let this = iface.get().await;
    this.announce(iface.signal_emitter(), changes).await
}

/// Chosen at runtime: NetworkManager on Linux, a fake in `--session` development.
pub type DynNm = Box<dyn NetworkManager>;

impl NetworkManager for DynNm {
    fn snapshot(&self) -> Result<network::Raw, String> {
        (**self).snapshot()
    }
    fn scan(&self) -> Result<(), String> {
        (**self).scan()
    }
    fn connect(&self, ssid: &str, password: Option<&str>) -> Result<(), network::ConnectError> {
        (**self).connect(ssid, password)
    }
    fn forget(&self, ssid: &str) -> Result<(), String> {
        (**self).forget(ssid)
    }
    fn set_wifi_enabled(&self, on: bool) -> Result<(), String> {
        (**self).set_wifi_enabled(on)
    }
}

pub type SharedNet = Arc<Network<DynNm>>;

const NM_BUS_NAME: &str = "org.freedesktop.NetworkManager";

pub struct NetworkIface {
    net: SharedNet,
}

impl NetworkIface {
    pub fn new(net: SharedNet) -> Self {
        NetworkIface { net }
    }

    async fn emit(&self, emitter: &SignalEmitter<'_>, changes: &network::Changes) {
        let result = async {
            if changes.networks {
                Self::networks_changed(emitter).await?;
            }
            if changes.state {
                self.state_changed(emitter).await?;
                self.primary_changed(emitter).await?;
            }
            if changes.wifi {
                self.wifi_enabled_changed(emitter).await?;
            }
            if changes.connected {
                Self::connected(emitter).await?;
            }
            Ok::<(), zbus::Error>(())
        }
        .await;
        if let Err(err) = result {
            log::warn(&format!("emitting network signals failed: {err}"));
        }
    }

    /// Reads NetworkManager again (off the executor: it blocks) and announces what changed.
    async fn settle(&self, emitter: &SignalEmitter<'_>) {
        let net = self.net.clone();
        match unblock(move || net.refresh()).await {
            Ok(changes) => self.emit(emitter, &changes).await,
            Err(err) => log::warn(&format!("reading NetworkManager failed: {err}")),
        }
    }
}

#[interface(name = "org.ruyaos.Devices1.Network")]
impl NetworkIface {
    #[zbus(property)]
    fn state(&self) -> String {
        self.net.state().as_str().to_owned()
    }

    #[zbus(property)]
    fn primary(&self) -> HashMap<String, OwnedVariant> {
        let Some(p) = self.net.primary() else {
            return HashMap::new();
        };
        let own = |v: Variant<'_>| OwnedVariant::try_from(v).ok();
        [
            ("kind", own(Variant::from(p.kind.as_str()))),
            ("name", own(Variant::from(p.name.clone()))),
            ("ip", own(Variant::from(p.ip.clone()))),
            ("signal", p.signal.and_then(|s| own(Variant::from(s)))),
        ]
        .into_iter()
        .filter_map(|(k, v)| v.map(|v| (k.to_owned(), v)))
        .collect()
    }

    /// The Wi-Fi radio switch (NetworkManager's `WirelessEnabled`). Writing it with no Wi-Fi
    /// adapter, or when NetworkManager refuses, is an error on the bus.
    #[zbus(property)]
    fn wifi_enabled(&self) -> bool {
        self.net.wifi_enabled()
    }

    #[zbus(property)]
    async fn set_wifi_enabled(
        &mut self,
        on: bool,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> zbus::fdo::Result<()> {
        let net = self.net.clone();
        match unblock(move || net.set_wifi_enabled(on)).await {
            Ok(changes) => {
                // `WifiEnabled` itself is announced by zbus after a successful Set.
                let rest = network::Changes {
                    wifi: false,
                    ..changes
                };
                self.emit(&emitter, &rest).await;
                Ok(())
            }
            Err(err) => {
                log::warn(&format!("switching the Wi-Fi radio failed: {err}"));
                Err(zbus::fdo::Error::Failed(
                    "no Wi-Fi adapter, or NetworkManager refused".to_owned(),
                ))
            }
        }
    }

    fn list_wifi(&self) -> Vec<HashMap<String, OwnedVariant>> {
        self.net
            .list_wifi()
            .into_iter()
            .map(|w| {
                let own = |v: Variant<'_>| OwnedVariant::try_from(v).ok();
                [
                    ("id", own(Variant::from(w.id().to_owned()))),
                    ("ssid", own(Variant::from(w.ssid.clone()))),
                    ("signal", own(Variant::from(w.signal))),
                    ("security", own(Variant::from(w.security.as_str()))),
                    ("known", own(Variant::from(w.known))),
                    ("active", own(Variant::from(w.active))),
                ]
                .into_iter()
                .filter_map(|(k, v)| v.map(|v| (k.to_owned(), v)))
                .collect()
            })
            .collect()
    }

    async fn scan(&self) -> String {
        let net = self.net.clone();
        unblock(move || net.scan()).await.as_str().to_owned()
    }

    async fn connect(
        &self,
        id: &str,
        password: &str,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> String {
        let (net, id, password) = (self.net.clone(), id.to_owned(), password.to_owned());
        let status = unblock(move || net.connect(&id, &password)).await;
        self.settle(&emitter).await;
        status.as_str().to_owned()
    }

    async fn forget(&self, id: &str, #[zbus(signal_emitter)] emitter: SignalEmitter<'_>) -> String {
        let (net, id) = (self.net.clone(), id.to_owned());
        let status = unblock(move || net.forget(&id)).await;
        self.settle(&emitter).await;
        status.as_str().to_owned()
    }

    #[zbus(signal)]
    async fn networks_changed(emitter: &SignalEmitter<'_>) -> zbus::Result<()>;

    #[zbus(signal)]
    async fn connected(emitter: &SignalEmitter<'_>) -> zbus::Result<()>;
}

/// Follows NetworkManager's signals (any of them: state, devices, access points, connections)
/// and, after a quiet moment, reads the state again and announces what changed. No polling. It
/// reads once at the start too: what changed since the service's first reading had no follower
/// yet. Runs forever.
pub async fn watch_network(connection: Connection, net: SharedNet) {
    let rule = MatchRule::builder()
        .msg_type(zbus::message::Type::Signal)
        .sender(NM_BUS_NAME)
        .build();
    let mut stream = match rule {
        Ok(rule) => match MessageStream::for_match_rule(rule, &connection, None).await {
            Ok(stream) => stream,
            Err(err) => return log::warn(&format!("cannot follow NetworkManager: {err}")),
        },
        Err(err) => return log::warn(&format!("cannot follow NetworkManager: {err}")),
    };
    loop {
        let net = net.clone();
        match unblock(move || net.refresh()).await {
            Ok(changes) if changes.any() => {
                if let Err(err) = announce_network(&connection, &changes).await {
                    log::warn(&format!("emitting network signals failed: {err}"));
                }
            }
            Ok(_) => {}
            Err(err) => log::warn(&format!("reading NetworkManager failed: {err}")),
        }
        if stream.next().await.is_none() {
            return;
        }
        debounce::settle(&mut stream, debounce::QUIET, debounce::MAX_WAIT, None).await;
    }
}

/// Announces `changes`, read outside a call of the interface.
pub async fn announce_network(
    connection: &Connection,
    changes: &network::Changes,
) -> zbus::Result<()> {
    let iface = connection
        .object_server()
        .interface::<_, NetworkIface>(OBJECT_PATH)
        .await?;
    let this = iface.get().await;
    this.emit(iface.signal_emitter(), changes).await;
    Ok(())
}

/// Chosen at runtime: UPower on Linux, a fake in `--session` development.
pub type DynUPower = Box<dyn UPower>;

impl UPower for DynUPower {
    fn devices(&self) -> Result<Vec<crate::battery::RawDevice>, String> {
        (**self).devices()
    }
}

pub type SharedBatteries = Arc<Batteries<DynUPower>>;

pub struct BatteriesIface {
    batteries: SharedBatteries,
    bluetooth: SharedBluetooth,
}

impl BatteriesIface {
    /// `bluetooth` is the list a controller's family is taken from, so Batteries and
    /// `Bluetooth.ListDevices` agree (T-260).
    pub fn new(batteries: SharedBatteries, bluetooth: SharedBluetooth) -> Self {
        BatteriesIface {
            batteries,
            bluetooth,
        }
    }
}

#[interface(name = "org.ruyaos.Devices1.Batteries")]
impl BatteriesIface {
    fn list_batteries(&self) -> Vec<HashMap<String, OwnedVariant>> {
        self.batteries
            .list_with(&self.bluetooth.list())
            .into_iter()
            .map(|b| {
                let own = |v: Variant<'_>| OwnedVariant::try_from(v).ok();
                [
                    ("id", own(Variant::from(b.id.clone()))),
                    ("name", own(Variant::from(b.name.clone()))),
                    ("kind", own(Variant::from(b.kind))),
                    ("percent", own(Variant::from(b.percent))),
                    ("state", own(Variant::from(b.state.as_str()))),
                    ("family", own(Variant::from(b.family))),
                    ("model", own(Variant::from(b.pad_model))),
                    ("address", own(Variant::from(b.address.clone()))),
                ]
                .into_iter()
                .filter_map(|(k, v)| v.map(|v| (k.to_owned(), v)))
                .collect()
            })
            .collect()
    }

    #[zbus(signal)]
    async fn batteries_changed(emitter: &SignalEmitter<'_>) -> zbus::Result<()>;
}

/// Follows UPower's signals (devices added or removed, any device's properties) and UPower
/// itself appearing or leaving, and after a quiet moment reads the list again and announces a
/// change. No polling. Runs forever.
#[cfg(target_os = "linux")]
pub async fn watch_batteries(
    connection: Connection,
    batteries: SharedBatteries,
    bluetooth: SharedBluetooth,
) {
    use crate::upower::UPOWER;

    let signals = MatchRule::builder()
        .msg_type(zbus::message::Type::Signal)
        .sender(UPOWER)
        .build();
    let owner = MatchRule::builder()
        .msg_type(zbus::message::Type::Signal)
        .sender("org.freedesktop.DBus")
        .member("NameOwnerChanged")
        .arg(0, UPOWER)
        .build();
    let (Ok(signals), Ok(owner)) = (signals, owner) else {
        return log::warn("cannot follow UPower");
    };
    let (signals, owner) = match (
        MessageStream::for_match_rule(signals, &connection, None).await,
        MessageStream::for_match_rule(owner, &connection, None).await,
    ) {
        (Ok(a), Ok(b)) => (a, b),
        (Err(err), _) | (_, Err(err)) => {
            return log::warn(&format!("cannot follow UPower: {err}"));
        }
    };
    let mut stream = futures_lite::stream::or(signals, owner);
    while stream.next().await.is_some() {
        debounce::settle(&mut stream, debounce::QUIET, debounce::MAX_WAIT, None).await;
        let (batteries, bluetooth) = (batteries.clone(), bluetooth.clone());
        match unblock(move || batteries_due(&batteries, &bluetooth)).await {
            Ok(true) => {
                if let Err(err) = announce_batteries(&connection).await {
                    log::warn(&format!("emitting battery signals failed: {err}"));
                }
            }
            Ok(false) => {}
            Err(err) => log::warn(&format!("reading UPower failed: {err}")),
        }
    }
}

/// Reads UPower again and says whether `BatteriesChanged` is due: a level, a state, a device or
/// a family differs from what clients were last told. Blocks (UPower): call it off the executor.
pub fn batteries_due(
    batteries: &SharedBatteries,
    bluetooth: &SharedBluetooth,
) -> Result<bool, String> {
    batteries.refresh_with(&bluetooth.list())
}

#[cfg(target_os = "linux")]
async fn announce_batteries(connection: &Connection) -> zbus::Result<()> {
    let iface = connection
        .object_server()
        .interface::<_, BatteriesIface>(OBJECT_PATH)
        .await?;
    BatteriesIface::batteries_changed(iface.signal_emitter()).await
}

/// Chosen at runtime: BlueZ on Linux, a fake in `--session` development.
pub type DynBluez = Box<dyn Bluez>;

impl Bluez for DynBluez {
    fn snapshot(&self) -> Result<crate::bluetooth::Raw, BtError> {
        (**self).snapshot()
    }
    fn set_powered(&self, on: bool) -> Result<(), BtError> {
        (**self).set_powered(on)
    }
    fn set_pairable(&self, adapter: &str, on: bool) -> Result<(), BtError> {
        (**self).set_pairable(adapter, on)
    }
    fn set_discoverable(&self, adapter: &str, on: bool) -> Result<(), BtError> {
        (**self).set_discoverable(adapter, on)
    }
    fn register_agent(&self) -> Result<(), BtError> {
        (**self).register_agent()
    }
    fn unregister_agent(&self) -> Result<(), BtError> {
        (**self).unregister_agent()
    }
    fn start_discovery(&self, adapter: &str) -> Result<(), BtError> {
        (**self).start_discovery(adapter)
    }
    fn stop_discovery(&self, adapter: &str) -> Result<(), BtError> {
        (**self).stop_discovery(adapter)
    }
    fn pair(&self, adapter: &str, address: &str, timeout: Duration) -> Result<(), BtError> {
        (**self).pair(adapter, address, timeout)
    }
    fn set_trusted(&self, adapter: &str, address: &str) -> Result<(), BtError> {
        (**self).set_trusted(adapter, address)
    }
    fn set_alias(&self, adapter: &str, address: &str, alias: &str) -> Result<(), BtError> {
        (**self).set_alias(adapter, address, alias)
    }
    fn connect(&self, adapter: &str, address: &str, timeout: Duration) -> Result<(), BtError> {
        (**self).connect(adapter, address, timeout)
    }
    fn disconnect(&self, adapter: &str, address: &str) -> Result<(), BtError> {
        (**self).disconnect(adapter, address)
    }
    fn remove(&self, adapter: &str, address: &str) -> Result<(), BtError> {
        (**self).remove(adapter, address)
    }
}

pub type SharedBluetooth = Arc<Bluetooth<DynBluez>>;

/// Whether a keyboard or a gamepad is connected (`InputPresent`).
pub type SharedInput = Arc<InputPresence<crate::input::DynInputSource>>;

/// How often the kernel's input devices are looked at. `ruya-inputd` rescans at the same pace.
#[cfg(target_os = "linux")]
const INPUT_POLL: Duration = Duration::from_secs(2);

/// `ListGamepads`: one dictionary per pad, `{ id, name, family, model, transport }`.
fn gamepad_dicts(pads: &[crate::input::Gamepad]) -> Vec<HashMap<String, OwnedVariant>> {
    pads.iter()
        .map(|p| {
            let own = |v: Variant<'_>| OwnedVariant::try_from(v).ok();
            [
                ("id", own(Variant::from(p.id.clone()))),
                ("name", own(Variant::from(p.name.clone()))),
                ("family", own(Variant::from(p.family))),
                ("model", own(Variant::from(p.model))),
                ("transport", own(Variant::from(p.transport))),
            ]
            .into_iter()
            .filter_map(|(k, v)| v.map(|v| (k.to_owned(), v)))
            .collect()
        })
        .collect()
}

pub struct BluetoothIface {
    bt: SharedBluetooth,
    input: SharedInput,
    /// Told when the Bluetooth devices changed, because a controller's family in `ListBatteries`
    /// comes from them (T-300).
    batteries: SharedBatteries,
}

/// Who sent this call, for a journal line: "asked by <program> (<unit>)". A caller that is gone or
/// cannot be read is "asked by an unknown caller": the line is a trace, never a decision.
async fn asked_by(header: Option<&Header<'_>>, connection: &Connection) -> String {
    let pid = async {
        let sender = header?.sender()?.clone();
        let bus = fdo::DBusProxy::new(connection).await.ok()?;
        bus.get_connection_unix_process_id(sender.into()).await.ok()
    };
    let read = |pid: u32, file: &str| std::fs::read_to_string(format!("/proc/{pid}/{file}")).ok();
    let caller = match pid.await {
        Some(pid) => read(pid, "comm").zip(read(pid, "cgroup")),
        None => None,
    };
    match caller {
        Some((comm, cgroup)) => caller_text(&comm, &cgroup),
        None => "asked by an unknown caller".to_owned(),
    }
}

/// [`asked_by`]'s text from the caller's `/proc/<pid>/comm` and `/proc/<pid>/cgroup` (cgroup v2:
/// one line `0::<path>`, whose last part is the unit).
fn caller_text(comm: &str, cgroup: &str) -> String {
    let unit = cgroup.trim_end().rsplit('/').next().unwrap_or_default();
    log::clean(&format!("asked by {} ({unit})", comm.trim_end()))
}

/// Root and the user the service runs as may open the controller pairing window (the bus policy
/// lets no one else call at all; this is the service's own check). Fails closed.
async fn caller_may_pair(header: &Header<'_>, connection: &Connection) -> bool {
    let Some(sender) = header.sender() else {
        return false;
    };
    let Ok(bus) = fdo::DBusProxy::new(connection).await else {
        return false;
    };
    let caller = bus
        .get_connection_unix_user(sender.clone().into())
        .await
        .ok();
    let own = match connection.unique_name() {
        Some(name) => bus
            .get_connection_unix_user(name.inner().clone().into())
            .await
            .ok(),
        None => None,
    };
    crate::pairing::caller_allowed(caller, own)
}

impl BluetoothIface {
    pub fn new(bt: SharedBluetooth, input: SharedInput, batteries: SharedBatteries) -> Self {
        BluetoothIface {
            bt,
            input,
            batteries,
        }
    }

    async fn emit(&self, emitter: &SignalEmitter<'_>, changes: &bluetooth::Changes) {
        let result = async {
            if changes.powered {
                self.powered_changed(emitter).await?;
            }
            if changes.discovering {
                self.discovering_changed(emitter).await?;
            }
            if changes.devices {
                Self::devices_changed(emitter).await?;
                // A pad that bonded or connected after UPower listed its battery (or was
                // forgotten) changes the family `ListBatteries` reports.
                if self.batteries.recheck(&self.bt.list()) {
                    BatteriesIface::batteries_changed(emitter).await?;
                }
            }
            if changes.adapters {
                self.primary_adapter_off_changed(emitter).await?;
                self.adapter_in_use_changed(emitter).await?;
            }
            if changes.pairing {
                self.controller_pairing_state_changed(emitter).await?;
            }
            if changes.rejected {
                Self::controller_pairing_rejected(emitter).await?;
            }
            Ok::<(), zbus::Error>(())
        }
        .await;
        if let Err(err) = result {
            log::warn(&format!("emitting Bluetooth signals failed: {err}"));
        }
    }

    /// Reads BlueZ again (off the executor: it blocks) and announces what changed.
    async fn settle(&self, emitter: &SignalEmitter<'_>) {
        let bt = self.bt.clone();
        match unblock(move || bt.refresh()).await {
            Ok(changes) => self.emit(emitter, &changes).await,
            Err(err) => log::warn(&format!("reading BlueZ failed: {}", err.0)),
        }
    }
}

#[interface(name = "org.ruyaos.Devices1.Bluetooth")]
impl BluetoothIface {
    #[zbus(property)]
    fn powered(&self) -> bool {
        self.bt.powered()
    }

    #[zbus(property)]
    async fn set_powered(
        &mut self,
        on: bool,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> zbus::fdo::Result<()> {
        let bt = self.bt.clone();
        match unblock(move || bt.set_powered(on)).await {
            Ok(changes) => {
                // `Powered` itself is announced by zbus after a successful Set.
                let rest = bluetooth::Changes {
                    powered: false,
                    ..changes
                };
                self.emit(&emitter, &rest).await;
                Ok(())
            }
            Err(err) => Err(zbus::fdo::Error::Failed(err.0)),
        }
    }

    #[zbus(property)]
    fn discovering(&self) -> bool {
        self.bt.discovering()
    }

    fn list_devices(&self) -> Vec<HashMap<String, OwnedVariant>> {
        self.bt
            .list()
            .into_iter()
            .map(|d| {
                let own = |v: Variant<'_>| OwnedVariant::try_from(v).ok();
                [
                    ("id", own(Variant::from(d.id.clone()))),
                    ("name", own(Variant::from(d.name.clone()))),
                    ("device_name", own(Variant::from(d.device_name.clone()))),
                    ("kind", own(Variant::from(d.kind))),
                    ("keyboard", own(Variant::from(d.keyboard))),
                    ("family", own(Variant::from(d.family))),
                    ("model", own(Variant::from(d.model))),
                    ("paired", own(Variant::from(d.paired))),
                    ("bonded", own(Variant::from(d.bonded))),
                    ("connected", own(Variant::from(d.connected))),
                    ("trusted", own(Variant::from(d.trusted))),
                    ("battery", own(Variant::from(d.battery))),
                    ("adapter", own(Variant::from(d.adapter.clone()))),
                ]
                .into_iter()
                .filter_map(|(k, v)| v.map(|v| (k.to_owned(), v)))
                .collect()
            })
            .collect()
    }

    async fn start_scan(&self, #[zbus(signal_emitter)] emitter: SignalEmitter<'_>) -> String {
        let bt = self.bt.clone();
        let status = unblock(move || bt.start_scan(Instant::now())).await;
        self.settle(&emitter).await;
        status.as_str().to_owned()
    }

    async fn stop_scan(&self, #[zbus(signal_emitter)] emitter: SignalEmitter<'_>) -> String {
        let bt = self.bt.clone();
        let status = unblock(move || bt.stop_scan()).await;
        self.settle(&emitter).await;
        status.as_str().to_owned()
    }

    async fn pair(
        &self,
        id: &str,
        keyboard_confirmed: bool,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> String {
        let (bt, id) = (self.bt.clone(), id.to_owned());
        let status = unblock(move || bt.pair_with(&id, keyboard_confirmed, Instant::now)).await;
        self.settle(&emitter).await;
        status.as_str().to_owned()
    }

    async fn forget(&self, id: &str, #[zbus(signal_emitter)] emitter: SignalEmitter<'_>) -> String {
        let (bt, id) = (self.bt.clone(), id.to_owned());
        let status = unblock(move || bt.forget(&id)).await;
        self.settle(&emitter).await;
        status.as_str().to_owned()
    }

    async fn connect(
        &self,
        id: &str,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> String {
        let (bt, id) = (self.bt.clone(), id.to_owned());
        let status = unblock(move || bt.connect(&id)).await;
        self.settle(&emitter).await;
        status.as_str().to_owned()
    }

    async fn disconnect(
        &self,
        id: &str,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> String {
        let (bt, id) = (self.bt.clone(), id.to_owned());
        let status = unblock(move || bt.disconnect(&id)).await;
        self.settle(&emitter).await;
        status.as_str().to_owned()
    }

    /// The shell's idle report (T-202): the rule is in `idle_pads.rs`.
    async fn report_idle(
        &self,
        idle_seconds: u32,
        timeout_seconds: u32,
        hold: bool,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> String {
        let bt = self.bt.clone();
        let report = IdleReport::from_seconds(idle_seconds, timeout_seconds, hold);
        let disconnected = unblock(move || bt.report_idle(Instant::now(), report)).await;
        if !disconnected.is_empty() {
            self.settle(&emitter).await;
        }
        bluetooth::Status::Ok.as_str().to_owned()
    }

    async fn rename(
        &self,
        id: &str,
        name: &str,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> String {
        let (bt, id, name) = (self.bt.clone(), id.to_owned(), name.to_owned());
        let status = unblock(move || bt.rename(&id, &name)).await;
        self.settle(&emitter).await;
        status.as_str().to_owned()
    }

    #[zbus(signal)]
    async fn devices_changed(emitter: &SignalEmitter<'_>) -> zbus::Result<()>;

    /// The game controllers present now (T-453), over USB or Bluetooth, from the same read as
    /// `InputPresent` and `GamepadConnected`. See `Devices1.xml`.
    fn list_gamepads(&self) -> Vec<HashMap<String, OwnedVariant>> {
        gamepad_dicts(&self.input.pads())
    }

    /// A game controller appeared (T-260). See `Devices1.xml`.
    #[zbus(signal)]
    async fn gamepad_connected(
        emitter: &SignalEmitter<'_>,
        id: &str,
        name: &str,
        family: &str,
        transport: &str,
        model: &str,
    ) -> zbus::Result<()>;

    #[zbus(signal)]
    async fn gamepad_disconnected(
        emitter: &SignalEmitter<'_>,
        id: &str,
        name: &str,
        family: &str,
        transport: &str,
        model: &str,
    ) -> zbus::Result<()>;

    /// The primary adapter's name ("hci1") while it is off and another adapter is on, else "".
    #[zbus(property)]
    fn primary_adapter_off(&self) -> String {
        self.bt
            .primary_off()
            .map(|(off, _)| off)
            .unwrap_or_default()
    }

    /// The name of an adapter that is on while the primary one is off, else "".
    #[zbus(property)]
    fn adapter_in_use(&self) -> String {
        self.bt.primary_off().map(|(_, on)| on).unwrap_or_default()
    }

    #[zbus(property)]
    fn controller_pairing_state(&self) -> String {
        self.bt.pairing_state().as_str().to_owned()
    }

    #[zbus(property)]
    fn input_present(&self) -> bool {
        self.input.present()
    }

    async fn start_controller_pairing(
        &self,
        seconds: u32,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] connection: &Connection,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> String {
        let allowed = caller_may_pair(&header, connection).await;
        let bt = self.bt.clone();
        let status =
            unblock(move || bt.start_controller_pairing(Instant::now(), seconds, allowed)).await;
        self.settle(&emitter).await;
        status.as_str().to_owned()
    }

    async fn stop_controller_pairing(
        &self,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] connection: &Connection,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> String {
        let allowed = caller_may_pair(&header, connection).await;
        let bt = self.bt.clone();
        let status = unblock(move || bt.stop_controller_pairing(allowed)).await;
        self.settle(&emitter).await;
        status.as_str().to_owned()
    }

    #[zbus(signal)]
    async fn controller_pairing_rejected(emitter: &SignalEmitter<'_>) -> zbus::Result<()>;
}

#[cfg(target_os = "linux")]
enum Wake {
    Signal,
    ScanOver,
    Closed,
}

/// Follows BlueZ's signals (devices and adapters added or removed, any property) and BlueZ
/// itself appearing or leaving, and after a quiet moment reads it again and announces what
/// changed. Also ends the scan when its 30 s are up. No polling. Runs forever.
#[cfg(target_os = "linux")]
pub async fn watch_bluetooth(connection: Connection, bt: SharedBluetooth) {
    use crate::bluez::BLUEZ;

    let signals = MatchRule::builder()
        .msg_type(zbus::message::Type::Signal)
        .sender(BLUEZ)
        .build();
    let owner = MatchRule::builder()
        .msg_type(zbus::message::Type::Signal)
        .sender("org.freedesktop.DBus")
        .member("NameOwnerChanged")
        .arg(0, BLUEZ)
        .build();
    let (Ok(signals), Ok(owner)) = (signals, owner) else {
        return log::warn("cannot follow BlueZ");
    };
    let (signals, owner) = match (
        MessageStream::for_match_rule(signals, &connection, None).await,
        MessageStream::for_match_rule(owner, &connection, None).await,
    ) {
        (Ok(a), Ok(b)) => (a, b),
        (Err(err), _) | (_, Err(err)) => {
            return log::warn(&format!("cannot follow BlueZ: {err}"));
        }
    };
    let mut stream = futures_lite::stream::or(signals, owner);
    // Things that happen outside any call (the agent refuses a device, the window pairs a pad
    // by itself) are announced from here.
    {
        let (bt, connection) = (bt.clone(), connection.clone());
        bt.clone()
            .set_notifier(Arc::new(move || match bt.refresh() {
                Ok(changes) if changes.any() => {
                    if let Err(err) = future::block_on(announce_bluetooth(&connection, &changes)) {
                        log::warn(&format!("emitting Bluetooth signals failed: {err}"));
                    }
                }
                Ok(_) => {}
                Err(err) => log::warn(&format!("reading BlueZ failed: {}", err.0)),
            }));
    }
    loop {
        // A BlueZ signal, the end of the scan we started, or the end of the pairing window,
        // whichever comes first.
        let deadline = next_deadline(&bt);
        let event = future::or(
            async {
                if stream.next().await.is_some() {
                    Wake::Signal
                } else {
                    Wake::Closed
                }
            },
            async {
                match deadline {
                    Some(at) => {
                        async_io::Timer::at(at).await;
                        Wake::ScanOver
                    }
                    None => future::pending().await,
                }
            },
        )
        .await;
        match event {
            Wake::Signal => {
                // Wait for a quiet moment, but never longer than MAX_WAIT (a scan sends a
                // signal per device every second or so) and never past the scan's deadline.
                debounce::settle(
                    &mut stream,
                    debounce::QUIET,
                    debounce::MAX_WAIT,
                    next_deadline(&bt),
                )
                .await;
            }
            Wake::ScanOver => {}
            Wake::Closed => return,
        }
        // Ends the scan and the window if their time is up (a no-op otherwise), whatever woke us.
        let bt2 = bt.clone();
        unblock(move || bt2.tick(Instant::now())).await;
        let bt2 = bt.clone();
        // Read, then let the window look at what was read (a controller paired, a gamepad in
        // pairing mode); what that changed is announced with the rest.
        let read = unblock(move || {
            let changes = bt2.refresh();
            let next = bt2.pump();
            (changes.map(|c| c.merge(bt2.take_pending())), bt2, next)
        })
        .await;
        let (changes, bt2, next) = read;
        if let Some(address) = next {
            // Pairing takes seconds: not in this loop. It announces its result itself.
            unblock(move || {
                bt2.window_pair(&address, Instant::now);
                bt2.notify();
            })
            .detach();
        }
        match changes {
            Ok(changes) if changes.any() => {
                if let Err(err) = announce_bluetooth(&connection, &changes).await {
                    log::warn(&format!("emitting Bluetooth signals failed: {err}"));
                }
            }
            Ok(_) => {}
            Err(err) => log::warn(&format!("reading BlueZ failed: {}", err.0)),
        }
    }
}

/// The earlier of the end of the scan we started and the end of the pairing window.
#[cfg(target_os = "linux")]
fn next_deadline(bt: &SharedBluetooth) -> Option<Instant> {
    [bt.scan_deadline(), bt.window_deadline()]
        .into_iter()
        .flatten()
        .min()
}

/// Looks at the kernel's input devices every `INPUT_POLL` and announces `InputPresent` when it
/// changed. Runs forever.
#[cfg(target_os = "linux")]
pub async fn watch_input(connection: Connection, input: SharedInput) {
    loop {
        async_io::Timer::after(INPUT_POLL).await;
        let input2 = input.clone();
        let (changed, pads) =
            unblock(move || (input2.refresh(), input2.take_gamepad_events())).await;
        if !changed && pads.is_empty() {
            continue;
        }
        let iface = match connection
            .object_server()
            .interface::<_, BluetoothIface>(OBJECT_PATH)
            .await
        {
            Ok(iface) => iface,
            Err(err) => {
                log::warn(&format!("the input changes cannot be announced: {err}"));
                continue;
            }
        };
        let emitter = iface.signal_emitter();
        // One signal that fails to go out must not take the rest of this tick's pads with it.
        if changed {
            let this = iface.get().await;
            if let Err(err) = this.input_present_changed(emitter).await {
                log::warn(&format!("emitting InputPresent failed: {err}"));
            }
        }
        for event in &pads {
            let sent = match event {
                GamepadEvent::Connected(p) => {
                    BluetoothIface::gamepad_connected(
                        emitter,
                        &p.id,
                        &p.name,
                        p.family,
                        p.transport,
                        p.model,
                    )
                    .await
                }
                GamepadEvent::Disconnected(p) => {
                    BluetoothIface::gamepad_disconnected(
                        emitter,
                        &p.id,
                        &p.name,
                        p.family,
                        p.transport,
                        p.model,
                    )
                    .await
                }
            };
            if let Err(err) = sent {
                log::warn(&format!("emitting a gamepad change failed: {err}"));
            }
        }
    }
}

#[cfg(target_os = "linux")]
async fn announce_bluetooth(
    connection: &Connection,
    changes: &bluetooth::Changes,
) -> zbus::Result<()> {
    let iface = connection
        .object_server()
        .interface::<_, BluetoothIface>(OBJECT_PATH)
        .await?;
    let this = iface.get().await;
    this.emit(iface.signal_emitter(), changes).await;
    Ok(())
}

/// Chosen at runtime: udisks2 on Linux, a fake in `--session` development.
pub type DynUdisks = Box<dyn Udisks>;

impl Udisks for DynUdisks {
    fn volumes(&self) -> Result<Vec<crate::storage::RawVolume>, String> {
        (**self).volumes()
    }
    fn media_gid(&self) -> Option<u32> {
        (**self).media_gid()
    }
    fn mount(&self, id: &str, options: &str) -> Result<(), String> {
        (**self).mount(id, options)
    }
    fn unmount(&self, id: &str) -> Result<(), crate::storage::UnmountError> {
        (**self).unmount(id)
    }
    fn power_off(&self, id: &str) -> Result<(), String> {
        (**self).power_off(id)
    }
    fn drives(&self) -> Result<Vec<RawDrive>, String> {
        (**self).drives()
    }
    fn can_format(&self, filesystem: &str) -> Result<bool, String> {
        (**self).can_format(filesystem)
    }
    fn erase(&self, disk: &str, table: Table) -> Result<(), EraseError> {
        (**self).erase(disk, table)
    }
    fn make_filesystem(
        &self,
        disk: &str,
        table: Table,
        filesystem: &str,
        label: &str,
    ) -> Result<String, String> {
        (**self).make_filesystem(disk, table, filesystem, label)
    }
}

pub type SharedStorage = Arc<Storage<DynUdisks>>;

pub type SharedFormats = Arc<Formats<DynUdisks>>;

/// Chosen at runtime: statvfs and directory walks on Linux, a scripted fake in `--session`.
pub type DynSource = Box<dyn SystemSource>;

pub type SharedUsage = Arc<SystemUsage<DynSource, MonotonicClock>>;

/// Chosen at runtime: the real file system on Linux, a made-up stick in `--session`.
pub type DynScanSource = Box<dyn ScanSource>;

pub type SharedScans = Arc<Scans<DynScanSource, MonotonicClock>>;

pub struct StorageIface {
    storage: SharedStorage,
    usage: SharedUsage,
    scans: SharedScans,
    formats: SharedFormats,
}

/// How long Profiles1 may take to say who is signed in, and to check a PIN.
const PROFILES_ANSWER: Duration = Duration::from_secs(5);
const PIN_ANSWER: Duration = Duration::from_secs(10);

/// Format's arguments, but for `args`.
struct FormatRequest<'a> {
    token: &'a str,
    label: &'a str,
    admin_id: &'a str,
    admin_pin: &'a str,
}

impl StorageIface {
    pub fn new(
        storage: SharedStorage,
        usage: SharedUsage,
        scans: SharedScans,
        formats: SharedFormats,
    ) -> Self {
        StorageIface {
            storage,
            usage,
            scans,
            formats,
        }
    }

    /// What ScanVolume has to do.
    fn scan_job(&self, id: &str, force: bool) -> Result<Begin, drive_scan::Status> {
        if self.storage.is_formatting(id) {
            return Err(drive_scan::Status::Busy);
        }
        self.scans.request(&self.storage.list(), id, force)
    }

    /// Everything between a Format call with good arguments and its start, in the contract's order: who
    /// asks, the drive, the PIN. The answer of a no has the attempts left and the wait.
    async fn start_format(
        &self,
        connection: &Connection,
        (caller, own): (Option<u32>, Option<u32>),
        asked: FormatRequest<'_>,
    ) -> Result<format::Job, (format::Status, u32, u32)> {
        let no = |status| (status, 0, 0);
        // Root is nobody's profile: Profiles1 is not asked.
        let state = match caller {
            Some(0) => None,
            _ => within(PROFILES_ANSWER, profiles(connection))
                .await
                .flatten(),
        };
        let admin = format::admin_rule(caller, own, state.as_ref(), asked.admin_id).map_err(no)?;
        let (formats, token) = (self.formats.clone(), asked.token.to_owned());
        unblock(move || formats.check(&token)).await.map_err(no)?;
        if admin == Admin::CheckPin {
            if asked.admin_pin.is_empty() {
                return Err(no(format::Status::PinRequired));
            }
            let answer = ruya_bus::verify_admin(connection, asked.admin_id, asked.admin_pin);
            match ask_within(PIN_ANSWER, answer).await {
                Ok((status, left, wait)) => match format::pin_status(&status) {
                    format::Status::Ok => {}
                    status => return Err((status, left, wait)),
                },
                Err(err) => {
                    log::warn(&format!("Profiles1 VerifyAdmin: {err}"));
                    return Err(no(format::Status::Forbidden));
                }
            }
        }
        let formats = self.formats.clone();
        let (token, label) = (asked.token.to_owned(), asked.label.to_owned());
        unblock(move || formats.start(&token, &label))
            .await
            .map_err(no)
    }

    /// `VolumeAdded` first, then `VolumesChanged` (the contract's order).
    async fn emit(emitter: &SignalEmitter<'_>, changes: &storage::Changes) {
        for id in &changes.added {
            if let Err(err) = Self::volume_added(emitter, id.clone()).await {
                log::warn(&format!("emitting VolumeAdded failed: {err}"));
            }
        }
        if changes.changed {
            if let Err(err) = Self::volumes_changed(emitter).await {
                log::warn(&format!("emitting VolumesChanged failed: {err}"));
            }
        }
    }
}

/// ListVolumes' record of a volume.
pub fn volume_record(v: &storage::Volume) -> BTreeMap<String, OwnedVariant> {
    let own = |v: Variant<'_>| OwnedVariant::try_from(v).ok();
    [
        ("id", own(Variant::from(v.id.clone()))),
        ("drive", own(Variant::from(v.drive.clone()))),
        ("label", own(Variant::from(v.label.clone()))),
        ("filesystem", own(Variant::from(v.filesystem))),
        ("fs_uuid", own(Variant::from(v.fs_uuid.clone()))),
        ("size_bytes", own(Variant::from(v.size_bytes))),
        ("free_bytes", own(Variant::from(v.free_bytes))),
        ("removable", own(Variant::from(v.removable))),
        ("mounted", own(Variant::from(v.mounted))),
        ("mount_point", own(Variant::from(v.mount_point.clone()))),
        ("read_only", own(Variant::from(v.read_only))),
    ]
    .into_iter()
    .filter_map(|(k, v)| v.map(|v| (k.to_owned(), v)))
    .collect()
}

#[interface(name = "org.ruyaos.Devices1.Storage")]
impl StorageIface {
    fn list_volumes(&self) -> Vec<BTreeMap<String, OwnedVariant>> {
        self.storage.list().iter().map(volume_record).collect()
    }

    /// Total and free are read on every call (one syscall, still off the executor); apps and
    /// profile data are the cached directory sizes, unknown (-1) until the first walk finishes.
    /// When the cache is stale the call answers with what it has and starts the walk, which ends
    /// in `SystemUsageChanged`; the walk never runs on the executor.
    async fn get_system_usage(
        &self,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> BTreeMap<String, OwnedVariant> {
        let usage = self.usage.clone();
        let now = unblock(move || usage.current()).await;
        if self.usage.needs_refresh() {
            let connection = emitter.connection().clone();
            let usage = self.usage.clone();
            zruntime::spawn(refresh_usage(connection, usage)).detach();
        }
        [
            ("total_bytes", now.total_bytes),
            ("free_bytes", now.free_bytes),
            ("apps_bytes", now.apps_bytes),
            ("data_bytes", now.data_bytes),
            ("system_bytes", now.system_bytes),
        ]
        .into_iter()
        .filter_map(|(k, v)| {
            OwnedVariant::try_from(Variant::from(v))
                .ok()
                .map(|v| (k.to_owned(), v))
        })
        .collect()
    }

    /// Answers at once; the walk runs on the blocking pool (`drive_scan.rs`) and ends in
    /// `VolumeScanChanged`.
    async fn scan_volume(
        &self,
        id: &str,
        force: bool,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> String {
        match self.scan_job(id, force) {
            Ok(Begin::Nothing) => drive_scan::Status::Ok,
            Ok(Begin::Run(job)) => {
                zruntime::spawn(run_scan(
                    emitter.connection().clone(),
                    self.scans.clone(),
                    job,
                ))
                .detach();
                drive_scan::Status::Ok
            }
            Err(status) => status,
        }
        .as_str()
        .to_owned()
    }

    /// From the scans' state: a short lock, no walking.
    fn get_volume_scan(&self, id: &str) -> BTreeMap<String, OwnedVariant> {
        scan_dict(&self.scans.get(&self.storage.list(), id))
    }

    fn cancel_scan(&self, id: &str) {
        self.scans.cancel(id);
    }

    async fn eject(&self, id: &str, #[zbus(signal_emitter)] emitter: SignalEmitter<'_>) -> String {
        let (storage, scans, id) = (self.storage.clone(), self.scans.clone(), id.to_owned());
        // Sent from between the unmount and the power-off (`Storage::eject`).
        let between = emitter.to_owned();
        let status = unblock(move || {
            let unmounted = || {
                if let Err(err) = futures_lite::future::block_on(Self::volumes_changed(&between)) {
                    log::warn(&format!("emitting VolumesChanged failed: {err}"));
                }
            };
            eject_drive(&storage, &scans, &id, SCAN_STOP_WAIT, unmounted)
        })
        .await;
        // Do not wait for udisks' signals: the volume should leave the list as the call returns.
        let storage = self.storage.clone();
        match unblock(move || storage.refresh()).await {
            Ok(changes) => Self::emit(&emitter, &changes).await,
            Err(err) => log::warn(&format!("reading udisks2 failed: {err}")),
        }
        status.as_str().to_owned()
    }

    /// Plain report files onto a mounted removable volume (`report.rs` checks and writes, on the
    /// blocking pool; the content is the caller's).
    #[zbus(out_args("status", "path"))]
    async fn save_report(&self, id: &str, files: BTreeMap<String, String>) -> (String, String) {
        let (storage, id) = (self.storage.clone(), id.to_owned());
        let (status, path) = unblock(move || report::save(&storage, &id, &files)).await;
        (status.as_str().to_owned(), path)
    }

    /// The regular files at the top of a removable volume (`volume_files.rs` checks and reads
    /// names and sizes, on the blocking pool; RUY-42).
    #[zbus(out_args("status", "files"))]
    async fn list_files(
        &self,
        id: &str,
        suffix: &str,
    ) -> (String, Vec<BTreeMap<String, OwnedVariant>>) {
        let (storage, id, suffix) = (self.storage.clone(), id.to_owned(), suffix.to_owned());
        let (status, files) = unblock(move || volume_files::list(&storage, &id, &suffix)).await;
        let rows = files
            .into_iter()
            .map(|f| {
                dict(vec![
                    ("name", Variant::from(f.name)),
                    (
                        "size_bytes",
                        Variant::from(i64::try_from(f.size_bytes).unwrap_or(i64::MAX)),
                    ),
                    ("modified", Variant::from(f.modified)),
                ])
            })
            .collect();
        (status.as_str().to_owned(), rows)
    }

    /// One plain text file of a removable volume, capped at `max_bytes` before it is read
    /// (`volume_files.rs`, on the blocking pool; RUY-42).
    #[zbus(out_args("status", "text"))]
    async fn read_file(&self, id: &str, name: &str, max_bytes: u32) -> (String, String) {
        let (storage, id, name) = (self.storage.clone(), id.to_owned(), name.to_owned());
        let (status, text) =
            unblock(move || volume_files::read(&storage, &id, &name, max_bytes)).await;
        (status.as_str().to_owned(), text)
    }

    /// The removable drives as wholes, each with the token that names it for `Format`.
    async fn list_format_drives(&self) -> Vec<BTreeMap<String, OwnedVariant>> {
        let formats = self.formats.clone();
        let drives = unblock(move || formats.list()).await;
        drives.iter().map(format_drive_record).collect()
    }

    /// Checks everything (`format.rs`), then erases in the background: the answer "ok" says it started.
    #[zbus(out_args("status", "attempts_left", "retry_after_secs"))]
    #[allow(clippy::too_many_arguments)] // the contract's
    async fn format(
        &self,
        token: &str,
        filesystem: &str,
        label: &str,
        admin_id: &str,
        admin_pin: &str,
        args: HashMap<String, OwnedVariant>,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] connection: &Connection,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> (String, u32, u32) {
        let answer = |status: format::Status, left, wait| (status.as_str().to_owned(), left, wait);
        if let Err(status) = format::check_request(token, filesystem, label, args.len()) {
            return answer(status, 0, 0);
        }
        let asked = FormatRequest {
            token,
            label,
            admin_id,
            admin_pin,
        };
        let callers = callers(connection, &header).await;
        match self.start_format(connection, callers, asked).await {
            Ok(job) => {
                let work = run_format(
                    connection.clone(),
                    self.scans.clone(),
                    self.formats.clone(),
                    job,
                );
                zruntime::spawn(work).detach();
                if let Err(err) = Self::format_changed(&emitter).await {
                    log::warn(&format!("emitting FormatChanged failed: {err}"));
                }
                answer(format::Status::Ok, 0, 0)
            }
            Err((status, left, wait)) => answer(status, left, wait),
        }
    }

    fn get_format(&self) -> BTreeMap<String, OwnedVariant> {
        format_record(&self.formats.report())
    }

    #[zbus(signal)]
    async fn format_changed(emitter: &SignalEmitter<'_>) -> zbus::Result<()>;

    #[zbus(signal)]
    async fn volumes_changed(emitter: &SignalEmitter<'_>) -> zbus::Result<()>;

    #[zbus(signal)]
    async fn volume_added(emitter: &SignalEmitter<'_>, id: String) -> zbus::Result<()>;

    #[zbus(signal)]
    async fn system_usage_changed(emitter: &SignalEmitter<'_>) -> zbus::Result<()>;

    #[zbus(signal)]
    async fn volume_scan_changed(emitter: &SignalEmitter<'_>, id: String) -> zbus::Result<()>;
}

/// ListFormatDrives' record of a drive.
pub fn format_drive_record(d: &format::FormatDrive) -> BTreeMap<String, OwnedVariant> {
    let filesystems: Vec<String> = d
        .exfat
        .then(|| format::EXFAT.to_owned())
        .into_iter()
        .collect();
    dict(vec![
        ("drive", Variant::from(d.drive.clone())),
        ("token", Variant::from(d.token.clone())),
        ("name", Variant::from(d.name.clone())),
        (
            "size_bytes",
            Variant::from(i64::try_from(d.size_bytes).unwrap_or(i64::MAX)),
        ),
        ("volumes", Variant::from(d.volumes.clone())),
        (
            "other_partitions",
            Variant::from(u32::try_from(d.other_partitions).unwrap_or(u32::MAX)),
        ),
        ("filesystems", Variant::from(filesystems)),
        ("recommended", Variant::from(format::EXFAT)),
        ("max_label", Variant::from(format::MAX_LABEL as u32)),
        (
            "refused",
            Variant::from(d.refused.map_or("", format::Status::as_str)),
        ),
    ])
}

/// GetFormat's record.
pub fn format_record(r: &format::Report) -> BTreeMap<String, OwnedVariant> {
    dict(vec![
        ("state", Variant::from(r.state.as_str())),
        ("drive", Variant::from(r.drive.clone())),
        (
            "reason",
            Variant::from(r.reason.map_or("", format::Status::as_str)),
        ),
        ("erased", Variant::from(r.erased)),
        ("volume", Variant::from(r.volume.clone())),
    ])
}

/// How long `Eject` waits for a walk of the volume to stop before it unmounts.
const SCAN_STOP_WAIT: Duration = Duration::from_secs(2);

/// The dictionary of `GetVolumeScan`: `state` s, `partial` b, `used_bytes` x, `categories`
/// aa{sv} (always present, empty when nothing was recognised), `other_bytes` x.
pub fn scan_dict(got: &drive_scan::VolumeScan) -> BTreeMap<String, OwnedVariant> {
    let number = |v: u64| Variant::from(i64::try_from(v).unwrap_or(i64::MAX));
    dict(vec![
        ("state", Variant::from(got.state.as_str())),
        ("partial", Variant::from(got.scan.partial)),
        ("used_bytes", number(got.scan.used_bytes)),
        (
            "categories",
            scan_rows(&got.scan.categories).unwrap_or_else(|| {
                Variant::Array(Array::new(&Signature::dict(
                    Signature::Str,
                    Signature::Variant,
                )))
            }),
        ),
        ("other_bytes", number(got.scan.other_bytes)),
    ])
}

/// `categories` of `GetVolumeScan` as `aa{sv}`.
fn scan_rows(totals: &[drive_scan::Total]) -> Option<Variant<'static>> {
    let number = |v: u64| Variant::from(i64::try_from(v).unwrap_or(i64::MAX));
    let row_type = Signature::dict(Signature::Str, Signature::Variant);
    let mut array = Array::new(&row_type);
    for t in totals {
        let mut row = Dict::new(&Signature::Str, &Signature::Variant);
        let fields: [(&str, Variant<'static>); 3] = [
            ("key", Variant::from(t.key)),
            ("bytes", number(t.bytes)),
            ("files", number(t.files)),
        ];
        for (k, v) in fields {
            row.append(Variant::from(k), Variant::Variant(Box::new(v)))
                .ok()?;
        }
        array.append(Variant::Dict(row)).ok()?;
    }
    Some(Variant::Array(array))
}

/// One drive scan on the blocking pool, then `VolumeScanChanged` if its result changed.
async fn run_scan(connection: Connection, scans: SharedScans, job: Job) {
    let id = job.id.clone();
    let changed = unblock(move || scans.run(&job)).await;
    if !changed {
        return;
    }
    match connection
        .object_server()
        .interface::<_, StorageIface>(OBJECT_PATH)
        .await
    {
        Ok(iface) => {
            if let Err(err) = StorageIface::volume_scan_changed(iface.signal_emitter(), id).await {
                log::warn(&format!("emitting VolumeScanChanged failed: {err}"));
            }
        }
        Err(err) => log::warn(&format!("emitting VolumeScanChanged failed: {err}")),
    }
}

/// Stops the scan that walks one of these volumes, and waits (at most `wait`) until its walk has let go of the
/// directory it is reading: an open directory makes the unmount "busy". Blocks.
fn stop_scans(scans: &Scans<DynScanSource, MonotonicClock>, volumes: &[String], wait: Duration) {
    for id in volumes {
        scans.cancel_and_wait(id, wait);
    }
}

/// `Eject`, which takes the whole drive: a scan of any of its volumes ends first. Blocks.
fn eject_drive<U: storage::Udisks>(
    storage: &Storage<U>,
    scans: &Scans<DynScanSource, MonotonicClock>,
    id: &str,
    wait: Duration,
    unmounted: impl FnOnce(),
) -> storage::Status {
    stop_scans(scans, &storage.on_the_drive_of(id), wait);
    storage.eject(id, unmounted)
}

/// One format on the blocking pool, then the signals: the volumes first, so that the new one is in the
/// list when FormatChanged says it is there.
async fn run_format(
    connection: Connection,
    scans: SharedScans,
    formats: SharedFormats,
    job: format::Job,
) {
    let changes = unblock(move || {
        // A walk of one of its volumes would keep the drive busy, as for `Eject`.
        stop_scans(&scans, &job.volumes, SCAN_STOP_WAIT);
        formats.run(&job)
    })
    .await;
    let served = connection.object_server();
    match served.interface::<_, StorageIface>(OBJECT_PATH).await {
        Ok(iface) => {
            let emitter = iface.signal_emitter();
            StorageIface::emit(emitter, &changes).await;
            if let Err(err) = StorageIface::format_changed(emitter).await {
                log::warn(&format!("emitting FormatChanged failed: {err}"));
            }
        }
        Err(err) => log::warn(&format!("emitting FormatChanged failed: {err}")),
    }
}

/// Recomputes the directory sizes on the blocking pool if they are stale and sends
/// `SystemUsageChanged` when they differ. A change signal that came in during a walk leaves the
/// result stale, so it goes round again (a few times at most).
pub async fn refresh_usage(connection: Connection, usage: SharedUsage) {
    for _ in 0..3 {
        let walking = usage.clone();
        let result = unblock(move || walking.refresh()).await;
        if result == Refresh::Changed {
            match connection
                .object_server()
                .interface::<_, StorageIface>(OBJECT_PATH)
                .await
            {
                Ok(iface) => {
                    if let Err(err) =
                        StorageIface::system_usage_changed(iface.signal_emitter()).await
                    {
                        log::warn(&format!("emitting SystemUsageChanged failed: {err}"));
                    }
                }
                Err(err) => log::warn(&format!("emitting SystemUsageChanged failed: {err}")),
            }
        }
        if result == Refresh::Skipped || !usage.needs_refresh() {
            return;
        }
    }
}

/// The Store sends `InstalledChanged` after an install, update or uninstall: the app sizes are
/// stale and its installation is walked again. Nothing is measured at start (RUY-1377: the first
/// `GetSystemUsage` starts the first measurement, so a boot nobody looks at walks nothing); follows
/// the Store's signal, no polling. Runs forever.
#[cfg(target_os = "linux")]
pub async fn watch_installed(connection: Connection, usage: SharedUsage) {
    let rule = MatchRule::builder()
        .msg_type(zbus::message::Type::Signal)
        .sender("org.ruyaos.Store1")
        .member("InstalledChanged")
        .build();
    let Ok(rule) = rule else {
        return log::warn("cannot follow the Store");
    };
    let mut stream = match MessageStream::for_match_rule(rule, &connection, None).await {
        Ok(stream) => stream,
        Err(err) => return log::warn(&format!("cannot follow the Store: {err}")),
    };
    while stream.next().await.is_some() {
        debounce::settle(&mut stream, debounce::QUIET, debounce::MAX_WAIT, None).await;
        usage.invalidate();
        refresh_usage(connection.clone(), usage.clone()).await;
    }
}

/// Follows udisks2's signals (objects added or removed, properties changed) and udisks2 itself
/// appearing or leaving, and after a quiet moment reads the list again (mounting new removable
/// volumes) and announces what changed. No polling. Runs forever.
#[cfg(target_os = "linux")]
pub async fn watch_storage(connection: Connection, storage: SharedStorage) {
    use crate::udisks::UDISKS;

    let signals = MatchRule::builder()
        .msg_type(zbus::message::Type::Signal)
        .sender(UDISKS)
        .build();
    let owner = MatchRule::builder()
        .msg_type(zbus::message::Type::Signal)
        .sender("org.freedesktop.DBus")
        .member("NameOwnerChanged")
        .arg(0, UDISKS)
        .build();
    let (Ok(signals), Ok(owner)) = (signals, owner) else {
        return log::warn("cannot follow udisks2");
    };
    let (signals, owner) = match (
        MessageStream::for_match_rule(signals, &connection, None).await,
        MessageStream::for_match_rule(owner, &connection, None).await,
    ) {
        (Ok(a), Ok(b)) => (a, b),
        (Err(err), _) | (_, Err(err)) => {
            return log::warn(&format!("cannot follow udisks2: {err}"));
        }
    };
    let mut stream = futures_lite::stream::or(signals, owner);
    while stream.next().await.is_some() {
        debounce::settle(&mut stream, debounce::QUIET, debounce::MAX_WAIT, None).await;
        let storage = storage.clone();
        match unblock(move || storage.refresh()).await {
            Ok(changes) if changes.any() => {
                if let Err(err) = announce_storage(&connection, &changes).await {
                    log::warn(&format!("emitting storage signals failed: {err}"));
                }
            }
            Ok(_) => {}
            Err(err) => log::warn(&format!("reading udisks2 failed: {err}")),
        }
    }
}

#[cfg(target_os = "linux")]
async fn announce_storage(connection: &Connection, changes: &storage::Changes) -> zbus::Result<()> {
    let iface = connection
        .object_server()
        .interface::<_, StorageIface>(OBJECT_PATH)
        .await?;
    StorageIface::emit(iface.signal_emitter(), changes).await;
    Ok(())
}

/// Chosen at runtime: sysfs on Linux, a fixed fake in `--session` development.
pub type DynThermal = Box<dyn Source>;

pub type SharedThermal = Arc<Monitor<DynThermal>>;

pub struct ThermalIface {
    monitor: SharedThermal,
}

impl ThermalIface {
    pub fn new(monitor: SharedThermal) -> Self {
        ThermalIface { monitor }
    }
}

#[interface(name = "org.ruyaos.Devices1.Thermal")]
impl ThermalIface {
    /// From the last reading: a short lock, no sysfs access, so it never holds up the executor.
    fn list_sensors(&self) -> Vec<BTreeMap<String, OwnedVariant>> {
        self.monitor
            .list()
            .into_iter()
            .map(|s| {
                let own = |v: Variant<'_>| OwnedVariant::try_from(v).ok();
                [
                    ("id", own(Variant::from(s.id.clone()))),
                    ("label", own(Variant::from(s.label))),
                    ("class", own(Variant::from(s.class.as_str()))),
                    ("value", own(Variant::from(s.value))),
                    ("level", own(Variant::from(s.level.as_str()))),
                    ("max_seen", own(Variant::from(s.max_seen))),
                ]
                .into_iter()
                .filter_map(|(k, v)| v.map(|v| (k.to_owned(), v)))
                .collect()
            })
            .collect()
    }

    #[zbus(property)]
    fn level(&self) -> String {
        self.monitor.level().as_str().to_owned()
    }

    // Not `level_changed`: that is the generated name of the property's change notification.
    #[zbus(signal, name = "LevelChanged")]
    async fn level_change(
        emitter: &SignalEmitter<'_>,
        level: String,
        sensor_id: String,
    ) -> zbus::Result<()>;

    #[zbus(signal)]
    async fn sensors_changed(emitter: &SignalEmitter<'_>) -> zbus::Result<()>;
}

/// Reads the sensors on the blocking pool, now and then (every 5 s, every 1 s while the level is
/// above normal), and sends what changed: `SensorsChanged`, then `LevelChanged` and the `Level`
/// property. Runs forever.
pub async fn watch_thermal(connection: Connection, monitor: SharedThermal) {
    loop {
        let polling = monitor.clone();
        match unblock(move || polling.poll()).await {
            Ok(update) => {
                if let Err(err) = announce_thermal(&connection, &update).await {
                    log::warn(&format!("emitting thermal signals failed: {err}"));
                }
            }
            Err(err) => log::warn(&format!("reading the sensors failed: {err}")),
        }
        async_io::Timer::after(monitor.interval()).await;
    }
}

async fn announce_thermal(connection: &Connection, update: &thermal::Update) -> zbus::Result<()> {
    if !update.sensors_changed && update.level.is_none() {
        return Ok(());
    }
    let iface = connection
        .object_server()
        .interface::<_, ThermalIface>(OBJECT_PATH)
        .await?;
    let emitter = iface.signal_emitter();
    if update.sensors_changed {
        ThermalIface::sensors_changed(emitter).await?;
    }
    if let Some(change) = &update.level {
        ThermalIface::level_change(
            emitter,
            change.level.as_str().to_owned(),
            change.sensor.clone(),
        )
        .await?;
        iface.get().await.level_changed(emitter).await?;
    }
    Ok(())
}

/// Chosen at runtime: systemd-timedated on Linux, a fake in `--session` development.
pub type DynTimedate = Box<dyn Timedate>;

pub type SharedTime = Arc<Time<DynTimedate>>;

pub struct TimeIface {
    time: SharedTime,
    /// Development (`--session`): every caller may set the zone, there is no Profiles1 to ask.
    everyone_admin: bool,
}

impl TimeIface {
    pub fn new(time: SharedTime, everyone_admin: bool) -> Self {
        TimeIface {
            time,
            everyone_admin,
        }
    }

    /// The caller rule (`time::caller_may_set`): root; the shell while the active profile is an
    /// admin, or while no profile exists (first-boot setup). Fails closed.
    async fn caller_may_set(&self, header: &Header<'_>, connection: &Connection) -> bool {
        if self.everyone_admin {
            return true;
        }
        let (caller, own) = callers(connection, header).await;
        // Profiles1 is only asked for a caller that needs it.
        let profiles = if caller.is_some() && caller == own {
            profile_state(connection).await
        } else {
            ProfileState::Unknown
        };
        time::caller_may_set(caller, own, profiles)
    }

    async fn emit(&self, emitter: &SignalEmitter<'_>, changes: &time::Changes) {
        let result = async {
            if changes.timezone {
                Self::timezone_changed(emitter).await?;
            }
            if changes.ntp {
                self.ntp_synchronised_changed(emitter).await?;
            }
            Ok::<(), zbus::Error>(())
        }
        .await;
        if let Err(err) = result {
            log::warn(&format!("emitting time signals failed: {err}"));
        }
    }
}

/// The uid of who called and the one this service runs as, as the bus knows them.
async fn callers(connection: &Connection, header: &Header<'_>) -> (Option<u32>, Option<u32>) {
    let caller = ruya_bus::sender_uid(connection, header).await;
    let own = async {
        let bus = fdo::DBusProxy::new(connection).await.ok()?;
        let name = connection.unique_name()?.inner().clone();
        bus.get_connection_unix_user(name.into()).await.ok()
    };
    (caller, own.await)
}

/// The active profile's id ("" when nobody is signed in) and every profile, as Profiles1 has them
/// (the same questions `ruya-update` asks); `None` without an answer.
async fn profiles(connection: &Connection) -> Option<(String, Vec<Profile>)> {
    let proxy = zbus::Proxy::new(
        connection,
        "org.ruyaos.Profiles1",
        "/org/ruyaos/Profiles1",
        "org.ruyaos.Profiles1",
    )
    .await
    .ok()?;
    let all = proxy
        .call::<_, _, Vec<(String, String, String, String, bool)>>("ListProfiles", &())
        .await
        .ok()?;
    if all.is_empty() {
        return Some((String::new(), Vec::new()));
    }
    let active = proxy.get_property::<String>("ActiveProfile").await.ok()?;
    let own = |(id, _, _, role, has_pin): (String, String, String, String, bool)| Profile {
        id,
        admin: role == "admin",
        has_pin,
    };
    Some((active, all.into_iter().map(own).collect()))
}

async fn profile_state(connection: &Connection) -> ProfileState {
    match profiles(connection).await {
        None => ProfileState::Unknown,
        Some((_, all)) if all.is_empty() => ProfileState::NoProfiles,
        Some((active, _)) if active.is_empty() => ProfileState::NobodyActive,
        Some((active, all)) => ProfileState::Active {
            admin: all.iter().any(|p| p.id == active && p.admin),
        },
    }
}

#[interface(name = "org.ruyaos.Devices1.Time")]
impl TimeIface {
    /// From the last read: no timedated call, so it never holds up the executor.
    fn get_timezone(&self) -> String {
        self.time.timezone()
    }

    async fn list_timezones(&self) -> Vec<String> {
        let time = self.time.clone();
        match unblock(move || time.list()).await {
            Ok(list) => list,
            Err(err) => {
                log::warn(&format!("reading the time zones failed: {err}"));
                Vec::new()
            }
        }
    }

    async fn set_timezone(
        &self,
        name: &str,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] connection: &Connection,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> String {
        let allowed = self.caller_may_set(&header, connection).await;
        let (time, name) = (self.time.clone(), name.to_owned());
        let (status, changes) = unblock(move || time.set(&name, allowed)).await;
        self.emit(&emitter, &changes).await;
        status.as_str().to_owned()
    }

    #[zbus(property)]
    fn ntp_synchronised(&self) -> bool {
        self.time.ntp_synchronised()
    }

    #[zbus(signal)]
    async fn timezone_changed(emitter: &SignalEmitter<'_>) -> zbus::Result<()>;
}

/// Follows timedated's `PropertiesChanged` (a zone set by anyone, NTP found or lost), and
/// timedated itself appearing, and after a quiet moment reads it again and announces what changed.
/// No polling. Runs forever.
#[cfg(target_os = "linux")]
pub async fn watch_time(connection: Connection, time: SharedTime) {
    use crate::timedate::TIMEDATE;

    let signals = MatchRule::builder()
        .msg_type(zbus::message::Type::Signal)
        .sender(TIMEDATE)
        .build();
    let owner = MatchRule::builder()
        .msg_type(zbus::message::Type::Signal)
        .sender("org.freedesktop.DBus")
        .member("NameOwnerChanged")
        .arg(0, TIMEDATE)
        .build();
    let (Ok(signals), Ok(owner)) = (signals, owner) else {
        return log::warn("cannot follow timedated");
    };
    let (signals, owner) = match (
        MessageStream::for_match_rule(signals, &connection, None).await,
        MessageStream::for_match_rule(owner, &connection, None).await,
    ) {
        (Ok(a), Ok(b)) => (a, b),
        (Err(err), _) | (_, Err(err)) => {
            return log::warn(&format!("cannot follow timedated: {err}"));
        }
    };
    let mut stream = futures_lite::stream::or(signals, owner);
    while stream.next().await.is_some() {
        debounce::settle(&mut stream, debounce::QUIET, debounce::MAX_WAIT, None).await;
        let refreshing = time.clone();
        match unblock(move || refreshing.refresh()).await {
            Ok(changes) => announce_time(&connection, &changes).await,
            Err(err) => log::warn(&format!("reading timedated failed: {err}")),
        }
    }
}

#[cfg(target_os = "linux")]
async fn announce_time(connection: &Connection, changes: &time::Changes) {
    let Ok(iface) = connection
        .object_server()
        .interface::<_, TimeIface>(OBJECT_PATH)
        .await
    else {
        return;
    };
    iface
        .get()
        .await
        .emit(iface.signal_emitter(), changes)
        .await;
}

pub type SharedDisplay = Arc<Display<DynDrm>>;

pub struct DisplayIface {
    display: SharedDisplay,
    backlight: Arc<Backlight>,
}

impl DisplayIface {
    pub fn new(display: SharedDisplay, backlight: Arc<Backlight>) -> Self {
        DisplayIface { display, backlight }
    }
}

/// logind's Session.SetBrightness for the caller's own session ("auto": for a user unit, the user's
/// display session). The service is not root, and logind may change a backlight for the session's owner.
async fn logind_set_brightness(
    connection: &Connection,
    change: &Change,
) -> Result<(), zbus::Error> {
    connection
        .call_method(
            Some("org.freedesktop.login1"),
            "/org/freedesktop/login1/session/auto",
            Some("org.freedesktop.login1.Session"),
            "SetBrightness",
            &("backlight", change.name.as_str(), change.level),
        )
        .await
        .map(|_| ())
}

fn dict(pairs: Vec<(&str, Variant<'static>)>) -> BTreeMap<String, OwnedVariant> {
    pairs
        .into_iter()
        .filter_map(|(k, v)| OwnedVariant::try_from(v).ok().map(|v| (k.to_owned(), v)))
        .collect()
}

/// `modes` of one output as `aa{sv}`.
fn mode_rows(modes: &[Mode], current: Option<usize>) -> Option<Variant<'static>> {
    let row_type = Signature::dict(Signature::Str, Signature::Variant);
    let mut array = Array::new(&row_type);
    for (i, m) in modes.iter().enumerate() {
        let mut row = Dict::new(&Signature::Str, &Signature::Variant);
        let fields: [(&str, Variant<'static>); 5] = [
            ("width", Variant::from(m.width)),
            ("height", Variant::from(m.height)),
            ("refresh_mhz", Variant::from(m.refresh_mhz)),
            ("preferred", Variant::from(m.preferred)),
            ("current", Variant::from(current == Some(i))),
        ];
        for (k, v) in fields {
            row.append(Variant::from(k), Variant::Variant(Box::new(v)))
                .ok()?;
        }
        array.append(Variant::Dict(row)).ok()?;
    }
    Some(Variant::Array(array))
}

fn output_row(view: &OutputView) -> BTreeMap<String, OwnedVariant> {
    let o = &view.output;
    let mut pairs = vec![
        ("id", Variant::from(o.id.clone())),
        ("name", Variant::from(o.name.clone())),
        ("width_mm", Variant::from(o.width_mm)),
        ("height_mm", Variant::from(o.height_mm)),
    ];
    if let Some(modes) = mode_rows(&o.modes, view.current) {
        pairs.push(("modes", modes));
    }
    dict(pairs)
}

#[interface(name = "org.ruyaos.Devices1.Display")]
impl DisplayIface {
    /// Reads the kernel's files now, off the executor.
    async fn list_outputs(&self) -> Vec<BTreeMap<String, OwnedVariant>> {
        let display = self.display.clone();
        match unblock(move || display.list()).await {
            Ok(views) => views.iter().map(output_row).collect(),
            Err(err) => {
                log::warn(&format!("reading the outputs failed: {err}"));
                Vec::new()
            }
        }
    }

    async fn set_mode(&self, output: &str, width: u32, height: u32, refresh_mhz: u32) -> String {
        let (display, output) = (self.display.clone(), output.to_owned());
        unblock(move || display.set_mode(&output, width, height, refresh_mhz))
            .await
            .as_str()
            .to_owned()
    }

    async fn get_pending(&self) -> BTreeMap<String, OwnedVariant> {
        let display = self.display.clone();
        match unblock(move || display.pending()).await {
            Some(p) => dict(vec![
                ("output", Variant::from(p.choice.output)),
                ("width", Variant::from(p.choice.width)),
                ("height", Variant::from(p.choice.height)),
                ("refresh_mhz", Variant::from(p.choice.refresh_mhz)),
                ("starts", Variant::from(p.starts)),
            ]),
            None => BTreeMap::new(),
        }
    }

    async fn keep(&self) -> String {
        let display = self.display.clone();
        unblock(move || display.keep()).await.as_str().to_owned()
    }

    async fn revert(&self) -> String {
        let display = self.display.clone();
        unblock(move || display.revert()).await.as_str().to_owned()
    }

    async fn take_fallback_notice(&self) -> bool {
        let display = self.display.clone();
        unblock(move || display.take_fallback()).await
    }

    async fn set_ui_scale(
        &self,
        percent: u32,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> String {
        let display = self.display.clone();
        let (status, changed) = unblock(move || display.set_ui_scale(percent)).await;
        if changed {
            if let Err(err) = self.ui_scale_changed(&emitter).await {
                log::warn(&format!("emitting UiScale failed: {err}"));
            }
        }
        status.as_str().to_owned()
    }

    /// Back to the defaults: the preferred mode (capped at 4K60) and UI size Auto.
    async fn reset(&self, #[zbus(signal_emitter)] emitter: SignalEmitter<'_>) -> String {
        let display = self.display.clone();
        let (status, ui_changed) = unblock(move || display.reset()).await;
        if ui_changed {
            if let Err(err) = self.ui_scale_changed(&emitter).await {
                log::warn(&format!("emitting UiScale failed: {err}"));
            }
        }
        status.as_str().to_owned()
    }

    #[zbus(property)]
    fn ui_scale(&self) -> u32 {
        // A small file read; the service's own state, never the kernel's.
        self.display.ui_scale()
    }

    /// The backlight's level (T-454), read from the kernel now: one `(su)` struct (state, percent),
    /// as the contract says. A bare tuple would go out as two arguments (`su`), which the shell's
    /// client cannot read (found by the 0.0.66 VM queue).
    async fn get_brightness(&self) -> ((String, u32),) {
        let backlight = self.backlight.clone();
        let got = unblock(move || backlight.get()).await;
        ((got.state().to_owned(), got.percent),)
    }

    async fn set_brightness(
        &self,
        percent: u32,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> String {
        let backlight = self.backlight.clone();
        let plan = unblock(move || backlight.plan(percent)).await;
        let change = match plan {
            Ok(change) => change,
            Err(refusal) => return refusal.as_str().to_owned(),
        };
        let done = if self.backlight.is_direct() {
            let backlight = self.backlight.clone();
            let change = change.clone();
            unblock(move || backlight.write_direct(&change))
                .await
                .map_err(|e| e.to_string())
        } else {
            logind_set_brightness(emitter.connection(), &change)
                .await
                .map_err(|e| e.to_string())
        };
        match done {
            Ok(()) => "ok".to_owned(),
            Err(err) => {
                log::warn(&format!("setting the brightness failed: {err}"));
                "failed".to_owned()
            }
        }
    }
}

pub type SharedSystem = Arc<SystemInfo>;
pub type SharedPerformance = Arc<Performance>;

pub struct SystemIface {
    system: SharedSystem,
    performance: SharedPerformance,
}

impl SystemIface {
    pub fn new(system: SharedSystem, performance: SharedPerformance) -> Self {
        SystemIface {
            system,
            performance,
        }
    }
}

/// The contract's `a{s(sd)}`: metric -> (state, value).
pub fn performance_dict(report: &crate::performance::Report) -> BTreeMap<String, (String, f64)> {
    report
        .iter()
        .map(|(name, m)| ((*name).to_owned(), (m.state.as_str().to_owned(), m.value)))
        .collect()
}

/// One value of the collector as D-Bus knows it: text `s`, numbers `t`, flags `b`, a table `aa{sv}`.
fn system_value(value: &ruya_sysinfo::Value) -> Option<Variant<'static>> {
    match value {
        ruya_sysinfo::Value::Text(t) => Some(Variant::from(t.clone())),
        ruya_sysinfo::Value::Unsigned(n) => Some(Variant::from(*n)),
        ruya_sysinfo::Value::Bool(b) => Some(Variant::from(*b)),
        ruya_sysinfo::Value::Int(n) => Some(Variant::from(
            (*n).clamp(i64::from(i32::MIN), i64::from(i32::MAX)) as i32,
        )),
        ruya_sysinfo::Value::Words(w) => Some(Variant::from(w.clone())),
        ruya_sysinfo::Value::Table(rows) => {
            let row_type = Signature::dict(Signature::Str, Signature::Variant);
            let mut array = Array::new(&row_type);
            for row in rows {
                let mut dict = Dict::new(&Signature::Str, &Signature::Variant);
                for (k, v) in row.iter() {
                    let inner = system_value(v)?;
                    dict.append(Variant::from(k.clone()), Variant::Variant(Box::new(inner)))
                        .ok()?;
                }
                array.append(Variant::Dict(dict)).ok()?;
            }
            Some(Variant::Array(array))
        }
    }
}

/// A value that cannot be converted is left out, like one that cannot be read.
pub fn system_dict(info: &ruya_sysinfo::Info) -> BTreeMap<String, OwnedVariant> {
    info.iter()
        .filter_map(|(k, v)| {
            let value = system_value(v)?;
            OwnedVariant::try_from(value).ok().map(|v| (k.clone(), v))
        })
        .collect()
}

#[interface(name = "org.ruyaos.Devices1.System")]
impl SystemIface {
    /// The live keys are read now; the rest comes from the cache. The reading happens on the
    /// blocking pool, and a cache older than 30 s is renewed in the background
    /// (`SystemInfoChanged` when it differs).
    async fn get_info(
        &self,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> BTreeMap<String, OwnedVariant> {
        let system = self.system.clone();
        let info = unblock(move || system.current(Instant::now())).await;
        if self.system.is_stale(Instant::now()) {
            zruntime::spawn(refresh_system(
                emitter.connection().clone(),
                self.system.clone(),
            ))
            .detach();
        }
        system_dict(&info)
    }

    /// Read on the blocking pool (a few small files; the fdinfo walk only as root).
    async fn get_performance(&self) -> BTreeMap<String, (String, f64)> {
        let performance = self.performance.clone();
        let report = unblock(move || performance.sample(Instant::now())).await;
        performance_dict(&report)
    }

    #[zbus(signal)]
    async fn system_info_changed(emitter: &SignalEmitter<'_>) -> zbus::Result<()>;
}

/// Reads the slow part of the system information again on the blocking pool and sends
/// `SystemInfoChanged` when it differs.
pub async fn refresh_system(connection: Connection, system: SharedSystem) {
    let reading = system.clone();
    if unblock(move || reading.refresh_if_stale(Instant::now())).await != Some(true) {
        return;
    }
    announce_system_changed(&connection).await;
}

/// Follows udisks2's SMART properties (`PropertiesChanged` of the ATA and NVMe interfaces) and
/// udisks2 itself appearing or leaving, and after a quiet moment reads the drives again and sends
/// `SystemInfoChanged` if a record differs (RUY-737). udisks2 refreshes SMART on its own schedule;
/// there is no polling here. Runs forever.
#[cfg(target_os = "linux")]
pub async fn watch_smart(
    connection: Connection,
    system: SharedSystem,
    smart: Arc<crate::smart_source::SmartCache>,
) {
    use crate::udisks::UDISKS;

    let changed = |interface: &'static str| {
        MatchRule::builder()
            .msg_type(zbus::message::Type::Signal)
            .sender(UDISKS)
            .interface("org.freedesktop.DBus.Properties")
            .member("PropertiesChanged")
            .arg(0, interface)
            .build()
    };
    let owner = MatchRule::builder()
        .msg_type(zbus::message::Type::Signal)
        .sender("org.freedesktop.DBus")
        .member("NameOwnerChanged")
        .arg(0, UDISKS)
        .build();
    let (Ok(ata), Ok(nvme), Ok(owner)) = (
        changed("org.freedesktop.UDisks2.Drive.Ata"),
        changed("org.freedesktop.UDisks2.NVMe.Controller"),
        owner,
    ) else {
        return log::warn("cannot follow the SMART state of the drives");
    };
    let (ata, nvme, owner) = match (
        MessageStream::for_match_rule(ata, &connection, None).await,
        MessageStream::for_match_rule(nvme, &connection, None).await,
        MessageStream::for_match_rule(owner, &connection, None).await,
    ) {
        (Ok(a), Ok(b), Ok(c)) => (a, b, c),
        (Err(err), _, _) | (_, Err(err), _) | (_, _, Err(err)) => {
            return log::warn(&format!(
                "cannot follow the SMART state of the drives: {err}"
            ));
        }
    };
    let mut stream = futures_lite::stream::or(futures_lite::stream::or(ata, nvme), owner);
    while stream.next().await.is_some() {
        debounce::settle(&mut stream, debounce::QUIET, debounce::MAX_WAIT, None).await;
        let (system, smart) = (system.clone(), smart.clone());
        let differs = unblock(move || {
            smart.invalidate();
            system.refresh_now(Instant::now())
        })
        .await;
        if differs {
            announce_system_changed(&connection).await;
        }
    }
}

async fn announce_system_changed(connection: &Connection) {
    match connection
        .object_server()
        .interface::<_, SystemIface>(OBJECT_PATH)
        .await
    {
        Ok(iface) => {
            if let Err(err) = SystemIface::system_info_changed(iface.signal_emitter()).await {
                log::warn(&format!("emitting SystemInfoChanged failed: {err}"));
            }
        }
        Err(err) => log::warn(&format!("emitting SystemInfoChanged failed: {err}")),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use ruya_sysinfo::{collect, FakeSource};

    /// A fake UPower that the test keeps hold of, to change what the next read finds.
    struct SharedUPower(Arc<crate::battery::FakeUPower>);

    impl UPower for SharedUPower {
        fn devices(&self) -> Result<Vec<crate::battery::RawDevice>, String> {
            self.0.devices()
        }
    }

    fn upower_pad(address: &str, percentage: f64) -> crate::battery::RawDevice {
        crate::battery::RawDevice {
            id: format!("/pad/{address}"),
            kind: crate::battery::KIND_GAMING_INPUT,
            model: "Wireless Controller".to_owned(),
            percentage,
            state: 2,
            serial: address.to_lowercase(),
            ..crate::battery::RawDevice::default()
        }
    }

    fn rig(
        pads: Vec<crate::battery::RawDevice>,
    ) -> (
        Arc<crate::battery::FakeUPower>,
        SharedBatteries,
        SharedBluetooth,
    ) {
        let fake = Arc::new(crate::battery::FakeUPower::new(pads));
        let batteries: SharedBatteries = Arc::new(Batteries::new(Box::new(SharedUPower(
            fake.clone(),
        )) as DynUPower));
        let bluetooth: SharedBluetooth = Arc::new(Bluetooth::new(Box::new(
            crate::bluetooth::FakeBluez::with_two_pads(),
        ) as DynBluez));
        bluetooth.refresh().expect("fake reads");
        (fake, batteries, bluetooth)
    }

    /// T-300: the watcher announces `BatteriesChanged` when `batteries_due` says so. A level that
    /// changed is due, a read that finds the same list is not.
    #[test]
    fn batteries_changed_is_emitted_on_a_level_change() {
        let (upower, batteries, bluetooth) = rig(vec![upower_pad("AA:00:00:00:00:04", 62.0)]);
        assert_eq!(
            batteries_due(&batteries, &bluetooth),
            Ok(true),
            "the first read lists the pad"
        );
        assert_eq!(
            batteries_due(&batteries, &bluetooth),
            Ok(false),
            "same level: no signal"
        );
        upower.set(vec![upower_pad("AA:00:00:00:00:04", 61.0)]);
        assert_eq!(
            batteries_due(&batteries, &bluetooth),
            Ok(true),
            "the level changed"
        );
    }

    #[test]
    fn list_batteries_carries_the_bluetooth_address() {
        let (_upower, batteries, bluetooth) = rig(vec![
            upower_pad("AA:00:00:00:00:04", 62.0),
            upower_pad("AA:00:00:00:00:05", 40.0),
        ]);
        batteries_due(&batteries, &bluetooth).expect("reads");
        let iface = BatteriesIface::new(batteries, bluetooth);
        let listed = iface.list_batteries();
        let addresses: Vec<String> = listed
            .iter()
            .filter_map(|b| match b.get("address").map(|v| &**v) {
                Some(Variant::Str(s)) => Some(s.as_str().to_owned()),
                _ => None,
            })
            .collect();
        assert_eq!(addresses, ["AA:00:00:00:00:04", "AA:00:00:00:00:05"]);
    }

    /// RUY-491: a battery says its controller model: guessed from UPower's model name when no
    /// Bluetooth device has the address (the first pad), else the Bluetooth device's (the second:
    /// the rig's paired DualSense, though UPower only knows a "Wireless Controller").
    #[test]
    fn list_batteries_carries_the_controller_model() {
        let mut pad = upower_pad("AA:00:00:00:00:04", 62.0);
        pad.model = "Xbox 360 Controller".to_owned();
        pad.serial = String::new();
        let (_upower, batteries, bluetooth) = rig(vec![pad, upower_pad("AA:00:00:00:00:05", 40.0)]);
        batteries_due(&batteries, &bluetooth).expect("reads");
        let iface = BatteriesIface::new(batteries, bluetooth);
        let listed = iface.list_batteries();
        let models: Vec<String> = listed
            .iter()
            .map(|b| match b.get("model").map(|v| &**v) {
                Some(Variant::Str(s)) => s.as_str().to_owned(),
                other => panic!("model: {other:?}"),
            })
            .collect();
        assert_eq!(models, ["xbox_360", "dualsense"]);
    }

    /// T-453: `ListGamepads` answers the pads of the last read, a wired pad with no battery and no
    /// Bluetooth entry included, with the four keys of the contract.
    #[test]
    fn list_gamepads_answers_every_pad_with_the_contract_keys() {
        use crate::input::{DynInputSource, FakeInput, InputDevice};
        let (_upower, batteries, bluetooth) = rig(Vec::new());
        let wired = InputDevice {
            name: "Xbox 360 Controller".to_owned(),
            keys: "7cdb000000000000 0 0 0 0".to_owned(),
            phys: "usb-0000:00:14.0-2/input0".to_owned(),
            bustype: 3,
            vendor: 0x045e,
            product: 0x028e,
            ..InputDevice::default()
        };
        let input: SharedInput =
            Arc::new(InputPresence::new(
                Box::new(FakeInput::new(vec![wired, FakeInput::keyboard()])) as DynInputSource,
            ));
        let iface = BluetoothIface::new(bluetooth, input.clone(), batteries);
        assert!(
            iface.list_gamepads().is_empty(),
            "nothing before the first read"
        );
        input.refresh();
        let listed = iface.list_gamepads();
        assert_eq!(listed.len(), 1, "the keyboard is no pad: {listed:?}");
        let text = |key: &str| match listed[0].get(key).map(|v| &**v) {
            Some(Variant::Str(s)) => s.as_str().to_owned(),
            other => panic!("{key}: {other:?}"),
        };
        assert_eq!(text("id"), "usb-0000:00:14.0-2/input0");
        assert_eq!(text("name"), "Xbox 360 Controller");
        assert_eq!(text("family"), "xbox");
        assert_eq!(text("model"), "xbox_360", "045e:028e");
        assert_eq!(text("transport"), "usb");
        assert_eq!(listed[0].len(), 5, "exactly the contract's keys");
    }

    #[test]
    fn get_performance_answers_every_metric_with_a_contract_state() {
        let performance = crate::performance::Performance::new(
            Box::new(FakeSource::from_dump(include_str!(
                "../tests/fixtures/performance-dell.dump"
            ))),
            false,
        );
        let dict = performance_dict(&performance.sample(Instant::now()));
        let names: Vec<&str> = dict.keys().map(String::as_str).collect();
        let mut want = crate::performance::METRICS.to_vec();
        want.sort_unstable();
        assert_eq!(names, want);
        for (name, (state, _)) in &dict {
            assert!(
                ["supported", "unsupported", "unavailable", "stale"].contains(&state.as_str()),
                "{name}: {state}"
            );
        }
        assert_eq!(dict["ram_total"].0, "supported");
        assert_eq!(dict["power_w"], ("unsupported".to_owned(), 0.0));
        // The signature the XML names.
        assert_eq!(
            <BTreeMap<String, (String, f64)> as zbus::Type>::SIGNATURE.to_string(),
            "a{s(sd)}"
        );
    }

    #[test]
    fn the_collector_result_has_the_contracts_types() {
        let dict = system_dict(&collect(&FakeSource::from_dump(
            ruya_sysinfo::SAMPLE_MACHINE,
        )));
        let signature = |key: &str| dict.get(key).map(|v| v.value_signature().to_string());
        assert_eq!(signature("cpu.model").as_deref(), Some("s"));
        assert_eq!(signature("cpu.threads").as_deref(), Some("t"));
        assert_eq!(signature("memory.total_bytes").as_deref(), Some("t"));
        assert_eq!(signature("console.secure_boot").as_deref(), Some("b"));
        assert_eq!(signature("storage.drives").as_deref(), Some("aa{sv}"));
    }

    #[test]
    fn the_smart_keys_of_a_drive_have_the_contracts_types() {
        use ruya_sysinfo::DriveSmart;
        let src = FakeSource::new()
            .file("/sys/block/sda/size", "2048\n")
            .file("/sys/block/sda/removable", "0\n")
            .smart(
                "sda",
                DriveSmart {
                    smart: "warning".into(),
                    reasons: vec!["bad-sectors".into()],
                    power_on_hours: Some(5),
                    wear_percent: Some(91),
                    temperature_c: Some(-2),
                },
            );
        let info = collect(&src);
        let rows = info.get_table("storage.drives").expect("drives");
        let Some(Variant::Array(array)) = system_value(&ruya_sysinfo::Value::Table(rows.to_vec()))
        else {
            panic!("a table is an array");
        };
        let Some(Variant::Dict(row)) = array.iter().next() else {
            panic!("one record");
        };
        let signature = |key: &str| {
            let Ok(Some(inner)) = row.get::<_, Variant<'_>>(&key) else {
                return "absent".to_owned();
            };
            inner.value_signature().to_string()
        };
        assert_eq!(signature("smart"), "s");
        assert_eq!(signature("smart_reasons"), "as");
        assert_eq!(signature("power_on_hours"), "t");
        assert_eq!(signature("wear_percent"), "t");
        assert_eq!(signature("temperature_c"), "i");
    }

    /// A slow card switch runs on the blocking pool: the executor stays free for every other
    /// interface (T-347).
    #[test]
    fn a_slow_card_switch_does_not_block_the_executor() {
        use crate::audio::{FakeCard, FakePipeWire};
        use futures_lite::future;
        let mut pw = FakePipeWire::with_card(FakeCard::dell());
        pw.switch_delay = Duration::from_millis(600);
        let audio: Shared = Arc::new(Mutex::new(
            Audio::new(
                Box::new(pw) as DynPipeWire,
                crate::store::Store::in_memory(),
            )
            .unwrap(),
        ));
        lock(&audio).refresh().unwrap();
        let started = Instant::now();
        let switch = with_audio(&audio, |a| a.set_output("card:tv"));
        // Another interface's call, on the same single-threaded executor.
        let other = async {
            async_io::Timer::after(Duration::from_millis(20)).await;
            started.elapsed()
        };
        let (status, other_done) = future::block_on(future::zip(switch, other));
        assert_eq!(status, crate::Status::Ok);
        assert!(started.elapsed() >= Duration::from_millis(600));
        assert!(other_done < Duration::from_millis(300), "{other_done:?}");
    }

    /// The getters answer from a copy, not behind the lock a card switch holds (T-360).
    #[test]
    fn a_getter_does_not_wait_for_a_card_switch() {
        use crate::audio::{FakeCard, FakePipeWire};
        let mut pw = FakePipeWire::with_card(FakeCard::dell());
        pw.switch_delay = Duration::from_millis(1500);
        let audio: Shared = Arc::new(Mutex::new(
            Audio::new(
                Box::new(pw) as DynPipeWire,
                crate::store::Store::in_memory(),
            )
            .unwrap(),
        ));
        lock(&audio).refresh().unwrap();
        let iface = AudioIface::new(audio.clone());
        let switching = audio.clone();
        let worker = std::thread::spawn(move || {
            futures_lite::future::block_on(with_audio(&switching, |a| a.set_output("card:tv")))
        });
        // Wait until the switch really holds the audio state.
        let deadline = Instant::now() + Duration::from_secs(10);
        while audio.try_lock().is_ok() {
            assert!(Instant::now() < deadline, "the switch never started");
            std::thread::yield_now();
        }
        let started = Instant::now();
        let volume = iface.master_volume();
        let outputs = iface.list_outputs();
        let channels = iface.channel_volumes();
        let answered = started.elapsed();
        assert!(answered < Duration::from_millis(100), "{answered:?}");
        assert_eq!(volume, 40);
        assert_eq!(outputs.len(), 4);
        assert_eq!(channels.len(), 3);
        assert_eq!(worker.join().unwrap(), crate::Status::Ok);
        // The switch is done: the copy shows it.
        assert_eq!(iface.master_volume(), 100);
    }

    /// Writing `InputMuted` with no microphone is an error on the bus, not a silent success.
    #[test]
    fn writing_input_muted_without_a_microphone_is_a_bus_error() {
        use crate::audio::FakePipeWire;
        let make = |mic: bool| {
            let mut pw = FakePipeWire::new();
            if !mic {
                pw.sources.clear();
                pw.default_source = None;
            }
            let audio: Shared = Arc::new(Mutex::new(
                Audio::new(
                    Box::new(pw) as DynPipeWire,
                    crate::store::Store::in_memory(),
                )
                .unwrap(),
            ));
            lock(&audio).refresh().unwrap();
            AudioIface::new(audio)
        };
        let without = make(false);
        let refused = futures_lite::future::block_on(without.mute_input(true));
        assert!(
            matches!(refused, Err(zbus::fdo::Error::Failed(_))),
            "{refused:?}"
        );
        assert!(!without.input_muted());
        let with = make(true);
        let block = futures_lite::future::block_on::<fdo::Result<bool>>;
        assert!(block(with.mute_input(true)).unwrap(), "a change");
        assert!(with.input_muted());
        // The mute that is already set: written, and no change to log (RUY-2101).
        assert!(!block(with.mute_input(true)).unwrap());
        assert!(block(with.mute_input(false)).unwrap());
        let sound = |muted| futures_lite::future::block_on(with.mute_sound(muted));
        assert!(!sound(false), "it was not muted");
        assert!(sound(true));
        assert!(!sound(true));
        assert!(with.muted());
    }

    #[test]
    fn a_mute_line_names_the_program_and_its_unit() {
        assert_eq!(
            caller_text(
                "ruya-shell\n",
                "0::/user.slice/user-972.slice/session-4.scope\n"
            ),
            "asked by ruya-shell (session-4.scope)"
        );
        // A program names itself: no second line from it.
        assert_eq!(caller_text("a\nb\n", "0::/\n"), "asked by a?b ()");
    }

    #[test]
    fn a_display_output_has_the_contracts_types() {
        use crate::display::Output;
        let view = OutputView {
            output: Output {
                id: "HDMI-A-1".to_owned(),
                name: "TV".to_owned(),
                width_mm: 1220,
                height_mm: 690,
                modes: vec![Mode {
                    width: 1920,
                    height: 1080,
                    refresh_mhz: 60_000,
                    preferred: true,
                }],
            },
            current: Some(0),
        };
        let row = output_row(&view);
        let signature = |key: &str| row.get(key).map(|v| v.value_signature().to_string());
        assert_eq!(signature("id").as_deref(), Some("s"));
        assert_eq!(signature("name").as_deref(), Some("s"));
        assert_eq!(signature("width_mm").as_deref(), Some("u"));
        assert_eq!(signature("height_mm").as_deref(), Some("u"));
        assert_eq!(signature("modes").as_deref(), Some("aa{sv}"));
    }

    #[test]
    fn what_cannot_be_read_is_not_in_the_dictionary() {
        let dict = system_dict(&collect(&FakeSource::new()));
        assert!(dict.is_empty());
    }

    #[test]
    fn get_volume_scan_has_the_contracts_shape() {
        use crate::drive_scan::{Scan, State, Total, VolumeScan};
        let full = VolumeScan {
            state: State::Done,
            scan: Scan {
                partial: true,
                cancelled: false,
                used_bytes: 15,
                categories: vec![
                    Total {
                        key: "games",
                        bytes: 10,
                        files: 3,
                    },
                    Total {
                        key: "backups",
                        bytes: 2,
                        files: 1,
                    },
                ],
                other_bytes: 3,
            },
        };
        let d = scan_dict(&full);
        let sig = |k: &str| d[k].value_signature().to_string();
        assert_eq!(
            d.keys().map(String::as_str).collect::<Vec<_>>(),
            [
                "categories",
                "other_bytes",
                "partial",
                "state",
                "used_bytes"
            ]
        );
        assert_eq!(sig("state"), "s");
        assert_eq!(sig("partial"), "b");
        assert_eq!(sig("used_bytes"), "x");
        assert_eq!(sig("other_bytes"), "x");
        assert_eq!(sig("categories"), "aa{sv}");
        let Variant::Array(rows) = &*d["categories"] else {
            panic!("categories is not an array");
        };
        assert_eq!(rows.len(), 2);
        let Variant::Dict(first) = &rows[0] else {
            panic!("a category is not a dictionary");
        };
        let key: &str = first.get(&"key").unwrap().unwrap();
        let bytes: i64 = first.get(&"bytes").unwrap().unwrap();
        let files: i64 = first.get(&"files").unwrap().unwrap();
        assert_eq!((key, bytes, files), ("games", 10, 3));
        // Nothing recognised, or no scan at all: the array is there and empty, numbers are 0.
        let idle = scan_dict(&VolumeScan {
            state: State::Idle,
            scan: Scan::default(),
        });
        assert_eq!(idle["categories"].value_signature().to_string(), "aa{sv}");
        let Variant::Array(rows) = &*idle["categories"] else {
            panic!("categories is not an array");
        };
        assert!(rows.is_empty());
        assert_eq!(idle["state"].downcast_ref::<&str>().unwrap(), "idle");
        assert_eq!(idle["used_bytes"].downcast_ref::<i64>().unwrap(), 0);
    }
}

/// Format from the call to its start, with a stand-in for Profiles1 (RUY-56). The rules themselves are
/// tested in `format.rs`.
#[cfg(test)]
mod format_tests {
    use super::*;
    use crate::drive_scan::FakeTree;
    use crate::format::tests::{stick, volume};
    use crate::format::Status;
    use crate::storage::FakeUdisks;
    use crate::sysusage::FakeSource;
    use futures_lite::future::block_on;
    use ruya_contract_test::pair::{served, within_a_minute};
    use ruya_contract_test::profiles1::Profiles1;

    const SHELL: (Option<u32>, Option<u32>) = (Some(972), Some(972));
    const VOLUME: &str = "/b/sdb1";

    fn iface() -> StorageIface {
        iface_of(FakeUdisks::new(vec![volume(VOLUME, "/d/sdb", "A")]))
    }

    fn iface_of(fake: FakeUdisks) -> StorageIface {
        fake.set_drives(vec![stick(Vec::new())]);
        let storage: SharedStorage = Arc::new(Storage::new(Box::new(fake) as DynUdisks));
        storage.refresh().expect("refresh");
        let usage = Box::new(FakeSource::new(1, 1, 1, 1)) as DynSource;
        let tree = Box::new(FakeTree::dev_stick("/run/media/ruya-shell/STICK")) as DynScanSource;
        let formats = Formats::new(
            storage.clone(),
            Box::new(|| Some([7; 16])),
            format::Eraser::Udisks,
        );
        StorageIface::new(
            storage,
            Arc::new(SystemUsage::new(usage, MonotonicClock::new())),
            Arc::new(Scans::new(tree, MonotonicClock::new())),
            Arc::new(formats),
        )
    }

    type Answer = Result<format::Job, (Status, u32, u32)>;

    fn ask(iface: &StorageIface, bus: &Connection, who: (&str, &str), token: &str) -> Answer {
        let asked = FormatRequest {
            token,
            label: "GAMES",
            admin_id: who.0,
            admin_pin: who.1,
        };
        block_on(iface.start_format(bus, SHELL, asked))
    }

    fn signed_in(profile: &str, pin: &str) -> (Profiles1, Connection) {
        let (profiles1, bus) = Profiles1::new(&["p1", "p2"], &[]);
        profiles1.admin("p1", pin);
        profiles1.activate(profile);
        (profiles1, bus)
    }

    /// Nobody but the active admin with its PIN gets a format started, and the PIN is in no log line.
    #[test]
    fn a_format_starts_for_the_active_admin_with_its_pin_only() {
        let iface = iface();
        let token = iface.formats.list().remove(0).token;
        let idle = || iface.formats.report() == format::Report::default();
        log::take();
        let (_p, bus) = signed_in("p1", "4711");
        for (who, status, left) in [
            (("p1", "9999"), Status::WrongPin, 4),
            (("p1", ""), Status::PinRequired, 0),
            (("p2", "4711"), Status::Forbidden, 0),
            (("", "4711"), Status::Forbidden, 0),
        ] {
            let answer = ask(&iface, &bus, who, &token);
            assert_eq!(answer.err(), Some((status, left, 0)), "{who:?}");
            assert!(idle());
        }
        let (_standard, other) = signed_in("p2", "4711");
        for id in ["p1", "p2"] {
            let answer = ask(&iface, &other, (id, "4711"), &token);
            assert_eq!(answer.err(), Some((Status::Forbidden, 0, 0)), "{id}");
        }
        let (_absent, silent) = Profiles1::absent();
        let answer = ask(&iface, &silent, ("p1", "4711"), &token);
        assert_eq!(answer.err(), Some((Status::Forbidden, 0, 0)));
        assert!(idle());

        assert!(ask(&iface, &bus, ("p1", "4711"), &token).is_ok());
        assert_eq!(iface.formats.report().state, format::State::Working);
        let lines = log::take().join("\n");
        assert!(
            !lines.contains("4711") && !lines.contains("9999"),
            "{lines}"
        );
    }

    /// A scan of another partition of the drive is stopped too, and one of another drive is not.
    #[test]
    fn an_eject_stops_the_scan_of_any_volume_of_its_drive() {
        for (id, state) in [("/b/sdb2", "cancelled"), ("/b/sdc1", "done")] {
            let storage = Storage::new(FakeUdisks::new(vec![
                volume(VOLUME, "/d/sdb", "A"),
                volume("/b/sdb2", "/d/sdb", "B"),
                volume("/b/sdc1", "/d/sdc", "C"),
            ]));
            storage.refresh().expect("refresh");
            let volumes = storage.list();
            let tree = FakeTree::dev_stick("/run/media/ruya-shell/STICK");
            let scans = Scans::new(Box::new(tree) as DynScanSource, MonotonicClock::new());
            let Ok(Begin::Run(job)) = scans.request(&volumes, id, false) else {
                panic!("expected a job");
            };
            // The walk begins after the eject: there is no thread to wait for.
            let ejected = eject_drive(&storage, &scans, VOLUME, Duration::ZERO, || ());
            assert_eq!(ejected, storage::Status::Ok);
            scans.run(&job);
            assert_eq!(scans.get(&volumes, id).state.as_str(), state, "{id}");
        }
    }

    /// A power-off can outlast the caller's deadline: the client has the drive unmounted while it runs.
    #[test]
    fn a_slow_power_off_is_preceded_by_the_unmounted_list() {
        let (release, held) = std::sync::mpsc::channel::<()>();
        let fake = FakeUdisks::new(vec![volume(VOLUME, "/d/sdb", "A")]);
        fake.after("power-off:", move |_| {
            // Bounded: a failing test must not leave the pool thread waiting.
            let _ = held.recv_timeout(Duration::from_secs(10));
        });
        within_a_minute(async {
            let (_service, client) = served(OBJECT_PATH, iface_of(fake)).await;
            let mut signals = MessageStream::from(&client);
            let (to, interface) = (None::<&str>, Some("org.ruyaos.Devices1.Storage"));
            let seen = async {
                loop {
                    let message = signals.next().await.expect("open").expect("a message");
                    if message.header().member().map(|m| m.as_str()) == Some("VolumesChanged") {
                        break;
                    }
                }
                let reply = client
                    .call_method(to, OBJECT_PATH, interface, "ListVolumes", &())
                    .await
                    .expect("ListVolumes");
                let body = reply.body();
                let volumes: Vec<HashMap<String, OwnedVariant>> =
                    body.deserialize().expect("volumes");
                let mounted = volumes
                    .iter()
                    .map(|v| bool::try_from(&v["mounted"]).expect("b"))
                    .collect::<Vec<_>>();
                assert_eq!(mounted, [false], "while the power-off runs");
                release.send(()).expect("held");
            };
            let eject = client.call_method(to, OBJECT_PATH, interface, "Eject", &VOLUME);
            let (reply, ()) = futures_lite::future::zip(eject, seen).await;
            let reply = reply.expect("Eject");
            let status: String = reply.body().deserialize().expect("status");
            assert_eq!(status, "ok");
        });
    }

    /// The drive comes before the PIN: a call that is refused anyway asks for none and costs no attempt.
    #[test]
    fn a_hopeless_format_never_gets_to_the_pin() {
        let iface = iface();
        let (_p, bus) = signed_in("p1", "4711");
        for pin in ["", "9999"] {
            let answer = ask(&iface, &bus, ("p1", pin), "0f0f");
            assert_eq!(answer.err(), Some((Status::Changed, 0, 0)), "{pin:?}");
        }
    }

    #[test]
    fn an_admin_without_a_pin_and_root_are_asked_for_none() {
        let token = |iface: &StorageIface| iface.formats.list().remove(0).token;
        let admin = iface();
        let (_p, bus) = signed_in("p1", "");
        assert!(ask(&admin, &bus, ("p1", ""), &token(&admin)).is_ok());
        let root = iface();
        let named = token(&root);
        let asked = FormatRequest {
            token: &named,
            label: "GAMES",
            admin_id: "",
            admin_pin: "",
        };
        let (_absent, silent) = Profiles1::absent();
        let answer = block_on(root.start_format(&silent, (Some(0), Some(972)), asked));
        assert!(answer.is_ok());
    }

    #[test]
    fn every_call_for_a_volume_of_the_drive_is_busy_while_it_is_formatted() {
        let iface = iface();
        let token = iface.formats.list().remove(0).token;
        let job = iface.formats.start(&token, "GAMES").expect("started");
        let files = BTreeMap::from([("RuyaOS-report.txt".to_owned(), "x".to_owned())]);
        assert_eq!(block_on(iface.save_report(VOLUME, files)).0, "busy");
        assert_eq!(block_on(iface.list_files(VOLUME, ".json")).0, "busy");
        assert_eq!(block_on(iface.read_file(VOLUME, "a.json", 9)).0, "busy");
        assert!(iface
            .scan_job(VOLUME, true)
            .is_err_and(|s| s.as_str() == "busy"));
        iface.formats.run(&job);
        assert_eq!(iface.formats.report().volume, "/b/sdb1");
        assert!(iface.scan_job("/b/sdb1", true).is_ok());
    }
}
