#!/bin/bash
# Re-enable a sideloaded channel after a reboot, optionally deploying the store.
#   usage: ./restore.sh [package.zip|name-in-appstore] [device-ip]
# Runs the webview root chain, re-applies the libSecurity patch and re-installs
# the stored package on the device's dev web server (:80).
#
# Success is verified on the device, not by a fixed timeout: the wait loop
# streams root.log as root_patch.py receives it and polls the store daemon
# (:18080), devweb (:80, digest rokudev) and /nvram/appstore/run/*.log.
# A factory-reset chain (patch6 22s -> store setup -> dev-installer flags +
# Application restart -> devweb -> TV channel install) takes ~2-4 min, so the
# old 180s RECON-DONE grep gave up right before the store came up and made
# setup.sh report failure on a working device.  Success = store daemon
# answering AND device setup.sh finished (its final '=== RECON-DONE' line in
# setup.log/root.log) with no channel install failure.
#
# Env:
#   STORE_ZIP     local zip of appstore/store to deploy (see deploy.sh)
#   STORE_PERSIST_METHOD  persistence.method: bootHook (default) or gated
#   STORE_GATED   gated BBC Sounds 581836 persistence package (gated method only)
#   STORE_DESC    matching desc_cache.json.gz for the gated package (optional)
#   WEBVIEW_DIR   path to the webview repo (default ../webview)
#   DEVICE_IP     NowTV/Roku IP (default: config.jsonc device.ip, else SSDP)
#   CHAIN_TIMEOUT max seconds to wait for the on-device chain (default 480)
#   POC_RUN       dir for the last-rootlog pointer (default /tmp/roku-poc)
set -u
AP=$(cd "$(dirname "$0")" && pwd)
WEBVIEW_DIR=${WEBVIEW_DIR:-$AP/../webview}
DEVNET="python3 $WEBVIEW_DIR/tools/devnet.py"
DEV=${DEVICE_IP:-${2:-}}
[ -n "$DEV" ] || DEV=$($DEVNET device 2>/dev/null || true)
[ -n "$DEV" ] || { echo "no device IP (pass it, set DEVICE_IP, or set device.ip in config.jsonc)"; exit 1; }
APP=$($DEVNET cfg device.launchApp 2>/dev/null || true)
PERSIST_METHOD=${STORE_PERSIST_METHOD:-${PERSIST_METHOD:-}}
if [ -z "$PERSIST_METHOD" ]; then
  PERSIST_METHOD=$($DEVNET cfg persistence.method 2>/dev/null || true)
fi
case "$PERSIST_METHOD" in
  gated|gatedPackage|bbcSounds|sounds) PERSIST_METHOD=gated ;;
  *) PERSIST_METHOD=bootHook ;;
esac
export PERSIST_METHOD
PKG=${1:-}
if [ -n "$PKG" ]; then
  [ -f "$PKG" ] || PKG="$AP/$PKG"
  if [ ! -f "$PKG" ]; then echo "package not found: $1"; exit 1; fi
  echo "== package: $PKG"
fi

SPORT=${STORE_PORT:-18080}
POC_RUN=${POC_RUN:-/tmp/roku-poc}
ROOT_LOG=""
STREAM_LOG=""
STREAM_LINES=0
ST_SU=0; ST_INST=0; ST_FAIL=0; ST_DONE=0
# A new restore invalidates the previous run's root-log pointer (setup.sh
# reads it for the store token and persistence status).
[ -d "$POC_RUN" ] && rm -f "$POC_RUN/last-rootlog" 2>/dev/null

