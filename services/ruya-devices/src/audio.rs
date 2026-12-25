//! The audio rules of spec 03 §2.3: the output list, the default and its "previous" stack, the
//! hot-plug policy, master volume and mute, the three channel levels. No I/O except through
//! the `PipeWire` trait and the channel `Store`.

use std::collections::{BTreeMap, BTreeSet};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use crate::log;
use crate::output_policy::{rank, Avail, Choice, ChoiceStore, OutKind, Output};
use crate::store::{Channels, Store};

/// Channel names of the contract, in order.
pub const CHANNELS: [&str; 3] = ["ui", "ambient", "media"];

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Kind {
    Hdmi,
    Analog,
    Usb,
    Bluetooth,
}

impl Kind {
    pub fn as_str(self) -> &'static str {
        match self {
            Kind::Hdmi => "hdmi",
            Kind::Analog => "analog",
            Kind::Usb => "usb",
            Kind::Bluetooth => "bluetooth",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Sink {
    pub id: String,
    pub name: String,
    pub kind: Kind,
}

/// A microphone (T-449). `kind` is "analog" | "usb" | "bluetooth".
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SourceKind {
    Analog,
    Usb,
    Bluetooth,
}

impl SourceKind {
    pub fn as_str(self) -> &'static str {
        match self {
            SourceKind::Analog => "analog",
            SourceKind::Usb => "usb",
            SourceKind::Bluetooth => "bluetooth",
        }
    }
}

/// A capture device (PipeWire `Audio/Source`): `id` is its `node.name`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Source {
    pub id: String,
    pub name: String,
    pub kind: SourceKind,
    /// Jack detection of its port: yes / no / unknown (a USB or Bluetooth device is "unknown"
    /// unless its card says more).
    pub available: Avail,
}

/// Status strings of the contract (stable API).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Status {
    Ok,
    UnknownOutput,
    /// No microphone with that id (`SetInput`, T-449).
    UnknownInput,
    /// The output exists but has no sink yet (its card profile is not active).
    Inactive,
    /// A change of output is waiting for an answer (`SetOutput`, `ResetOutputChoice`).
    Busy,
    /// No change is waiting (`KeepOutput`, `RevertOutput`).
    NoPending,
    Invalid,
    Failed,
}

impl Status {
    pub fn as_str(self) -> &'static str {
        match self {
            Status::Ok => "ok",
            Status::UnknownOutput => "unknown-output",
            Status::UnknownInput => "unknown-input",
            Status::Inactive => "inactive",
            Status::Busy => "busy",
            Status::NoPending => "no-pending",
            Status::Invalid => "invalid",
            Status::Failed => "failed",
        }
    }
}

/// What PipeWire says right now.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Snapshot {
    pub sinks: Vec<Sink>,
    /// Every output of the cards, also those without a sink (T-322).
    pub outputs: Vec<Output>,
    pub default: Option<String>,
    pub volume: u32,
    pub muted: bool,
    /// Some output is running, i.e. something plays (T-202, `Playing`).
    pub playing: bool,
    /// The microphones (T-449), sorted by id.
    pub sources: Vec<Source>,
    /// The node name of the default microphone, if PipeWire names one.
    pub default_source: Option<String>,
    /// Mute of the default microphone (false when there is none).
    pub input_muted: bool,
}

/// The side effects: PipeWire itself. A fake serves tests and `--session`; on Linux
/// `pipewire::WpCtl` runs `pw-dump` and `wpctl`.
pub trait PipeWire: Send {
    fn snapshot(&mut self) -> Result<Snapshot, String>;
    fn set_default(&mut self, id: &str) -> Result<(), String>;
    /// An opaque description of the card's active profile and route, to hand back to
    /// `restore_profile` (T-347).
    fn card_profile(&mut self, _card: &str) -> Result<String, String> {
        Err("card profiles are not supported".to_owned())
    }
    /// Switches the output's card to the profile and route that carry the output and returns the
    /// `node.name` of its sink once it exists. Does not change the default. On an error the card
    /// may be left on the new profile: the caller restores it.
    fn switch_to(&mut self, output: &Output) -> Result<String, String> {
        Err(format!("{}: its card profile is not active", output.id))
    }
    /// Puts the card back as `card_profile` described it, and returns once its sink is back.
    fn restore_profile(&mut self, _card: &str, _state: &str) -> Result<(), String> {
        Ok(())
    }
    /// Plays a short tone on the output's sink without changing the default.
    fn play_tone(&mut self, node: &str) -> Result<(), String>;
    /// 0-100 of the default output.
    fn set_volume(&mut self, volume: u32) -> Result<(), String>;
    fn set_muted(&mut self, muted: bool) -> Result<(), String>;
    /// Makes the microphone with this node name the default one (T-449).
    fn set_default_source(&mut self, id: &str) -> Result<(), String>;
    /// Mutes or unmutes the default microphone.
    fn set_source_muted(&mut self, muted: bool) -> Result<(), String>;
}

/// What a `refresh` changed, so the adapter knows which signals to emit.
#[derive(Debug, Default, PartialEq, Eq)]
pub struct Changes {
    pub sinks: bool,
    /// The outputs, the saved choice or the default changed (`OutputsChanged`).
    pub outputs: bool,
    /// The new default's id ("" when there is no output).
    pub default: Option<String>,
    /// Volume or mute.
    pub props: bool,
    /// The microphones or the default microphone changed (`InputsChanged`).
    pub inputs: bool,
    /// The default microphone's mute changed (`InputMuted`).
    pub input_props: bool,
    /// A change of output started or ended (`PendingOutput`).
    pub pending: bool,
    /// `OutputsRevision` rose.
    pub revision: bool,
    /// How a change of output ended (`OutputChangeEnded`).
    pub ended: Option<Ended>,
}

impl Changes {
    pub fn any(&self) -> bool {
        self.sinks
            || self.outputs
            || self.default.is_some()
            || self.props
            || self.inputs
            || self.input_props
            || self.pending
            || self.revision
            || self.ended.is_some()
    }

    /// What differs between two states: for a call, which has both.
    pub fn between(before: &View, after: &View) -> Changes {
        let default = |v: &View| v.sinks.iter().find(|s| s.1).map(|s| s.0.id.clone());
        let props = |v: &View| (v.volume, v.muted, v.playing);
        let is = default(after);
        Changes {
            sinks: before.sinks != after.sinks,
            outputs: before.outputs != after.outputs,
            default: (default(before) != is).then(|| is.unwrap_or_default()),
            props: props(before) != props(after),
            inputs: before.sources != after.sources,
            input_props: before.input_muted != after.input_muted,
            pending: before.pending != after.pending,
            revision: before.revision != after.revision,
            ended: None,
        }
    }
}

/// How long the player has to say that the sound is heard (RUY-1626).
pub const CONFIRM: Duration = Duration::from_secs(15);

/// The least a chosen output plays at: below it the test sound could not be told from silence.
pub const AUDIBLE_VOLUME: u32 = 30;

/// The waits after each try to put the sound on an output; after the last one the console leaves
/// that output until it appears anew or the player makes a choice (`Tries`). A read that failed is tried again for as long as it
/// fails, at the last of these waits.
pub const RETRY: [Duration; 8] = [
    Duration::from_millis(250),
    Duration::from_millis(500),
    Duration::from_secs(1),
    Duration::from_secs(2),
    Duration::from_secs(4),
    Duration::from_secs(8),
    Duration::from_secs(16),
    Duration::from_secs(30),
];

/// An output that held the sound this long after the last try has its tries back. What undoes our
/// own switches comes sooner, so the console and WirePlumber cannot fight over it for ever.
pub const CALM: Duration = Duration::from_secs(60);

/// How often an output that appears anew begins its tries again without a calm time in between;
/// then it must stay for [`CALM`] first. Under the number of tries, so that the output that
/// stands in for one that comes and goes never runs out of them first.
const RETURNS: usize = 4;

/// How long a change that is going back may wait for the output before, when the sound has left
/// the output on trial already: then there is nothing to ask any more.
pub const LEAVE: Duration = Duration::from_secs(30);

/// Where the time comes from (tests bring their own).
pub type Clock = Arc<dyn Fn() -> Instant + Send + Sync>;

/// A change of output nobody has confirmed yet.
#[derive(Debug, Clone, PartialEq, Eq)]
struct Trial {
    output: String,
    name: String,
    before_name: String,
    until: Instant,
    /// The player set the volume or the mute himself since the switch.
    by_hand: bool,
    /// It is going back, and this is why. It is over when the sound is where it belongs.
    leaving: Option<(Ended, Instant)>,
}

/// The output that was wanted when its card went away.
#[derive(Debug)]
struct Away {
    output: String,
    /// It had the sound although the saved output was there, or is a headset. Any other one only
    /// stood in for the saved output, which goes before it when both are back.
    before_saved: bool,
}

/// The tries to put the sound on one output. They count for that output whatever happens to
/// others, so events cannot begin them again: only its own return, a calm time or the player can,
/// and that the sound left it because it belongs elsewhere now.
#[derive(Debug, Default)]
struct Tries {
    count: usize,
    /// How often it appeared anew without a calm time in between.
    returns: usize,
    /// The last try or return.
    last: Option<Instant>,
    /// When the next one may be made; `None`: at once, or never when they are used up.
    next: Option<Instant>,
}

impl Tries {
    fn calm(&self, now: Instant) -> bool {
        self.last.is_some_and(|last| now >= last + CALM)
    }

    /// The output is there again.
    fn returned(&mut self, now: Instant) {
        if self.calm(now) {
            self.returns = 0;
        }
        self.returns += 1;
        self.count = 0;
        self.last = Some(now);
        self.next = (self.returns > RETURNS).then(|| now + CALM);
    }

    fn made(&mut self, now: Instant) {
        self.last = Some(now);
        self.next = RETRY.get(self.count).map(|wait| now + *wait);
        self.count += 1;
    }
}

/// Reads PipeWire again after a read or a write that failed.
#[derive(Debug, Default)]
struct Again {
    count: usize,
    at: Option<Instant>,
}

impl Again {
    fn later(&mut self, now: Instant) {
        self.at = Some(now + RETRY[self.count.min(RETRY.len() - 1)]);
        self.count += 1;
    }
}

/// What `PendingOutput` says.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Pending {
    pub output: String,
    pub name: String,
    pub before_name: String,
    pub until: Instant,
}

impl Pending {
    /// Whole seconds until it goes back, rounded up.
    pub fn seconds_left(&self, now: Instant) -> u32 {
        let left = self.until.saturating_duration_since(now);
        u32::try_from(left.as_millis().div_ceil(1000)).unwrap_or(u32::MAX)
    }
}

/// How a change of output ended (the words of the contract).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Ended {
    Kept,
    Reverted,
    Timeout,
    /// Something else took the sound meanwhile: a headset, or the output went away.
    Replaced,
}

impl Ended {
    pub fn as_str(self) -> &'static str {
        match self {
            Ended::Kept => "kept",
            Ended::Reverted => "reverted",
            Ended::Timeout => "timeout",
            Ended::Replaced => "replaced",
        }
    }
}

/// What the getters of the bus interface answer from (T-360): a copy of the state, refreshed
/// after every change, behind its own small lock. A card switch holds the `Audio` for seconds;
/// a read of this view never waits for it.
#[derive(Debug, Clone, Default)]
pub struct View {
    pub sinks: Vec<(Sink, bool)>,
    pub outputs: Vec<OutputRow>,
    /// Rises with every change of `sinks`, `outputs` or `sources`: a client that knows the number its lists
    /// belong to can tell that they are old, even when it missed a signal.
    pub revision: u32,
    pub pending: Option<Pending>,
    pub volume: u32,
    pub muted: bool,
    pub playing: bool,
    pub channels: BTreeMap<String, u32>,
    /// The microphones, with whether each is the default (T-449).
    pub sources: Vec<(Source, bool)>,
    pub input_muted: bool,
}

/// One entry of `ListOutputs`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OutputRow {
    pub output: Output,
    pub is_default: bool,
    pub is_saved: bool,
    /// The player said that nothing is heard there.
    pub no_sound: bool,
}

pub type SharedView = Arc<Mutex<View>>;

/// The volume an output starts at the first time the console uses it (owner, 2026-11-08).
pub const FIRST_VOLUME: u32 = 100;

/// What an output that may sit on someone's ears starts at (hearing safety, lead 2026-11-09):
/// WirePlumber's own 0.40.
pub const SAFE_NEW_VOLUME: u32 = 40;

/// Where an output used for the first time starts. Only line-level outputs (a TV or monitor over
/// HDMI/DisplayPort, the built-in or external speakers) start at [`FIRST_VOLUME`]; headphones, a
/// Bluetooth or USB audio device (it may be a headset) and anything not known start at
/// [`SAFE_NEW_VOLUME`]. `None` (no output explains the sink) is unknown, so safe.
pub fn start_volume(kind: Option<OutKind>) -> u32 {
    match kind {
        Some(OutKind::Speaker | OutKind::Hdmi) => FIRST_VOLUME,
        _ => SAFE_NEW_VOLUME,
    }
}

/// The output that plays on this sink. Speaker and headphones of one card can share a sink: only
/// the one whose route is in use has it as its node, so outputs are compared by their id.
fn output_of<'a>(outputs: &'a [Output], node: Option<&str>) -> Option<&'a Output> {
    outputs
        .iter()
        .find(|o| node.is_some() && o.node.as_deref() == node)
}

/// Listed, and not unplugged.
fn usable(outputs: &[Output], id: &str) -> bool {
    let there = |o: &Output| o.id == id && o.available != Avail::No;
    outputs.iter().any(there)
}

/// Listed, and a headset that is plugged in.
fn headset_in(outputs: &[Output], id: &str) -> bool {
    let there = |o: &Output| o.id == id && o.is_plugged_headset();
    outputs.iter().any(there)
}

/// Whether the card of the output `id` is there, with this output or another one of it.
fn card_listed(outputs: &[Output], id: &str) -> bool {
    let same = |o: &Output| id == o.id || id.rsplit_once(':').is_some_and(|c| c.0 == o.card_id());
    outputs.iter().any(same)
}

pub struct Audio<P: PipeWire> {
    view: SharedView,
    pw: P,
    store: Store,
    loaded: bool,
    sinks: Vec<Sink>,
    outputs: Vec<Output>,
    /// The outputs at the last `decide`. What appears anew is measured by them, not by `outputs`:
    /// those may come from the read after a switch, which nothing was decided on yet.
    decided: Vec<Output>,
    choice: Choice,
    choice_store: ChoiceStore,
    default: Option<String>,
    /// The id of the output the sound belongs on (RUY-1626): the player's choice, the headset
    /// that was plugged in, or the policy's pick. `reach` compares it with what is in use after
    /// every read. An output on trial goes before it; `None` while no output can be used.
    wanted: Option<String>,
    /// The output that was wanted when its sound card went away: wanted again when it is back.
    away: Option<Away>,
    /// The ids that were wanted earlier, most recent last; for when the wanted one goes away.
    previous: Vec<String>,
    trial: Option<Trial>,
    /// Per output (`None`: any that gives sound). Empty after a choice of the player.
    tries: BTreeMap<Option<String>, Tries>,
    again: Again,
    /// When the adapter will call `tick`.
    armed: Option<Instant>,
    clock: Clock,
    /// How the last trial ended, until someone announces it (`take_ended`).
    ended: Option<Ended>,
    volume: u32,
    muted: bool,
    playing: bool,
    sources: Vec<Source>,
    default_source: Option<String>,
    input_muted: bool,
    channels: Channels,
    /// The marker file of the one-time first-start volume; `None` = never apply it.
    first_start_marker: Option<PathBuf>,
    first_start_done: bool,
    /// A read has happened; the very first one only takes over the state (no signals, nobody listens yet).
    read_once: bool,
}

impl<P: PipeWire> Audio<P> {
    pub fn new(pw: P, store: Store) -> std::io::Result<Self> {
        let channels = store.load()?;
        let audio = Audio {
            view: SharedView::default(),
            pw,
            store,
            loaded: false,
            sinks: Vec::new(),
            outputs: Vec::new(),
            decided: Vec::new(),
            choice: Choice::default(),
            choice_store: ChoiceStore::in_memory(),
            default: None,
            wanted: None,
            away: None,
            previous: Vec::new(),
            trial: None,
            tries: BTreeMap::new(),
            again: Again::default(),
            armed: None,
            clock: Arc::new(Instant::now),
            ended: None,
            volume: 0,
            muted: false,
            playing: false,
            sources: Vec::new(),
            default_source: None,
            input_muted: false,
            channels,
            first_start_marker: None,
            first_start_done: true,
            read_once: false,
        };
        audio.publish();
        Ok(audio)
    }

    /// The copy the bus getters read.
    pub fn view(&self) -> SharedView {
        self.view.clone()
    }

    /// The state as the getters see it.
    pub fn current(&self) -> View {
        self.view.lock().unwrap_or_else(|e| e.into_inner()).clone()
    }

    /// How the last change of output ended, once.
    pub fn take_ended(&mut self) -> Option<Ended> {
        self.ended.take()
    }

    pub fn with_clock(mut self, clock: Clock) -> Self {
        self.clock = clock;
        self
    }

    fn now(&self) -> Instant {
        (self.clock)()
    }

    fn publish(&self) {
        let mut view = View {
            sinks: self
                .list_sinks()
                .into_iter()
                .map(|(s, d)| (s.clone(), d))
                .collect(),
            outputs: self
                .list_outputs()
                .into_iter()
                .map(|(o, d, s)| OutputRow {
                    output: o.clone(),
                    is_default: d,
                    is_saved: s,
                    no_sound: self.choice.silent.contains(&o.id),
                })
                .collect(),
            revision: 0,
            pending: self.trial.as_ref().map(|t| Pending {
                output: t.output.clone(),
                name: t.name.clone(),
                before_name: t.before_name.clone(),
                until: t.until,
            }),
            volume: self.volume,
            muted: self.muted,
            playing: self.playing,
            channels: self.channels(),
            sources: self
                .list_inputs()
                .into_iter()
                .map(|(s, d)| (s.clone(), d))
                .collect(),
            input_muted: self.input_muted,
        };
        let mut shared = self.view.lock().unwrap_or_else(|e| e.into_inner());
        let same = shared.sinks == view.sinks
            && shared.outputs == view.outputs
            && shared.sources == view.sources;
        view.revision = shared.revision.wrapping_add(u32::from(!same));
        *shared = view;
    }

