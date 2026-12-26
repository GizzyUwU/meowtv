#!/bin/bash
# Deploy the on-device store (and optionally install a package).
#   usage: ./deploy.sh [package.zip]
# Reuses the restore chain: the store bundle is shipped as /tmp/own/store.zip
# and unpacked onto the device by patchonly.sh.
#
# The bundle includes the registry helper (store/tools/reghelper.zip), the TV
# store channel (tools/gizzy-store.zip, built from selector/) and the gated
# BBC Sounds 581836 persistence package (581836-gated.zip + desc-patched.gz),
# so a fresh device gets everything from ./setup.sh -> appstore/deploy.sh and
# a store self-update also refreshes the persistence wrapper.
#   BUNDLE_ONLY=1 ./deploy.sh   build the bundle only, print its path.
set -u
AP=$(cd "$(dirname "$0")" && pwd)
cd "$AP" || exit 1
ZIP=$(mktemp /tmp/store.XXXXXX.zip)
SEL=$(mktemp /tmp/selector.XXXXXX.zip)

# Keep the bundled registry helper current.
"$AP/reghelper.sh" >/dev/null || exit 1

# Refresh the gated BBC Sounds (581836) persistence package with the current
# payloads + patchonly.sh.  patchonly.sh / setup.sh stage it on the device so
# BBC Sounds becomes the PC-free reroot wrapper after the next boot
# (poc_local armed).  build_pkg.py needs the Pak builder in .amp/in; if that
# is missing, fall back to the last built files.
GATED="$AP/../webview/public/sqbuild/581836-gated.zip"
GDSC="$AP/../webview/public/sqbuild/desc-patched.gz"
if [ -f "$AP/../webview/tools/build_pkg.py" ] &&
   [ -f "$AP/../.amp/in/build_pak.py" ]; then
    python3 "$AP/../webview/tools/build_pkg.py" --device "${DEVICE_IP:-}" ||
        echo "!! could not rebuild the gated BBC Sounds package"
fi
if [ -f "$GATED" ]; then
    echo "== persistence package: $GATED"
else
    GATED=""
fi
[ -f "$GDSC" ] || GDSC=""

python3 - "$ZIP" "$AP/store" "$SEL" "$AP/selector" "$GATED" "$GDSC" <<'PY'
import os, sys, zipfile
out, root, selout, selroot, gated, desc = sys.argv[1:7]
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
    for extra in (gated, desc):
        if extra and os.path.exists(extra):
            z.write(extra, os.path.basename(extra))
print("== bundled %s (with tools/gizzy-store.zip + persistence package)" % out)
PY
rm -f "$SEL"

if [ "${BUNDLE_ONLY:-0}" = 1 ]; then
    echo "$ZIP"
    exit 0
fi

STORE_ZIP=$ZIP STORE_GATED=$GATED STORE_DESC=$GDSC exec "$AP/restore.sh" "${1:-}"
