#!/bin/bash
# PC-side CLI for the Gizzy Store daemon.
#
#   usage: ./push.sh [options] <package.zip|http(s)://url>   add to the library
#          ./push.sh [options] list                          list the library
#          ./push.sh [options] status                        store status
#          ./push.sh [options] backup [out.zip]              export a backup
#          ./push.sh [options] restore <backup.zip>          restore a backup
#   options: --device <ip>  --port <port>  --token <store-token>
#   env:     DEVICE_IP, STORE_PORT (default 18080), STORE_TOKEN
#
# A URL is downloaded on the PC (curl, so https works) and then uploaded.
# The token comes from --token/$STORE_TOKEN, else the device's devweb (:80,
# digest rokudev) /nvram/appstore/token, else the newest
# /tmp/restore.*/root.log ("== store UI: ... token: ...", needs sudo/root).
set -u
AP=$(cd "$(dirname "$0")" && pwd)
DEVICE_IP=${DEVICE_IP:-}
PORT=${STORE_PORT:-18080}
TOKEN=${STORE_TOKEN:-}

usage() {
  sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'
}

POS=()
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --device) DEVICE_IP=${2:-}; shift 2 ;;
    --port) PORT=${2:-}; shift 2 ;;
    --token) TOKEN=${2:-}; shift 2 ;;
    --) shift; while [ $# -gt 0 ]; do POS+=("$1"); shift; done ;;
    -*) echo "unknown option: $1 (try --help)" >&2; exit 1 ;;
    *) POS+=("$1"); shift ;;
  esac
done
if [ ${#POS[@]} -gt 0 ]; then set -- "${POS[@]}"; else set --; fi
if [ $# -eq 0 ]; then usage >&2; exit 1; fi

if [ -z "$DEVICE_IP" ]; then
  DEVICE_IP=$(python3 "$AP/../webview/tools/devnet.py" device 2>/dev/null || true)
fi
if [ -z "$DEVICE_IP" ]; then
  echo "!! no device IP (pass --device, set DEVICE_IP, or set device.ip in config.jsonc)" >&2
  exit 1
fi

find_token() {
  if [ -n "$TOKEN" ]; then printf '%s' "$TOKEN"; return 0; fi
  local t=""
  t=$(curl -s -m 3 --digest -u rokudev:rokudev \
    "http://$DEVICE_IP/nvram/appstore/token" 2>/dev/null | tr -d '\r\n' || true)
  case "$t" in ''|*[!0-9a-fA-F]*) t="" ;; esac
  if [ -z "$t" ]; then
    local f
    for f in $(ls -t /tmp/restore.*/root.log 2>/dev/null || true); do
      t=$(sed -n 's/^== store UI: .*token: \([0-9a-fA-F]\{16,\}\).*/\1/p' "$f" 2>/dev/null | tail -1)
      [ -n "$t" ] && break
    done
  fi
  printf '%s' "$t"
}

TOKEN=$(find_token)
if [ -z "$TOKEN" ]; then
  echo "!! no store token: pass --token/STORE_TOKEN or keep devweb (:80, rokudev) up" >&2
  exit 1
fi
BASE="http://$DEVICE_IP:$PORT/cgi-bin/api"

upload_pkg() { # upload_pkg <local-file> <name>
  local f=$1 n=$2 resp
  n=$(printf '%s' "$n" | tr -c 'A-Za-z0-9._-' '_')
  case "$n" in .*) n="pkg$n" ;; esac
  case "$n" in *.zip|*.pkg) ;; *) n="$n.zip" ;; esac
  resp=$(curl -sS -m 300 -X POST -H 'Content-Type: application/octet-stream' \
    --data-binary @"$f" "$BASE/upload?name=$n&t=$TOKEN") || {
    echo "!! upload request failed" >&2; return 1
  }
  case "$resp" in
    *'"ok":true'*)
      echo "== pushed $n ($(wc -c < "$f" | tr -d ' ') bytes) to http://$DEVICE_IP:$PORT/"
      ;;
    *)
      echo "!! upload failed: $resp" >&2
      return 1
      ;;
  esac
}

