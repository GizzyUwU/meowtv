#!/usr/bin/env bash
# One-shot setup for the Roku/NowTV WebView PoC workspace, driven by
# config.jsonc.
#
#   sudo ./setup.sh [nowtv-ip]  start everything and stay in the foreground
#                               (Ctrl-C stops DNS, webview and root listener)
#   sudo ./setup.sh dns [iface] start ONLY the DNS hijack in the background
#                               (no device needed; dns-stop stops it; picks
#                               iface or prompts when several have an IPv4)
#   sudo ./setup.sh dns-stop
#   sudo ./setup.sh dns-forward [iface]
#                               plain DNS forwarder, no hijack (stock test);
#                               ad blocking still follows network.blockAds
#   sudo ./setup.sh stop
#   sudo ./setup.sh restart [nowtv-ip]
#   sudo ./setup.sh status
#
# The device IP is optional: it comes from the argument, else config.jsonc
# device.ip, else SSDP discovery. Needs root because the DNS hijack listens
# on UDP :53; if not root it re-runs itself through sudo.
#
# config.jsonc:
#   network.hostname        name the device resolves to this PC
#   network.port            public HTTP port site.py listens on (80)
#   network.backendPort     internal webview server port (3002)
#   network.blockAds        block ad/telemetry domains via the DNS server
#                           (true; list in webview/hijack/blocklist.txt)
#   pcIp                    PC LAN address ("" = autodetect via webview/tools/devnet.py)
#   setup.installAppstore   also deploy the appstore repo (needs the device)
#   persistence.method      persistent root: "bootHook" (default) or "gated"
#                           (BBC Sounds backup); see README.md Persistence
#   setup.reboot            false = never prompt for a reboot (or use --no-reboot;
#                           note the device may still have the hostname cached)
#   listeners.externalTerm  root terminal after root (tools/root_patch.py)
#   verboseLogs             extra output here and in the console
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"

usage() {
  cat <<EOF
usage: sudo $0 [-h] [-v] [start|stop|restart|status|dns [iface]|dns-stop|dns-forward [iface]] [nowtv-ip]

  nowtv-ip         optional (argument > config device.ip > SSDP discovery)
  dns [iface]      start only the DNS hijack, in the background (no device);
                   iface is the PC NIC the device reaches (e.g. eno1). Without
                   it you are prompted when several NICs have an IPv4 address.
  dns-stop         stop only the DNS hijack
  dns-forward [iface]
                   swap the hijack for a plain DNS forwarder (stock behavior;
                   ad blocking still follows network.blockAds)
  -h, --help       show this help
  -v, --verbose    verbose output: config, commands and a live DNS log tail
  -n, --no-reboot  skip the reboot prompt (device already up; setup.reboot=false
                   does the same permanently)

examples:
  sudo $0                # resolve the device automatically
  sudo $0 192.168.1.42   # or pass the device IP explicitly
  sudo $0 -v
  sudo $0 -n             # no reboot prompt, continue on the running device
  sudo $0 dns            # prompts for the interface when several are up
  sudo $0 dns eno1       # or name the PC interface the device can reach
  sudo $0 dns-forward
  sudo $0 status
EOF
}

for arg in "$@"; do
  case "$arg" in
    -h|--help) usage; exit 0 ;;
  esac
done

WV="$ROOT/webview"
RUN=/tmp/roku-poc
mkdir -p "$RUN"

cfg() {
  python3 "$WV/tools/jsonc.py" "${POC_CONFIG:-$ROOT/config.jsonc}" "$@"
}

app_running() { # app_running <id>: ECP reports this app as active
  curl -s -m 3 "http://$DEVICE_IP:8060/query/active-app" 2>/dev/null |
    grep -q "id=\"$1\""
}

