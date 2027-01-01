#!/bin/bash
# Deploy the on-device store (and optionally install a package).
#   usage: ./deploy.sh [package.zip]
# Reuses the restore chain: the store bundle is shipped as /tmp/own/store.zip
# and unpacked onto the device by patchonly.sh.
#
# The bundle includes the registry helper (store/tools/reghelper.zip), the TV
# store channel (tools/gizzy-store.zip, built from selector/), the compressed
# static busybox + patch6 used to bring the store up on boot (busybox.gz,
# patch6.gz) and the persistence/config values selected by config.jsonc:
#   persist_method     persistence.method: bootHook (default) or gated
#   install_appstore   setup.installAppstore (1/0: boot hook runs store setup)
#   bootapp            device.bootApp (reapplied on every boot/root cycle)
#   bootHook:          store/persist_boot/ (hook + onboot action)
#   gated (backup):    also the gated BBC Sounds 581836 package + desc seed
# so a fresh device gets everything from ./setup.sh -> appstore/deploy.sh and
# a store self-update also refreshes the persistence payload.
#   BUNDLE_ONLY=1 ./deploy.sh   build the bundle only, print its path.
set -u
AP=$(cd "$(dirname "$0")" && pwd)
cd "$AP" || exit 1
ZIP=$(mktemp /tmp/store.XXXXXX.zip)
SEL=$(mktemp /tmp/selector.XXXXXX.zip)
CFG=${POC_CONFIG:-$AP/../config.jsonc}
PAYLOAD_BB=$AP/../webview/payloads/busybox
PAYLOAD_PATCH6=$AP/../webview/payloads/patch6.elf

PERSIST_METHOD=${PERSIST_METHOD:-${STORE_PERSIST_METHOD:-}}
if [ -z "$PERSIST_METHOD" ]; then
    PERSIST_METHOD=$(python3 "$AP/../webview/tools/jsonc.py" \
        "$CFG" persistence method 2>/dev/null || true)
fi
case "$PERSIST_METHOD" in
    gated|gatedPackage|bbcSounds|sounds) PERSIST_METHOD=gated ;;
    *) PERSIST_METHOD=bootHook ;;
esac

INSTALL_APPSTORE=$(python3 "$AP/../webview/tools/jsonc.py" \
    "$CFG" setup installAppstore 2>/dev/null || true)
case "$INSTALL_APPSTORE" in
    False|false|0|no|NO|off|OFF) INSTALL_APPSTORE=0 ;;
    *) INSTALL_APPSTORE=1 ;;
esac
BOOT_APP=$(python3 "$AP/../webview/tools/jsonc.py" \
    "$CFG" device bootApp 2>/dev/null || true)
case "$BOOT_APP" in
    *[!A-Za-z0-9_-]*) BOOT_APP="" ;;
esac

# Keep the bundled registry helper current.
"$AP/reghelper.sh" >/dev/null || exit 1

# Backup method (persistence.method="gated"): refresh the gated BBC Sounds
# (581836) package with the current payloads + patchonly.sh.  patchonly.sh /
# setup.sh stage it on the device so BBC Sounds becomes the PC-free reroot
# wrapper after the next boot (poc_local armed).  With the default bootHook
# method the gated package is not built or bundled.
GATED=""
GDSC=""
if [ "$PERSIST_METHOD" = "gated" ]; then
    GATED="$AP/../webview/public/sqbuild/581836-gated.zip"
    GDSC="$AP/../webview/public/sqbuild/desc-patched.gz"
    if [ "${SKIP_BUILD_PKG:-0}" != 1 ] &&
       [ -f "$AP/../webview/tools/build_pkg.py" ] &&
       [ -f "$AP/../webview/tools/build_pak.py" ]; then
        python3 "$AP/../webview/tools/build_pkg.py" --device "${DEVICE_IP:-}" ||
            echo "!! could not rebuild the gated BBC Sounds package"
    fi
    if [ -f "$GATED" ]; then
        echo "== persistence: gated BBC Sounds backup package: $GATED"
    else
        GATED=""
    fi
    [ -f "$GDSC" ] || GDSC=""
else
    echo "== persistence: bootHook (RootKu eval hook; gated BBC Sounds backup not staged)"
fi

python3 - "$ZIP" "$AP/store" "$SEL" "$AP/selector" "$GATED" "$GDSC" \
    "$PERSIST_METHOD" "$INSTALL_APPSTORE" \
    "$BOOT_APP" "$PAYLOAD_BB" "$PAYLOAD_PATCH6" <<'PY'
import gzip, os, sys, zipfile
(out, root, selout, selroot, gated, desc, method,
 install_appstore, bootapp, payload_bb, payload_p6) = sys.argv[1:12]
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
    z.writestr("persist_method", method + "\n")
    z.writestr("install_appstore", str(install_appstore) + "\n")
    z.writestr("bootapp", bootapp)
    for name, path in (("busybox.gz", payload_bb), ("patch6.gz", payload_p6)):
        if path and os.path.exists(path):
            with open(path, "rb") as f:
                z.writestr(name, gzip.compress(f.read(), compresslevel=9, mtime=0))
        else:
            print("!! %s payload missing: %s" % (name, path))
    z.write(selout, "tools/gizzy-store.zip")
    for extra in (gated, desc):
        if extra and os.path.exists(extra):
            z.write(extra, os.path.basename(extra))
print("== bundled %s (method %s; installAppstore=%s; "
      "tools/gizzy-store.zip%s)" % (
          out, method, install_appstore,
          " + gated persistence package" if gated else ""))
PY
rm -f "$SEL"

if [ "${BUNDLE_ONLY:-0}" = 1 ]; then
    echo "$ZIP"
    exit 0
fi

STORE_PERSIST_METHOD=$PERSIST_METHOD STORE_ZIP=$ZIP STORE_GATED=$GATED STORE_DESC=$GDSC \
    exec "$AP/restore.sh" "${1:-}"
