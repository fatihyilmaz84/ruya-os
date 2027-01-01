//! The one output a profile's games play into (ADR-074), found in a `pw-dump`.
//!
//! Each profile's sound server (`ruya-pulse@<user>.service`) has a sink, [`LASTING_SINK`], and the
//! playback stream behind it, [`LASTING_OUTPUT`], which plays on the console's output. Both have the
//! same name in every profile, and an app can name its own stream so too. What tells them apart is
//! what no app can set: the `pipewire.sec.pid` of their client (PipeWire takes it from the socket)
//! and the mark the server puts on everything its apps make ([`made_by_app`]). All of `ruya-devices`
//! asks here. Pure; `wait_ready` (Linux) runs `pw-dump`.

use std::collections::BTreeSet;

use serde_json::Value;

/// The sink a profile's apps see, one per sound server.
pub const LASTING_SINK: &str = "ruya-game-sound";
/// The stream that plays what the sink got on the console's output.
pub const LASTING_OUTPUT: &str = "ruya-game-sound.out";
/// The permanent null sink: where sound goes while a profile is parked or no output exists.
pub const SILENCE: &str = "ruya-silence";
/// The `default` metadata key WirePlumber links a stream by (a node name or serial).
pub const TARGET_KEY: &str = "target.object";

const CLIENT: &str = "PipeWire:Interface:Client";
const LINK: &str = "PipeWire:Interface:Link";
const METADATA: &str = "PipeWire:Interface:Metadata";
const NODE: &str = "PipeWire:Interface:Node";

/// Whether an app of a profile made the node with these properties: its sound server marks it, and
/// an app can neither set nor take away the mark here. A node without it is the console's own.
pub fn made_by_app(props: &Value) -> bool {
    !props["pipewire.client.access"].is_null()
}

/// A number that pw-dump writes either as a number or as a string.
fn number(v: &Value) -> Option<u64> {
    v.as_u64()
        .or_else(|| v.as_str().and_then(|s| s.parse().ok()))
}

fn of_type<'a>(objects: &'a [Value], kind: &'a str) -> impl Iterator<Item = &'a Value> {
    objects.iter().filter(move |o| o["type"] == kind)
}

/// The process whose connection made the node with these properties. For an app's stream that is its
/// profile's sound server.
pub fn server_of(objects: &[Value], props: &Value) -> Option<u64> {
    let client = number(&props["client.id"])?;
    of_type(objects, CLIENT)
        .find(|o| number(&o["id"]) == Some(client))
        .and_then(|o| number(&o["info"]["props"]["pipewire.sec.pid"]))
}

/// The console's own nodes of this name: (node id, pid of its server).
fn lasting_nodes<'a>(objects: &'a [Value], name: &'a str) -> impl Iterator<Item = (u64, u64)> + 'a {
    of_type(objects, NODE).filter_map(move |o| {
        let props = &o["info"]["props"];
        let own = props["node.name"] == name && !made_by_app(props);
        own.then(|| Some((number(&o["id"])?, server_of(objects, props)?)))?
    })
}

/// The [`LASTING_SINK`] or [`LASTING_OUTPUT`] of the sound server `pid`.
pub fn lasting_node(objects: &[Value], name: &str, pid: u64) -> Option<u64> {
    lasting_nodes(objects, name)
        .find(|(_, server)| *server == pid)
        .map(|(node, _)| node)
}

/// Whether a lasting output is parked: its target in the `default` metadata is [`SILENCE`].
pub fn is_parked(objects: &[Value], output: u64) -> bool {
    of_type(objects, METADATA)
        .filter(|o| o["props"]["metadata.name"] == "default")
        .flat_map(|o| o["metadata"].as_array().into_iter().flatten())
        .any(|e| {
            number(&e["subject"]) == Some(output) && e["key"] == TARGET_KEY && e["value"] == SILENCE
        })
}

/// The sound servers whose lasting output is parked.
pub fn parked_servers(objects: &[Value]) -> BTreeSet<u64> {
    lasting_nodes(objects, LASTING_OUTPUT)
        .filter(|(node, _)| is_parked(objects, *node))
        .map(|(_, server)| server)
        .collect()
}

/// Whether an app of the sound server `pid` would be heard: the sink is in the graph, and its output
/// is linked, which only WirePlumber does. `Err` says what is missing.
pub fn ready(objects: &[Value], pid: u64) -> Result<(), String> {
    lasting_node(objects, LASTING_SINK, pid)
        .ok_or_else(|| format!("{LASTING_SINK} of pid {pid} is not in the graph"))?;
    let output = lasting_node(objects, LASTING_OUTPUT, pid)
        .ok_or_else(|| format!("{LASTING_OUTPUT} of pid {pid} is not in the graph"))?;
    of_type(objects, LINK)
        .any(|o| number(&o["info"]["output-node-id"]) == Some(output))
        .then_some(())
        .ok_or_else(|| {
            format!("{LASTING_OUTPUT} of pid {pid} is not linked (does WirePlumber run?)")
        })
}

/// Waits until [`ready`], at most 4 s: `ruya-devices --sound-ready`, in `ruya-pulse@.service`.
#[cfg(target_os = "linux")]
pub fn wait_ready(pid: u64) -> Result<(), String> {
    use std::time::{Duration, Instant};
    let until = Instant::now() + Duration::from_secs(4);
    loop {
        let answer = crate::pipewire::run("pw-dump", &[])
            .and_then(|dump| crate::pipewire::objects_of(&dump))
            .and_then(|objects| ready(&objects, pid));
        if answer.is_ok() || Instant::now() >= until {
            return answer;
        }
        std::thread::sleep(Duration::from_millis(100));
    }
}