    /// The first output starts at full volume, once (owner, 2026-11-08): the TV or monitor sets
    /// the loudness. `marker` is written after the volume was set and its presence stops it for
    /// good (reboot, restart, update); a volume the player sets later is never touched.
    ///
    /// `existing_install`: the state file was there before this start. Such a console may already
    /// hold a volume the player chose, so the marker is written at once and nothing is forced.
    pub fn with_first_start_marker(mut self, marker: &Path, existing_install: bool) -> Self {
        self.first_start_done = marker.exists();
        self.first_start_marker = Some(marker.to_owned());
        if existing_install && !self.first_start_done {
            self.first_start_done = true;
            self.write_marker();
        }
        self
    }

    fn write_marker(&self) {
        let Some(marker) = &self.first_start_marker else {
            return;
        };
        if let Some(dir) = marker.parent() {
            let _ = std::fs::create_dir_all(dir);
        }
        // A marker that can't be written still holds for this run (first_start_done).
        if let Err(err) = std::fs::write(marker, "the first-start volume was handled\n") {
            crate::log::warn(&format!(
                "cannot write {}: {err} (the first-start volume may be set again after a restart)",
                marker.display()
            ));
        }
    }

    /// Keeps the saved choice in `store` (loaded now; a corrupt file is an error).
    pub fn with_choice_store(mut self, store: ChoiceStore) -> std::io::Result<Self> {
        self.choice = store.load()?;
        self.choice_store = store;
        Ok(self)
    }

    /// Reads PipeWire and applies the hot-plug policy. The first call only takes over the
    /// state (the outputs present at start are no "new headset").
    pub fn refresh(&mut self) -> Result<Changes, String> {
        let before = self.current();
        // After a boot read that failed (PipeWire not up) nobody was told anything yet, and the
        // watcher's first good read must report what it finds (T-360).
        let first = !std::mem::replace(&mut self.read_once, true);
        self.look()?;
        self.publish();
        let mut changes = if first {
            Changes::default()
        } else {
            Changes::between(&before, &self.current())
        };
        changes.ended = self.take_ended();
        Ok(changes)
    }

    /// What the passing time asks for: the end of a trial, another read, another try.
    pub fn tick(&mut self) {
        let now = self.now();
        self.armed.take_if(|at| *at <= now);
        if self.due().is_none_or(|due| due > now) {
            return;
        }
        if self.trial.as_ref().is_some_and(|t| t.until <= now) {
            self.leave(Ended::Timeout);
        }
        // A failure asks for another read itself.
        let _ = self.look();
        self.publish();
    }

    /// When `tick` has something to do.
    fn due(&self) -> Option<Instant> {
        let on = |t: &Trial| self.in_use() == Some(t.output.as_str());
        let trial = self.trial.as_ref().and_then(|t| match t.leaving {
            None => Some(t.until),
            // Only what a read can end: not while the sound is still on it, nor before the read.
            Some((_, end)) => Some(end).filter(|_| !on(t) && self.again.at.is_none()),
        });
        // Only when a read then would make that try: nothing is known while reads fail.
        let tries = self.again.at.is_none() && self.misplaced(&self.outputs, self.in_use());
        let counts = |id: Option<&str>| match id {
            Some(_) => id == self.target(),
            None => self.in_use().is_none(),
        };
        let next = self.tries.iter().filter(|(id, _)| counts(id.as_deref()));
        let next = next.filter_map(|(_, t)| t.next).min().filter(|_| tries);
        [trial, next, self.again.at].into_iter().flatten().min()
    }

    /// When the caller must call `tick`, unless a call before that was asked for already.
    pub fn arm(&mut self) -> Option<Instant> {
        let due = self.due()?;
        if self.armed.is_some_and(|at| at <= due) {
            return None;
        }
        self.armed = Some(due);
        self.armed
    }

    /// Reads PipeWire, and puts the sound where it belongs when it is not there. What fails is
    /// tried again (`due`).
    fn look(&mut self) -> Result<(), String> {
        let snap = match self.pw.snapshot() {
            Ok(snap) => snap,
            Err(err) => {
                self.again.later(self.now());
                return Err(err);
            }
        };
        let mut good = self.apply(snap);
        let on_trial = |t: &Trial| {
            t.leaving.is_none() && !t.by_hand && self.in_use() == Some(t.output.as_str())
        };
        if self.trial.as_ref().is_some_and(on_trial) {
            // WirePlumber may bring the output's old mute back only now.
            good &= self.make_audible();
        }
        if good {
            self.again = Again::default();
        } else {
            self.again.later(self.now());
        }
        Ok(())
    }

    /// Remembers that the console has used this output, so a later switch to it keeps the volume
    /// WirePlumber saved for it. Only a choice that can't be saved is lost (it is retried).
    fn mark_seen(&mut self, id: &str) {
        if self.choice.seen.contains(id) {
            return;
        }
        let mut next = self.choice.clone();
        next.seen.insert(id.to_owned());
        if self.choice_store.save(&next).is_ok() {
            self.choice = next;
        }
    }

    /// Takes over what PipeWire says and puts the sound where it belongs. `false`: a switch was
    /// made and what came of it could not be read, or outputs came or went meanwhile, so where the
    /// sound belongs must be decided again.
    fn apply(&mut self, mut snap: Snapshot) -> bool {
        self.decide(&snap);
        let known = self.reach(&mut snap);

        let default = snap
            .default
            .filter(|d| snap.sinks.iter().any(|s| s.id == *d));
        let live = output_of(&snap.outputs, default.as_deref()).map(|o| (o.id.clone(), o.kind));
        // Before T-360 the first start set 100 % whatever the output was; headphones get 40 % now.
        if !self.first_start_done && default.is_some() {
            let volume = start_volume(live.as_ref().map(|l| l.1));
            if self.pw.set_volume(volume).is_ok() {
                snap.volume = volume;
                self.first_start_done = true;
                self.write_marker();
            }
        }
        if let Some((id, _)) = live {
            self.mark_seen(&id);
        }

        let default_source = snap
            .default_source
            .filter(|d| snap.sources.iter().any(|s| s.id == *d));
        let input_muted = default_source.is_some() && snap.input_muted;
        for (what, was, is) in [
            ("sound", self.muted, snap.muted),
            ("microphone", self.input_muted, input_muted),
        ] {
            if was != is {
                log::mute(what, is, "read from PipeWire, no mute call to Devices1");
            }
        }
        self.sources = snap.sources;
        self.default_source = default_source;
        self.input_muted = input_muted;
        self.sinks = snap.sinks;
        self.outputs = snap.outputs;
        self.default = default;
        self.volume = snap.volume.min(100);
        self.muted = snap.muted;
        self.playing = snap.playing;
        self.end_trial();
        let there = |o: &Output| (o.id.clone(), o.available);
        let decided = self.decided.iter().map(there);
        known && decided.eq(self.outputs.iter().map(there))
    }

    /// The id of the output the sound is on.
    fn in_use(&self) -> Option<&str> {
        output_of(&self.outputs, self.default.as_deref()).map(|o| o.id.as_str())
    }

    /// The id of the output the sound should be on now.
    fn target(&self) -> Option<&str> {
        match &self.trial {
            Some(t) if t.leaving.is_none() => Some(t.output.as_str()),
            _ => self.wanted.as_deref(),
        }
    }

    /// Where the sound belongs, now that PipeWire looks like this.
    fn decide(&mut self, snap: &Snapshot) {
        let outputs = &snap.outputs;
        // An empty list (PipeWire or WirePlumber not settled yet at boot) waits, so what is
        // plugged in when the first outputs appear is no "new headset".
        let first = !self.loaded && !outputs.is_empty();
        self.loaded |= first;
        let last = std::mem::replace(&mut self.decided, outputs.clone());

        let now = self.now();
        // The output in use until now: it held the sound, whatever this read brings.
        let held = self.in_use().map(str::to_owned);
        if held.is_some() && self.tries.get(&held).is_some_and(|t| t.calm(now)) {
            self.tries.remove(&held);
        }
        for (id, tries) in &mut self.tries {
            let anew = |id: &String| usable(outputs, id) && !usable(&last, id);
            if id.as_ref().is_some_and(anew) {
                tries.returned(now);
            }
        }

        let headset = outputs
            .iter()
            .rev()
            .filter(|_| !first)
            .find(|o| o.is_plugged_headset() && !headset_in(&last, &o.id))
            .map(|o| o.id.clone());
        // Usable now and not before: a TV switched on late.
        let saved = self.choice.saved.clone().filter(|s| usable(outputs, s));
        let saved_came = saved.clone().filter(|s| !first && !usable(&last, s));
        // The card that went is back: the sound goes where it was, whatever else came with it. A TV
        // may announce itself a moment after its card.
        let returned = self.away.take_if(|a| usable(outputs, &a.output));
        let returned = returned.filter(|a| a.before_saved || saved_came.is_none());
        let returned = returned.map(|a| a.output);

        if let Some(id) = returned.or(saved_came).or(headset) {
            if self.target() != Some(id.as_str()) {
                self.leave(Ended::Replaced);
            }
            self.want(id);
        } else if self.wanted.as_deref().is_none_or(|w| !usable(outputs, w)) {
            let gone = self.wanted.take();
            if let Some(gone) = gone.filter(|w| !card_listed(outputs, w)) {
                let saved = self.choice.saved.as_deref();
                let before_saved =
                    saved.is_some_and(|s| usable(&last, s)) || headset_in(&last, &gone);
                self.away.get_or_insert(Away {
                    output: gone,
                    before_saved,
                });
            }
            self.wanted = self.stand_in(outputs);
        } else if let Some(theirs) = self.moved_by_hand(snap, saved.as_deref()) {
            self.want(theirs);
        }
        let lost = |t: &Trial| !usable(outputs, &t.output);
        if self.trial.as_ref().is_some_and(lost) {
            self.leave(Ended::Replaced);
        }
        // Nothing undid the last switch to it: the sound only belongs elsewhere now.
        if self.target() != held.as_deref() {
            if let Some(tries) = self.tries.get_mut(&held).filter(|_| held.is_some()) {
                tries.count = 0;
            }
        }
    }

    /// Someone made another output the default while nothing else changed (`wpctl set-default`),
    /// and the player has not said otherwise: that is where the sound belongs then. A sound card
    /// that was reset and comes back on an output of WirePlumber's choice is no such thing.
    fn moved_by_hand(&self, snap: &Snapshot, saved: Option<&str>) -> Option<String> {
        let now = output_of(&snap.outputs, snap.default.as_deref())?;
        let heard = now.available != Avail::No && !self.choice.rejected.contains(&now.id);
        let settled = self.in_use().is_some() && self.in_use() == self.wanted.as_deref();
        let same = self.outputs == snap.outputs && self.sinks == snap.sinks;
        let free = saved.is_none() && self.trial.is_none();
        let theirs = settled && same && free && self.in_use() != Some(now.id.as_str());
        (theirs && heard).then(|| now.id.clone())
    }

    /// The output to use when the wanted one cannot be: the player's choice, else the one
    /// before, else where the policy says.
    fn stand_in(&self, outputs: &[Output]) -> Option<String> {
        let saved = self.choice.saved.iter();
        let before = self.previous.iter().rev();
        let before = before.filter(|p| !self.choice.rejected.contains(*p));
        let known = saved.chain(before).find(|id| usable(outputs, id)).cloned();
        known.or_else(|| {
            let ranked = rank(outputs, None, &self.choice.rejected);
            let best = ranked.first().filter(|o| o.available != Avail::No);
            best.map(|o| o.id.clone())
        })
    }

    /// The sound belongs on `id` now; the output before is remembered as "previous".
    fn want(&mut self, id: String) {
        self.away = None;
        if let Some(old) = self.wanted.take() {
            self.previous.retain(|p| *p != old);
            self.previous.push(old);
        }
        self.previous.retain(|p| *p != id);
        self.wanted = Some(id);
    }

    /// Whether there is anything to try with these outputs: the sound, on `live`, is not where it
    /// belongs.
    fn misplaced(&self, outputs: &[Output], live: Option<&str>) -> bool {
        let there = live.is_some() && live == self.target();
        !there && !outputs.is_empty()
    }

    /// Puts the sound on the wanted output when it is on another one, and reads again what came
    /// of it. A try that fails is made again after a while (`RETRY`), as is one that something
    /// else undoes; then the console leaves that output (`may_try`). `false`: nothing could be read.
    fn reach(&mut self, snap: &mut Snapshot) -> bool {
        let target = self.target().map(str::to_owned);
        let live = output_of(&snap.outputs, snap.default.as_deref()).map(|o| o.id.clone());
        if !self.misplaced(&snap.outputs, live.as_deref()) {
            return true;
        }
        let find = |id: &str| snap.outputs.iter().find(|o| o.id == id);
        let wanted = target.as_deref().and_then(find);
        let wanted = wanted.filter(|_| self.may_try(&target, live.is_some()));
        let done = wanted.is_some_and(|o| self.activate_output(o).is_ok());
        // Better another output than none, also while the wanted one waits for its next try.
        let any = !done && live.is_none() && self.may_try(&None, false);
        if any {
            let saved = self.choice.saved.as_deref();
            for o in rank(&snap.outputs, saved, &self.choice.rejected) {
                if target.as_deref() != Some(o.id.as_str()) && self.activate_output(o).is_ok() {
                    break;
                }
            }
        }
        let after = self.now();
        if any {
            self.tries.entry(None).or_default().made(after);
        }
        if wanted.is_some() {
            self.tries.entry(target).or_default().made(after);
        } else if !any {
            return true;
        }
        // The switch changed the sinks, the volume and the mute: what is shown is what is now.
        match self.pw.snapshot() {
            Ok(now) => {
                *snap = now;
                true
            }
            Err(_) => false,
        }
    }

    /// Whether the sound may be moved to `target` now. One that used up its tries is left alone,
    /// because each of them can interrupt what plays (`live`).
    fn may_try(&mut self, target: &Option<String>, live: bool) -> bool {
        let now = self.now();
        let tries = self.tries.entry(target.clone()).or_default();
        if tries.calm(now) && !live {
            *tries = Tries::default();
        }
        if tries.count < RETRY.len() {
            return tries.next.is_none_or(|next| now >= next);
        }
        if tries.next.take().is_some() {
            log::warn(&format!(
                "the sound cannot be put on {}: tried {} times, waiting until it appears anew or is chosen",
                target.as_deref().unwrap_or("any output"),
                RETRY.len()
            ));
        }
        false
    }

    /// The change on trial goes back to the wanted output. The first reason counts.
    fn leave(&mut self, how: Ended) {
        let end = self.now() + LEAVE;
        if let Some(trial) = &mut self.trial {
            trial.leaving.get_or_insert((how, end));
        }
    }

    /// A trial is over when the sound is where it belongs again, and not before: the player is
    /// told what is true. Without that output it ends once the sound has left the one on trial.
    fn end_trial(&mut self) {
        let Some(trial) = &self.trial else { return };
        let Some((how, end)) = trial.leaving else {
            return;
        };
        let live = self.in_use();
        let back = live.is_some() && live == self.wanted.as_deref();
        let lost = self.now() >= end && live != Some(trial.output.as_str());
        if back || lost {
            self.ended = Some(if back { how } else { Ended::Replaced });
            self.trial = None;
        }
    }

    /// Makes the output the default and returns its sink. An output on another profile of its
    /// card first gets its profile and route switched; a card is never left on a profile
    /// without a sink: when the switch or the default fails, the old profile comes back.
    fn activate_output(&mut self, o: &Output) -> Result<String, String> {
        if let Some(node) = &o.node {
            self.pw.set_default(node)?;
            return Ok(node.clone());
        }
        let old = self.pw.card_profile(&o.card).ok();
        let result = self
            .pw
            .switch_to(o)
            .and_then(|node| self.pw.set_default(&node).map(|()| node));
        if result.is_err() {
            if let Some(old) = old {
                let _ = self.pw.restore_profile(&o.card, &old);
            }
        } else if !self.choice.seen.contains(&o.id) {
            // An output used for the first time: WirePlumber gives it 0.40, the console its own
            // first volume. A failed write leaves it unseen, so the next switch tries again.
            let volume = start_volume(Some(o.kind));
            if self.pw.set_volume(volume).is_ok() {
                self.mark_seen(&o.id);
            }
        }
        result
    }

    /// Every output, with whether it is the default and whether it is the saved choice.
    pub fn list_outputs(&self) -> Vec<(&Output, bool, bool)> {
        self.outputs
            .iter()
            .map(|o| {
                (
                    o,
                    self.in_use() == Some(o.id.as_str()),
                    self.choice.saved.as_deref() == Some(o.id.as_str()),
                )
            })
            .collect()
    }

    /// Moves the sound to an output on trial (RUY-1626): it is the default at once, can be heard
    /// (not muted, not under [`AUDIBLE_VOLUME`]) and plays the test tone; `keep_output` within
    /// [`CONFIRM`] makes it the choice, anything else goes back. The output in use already is
    /// only remembered.
    pub fn set_output(&mut self, id: &str) -> Status {
        let status = self.try_output(id);
        self.publish();
        status
    }

    fn try_output(&mut self, id: &str) -> Status {
        if self.trial.is_some() {
            return Status::Busy;
        }
        let Some(out) = self.outputs.iter().find(|o| o.id == id).cloned() else {
            return Status::UnknownOutput;
        };
        if self.in_use() == Some(id) {
            let status = self.remember(id);
            if status == Status::Ok {
                self.tries.clear();
                self.want(id.to_owned());
            }
            return status;
        }
        if out.available == Avail::No {
            return Status::Inactive;
        }
        let before = self
            .in_use()
            .and_then(|b| self.outputs.iter().find(|o| o.id == b));
        let before_name = before.map(|o| o.name.clone()).unwrap_or_default();
        let node = match self.activate_output(&out) {
            Ok(node) => node,
            Err(_) if out.node.is_none() => return Status::Inactive,
            Err(_) => return Status::Failed,
        };
        // The player's own change: whatever was given up before is tried again, the way back too.
        self.tries.clear();
        self.trial = Some(Trial {
            output: out.id,
            name: out.name,
            before_name,
            until: self.now() + CONFIRM,
            by_hand: false,
            leaving: None,
        });
        let _ = self.look();
        if self.trial.as_ref().is_none_or(|t| t.leaving.is_some()) {
            return Status::Ok; // a headset was plugged in this very moment
        }
        if let Err(err) = self.pw.play_tone(&node) {
            log::warn(&format!("the test sound could not be played: {err}"));
        }
        Status::Ok
    }

    /// An old mute or a volume near zero that WirePlumber kept for the output would make the
    /// chosen output silent.
    /// `false` when that failed.
    fn make_audible(&mut self) -> bool {
        if self.muted && self.pw.set_muted(false).is_ok() {
            self.muted = false;
            log::mute("sound", false, "a chosen output is not left muted");
        }
        if self.volume < AUDIBLE_VOLUME && self.pw.set_volume(AUDIBLE_VOLUME).is_ok() {
            self.volume = AUDIBLE_VOLUME;
        }
        !self.muted && self.volume >= AUDIBLE_VOLUME
    }