cmd=$1
shift
case "$cmd" in
  list)
    curl -sS -m 15 "$BASE/apps?t=$TOKEN" | python3 -c '
import json, sys
j = json.load(sys.stdin)
if not j.get("ok"):
    sys.exit("!! " + str(j.get("error")))
apps = j.get("apps") or []
for a in apps:
    flags = []
    if a.get("active"): flags.append("store")
    if a.get("lib"): flags.append("installed")
    tail = ("  [" + ",".join(flags) + "]") if flags else ""
    print("%-30s %8d  %s%s" % (a.get("name", ""), int(a.get("size") or 0), a.get("title", ""), tail))
print("%d package(s), %.1f MB free" % (len(apps), int(j.get("free") or 0) / 1048576.0))
'
    ;;
  status)
    curl -sS -m 15 "$BASE/status?t=$TOKEN" | python3 -c '
import json, sys
j = json.load(sys.stdin)
if not j.get("ok"):
    sys.exit("!! " + str(j.get("error")))
for k in ("active_title", "active", "active_package", "packages", "free", "store_version", "port", "pin_set"):
    if k in j:
        print("%-16s %s" % (k, j[k]))
'
    ;;
  backup)
    out=${1:-gizzy-store-backup-$(date +%Y%m%d-%H%M%S).zip}
    python3 - "$DEVICE_IP" "$PORT" "$TOKEN" "$out" <<'PY'
import json, os, sys, urllib.parse, urllib.request, zipfile
dev, port, tok, out = sys.argv[1:5]
base = "http://%s:%s/cgi-bin/api" % (dev, port)
def get(path):
    sep = "&" if "?" in path else "?"
    with urllib.request.urlopen(base + path + sep + "t=" + tok, timeout=60) as r:
        return r.read()
j = json.loads(get("/backup_list"))
if not j.get("ok"):
    sys.exit("!! " + str(j.get("error")))
files = j.get("files") or []
tmp = out + ".part"
with zipfile.ZipFile(tmp, "w", zipfile.ZIP_STORED) as z:
    meta = {"store_version": j.get("store_version"), "files": [f["path"] for f in files]}
    z.writestr("backup.json", json.dumps(meta, indent=1) + "\n")
    for f in files:
        p = f["path"]
        z.writestr(p, get("/file?path=" + urllib.parse.quote(p)))
os.replace(tmp, out)
print("== wrote %s (%d files, %d bytes)" % (out, len(files), os.path.getsize(out)))
PY
    ;;
  restore)
    file=${1:-}
    if [ -z "$file" ] || [ ! -f "$file" ]; then
      echo "usage: ./push.sh restore <backup.zip>" >&2
      exit 1
    fi
    resp=$(curl -sS -m 120 -X POST -H 'Content-Type: application/octet-stream' \
      --data-binary @"$file" "$BASE/restore?t=$TOKEN") || {
      echo "!! restore request failed" >&2; exit 1
    }
    case "$resp" in
      *'"ok":true'*) echo "== restored $(basename "$file"): $resp" ;;
      *) echo "!! restore failed: $resp" >&2; exit 1 ;;
    esac
    ;;
  http://*|https://*)
    tmp=$(mktemp /tmp/push.XXXXXX.zip)
    echo "== downloading $cmd"
    if ! curl -fsSL -m 180 -o "$tmp" "$cmd"; then
      rm -f "$tmp"
      echo "!! download failed: $cmd" >&2
      exit 1
    fi
    name=${cmd%%\?*}; name=${name##*/}
    [ -n "$name" ] || name=package
    upload_pkg "$tmp" "$name" || { rm -f "$tmp"; exit 1; }
    rm -f "$tmp"
    ;;
  *)
    if [ ! -f "$cmd" ]; then
      echo "not a file or URL: $cmd (try --help)" >&2
      exit 1
    fi
    upload_pkg "$cmd" "$(basename "$cmd")" || exit 1
    ;;
esac
