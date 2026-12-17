#!/usr/bin/env python3
"""The shell's PipeWire graph as one line per fact (RUY-1788/1828), shared by the VM checks.

  python3 -I vm_pw_probe.py <pw-dump output> <pid>

<pw-dump output> is `pw-dump` (one JSON array) or `pw-dump --monitor` (arrays one after the other, the later
ones are updates of earlier objects); <pid> is the pid of a profile's sound server, `ruya-pulse@<user>`'s MainPID
(a client plays through that server, so its streams are the clients of PipeWire whose pipewire.sec.pid is that pid).
The lines:
  streams=<ids>                 the output streams (Stream/Output/Audio) of that sound server's clients
  stream=<id> target=<target.object> parked=yes|no links=<sinks>
  stream_binary=<id> <application.process.binary>
  parked_sink=yes|no            whether the ruya-parked sink exists
  cards=<name:state,...>        every other sink with its state (the sound cards)
vm-session-check.sh (the parking of a frozen app's sound) and vm-kit-check.sh (the app's own cue, AppSfx) read these
lines; a check that wants "the app's stream" matches `stream_binary=` as well, because every app of the profile plays
through the same server.
"""
import json
import sys


def load(path):
    """The objects of a pw-dump (one array) or a pw-dump --monitor (many) by id. A later chunk updates an earlier
    object; an object the monitor reports as removed (info null) keeps what it had, so a cue that ended inside the
    window is still seen."""
    text = open(path, encoding="utf-8").read()
    dec, i, objs = json.JSONDecoder(), 0, {}
    while True:
        while i < len(text) and text[i] in " \r\n\t":
            i += 1
        if i >= len(text):
            break
        try:
            chunk, i = dec.raw_decode(text, i)
        except ValueError:
            break
        for o in chunk if isinstance(chunk, list) else [chunk]:
            if isinstance(o, dict) and "id" in o and not ("info" in o and not o["info"]):
                objs.setdefault(o["id"], {}).update(o)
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
    lines = ["streams=" + ",".join(str(s) for s in streams)]
    for s in streams:
        links = sorted({name((l.get("info") or {}).get("input-node-id")) for l in objs if l.get("type") == "PipeWire:Interface:Link" and (l.get("info") or {}).get("output-node-id") == s})
        lines.append("stream=%s target=%s parked=%s links=%s" % (s, meta.get((s, "target.object"), ""), "yes" if (s, "ruya.parked") in meta else "no", ",".join(links)))
        lines.append("stream_binary=%s %s" % (s, props(by[s]).get("application.process.binary", "?")))
    sinks = [o for o in objs if o.get("type") == "PipeWire:Interface:Node" and props(o).get("media.class") == "Audio/Sink"]
    lines.append("parked_sink=" + ("yes" if any(props(o).get("node.name") == "ruya-parked" for o in sinks) else "no"))
    lines.append("cards=" + ",".join("%s:%s" % (props(o).get("node.name"), (o.get("info") or {}).get("state")) for o in sinks if props(o).get("node.name") != "ruya-parked"))
    return lines


if __name__ == "__main__":
    print("\n".join(facts(load(sys.argv[1]), sys.argv[2])))
