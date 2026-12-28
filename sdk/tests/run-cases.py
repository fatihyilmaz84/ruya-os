# SPDX-License-Identifier: CC0-1.0
"""Runs the case files of the save format (api/saves/cases, see its README.md) on ruya-saves.c.

    python3 tests/run-cases.py <api/saves>

Every case is built as a real folder and read by ./case-tool. It also checks that slot.schema.json and
the library agree on every slot.json of the cases, that what the library writes is JSON that Python and
the schema accept with the right SHA-256, and that the guide's ./example leaves its save.
"""
import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile

problems = []


def problem(name, text):
    problems.append(f"{name}: {text}")


def contents(entry):
    """The bytes of a file of a case."""
    if "hex" in entry:
        return bytes.fromhex(entry["hex"])
    data = (entry["text"] if "text" in entry else json.dumps(entry["json"])).encode("utf-8")
    return data.ljust(entry.get("pad_to", 0))


def build(folder, files):
    os.makedirs(folder)
    for name, entry in files.items():
        path = os.path.join(folder, name)
        if "link" in entry:
            os.symlink(entry["link"], path)
        elif "folder" in entry:
            os.mkdir(path)
        elif "fifo" in entry:
            os.mkfifo(path)
        else:
            with open(path, "wb") as f:
                f.write(contents(entry))


def tool(data_home, *args, stdin=b""):
    """Runs case-tool; its "<key> <value>" lines as a dict."""
    r = subprocess.run(["./case-tool", *args], input=stdin, capture_output=True, timeout=20,
                       env={**os.environ, "XDG_DATA_HOME": data_home})
    if r.returncode != 0:
        raise SystemExit(f"run-cases: case-tool {args} ended with {r.returncode}: {r.stderr.decode()}")
    return dict(line.partition(" ")[::2] for line in r.stdout.decode().splitlines())


def text(got, key):
    return bytes.fromhex(got[key]).decode("utf-8") if key in got else None


def run(case, data_home):
    name, folder = case["name"], os.path.join(data_home, case["kind"] + "s", "main", "slot")
    build(folder if "folder" not in case else os.path.join(data_home, "elsewhere"), case["files"])
    if case.get("folder") == "link":
        os.makedirs(os.path.dirname(folder))
        os.symlink("../../elsewhere", folder)
    got = tool(data_home, "read", case["kind"], *case.get("accepts", []))
    if got["read"] != case["read"]:
        problem(name, f"read says {got['read']}, not {case['read']}")
    if text(got, "data") != case.get("data"):
        problem(name, f"read gives {text(got, 'data')!r}, not {case.get('data')!r}")
    want = case["list"]
    if got["items"] != ("0" if want is None else "1"):
        problem(name, f"list has {got['items']} items")
    elif want is not None:
        item = {k: int(got[k]) for k in ("saved_at", "size", "play_seconds")}
        item.update({k: got[k] == "1" for k in ("damaged", "fits", "auto")})
        item.update({k: text(got, k) for k in ("title", "progress", "compat", "format_id", "picture")})
        if item["picture"]:
            head, item["picture"] = os.path.split(item["picture"])
            if head != folder:
                problem(name, f"the picture is in {head}")
        for key, value in want.items():
            # The library's list has no name of the game: the game knows it. The console's reader has it, and
            # the console's rules for a text.
            if key not in ("game_title", "system", "console_title") and item[key] != value:
                problem(name, f"list says {key} is {item[key]!r}, not {value!r}")
    if "left" in case and sorted(os.listdir(folder)) != sorted(case["left"]):
        problem(name, f"the sweep leaves {sorted(os.listdir(folder))}, not {sorted(case['left'])}")