/// Parts of a `pw-dump` for the tests of this crate.
#[cfg(test)]
pub(crate) mod testing {
    use super::*;

    /// The properties a profile's sound server gives what its apps make.
    pub const MARK: &str = r#","pipewire.client.access":"ruya-profile""#;

    pub fn client(id: u64, pid: u64) -> String {
        format!(
            r#"{{"id":{id},"type":"{CLIENT}","info":{{"props":{{"pipewire.sec.pid":{pid}}}}}}}"#
        )
    }

    /// A node of `client`; `extra` is more properties (`,"key":"value"`).
    pub fn node(id: u64, client: u64, class: &str, name: &str, extra: &str) -> String {
        format!(
            r#"{{"id":{id},"type":"{NODE}","info":{{"state":"running","props":{{"media.class":"{class}","node.name":"{name}","client.id":{client}{extra}}}}}}}"#
        )
    }

    /// An app's playback stream.
    pub fn app_stream(id: u64, client: u64, name: &str) -> String {
        node(id, client, "Stream/Output/Audio", name, MARK)
    }

    /// What a profile's sound server `pid` has in the graph: client, sink (+1) and output (+2).
    pub fn server(client_id: u64, pid: u64) -> Vec<String> {
        vec![
            client(client_id, pid),
            node(client_id + 1, client_id, "Audio/Sink", LASTING_SINK, ""),
            node(
                client_id + 2,
                client_id,
                "Stream/Output/Audio/Internal",
                LASTING_OUTPUT,
                "",
            ),
        ]
    }

    /// The `default` metadata with these targets (`None`: a key whose value is null).
    pub fn targets(entries: &[(u64, Option<&str>)]) -> String {
        let entries: Vec<String> = entries
            .iter()
            .map(|(node, target)| {
                let value = target.map_or("null".to_owned(), |t| format!("\"{t}\""));
                format!(
                    r#"{{"subject":{node},"key":"{TARGET_KEY}","type":"Spa:String","value":{value}}}"#
                )
            })
            .collect();
        format!(
            r#"{{"id":30,"type":"{METADATA}","props":{{"metadata.name":"default"}},"metadata":[{}]}}"#,
            entries.join(",")
        )
    }

    pub fn link(id: u64, from: u64, to: u64) -> String {
        format!(
            r#"{{"id":{id},"type":"{LINK}","info":{{"output-node-id":{from},"input-node-id":{to}}}}}"#
        )
    }

    pub fn dump(parts: &[String]) -> String {
        format!("[{}]", parts.join(","))
    }
}

#[cfg(test)]
mod tests {
    use super::testing::*;
    use super::*;

    fn objects(parts: &[String]) -> Vec<Value> {
        serde_json::from_str(&dump(parts)).unwrap()
    }

    /// Two profiles (pids 900 and 901), and apps of the first that name their streams as the
    /// lasting nodes, listed first.
    fn two_profiles() -> Vec<String> {
        let mut parts = vec![
            app_stream(10, 50, LASTING_OUTPUT),
            app_stream(11, 50, LASTING_SINK),
        ];
        parts.extend(server(50, 900));
        parts.extend(server(60, 901));
        parts
    }

    #[test]
    fn a_lasting_node_is_found_by_name_and_server_and_never_an_apps_forgery() {
        let objects = objects(&two_profiles());
        assert_eq!(lasting_node(&objects, LASTING_SINK, 900), Some(51));
        assert_eq!(lasting_node(&objects, LASTING_OUTPUT, 900), Some(52));
        assert_eq!(lasting_node(&objects, LASTING_OUTPUT, 901), Some(62));
        assert_eq!(lasting_node(&objects, LASTING_OUTPUT, 902), None);
    }

    #[test]
    fn a_server_whose_only_lasting_output_is_an_apps_has_none() {
        let objects = objects(&[client(50, 900), app_stream(10, 50, LASTING_OUTPUT)]);
        assert_eq!(lasting_node(&objects, LASTING_OUTPUT, 900), None);
    }

    #[test]
    fn a_server_is_parked_by_the_target_of_its_own_output() {
        let parked = |targets_: &[(u64, Option<&str>)]| {
            let mut parts = two_profiles();
            parts.push(targets(targets_));
            parked_servers(&objects(&parts))
        };
        assert_eq!(parked(&[(52, Some(SILENCE))]), BTreeSet::from([900]));
        assert!(parked(&[(52, None), (62, Some("alsa_output.card"))]).is_empty());
        // An app's own stream parks nobody, whatever it is called.
        assert!(parked(&[(10, Some(SILENCE))]).is_empty());
    }

    #[test]
    fn ready_means_the_sink_is_there_and_its_output_is_linked() {
        let missing = |parts: &[String]| ready(&objects(parts), 900).unwrap_err();
        let all = server(50, 900);
        assert!(missing(&[]).starts_with("ruya-game-sound of pid 900"));
        assert!(missing(&all[..2]).starts_with("ruya-game-sound.out of pid 900"));
        assert!(missing(&all).contains("is not linked"));
        let with = |from: u64| [all.clone(), vec![link(70, from, 40)]].concat();
        assert!(missing(&with(51)).contains("is not linked"));
        assert_eq!(ready(&objects(&with(52)), 900), Ok(()));
    }
}
