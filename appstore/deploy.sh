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
#   onboot.conf        boot.* -> boot-action framework config (onboot.d runner)
#   remote.conf        remote.* -> key-auth telnet shell + dashboard gate
#   authorized_keys    remote.authorizedKeys (ssh-ed25519 lines)
#   dnsblock.txt       webview/hijack/blocklist.txt (network.blockAds) for the
#                      on-device dnsmasq ad/telemetry/firmware-update block
#   bootHook:          store/persist_boot/ (hook + onboot framework + actions)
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
# Device-side DNS blocklist (ads/telemetry + firmware update hosts): the same
# list the PC dnslog.py uses (webview/hijack/blocklist.txt), shipped as
# dnsblock.txt for the on-device dnsmasq setup in store/setup.sh.
BLOCK_ADS=$(python3 "$AP/../webview/tools/jsonc.py" \
    "$CFG" network blockAds 2>/dev/null || true)
case "$BLOCK_ADS" in
    False|false|0|no|NO|off|OFF) BLOCK_ADS=0 ;;
    *) BLOCK_ADS=1 ;;
esac
DNSBLOCK_DIR=$(mktemp -d /tmp/dnsblock.XXXXXX)
DNSBLOCK=$DNSBLOCK_DIR/dnsblock.txt
if [ "$BLOCK_ADS" = 1 ] && [ -f "$AP/../webview/hijack/blocklist.txt" ]; then
    cp "$AP/../webview/hijack/blocklist.txt" "$DNSBLOCK"
else
    printf '# network.blockAds is false (or blocklist missing)\n' > "$DNSBLOCK"
fi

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

# Boot actions: generate onboot.conf (the RootKu boot hook's onboot.d runner
# config) from config.jsonc boot.*.  The action scripts themselves ship in
# store/persist_boot/onboot.d/*.sh.
ONBOOT_DIR=$(mktemp -d /tmp/onboot.XXXXXX)
ONBOOT_CONF=$ONBOOT_DIR/onboot.conf
python3 - "$CFG" "$AP/../webview/tools" "$ONBOOT_CONF" <<'PY'
import os, re, sys
cfg_path, tools_dir, out_path = sys.argv[1:4]
sys.path.insert(0, tools_dir)
import jsonc
try:
    cfg = jsonc.load(cfg_path)
except Exception:
    cfg = {}
boot = cfg.get("boot") if isinstance(cfg, dict) else None
if not isinstance(boot, dict):
    boot = {}

def truthy(v, default=True):
    if v is None:
        return default
    if isinstance(v, bool):
        return v
    return str(v).strip().lower() not in ("0", "false", "no", "off", "")

def seconds(v, default, lo=1, hi=3600):
    try:
        n = int(v)
    except (TypeError, ValueError):
        return default
    return max(lo, min(hi, n))

enabled = 1 if truthy(boot.get("enabled"), True) else 0
default_to = seconds(boot.get("defaultTimeout"), 60)
actions = boot.get("actions") if isinstance(boot.get("actions"), dict) else {}
# appstore is the built-in boot setup action; it runs unless configured off.
conf = {"appstore": {"enabled": True, "timeout": 240}}
for name, spec in actions.items():
    if not isinstance(name, str) or not re.match(r"^[A-Za-z0-9_-]+$", name):
        continue
    cur = dict(conf.get(name, {"enabled": True, "timeout": default_to}))
    if isinstance(spec, dict):
        if "enabled" in spec:
            cur["enabled"] = truthy(spec.get("enabled"), True)
        if "timeout" in spec:
            cur["timeout"] = seconds(spec.get("timeout"), default_to)
    elif isinstance(spec, bool):
        cur["enabled"] = spec
    conf[name] = cur

lines = [
    "# Generated by appstore/deploy.sh from config.jsonc boot.* (do not edit on device).",
    "BOOT_ACTIONS_ENABLED=%d" % enabled,
    "BOOT_DEFAULT_TIMEOUT=%d" % default_to,
]
for name in sorted(conf):
    key = re.sub(r"[^A-Za-z0-9]", "_", name)
    spec = conf[name]
    lines.append("BOOT_ACTION_%s_ENABLED=%d" % (key, 1 if spec["enabled"] else 0))
    lines.append("BOOT_ACTION_%s_TIMEOUT=%d" % (key, spec["timeout"]))
with open(out_path, "w") as f:
    f.write("\n".join(lines) + "\n")
PY

# Remote management: generate remote.conf + authorized_keys from
# config.jsonc remote.* (gates the RootMyRoku-style key-auth telnetd shell and
# the store dashboard page).  The rkey verifier binary is built by
# remote/build.sh and shipped in store/remote/rkey.
REMOTE_DIR=$(mktemp -d /tmp/remote.XXXXXX)
REMOTE_CONF=$REMOTE_DIR/remote.conf
REMOTE_KEYS=$REMOTE_DIR/authorized_keys
python3 - "$CFG" "$AP/../webview/tools" "$REMOTE_CONF" "$REMOTE_KEYS" <<'PY'
import hashlib, os, secrets, sys
cfg_path, tools_dir, conf_out, keys_out = sys.argv[1:5]
sys.path.insert(0, tools_dir)
import jsonc
try:
    cfg = jsonc.load(cfg_path)