launch_app() { # launch_app <id>: launch and confirm it stays open, retrying
  local id=$1 attempt i code
  for attempt in 1 2 3; do
    code=$(curl -s -m 5 -o /dev/null -w '%{http_code}' -X POST \
      "http://$DEVICE_IP:8060/launch/$id" 2>/dev/null || true)
    for i in $(seq 1 10); do
      sleep 2
      if app_running "$id"; then
        say "App $id is running"
        return 0
      fi
    done
    say "App $id did not stay open (attempt $attempt, http ${code:-error}) - retrying"
  done
  return 1
}

ecp_info() { # read-only ECP state of the NowTV device
  local info mode dev
  info=$(curl -s -m 3 "http://$DEVICE_IP:8060/query/device-info" 2>/dev/null || true)
  [ -n "$info" ] || { printf 'unreachable'; return; }
  mode=$(printf '%s' "$info" | sed -n 's:.*<ecp-setting-mode>\([^<]*\)</ecp-setting-mode>.*:\1:p')
  dev=$(printf '%s' "$info" | sed -n 's:.*<keyed-developer-id>\([^<]*\)</keyed-developer-id>.*:\1:p')
  printf 'mode=%s developer=%s' "${mode:-?}" "${dev:-none}"
}

PC_IP=""
HOSTNAME_=$(cfg network hostname)
PORT=$(cfg network port)
PORT=${PORT:-80}
BACKEND_PORT=$(cfg network backendPort)
BACKEND_PORT=${BACKEND_PORT:-3002}
case "$(cfg network blockAds)" in
  ''|True|true|1|yes|on) BLOCK_ADS=1 ;;
  *) BLOCK_ADS=0 ;;
esac
DEVICE_IP=""
INSTALL_APPSTORE=$(cfg setup installAppstore)
REBOOT=$(cfg setup reboot)
REBOOT=${REBOOT:-True}
NO_REBOOT=0
EXT_TERM=$(cfg listeners externalTerm enabled)
EXT_PORT=$(cfg listeners externalTerm port)
DROP_PORT=$(cfg listeners drop port)
DROP_PORT=${DROP_PORT:-4466}
ROOT_PORT=$(cfg listeners root port)
ROOT_PORT=${ROOT_PORT:-5566}
ECP_MODE=$(cfg device ecpMode)
DEVMODE=$(cfg device developerMode)
LAUNCH_APP=$(cfg device launchApp)
PERSIST_METHOD=$(cfg persistence method)
case "$PERSIST_METHOD" in
  gated|gatedPackage|bbcSounds|sounds) PERSIST_METHOD=gated ;;
  *) PERSIST_METHOD=bootHook ;;
esac
VERBOSE=$([ "$(cfg verboseLogs)" = "True" ] && echo 1 || echo 0)

# ./setup.sh [-h] [-v] [start|stop|restart|status] [nowtv-ip]
# ./setup.sh dns|dns-forward [iface]
CMD=start
DNS_IFACE=""
POSITIONAL=()
for arg in "$@"; do
  case "$arg" in
    -h|--help) usage; exit 0 ;;
    -v|--verbose) VERBOSE=1 ;;
    -n|--no-reboot) NO_REBOOT=1 ;;
    start|stop|restart|status|dns|dns-stop|dns-forward) CMD=$arg ;;
    -*) echo "unknown option: $arg (try -h)"; exit 1 ;;
    *) POSITIONAL+=("$arg") ;;
  esac
done
if [ "${#POSITIONAL[@]}" -ge 1 ]; then
  case "$CMD" in
    dns|dns-forward) DNS_IFACE=${POSITIONAL[0]} ;;
    *) DEVICE_IP=${POSITIONAL[0]} ;;
  esac
fi

# :53 needs root.  status is read-only, so it runs unprivileged.
if [ "$CMD" != status ] && [ "$(id -u)" != 0 ]; then
  echo "== re-running with sudo (DNS on :53 needs root)"
  exec sudo -E -- "$0" "$@"
fi