    /// Makes `id` the player's choice, and a valid-ELD HDMI output the policy would have picked
    /// instead a rejected one.
    fn remember(&mut self, id: &str) -> Status {
        let mut next = self.choice.clone();
        let auto = rank(&self.outputs, None, &self.choice.rejected)
            .first()
            .filter(|o| o.has_eld() && o.id != id)
            .map(|o| o.id.clone());
        next.rejected.remove(id);
        next.silent.remove(id);
        next.rejected.extend(auto);
        next.saved = Some(id.to_owned());
        if self.choice_store.save(&next).is_err() {
            return Status::Failed;
        }
        self.choice = next;
        Status::Ok
    }

    /// The player hears the sound: the output on trial is the choice, and it can be heard. When
    /// it is not in use, stays muted or cannot be saved the trial goes on, so it still goes back.
    pub fn keep_output(&mut self) -> Status {
        let status = self.try_keep();
        self.publish();
        status
    }

    fn try_keep(&mut self) -> Status {
        let live = self.in_use().map(str::to_owned);
        let Some(trial) = &mut self.trial else {
            return Status::NoPending;
        };
        // An answer that comes while the way back is refused still counts.
        let leaving = trial
            .leaving
            .take_if(|_| live.as_ref() == Some(&trial.output));
        let id = trial.output.clone();
        let read = self.look();
        if self.trial.is_none() {
            return Status::NoPending;
        }
        let kept = read.is_ok()
            && self.in_use() == Some(id.as_str())
            && self.make_audible()
            && self.remember(&id) == Status::Ok;
        if kept {
            self.trial = None;
            self.want(id);
            self.ended = Some(Ended::Kept);
            return Status::Ok;
        }
        if let (Some(trial), Some(leaving)) = (&mut self.trial, leaving) {
            trial.leaving.get_or_insert(leaving);
        }
        Status::Failed
    }

    /// Back to the output before. `no_sound`: the player says nothing was heard, which an HDMI
    /// output keeps as its mark (a monitor without speakers announces itself like a TV).
    /// "failed": it could not go back yet, and the console goes on trying.
    pub fn revert_output(&mut self, no_sound: bool) -> Status {
        let Some(id) = self.trial.as_ref().map(|t| t.output.clone()) else {
            return Status::NoPending;
        };
        let hdmi = |o: &Output| o.id == id && o.kind == OutKind::Hdmi;
        if no_sound && self.outputs.iter().any(hdmi) {
            self.mark_silent(&id);
        }
        self.leave(Ended::Reverted);
        self.tries.clear();
        let _ = self.look();
        self.publish();
        match self.trial {
            None => Status::Ok,
            Some(_) => Status::Failed,
        }
    }

    /// The output is never picked by itself again until the player keeps it: not as the saved
    /// choice, nor as the one before.
    fn mark_silent(&mut self, id: &str) {
        self.choice.silent.insert(id.to_owned());
        self.choice.rejected.insert(id.to_owned());
        if self.choice.saved.as_deref() == Some(id) {
            self.choice.saved = None;
        }
        if let Err(err) = self.choice_store.save(&self.choice) {
            log::warn(&format!(
                "the output without sound is forgotten at the next start: {err}"
            ));
        }
    }

    /// A short tone on the output, without touching the default.
    pub fn test_output(&mut self, id: &str) -> Status {
        let Some(out) = self.outputs.iter().find(|o| o.id == id).cloned() else {
            return Status::UnknownOutput;
        };
        if let Some(node) = &out.node {
            return match self.pw.play_tone(node) {
                Ok(()) => Status::Ok,
                Err(_) => Status::Failed,
            };
        }
        // Another profile of the card: borrow it for the tone and give it back, so the default
        // output and what the player hears do not change.
        let Ok(old) = self.pw.card_profile(&out.card) else {
            return Status::Inactive;
        };
        let played = self
            .pw
            .switch_to(&out)
            .and_then(|node| self.pw.play_tone(&node));
        // restore_profile returns once the old sink is back, so the default can be set again:
        // it may have vanished with the profile and WirePlumber picked another one.
        let restored = self.pw.restore_profile(&out.card, &old);
        if let Some(default) = self.default.clone() {
            let _ = self.pw.set_default(&default);
        }
        match (played, restored) {
            (Ok(()), Ok(())) => Status::Ok,
            _ => Status::Failed,
        }
    }

    /// Forgets the saved choice and the rejected outputs and applies the policy table now.
    pub fn reset_choice(&mut self) -> Status {
        if self.trial.is_some() {
            return Status::Busy;
        }
        let status = self.forget_choice();
        self.publish();
        status
    }

    fn forget_choice(&mut self) -> Status {
        let reset = Choice {
            seen: self.choice.seen.clone(),
            ..Choice::default()
        };
        if self.choice_store.save(&reset).is_err() {
            return Status::Failed;
        }
        self.choice = reset;
        self.tries.clear();
        let best = rank(&self.outputs, None, &self.choice.rejected);
        if let Some(best) = best.first().map(|o| o.id.clone()) {
            self.want(best);
        }
        let _ = self.look();
        Status::Ok
    }

    /// The outputs in a stable order, with whether each is the default.
    pub fn list_sinks(&self) -> Vec<(&Sink, bool)> {
        self.sinks
            .iter()
            .map(|s| (s, self.default.as_deref() == Some(s.id.as_str())))
            .collect()
    }

    pub fn default_sink(&self) -> Option<&str> {
        self.default.as_deref()
    }

    pub fn volume(&self) -> u32 {
        self.volume
    }

    pub fn muted(&self) -> bool {
        self.muted
    }

    /// Something is playing on an output (an output stream is "running" and not corked).
    pub fn playing(&self) -> bool {
        self.playing
    }

    pub fn set_volume(&mut self, volume: u32) -> Status {
        let volume = volume.min(100);
        match self.pw.set_volume(volume) {
            Ok(()) => {
                self.volume = volume;
                self.set_by_hand();
                self.publish();
                Status::Ok
            }
            Err(_) => Status::Failed,
        }
    }

    pub fn set_muted(&mut self, muted: bool) -> Status {
        match self.pw.set_muted(muted) {
            Ok(()) => {
                self.muted = muted;
                self.set_by_hand();
                self.publish();
                Status::Ok
            }
            Err(_) => Status::Failed,
        }
    }

    /// What the player sets during a trial is not corrected.
    fn set_by_hand(&mut self) {
        if let Some(trial) = &mut self.trial {
            trial.by_hand = true;
        }
    }

    /// The microphones in a stable order, with whether each is the default (T-449). Empty on a
    /// console without one.
    pub fn list_inputs(&self) -> Vec<(&Source, bool)> {
        self.sources
            .iter()
            .map(|s| (s, self.default_source.as_deref() == Some(s.id.as_str())))
            .collect()
    }

    /// Makes a listed microphone the default. An id that is not in the list is refused before
    /// anything reaches PipeWire.
    pub fn set_input(&mut self, id: &str) -> Status {
        if !self.sources.iter().any(|s| s.id == id) {
            return Status::UnknownInput;
        }
        if self.default_source.as_deref() == Some(id) {
            return Status::Ok;
        }
        if self.pw.set_default_source(id).is_err() {
            return Status::Failed;
        }
        self.default_source = Some(id.to_owned());
        // The mute belongs to the microphone: read the new default's.
        if let Ok(snap) = self.pw.snapshot() {
            self.input_muted = snap.input_muted;
        }
        self.publish();
        Status::Ok
    }

    pub fn default_source(&self) -> Option<&str> {
        self.default_source.as_deref()
    }

    pub fn input_muted(&self) -> bool {
        self.input_muted
    }

    /// Mutes or unmutes the default microphone; with none, `Failed` and nothing is written.
    pub fn set_input_muted(&mut self, muted: bool) -> Status {
        if self.default_source.is_none() {
            return Status::Failed;
        }
        match self.pw.set_source_muted(muted) {
            Ok(()) => {
                self.input_muted = muted;
                self.publish();
                Status::Ok
            }
            Err(_) => Status::Failed,
        }
    }

    /// All three channels, always present.
    pub fn channels(&self) -> BTreeMap<String, u32> {
        BTreeMap::from([
            ("ui".to_owned(), self.channels.ui),
            ("ambient".to_owned(), self.channels.ambient),
            ("media".to_owned(), self.channels.media),
        ])
    }

    pub fn set_channel(&mut self, channel: &str, value: u32) -> Status {
        let value = value.min(100);
        let mut next = self.channels;
        match channel {
            "ui" => next.ui = value,
            "ambient" => next.ambient = value,
            "media" => next.media = value,
            _ => return Status::Invalid,
        }
        if self.store.save(&next).is_err() {
            return Status::Failed;
        }
        self.channels = next;
        self.publish();
        Status::Ok
    }
}

/// Does this console hold anything a player produced? `audio.toml` (only the channel
/// sliders write it), `outputs.toml` (the saved output) or WirePlumber's saved volumes
/// (`default-routes`, `stream-properties`) in its state directory, a sibling of ours
/// (T-360). Any of them means a volume may have been chosen: nothing is forced.
pub fn existing_install(audio_toml: &Path) -> bool {
    let dir = audio_toml.parent();
    let wireplumber = dir.and_then(Path::parent).map(|p| p.join("wireplumber"));
    let sibling = |name: &str| dir.is_some_and(|d| d.join(name).exists());
    audio_toml.exists()
        || sibling("outputs.toml")
        || wireplumber.is_some_and(|w| {
            ["default-routes", "stream-properties"]
                .iter()
                .any(|f| w.join(f).exists())
        })
}

/// A profile of a fake sound card: the ports it can carry and whether it has a sink at all.
#[derive(Clone)]
pub struct FakeProfile {
    pub name: String,
    pub ports: Vec<(String, OutKind, Avail)>,
    pub sink: bool,
}

/// A fake sound card (T-347): one active profile and route, like PipeWire shows it, and the
/// volume WirePlumber keeps per route.
#[derive(Clone)]
pub struct FakeCard {
    pub name: String,
    pub profiles: Vec<FakeProfile>,
    pub active: String,
    pub route: String,
    /// The volume each route had when it was left (WirePlumber's route persistence).
    pub volumes: BTreeMap<String, u32>,
    /// The routes that were muted when they were left.
    pub muted: BTreeSet<String>,
    /// What a route never seen before starts at (WirePlumber's own default, 40).
    pub fresh_volume: u32,
}

impl FakeCard {
    /// The Dell: `analog` (speaker, empty headphone jack), `hdmi` (a monitor, no ELD yet) and
    /// `off` (no sink). Starts on `analog` and the speaker.
    pub fn dell() -> FakeCard {
        let profile = |name: &str, sink: bool, ports: Vec<(&str, OutKind, Avail)>| FakeProfile {
            name: name.to_owned(),
            sink,
            ports: ports
                .into_iter()
                .map(|(p, k, a)| (p.to_owned(), k, a))
                .collect(),
        };
        FakeCard {
            name: "card".to_owned(),
            profiles: vec![
                profile(
                    "analog",
                    true,
                    vec![
                        ("spk", OutKind::Speaker, Avail::Unknown),
                        ("hp", OutKind::Headphones, Avail::No),
                    ],
                ),
                profile("hdmi", true, vec![("tv", OutKind::Hdmi, Avail::Unknown)]),
                profile(
                    "dead",
                    false,
                    vec![("ghost", OutKind::Hdmi, Avail::Unknown)],
                ),
                profile("off", false, vec![]),
            ],
            active: "analog".to_owned(),
            route: "spk".to_owned(),
            volumes: BTreeMap::new(),
            muted: BTreeSet::new(),
            fresh_volume: 40,
        }
    }

    fn active_profile(&self) -> Option<&FakeProfile> {
        self.profiles.iter().find(|p| p.name == self.active)
    }

    fn node(&self) -> String {
        format!("{}.{}", self.name, self.active)
    }
}

/// An in-memory PipeWire for tests and `--session` development: an HDMI and an analog output.
#[derive(Clone)]
pub struct FakePipeWire {
    pub sinks: Vec<Sink>,
    /// The card's outputs; `None` derives one per sink (an HDMI sink has a valid ELD).
    pub outputs: Option<Vec<Output>>,
    /// The nodes a tone was played on.
    pub tones: Vec<String>,
    pub default: Option<String>,
    pub volume: u32,
    pub muted: bool,
    pub playing: bool,
    /// The microphones, the default one and its mute (T-449).
    pub sources: Vec<Source>,
    pub default_source: Option<String>,
    pub input_muted: bool,
    /// The mute of the microphones that are not the default (the default's is `input_muted`).
    pub source_mutes: BTreeMap<String, bool>,
    /// How often a microphone write reached the fake (a refused id must write nothing).
    pub source_writes: u32,
    /// Make every write fail (to test the "failed" status).
    pub broken: bool,
    /// How many of the next moves to an output are refused (a card whose access is not back yet).
    pub refuse: u32,
    /// How often the sound was asked to move to an output.
    pub moves: u32,
    /// How often it was read (a `pw-dump` each time on a console).
    pub reads: u32,
    /// Make every read fail (PipeWire not up yet at boot).
    pub read_fails: bool,
    /// A sound card with profiles; when set it decides `sinks` and `outputs` (T-347).
    pub card: Option<FakeCard>,
    /// How often a volume was written (the service must not write a volume it need not).
    pub volume_writes: u32,
    /// How long a profile switch takes (a real card needs seconds).
    pub switch_delay: std::time::Duration,
    /// The sinks and outputs there are once the next move is made: cards that come or go during it.
    pub meanwhile: Option<(Vec<Sink>, Vec<Output>)>,
}

impl FakePipeWire {
    pub fn new() -> Self {
        let sink = |id: &str, name: &str, kind| Sink {
            id: id.to_owned(),
            name: name.to_owned(),
            kind,
        };
        FakePipeWire {
            sinks: vec![
                sink("hdmi-0", "TV (HDMI)", Kind::Hdmi),
                sink("analog-0", "Analog output", Kind::Analog),
            ],
            outputs: None,
            tones: Vec::new(),
            default: Some("hdmi-0".to_owned()),
            volume: 50,
            muted: false,
            playing: false,
            sources: vec![Source {
                id: "mic-0".to_owned(),
                name: "Built-in microphone".to_owned(),
                kind: SourceKind::Analog,
                available: Avail::Unknown,
            }],
            default_source: Some("mic-0".to_owned()),
            input_muted: false,
            source_mutes: BTreeMap::new(),
            source_writes: 0,
            broken: false,
            refuse: 0,
            moves: 0,
            reads: 0,
            read_fails: false,
            card: None,
            volume_writes: 0,
            switch_delay: std::time::Duration::ZERO,
            meanwhile: None,
        }
    }

    /// A fake with one sound card; the default is its active sink, at the volume it starts at.
    pub fn with_card(card: FakeCard) -> Self {
        let mut pw = FakePipeWire::new();
        pw.volume = card.fresh_volume;
        pw.card = Some(card);
        pw.sync_card();
        pw.default = pw.sinks.first().map(|s| s.id.clone());
        pw
    }

    /// Rebuilds the sinks and outputs from the card: only the active profile has a sink, and
    /// only the route in use is tied to it.
    fn sync_card(&mut self) {
        let Some(card) = &self.card else { return };
        self.sinks.clear();
        if card.active_profile().is_some_and(|p| p.sink) {
            let kind = match card
                .profiles
                .iter()
                .flat_map(|p| &p.ports)
                .find(|p| p.0 == card.route)
            {
                Some((_, OutKind::Hdmi, _)) => Kind::Hdmi,
                _ => Kind::Analog,
            };
            self.sinks.push(Sink {
                id: card.node(),
                name: card.node(),
                kind,
            });
        }
        let mut outputs = Vec::new();
        for profile in &card.profiles {
            for (port, kind, available) in &profile.ports {
                let live = profile.name == card.active && profile.sink && *port == card.route;
                outputs.push(Output {
                    id: format!("{}:{port}", card.name),
                    name: port.clone(),
                    kind: *kind,
                    card: card.name.clone(),
                    port: port.clone(),
                    available: *available,
                    node: live.then(|| card.node()),
                });
            }
        }
        self.outputs = Some(outputs);
    }

    fn refused(&mut self) -> bool {
        self.moves += 1;
        let refused = self.broken || self.refuse > 0;
        self.refuse = self.refuse.saturating_sub(1);
        refused
    }

    /// Moves the card to the profile and route, keeping each route's volume as WirePlumber does.
    fn move_card(&mut self, profile: &str, route: &str) {
        let Some(card) = &mut self.card else { return };
        if card.active_profile().is_some_and(|p| p.sink) {
            card.volumes.insert(card.route.clone(), self.volume);
            card.muted.remove(&card.route);
            if self.muted {
                card.muted.insert(card.route.clone());
            }
        }
        card.active = profile.to_owned();
        card.route = route.to_owned();
        self.volume = card
            .volumes
            .get(route)
            .copied()
            .unwrap_or(card.fresh_volume);
        self.muted = card.muted.contains(route);
        self.sync_card();
    }
}

impl Default for FakePipeWire {
    fn default() -> Self {
        Self::new()
    }
}

impl PipeWire for FakePipeWire {
    fn snapshot(&mut self) -> Result<Snapshot, String> {
        self.reads += 1;
        if self.read_fails {
            return Err("PipeWire is not up".to_owned());
        }
        let outputs = self.outputs.clone().unwrap_or_else(|| {
            self.sinks
                .iter()
                .map(|s| {
                    let (kind, available) = match s.kind {
                        Kind::Hdmi => (OutKind::Hdmi, Avail::Yes),
                        Kind::Analog => (OutKind::Speaker, Avail::Unknown),
                        Kind::Usb => (OutKind::Usb, Avail::Yes),
                        Kind::Bluetooth => (OutKind::Bluetooth, Avail::Yes),
                    };
                    Output {
                        id: s.id.clone(),
                        name: s.name.clone(),
                        kind,
                        card: String::new(),
                        port: String::new(),
                        available,
                        node: Some(s.id.clone()),
                    }
                })
                .collect()
        });
        Ok(Snapshot {
            sinks: self.sinks.clone(),
            outputs,
            default: self.default.clone(),
            volume: self.volume,
            muted: self.muted,
            playing: self.playing,
            sources: self.sources.clone(),
            default_source: self.default_source.clone(),
            input_muted: self.input_muted,
        })
    }

    fn set_default(&mut self, id: &str) -> Result<(), String> {
        if self.refused() || !self.sinks.iter().any(|s| s.id == id) {
            return Err("refused".to_owned());
        }
        self.default = Some(id.to_owned());
        if let Some((sinks, outputs)) = self.meanwhile.take() {
            self.default.take_if(|d| !sinks.iter().any(|s| s.id == *d));
            (self.sinks, self.outputs) = (sinks, Some(outputs));
        }
        Ok(())
    }

