"""What the agents of one lead session stored in the prompt cache again, and why (RUY-2293).

    python -I scripts/cache-gaps.py <session folder> [--since "YYYY-MM-DD HH:MM"]
    python -I scripts/cache-gaps.py --self-test

<session folder> is a session's folder in Claude Code's project data (the one with subagents/ in it); --since is local
time and leaves out the calls before it. It only reads, and prints counts and times: no names, paths or log text.

An agent's prompt cache ends 5 minutes after its last use. A call that reads over 20 000 tokens and 30 % less than
the call before it held has lost that much. The loss is put down to the first of: compaction (the log's own marker),
resumed (the call before it used no tool: the agent had ended and was sent on), expired (4 minutes or more apart),
other.
"""
import argparse
import glob
import json
import os
import re
import statistics
import sys
import tempfile
from datetime import datetime, timedelta, timezone

LOST_TOKENS, LOST_SHARE = 20000, 0.3
EXPIRY_S = 240          # calls at least this far apart lost their cache to its age
LONG_WAIT_S = 100       # shorter sleeps are not waits on background work
CACHE_EDGE_S = 270      # a wait that ran longer than this put the cache at risk


def seconds(entry):
    return datetime.fromisoformat(entry["timestamp"].replace("Z", "+00:00")).timestamp()


def asked_wait(command):
    """The seconds a command asked to wait, or None."""
    m = re.search(r"wait-for\.sh\b(?:\s+(?:'[^']*'|\"[^\"]*\"|[^\s'\";|&]+)){2}(?:[ \t]+(\d+))?", command)
    if m:
        return min(int(m[1] or 150), 180)
    m = re.search(r"seq (?:1 )?(\d+)\).*?sleep (\d+)", command, re.S)
    if m:
        return int(m[1]) * int(m[2])
    m = re.search(r"sleep (?:-s(?:econds)? )?(\d{2,})", command, re.I)
    return int(m[1]) if m else None


def read_agent(path):
    """(API calls in order, tool result times by id, times of compaction)."""
    calls, results, compacted, asked_at, current = [], {}, [], None, None
    with open(path, encoding="utf-8") as log:
        for line in log:
            try:
                d = json.loads(line)
            except ValueError:
                continue        # a line still being written
            if "timestamp" not in d:
                continue
            t = seconds(d)
            if d.get("subtype") == "compact_boundary":
                compacted.append(t)
            elif d.get("type") == "user":
                content = d["message"].get("content")
                if isinstance(content, list):
                    for x in content:
                        if isinstance(x, dict) and x.get("type") == "tool_result":
                            results[x["tool_use_id"]] = t
                asked_at = t
            elif d.get("type") == "assistant":
                m = d["message"]
                if m.get("model") == "<synthetic>" or not m.get("usage"):
                    continue
                # One call is several lines with one id.
                if not current or current["id"] != m["id"]:
                    current = dict(id=m["id"], sent=asked_at or t, end=t, tools=[])
                    calls.append(current)
                current["end"], current["usage"] = t, m["usage"]
                current["tools"] += [x for x in m["content"] if isinstance(x, dict) and x.get("type") == "tool_use"]
    return calls, results, compacted


def measure(folder, since):
    out = dict(agents=0, written=0, written_1h=0, expired=[], compaction=[], resumed=[], other=[], waits=[])
    for path in sorted(glob.glob(os.path.join(glob.escape(folder), "subagents", "**", "agent-*.jsonl"), recursive=True)):
        calls, results, compacted = read_agent(path)
        counted = False
        for i, call in enumerate(calls):
            if call["sent"] < since:
                continue
            counted = True
            usage = call["usage"]
            out["written"] += usage.get("cache_creation_input_tokens", 0)
            out["written_1h"] += (usage.get("cache_creation") or {}).get("ephemeral_1h_input_tokens", 0)
            command = " ".join(str(x["input"].get("command", "")) for x in call["tools"])
            done = [results[x["id"]] for x in call["tools"] if x["id"] in results]
            want = asked_wait(command)
            ran = max(done) - call["end"] if done else None
            if want and want >= LONG_WAIT_S and ran is not None:
                out["waits"].append((want, ran))
            if i + 1 == len(calls):
                continue
            after = calls[i + 1]
            held = usage.get("cache_read_input_tokens", 0) + usage.get("cache_creation_input_tokens", 0)
            lost = held - after["usage"].get("cache_read_input_tokens", 0)
            if lost <= LOST_TOKENS or lost <= LOST_SHARE * held:
                continue
            gap = after["sent"] - call["sent"]
            if any(call["sent"] < t <= after["end"] for t in compacted):
                out["compaction"].append(dict(lost=lost))
            elif not done:
                out["resumed"].append(dict(lost=lost))
            elif gap >= EXPIRY_S:
                out["expired"].append(dict(lost=lost, gap=gap, writing=call["end"] - call["sent"], command=ran,
                                           after=after["sent"] - max(done), want=want))
            else:
                out["other"].append(dict(lost=lost))
        out["agents"] += counted
    return out


def million(tokens):
    return f"{tokens / 1e6:.1f} M"