resolve_network() {
  # Device IP: argument > config.jsonc device.ip > SSDP discovery.
  # PC IP: config.jsonc pcIp > source IP toward the device > default route.
  # Same order webview/tools/devnet.py implements for every other tool; a
  # retry covers the SSDP answer sometimes arriving late.
  local out pc dev try
  for try in 1 2 3; do
    out=$(python3 "$WV/tools/devnet.py" resolve ${DEVICE_IP:+--device "$DEVICE_IP"} 2>/dev/null || true)
    pc=$(printf '%s\n' "$out" | sed -n 's/^pc=//p')
    dev=$(printf '%s\n' "$out" | sed -n 's/^device=//p')
    [ -n "$pc" ] && [ -n "$dev" ] && break
    sleep 1
  done
  PC_IP=${pc:-}
  [ -n "$DEVICE_IP" ] || DEVICE_IP=${dev:-}
}

iface_ip() { # iface_ip <iface>: IPv4 address of a named interface, or ""
  ip -4 -o addr show dev "$1" up scope global 2>/dev/null |
    awk 'NR==1 { split($4, a, "/"); print a[1] }'
}

list_ifaces() { # lines "iface ipv4" for non-loopback UP interfaces with IPv4
  ip -4 -o addr show up scope global 2>/dev/null |
    awk '{ n=$2; sub(/:$/, "", n); split($4, a, "/"); print n, a[1] }'
}

resolve_dns_ip() {
  # DNS listens on one PC interface: explicit `setup.sh dns <iface>` wins,
  # otherwise prompt when several interfaces have an IPv4 address (the
  # default-route NIC is often not the one the NowTV can reach).
  local iface=${DNS_IFACE:-} name ip idx choice
  local -a names=() ips=()
  if [ -n "$iface" ]; then
    PC_IP=$(iface_ip "$iface")
    [ -n "$PC_IP" ] ||
      { echo "interface '$iface' is not up with an IPv4 address"; exit 1; }
    say "DNS interface: $iface ($PC_IP)"
    return 0
  fi
  while read -r name ip; do
    [ -n "$name" ] || continue
    names+=("$name")
    ips+=("$ip")
  done < <(list_ifaces)
  if [ "${#names[@]}" -eq 0 ]; then
    resolve_network
    [ -n "$PC_IP" ] || { echo "could not detect the PC IP"; exit 1; }
    return 0
  elif [ "${#names[@]}" -eq 1 ]; then
    PC_IP=${ips[0]}
    say "DNS interface: ${names[0]} ($PC_IP)"
    return 0
  elif [ -t 0 ]; then
    say "Choose the PC interface the NowTV can reach (its DNS goes there):"
    idx=1
    for name in "${names[@]}"; do
      printf '   %d) %-12s %s\n' "$idx" "$name" "${ips[$((idx-1))]}"
      idx=$((idx+1))
    done
    while :; do
      printf '   interface [1-%d] (number or name): ' "${#names[@]}"
      read -r choice || exit 1
      [ -z "$choice" ] && choice=1
      if [ "$choice" -ge 1 ] 2>/dev/null &&
         [ "$choice" -le "${#names[@]}" ]; then
        PC_IP=${ips[$((choice-1))]}
        say "DNS interface: ${names[$((choice-1))]} ($PC_IP)"
        return 0
      fi
      for idx in "${!names[@]}"; do
        if [ "${names[$idx]}" = "$choice" ]; then
          PC_IP=${ips[$idx]}
          say "DNS interface: $choice ($PC_IP)"
          return 0
        fi
      done
      echo "   unknown interface: $choice"
    done
  fi
  # Non-interactive: fall back to the old auto-detection.
  resolve_network
  [ -n "$PC_IP" ] || { echo "could not detect the PC IP"; exit 1; }
}

say() { echo "== $*"; }
proc_cmd() { tr '\0' ' ' < "/proc/$1/cmdline" 2>/dev/null; }
proc_alive() { [ -n "$1" ] && [ -d "/proc/$1" ]; }
stop_pidfile() { # stop_pidfile <name>: kill the pidfile process, drop the file
  local pid
  if [ -f "$RUN/$1.pid" ]; then
    pid=$(cat "$RUN/$1.pid" 2>/dev/null || true)
    [ -n "$pid" ] && kill "$pid" 2>/dev/null || true
    rm -f "$RUN/$1.pid"
  fi
}
running() { # running <pidfile> [cmdline-pattern]: pid is alive and is that process
  [ -f "$1" ] || return 1
  local pid; pid=$(cat "$1" 2>/dev/null) || return 1
  proc_alive "$pid" || return 1
  [ -z "${2:-}" ] || case "$(proc_cmd "$pid")" in *"$2"*) return 0 ;; *) return 1 ;; esac
  return 0
}