    fn card_profile(&mut self, card: &str) -> Result<String, String> {
        match &self.card {
            Some(c) if c.name == card => Ok(format!("{}/{}", c.active, c.route)),
            _ => Err("no such card".to_owned()),
        }
    }

    fn switch_to(&mut self, output: &Output) -> Result<String, String> {
        if self.refused() {
            return Err("refused".to_owned());
        }
        let profile = self
            .card
            .as_ref()
            .filter(|c| c.name == output.card)
            .and_then(|c| {
                c.profiles
                    .iter()
                    .find(|p| p.ports.iter().any(|x| x.0 == output.port))
            })
            .map(|p| p.name.clone())
            .ok_or_else(|| "no profile carries it".to_owned())?;
        std::thread::sleep(self.switch_delay);
        self.move_card(&profile, &output.port);
        self.sinks
            .first()
            .map(|s| s.id.clone())
            .ok_or_else(|| "the profile has no sink".to_owned())
    }

    fn restore_profile(&mut self, card: &str, state: &str) -> Result<(), String> {
        let (profile, route) = state.split_once('/').ok_or("bad state")?;
        if self.card.as_ref().is_none_or(|c| c.name != card) {
            return Err("no such card".to_owned());
        }
        self.move_card(profile, route);
        Ok(())
    }

    fn play_tone(&mut self, node: &str) -> Result<(), String> {
        if self.broken {
            return Err("refused".to_owned());
        }
        self.tones.push(node.to_owned());
        Ok(())
    }

    fn set_volume(&mut self, volume: u32) -> Result<(), String> {
        if self.broken {
            return Err("refused".to_owned());
        }
        self.volume = volume;
        self.volume_writes += 1;
        Ok(())
    }

    fn set_muted(&mut self, muted: bool) -> Result<(), String> {
        if self.broken {
            return Err("refused".to_owned());
        }
        self.muted = muted;
        Ok(())
    }

    fn set_default_source(&mut self, id: &str) -> Result<(), String> {
        if self.broken || !self.sources.iter().any(|s| s.id == id) {
            return Err("refused".to_owned());
        }
        self.source_writes += 1;
        if let Some(old) = self.default_source.take() {
            self.source_mutes.insert(old, self.input_muted);
        }
        self.input_muted = self.source_mutes.get(id).copied().unwrap_or(false);
        self.default_source = Some(id.to_owned());
        Ok(())
    }

    fn set_source_muted(&mut self, muted: bool) -> Result<(), String> {
        if self.broken || self.default_source.is_none() {
            return Err("refused".to_owned());
        }
        self.source_writes += 1;
        self.input_muted = muted;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn headset(id: &str, kind: Kind) -> Sink {
        Sink {
            id: id.to_owned(),
            name: id.to_owned(),
            kind,
        }
    }

    impl Audio<FakePipeWire> {
        /// The player's choice in one step: the switch, and "Keep" when it is asked.
        fn choose(&mut self, id: &str) -> Status {
            match self.set_output(id) {
                Status::Ok => match self.keep_output() {
                    Status::NoPending => Status::Ok,
                    status => status,
                },
                status => status,
            }
        }
    }

    fn started() -> Audio<FakePipeWire> {
        let mut a = Audio::new(FakePipeWire::new(), Store::in_memory()).unwrap();
        a.refresh().unwrap();
        a
    }

    fn defaults(a: &Audio<FakePipeWire>) -> Vec<&str> {
        a.list_sinks()
            .into_iter()
            .filter(|(_, d)| *d)
            .map(|(s, _)| s.id.as_str())
            .collect()
    }

    #[test]
    fn first_refresh_takes_over_without_changes() {
        let mut a = Audio::new(FakePipeWire::new(), Store::in_memory()).unwrap();
        let c = a.refresh().unwrap();
        assert!(!c.any());
        assert_eq!(defaults(&a), ["hdmi-0"]);
        assert_eq!(a.volume(), 50);
        assert_eq!(a.list_sinks().len(), 2);
    }

    #[test]
    fn unknown_sink_is_refused() {
        let mut a = started();
        assert_eq!(a.choose("nope"), Status::UnknownOutput);
        assert_eq!(defaults(&a), ["hdmi-0"]);
    }

    #[test]
    fn set_default_moves_pipewire_and_is_idempotent() {
        let mut a = started();
        assert_eq!(a.choose("analog-0"), Status::Ok);
        assert_eq!(a.pw.default.as_deref(), Some("analog-0"));
        assert_eq!(a.choose("analog-0"), Status::Ok);
        assert_eq!(defaults(&a), ["analog-0"]);
        assert_eq!(a.previous, ["hdmi-0"]);
    }

    #[test]
    fn set_default_failure_changes_nothing() {
        let mut a = started();
        a.pw.broken = true;
        assert_eq!(a.choose("analog-0"), Status::Failed);
        assert_eq!(defaults(&a), ["hdmi-0"]);
        assert!(a.previous.is_empty());
    }

    #[test]
    fn new_usb_or_bluetooth_sink_becomes_the_default() {
        for kind in [Kind::Usb, Kind::Bluetooth] {
            let mut a = started();
            a.pw.sinks.push(headset("hs", kind));
            let c = a.refresh().unwrap();
            assert_eq!(c.default.as_deref(), Some("hs"));
            assert!(c.sinks);
            assert_eq!(a.pw.default.as_deref(), Some("hs"));
            assert_eq!(defaults(&a), ["hs"]);
        }
    }

    #[test]
    fn new_hdmi_or_analog_sink_does_not_take_over() {
        let mut a = started();
        a.pw.sinks.push(headset("hdmi-1", Kind::Hdmi));
        a.pw.sinks.push(headset("analog-1", Kind::Analog));
        let c = a.refresh().unwrap();
        assert!(c.sinks);
        assert_eq!(c.default, None);
        assert_eq!(defaults(&a), ["hdmi-0"]);
    }

    #[test]
    fn when_the_default_goes_the_previous_one_comes_back() {
        let mut a = started();
        a.choose("analog-0");
        a.pw.sinks.push(headset("hs", Kind::Usb));
        a.refresh().unwrap();
        // Unplug: PipeWire itself would pick any output; the policy wants analog-0 (previous).
        a.pw.sinks.retain(|s| s.id != "hs");
        a.pw.default = Some("hdmi-0".to_owned());
        let c = a.refresh().unwrap();
        assert_eq!(c.default.as_deref(), Some("analog-0"));
        assert_eq!(a.pw.default.as_deref(), Some("analog-0"));
        assert_eq!(defaults(&a), ["analog-0"]);
    }

    #[test]
    fn previous_that_is_gone_too_is_skipped() {
        let mut a = started();
        a.pw.sinks.push(headset("usb-1", Kind::Usb));
        a.refresh().unwrap();
        a.pw.sinks.push(headset("bt-1", Kind::Bluetooth));
        a.refresh().unwrap();
        // previous = [hdmi-0, usb-1]; both usb-1 and bt-1 vanish at once.
        a.pw.sinks.retain(|s| s.id != "usb-1" && s.id != "bt-1");
        a.pw.default = None;
        let c = a.refresh().unwrap();
        assert_eq!(c.default.as_deref(), Some("hdmi-0"));
    }

    #[test]
    fn with_no_previous_the_first_output_is_used() {
        let mut a = started();
        a.pw.sinks.retain(|s| s.id != "hdmi-0");
        a.pw.default = None;
        let c = a.refresh().unwrap();
        assert_eq!(c.default.as_deref(), Some("analog-0"));
    }

    #[test]
    fn last_output_gone_means_no_default() {
        let mut a = started();
        a.pw.sinks.clear();
        a.pw.default = None;
        let c = a.refresh().unwrap();
        assert_eq!(c.default.as_deref(), Some(""));
        assert!(defaults(&a).is_empty());
    }

    #[test]
    fn default_changed_from_outside_is_adopted_and_remembered() {
        let mut a = started();
        a.pw.default = Some("analog-0".to_owned());
        let c = a.refresh().unwrap();
        assert_eq!(c.default.as_deref(), Some("analog-0"));
        assert_eq!(a.previous, ["hdmi-0"]);
    }

    #[test]
    fn playing_follows_pipewire_and_is_announced() {
        let mut a = started();
        assert!(!a.playing());
        a.pw.playing = true;
        assert!(a.refresh().unwrap().props);
        assert!(a.playing());
        assert!(!a.refresh().unwrap().props, "no change, no announcement");
        a.pw.playing = false;
        assert!(a.refresh().unwrap().props);
        assert!(!a.playing());
    }

    #[test]
    fn volume_and_mute_clamp_and_reach_pipewire() {
        let mut a = started();
        assert_eq!(a.set_volume(250), Status::Ok);
        assert_eq!((a.volume(), a.pw.volume), (100, 100));
        assert_eq!(a.set_muted(true), Status::Ok);
        assert!(a.muted() && a.pw.muted);
        a.pw.broken = true;
        assert_eq!(a.set_volume(10), Status::Failed);
        assert_eq!(a.volume(), 100);
    }

    #[test]
    fn volume_changed_from_outside_is_reported() {
        let mut a = started();
        a.pw.volume = 20;
        a.pw.muted = true;
        let c = a.refresh().unwrap();
        assert!(c.props && !c.sinks && c.default.is_none());
        assert_eq!((a.volume(), a.muted()), (20, true));
        assert!(!a.refresh().unwrap().any());
    }

    #[test]
    fn channels_are_always_present_clamped_and_validated() {
        let mut a = started();
        let c = a.channels();
        assert_eq!(c.len(), 3);
        assert!(c.values().all(|v| *v == 100));
        assert_eq!(a.set_channel("media", 500), Status::Ok);
        assert_eq!(a.set_channel("ui", 30), Status::Ok);
        assert_eq!(a.channels()["ui"], 30);
        assert_eq!(a.channels()["media"], 100);
        assert_eq!(a.set_channel("bass", 10), Status::Invalid);
        assert_eq!(a.channels().len(), 3);
    }

    #[test]
    fn channel_levels_persist() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("audio.toml");
        let mut a = Audio::new(FakePipeWire::new(), Store::at(&path)).unwrap();
        a.set_channel("ambient", 40);
        let b = Audio::new(FakePipeWire::new(), Store::at(&path)).unwrap();
        assert_eq!(b.channels()["ambient"], 40);
    }

    #[test]
    fn failed_save_keeps_the_old_level() {
        let dir = tempfile::tempdir().unwrap();
        // The store path is a directory: the write fails.
        let mut a = Audio::new(FakePipeWire::new(), Store::in_memory()).unwrap();
        a.store = Store::at(dir.path());
        assert_eq!(a.set_channel("ui", 10), Status::Failed);
        assert_eq!(a.channels()["ui"], 100);
    }

    /// Outputs of a card are tied to a sink only while their profile is active.
    fn out(id: &str, kind: OutKind, available: Avail, node: Option<&str>) -> Output {
        Output {
            id: id.to_owned(),
            name: id.to_owned(),
            kind,
            card: "card".to_owned(),
            port: id.to_owned(),
            available,
            node: node.map(str::to_owned),
        }
    }

    /// The Dell: the speaker's sink is the only one (the active profile); the headphones jack is
    /// empty; the monitor's HDMI port is on an inactive profile, so no sink (T-347 activates it).
    fn dell_pw(default: Option<&str>) -> FakePipeWire {
        let mut pw = FakePipeWire::new();
        pw.sinks = vec![headset("spk-node", Kind::Analog)];
        pw.outputs = Some(vec![
            out("spk", OutKind::Speaker, Avail::Unknown, Some("spk-node")),
            out("hp", OutKind::Headphones, Avail::No, None),
            out("tv", OutKind::Hdmi, Avail::Yes, None),
        ]);
        pw.default = default.map(str::to_owned);
        pw
    }

    /// A TV whose profile is active: both a sink and an output.
    fn tv_on(pw: &mut FakePipeWire) {
        pw.sinks.push(headset("tv-node", Kind::Hdmi));
        if let Some(outs) = &mut pw.outputs {
            outs.retain(|o| o.id != "tv");
            outs.push(out("tv", OutKind::Hdmi, Avail::Yes, Some("tv-node")));
        }
    }

    fn with_choice(pw: FakePipeWire, dir: &std::path::Path) -> Audio<FakePipeWire> {
        Audio::new(pw, Store::in_memory())
            .unwrap()
            .with_choice_store(ChoiceStore::at(&dir.join("outputs.toml")))
            .unwrap()
    }

    fn saved_file(dir: &std::path::Path) -> Choice {
        ChoiceStore::at(&dir.join("outputs.toml")).load().unwrap()
    }

    #[test]
    fn nothing_plugged_the_speaker_is_the_default_at_start() {
        let mut a = Audio::new(dell_pw(None), Store::in_memory()).unwrap();
        a.refresh().unwrap();
        assert_eq!(a.default_sink(), Some("spk-node"));
        assert_eq!(a.pw.default.as_deref(), Some("spk-node"));
    }

    #[test]
    fn a_stale_remembered_default_is_overridden_at_start() {
        // default.configured.audio.sink names a node that does not exist this boot.
        let mut a = Audio::new(dell_pw(Some("alsa_output.gone")), Store::in_memory()).unwrap();
        a.refresh().unwrap();
        assert_eq!(a.pw.default.as_deref(), Some("spk-node"));
    }

    #[test]
    fn the_saved_output_present_at_start_is_the_default_whatever_wireplumber_kept() {
        let dir = tempfile::tempdir().unwrap();
        let mut pw = dell_pw(Some("spk-node"));
        tv_on(&mut pw);
        let mut first = with_choice(pw.clone(), dir.path());
        first.refresh().unwrap();
        assert_eq!(first.choose("tv"), Status::Ok);
        // Reboot: a new service; WirePlumber remembered the speaker.
        let mut a = with_choice(pw, dir.path());
        a.refresh().unwrap();
        assert_eq!(a.pw.default.as_deref(), Some("tv-node"));
        assert_eq!(a.default_sink(), Some("tv-node"));
        assert!(a
            .list_outputs()
            .iter()
            .any(|(o, d, s)| o.id == "tv" && *d && *s));
    }

    #[test]
    fn a_saved_output_that_is_absent_gives_the_fallback_keeps_the_choice_and_returns() {
        let dir = tempfile::tempdir().unwrap();
        let mut pw = dell_pw(Some("spk-node"));
        tv_on(&mut pw);
        let mut first = with_choice(pw, dir.path());
        first.refresh().unwrap();
        first.choose("tv");
        // Reboot with the TV off: its sink and output are gone, the default is stale.
        let mut off = dell_pw(Some("tv-node"));
        off.outputs = Some(vec![out(
            "spk",
            OutKind::Speaker,
            Avail::Unknown,
            Some("spk-node"),
        )]);
        let mut a = with_choice(off, dir.path());
        a.refresh().unwrap();
        assert_eq!(a.pw.default.as_deref(), Some("spk-node"), "fallback");
        assert_eq!(
            saved_file(dir.path()).saved.as_deref(),
            Some("tv"),
            "choice kept"
        );
        // The TV is switched on late: it becomes the default again at once.
        tv_on(&mut a.pw);
        let c = a.refresh().unwrap();
        assert_eq!(c.default.as_deref(), Some("tv-node"));
        assert!(c.outputs);
        assert_eq!(a.pw.default.as_deref(), Some("tv-node"));
    }

    #[test]
    fn plugging_hdmi_audio_does_not_steal_the_default_unless_chosen() {
        let mut a = Audio::new(dell_pw(Some("spk-node")), Store::in_memory()).unwrap();
        a.refresh().unwrap();
        // The monitor is unplugged at first (the policy chose the speaker), then plugged.
        let mut off = a.pw.outputs.clone().unwrap();
        off[2].available = Avail::No;
        a.pw.outputs = Some(off);
        a.refresh().unwrap();
        tv_on(&mut a.pw);
        let c = a.refresh().unwrap();
        assert!(c.outputs && c.default.is_none());
        assert_eq!(a.pw.default.as_deref(), Some("spk-node"));
        assert_eq!(a.choose("tv"), Status::Ok);
        assert_eq!(a.pw.default.as_deref(), Some("tv-node"));
    }

    #[test]
    fn headphones_in_the_jack_take_over_and_the_speaker_returns_when_unplugged() {
        let mut pw = dell_pw(Some("spk-node"));
        pw.sinks.push(headset("hp-node", Kind::Analog));
        let mut a = Audio::new(pw, Store::in_memory()).unwrap();
        a.refresh().unwrap();
        let mut outs = a.pw.outputs.clone().unwrap();
        outs[1] = out("hp", OutKind::Headphones, Avail::Yes, Some("hp-node"));
        a.pw.outputs = Some(outs);
        let c = a.refresh().unwrap();
        assert_eq!(c.default.as_deref(), Some("hp-node"));
        // Unplugged: the sink goes with the route.
        a.pw.sinks.retain(|s| s.id != "hp-node");
        let mut outs = a.pw.outputs.clone().unwrap();
        outs[1] = out("hp", OutKind::Headphones, Avail::No, None);
        a.pw.outputs = Some(outs);
        a.pw.default = None;
        let c = a.refresh().unwrap();
        assert_eq!(c.default.as_deref(), Some("spk-node"));
    }

    #[test]
    fn choosing_the_speaker_over_a_monitor_rejects_the_monitor_and_reset_forgets_it() {
        let dir = tempfile::tempdir().unwrap();
        let mut pw = dell_pw(Some("spk-node"));
        tv_on(&mut pw);
        let mut a = with_choice(pw, dir.path());
        a.refresh().unwrap();
        assert_eq!(
            a.default_sink(),
            Some("tv-node"),
            "an ELD wins without a choice"
        );
        assert_eq!(a.choose("spk"), Status::Ok);
        let c = saved_file(dir.path());
        assert_eq!(c.saved.as_deref(), Some("spk"));
        assert!(c.rejected.contains("tv"));
        assert_eq!(a.reset_choice(), Status::Ok);
        assert_eq!(a.default_sink(), Some("tv-node"));
        let c = saved_file(dir.path());
        assert!(c.saved.is_none() && c.rejected.is_empty());
    }

