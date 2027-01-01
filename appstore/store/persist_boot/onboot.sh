#!/bin/sh
# Boot-hook action run by hook.sh as uid 0 on every boot.
#
# Follows the config values persisted in /nvram/appstore by appstore/deploy.sh:
#   persist_method    bootHook (default) or gated
#   install_appstore  1 (default) or 0 (setup.installAppstore)
#
# In bootHook mode with installAppstore enabled it restores the static busybox
# from /nvram/appstore/busybox.gz into /tmp/own/busybox, waits for Application
# (ECP :8060) to come up, then re-runs /nvram/appstore/setup.sh.  That
# extracts patch6 to patch the new Application process, materializes
# /tmp/appstore, starts the store daemon, reapplies the persisted bootApp
# setting and reinstalls the Gizzy Store channel after the boot prune.

PATH=/bin:/usr/bin:/usr/sbin:/sbin
export PATH
BB0=/bin/busybox
DATA=/nvram/appstore
RUN=$DATA/run
LOG=$RUN/boot.log
LOCK=/tmp/appstore.setup.lock

"$BB0" mkdir -p "$RUN" /tmp/own 2>/dev/null
if [ -f "$LOG" ]; then
    sz=$("$BB0" wc -c < "$LOG" 2>/dev/null)
    if [ "${sz:-0}" -gt 65536 ]; then
        "$BB0" tail -c 65536 "$LOG" > "$LOG.tmp" 2>/dev/null &&
            "$BB0" mv -f "$LOG.tmp" "$LOG" 2>/dev/null
    fi
fi
uptime_s() {
    read up _ < /proc/uptime 2>/dev/null
    printf '%s' "${up%%.*}"
}
log() {
    printf '%s onboot: %s\n' "$(uptime_s)" "$*" >> "$LOG" 2>/dev/null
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

log "start (method=$METHOD installAppstore=$INSTALL_APPSTORE)"
if [ "$METHOD" != bootHook ]; then
    log "persistence method is $METHOD - appstore autostart skipped"
    exit 0
fi
if [ "$INSTALL_APPSTORE" != 1 ]; then
    log "installAppstore disabled - appstore autostart skipped"
    exit 0
fi

# The exploit chain's setup.sh holds this lock while it runs.  The boot hook
# also runs from setup.sh (via install_persist_boot), so never start a second
# setup alongside an active chain.
if [ -d "$LOCK" ]; then
    lp=$("$BB0" cat "$LOCK/pid" 2>/dev/null)
    if [ -n "$lp" ] && [ -d "/proc/$lp" ]; then
        log "setup already running (pid $lp) - skipping"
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
        log "!! could not extract $DATA/busybox.gz"
        exit 1
    fi
else
    log "!! $DATA/busybox.gz missing"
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
    log "ECP did not answer in 90s - running setup anyway"
else
    log "Application/ECP ready after ${n}s"
fi

log "running appstore setup"
AUDIT_NVRAM_HOOKS=0 STORE_BOOT=1 "$BB" sh "$DATA/setup.sh" >> "$LOG" 2>&1
rc=$?
log "appstore setup finished rc=$rc"
exit "$rc"
