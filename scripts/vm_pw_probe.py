#!/usr/bin/env python3
"""The shell's PipeWire graph as one line per fact (RUY-1788/1828), shared by the VM checks.

  python3 -I vm_pw_probe.py <pw-dump output> <pid> [<from byte>]

<pw-dump output> is `pw-dump` (one JSON array) or `pw-dump --monitor` (arrays one after the other, the later
ones are updates of earlier objects); <pid> is the pid of a profile's sound server, `ruya-pulse@<user>`'s MainPID
(a client plays through that server, so its streams are the clients of PipeWire whose pipewire.sec.pid is that pid).
The lines:
  streams=<ids>                 the output streams (Stream/Output/Audio) of that sound server's clients
  stream=<id> links=<sinks>     the sinks it is linked to: the profile's lasting one (ruya-game-sound), always
  stream_binary=<id> <application.process.binary>
  stream_state=<id> <state> ran=yes|no
                                its last state (running, idle, suspended; ? when the dump has none), and whether a
                                part of the output that begins at <from byte> or later (default 0) says it was
                                running: a cue's stream is opened early and rests suspended, so only `running` is sound
  output=<id> target=<target.object> parked=yes|no links=<sinks>
                                the server's lasting output (ruya-game-sound.out, ADR-074), no line without one; found
                                as ruya-devices finds it (lasting.rs): by name, the server's pid and no app's mark
  silence=yes|no                whether the permanent null sink ruya-silence exists: where the lasting output plays
                                while it is parked, or without a sound card
  cards=<name:state,...>        every sink but the console's own two, with its state (the sound cards)
vm-session-check.sh (the parking of a frozen app's sound) and vm-kit-check.sh (the app's own cue, AppSfx) read these
lines; a check that wants "the app's stream" matches `stream_binary=` as well, because every app of the profile plays
through the same server.
"""
import json
import sys

SILENCE = "ruya-silence"


def load(path, start=0):
    """The objects of a pw-dump (one array) or a pw-dump --monitor (many) by id. A later chunk updates an earlier
    object; an object the monitor reports as removed (info null) keeps what it had, so a cue that ended inside the
    window is still seen. `ran` is set on an object that was running in a chunk that begins at byte `start` or later."""
    raw = open(path, "rb").read()
    text, first = raw.decode("utf-8", "replace"), len(raw[:start].decode("utf-8", "replace"))
    dec, i, objs = json.JSONDecoder(), 0, {}
    while True:
        while i < len(text) and text[i] in " \r\n\t":
            i += 1
        if i >= len(text):
            break
        try:
            begin = i
            chunk, i = dec.raw_decode(text, i)
        except ValueError:
            break
        for o in chunk if isinstance(chunk, list) else [chunk]:
            if isinstance(o, dict) and "id" in o and not ("info" in o and not o["info"]):
                objs.setdefault(o["id"], {}).update(o)
                if begin >= first and (o.get("info") or {}).get("state") == "running":
                    objs[o["id"]]["ran"] = True
    return list(objs.values())


def props(o):
    return (o.get("info") or {}).get("props") or {}


def facts(objs, pid):
    by = {o.get("id"): o for o in objs}
    clients = {str(o.get("id")) for o in objs if o.get("type") == "PipeWire:Interface:Client" and str(props(o).get("pipewire.sec.pid")) == pid}
    streams = [o.get("id") for o in objs if o.get("type") == "PipeWire:Interface:Node" and props(o).get("media.class") == "Stream/Output/Audio" and str(props(o).get("client.id")) in clients]
    meta = {}
    for o in objs:
        if o.get("type") == "PipeWire:Interface:Metadata" and (o.get("props") or {}).get("metadata.name") == "default":
            for e in o.get("metadata") or []:
                meta[(e.get("subject"), e.get("key"))] = e.get("value")
    name = lambda i: props(by.get(i) or {}).get("node.name", "?")
    links = lambda n: ",".join(sorted({name((l.get("info") or {}).get("input-node-id")) for l in objs if l.get("type") == "PipeWire:Interface:Link" and (l.get("info") or {}).get("output-node-id") == n}))
    lines = ["streams=" + ",".join(str(s) for s in streams)]
    for s in streams:
        lines.append("stream=%s links=%s" % (s, links(s)))
        lines.append("stream_binary=%s %s" % (s, props(by[s]).get("application.process.binary", "?")))
        lines.append("stream_state=%s %s ran=%s" % (s, (by[s].get("info") or {}).get("state", "?"), "yes" if by[s].get("ran") else "no"))
    for o in objs:
        if o.get("type") == "PipeWire:Interface:Node" and props(o).get("node.name") == "ruya-game-sound.out" and str(props(o).get("client.id")) in clients and "pipewire.client.access" not in props(o):
            target = meta.get((o["id"], "target.object"), "")
            target = "null" if target is None else target
            lines.append("output=%s target=%s parked=%s links=%s" % (o["id"], target, "yes" if target == SILENCE else "no", links(o["id"])))
    sinks = [o for o in objs if o.get("type") == "PipeWire:Interface:Node" and props(o).get("media.class") == "Audio/Sink"]
    lines.append("silence=" + ("yes" if any(props(o).get("node.name") == SILENCE for o in sinks) else "no"))
    lines.append("cards=" + ",".join("%s:%s" % (props(o).get("node.name"), (o.get("info") or {}).get("state")) for o in sinks if props(o).get("node.name") not in (SILENCE, "ruya-game-sound")))
    return lines


if __name__ == "__main__":
    objects = load(sys.argv[1], int(sys.argv[3]) if len(sys.argv) > 3 else 0)
    print("\n".join(facts(objects, sys.argv[2])))
    sys.exit(0 if objects else 1)       # 1: no whole dump in the file (yet)