launch() { # launch <name> <log> <cmd...>
  local name=$1 log=$2
  shift 2
  nohup env PYTHONUNBUFFERED=1 "$@" >>"$log" 2>&1 &
  local pid=$!
  echo "$pid" >"$RUN/$name.pid"
  sleep 1
  if kill -0 "$pid" 2>/dev/null; then
    echo "   $name pid $pid (log $log)"
  else
    echo "   $name FAILED - last output:"
    tail -5 "$log" 2>/dev/null | sed 's/^/   | /'
    return 1
  fi
}

pids_on_port() { # pids_on_port <port> <tcp|udp>
  local port=$1 proto=$2 flag
  [ "$proto" = tcp ] && flag=t || flag=u
  ss -ln"$flag"p 2>/dev/null | grep -E ":$port( |$)" |
    grep -o 'pid=[0-9]*' | cut -d= -f2 | sort -u
}

port_busy() { # port_busy <port> <tcp|udp> on our address / all addresses
  local port=$1 proto=$2 flag
  [ "$proto" = tcp ] && flag=t || flag=u
  ss -ln"$flag" 2>/dev/null |
    grep -E "(\*|0\.0\.0\.0|\[::\]|$PC_IP):$port( |$)" >/dev/null
}

free_port() { # free_port <port> <tcp|udp> - the setup needs these ports
  local port=$1 proto=$2 pid cmd
  for pid in $(pids_on_port "$port" "$proto"); do
    cmd=$(tr '\0' ' ' < "/proc/$pid/cmdline" 2>/dev/null || true)
    case "$cmd" in
      *dnslog.py*|*site.py*|*server.js*|*root_patch.py*)
        echo "   freeing :$port (pid $pid: $cmd)"
        kill "$pid" 2>/dev/null || true
        ;;
    esac
  done
  sleep 0.5
}

is_ancestor() { # is_ancestor <pid>: true if pid is this process or one of its parents
  local p=$$ pp
  [ "$1" = "$p" ] && return 0
  while [ "$p" != 0 ] && [ "$p" != 1 ]; do
    pp=$(awk '{print $4}' "/proc/$p/stat" 2>/dev/null)
    [ -z "$pp" ] && return 1
    [ "$pp" = "$1" ] && return 0
    p=$pp
  done
  return 1
}

kill_matching() { # kill_matching <pkill -f pattern>, never our own process tree
  local pid
  for pid in $(pgrep -f "$1" 2>/dev/null); do
    is_ancestor "$pid" && continue
    kill "$pid" 2>/dev/null || true
  done
}

stop() {
  local f pid
  # KEEP_DNS=1: start() is about to reuse an already-running hijack.
  for f in webview site root dns; do
    [ "${KEEP_DNS:-0}" = 1 ] && [ "$f" = dns ] && continue
    stop_pidfile "$f"
  done
  # orphans from earlier runs/hijack setups (old names included)
  [ "${KEEP_DNS:-0}" = 1 ] || kill_matching "dnslog\.py"
  kill_matching "site\.py"
  kill_matching "bun .*server\.js"
  kill_matching "webview/server\.py"
  kill_matching "root_patch\.py"
  # give them a moment to release :53/:80/:443/:$DROP_PORT/:$ROOT_PORT
  for f in 1 2 3 4 5; do
    if [ "${KEEP_DNS:-0}" = 1 ]; then
      port_busy "$PORT" tcp || port_busy 443 tcp ||
        port_busy "$DROP_PORT" tcp || port_busy "$ROOT_PORT" tcp || break
    else
      port_busy 53 udp || port_busy "$PORT" tcp || port_busy 443 tcp ||
        port_busy "$DROP_PORT" tcp || port_busy "$ROOT_PORT" tcp || break
    fi
    sleep 0.5
  done
  say stopped
}