    #[test]
    fn set_output_and_test_output_statuses() {
        let mut a = Audio::new(dell_pw(Some("spk-node")), Store::in_memory()).unwrap();
        a.refresh().unwrap();
        assert_eq!(a.choose("nope"), Status::UnknownOutput);
        assert_eq!(a.test_output("nope"), Status::UnknownOutput);
        // The monitor's profile is not active yet: no sink, nothing saved.
        assert_eq!(a.choose("tv"), Status::Inactive);
        assert_eq!(a.test_output("tv"), Status::Inactive);
        assert!(a.list_outputs().iter().all(|(_, _, saved)| !saved));
        // A tone leaves the default and the saved choice alone.
        assert_eq!(a.test_output("spk"), Status::Ok);
        assert_eq!(a.pw.tones, ["spk-node"]);
        assert_eq!(a.default_sink(), Some("spk-node"));
        assert!(a.list_outputs().iter().all(|(_, _, saved)| !saved));
        a.pw.broken = true;
        assert_eq!(a.test_output("spk"), Status::Failed);
    }

    #[test]
    fn list_outputs_marks_default_and_saved() {
        let mut a = Audio::new(dell_pw(None), Store::in_memory()).unwrap();
        a.refresh().unwrap();
        assert_eq!(a.choose("spk"), Status::Ok);
        let rows: Vec<_> = a
            .list_outputs()
            .iter()
            .map(|(o, d, s)| (o.id.clone(), *d, *s))
            .collect();
        assert_eq!(
            rows,
            [
                ("spk".into(), true, true),
                ("hp".into(), false, false),
                ("tv".into(), false, false)
            ]
        );
    }

    // --- T-347: card profiles and volumes ---

    const MARKER: &str = "first-volume-done";

    /// The Dell card with the marker in `dir`; the choice file lives there too.
    fn card_audio(pw: FakePipeWire, dir: &std::path::Path) -> Audio<FakePipeWire> {
        with_choice(pw, dir).with_first_start_marker(&dir.join(MARKER), false)
    }

    #[test]
    fn choose_output_switches_the_card_profile() {
        let dir = tempfile::tempdir().unwrap();
        let mut a = card_audio(FakePipeWire::with_card(FakeCard::dell()), dir.path());
        a.refresh().unwrap();
        assert_eq!(a.default_sink(), Some("card.analog"));
        // The HDMI port is listed and selectable although its profile is not the active one.
        let ids: Vec<_> = a
            .list_outputs()
            .iter()
            .map(|(o, _, _)| o.id.clone())
            .collect();
        assert!(ids.contains(&"card:tv".to_owned()));
        assert_eq!(a.choose("card:tv"), Status::Ok);
        assert_eq!(a.pw.card.as_ref().unwrap().active, "hdmi");
        assert_eq!(a.default_sink(), Some("card.hdmi"));
        assert_eq!(a.pw.default.as_deref(), Some("card.hdmi"));
        assert_eq!(saved_file(dir.path()).saved.as_deref(), Some("card:tv"));
        // The next read agrees, and the speaker is still listed and reachable.
        a.refresh().unwrap();
        assert_eq!(a.default_sink(), Some("card.hdmi"));
        assert!(a
            .list_outputs()
            .iter()
            .any(|(o, d, s)| o.id == "card:tv" && *d && *s));
        assert_eq!(a.choose("card:spk"), Status::Ok);
        assert_eq!(a.pw.card.as_ref().unwrap().active, "analog");
        assert_eq!(a.default_sink(), Some("card.analog"));
    }

    #[test]
    fn the_policy_may_pick_an_hdmi_port_on_an_inactive_profile() {
        let mut card = FakeCard::dell();
        card.profiles[1].ports[0].2 = Avail::Yes; // the monitor announced itself
        let mut a = Audio::new(FakePipeWire::with_card(card), Store::in_memory()).unwrap();
        a.refresh().unwrap();
        assert_eq!(a.default_sink(), Some("card.hdmi"));
        assert_eq!(a.pw.card.as_ref().unwrap().active, "hdmi");
    }

    #[test]
    fn an_empty_first_read_waits_for_the_outputs_and_then_applies_the_policy() {
        let mut pw = FakePipeWire::with_card(FakeCard::dell());
        pw.card.as_mut().unwrap().profiles[1].ports[0].2 = Avail::Yes;
        pw.sinks.clear();
        pw.outputs = Some(Vec::new());
        pw.default = None;
        let card = pw.card.take();
        let mut a = Audio::new(pw, Store::in_memory()).unwrap();
        assert_eq!(a.refresh().unwrap().default, None);
        assert_eq!(a.default_sink(), None);
        // WirePlumber is up: the card appears on its analog profile with a remembered default.
        a.pw.card = card;
        a.pw.sync_card();
        a.pw.default = Some("card.analog".to_owned());
        // The watcher's late read reports what appeared (the very first read cannot: nobody listens).
        let late = a.refresh().unwrap();
        assert!(late.sinks && late.outputs, "{late:?}");
        assert_eq!(late.default.as_deref(), Some("card.hdmi"));
        assert_eq!(a.default_sink(), Some("card.hdmi"));
    }

    #[test]
    fn an_existing_install_gets_the_marker_and_no_forced_volume() {
        let dir = tempfile::tempdir().unwrap();
        let mut pw = FakePipeWire::with_card(FakeCard::dell());
        pw.volume = 25; // what the player chose before this update
        let mut a =
            with_choice(pw, dir.path()).with_first_start_marker(&dir.path().join(MARKER), true);
        assert!(dir.path().join(MARKER).exists());
        a.refresh().unwrap();
        assert_eq!((a.volume(), a.pw.volume_writes), (25, 0));
    }

    #[test]
    fn test_output_restores_the_profile() {
        let dir = tempfile::tempdir().unwrap();
        let mut a = card_audio(FakePipeWire::with_card(FakeCard::dell()), dir.path());
        a.refresh().unwrap();
        assert_eq!(a.test_output("card:tv"), Status::Ok);
        assert_eq!(a.pw.tones, ["card.hdmi"]);
        let card = a.pw.card.as_ref().unwrap();
        assert_eq!(
            (card.active.as_str(), card.route.as_str()),
            ("analog", "spk")
        );
        assert_eq!(a.pw.default.as_deref(), Some("card.analog"));
        assert_eq!(a.default_sink(), Some("card.analog"));
        assert!(saved_file(dir.path()).saved.is_none());
        // The speaker's own volume came back with its route.
        a.refresh().unwrap();
        assert_eq!(a.volume(), 100);
    }

    #[test]
    fn a_card_is_never_left_without_a_sink() {
        let dir = tempfile::tempdir().unwrap();
        let mut a = card_audio(FakePipeWire::with_card(FakeCard::dell()), dir.path());
        a.refresh().unwrap();
        // A profile that has no sink: the choice is refused and the old profile comes back.
        assert_eq!(a.choose("card:ghost"), Status::Inactive);
        let card = a.pw.card.as_ref().unwrap();
        assert_eq!(card.active, "analog");
        assert_eq!(a.pw.sinks.len(), 1);
        assert_eq!(a.pw.default.as_deref(), Some("card.analog"));
        assert!(saved_file(dir.path()).saved.is_none());
        // The same for a tone.
        assert_ne!(a.test_output("card:ghost"), Status::Ok);
        assert_eq!(a.pw.card.as_ref().unwrap().active, "analog");
        assert_eq!(a.pw.sinks.len(), 1);
        assert_eq!(a.default_sink(), Some("card.analog"));
    }

    #[test]
    fn first_output_starts_at_full_volume() {
        let dir = tempfile::tempdir().unwrap();
        let mut a = card_audio(FakePipeWire::with_card(FakeCard::dell()), dir.path());
        assert_eq!(a.pw.volume, 40, "WirePlumber's own default");
        a.refresh().unwrap();
        assert_eq!(a.pw.volume, 100);
        assert_eq!(a.volume(), 100);
        // The second output starts at the first volume too, not at WirePlumber's 0.40 (T-360).
        assert_eq!(a.choose("card:tv"), Status::Ok);
        assert_eq!(a.pw.volume, 100);
    }

    #[test]
    fn first_start_volume_waits_for_the_first_output() {
        let dir = tempfile::tempdir().unwrap();
        let mut pw = FakePipeWire::with_card(FakeCard::dell());
        let card = pw.card.take();
        pw.sinks.clear();
        pw.outputs = Some(Vec::new());
        pw.default = None;
        let mut a = card_audio(pw, dir.path());
        a.refresh().unwrap();
        assert_eq!(a.pw.volume_writes, 0);
        assert!(!dir.path().join(MARKER).exists());
        a.pw.card = card;
        a.pw.sync_card();
        a.pw.default = Some("card.analog".to_owned());
        a.refresh().unwrap();
        assert_eq!(a.pw.volume, 100);
        assert!(dir.path().join(MARKER).exists());
    }

    #[test]
    fn first_start_volume_is_applied_once_and_the_marker_is_written() {
        let dir = tempfile::tempdir().unwrap();
        let mut a = card_audio(FakePipeWire::with_card(FakeCard::dell()), dir.path());
        assert!(!dir.path().join(MARKER).exists());
        a.refresh().unwrap();
        assert!(dir.path().join(MARKER).exists());
        assert_eq!(a.pw.volume_writes, 1);
        // Reads and the way back to a known output write no volume again; an output used for
        // the first time gets its own first volume once (one more write).
        a.refresh().unwrap();
        assert_eq!(a.choose("card:tv"), Status::Ok);
        a.refresh().unwrap();
        assert_eq!(a.choose("card:spk"), Status::Ok);
        a.refresh().unwrap();
        assert_eq!(a.pw.volume_writes, 2);
    }

    #[test]
    fn first_start_volume_never_reapplies_after_the_player_changed_it() {
        let dir = tempfile::tempdir().unwrap();
        let mut a = card_audio(FakePipeWire::with_card(FakeCard::dell()), dir.path());
        a.refresh().unwrap();
        assert_eq!(a.set_volume(30), Status::Ok);
        // The service restarts (and the machine reboots: PipeWire keeps what WirePlumber saved).
        let pw = a.pw.clone();
        let mut b = card_audio(pw, dir.path());
        b.refresh().unwrap();
        assert_eq!(b.volume(), 30);
        assert_eq!(b.pw.volume, 30);
        assert!(dir.path().join(MARKER).exists());
        // The marker alone stops it: even a fresh PipeWire at its default stays as it is.
        let mut c = card_audio(FakePipeWire::with_card(FakeCard::dell()), dir.path());
        c.refresh().unwrap();
        assert_eq!(c.pw.volume, 40);
        assert_eq!(c.pw.volume_writes, 0);
    }

    #[test]
    fn a_set_volume_is_never_touched() {
        let dir = tempfile::tempdir().unwrap();
        let mut a = card_audio(FakePipeWire::with_card(FakeCard::dell()), dir.path());
        a.refresh().unwrap();
        assert_eq!(a.set_volume(30), Status::Ok);
        let writes = a.pw.volume_writes;
        for _ in 0..3 {
            a.refresh().unwrap();
        }
        assert_eq!(a.test_output("card:tv"), Status::Ok);
        a.refresh().unwrap();
        assert_eq!((a.volume(), a.pw.volume), (30, 30));
        assert_eq!(a.pw.volume_writes, writes);
    }

    #[test]
    fn volume_is_remembered_per_output() {
        let dir = tempfile::tempdir().unwrap();
        let mut a = card_audio(FakePipeWire::with_card(FakeCard::dell()), dir.path());
        a.refresh().unwrap();
        assert_eq!(a.set_volume(30), Status::Ok);
        assert_eq!(a.choose("card:tv"), Status::Ok);
        a.refresh().unwrap();
        assert_eq!(
            a.volume(),
            100,
            "an output never seen starts at the first volume"
        );
        assert_eq!(a.set_volume(70), Status::Ok);
        assert_eq!(a.choose("card:spk"), Status::Ok);
        a.refresh().unwrap();
        assert_eq!(a.volume(), 30);
        assert_eq!(a.choose("card:tv"), Status::Ok);
        a.refresh().unwrap();
        assert_eq!(a.volume(), 70);
    }

    #[test]
    fn a_new_output_starts_at_the_first_volume() {
        let dir = tempfile::tempdir().unwrap();
        let mut a = card_audio(FakePipeWire::with_card(FakeCard::dell()), dir.path());
        a.refresh().unwrap();
        assert_eq!(a.set_volume(30), Status::Ok);
        assert_eq!(a.choose("card:tv"), Status::Ok);
        a.refresh().unwrap();
        assert_eq!((a.volume(), a.pw.volume), (FIRST_VOLUME, FIRST_VOLUME));
        // Back on a known output: the volume WirePlumber saved for it, not the first volume.
        assert_eq!(a.choose("card:spk"), Status::Ok);
        a.refresh().unwrap();
        assert_eq!(a.volume(), 30);
        // The memory survives a restart, and a reset of the choice.
        assert_eq!(a.reset_choice(), Status::Ok);
        let pw = a.pw.clone();
        let mut b = card_audio(pw, dir.path());
        b.refresh().unwrap();
        assert_eq!(b.choose("card:tv"), Status::Ok);
        b.refresh().unwrap();
        assert_eq!(b.volume(), FIRST_VOLUME);
        assert_eq!(b.choose("card:spk"), Status::Ok);
        b.refresh().unwrap();
        assert_eq!(b.volume(), 30);
    }

    #[test]
    fn the_policy_is_reapplied_on_the_first_non_empty_list() {
        // PipeWire already has the card's sink, but WirePlumber has not listed the outputs yet.
        let mut pw = FakePipeWire::with_card(FakeCard::dell());
        pw.card.as_mut().unwrap().profiles[1].ports[0].2 = Avail::Yes;
        pw.outputs = Some(Vec::new());
        let mut a = Audio::new(pw, Store::in_memory()).unwrap();
        a.refresh().unwrap();
        assert_eq!(a.default_sink(), Some("card.analog"));
        // The outputs arrive: a monitor with a valid ELD outranks the speaker.
        a.pw.sync_card();
        let late = a.refresh().unwrap();
        assert_eq!(late.default.as_deref(), Some("card.hdmi"));
        assert_eq!(a.default_sink(), Some("card.hdmi"));
    }

    #[test]
    fn saved_outputs_count_as_an_existing_install() {
        let root = tempfile::tempdir().unwrap();
        let state = root.path().join("ruya-devices");
        std::fs::create_dir_all(&state).unwrap();
        let audio_toml = state.join("audio.toml");
        assert!(!existing_install(&audio_toml), "a fresh console");
        std::fs::write(
            state.join("outputs.toml"),
            "saved = \"card:tv\"
",
        )
        .unwrap();
        assert!(existing_install(&audio_toml), "a saved output");
        std::fs::remove_file(state.join("outputs.toml")).unwrap();
        let wp = root.path().join("wireplumber");
        std::fs::create_dir_all(&wp).unwrap();
        assert!(
            !existing_install(&audio_toml),
            "an empty WirePlumber directory"
        );
        std::fs::write(
            wp.join("default-routes"),
            "[default-routes]
",
        )
        .unwrap();
        assert!(existing_install(&audio_toml), "WirePlumber's saved volumes");
        std::fs::remove_file(wp.join("default-routes")).unwrap();
        std::fs::write(
            &audio_toml,
            "ui = 50
",
        )
        .unwrap();
        assert!(existing_install(&audio_toml), "channel sliders");
    }

    #[test]
    fn a_failed_boot_read_does_not_silence_the_first_good_read() {
        let dir = tempfile::tempdir().unwrap();
        let mut pw = FakePipeWire::with_card(FakeCard::dell());
        pw.read_fails = true;
        let mut a = card_audio(pw, dir.path());
        assert!(a.refresh().is_err());
        a.pw.read_fails = false;
        // The shell listens by now: what the watcher finds is announced.
        let first_good = a.refresh().unwrap();
        assert!(first_good.sinks && first_good.outputs, "{first_good:?}");
        assert_eq!(first_good.default.as_deref(), Some("card.analog"));
    }

    /// A card whose analog profile carries headphones as the route in use (a plugged jack).
    fn headphone_card() -> FakeCard {
        let mut card = FakeCard::dell();
        card.route = "hp".to_owned();
        card.profiles[0].ports[1].2 = Avail::Yes;
        card
    }

    #[test]
    fn a_new_headphone_output_starts_at_the_safe_volume() {
        let dir = tempfile::tempdir().unwrap();
        let mut a = card_audio(FakePipeWire::with_card(FakeCard::dell()), dir.path());
        a.refresh().unwrap();
        assert_eq!(a.pw.volume, 100);
        // A profile on which the jack is the route in use: first time this output is used.
        let mut card = FakeCard::dell();
        card.profiles[1]
            .ports
            .push(("hp2".to_owned(), OutKind::Headphones, Avail::Yes));
        a.pw.card = Some(card);
        a.pw.sync_card();
        a.refresh().unwrap();
        assert_eq!(a.choose("card:hp2"), Status::Ok);
        assert_eq!(a.pw.volume, SAFE_NEW_VOLUME);
        // A TV on the same card, never used, is line level.
        assert_eq!(a.choose("card:tv"), Status::Ok);
        assert_eq!(a.pw.volume, FIRST_VOLUME);
    }

    #[test]
    fn an_unknown_kind_counts_as_headphones() {
        assert_eq!(start_volume(None), SAFE_NEW_VOLUME);
        // A USB or Bluetooth device may be a headset.
        assert_eq!(start_volume(Some(OutKind::Usb)), SAFE_NEW_VOLUME);
        assert_eq!(start_volume(Some(OutKind::Bluetooth)), SAFE_NEW_VOLUME);
        assert_eq!(start_volume(Some(OutKind::Headphones)), SAFE_NEW_VOLUME);
        assert_eq!(start_volume(Some(OutKind::Speaker)), FIRST_VOLUME);
        assert_eq!(start_volume(Some(OutKind::Hdmi)), FIRST_VOLUME);
    }

    #[test]
    fn the_first_start_on_headphones_gets_the_safe_volume() {
        let dir = tempfile::tempdir().unwrap();
        let mut pw = FakePipeWire::with_card(headphone_card());
        pw.volume = 90; // whatever it is, the first start sets the rule's volume
        let mut a = card_audio(pw, dir.path());
        a.refresh().unwrap();
        assert_eq!(a.pw.volume, SAFE_NEW_VOLUME);
        assert!(dir.path().join(MARKER).exists());
    }

    fn usb_mic() -> Source {
        Source {
            id: "usb-mic".to_owned(),
            name: "USB headset".to_owned(),
            kind: SourceKind::Usb,
            available: Avail::Yes,
        }
    }

    fn ids(a: &Audio<FakePipeWire>) -> Vec<(&str, bool)> {
        a.list_inputs()
            .into_iter()
            .map(|(s, d)| (s.id.as_str(), d))
            .collect()
    }

    #[test]
    fn inputs_list_the_microphones_and_mark_the_default() {
        let mut pw = FakePipeWire::new();
        pw.sources.push(usb_mic());
        let mut a = Audio::new(pw, Store::in_memory()).unwrap();
        a.refresh().unwrap();
        assert_eq!(ids(&a), [("mic-0", true), ("usb-mic", false)]);
        let view = a.view();
        let view = view.lock().unwrap();
        assert_eq!(view.sources.len(), 2);
        assert_eq!(view.sources[1].0.kind.as_str(), "usb");
    }