except Exception:
    cfg = {}
r = cfg.get("remote") if isinstance(cfg, dict) else None
if not isinstance(r, dict):
    r = {}

def truthy(v, default=False):
    if v is None:
        return default
    if isinstance(v, bool):
        return v
    return str(v).strip().lower() not in ("0", "false", "no", "off", "")

enabled = 1 if truthy(r.get("enabled"), False) else 0
dash = 1 if (enabled and truthy(r.get("dashboard"), False)) else 0
try:
    port = int(r.get("port", 2326))
except (TypeError, ValueError):
    port = 2326
if port < 1 or port > 65535:
    port = 2326
keys = r.get("authorizedKeys") or []
if isinstance(keys, str):
    keys = [keys]
lines = []
for k in keys:
    if not isinstance(k, str):
        continue
    k = k.strip()
    if k.startswith("ssh-ed25519 "):
        lines.append(k)
duser = r.get("dashboardUser")
dpass = r.get("dashboardPassword")
duser = duser if isinstance(duser, str) else "admin"
dpass = dpass if isinstance(dpass, str) else ""
# single-line, sh-safe values (remote.conf is sourced by device scripts)
duser = "".join(ch for ch in duser if ch not in "\r\n").strip() or "admin"
dpass = "".join(ch for ch in dpass if ch not in "\r\n")
dhash = ""
dtoken = ""
if dash and dpass:
    dhash = hashlib.sha256(("roku-dashboard-v1:%s:%s" % (duser, dpass)).encode()).hexdigest()
    dtoken = secrets.token_hex(16)
elif dash:
    sys.stderr.write("!! remote: dashboard enabled but remote.dashboardPassword is empty - dashboard stays locked\n")
def shq(s):
    return "'" + s.replace("'", "'\\''") + "'"
with open(conf_out, "w") as f:
    f.write("# Generated by appstore/deploy.sh from config.jsonc remote.* (do not edit on device).\n")
    f.write("REMOTE_ENABLED=%d\nREMOTE_PORT=%d\nREMOTE_DASHBOARD=%d\n" % (enabled, port, dash))
    f.write("REMOTE_DASHBOARD_USER=%s\n" % shq(duser))
    f.write("REMOTE_DASHBOARD_HASH=%s\nREMOTE_DASHBOARD_TOKEN=%s\n" % (dhash, dtoken))
with open(keys_out, "w") as f:
    if lines:
        f.write("\n".join(lines) + "\n")
PY
. "$REMOTE_CONF"
if [ "$REMOTE_ENABLED" = 1 ] && [ ! -x "$AP/store/remote/rkey" ] &&
   [ -x "$AP/../remote/build.sh" ]; then
    echo "== remote: building rkey"
    "$AP/../remote/build.sh" >/dev/null || echo "!! remote: could not build rkey"
fi

python3 - "$ZIP" "$AP/store" "$SEL" "$AP/selector" "$GATED" "$GDSC" \
    "$PERSIST_METHOD" "$INSTALL_APPSTORE" \
    "$BOOT_APP" "$PAYLOAD_BB" "$PAYLOAD_PATCH6" "$ONBOOT_CONF" \
    "$REMOTE_CONF" "$REMOTE_KEYS" "$DNSBLOCK" <<'PY'
import gzip, os, sys, zipfile
(out, root, selout, selroot, gated, desc, method,
 install_appstore, bootapp, payload_bb, payload_p6, onboot_conf,
 remote_conf, remote_keys, dnsblock) = sys.argv[1:16]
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
    for extra in (gated, desc, onboot_conf, remote_conf, remote_keys, dnsblock):
        if extra and os.path.exists(extra):
            z.write(extra, os.path.basename(extra))
print("== bundled %s (method %s; installAppstore=%s; "
      "tools/gizzy-store.zip + onboot.conf + remote.conf + dnsblock.txt%s)" % (
          out, method, install_appstore,
          " + gated persistence package" if gated else ""))
PY
rm -f "$SEL"
rm -rf "$ONBOOT_DIR" "$REMOTE_DIR" "$DNSBLOCK_DIR"

if [ "${BUNDLE_ONLY:-0}" = 1 ]; then
    echo "$ZIP"
    exit 0
fi

STORE_PERSIST_METHOD=$PERSIST_METHOD STORE_ZIP=$ZIP STORE_GATED=$GATED STORE_DESC=$GDSC \
    exec "$AP/restore.sh" "${1:-}"