store_up() {
  [ "$(curl -s -m 2 -o /dev/null -w '%{http_code}' "http://$DEV:$SPORT/" 2>/dev/null || true)" = 200 ]
}
devweb_up() {
  [ "$(curl -s -m 2 --digest -u rokudev:rokudev -o /dev/null -w '%{http_code}' \
      "http://$DEV/nvram/appstore/run/setup.log" 2>/dev/null || true)" = 200 ]
}
devlog() { # devlog <file>: /nvram/appstore/run/<file> through devweb :80
  curl -s -m 2 --digest -u rokudev:rokudev \
    "http://$DEV/nvram/appstore/run/$1" 2>/dev/null || true
}
flush_log() { # stream new lines of $STREAM_LOG (root.log) as they appear
  [ -n "$STREAM_LOG" ] && [ -f "$STREAM_LOG" ] || return 0
  local cur
  cur=$(wc -l < "$STREAM_LOG" 2>/dev/null || echo 0)
  if [ "$cur" -gt "$STREAM_LINES" ]; then
    sed -n "$((STREAM_LINES + 1)),${cur}p" "$STREAM_LOG" 2>/dev/null | sed 's/^/   | /'
    STREAM_LINES=$cur
  fi
}
setup_runid() { # unique id of the current setup.sh run, from the streamed log
  [ -n "$ROOT_LOG" ] && [ -f "$ROOT_LOG" ] || return 0
  sed -n 's/^== setup run \([0-9A-Za-z_-]*\).*/\1/p' "$ROOT_LOG" 2>/dev/null | head -1
}
probe_device() {
  # ST_SU:   store daemon answers on :$SPORT
  # ST_INST: TV channel install marker seen (progress/report only)
  # ST_FAIL: channel install failed in this run's logs
  # ST_DONE: device setup.sh printed its final '=== RECON-DONE' line
  #
  # root.log is fresh per run (root_patch.py streams the device output into
  # it).  When the root shell stream dies mid-chain (the dev install closes
  # the chain app and tears down the plugin sandbox) the rest is only in
  # devweb's /nvram/appstore/run/setup.log; that file is trusted only when it
  # carries the same '== setup run <id>' marker we saw streamed in root.log
  # (a stale setup.log from an earlier chain/boot has a different id).
  ST_SU=0; ST_INST=0; ST_FAIL=0; ST_DONE=0
  store_up && ST_SU=1
  local ilog="" slog="" rid="" dev_ok=0
  if devweb_up; then
    slog=$(devlog setup.log)
    ilog=$(devlog install.log)
    if [ -z "$ROOT_LOG" ]; then
      # Persisted chain: no PC root log.  setup.log is truncated by
      # patchonly.sh before setup.sh starts and the store daemon only comes
      # up inside setup.sh, so a stale setup.log never pairs with ST_SU.
      dev_ok=1
    else
      rid=$(setup_runid)
      if [ -n "$rid" ]; then
        case "$slog" in *"== setup run $rid"*) dev_ok=1 ;; esac
      fi
    fi
    if [ "$dev_ok" = 1 ]; then
      case "$slog" in
        *'store UI channel installed'*) ST_INST=1 ;;
        *'store UI channel install failed'*) ST_FAIL=1 ;;
      esac
      printf '%s\n' "$slog" | grep -q '^=== RECON-DONE$' 2>/dev/null && ST_DONE=1
      case "$ilog" in
        *'store UI channel installed'*) ST_INST=1 ;;
        *'store UI channel install failed'*) [ "$ST_DONE" = 1 ] && ST_FAIL=1 ;;
      esac
    fi
  fi
  if [ -n "$ROOT_LOG" ] && [ -f "$ROOT_LOG" ]; then
    grep -q 'store UI channel installed' "$ROOT_LOG" 2>/dev/null && ST_INST=1
    grep -q 'store UI channel install failed' "$ROOT_LOG" 2>/dev/null && ST_FAIL=1
    grep -q '^=== RECON-DONE$' "$ROOT_LOG" 2>/dev/null && ST_DONE=1
  fi
  return 0
}
wait_chain() { # [timeout-seconds]: 0 when store daemon up and setup finished
  local timeout=${1:-${CHAIN_TIMEOUT:-480}}
  local start now deadline last_note last_progress last_launch act step sig prev_sig=""
  start=$(date +%s)
  deadline=$(( start + timeout ))
  last_note=$start; last_progress=$start; last_launch=0
  while :; do
    flush_log
    probe_device
    now=$(date +%s)
    sig="$ST_SU/$ST_INST/$ST_DONE/$ST_FAIL"
    [ "$sig" = "$prev_sig" ] || { prev_sig=$sig; last_progress=$now; }
    if [ "$ST_FAIL" = 1 ]; then
      flush_log
      echo "!! device channel install failed (see install.log)"
      return 1
    fi
    if [ "$ST_SU" = 1 ] && [ "$ST_DONE" = 1 ]; then
      flush_log
      return 0
    fi
    if [ "$now" -ge "$deadline" ]; then
      flush_log
      echo "!! device chain did not finish within ${timeout}s (store_up=$ST_SU installed=$ST_INST done=$ST_DONE)"
      return 1
    fi
    # Persisted device: relaunch the wrapper when the chain has not reached
    # the store yet and the device is not showing it (e.g. after the watchdog
    # reboot).  Never relaunch once the store is up: the chain is alive and a
    # second launcher would race the running setup.sh.
    if [ -n "${PERSIST_APPID:-}" ] && [ "$ST_SU" = 0 ] &&
       [ $(( now - last_progress )) -ge 25 ] && [ $(( now - last_launch )) -ge 25 ]; then
      act=$(curl -s -m 3 "http://$DEV:8060/query/active-app" 2>/dev/null |
        sed -n 's:.*<app id="\([^"]*\)".*:\1:p' | head -1 || true)
      if [ -n "$act" ] && [ "$act" != "$PERSIST_APPID" ]; then
        echo "== relaunching channel $PERSIST_APPID (foreground: $act)"
        curl -s -m 8 -o /dev/null -X POST "http://$DEV:8060/launch/$PERSIST_APPID" 2>/dev/null || true
        last_launch=$now
        last_progress=$now
      fi
    fi
    if [ $(( now - last_note )) -ge 30 ]; then
      last_note=$now
      step=""
      if devweb_up; then step=$(devlog steps.log | tail -n 1); fi
      echo "   .. $(( now - start ))s: store_up=$ST_SU installed=$ST_INST done=$ST_DONE${step:+ | $step}"
    fi
    sleep 2
  done
}
store_token() {
  local tok=""
  if devweb_up; then
    tok=$(curl -s -m 3 --digest -u rokudev:rokudev \
      "http://$DEV/nvram/appstore/token" 2>/dev/null | tr -d '\r\n')
  fi
  if [ -z "$tok" ] && [ -n "$ROOT_LOG" ] && [ -f "$ROOT_LOG" ]; then
    tok=$(sed -n 's/^== store UI: .*token: \([0-9a-fA-F]\{16,\}\).*/\1/p' "$ROOT_LOG" 2>/dev/null | tail -1)
  fi
  printf '%s' "$tok"
}
report_failure() {
  if devweb_up; then
    echo "== device setup.log (tail):"
    devlog setup.log | tail -n 20 | sed 's/^/   | /'
    echo "== device install.log (tail):"
    devlog install.log | tail -n 10 | sed 's/^/   | /'
    echo "== device steps.log (tail):"
    devlog steps.log | tail -n 10 | sed 's/^/   | /'
  else
    echo "== device devweb :80 not reachable (chain stopped before devweb)"
  fi
}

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
tries=5
[ -n "$APP" ] || tries=30
ok=0
for i in $(seq 1 $tries); do
  out=$(timeout 8 node tools/jsrun.mjs '(function(){return "ping"})()' 3000 2>/dev/null || true)
  if echo "$out" | grep -q '"value":"ping"'; then ok=1; break; fi
  sleep 3