    #[test]
    fn a_console_without_a_microphone_lists_nothing_and_has_no_error() {
        let mut pw = FakePipeWire::new();
        pw.sources.clear();
        pw.default_source = None;
        let mut a = Audio::new(pw, Store::in_memory()).unwrap();
        assert!(a.refresh().is_ok());
        assert!(a.list_inputs().is_empty());
        assert!(!a.input_muted());
        assert_eq!(a.set_input("mic-0"), Status::UnknownInput);
        // Muting a microphone that is not there is a failure, and writes nothing.
        assert_eq!(a.set_input_muted(true), Status::Failed);
        assert_eq!(a.pw.source_writes, 0);
        assert!(!a.input_muted());
    }

    #[test]
    fn set_input_moves_the_default_microphone_and_is_idempotent() {
        let mut pw = FakePipeWire::new();
        pw.sources.push(usb_mic());
        let mut a = Audio::new(pw, Store::in_memory()).unwrap();
        a.refresh().unwrap();
        assert_eq!(a.set_input("usb-mic"), Status::Ok);
        assert_eq!(a.pw.default_source.as_deref(), Some("usb-mic"));
        assert_eq!(ids(&a), [("mic-0", false), ("usb-mic", true)]);
        assert_eq!(a.pw.source_writes, 1);
        assert_eq!(a.set_input("usb-mic"), Status::Ok);
        assert_eq!(
            a.pw.source_writes, 1,
            "choosing the default again writes nothing"
        );
        // The bus getters see it at once.
        assert!(a.view().lock().unwrap().sources[1].1);
    }

    #[test]
    fn an_id_that_is_not_a_listed_microphone_is_refused_before_pipewire() {
        let mut a = started();
        // An unknown id, a sink's id, an empty id and a wpctl alias: none is a listed source.
        for id in ["nope", "hdmi-0", "", "@DEFAULT_AUDIO_SOURCE@"] {
            assert_eq!(a.set_input(id), Status::UnknownInput, "{id:?}");
        }
        assert_eq!(a.pw.source_writes, 0);
        assert_eq!(a.pw.default_source.as_deref(), Some("mic-0"));
    }

    #[test]
    fn a_failing_pipewire_changes_no_microphone_state() {
        let mut pw = FakePipeWire::new();
        pw.sources.push(usb_mic());
        let mut a = Audio::new(pw, Store::in_memory()).unwrap();
        a.refresh().unwrap();
        a.pw.broken = true;
        assert_eq!(a.set_input("usb-mic"), Status::Failed);
        assert_eq!(a.default_source(), Some("mic-0"));
        assert_eq!(a.set_input_muted(true), Status::Failed);
        assert!(!a.input_muted());
    }

    /// RUY-2101: every mute change the service reads leaves a line, once; a write's line is its
    /// caller's (`dbus.rs`).
    #[test]
    fn a_mute_read_from_pipewire_is_logged_once() {
        let mut a = started();
        let mutes = || {
            let lines = log::take().into_iter();
            lines
                .filter(|l| l.contains(" mute "))
                .collect::<Vec<String>>()
        };
        mutes();
        a.pw.muted = true;
        a.pw.input_muted = true;
        a.refresh().unwrap();
        let by = "read from PipeWire, no mute call to Devices1";
        assert_eq!(
            mutes(),
            [
                format!("sound mute on: {by}"),
                format!("microphone mute on: {by}")
            ]
        );
        a.refresh().unwrap();
        assert!(mutes().is_empty(), "no change, no line");
        assert_eq!(a.set_muted(false), Status::Ok);
        a.refresh().unwrap();
        assert!(mutes().is_empty(), "the service's own write");
    }

    #[test]
    fn input_mute_reaches_pipewire_and_the_view() {
        let mut a = started();
        assert_eq!(a.set_input_muted(true), Status::Ok);
        assert!(a.input_muted() && a.pw.input_muted);
        assert!(a.view().lock().unwrap().input_muted);
        // The output's mute is a different thing.
        assert!(!a.muted() && !a.pw.muted);
        assert_eq!(a.set_input_muted(false), Status::Ok);
        assert!(!a.input_muted() && !a.pw.input_muted);
    }

    #[test]
    fn microphone_changes_from_outside_are_reported_once() {
        let mut a = started();
        assert!(!a.refresh().unwrap().any());
        a.pw.sources.push(usb_mic());
        let c = a.refresh().unwrap();
        assert!(c.inputs && !c.input_props && !c.props && !c.outputs);
        a.pw.input_muted = true;
        let c = a.refresh().unwrap();
        assert!(c.input_props && !c.inputs);
        assert!(a.input_muted());
        a.pw.sources.clear();
        a.pw.default_source = None;
        let c = a.refresh().unwrap();
        assert!(
            c.inputs && c.input_props,
            "the mute of a gone microphone is forgotten"
        );
        assert!(!a.input_muted());
        assert!(!a.refresh().unwrap().any());
    }

    #[test]
    fn a_default_that_names_no_listed_microphone_is_not_a_default() {
        let mut pw = FakePipeWire::new();
        pw.default_source = Some("gone".to_owned());
        let mut a = Audio::new(pw, Store::in_memory()).unwrap();
        a.refresh().unwrap();
        assert_eq!(ids(&a), [("mic-0", false)]);
        assert_eq!(a.set_input_muted(true), Status::Failed);
    }

    #[test]
    fn set_input_reads_the_new_defaults_mute() {
        let mut pw = FakePipeWire::new();
        pw.sources.push(usb_mic());
        let mut a = Audio::new(pw, Store::in_memory()).unwrap();
        a.refresh().unwrap();
        assert_eq!(a.set_input_muted(true), Status::Ok);
        assert_eq!(a.set_input("usb-mic"), Status::Ok);
        assert!(!a.input_muted(), "the USB microphone was never muted");
        assert!(!a.view().lock().unwrap().input_muted);
        assert_eq!(a.set_input("mic-0"), Status::Ok);
        assert!(a.input_muted() && a.view().lock().unwrap().input_muted);
        assert!(!a.refresh().unwrap().any(), "nothing left to announce");
    }

    // --- RUY-1626: a change is on trial until the player hears it ---

    /// The Dell card, speaker in use, with a choice file in `dir`.
    fn dell(dir: &std::path::Path) -> Audio<FakePipeWire> {
        let mut a = card_audio(FakePipeWire::with_card(FakeCard::dell()), dir);
        a.refresh().unwrap();
        a
    }

    /// A time that passes only when the test says so.
    struct Time(Arc<Mutex<Instant>>);

    impl Time {
        fn now(&self) -> Instant {
            *self.0.lock().unwrap()
        }

        /// Lets the time pass as the adapter does: `tick` whenever something is due.
        fn pass(&self, a: &mut Audio<FakePipeWire>, wait: Duration) {
            let end = self.now() + wait;
            a.armed = None;
            while let Some(due) = a.arm().filter(|due| *due <= end) {
                assert!(due > self.now(), "a tick that asks for itself again");
                *self.0.lock().unwrap() = due;
                a.tick();
            }
            *self.0.lock().unwrap() = end;
        }
    }

    fn clock(a: &mut Audio<FakePipeWire>) -> Time {
        let now = Arc::new(Mutex::new(Instant::now()));
        let time = now.clone();
        a.clock = Arc::new(move || *time.lock().unwrap());
        Time(now)
    }

    fn in_use(a: &Audio<FakePipeWire>) -> Vec<String> {
        let rows = a.current().outputs.into_iter();
        rows.filter(|r| r.is_default).map(|r| r.output.id).collect()
    }

    fn silent(a: &Audio<FakePipeWire>) -> Vec<String> {
        let rows = a.current().outputs.into_iter();
        rows.filter(|r| r.no_sound).map(|r| r.output.id).collect()
    }

    #[test]
    fn a_change_plays_the_tone_and_is_saved_only_when_kept() {
        let dir = tempfile::tempdir().unwrap();
        let mut a = dell(dir.path());
        let time = clock(&mut a);
        let now = time.now();
        assert_eq!(a.set_output("card:tv"), Status::Ok);
        assert_eq!(in_use(&a), ["card:tv"]);
        assert_eq!(a.pw.tones, ["card.hdmi"]);
        assert!(saved_file(dir.path()).saved.is_none(), "not kept yet");
        let p = a.current().pending.expect("it waits");
        assert_eq!((p.name.as_str(), p.before_name.as_str()), ("tv", "spk"));
        assert_eq!(p.seconds_left(now), 15);
        assert_eq!(p.seconds_left(now + Duration::from_millis(14_100)), 1);
        assert_eq!(p.seconds_left(now + CONFIRM), 0);
        // One question at a time.
        assert_eq!(a.set_output("card:spk"), Status::Busy);
        assert_eq!(a.reset_choice(), Status::Busy);
        assert_eq!(a.keep_output(), Status::Ok);
        assert_eq!(a.take_ended(), Some(Ended::Kept));
        assert!(a.current().pending.is_none());
        assert_eq!(saved_file(dir.path()).saved.as_deref(), Some("card:tv"));
        assert_eq!(a.keep_output(), Status::NoPending);
        assert_eq!(a.revert_output(true), Status::NoPending);
        time.pass(&mut a, CONFIRM);
        assert_eq!(a.take_ended(), None);
        assert_eq!(in_use(&a), ["card:tv"]);
    }

    #[test]
    fn an_unanswered_change_goes_back_when_its_time_is_up() {
        let dir = tempfile::tempdir().unwrap();
        let mut a = dell(dir.path());
        let time = clock(&mut a);
        a.set_output("card:tv");
        assert_eq!(a.arm(), Some(time.now() + CONFIRM));
        time.pass(&mut a, CONFIRM - Duration::from_millis(1));
        assert_eq!(in_use(&a), ["card:tv"]);
        time.pass(&mut a, Duration::from_millis(1));
        assert_eq!(a.take_ended(), Some(Ended::Timeout));
        assert_eq!(in_use(&a), ["card:spk"]);
        let c = saved_file(dir.path());
        assert!(c.saved.is_none() && c.rejected.is_empty(), "{c:?}");
        assert!(silent(&a).is_empty(), "no answer is no verdict");
    }

    #[test]
    fn an_hdmi_output_without_sound_is_marked_and_never_picked_until_kept() {
        let dir = tempfile::tempdir().unwrap();
        let mut card = FakeCard::dell();
        card.profiles[1].ports[0].2 = Avail::Yes;
        let mut a = card_audio(FakePipeWire::with_card(card), dir.path());
        a.refresh().unwrap();
        a.choose("card:spk");
        a.set_output("card:tv");
        assert_eq!(a.revert_output(true), Status::Ok);
        assert_eq!(a.take_ended(), Some(Ended::Reverted));
        assert_eq!(in_use(&a), ["card:spk"]);
        assert_eq!(silent(&a), ["card:tv"]);
        // Without a saved choice the policy leaves it out too, after a restart as well.
        let file = ChoiceStore::at(&dir.path().join("outputs.toml"));
        let mut c = file.load().unwrap();
        c.saved = None;
        file.save(&c).unwrap();
        let mut b = card_audio(a.pw.clone(), dir.path());
        b.refresh().unwrap();
        assert_eq!(in_use(&b), ["card:spk"]);
        assert_eq!(silent(&b), ["card:tv"]);
        assert_eq!(b.choose("card:tv"), Status::Ok);
        assert!(silent(&b).is_empty(), "kept: it has sound after all");
    }

    #[test]
    fn going_back_marks_nothing_without_the_players_word_nor_a_speaker() {
        let dir = tempfile::tempdir().unwrap();
        let mut a = dell(dir.path());
        a.set_output("card:tv");
        assert_eq!(a.revert_output(false), Status::Ok);
        assert!(silent(&a).is_empty());
        a.choose("card:tv");
        a.set_output("card:spk");
        assert_eq!(a.revert_output(true), Status::Ok);
        assert!(silent(&a).is_empty(), "only HDMI lies about its speakers");
        assert_eq!(in_use(&a), ["card:tv"]);
    }

    #[test]
    fn a_chosen_output_is_never_left_muted_or_too_low() {
        let dir = tempfile::tempdir().unwrap();
        let mut a = dell(dir.path());
        a.choose("card:tv");
        a.set_volume(5);
        a.set_muted(true);
        a.choose("card:spk");
        a.choose("card:tv");
        assert_eq!((a.pw.muted, a.pw.volume), (false, AUDIBLE_VOLUME));
        assert_eq!((a.muted(), a.volume()), (false, AUDIBLE_VOLUME));
    }

    #[test]
    fn a_change_that_cannot_be_saved_still_goes_back() {
        let dir = tempfile::tempdir().unwrap();
        let mut a = dell(dir.path());
        let time = clock(&mut a);
        a.set_output("card:tv");
        // A folder where the file belongs: the save fails.
        let file = dir.path().join("outputs.toml");
        let _ = std::fs::remove_file(&file);
        std::fs::create_dir_all(file.join("x")).unwrap();
        assert_eq!(a.keep_output(), Status::Failed);
        assert!(a.current().pending.is_some());
        time.pass(&mut a, CONFIRM);
        assert_eq!(in_use(&a), ["card:spk"]);
    }

    #[test]
    fn a_headset_plugged_in_during_the_question_ends_it() {
        let mut a = started();
        a.set_output("analog-0");
        a.pw.sinks.push(headset("hs", Kind::Usb));
        let c = a.refresh().unwrap();
        assert_eq!(c.ended, Some(Ended::Replaced));
        assert!(c.pending);
        assert_eq!(in_use(&a), ["hs"]);
        // Unplugged: not to the output nobody confirmed.
        a.pw.sinks.retain(|s| s.id != "hs");
        a.pw.default = Some("analog-0".to_owned());
        a.refresh().unwrap();
        assert_eq!(in_use(&a), ["hdmi-0"]);
    }

    #[test]
    fn an_output_that_goes_away_during_the_question_goes_back() {
        let mut a = started();
        a.pw.sinks.push(headset("hdmi-1", Kind::Hdmi));
        a.refresh().unwrap();
        a.choose("analog-0");
        a.set_output("hdmi-1");
        a.pw.sinks.retain(|s| s.id != "hdmi-1");
        a.pw.default = Some("hdmi-0".to_owned());
        let c = a.refresh().unwrap();
        assert_eq!(c.ended, Some(Ended::Replaced));
        assert_eq!(in_use(&a), ["analog-0"]);
    }

    #[test]
    fn going_back_when_the_output_before_is_gone_is_the_automatic_choice() {
        let mut a = started();
        a.pw.sinks.push(headset("hs", Kind::Usb));
        a.refresh().unwrap();
        a.set_output("analog-0");
        a.pw.sinks.retain(|s| s.id != "hs");
        a.refresh().unwrap();
        assert_eq!(a.revert_output(false), Status::Ok);
        assert_eq!(in_use(&a), ["hdmi-0"], "an announced TV comes first");
    }

    #[test]
    fn a_new_service_during_the_question_uses_the_choice_that_was_kept() {
        let dir = tempfile::tempdir().unwrap();
        let mut a = dell(dir.path());
        a.choose("card:spk");
        a.set_output("card:tv");
        let mut b = card_audio(a.pw.clone(), dir.path());
        b.refresh().unwrap();
        assert!(b.current().pending.is_none());
        assert_eq!(in_use(&b), ["card:spk"]);
    }

    // --- RUY-1626: what is shown is what is in use ---

    /// The card as WirePlumber brings it back: on a profile of its own choice.
    fn card_comes_back(a: &mut Audio<FakePipeWire>, profile: &str, route: &str) {
        a.pw.move_card(profile, route);
        a.pw.default = a.pw.sinks.first().map(|s| s.id.clone());
    }

    #[test]
    fn a_card_reset_never_leaves_the_sound_off_the_saved_output() {
        let dir = tempfile::tempdir().unwrap();
        // The card goes and comes back on HDMI; and the same without a read in between.
        for seen_gone in [true, false] {
            let mut a = dell(dir.path());
            a.choose("card:spk");
            let before = a.current().revision;
            if seen_gone {
                let card = a.pw.card.take();
                a.pw.sinks.clear();
                a.pw.outputs = Some(Vec::new());
                a.pw.default = None;
                a.refresh().unwrap();
                assert!(in_use(&a).is_empty(), "the saved one is not shown as used");
                a.pw.card = card;
            }
            card_comes_back(&mut a, "hdmi", "tv");
            a.refresh().unwrap();
            assert_eq!(a.pw.default.as_deref(), Some("card.analog"));
            assert_eq!(in_use(&a), ["card:spk"], "seen gone: {seen_gone}");
            // Nothing is left for a later event to correct, and the list says it is new.
            assert!(!a.refresh().unwrap().any());
            if seen_gone {
                assert_ne!(a.current().revision, before);
            }
        }
    }

    #[test]
    fn an_output_marked_without_sound_is_not_picked_again_until_it_is_kept() {
        let mut a = started();
        let time = clock(&mut a);
        let moved = |a: &mut Audio<FakePipeWire>, to: &str| {
            a.pw.default = Some(to.to_owned());
            a.refresh().unwrap();
        };
        moved(&mut a, "analog-0");
        a.set_output("hdmi-0");
        assert_eq!(a.revert_output(true), Status::Ok);
        moved(&mut a, "hdmi-0");
        time.pass(&mut a, RETRY[0]);
        assert_eq!(in_use(&a), ["analog-0"]);
        a.choose("hdmi-0");
        assert_eq!(in_use(&a), ["hdmi-0"]);
    }

    /// Both sinks stay and only the default moves, as with HDMI on a card of its own.
    #[test]
    fn a_default_moved_off_the_saved_output_goes_back_to_it() {
        let mut a = started();
        a.choose("analog-0");
        a.pw.default = Some("hdmi-0".to_owned());
        a.refresh().unwrap();
        assert_eq!(a.pw.default.as_deref(), Some("analog-0"));
        assert_eq!(in_use(&a), ["analog-0"]);
    }

    #[test]
    fn a_saved_output_that_cannot_be_put_back_is_not_shown_as_used() {
        let dir = tempfile::tempdir().unwrap();
        let mut a = dell(dir.path());
        a.choose("card:spk");
        card_comes_back(&mut a, "hdmi", "tv");
        a.pw.broken = true;
        let c = a.refresh().unwrap();
        assert!(c.outputs && c.revision);
        assert_eq!(in_use(&a), ["card:tv"]);
    }