device_uptime() {
  curl -s -m 2 "http://$DEVICE_IP:8060/query/device-info" 2>/dev/null |
    sed -n 's:.*<uptime>\([0-9]*\)</uptime>.*:\1:p'
}

wait_reboot() {
  # DNS answers are cached by the device at boot, so the hijack has to be up
  # before the device starts: ask for a reboot and wait for ECP to come back.
  # setup.noReboot=false or --no-reboot skips the prompt (device already up).
  local before now i
  before=$(device_uptime)
  if [ "$NO_REBOOT" = 1 ] || [ "$REBOOT" != "True" ]; then
    if [ -n "$before" ]; then
      say "device is up (uptime ${before}s) - skipping the reboot prompt"
      return 0
    fi
    say "reboot skipped - waiting for the device to come up"
  elif [ -t 0 ]; then
    say "reboot the NowTV now (Settings > System > Power > System restart)"
    printf '   press Enter once it is rebooting... '
    read -r _ || true
  else
    say "waiting for the NowTV to reboot (non-interactive)"
  fi
  say "waiting for ECP on $DEVICE_IP:8060"
  local seen_down=0
  for i in $(seq 1 120); do
    now=$(device_uptime)
    if [ -z "$now" ]; then
      seen_down=1
    elif [ "$seen_down" = 1 ] && { [ -z "$before" ] || [ "$now" -lt "$before" ]; }; then
      say "device is up (uptime ${now}s)"
      return 0
    elif [ "$seen_down" = 0 ] && [ "$i" -ge 10 ]; then
      # No reboot after ~20s: the hijack is already running, keep going.
      say "no reboot seen - continuing with the device already up (uptime ${now}s)"
      return 0
    fi
    sleep 2
  done
  say "device did not come back (ECP timeout)"
  return 1
}

dns_matches() { # dns_matches <cmdline> <hijack|forward>: is it already what we want?
  case "$1" in
    *"--listen $PC_IP "*) ;;
    *) return 1 ;;
  esac
  if [ "$BLOCK_ADS" = 1 ]; then
    case "$1" in *--blocklist*) ;; *) return 1 ;; esac
  else
    case "$1" in *--no-block*) ;; *) return 1 ;; esac
  fi
  case "$2" in
    hijack) case "$1" in *--intercept*) return 0 ;; *) return 1 ;; esac ;;
    *) case "$1" in *--intercept*) return 1 ;; *) return 0 ;; esac ;;
  esac
}

dns_pattern() { # regex matching exactly network.hostname
  printf '^%s$' "$(printf '%s' "$HOSTNAME_" | sed 's/\./\\./g')"
}

start_dns() { # start the DNS hijack, or keep the one already running
  # $1 = "hijack" (default: answer network.hostname with this PC) or
  # "forward" (pure logging forwarder: the device behaves like stock).
  local mode=${1:-hijack}
  local args=() cur pid
  if [ "$mode" = hijack ]; then
    args=(--intercept "$(dns_pattern)")
    say "DNS hijack: $HOSTNAME_ -> $PC_IP for all clients (dnslog on $PC_IP:53)"
  else
    say "DNS forwarder: real answers for everything, lookups logged (dnslog on $PC_IP:53)"
  fi
  if [ "$BLOCK_ADS" = 1 ]; then
    args+=(--blocklist "$WV/hijack/blocklist.txt")
    say "Ad/telemetry blocklist: on ($WV/hijack/blocklist.txt)"
  else
    args+=(--no-block)
    say "Ad/telemetry blocklist: off (network.blockAds=false)"
  fi
  if running "$RUN/dns.pid" dnslog.py; then
    pid=$(cat "$RUN/dns.pid")
    cur=$(proc_cmd "$pid")
    if dns_matches "$cur" "$mode"; then
      say "DNS already up (pid $pid) - keeping it"
      return 0
    fi
    say "DNS is up on a different address/mode - restarting (was: $cur)"
    stop_pidfile dns
    sleep 0.5
  fi
  free_port 53 udp
  if port_busy 53 udp; then
    say "WARNING: :53 is still held by a process outside this setup"
  fi
  if [ "${VERBOSE:-0}" = 1 ]; then
    say "  config: ${POC_CONFIG:-$ROOT/config.jsonc}"
    say "  pc=$PC_IP ecp-device=${DEVICE_IP:--} hostname=$HOSTNAME_ port=$PORT"
    say "  dns cmd: python3 $WV/hijack/dnslog.py --listen $PC_IP ${args[*]:-}"
  fi
  launch dns "$RUN/dns.log" python3 "$WV/hijack/dnslog.py" --listen "$PC_IP" "${args[@]}"
}

