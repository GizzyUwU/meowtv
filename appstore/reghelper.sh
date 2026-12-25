#!/bin/bash
# Build the registry helper channel package (shipped inside the store bundle
# as store/tools/reghelper.zip and installed into devlib on demand).
#   usage: ./reghelper.sh [output.zip]
set -u
AP=$(cd "$(dirname "$0")" && pwd)
OUT=${1:-$AP/store/tools/reghelper.zip}
mkdir -p "$(dirname "$OUT")"

python3 - "$OUT" "$AP/reghelper" <<'PY'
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