def report(found):
    lines = [f"agents: {found['agents']}",
             f"written to the cache: {million(found['written'])} tokens (1 hour cache: {million(found['written_1h'])})"]
    for key, label in (("expired", "expired caches"), ("compaction", "compaction"),
                       ("resumed", "resumed agents"), ("other", "other losses")):
        lines.append(f"{label}: {len(found[key])}, {million(sum(e['lost'] for e in found[key]))} tokens stored again")
    expired = found["expired"]
    if expired:
        def median(name):
            return f"{statistics.median(e[name] for e in expired) / 60:.1f}"
        lines.append(f"expired, median minutes: between the calls {median('gap')}, writing {median('writing')}, "
                     f"command {median('command')}, after it {median('after')}")
        gaps = [e["gap"] for e in expired]
        lines.append(f"expired, between the calls: under 6 min {sum(g < 360 for g in gaps)}, "
                     f"6 to 8 min {sum(360 <= g < 480 for g in gaps)}, over 8 min {sum(g >= 480 for g in gaps)}")
        lines.append(f"expired, wait asked for: 240 s or less {sum(1 for e in expired if e['want'] and e['want'] <= 240)}, "
                     f"more {sum(1 for e in expired if e['want'] and e['want'] > 240)}, "
                     f"no wait in the command {sum(1 for e in expired if not e['want'])}")
    waits = found["waits"]
    if not waits:
        lines.append(f"waits of {LONG_WAIT_S} s or more: none")
        return lines
    ratios = [ran / want for want, ran in waits]
    over = [(want, ran) for want, ran in waits if ran > CACHE_EDGE_S]
    lines.append(f"waits of {LONG_WAIT_S} s or more: {len(waits)}; ran / asked, median {statistics.median(ratios):.2f}; "
                 f"over 1.3 times {sum(r > 1.3 for r in ratios)}; ran over {CACHE_EDGE_S} s {len(over)}")
    if over:
        lines.append(f"ran over {CACHE_EDGE_S} s, asked>ran (first 20): "
                     + ", ".join(f"{want}>{ran:.0f}" for want, ran in over[:20]))
    return lines


def self_test():
    start = datetime(2026, 1, 2, 12, 0, tzinfo=timezone.utc)

    def stamp(s):
        return (start + timedelta(seconds=s)).isoformat().replace("+00:00", "Z")

    def call(s, name, read, write, command=None):
        content = [{"type": "tool_use", "id": "t" + name, "input": {"command": command}}] if command else []
        usage = {"cache_read_input_tokens": read, "cache_creation_input_tokens": write}
        return {"type": "assistant", "timestamp": stamp(s), "message": {"id": name, "usage": usage, "content": content}}

    def result(s, name):
        return {"type": "user", "timestamp": stamp(s),
                "message": {"content": [{"type": "tool_result", "tool_use_id": "t" + name}]}}

    agent = [
        call(0, "a", 0, 100000, "bash scripts/wait-for.sh out.log 'ALL GREEN' 150"), result(320, "a"),
        # 320 s later nothing is read: expired, 100 000 tokens.
        call(321, "b", 0, 105000, "sleep 10"), result(331, "b"),
        {"type": "system", "subtype": "compact_boundary", "timestamp": stamp(332)},
        call(340, "c", 5000, 30000, "for i in $(seq 1 17); do sleep 10; done"), result(520, "c"),
        call(521, "d", 35000, 2000),
        # No tool before it: the agent ended and was sent on.
        {"type": "user", "timestamp": stamp(2000), "message": {"content": "go on"}},
        call(2001, "e", 0, 40000),
    ]
    old = [call(-7200, "o", 0, 900000, "Start-Sleep -Seconds 240"), result(-6000, "o"), call(-5999, "p", 0, 900000)]
    with tempfile.TemporaryDirectory() as folder:
        os.mkdir(os.path.join(folder, "subagents"))
        for name, entries in (("agent-new", agent), ("agent-old", old)):
            with open(os.path.join(folder, "subagents", name + ".jsonl"), "w", encoding="utf-8") as log:
                log.write("".join(json.dumps(e) + "\n" for e in entries) + '{"cut off')
        got = report(measure(folder, seconds({"timestamp": stamp(-60)})))
        everything = measure(folder, 0)
    want = [
        "agents: 1",
        "written to the cache: 0.3 M tokens (1 hour cache: 0.0 M)",
        "expired caches: 1, 0.1 M tokens stored again",
        "compaction: 1, 0.1 M tokens stored again",
        "resumed agents: 1, 0.0 M tokens stored again",
        "other losses: 0, 0.0 M tokens stored again",
        "expired, median minutes: between the calls 5.3, writing 0.0, command 5.3, after it 0.0",
        "expired, between the calls: under 6 min 1, 6 to 8 min 0, over 8 min 0",
        "expired, wait asked for: 240 s or less 1, more 0, no wait in the command 0",
        "waits of 100 s or more: 2; ran / asked, median 1.60; over 1.3 times 1; ran over 270 s 1",
        "ran over 270 s, asked>ran (first 20): 150>320",
    ]
    problems = [f"want: {w}\n got: {g}" for w, g in zip(want, got) if w != g]
    if len(got) != len(want):
        problems.append(f"{len(got)} lines, want {len(want)}: {got}")
    if everything["agents"] != 2:
        problems.append(f"without --since: {everything['agents']} agents, want 2")
    print("\n".join(problems) if problems else "cache-gaps self-test: ok")
    return 1 if problems else 0


def main():
    parser = argparse.ArgumentParser(description="Prompt cache losses of one session's agents.")
    parser.add_argument("folder", nargs="?", help="the session's folder (with subagents/ in it)")
    parser.add_argument("--since", help='local time, "YYYY-MM-DD HH:MM"')
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        return self_test()
    if not args.folder or not os.path.isdir(os.path.join(args.folder, "subagents")):
        parser.error("give a session folder that has subagents/ in it")
    try:
        since = datetime.fromisoformat(args.since).timestamp() if args.since else 0
    except ValueError:
        parser.error('--since wants "YYYY-MM-DD HH:MM"')
    print("\n".join(report(measure(args.folder, since))))
    return 0


if __name__ == "__main__":
    sys.exit(main())
