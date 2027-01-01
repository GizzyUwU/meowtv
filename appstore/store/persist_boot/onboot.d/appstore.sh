#!/bin/sh
# Boot action: on-device appstore setup (persist_boot/onboot.d/appstore.sh).
#
# Runs as root from the onboot framework (onboot.sh) when persistence.method
# is bootHook and setup.installAppstore is enabled.  Restores the static
# busybox, waits for Application/ECP, then runs /nvram/appstore/setup.sh:
# patch6 on the fresh Application process, the store daemon, the persisted
# device.bootApp and the Gizzy Store channel.
#
# Output goes to the framework action log:
#   /nvram/appstore/run/onboot/appstore.log
PATH=/bin:/usr/bin:/usr/sbin:/sbin
export PATH
BB0=/bin/busybox
DATA=/nvram/appstore
LOCK=/tmp/appstore.setup.lock

uptime_s() {
    read up _ < /proc/uptime 2>/dev/null
    printf '%s' "${up%%.*}"
}
say() {
    printf '%s appstore: %s\n' "$(uptime_s)" "$*"
}

METHOD=bootHook
if [ -f "$DATA/persist_method" ]; then
    METHOD=$("$BB0" head -n 1 "$DATA/persist_method" 2>/dev/null |
        "$BB0" tr -d '\r\n ')
fi
case "$METHOD" in
    gated|gatedPackage|bbcSounds|sounds) METHOD=gated ;;
    *) METHOD=bootHook ;;
esac
INSTALL_APPSTORE=1
if [ -f "$DATA/install_appstore" ]; then
    val=$("$BB0" head -n 1 "$DATA/install_appstore" 2>/dev/null |
        "$BB0" tr -d '\r\n ')
    case "$val" in
        False|false|0|no|NO|off|OFF) INSTALL_APPSTORE=0 ;;
    esac
fi

say "start (method=$METHOD installAppstore=$INSTALL_APPSTORE)"
if [ "$METHOD" != bootHook ]; then
    say "persistence method is $METHOD - skipped"
    exit 0
fi
if [ "$INSTALL_APPSTORE" != 1 ]; then
    say "installAppstore disabled - skipped"
    exit 0
fi

# The exploit chain's setup.sh holds this lock while it runs.  The boot hook
# also runs from setup.sh (via install_persist_boot), so never start a second
# setup alongside an active chain.
if [ -d "$LOCK" ]; then
    lp=$("$BB0" cat "$LOCK/pid" 2>/dev/null)
    if [ -n "$lp" ] && [ -d "/proc/$lp" ]; then
        say "setup already running (pid $lp) - skipping"
        exit 0
    fi
    "$BB0" rm -rf "$LOCK" 2>/dev/null
fi

if [ -x /tmp/own/busybox ]; then
    BB=/tmp/own/busybox
elif [ -f "$DATA/busybox.gz" ]; then
    if "$BB0" gzip -dc "$DATA/busybox.gz" > /tmp/own/busybox.new 2>/dev/null &&
       "$BB0" chmod 755 /tmp/own/busybox.new 2>/dev/null &&
       "$BB0" mv -f /tmp/own/busybox.new /tmp/own/busybox 2>/dev/null; then
        BB=/tmp/own/busybox
    else
        "$BB0" rm -f /tmp/own/busybox.new 2>/dev/null
        say "!! could not extract $DATA/busybox.gz"
        exit 1
    fi
else
    say "!! $DATA/busybox.gz missing"
    exit 1
fi

# setup.sh installs the dev channel through Application (:8060 ECP and
# devweb).  Give Application time to finish starting first; continue anyway
# after the timeout so the root daemon still comes up.
n=0
while [ "$n" -lt 90 ]; do
    if "$BB" wget -q -O /dev/null "http://127.0.0.1:8060/query/device-info" 2>/dev/null; then
        break
    fi
    "$BB" sleep 1
    n=$((n + 1))
done
if [ "$n" -ge 90 ]; then
    say "ECP did not answer in 90s - running setup anyway"
else
    say "Application/ECP ready after ${n}s"
fi

say "running appstore setup"
AUDIT_NVRAM_HOOKS=0 STORE_BOOT=1 "$BB" sh "$DATA/setup.sh"
rc=$?
say "appstore setup finished rc=$rc"
exit "$rc"