    #[test]
    fn an_output_without_sound_that_the_card_comes_back_on_is_left_again() {
        let dir = tempfile::tempdir().unwrap();
        let mut a = dell(dir.path());
        let time = clock(&mut a);
        a.set_output("card:tv");
        a.revert_output(true);
        card_comes_back(&mut a, "hdmi", "tv");
        a.refresh().unwrap();
        time.pass(&mut a, RETRY[0]);
        assert_eq!(in_use(&a), ["card:spk"]);
    }

    #[test]
    fn the_revision_rises_with_the_lists_and_only_then() {
        let mut a = started();
        let first = a.current().revision;
        a.pw.volume = 20;
        assert!(!a.refresh().unwrap().revision);
        assert_eq!(a.current().revision, first);
        a.pw.sinks.push(headset("hdmi-1", Kind::Hdmi));
        assert!(a.refresh().unwrap().revision);
        assert_eq!(a.current().revision, first + 1);
        a.pw.sources.push(usb_mic());
        assert!(a.refresh().unwrap().revision);
        assert_eq!(a.set_input("usb-mic"), Status::Ok);
        assert_eq!(a.current().revision, first + 3);
    }

    #[test]
    fn a_call_knows_everything_it_changed() {
        let mut a = started();
        let before = a.current();
        a.set_output("analog-0");
        let c = Changes::between(&before, &a.current());
        assert!(c.sinks && c.outputs && c.revision && c.pending);
        assert_eq!(c.default.as_deref(), Some("analog-0"));
        assert!(!c.inputs && !c.input_props && !c.props);
        assert!(!Changes::between(&before, &before).any());
    }

    // --- RUY-1626 round 2: where the sound belongs is kept until it is there ---

    /// The card back on HDMI after a restart of the compositor, the speaker being the choice.
    fn back_on_hdmi(dir: &std::path::Path) -> (Audio<FakePipeWire>, Time) {
        let mut a = dell(dir);
        let time = clock(&mut a);
        a.choose("card:spk");
        card_comes_back(&mut a, "hdmi", "tv");
        a.pw.moves = 0;
        (a, time)
    }

    #[test]
    fn a_refused_way_back_to_the_saved_output_is_tried_again() {
        let dir = tempfile::tempdir().unwrap();
        let (mut a, time) = back_on_hdmi(dir.path());
        a.pw.refuse = 1;
        a.refresh().unwrap();
        assert_eq!(in_use(&a), ["card:tv"], "shown as it is");
        time.pass(&mut a, RETRY[0]);
        assert_eq!(a.pw.default.as_deref(), Some("card.analog"));
        assert_eq!(in_use(&a), ["card:spk"]);
        assert_eq!(a.arm(), None, "nothing left to do");
    }

    /// The saved speaker refused until the console has stopped trying, a while ago.
    fn given_up(dir: &std::path::Path) -> (Audio<FakePipeWire>, Time) {
        let (mut a, time) = back_on_hdmi(dir);
        a.pw.broken = true;
        a.refresh().unwrap();
        // The events of our own switches make no more of them.
        for _ in 0..5 {
            a.refresh().unwrap();
        }
        assert_eq!(a.pw.moves, 1);
        time.pass(&mut a, Duration::from_secs(600));
        assert_eq!(a.pw.moves as usize, RETRY.len());
        assert_eq!(a.arm(), None);
        a.pw.broken = false;
        (a, time)
    }

    fn set_port(a: &mut Audio<FakePipeWire>, profile: usize, available: Avail) {
        a.pw.card.as_mut().unwrap().profiles[profile].ports[0].2 = available;
        a.pw.sync_card();
        a.refresh().unwrap();
    }

    #[test]
    fn the_tries_end_and_a_game_or_another_output_begins_no_more() {
        let dir = tempfile::tempdir().unwrap();
        let (mut a, time) = given_up(dir.path());
        for i in 0..10 {
            a.pw.playing = !a.pw.playing;
            a.refresh().unwrap();
            set_port(&mut a, 1, [Avail::Yes, Avail::Unknown][i % 2]);
            time.pass(&mut a, CALM);
        }
        assert_eq!(a.pw.moves as usize, RETRY.len());
        assert_eq!(in_use(&a), ["card:tv"]);
    }

    #[test]
    fn an_output_that_appears_anew_or_is_chosen_begins_the_tries_again() {
        let dir = tempfile::tempdir().unwrap();
        // Its port, its card, the player: on trial, the table's pick again.
        for how in 0..4 {
            let (mut a, _time) = given_up(dir.path());
            match how {
                0 => {
                    set_port(&mut a, 0, Avail::No);
                    set_port(&mut a, 0, Avail::Unknown);
                }
                1 => {
                    let card = card_gone(&mut a);
                    a.pw.card = card;
                    card_comes_back(&mut a, "hdmi", "tv");
                    a.refresh().unwrap();
                }
                2 => {
                    a.choose("card:spk");
                    card_comes_back(&mut a, "hdmi", "tv");
                    a.refresh().unwrap();
                }
                _ => assert_eq!(a.reset_choice(), Status::Ok),
            }
            assert_eq!(in_use(&a), ["card:spk"], "{how}");
        }
    }

    #[test]
    fn a_change_that_is_over_goes_back_to_an_output_that_was_given_up() {
        let dir = tempfile::tempdir().unwrap();
        let mut a = with_headphones(dir.path(), "spk");
        let time = clock(&mut a);
        a.choose("card:spk");
        card_comes_back(&mut a, "hdmi", "tv");
        a.pw.broken = true;
        a.refresh().unwrap();
        time.pass(&mut a, Duration::from_secs(600));
        a.pw.broken = false;
        assert_eq!(a.set_output("card:hp"), Status::Ok);
        time.pass(&mut a, CONFIRM);
        assert_eq!(a.take_ended(), Some(Ended::Timeout));
        assert_eq!(in_use(&a), ["card:spk"]);
    }

    /// Without any sound there is nothing to interrupt.
    #[test]
    fn with_no_sound_at_all_an_event_after_a_calm_minute_begins_the_tries_again() {
        let dir = tempfile::tempdir().unwrap();
        let (mut a, time) = back_on_hdmi(dir.path());
        a.pw.default = None;
        a.pw.broken = true;
        a.refresh().unwrap();
        time.pass(&mut a, Duration::from_secs(600));
        assert!(in_use(&a).is_empty());
        a.pw.broken = false;
        a.refresh().unwrap();
        assert_eq!(in_use(&a), ["card:spk"]);
    }

    #[test]
    fn a_fight_over_the_output_ends() {
        let dir = tempfile::tempdir().unwrap();
        // The other output's availability changes with every event, or not.
        for flips in [false, true] {
            let (mut a, time) = back_on_hdmi(dir.path());
            for i in 0..1000 {
                if flips {
                    let available = [Avail::Yes, Avail::Unknown][i % 2];
                    a.pw.card.as_mut().unwrap().profiles[1].ports[0].2 = available;
                }
                card_comes_back(&mut a, "hdmi", "tv");
                a.refresh().unwrap();
                time.pass(&mut a, Duration::from_millis(500));
            }
            // Each try moves the profile and the default.
            assert_eq!(a.pw.moves as usize, 2 * RETRY.len(), "flips: {flips}");
        }
    }

    #[test]
    fn an_undone_switch_that_had_held_begins_the_tries_again() {
        let dir = tempfile::tempdir().unwrap();
        let (mut a, time) = back_on_hdmi(dir.path());
        for i in 0..3 * RETRY.len() {
            card_comes_back(&mut a, "hdmi", "tv");
            a.refresh().unwrap();
            assert_eq!(in_use(&a), ["card:spk"], "{i}");
            time.pass(&mut a, CALM);
        }
    }

    #[test]
    fn a_saved_output_that_comes_and_goes_is_left_until_it_stays() {
        let dir = tempfile::tempdir().unwrap();
        let mut a = dell(dir.path());
        let time = clock(&mut a);
        a.choose("card:tv");
        let mut last = 0;
        for i in 0..200 {
            set_port(&mut a, 1, [Avail::No, Avail::Yes][i % 2]);
            time.pass(&mut a, Duration::from_secs(1));
            if i == 20 {
                last = a.pw.moves;
            }
        }
        assert_eq!(a.pw.moves, last, "it stops");
        assert_eq!(in_use(&a), ["card:spk"], "on the one that stays");
        time.pass(&mut a, CALM);
        assert_eq!(in_use(&a), ["card:tv"], "steady for a minute");
    }

    #[test]
    fn a_change_is_over_only_when_the_output_before_is_back() {
        let dir = tempfile::tempdir().unwrap();
        let mut a = dell(dir.path());
        let time = clock(&mut a);
        a.set_output("card:tv");
        a.pw.refuse = 2;
        time.pass(&mut a, CONFIRM);
        assert_eq!(a.take_ended(), None, "it has not gone back");
        assert!(a.current().pending.is_some());
        assert_eq!(in_use(&a), ["card:tv"]);
        time.pass(&mut a, RETRY[0] + RETRY[1]);
        assert_eq!(a.take_ended(), Some(Ended::Timeout));
        assert!(a.current().pending.is_none());
        assert_eq!(in_use(&a), ["card:spk"]);
    }

    #[test]
    fn a_change_that_cannot_go_back_can_still_be_answered() {
        let dir = tempfile::tempdir().unwrap();
        let mut a = dell(dir.path());
        let time = clock(&mut a);
        a.set_output("card:tv");
        a.pw.refuse = 1;
        assert_eq!(a.revert_output(false), Status::Failed);
        assert!(a.current().pending.is_some());
        assert_eq!(a.keep_output(), Status::Ok);
        assert_eq!(a.take_ended(), Some(Ended::Kept));
        time.pass(&mut a, CALM);
        assert_eq!(in_use(&a), ["card:tv"]);
    }

    #[test]
    fn a_failed_read_is_made_again_until_it_works() {
        let dir = tempfile::tempdir().unwrap();
        let (mut a, time) = back_on_hdmi(dir.path());
        a.pw.read_fails = true;
        assert!(a.refresh().is_err());
        time.pass(&mut a, Duration::from_secs(600));
        assert_eq!(in_use(&a), ["card:spk"], "nothing is known yet");
        assert_eq!(a.pw.moves, 0);
        a.pw.read_fails = false;
        time.pass(&mut a, RETRY[RETRY.len() - 1]);
        assert_eq!(a.pw.default.as_deref(), Some("card.analog"));
        assert_eq!(in_use(&a), ["card:spk"]);
        assert_eq!(a.arm(), None);
    }

    /// The card gone, as it is for some seconds when the compositor restarts.
    fn card_gone(a: &mut Audio<FakePipeWire>) -> Option<FakeCard> {
        let card = a.pw.card.take();
        a.pw.sinks.clear();
        a.pw.outputs = Some(Vec::new());
        a.pw.default = None;
        a.refresh().unwrap();
        card
    }

    #[test]
    fn a_card_that_goes_during_the_question_ends_it_on_the_output_before() {
        let dir = tempfile::tempdir().unwrap();
        let mut a = dell(dir.path());
        let time = clock(&mut a);
        a.set_output("card:tv");
        let card = card_gone(&mut a);
        time.pass(&mut a, Duration::from_secs(5));
        assert_eq!(a.take_ended(), None, "no sound anywhere yet");
        a.pw.card = card;
        card_comes_back(&mut a, "hdmi", "tv");
        let c = a.refresh().unwrap();
        assert_eq!(c.ended, Some(Ended::Replaced));
        assert_eq!(in_use(&a), ["card:spk"]);
    }

    #[test]
    fn a_card_that_stays_away_does_not_leave_the_question_up() {
        let dir = tempfile::tempdir().unwrap();
        let mut a = dell(dir.path());
        let time = clock(&mut a);
        a.set_output("card:tv");
        card_gone(&mut a);
        time.pass(&mut a, LEAVE);
        assert_eq!(a.take_ended(), Some(Ended::Replaced));
        assert!(a.current().pending.is_none());
        assert_eq!(a.arm(), None);
    }

    /// The Dell card with headphones in the jack, on the speaker; both play on `card.analog`.
    fn with_headphones(dir: &std::path::Path, route: &str) -> Audio<FakePipeWire> {
        let mut card = headphone_card();
        card.route = route.to_owned();
        let mut a = card_audio(FakePipeWire::with_card(card), dir);
        a.refresh().unwrap();
        a
    }

    fn set_jack(a: &mut Audio<FakePipeWire>, available: Avail) {
        a.pw.card.as_mut().unwrap().profiles[0].ports[1].2 = available;
        a.pw.sync_card();
    }

    #[test]
    fn outputs_that_share_a_sink_are_told_apart() {
        let dir = tempfile::tempdir().unwrap();
        let mut a = with_headphones(dir.path(), "spk");
        a.choose("card:spk");
        assert_eq!(in_use(&a), ["card:spk"]);
        // The card comes back on the same sink with the other route.
        card_comes_back(&mut a, "analog", "hp");
        a.refresh().unwrap();
        assert_eq!(in_use(&a), ["card:spk"]);
        assert_eq!(a.pw.card.as_ref().unwrap().route, "spk");
    }

    #[test]
    fn a_change_whose_route_falls_back_on_the_same_sink_goes_back() {
        let dir = tempfile::tempdir().unwrap();
        let mut a = with_headphones(dir.path(), "spk");
        a.choose("card:spk");
        a.set_output("card:hp");
        set_jack(&mut a, Avail::No);
        a.pw.move_card("analog", "spk");
        assert_eq!(a.keep_output(), Status::NoPending, "nobody hears them");
        assert_eq!(a.take_ended(), Some(Ended::Replaced));
        assert_eq!(in_use(&a), ["card:spk"]);
        assert_eq!(saved_file(dir.path()).saved.as_deref(), Some("card:spk"));
    }

    #[test]
    fn headphones_plugged_into_the_speakers_card_are_shown_at_once() {
        let dir = tempfile::tempdir().unwrap();
        let mut a = dell(dir.path());
        assert_eq!(in_use(&a), ["card:spk"]);
        set_jack(&mut a, Avail::Yes);
        let c = a.refresh().unwrap();
        assert_eq!(in_use(&a), ["card:hp"]);
        assert!(c.outputs && c.revision);
        set_jack(&mut a, Avail::No);
        a.refresh().unwrap();
        assert_eq!(in_use(&a), ["card:spk"]);
    }

    #[test]
    fn a_card_reset_brings_back_the_output_that_was_in_use() {
        let dir = tempfile::tempdir().unwrap();
        for (saved, used) in [
            ("card:spk", "card:hp"),
            ("card:hp", "card:hp"),
            ("card:hp", "card:spk"),
        ] {
            let mut a = with_headphones(dir.path(), "spk");
            a.choose(saved);
            a.want(used.to_owned());
            a.refresh().unwrap();
            assert_eq!(in_use(&a), [used]);
            let card = card_gone(&mut a);
            a.pw.card = card;
            card_comes_back(&mut a, "hdmi", "tv");
            a.refresh().unwrap();
            assert_eq!(in_use(&a), [used], "saved: {saved}");
        }
    }

    #[test]
    fn a_tv_that_announces_itself_after_its_card_gets_the_sound_back() {
        let dir = tempfile::tempdir().unwrap();
        let tv = |a: &mut Audio<FakePipeWire>, available| {
            a.pw.card.as_mut().unwrap().profiles[1].ports[0].2 = available;
            a.pw.sync_card();
            a.refresh().unwrap();
        };
        let mut card = FakeCard::dell();
        card.profiles[1].ports[0].2 = Avail::Yes;
        let mut a = card_audio(FakePipeWire::with_card(card), dir.path());
        a.refresh().unwrap();
        assert_eq!(in_use(&a), ["card:tv"], "the policy's pick");
        let card = card_gone(&mut a);
        a.pw.card = card;
        card_comes_back(&mut a, "analog", "spk");
        tv(&mut a, Avail::No);
        assert_eq!(in_use(&a), ["card:spk"]);
        tv(&mut a, Avail::Yes);
        assert_eq!(in_use(&a), ["card:tv"]);
    }

    #[test]
    fn headphones_pulled_while_the_card_was_away_do_not_come_back() {
        let dir = tempfile::tempdir().unwrap();
        let mut a = with_headphones(dir.path(), "hp");
        assert_eq!(in_use(&a), ["card:hp"]);
        let card = card_gone(&mut a);
        a.pw.card = card;
        set_jack(&mut a, Avail::No);
        card_comes_back(&mut a, "hdmi", "tv");
        a.refresh().unwrap();
        assert_eq!(in_use(&a), ["card:spk"]);
        // Plugged in again they are a headset like any other.
        set_jack(&mut a, Avail::Yes);
        a.refresh().unwrap();
        assert_eq!(in_use(&a), ["card:hp"]);
    }

    #[test]
    fn a_mute_that_comes_back_late_is_undone_during_the_question_and_when_kept() {
        let dir = tempfile::tempdir().unwrap();
        let mut a = dell(dir.path());
        a.set_output("card:tv");
        (a.pw.muted, a.pw.volume) = (true, 0);
        a.refresh().unwrap();
        assert_eq!((a.pw.muted, a.pw.volume), (false, AUDIBLE_VOLUME));
        (a.pw.muted, a.pw.volume) = (true, 0);
        assert_eq!(a.keep_output(), Status::Ok);
        assert_eq!((a.pw.muted, a.pw.volume), (false, AUDIBLE_VOLUME));
        assert_eq!((a.muted(), a.volume()), (false, AUDIBLE_VOLUME));
    }

    #[test]
    fn what_the_player_sets_during_the_question_stands_until_it_is_kept() {
        let dir = tempfile::tempdir().unwrap();
        let mut a = dell(dir.path());
        a.set_output("card:tv");
        a.set_muted(true);
        a.set_volume(10);
        a.refresh().unwrap();
        assert_eq!((a.pw.muted, a.pw.volume), (true, 10));
        assert_eq!(a.keep_output(), Status::Ok);
        assert_eq!((a.pw.muted, a.pw.volume), (false, AUDIBLE_VOLUME));
    }

    #[test]
    fn an_output_that_stays_muted_is_not_kept() {
        let dir = tempfile::tempdir().unwrap();
        let mut a = dell(dir.path());
        let time = clock(&mut a);
        a.set_output("card:tv");
        a.pw.muted = true;
        a.pw.broken = true;
        a.refresh().unwrap();
        assert_eq!(a.arm(), Some(time.now() + RETRY[0]), "tried again");
        assert_eq!(a.keep_output(), Status::Failed);
        assert!(a.current().pending.is_some());
        assert!(saved_file(dir.path()).saved.is_none());
        a.pw.broken = false;
        assert_eq!(a.keep_output(), Status::Ok);
        assert!(!a.pw.muted);
    }

