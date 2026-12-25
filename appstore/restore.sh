#!/bin/bash
# Re-enable a sideloaded channel after a reboot, optionally deploying the store.
#   usage: ./restore.sh [package.zip|name-in-appstore] [device-ip]
# Runs the webview root chain, re-applies the libSecurity patch and re-installs
# the stored package on the device's dev web server (:80).
#
# Env:
#   STORE_ZIP     local zip of appstore/store to deploy (see deploy.sh)
#   WEBVIEW_DIR   path to the webview repo (default ../webview)
#   DEVICE_IP     NowTV/Roku IP (default: config.jsonc device.ip, else SSDP)
set -u
AP=$(cd "$(dirname "$0")" && pwd)
WEBVIEW_DIR=${WEBVIEW_DIR:-$AP/../webview}
DEVNET="python3 $WEBVIEW_DIR/tools/devnet.py"
DEV=${DEVICE_IP:-${2:-}}
[ -n "$DEV" ] || DEV=$($DEVNET device 2>/dev/null || true)
[ -n "$DEV" ] || { echo "no device IP (pass it, set DEVICE_IP, or set device.ip in config.jsonc)"; exit 1; }
APP=$($DEVNET cfg device.launchApp 2>/dev/null || true)
PKG=${1:-}
if [ -n "$PKG" ]; then
  [ -f "$PKG" ] || PKG="$AP/$PKG"
  if [ ! -f "$PKG" ]; then echo "package not found: $1"; exit 1; fi
  echo "== package: $PKG"
fi

for i in $(seq 1 30); do
  [ "$(curl -s -m3 -o /dev/null -w '%{http_code}' http://$DEV:8060/query/device-info)" = 200 ] && break
  sleep 2
done

if [ -n "$APP" ]; then
  echo "== launching channel $APP"
  for n in 1 2 3 4 5; do
    curl -s -m5 -X POST -o /dev/null http://$DEV:8060/launch/$APP
    sleep 4
    [ "$(curl -s -m5 http://$DEV:8060/query/active-app | grep -c $APP)" = 1 ] && break
  done
else
  echo "== device.launchApp is empty: open the target app on the TV now"
fi

cd "$WEBVIEW_DIR" || exit 1
echo "== waiting for dev bridge"
tries=10
[ -n "$APP" ] || tries=30
ok=0
for i in $(seq 1 $tries); do
  out=$(timeout 8 node tools/jsrun.mjs '(function(){return "ping"})()' 3000 2>/dev/null || true)
  if echo "$out" | grep -q '"value":"ping"'; then ok=1; break; fi
  sleep 3
done
[ $ok = 1 ] || { echo "bridge not up"; exit 1; }

echo "== installing harness"
timeout 20 node tools/jsrun.mjs "$(cat exploit/harness.js)" 15000 2>/dev/null | head -c 160; echo

echo "== starting root/patch listener"
TMP=$(mktemp -d /tmp/restore.XXXXXX)
ROOT_LOG=$TMP/root.log
INSTALL_HTML=$TMP/install.html
echo "== log: $ROOT_LOG"
EXTRA=""
[ -n "${STORE_ZIP:-}" ] && EXTRA="$STORE_ZIP:/tmp/own/store.zip"
DEVICE_IP="$DEV" python3 tools/root_patch.py "$AP/patchonly.sh" $EXTRA > "$ROOT_LOG" 2>&1 &
RP=$!
# root_patch keeps listening for the next drop shell.  Free the drop/:5566
# ports when this deploy is done, unless the caller (setup.sh) reuses the listener.
if [ "${KEEP_ROOT_LISTENER:-0}" != 1 ]; then
  trap 'kill "$RP" 2>/dev/null' EXIT INT TERM
fi
sleep 1

echo "== triggering drop shell"
timeout 15 node tools/jsrun.mjs "$(cat exploit/root.js)" 8000 >/dev/null 2>&1

echo "== waiting for patch"
for i in $(seq 1 90); do
  grep -q 'RECON-DONE' "$ROOT_LOG" 2>/dev/null && break
  kill -0 $RP 2>/dev/null || break
  sleep 2
done
tail -20 "$ROOT_LOG"

if [ -n "$PKG" ]; then
echo "== installing package"
curl -s --digest -u rokudev:rokudev -m 120 -H "Expect:" \
  -F "mysubmit=Install" -F "archive=@$PKG" \
  http://$DEV/plugin_install -o "$INSTALL_HTML" -w "http %{http_code}\n"
python3 - "$INSTALL_HTML" <<'PY'
import re, sys
s=open(sys.argv[1],'rb').read().decode('latin1')
s=re.sub(r'<script.*?</script>','',s,flags=re.S)
t=re.sub(r'<[^>]+>',' ',s); t=re.sub(r'\s+',' ',t)
print(t[:500])
PY
fi
