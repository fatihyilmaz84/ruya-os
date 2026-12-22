"""One request to the picture helper ruya-artvet, for vm-artvet-check.sh (ADR-063, RUY-2108), as the caller's
own user: the wire of services/ruya-artvet-wire/src/lib.rs over /run/ruya-artvet.sock. Plain python3 of the
image.

  vm-artvet-probe.py png <side>    a made PNG of <side> x <side> pixels as `flatpak-icon`
  vm-artvet-probe.py svg           an SVG as `flatpak-icon`
  vm-artvet-probe.py line <text>   that request line alone

Prints CONNECT <errno> when the socket refuses the caller; else ANSWER <the first answer>, after `ready` and
the source ANSWER <the second>, then for a WebP BODY <received> of <announced> webp|other <width>x<height>,
and EOF when nothing follows.
"""

import errno
import socket
import struct
import sys
import zlib

SOCKET = "/run/ruya-artvet.sock"
CHUNK = 64 * 1024


def png(side):
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    row = b"\0" + b"".join(bytes((x * 255 // side, 120, 200, 255)) for x in range(side))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", side, side, 8, 6, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(row * side)) + chunk(b"IEND", b""))


def size_of(webp):
    """The size in a lossless WebP's own header (VP8L), 0x0 for anything else."""
    if webp[12:16] != b"VP8L" or len(webp) < 25:
        return "0x0"
    bits = struct.unpack_from("<I", webp, 21)[0]
    return f"{(bits & 0x3FFF) + 1}x{(bits >> 14 & 0x3FFF) + 1}"


def main(role, arg):
    source = png(int(arg)) if role == "png" else b'<svg xmlns="http://www.w3.org/2000/svg"/>' if role == "svg" else b""
    line = arg if role == "line" else f"flatpak-icon {len(source)}"
    s = socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET)
    s.settimeout(40)
    try:
        s.connect(SOCKET)
    except OSError as e:
        print(f"CONNECT {errno.errorcode.get(e.errno, e.errno)}")
        return

    def answer():
        text = s.recv(64).decode("ascii", "replace").rstrip("\n")
        print(f"ANSWER {text}")
        return text

    s.send(line.encode("utf-8") + b"\n")
    if answer() == "ready" and source:
        for at in range(0, len(source), CHUNK):
            s.send(source[at:at + CHUNK])
        words = answer().split(" ")
        if words[:2] == ["ok", "webp"]:
            want, body = int(words[2]), b""
            while len(body) < want:
                message = s.recv(CHUNK)
                if not message:
                    break
                body += message
            kind = "webp" if body[:4] == b"RIFF" and body[8:12] == b"WEBP" else "other"
            print(f"BODY {len(body)} of {want} {kind} {size_of(body)}")
    print("EOF" if not s.recv(CHUNK) else "EXTRA after the end")


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2] if len(sys.argv) > 2 else "")
