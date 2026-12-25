#!/bin/bash
# Build the on-TV store channel package (SceneGraph).
#   usage: ./selector.sh [output.zip]
# With STORE_TOKEN (and optional DEVICE_IP) set it also uploads the package to
# the store library, where the web UI or TV channel can open it.
set -u
AP=$(cd "$(dirname "$0")" && pwd)
OUT=${1:-/tmp/gizzy-store.zip}
# Device IP: explicit DEVICE_IP, else config.jsonc device.ip, else SSDP.
DEVICE_IP=${DEVICE_IP:-$(python3 "$AP/../webview/tools/devnet.py" device 2>/dev/null)}

python3 - "$OUT" "$AP/selector" <<'PY'
import os, sys, zipfile
out, root = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
    for dp, dn, fn in os.walk(root):
        dn.sort()
        rel = os.path.relpath(dp, root)
        if rel != ".":
            zi = zipfile.ZipInfo(rel + "/", (2020, 1, 1, 0, 0, 0))
            z.writestr(zi, b"")  # Roku's unzip needs explicit dirs
        for f in sorted(fn):
            p = os.path.join(dp, f)
            z.write(p, os.path.relpath(p, root))
print("== built %s" % out)
PY

if [ -n "${STORE_TOKEN:-}" ]; then
    echo "== uploading to http://$DEVICE_IP:18080/cgi-bin/api/upload"
    curl -s -X POST --data-binary @"$OUT" \
        "http://$DEVICE_IP:18080/cgi-bin/api/upload?name=gizzy-store.zip&t=$STORE_TOKEN"
    echo
fi
