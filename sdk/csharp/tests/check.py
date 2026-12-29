# SPDX-License-Identifier: CC0-1.0
"""What the test of Ruya.cs asks the C side (tests/test-csharp.sh).

check.py bindings <libruya.so>   fails unless Ruya.cs binds every call the library exports, but those left out here
check.py layout <folder>         prints what the C compiler says of the headers' structs, constants and errors
"""
import glob
import os
import re
import subprocess
import sys

SDK = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
# Every header of a part, as check-library.sh takes them: ruya-bus.h is what the parts share.
HEADERS = sorted({os.path.basename(path) for path in glob.glob(os.path.join(SDK, "ruya-*.h"))} - {"ruya-bus.h"})
# The calls Ruya.cs does not bind, on purpose.
LEFT_OUT = {
    "ruya_roms_fd",  # a C# game has the path and Read
}
CONSTANTS = ["RUYA_SAVE_MAX_BYTES", "RUYA_STATE_MAX_BYTES", "RUYA_PICTURE_MAX_BYTES", "RUYA_SAVES_MAX_SLOTS",
             "RUYA_ROMS_MAX_SHA1S", "RUYA_ROMS_MAX_MEMBERS", "RUYA_SAVE", "RUYA_STATE", "RUYA_PLAYERS_MAX",
             "RUYA_PLAYERS_NOT_YET", "RUYA_PLAYERS_CONSOLE", "RUYA_PLAYERS_NO_CONSOLE"]
ERRORS = ["EPERM", "ENOENT", "EIO", "ENOMEM", "EACCES", "EBUSY", "ENODEV", "EISDIR", "EINVAL", "EMFILE", "EFBIG",
          "ENOSPC", "ENOSYS", "EBADMSG", "ENOTSUP", "ECANCELED"]


def bindings(library):
    nm = subprocess.run(["nm", "-D", "--defined-only", library], check=True, capture_output=True, text=True).stdout
    exported = {line.split()[-1].split("@")[0] for line in nm.splitlines()}
    with open(os.path.join(SDK, "csharp", "Ruya.cs"), encoding="utf-8") as f:
        bound = set(re.findall(r"static extern \w+ (ruya_\w+)\(", f.read()))
    problems = [f"{name}: not bound in Ruya.cs (bind it, or list it in check.py)"
                for name in sorted(exported - bound - LEFT_OUT)]
    problems += [f"{name}: bound in Ruya.cs, but the library does not export it" for name in sorted(bound - exported)]
    problems += [f"{name}: left out in check.py, but bound or not exported"
                 for name in sorted(LEFT_OUT & bound | LEFT_OUT - exported)]
    if problems or not bound:
        sys.exit("check.py: " + "; ".join(problems or ["no call found in Ruya.cs"]))
    print(f"check.py: ok, {len(bound)} calls bound, {len(LEFT_OUT)} left out")


def layout(folder):
    compiler = os.environ.get("CC", "cc")
    lines = ["#include <errno.h>", "#include <stddef.h>", "#include <stdio.h>"]
    lines += [f'#include "{header}"' for header in HEADERS]
    lines.append("int main(void) {")
    structs = 0
    for header in HEADERS:
        # The preprocessor drops the comments. No struct of a header holds another brace.
        text = subprocess.run([compiler, "-E", "-P", os.path.join(SDK, header)], check=True, capture_output=True,
                              text=True).stdout
        for body, name in re.findall(r"typedef struct\s*\{([^{}]*)\}\s*(ruya_\w+)\s*;", text):
            structs += 1
            lines.append(f'    printf("struct {name} %zu\\n", sizeof({name}));')
            for declaration in filter(str.strip, body.split(";")):
                for declarator in declaration.split(","):
                    field = re.findall(r"\w+", declarator.split("[")[0])[-1]  # "char name[68]" is name
                    lines.append(f'    printf("field {name} {field} %zu %zu\\n", offsetof({name}, {field}), '
                                 f"sizeof((({name} *)0)->{field}));")
    if not structs:
        sys.exit("check.py: no struct found in the headers")
    lines += [f'    printf("const {name} %lld\\n", (long long){name});' for name in CONSTANTS]
    lines += [f'    printf("errno {name} %d\\n", {name});' for name in ERRORS]
    lines += ['    printf("again %d\\n", EAGAIN);', "    return 0;", "}"]
    source, program = os.path.join(folder, "layout.c"), os.path.join(folder, "layout")
    with open(source, "w", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")
    subprocess.run([compiler, "-std=c11", "-D_GNU_SOURCE", "-Wall", "-Werror", "-I", SDK, "-o", program, source],
                   check=True)
    subprocess.run([program], check=True)


if __name__ == "__main__":
    {"bindings": bindings, "layout": layout}[sys.argv[1]](sys.argv[2])