def breaks(schema, value, root, at=""):
    """What `value` breaks of `schema`: the keywords slot.schema.json uses, and no other."""
    kinds = {"object": dict, "string": str, "integer": int, "boolean": bool}
    for key, rule in schema.items():
        if key in ("$schema", "$id", "$defs", "title", "description", "$comment"):
            continue
        if key == "$ref":
            yield from breaks(root["$defs"][rule.rsplit("/", 1)[1]], value, root, at)
        elif key == "type":
            if not isinstance(value, kinds[rule]) or (rule == "integer" and isinstance(value, bool)):
                yield f"{at}: not {rule}"
                return
        elif key == "const":
            if value != rule:
                yield f"{at}: not {rule}"
        elif key == "minimum":
            if value < rule:
                yield f"{at}: below {rule}"
        elif key == "maximum":
            if value > rule:
                yield f"{at}: above {rule}"
        elif key == "maxProperties":
            if len(value) > rule:
                yield f"{at}: more than {rule} keys"
        elif key == "maxLength":
            if len(value) > rule:
                yield f"{at}: longer than {rule}"
        elif key == "pattern":
            if not re.search(rule, value):
                yield f"{at}: not {rule}"
        elif key == "required":
            yield from (f"{at}: no {k}" for k in rule if k not in value)
        elif key == "properties":
            for k, sub in rule.items():
                if k in value:
                    yield from breaks(sub, value[k], root, f"{at}/{k}")
        else:
            raise SystemExit(f"run-cases: slot.schema.json uses {key}, which this check does not know")


def check_schema(case, schema):
    """A slot.json that is read satisfies the schema, but for a title the reader leaves out."""
    entry = case["files"].get("slot.json", {})
    if "json" not in entry:
        return
    want = case["list"]
    found = [b for b in breaks(schema, entry["json"], schema) if not re.search("/(title|progress): longer", b)]
    whole = want is not None and not want["damaged"] and entry["json"].get("format") == 1
    if whole and found:
        problem(case["name"], f"slot.schema.json refuses it: {found}")


def check_writes(schema, tmp):
    title = 'Quote " back \\ slash, \u00e9\U0001f600'
    sizes = [*range(0, 131), 1000, 16383, 16384, 16385, 100000]
    for size in sizes:
        data = bytes(i * 7 % 256 for i in range(size))
        got = tool(tmp, "write", "save", title, "", "sram", stdin=data)
        folder = os.path.join(tmp, "saves", "rom-8934c031e251c4b3089ded14842e59a816a1a843", "slot")
        with open(os.path.join(folder, "slot.json"), encoding="utf-8") as f:
            slot = json.load(f)
        cur = slot["current"]
        with open(os.path.join(folder, f"data-{cur['n']}"), "rb") as f:
            on_disk = f.read()
        if got["write"] != "ok" or on_disk != data or cur["size"] != size:
            problem(f"a write of {size} bytes", str(got))
        if cur["sha256"] != hashlib.sha256(data).hexdigest():
            problem(f"a write of {size} bytes", "its SHA-256 is wrong")
    for found in breaks(schema, slot, schema):
        problem("what the library writes", found)
    if (cur["title"], cur["progress"], slot["game"], cur["format_id"], slot["previous"]["n"]) != (
            title, title, {"title": title, "system": "chip8"}, "sram", cur["n"] - 1):
        problem("what the library writes", json.dumps(slot))


def main():
    api = sys.argv[1]
    with open(os.path.join(api, "slot.schema.json"), encoding="utf-8") as f:
        schema = json.load(f)
    count = 0
    for name in sorted(os.listdir(os.path.join(api, "cases"))):
        if not name.endswith(".json"):
            continue
        with open(os.path.join(api, "cases", name), encoding="utf-8") as f:
            cases = json.load(f)["cases"]
        for case in cases:
            count += 1
            check_schema(case, schema)
            with tempfile.TemporaryDirectory() as tmp:
                run(case, tmp)
    with tempfile.TemporaryDirectory() as tmp:
        check_writes(schema, tmp)
    with tempfile.TemporaryDirectory() as tmp:
        subprocess.run(["./example"], check=True, env={**os.environ, "XDG_DATA_HOME": tmp})
        if not os.path.exists(os.path.join(tmp, "saves", "main", "slot1", "slot.json")):
            problem("example", "it left no save")
    for p in problems:
        print(f"run-cases: {p}", file=sys.stderr)
    if problems or count == 0:
        raise SystemExit(f"run-cases: {len(problems)} problem(s) in {count} cases")
    print(f"run-cases: {count} cases ok")


main()
