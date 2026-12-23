#!/usr/bin/env python3
"""Reassemble memory-dump chunks posted by exploit/dump-libc.js.

  tools/collect-dump.py [name] [server]

Reads the bridge event log (/__wait?since=0), keeps {type:'dump', name:...}
events and writes /tmp/roku-poc/dumps/<name>.bin.
"""
import json
import os
import sys
import urllib.request

name = sys.argv[1] if len(sys.argv) > 1 else "libc"
server = sys.argv[2] if len(sys.argv) > 2 else "http://127.0.0.1:3002"
outdir = os.environ.get("POC_DUMPS") or "/tmp/roku-poc/dumps"
dst = os.path.join(outdir, name + ".bin")

with urllib.request.urlopen(server + "/__wait?since=0", timeout=30) as r:
    events = json.load(r).get("events") or []

# only the latest dump run
runs = [ev.get("run") for ev in events
        if ev.get("type") == "dump" and ev.get("name") == name and ev.get("run")]
last = runs[-1] if runs else None
if last:
    events = [ev for ev in events if ev.get("run") == last]

os.makedirs(outdir, exist_ok=True)
size, chunks, meta = 0, 0, None
with open(dst, "wb") as f:
    for ev in events:
        if ev.get("type") != "dump" or ev.get("name") != name:
            continue
        if ev.get("done"):
            meta = ev
            continue
        off = int(ev.get("offset", 0))
        data = bytes.fromhex(ev.get("data", ""))
        f.seek(off)
        f.write(data)
        size = max(size, off + len(data))
        chunks += 1

print("%s: %d bytes, %d chunks%s" % (dst, size, chunks,
      "" if not meta else " (done: lbase=0x%x segs=%s)" %
      (meta.get("lbase", 0), meta.get("segs"))))
