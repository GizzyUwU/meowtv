#!/bin/bash
# Reset the NowTV to its stock (pre-exploit) state through the store's
# self-update API.
#
#   usage: STORE_TOKEN=<token> ./reset.sh [device-ip]
#
# Restores the stock BBC Sounds 581836 package + desc cache and a cleaned BBC
# Sounds persist image (no poc_local / chain markers), wipes the store and
# dev/devlib leftovers, then reboots the device gracefully.
#
# It deliberately leaves /nvram/system.conf.db and /nvram/CSOverride.json
# alone: removing CSOverride.json lets the boot-time plugin sync run, and a
# failed sync drops the device into guided setup (factory reset).  It also
# uses /sbin/reboot (never reboot -f) so init unmounts /nvram cleanly.
set -u
AP=$(cd "$(dirname "$0")" && pwd)
WEBVIEW_DIR=${WEBVIEW_DIR:-$AP/../webview}
DEVNET="python3 $WEBVIEW_DIR/tools/devnet.py"
DEV=${DEVICE_IP:-${1:-}}
[ -n "$DEV" ] || DEV=$($DEVNET device 2>/dev/null || true)
[ -n "$DEV" ] || { echo "no device IP (pass it, set DEVICE_IP, or set device.ip in config.jsonc)"; exit 1; }
TOKEN=${STORE_TOKEN:-}
if [ -z "$TOKEN" ]; then
    log=$(ls -t /tmp/restore.*/root.log 2>/dev/null | head -1 || true)
    if [ -n "$log" ]; then
        TOKEN=$(sed -n 's/^== store UI: .*token: \([0-9a-fA-F][0-9a-fA-F]*\).*/\1/p' "$log" 2>/dev/null | tail -1)
    fi
fi
[ -n "$TOKEN" ] || { echo "set STORE_TOKEN=<store token> (setup.sh prints it)"; exit 1; }
SQ="$AP/../webview/public/sqbuild"
for f in "$SQ/581836-stock.zip" "$SQ/desc-orig.gz"; do
    [ -f "$f" ] || { echo "missing $f"; exit 1; }
done
TMPD=$(mktemp -d /tmp/reset.XXXXXX)
trap 'rm -rf "$TMPD"' EXIT

# Cleaned BBC Sounds persist image: fetch the live image through devweb
# mongoose (if up) and strip poc_local + chain markers offline.
IMG=""
if command -v debugfs >/dev/null 2>&1 &&
   curl -s -m 8 --digest -u rokudev:rokudev \
     "http://$DEV/nvram/plugin_persist/0883cae7ef78325c9aa33a8e288b32533798731a" \
     -o "$TMPD/persist.img" &&
   [ "$(wc -c < "$TMPD/persist.img" 2>/dev/null)" -ge 65536 ]; then
    cp "$TMPD/persist.img" "$TMPD/persist-clean.img"
    for f in poc_local chain.step chain.prev.step; do
        debugfs -w -R "rm $f" "$TMPD/persist-clean.img" >/dev/null 2>&1 || true
    done
    e2fsck -fy "$TMPD/persist-clean.img" >/dev/null 2>&1 || true
    if debugfs -R "ls -l" "$TMPD/persist-clean.img" >/dev/null 2>&1; then
        IMG="$TMPD/persist-clean.img"
    fi
fi
[ -n "$IMG" ] && echo "== cleaned BBC Sounds persist image" ||
    echo "!! no cleaned persist image (devweb down?); poc_local left as-is"

BUNDLE="$TMPD/reset-bundle.zip"
python3 - "$BUNDLE" "$AP/reset-device.sh" "$SQ/581836-stock.zip" \
         "$SQ/desc-orig.gz" "$IMG" <<'PY'
import os, sys, zipfile
out, devsh, stock, desc, img = sys.argv[1:6]
with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
    z.writestr("store.sh",
        "#!/bin/busybox sh\n"
        "/bin/busybox cp -f /tmp/appstore/reset.sh /tmp/reset-run.sh 2>/dev/null\n"
        "exec /bin/busybox sh /tmp/reset-run.sh \"$@\"\n")
    z.write(devsh, "reset.sh")
    z.writestr("www/cgi-bin/api", "#!/bin/sh\nexit 0\n")
    z.writestr("www/index.html", "<html></html>\n")
    z.write(stock, "stock/581836-stock.zip")
    z.write(desc, "stock/desc-orig.gz")
    if img and os.path.exists(img):
        z.write(img, "stock/bbc-persist.img")
print("== reset bundle %s (%d bytes)" % (out, os.path.getsize(out)))
PY

echo "== sending reset to $DEV (store self-update)"
curl -s -m 120 -X POST --data-binary "@$BUNDLE" \
    "http://$DEV:18080/cgi-bin/api/selfupdate?t=$TOKEN"
echo
echo "== device should wipe and reboot; check ECP in ~30s"
