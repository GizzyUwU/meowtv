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

# desc-orig.gz's 581836 record can be older than 581836-stock.zip (e.g. record
# sha 0d481419../sz 1121200 vs the zip's 290d2f84../1146880).  With a
# mismatched desc cache the boot-time plugin sync sees invalid_cache and tries
# to re-download from channels.roku.com; the stick has no RTC and boots at the
# rootfs timestamp (Oct 28 2026), before channels.roku.com's TLS cert is valid
# (notBefore Dec 7 2026), so the download fails and the device drops into
# guided setup.  Patch the record's sha256/sz to the stock zip's (same trick
# build_pkg.py does for the gated package) so the sync keeps the stock zip
# without any network download.
DESC_STOCK="$TMPD/desc-stock.gz"
python3 - "$SQ/581836-stock.zip" "$SQ/desc-orig.gz" "$DESC_STOCK" <<'PY'
import gzip, hashlib, json, os, sys
stock, orig, out = sys.argv[1:4]
sha = hashlib.sha256(open(stock, "rb").read()).hexdigest()
sz = str(os.path.getsize(stock))
raw = gzip.open(orig, "rb").read().decode()
def find_rec(obj):
    vals = obj if isinstance(obj, list) else obj.values()
    for v in vals:
        if isinstance(v, dict) and str(v.get("id")) == "581836":
            return v.get("app") if isinstance(v.get("app"), dict) else v
    return None
t = find_rec(json.loads(raw))
if t is None:
    sys.exit("581836 record not found in %s" % orig)
old_sha, old_sz = str(t.get("sha256")), str(t.get("sz"))
if old_sha and old_sha != sha:
    raw = raw.replace('"%s"' % old_sha, '"%s"' % sha, 1)
if old_sz and old_sz != sz:
    i = raw.find('"sz" : "%s"' % old_sz)
    if i >= 0:
        raw = raw[:i] + '"sz" : "%s"' % sz + raw[i + len('"sz" : "%s"' % old_sz):]
got = find_rec(json.loads(raw))
if not got or got.get("sha256") != sha or got.get("sz") != sz:
    sys.exit("stock desc patch did not stick")
with open(out, "wb") as f:
    f.write(gzip.compress(raw.encode()))
print("== stock desc patched: sha256 %s.. sz %s (was %s.. / %s)" % (sha[:8], sz, old_sha[:8], old_sz))
PY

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
         "$DESC_STOCK" "$IMG" <<'PY'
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
