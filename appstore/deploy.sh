#!/bin/bash
# Deploy the on-device store (and optionally install a package).
#   usage: ./deploy.sh [package.zip]
# Reuses the restore chain: the store bundle is shipped as /tmp/own/store.zip
# and unpacked onto the device by patchonly.sh.
#
# The bundle includes the registry helper (store/tools/reghelper.zip) and the
# TV store channel (tools/gizzy-store.zip, built from selector/), so a fresh
# device gets both from ./setup.sh -> appstore/deploy.sh.
#   BUNDLE_ONLY=1 ./deploy.sh   build the bundle only, print its path.
set -u
AP=$(cd "$(dirname "$0")" && pwd)
cd "$AP" || exit 1
ZIP=$(mktemp /tmp/store.XXXXXX.zip)
SEL=$(mktemp /tmp/selector.XXXXXX.zip)

# Keep the bundled registry helper current.
"$AP/reghelper.sh" >/dev/null || exit 1

python3 - "$ZIP" "$AP/store" "$SEL" "$AP/selector" <<'PY'
import os, sys, zipfile
out, root, selout, selroot = sys.argv[1:5]
with zipfile.ZipFile(selout, "w", zipfile.ZIP_DEFLATED) as z:
    for dp, dn, fn in os.walk(selroot):
        dn.sort()
        rel = os.path.relpath(dp, selroot)
        if rel != ".":
            zi = zipfile.ZipInfo(rel + "/", (2020, 1, 1, 0, 0, 0))
            z.writestr(zi, b"")  # Roku's unzip needs explicit dirs
        for f in sorted(fn):
            p = os.path.join(dp, f)
            z.write(p, os.path.relpath(p, selroot))
with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
    for dp, dn, fn in os.walk(root):
        dn.sort()
        for f in sorted(fn):
            p = os.path.join(dp, f)
            z.write(p, os.path.relpath(p, root))
    z.write(selout, "tools/gizzy-store.zip")
print("== bundled %s (with tools/gizzy-store.zip)" % out)
PY
rm -f "$SEL"

if [ "${BUNDLE_ONLY:-0}" = 1 ]; then
    echo "$ZIP"
    exit 0
fi
STORE_ZIP=$ZIP exec "$AP/restore.sh" "${1:-}"