start() {
  resolve_network
  [ -n "$PC_IP" ] || { echo "could not detect the PC IP"; exit 1; }
  [ -n "$DEVICE_IP" ] ||
    { echo "could not find the NowTV (pass its IP, or set device.ip in config.jsonc)"; exit 1; }
  [ -n "$HOSTNAME_" ] || { echo "network.hostname missing in config.jsonc"; exit 1; }
  say "device: $DEVICE_IP  pc: $PC_IP"

  # Keep an already-running DNS hijack: restarting it is what causes the
  # device's cached answer to go stale.  Only the other components restart.
  if running "$RUN/dns.pid" dnslog.py; then KEEP_DNS=1; fi
  stop >/dev/null 2>&1 || true
  KEEP_DNS=0

  # :80 and :443 are required by this setup: take them over (:53 in start_dns).
  free_port "$PORT" tcp
  free_port 443 tcp
  if port_busy "$PORT" tcp; then
    say "WARNING: :$PORT is still held by a process outside this setup"
  fi

  start_dns

  say "WebView server (backend): 127.0.0.1:$BACKEND_PORT (python3 webview/server.py)"
  launch webview "$RUN/webview.log" env PORT="$BACKEND_PORT" POC_HISTORY="$RUN/history.log" python3 "$WV/server.py"

  say "TLS front: $HOSTNAME_ -> $PC_IP :$PORT/:443 (python3 hijack/site.py)"
  launch site "$RUN/site.log" env \
    POC_BACKEND="127.0.0.1:$BACKEND_PORT" \
    POC_HTTP_LISTEN="0.0.0.0:$PORT" \
    POC_TARGET_HOST="$HOSTNAME_" \
    python3 "$WV/hijack/site.py"

  wait_reboot || true

  say "ECP ($DEVICE_IP:8060): $(ecp_info)"
  if [ -n "$LAUNCH_APP" ]; then
    launch_app "$LAUNCH_APP" ||
      say "Could not keep app $LAUNCH_APP open - open it manually"
  else
    say "device.launchApp is empty - open the target app on the TV manually"
  fi
  if [ "$VERBOSE" = 1 ]; then
    say "  device config: ecpMode=${ECP_MODE:--} developerMode=${DEVMODE:--} launchApp=${LAUNCH_APP:--} (applied after root)"
  fi

  if [ "$EXT_TERM" = "True" ]; then
    say "External terminal: will start on :$EXT_PORT after root (root_patch.py)"
  else
    say "External terminal: disabled (listeners.externalTerm.enabled=false)"
  fi

  deploy_rc=0
  if [ "$INSTALL_APPSTORE" = "True" ]; then
    say "Installing appstore on $DEVICE_IP: appstore/deploy.sh (persistence: $PERSIST_METHOD)"
    ( cd "$ROOT/appstore" && DEVICE_IP="$DEVICE_IP" KEEP_ROOT_LISTENER=1 POC_RUN="$RUN" \
      PERSIST_METHOD="$PERSIST_METHOD" ./deploy.sh ) ||
      deploy_rc=$?
  else
    say "Appstore install: disabled (setup.installAppstore=false)"
  fi

  # Required for the exploit.  The appstore deploy already started one when it
  # ran the chain (KEEP_ROOT_LISTENER=1), so reuse it instead of rooting twice.
  # Only reuse a listener that actually holds both ports: a stale root_patch.py
  # would make the new one die with EADDRINUSE.
  local pids pid reuse=""
  pids=$( { pids_on_port "$DROP_PORT" tcp; pids_on_port "$ROOT_PORT" tcp; } | sort -u)
  if [ "$(printf '%s\n' "$pids" | grep -c .)" = 1 ]; then
    pid=$pids
    case "$(proc_cmd "$pid")" in
      *root_patch.py*) reuse=$pid ;;
    esac
  fi
  if [ -n "$reuse" ]; then
    say "Root listener already on :$DROP_PORT/:$ROOT_PORT (pid $reuse) - reusing it"
  else
    [ -n "$pids" ] && free_port "$DROP_PORT" tcp && free_port "$ROOT_PORT" tcp
    say "Root listener: webview/tools/root_patch.py (drop :$DROP_PORT, root :$ROOT_PORT)"
    launch root "$RUN/root.log" env POC_HISTORY="$RUN/history.log" DEVICE_IP="$DEVICE_IP" python3 "$WV/tools/root_patch.py"
  fi

  echo
  if [ "$INSTALL_APPSTORE" != "True" ]; then
    say "point the device DNS at $PC_IP, then open the target app"
    return 0
  fi
  # appstore/restore.sh already waits for the on-device chain to really finish
  # (store daemon :18080 + device setup '=== RECON-DONE'), so this is normally
  # already up.  Poll briefly anyway, then report what the device is actually
  # serving instead of guessing from a single instant check.
  store_up=0
  for i in $(seq 1 20); do
    if curl -s -m 3 -o /dev/null "http://$DEVICE_IP:18080/" 2>/dev/null; then
      store_up=1
      break
    fi
    sleep 2
  done
  rootlog=""
  if [ -f "$RUN/last-rootlog" ]; then
    rootlog=$(cat "$RUN/last-rootlog" 2>/dev/null || true)
  fi
  if [ -z "$rootlog" ] || [ ! -f "$rootlog" ]; then
    rootlog=""
  fi
  if [ "$store_up" = 1 ]; then
    devweb_up=0
    if curl -s -m 3 --digest -u rokudev:rokudev -o /dev/null \
        "http://$DEVICE_IP/nvram/appstore/run/setup.log" 2>/dev/null; then
      devweb_up=1
    fi
    store_tok=""
    # Prefer the live token through devweb (:80, digest rokudev); fall back to
    # the token printed in this run's root log.
    if [ "$devweb_up" = 1 ]; then
      store_tok=$(curl -s -m 3 --digest -u rokudev:rokudev \
        "http://$DEVICE_IP/nvram/appstore/token" 2>/dev/null | tr -d '\r\n' || true)
    fi
    if [ -z "$store_tok" ] && [ -n "$rootlog" ]; then
      store_tok=$(sed -n 's/^== store UI: .*token: \([0-9a-fA-F][0-9a-fA-F]*\).*/\1/p' "$rootlog" 2>/dev/null | tail -1 || true)
    fi
    term=""
    if [ -n "$rootlog" ] && ! grep -q '=== SANDBOX-GONE' "$rootlog" 2>/dev/null; then
      term="  terminal: python3 webview/tools/termsh.py"
    fi
    say "rooted - store UI: http://$DEVICE_IP:18080/  token: ${store_tok:-unknown}$term"
    if [ "$PERSIST_METHOD" = "bootHook" ]; then
      say "persistence: RootKu boot hook - after reboot connect to :8023 (uid 0, no app/DNS needed)"
      if [ -n "$rootlog" ] && grep -q 'persistence: staged gated' "$rootlog" 2>/dev/null; then
        say "persistence: note: gated BBC Sounds was also staged (legacy backup)"
      fi
    elif [ -n "$rootlog" ] && grep -q 'persistence: staged gated' "$rootlog" 2>/dev/null; then
      say "persistence: gated BBC Sounds 581836 staged (backup method) - reboot the NowTV, then open BBC Sounds to re-root PC-free"
    elif [ -z "$rootlog" ] && [ "$devweb_up" = 1 ]; then
      say "persisted device: the on-device chain ran (devweb :80 up; see /nvram/appstore/run/setup.log)"
    else
      say "after a reboot: re-run sudo $0 (dns hijack is already live; opening BBC Sounds re-triggers the chain)"
    fi
  else
    say "store did not come up on $DEVICE_IP:18080 (appstore deploy rc=$deploy_rc)"
    if [ -n "$rootlog" ]; then
      say "last lines of $rootlog:"
      tail -8 "$rootlog" 2>/dev/null | sed 's/^/   | /' || true
    fi
    if curl -s -m 3 --digest -u rokudev:rokudev -o /dev/null \
        "http://$DEVICE_IP/nvram/appstore/run/setup.log" 2>/dev/null; then
      say "device setup.log tail:"
      curl -s -m 3 --digest -u rokudev:rokudev \
        "http://$DEVICE_IP/nvram/appstore/run/setup.log" 2>/dev/null | tail -10 | sed 's/^/   | /' || true
    fi
    say "check the deploy output above; once the device is idle re-run: sudo $0 -n"
  fi
}

