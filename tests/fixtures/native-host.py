#!/usr/bin/python3 -I
# Fake native messaging host for helper.sh. Reads 4-byte little-endian framed JSON from stdin. The first message's
# "mode" says what it does: echo (answer each message), oversize, huge, truncated, truncheader, notjson, zero,
# goodbad (a reply and a bad frame in one write), silent (never answer), exit (end without answering), noread (never read again). It appends one line per event to
# $HERDR_BROWSER_TAB_HOME/native.log: "start <pid> <argv[1]>", "got <mode>".
import json
import os
import struct
import sys
import time

log = os.path.join(os.environ.get("HERDR_BROWSER_TAB_HOME", "/nonexistent"), "native.log")


def note(s):
    with open(log, "a") as f:
        f.write(s + "\n")


def read():
    h = sys.stdin.buffer.read(4)
    if len(h) < 4:
        return None
    n = struct.unpack("<I", h)[0]
    return json.loads(sys.stdin.buffer.read(n))


def send(v):
    b = json.dumps(v).encode()
    sys.stdout.buffer.write(struct.pack("<I", len(b)) + b)
    sys.stdout.buffer.flush()


def raw(b):
    sys.stdout.buffer.write(b)
    sys.stdout.buffer.flush()


note("start %d %s" % (os.getpid(), sys.argv[1] if len(sys.argv) > 1 else "-"))
m = read()
mode = m.get("mode") if isinstance(m, dict) else "echo"
note("got %s" % mode)
if mode == "echo":
    while m is not None:
        send({"echo": m, "origin": sys.argv[1] if len(sys.argv) > 1 else None})
        m = read()
elif mode == "oversize":
    raw(struct.pack("<I", (1 << 20) + 1) + b"{" * 100)
elif mode == "huge":
    raw(b"\xff\xff\xff\xff")
elif mode == "truncated":
    raw(struct.pack("<I", 10) + b'{"a"')
    sys.exit(0)
elif mode == "truncheader":
    raw(b"\x03\x00")
    sys.exit(0)
elif mode == "notjson":
    raw(struct.pack("<I", 1) + b"{")
elif mode == "zero":
    raw(struct.pack("<I", 0))
elif mode == "goodbad":
    b = json.dumps({"echo": m}).encode()
    raw(struct.pack("<I", len(b)) + b + struct.pack("<I", 1) + b"{")
elif mode == "exit":
    sys.exit(0)
if mode in ("oversize", "huge", "notjson", "zero", "goodbad", "silent", "noread"):
    time.sleep(120)