    #[test]
    fn no_sound_forgets_a_saved_choice_only_when_it_is_that_output() {
        let dir = tempfile::tempdir().unwrap();
        for (saved, left) in [("card:tv", None), ("card:spk", Some("card:spk"))] {
            let mut a = with_headphones(dir.path(), "hp");
            a.choose(saved);
            a.want("card:hp".to_owned());
            a.refresh().unwrap();
            a.set_output("card:tv");
            assert_eq!(a.revert_output(true), Status::Ok);
            assert_eq!(saved_file(dir.path()).saved.as_deref(), left);
            assert_eq!(silent(&a), ["card:tv"]);
            // Pulled out: never the TV, though it was used before.
            set_jack(&mut a, Avail::No);
            a.refresh().unwrap();
            assert_eq!(in_use(&a), ["card:spk"]);
        }
    }

    #[test]
    fn going_back_without_a_verdict_forgets_nothing() {
        let dir = tempfile::tempdir().unwrap();
        let mut a = with_headphones(dir.path(), "hp");
        let time = clock(&mut a);
        a.choose("card:tv");
        a.want("card:hp".to_owned());
        a.refresh().unwrap();
        let kept = saved_file(dir.path());
        a.set_output("card:tv");
        a.revert_output(false);
        assert_eq!(saved_file(dir.path()), kept);
        a.set_output("card:tv");
        time.pass(&mut a, CONFIRM);
        assert_eq!(in_use(&a), ["card:hp"]);
        assert_eq!(saved_file(dir.path()), kept);
        assert_eq!(kept.saved.as_deref(), Some("card:tv"));
    }

    #[test]
    fn an_unplugged_output_cannot_be_chosen() {
        let dir = tempfile::tempdir().unwrap();
        let mut a = dell(dir.path());
        assert_eq!(a.set_output("card:hp"), Status::Inactive);
        assert!(a.current().pending.is_none());
    }

    // --- RUY-1626 round 3: nothing is read without a wait ---

    /// How often PipeWire is read in the next minute.
    fn reads_in_a_minute(a: &mut Audio<FakePipeWire>, time: &Time) -> u32 {
        let before = a.pw.reads;
        time.pass(a, Duration::from_secs(60));
        a.pw.reads - before
    }

    #[test]
    fn a_card_that_goes_after_a_refused_switch_is_not_read_for() {
        let dir = tempfile::tempdir().unwrap();
        let (mut a, time) = back_on_hdmi(dir.path());
        a.pw.refuse = 1;
        a.refresh().unwrap();
        let card = card_gone(&mut a);
        assert_eq!(reads_in_a_minute(&mut a, &time), 0);
        a.pw.card = card;
        card_comes_back(&mut a, "hdmi", "tv");
        a.refresh().unwrap();
        assert_eq!(in_use(&a), ["card:spk"]);
    }

    #[test]
    fn a_silent_pipewire_after_a_refused_switch_is_read_with_waits() {
        let dir = tempfile::tempdir().unwrap();
        // Refused by itself, and on the way back when the time of a change is up.
        for on_trial in [false, true] {
            let (mut a, time) = if on_trial {
                let mut a = dell(dir.path());
                let time = clock(&mut a);
                a.choose("card:spk");
                a.set_output("card:tv");
                (a, time)
            } else {
                back_on_hdmi(dir.path())
            };
            a.pw.broken = true;
            time.pass(&mut a, CONFIRM);
            a.refresh().unwrap();
            assert_eq!(in_use(&a), ["card:tv"]);
            a.pw.read_fails = true;
            assert!(a.refresh().is_err());
            let reads = reads_in_a_minute(&mut a, &time);
            assert!((1..=RETRY.len() as u32).contains(&reads), "{reads}");
            (a.pw.broken, a.pw.read_fails) = (false, false);
            time.pass(&mut a, RETRY[RETRY.len() - 1]);
            assert_eq!(in_use(&a), ["card:spk"], "on trial: {on_trial}");
        }
    }

    #[test]
    fn a_default_that_is_all_there_is_after_a_refused_switch_is_left_alone() {
        let dir = tempfile::tempdir().unwrap();
        let (mut a, time) = back_on_hdmi(dir.path());
        a.pw.refuse = 1;
        a.refresh().unwrap();
        // No output can be used any more, and the sound is still on one of them.
        for profile in &mut a.pw.card.as_mut().unwrap().profiles {
            profile.ports.iter_mut().for_each(|p| p.2 = Avail::No);
        }
        a.pw.sync_card();
        a.refresh().unwrap();
        assert_eq!(in_use(&a), ["card:tv"]);
        assert_eq!(reads_in_a_minute(&mut a, &time), 0);
    }

    #[test]
    fn a_switch_that_is_undone_at_once_is_made_again_only_after_a_wait() {
        let dir = tempfile::tempdir().unwrap();
        let (mut a, time) = back_on_hdmi(dir.path());
        a.refresh().unwrap();
        assert_eq!(a.pw.moves, 2, "the profile and the default");
        // It is there: read, and then undone.
        a.refresh().unwrap();
        card_comes_back(&mut a, "hdmi", "tv");
        a.refresh().unwrap();
        assert_eq!(a.pw.moves, 2, "not before its wait is over");
        time.pass(&mut a, RETRY[0]);
        assert_eq!(in_use(&a), ["card:spk"]);
    }

    #[test]
    fn another_output_sounds_while_the_wanted_one_waits_for_its_next_try() {
        let dir = tempfile::tempdir().unwrap();
        let mut a = with_choice(dell_pw(Some("spk-node")), dir.path());
        let time = clock(&mut a);
        // The TV is the table's pick and cannot be used: its next try is due in a moment.
        a.refresh().unwrap();
        assert_eq!(in_use(&a), ["spk"]);
        a.pw.default = None;
        a.refresh().unwrap();
        assert_eq!(in_use(&a), ["spk"], "not silent until then");
        time.pass(&mut a, Duration::from_secs(600));
        assert_eq!(a.arm(), None);
    }

    #[test]
    fn a_keep_that_fails_while_it_goes_back_does_not_stop_the_way_back() {
        let dir = tempfile::tempdir().unwrap();
        let mut a = dell(dir.path());
        let time = clock(&mut a);
        a.set_output("card:tv");
        a.pw.refuse = 1;
        assert_eq!(a.revert_output(false), Status::Failed);
        // A folder where the file belongs: the save fails.
        let file = dir.path().join("outputs.toml");
        let _ = std::fs::remove_file(&file);
        std::fs::create_dir_all(file.join("x")).unwrap();
        assert_eq!(a.keep_output(), Status::Failed);
        time.pass(&mut a, RETRY[0]);
        assert_eq!(in_use(&a), ["card:spk"], "not only when the time is up");
        assert_eq!(a.take_ended(), Some(Ended::Reverted), "the first reason");
    }

    #[test]
    fn nothing_else_can_be_chosen_while_a_change_goes_back() {
        let dir = tempfile::tempdir().unwrap();
        let mut a = with_headphones(dir.path(), "spk");
        let time = clock(&mut a);
        a.choose("card:spk");
        a.set_output("card:tv");
        a.pw.refuse = 1;
        assert_eq!(a.revert_output(false), Status::Failed);
        let moves = a.pw.moves;
        for id in ["card:hp", "card:tv", "card:spk"] {
            assert_eq!(a.set_output(id), Status::Busy, "{id}");
        }
        assert_eq!(a.reset_choice(), Status::Busy);
        assert_eq!(a.pw.moves, moves);
        time.pass(&mut a, RETRY[0]);
        assert_eq!(a.take_ended(), Some(Ended::Reverted));
        assert_eq!(in_use(&a), ["card:spk"]);
        assert_eq!(a.set_output("card:hp"), Status::Ok);
    }

    #[test]
    fn asked_again_a_refused_way_back_is_tried_at_once() {
        let dir = tempfile::tempdir().unwrap();
        let mut a = dell(dir.path());
        let _time = clock(&mut a);
        a.set_output("card:tv");
        a.pw.refuse = 1;
        assert_eq!(a.revert_output(false), Status::Failed);
        assert_eq!(a.revert_output(false), Status::Ok);
        assert_eq!(in_use(&a), ["card:spk"]);
    }

    #[test]
    fn choosing_the_output_in_use_begins_its_tries_again() {
        let dir = tempfile::tempdir().unwrap();
        for chosen in [false, true] {
            let (mut a, time) = back_on_hdmi(dir.path());
            let undo = |a: &mut Audio<FakePipeWire>| {
                card_comes_back(a, "hdmi", "tv");
                a.refresh().unwrap();
                time.pass(a, Duration::from_millis(500));
            };
            (0..150).for_each(|_| undo(&mut a));
            assert_eq!(in_use(&a), ["card:tv"], "given up");
            // Something else puts it there, for a moment.
            card_comes_back(&mut a, "analog", "spk");
            a.refresh().unwrap();
            if chosen {
                assert_eq!(a.set_output("card:spk"), Status::Ok);
            }
            undo(&mut a);
            assert_eq!(in_use(&a) == ["card:spk"], chosen);
        }
    }

    // --- RUY-1626 round 4: the sound ends on the output it belongs on ---

    /// An output on a card of its own, in use whenever its sink is the default.
    fn alone(id: &str, kind: OutKind, available: Avail) -> Output {
        let card = id.to_owned();
        let id = format!("{card}:port");
        Output {
            card,
            port: "port".to_owned(),
            ..out(&id, kind, available, Some(&id))
        }
    }

    fn tv() -> Output {
        alone("tv", OutKind::Hdmi, Avail::Yes)
    }

    fn speaker() -> Output {
        alone("spk", OutKind::Speaker, Avail::Unknown)
    }

    fn usb() -> Output {
        alone("usb", OutKind::Usb, Avail::Yes)
    }

    fn graph(outputs: &[Output]) -> (Vec<Sink>, Vec<Output>) {
        let sinks = outputs.iter().map(|o| headset(&o.id, Kind::Analog));
        (sinks.collect(), outputs.to_vec())
    }

    /// These outputs are there now, and WirePlumber made this one the default.
    fn there(a: &mut Audio<FakePipeWire>, outputs: &[Output], default: Option<&Output>) {
        let (sinks, outputs) = graph(outputs);
        (a.pw.sinks, a.pw.outputs) = (sinks, Some(outputs));
        a.pw.default = default.map(|o| o.id.clone());
        a.refresh().unwrap();
    }

    #[test]
    fn a_headset_pulled_many_times_always_gives_the_sound_back() {
        // Ten minutes on the headset each time, and ten minutes or a moment on the speaker.
        for on_speaker in [Duration::from_secs(600), Duration::from_secs(5)] {
            let mut a = Audio::new(FakePipeWire::new(), Store::in_memory()).unwrap();
            let time = clock(&mut a);
            there(&mut a, &[tv(), speaker()], Some(&speaker()));
            a.choose("spk:port");
            for i in 0..12 {
                there(&mut a, &[tv(), speaker(), usb()], Some(&speaker()));
                assert_eq!(in_use(&a), ["usb:port"], "{i}");
                time.pass(&mut a, Duration::from_secs(600));
                there(&mut a, &[tv(), speaker()], Some(&tv()));
                assert_eq!(in_use(&a), ["spk:port"], "pull {i}, {on_speaker:?}");
                time.pass(&mut a, on_speaker);
            }
        }
    }

    #[test]
    fn a_saved_output_that_appears_during_a_switch_is_used() {
        let mut a = Audio::new(FakePipeWire::new(), Store::in_memory()).unwrap();
        let time = clock(&mut a);
        a.choice.saved = Some("spk:port".to_owned());
        a.choice.rejected = ["tv:port".to_owned()].into();
        a.choice.silent = a.choice.rejected.clone();
        a.pw.meanwhile = Some(graph(&[tv(), speaker()]));
        there(&mut a, &[tv()], None);
        assert_eq!(in_use(&a), ["tv:port"], "all there was");
        time.pass(&mut a, RETRY[0]);
        assert_eq!(in_use(&a), ["spk:port"], "without another event");
        assert_eq!(a.arm(), None);
    }

    #[test]
    fn an_output_that_was_given_up_and_appears_during_a_switch_is_tried_again() {
        let mut a = Audio::new(FakePipeWire::new(), Store::in_memory()).unwrap();
        let time = clock(&mut a);
        there(&mut a, &[tv(), speaker()], Some(&speaker()));
        a.choose("spk:port");
        a.pw.broken = true;
        there(&mut a, &[tv(), speaker()], Some(&tv()));
        time.pass(&mut a, Duration::from_secs(600));
        a.pw.broken = false;
        a.refresh().unwrap();
        assert_eq!(in_use(&a), ["tv:port"], "given up");
        // Its card goes as a headset comes, and is back during the switch to that.
        a.pw.meanwhile = Some(graph(&[tv(), speaker(), usb()]));
        there(&mut a, &[tv(), usb()], Some(&tv()));
        time.pass(&mut a, RETRY[0]);
        assert_eq!(in_use(&a), ["spk:port"]);
    }

    /// All cards are away for a moment while the TV stands in for the saved speaker or headset.
    /// A headset that had the sound keeps it, also when the cards go one after the other.
    #[test]
    fn a_saved_output_that_comes_with_its_stand_in_is_used() {
        for saved in [speaker(), usb()] {
            let mut a = Audio::new(FakePipeWire::new(), Store::in_memory()).unwrap();
            let _time = clock(&mut a);
            there(&mut a, &[tv(), saved.clone()], Some(&saved));
            a.choose(&saved.id);
            // Unplugged, its card still there.
            let mut off = saved.clone();
            off.available = Avail::No;
            there(&mut a, &[tv(), off], Some(&tv()));
            assert_eq!(in_use(&a), ["tv:port"]);
            there(&mut a, &[], None);
            there(&mut a, &[tv(), saved.clone()], Some(&tv()));
            assert_eq!(in_use(&a), [saved.id]);
        }
        let mut a = Audio::new(FakePipeWire::new(), Store::in_memory()).unwrap();
        there(&mut a, &[speaker()], Some(&speaker()));
        a.choose("spk:port");
        there(&mut a, &[speaker(), usb()], Some(&speaker()));
        there(&mut a, &[usb()], Some(&usb()));
        there(&mut a, &[], None);
        there(&mut a, &[speaker(), usb()], Some(&speaker()));
        assert_eq!(in_use(&a), ["usb:port"]);
    }

    #[test]
    fn a_default_moved_to_an_unplugged_output_is_not_taken_over() {
        let mut a = Audio::new(FakePipeWire::new(), Store::in_memory()).unwrap();
        let mut off = tv();
        off.available = Avail::No;
        there(&mut a, &[speaker(), off.clone()], Some(&speaker()));
        there(&mut a, &[speaker(), off.clone()], Some(&off));
        assert_eq!(in_use(&a), ["spk:port"]);
    }

    /// Outputs come and go, also during a switch, switches are refused or undone, reads fail and
    /// the player chooses. Fewer tries are spoilt in a whole run than one output has, so whatever
    /// happened the sound ends where it belongs, with no event after the last one.
    #[test]
    fn after_any_events_the_sound_is_where_it_belongs() {
        let mut wrong = BTreeMap::<String, Vec<u64>>::new();
        for run in 1..=3000u64 {
            let mut seed = run.wrapping_mul(0x9E37_79B9_7F4A_7C15);
            let mut random = move |below: usize| {
                seed ^= seed << 13;
                seed ^= seed >> 7;
                seed ^= seed << 17;
                (seed >> 11) as usize % below
            };
            // The TV and the speaker on one card in every other run.
            let mut all = [tv(), speaker(), usb()];
            for o in all.iter_mut().take(if run % 2 == 0 { 2 } else { 0 }) {
                o.port = std::mem::replace(&mut o.card, "card".to_owned());
                o.id = format!("card:{}", o.port);
                o.node = Some(o.id.clone());
            }
            let some = |random: &mut dyn FnMut(usize) -> usize| {
                let mut outputs = all.to_vec();
                outputs.retain(|_| random(3) > 0);
                for o in &mut outputs {
                    if random(5) == 0 {
                        o.available = Avail::No;
                    }
                }
                outputs
            };
            let ids = all.each_ref().map(|o| o.id.clone());
            let mut a = Audio::new(FakePipeWire::new(), Store::in_memory()).unwrap();
            let time = clock(&mut a);
            a.choice.saved = ids.get(random(4)).cloned();
            (a.pw.sinks, a.pw.outputs) = (Vec::new(), Some(Vec::new()));
            a.pw.default = None;
            let mut spoilt = RETRY.len() - 1;
            for _ in 0..60 {
                match random(10) {
                    0 => a.pw.read_fails = !a.pw.read_fails,
                    1 => {
                        let refuse = random(spoilt + 1);
                        spoilt -= refuse;
                        a.pw.refuse += refuse as u32;
                    }
                    2 => a.pw.meanwhile = Some(graph(&some(&mut random))),
                    3 => _ = a.set_output(&ids[random(3)]),
                    4 => _ = a.keep_output(),
                    5 => _ = a.revert_output(random(2) == 0),
                    6 if spoilt > 0 && !a.pw.sinks.is_empty() => {
                        spoilt -= 1;
                        a.pw.default = Some(a.pw.sinks[random(a.pw.sinks.len())].id.clone());
                    }
                    _ => {
                        let (sinks, outputs) = graph(&some(&mut random));
                        // WirePlumber picks another default when the old one is gone.
                        let gone = |d: &String| !sinks.iter().any(|s| s.id == *d);
                        if a.pw.default.as_ref().is_none_or(gone) {
                            let any = random(sinks.len() + 1);
                            a.pw.default = sinks.get(any).map(|s| s.id.clone());
                        }
                        (a.pw.sinks, a.pw.outputs) = (sinks, Some(outputs));
                    }
                }
                let _ = a.refresh();
                let wait = [10, 400, 3000, 20_000, 90_000][random(5)];
                time.pass(&mut a, Duration::from_millis(wait));
            }
            // A move that is still to come brings no more surprises.
            (a.pw.read_fails, a.pw.refuse, a.pw.meanwhile) = (false, 0, None);
            time.pass(&mut a, Duration::from_secs(600));

            let now = a.pw.outputs.clone().unwrap();
            let live = in_use(&a).first().cloned();
            let saved = a.choice.saved.clone().filter(|s| usable(&now, s));
            if !ids.iter().any(|id| usable(&now, id)) {
                continue;
            }
            let right = match &live {
                None => false,
                Some(id) => {
                    let known = saved.is_none() || saved == live || headset_in(&now, id);
                    known && usable(&now, id) && a.target() == Some(id.as_str())
                }
            };
            if !right || a.trial.is_some() {
                let what = format!("on {live:?}, wanted {:?}, saved {saved:?}", a.wanted);
                wrong.entry(what).or_default().push(run);
            }
        }
        assert!(wrong.is_empty(), "{wrong:#?}");
    }
}