status() {
  local f label pat
  for f in dns webview site root; do
    case $f in
      dns) label="dnslog :53"; pat=dnslog.py ;;
      webview) label="webview :$BACKEND_PORT"; pat=server.py ;;
      site) label="site.py :$PORT/:443"; pat=site.py ;;
      root) label="root listener :$DROP_PORT/$ROOT_PORT"; pat=root_patch.py ;;
    esac
    if running "$RUN/$f.pid" "$pat"; then
      echo "up    $label (pid $(cat "$RUN/$f.pid"))"
    else
      echo "DOWN  $label"
    fi
  done
}

dns_only() {
  # Keep the hijack up on its own (e.g. while the device is rebooted or while
  # another setup step runs), so the device's DNS cache is always pointed here.
  resolve_dns_ip
  [ -n "$HOSTNAME_" ] || { echo "network.hostname missing in config.jsonc"; exit 1; }
  start_dns hijack
  say "DNS runs in the background; stop it with: sudo $0 dns-stop"
}

dns_forward() {
  # Same DNS service without the hijack: real answers for every name, so the
  # device behaves exactly like stock (used to test the restored state).
  resolve_dns_ip
  stop_pidfile dns
  kill_matching "dnslog\\.py"
  sleep 0.5
  [ -n "$HOSTNAME_" ] || { echo "network.hostname missing in config.jsonc"; exit 1; }
  start_dns forward
  say "DNS forwarder runs in the background; back to the hijack with: sudo $0 dns"
}

dns_stop() {
  stop_pidfile dns
  kill_matching "dnslog\.py"
  say "dns stopped"
}

hold() {
  # Stay in the foreground so Ctrl-C (or kill) stops everything.
  say "running - Ctrl-C to stop"
  if [ "$VERBOSE" = 1 ]; then
    tail -n 20 -f "$RUN/dns.log" &
    TAILPID=$!
    trap 'kill $TAILPID 2>/dev/null; stop; exit 0' INT TERM
    wait $TAILPID || true
  else
    # 1s chunks: a TERM to the shell alone is handled within a second.
    trap 'stop; exit 0' INT TERM
    while :; do sleep 1; done
  fi
}

case "$CMD" in
  start) start; hold ;;
  stop) stop ;;
  restart) stop; sleep 1; start; hold ;;
  status) status ;;
  dns) dns_only ;;
  dns-forward) dns_forward ;;
  dns-stop) dns_stop ;;
  *) echo "usage: $0 [start|stop|restart|status|dns|dns-stop|dns-forward] [nowtv-ip]"; exit 1 ;;
esac