done
if [ $ok != 1 ]; then
  # A device that already has the persisted gated BBC Sounds package
  # (persist:/poc_local=1) serves its LOCAL poc.html instead of the PC page,
  # so the dev bridge never comes up: the device runs the PC-free chain by
  # itself (patch6 -> setup.sh -> devweb mongoose :80 -> install_store).  Wait
  # for that chain to really finish (store daemon up + setup done) and report
  # its result instead of hanging; relaunch 581836 if the chain has not
  # started or the device rebooted (it occasionally trips the watchdog).
  echo "== no PC dev bridge: device is persisted, waiting for its PC-free chain"
  APPID=${APP:-581836}
  PERSIST_APPID=$APPID
  up=0
  for i in $(seq 1 30); do
    if [ "$(curl -s -m 3 -o /dev/null -w '%{http_code}' \
        "http://$DEV:8060/query/device-info" 2>/dev/null || true)" = 200 ]; then
      up=1; break
    fi
    sleep 2
  done
  if [ $up = 0 ]; then
    echo "== device not answering ECP on $DEV:8060"
    exit 1
  fi
  act=$(curl -s -m 3 "http://$DEV:8060/query/active-app" 2>/dev/null |
    sed -n 's:.*<app id="\([^"]*\)".*:\1:p' | head -1 || true)
  if [ -n "$act" ] && [ "$act" != "$APPID" ]; then
    echo "== launching channel $APPID (foreground: $act)"
    curl -s -m 8 -o /dev/null -X POST "http://$DEV:8060/launch/$APPID" 2>/dev/null || true
  fi
  if wait_chain "${PERSIST_TIMEOUT:-600}"; then
    tok=$(store_token)
    echo "== chain complete: device ran its PC-free chain (persisted BBC Sounds)"
    echo "== store UI: http://$DEV:$SPORT/  token: ${tok:-unknown}"
    if devweb_up; then
      echo "== setup.log (tail):"
      devlog setup.log | tail -n 15 | sed 's/^/   | /'
      echo "== install.log (tail):"
      devlog install.log | tail -n 8 | sed 's/^/   | /'
    fi
    exit 0
  fi
  echo "== device chain did not complete"
  report_failure
  exit 1
fi

echo "== installing harness"
timeout 20 node tools/jsrun.mjs "$(cat exploit/harness.js)" 15000 2>/dev/null | head -c 160; echo

echo "== starting root/patch listener"
TMP=$(mktemp -d /tmp/restore.XXXXXX)
ROOT_LOG=$TMP/root.log
INSTALL_HTML=$TMP/install.html
echo "== log: $ROOT_LOG"
[ -d "$POC_RUN" ] && printf '%s\n' "$ROOT_LOG" > "$POC_RUN/last-rootlog" 2>/dev/null
printf '%s\n' "$PERSIST_METHOD" > "$TMP/persist_method"
echo "== persistence method: $PERSIST_METHOD"
EXTRA="$TMP/persist_method:/tmp/own/persist_method"
[ -n "${STORE_ZIP:-}" ] && EXTRA="$EXTRA $STORE_ZIP:/tmp/own/store.zip"
if [ "$PERSIST_METHOD" = gated ]; then
  [ -n "${STORE_GATED:-}" ] && [ -f "$STORE_GATED" ] &&
    EXTRA="$EXTRA $STORE_GATED:/tmp/own/581836-gated.zip"
  [ -n "${STORE_DESC:-}" ] && [ -f "$STORE_DESC" ] &&
    EXTRA="$EXTRA $STORE_DESC:/tmp/own/desc-patched.gz"
fi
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

echo "== waiting for patch (streaming device output; chain takes ~1-4 min)"
STREAM_LOG=$ROOT_LOG
chain_ok=0
if wait_chain; then chain_ok=1; fi

if [ "$chain_ok" = 1 ]; then
  tok=$(store_token)
  echo "== chain complete: store daemon up on :$SPORT, TV store channel installed"
  echo "== store UI: http://$DEV:$SPORT/  token: ${tok:-unknown}"
else
  echo "== chain FAILED (root log: $ROOT_LOG)"
  report_failure
fi

if [ -n "$PKG" ]; then
  if [ "$chain_ok" != 1 ]; then
    echo "!! skipping package install (chain failed)"
    exit 1
  fi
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
[ "$chain_ok" = 1 ] || exit 1
exit 0
