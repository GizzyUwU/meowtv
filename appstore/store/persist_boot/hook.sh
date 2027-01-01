#!/bin/sh
# RootKu-derived persistent boot hook for the NowTV 3801UK (Roku OS 16).
#
# Runs as uid 0 at every boot from /bin/safe_mode_util.sh, which is sourced by
# /bin/launch_app.sh (/etc/autostart -> launch_app.sh, NOT dev=1-gated):
#
#   params() {
#     val=$(sed -n "s/^$1=//p" $CONFIG_FILE)
#     eval "$1=$val"
#   }
#
# The live /nvram/bootloop_recovery.cfg line is:
#   BootLoopCount=0$(sh /nvram/persist_boot/hook.sh >/dev/null 2>&1)
#
# The command substitution prints nothing, so eval assigns BootLoopCount=0 and
# safe_mode_util.sh's digits-only case check still passes.
#
# This script must never write to stdout: its output becomes part of the
# BootLoopCount value.  It starts a main-namespace root shell on :8023 (rs)
# and a keeper loop that restores the armed cfg when Application/libUILib (or
# safe_mode_util.sh itself) rewrites /nvram/bootloop_recovery.cfg.

PATH=/bin:/usr/bin:/usr/sbin:/sbin
export PATH
D=/nvram/persist_boot
CFG=/nvram/bootloop_recovery.cfg
KEEP_PID=/tmp/persist_boot.keeper.pid
RS_PID=/tmp/persist_boot.rs.pid

# launch_app.sh re-sources safe_mode_util.sh when Application restarts, so
# the eval can fire more than once per boot.  The keeper pidfile (in tmpfs,
# gone after reboot) tells us whether this boot is already armed.
if [ -f "$KEEP_PID" ]; then
    kp=$(cat "$KEEP_PID" 2>/dev/null)
    if [ -n "$kp" ] && kill -0 "$kp" 2>/dev/null; then
        exit 0
    fi
fi

# Restore the payload immediately if something already rewrote it.
if [ -f "$D/payload.cfg" ] && ! cmp -s "$D/payload.cfg" "$CFG" 2>/dev/null; then
    cp -f "$D/payload.cfg" "$CFG" 2>/dev/null
    chmod 644 "$CFG" 2>/dev/null
fi

# Main-namespace uid 0 shell server on :8023 (copied out of noexec /nvram).
if [ -f "$D/rs" ]; then
    rp=""
    [ -f "$RS_PID" ] && rp=$(cat "$RS_PID" 2>/dev/null)
    if [ -z "$rp" ] || ! kill -0 "$rp" 2>/dev/null; then
        if cp -f "$D/rs" /tmp/rs 2>/dev/null; then
            chmod 755 /tmp/rs 2>/dev/null
            /tmp/rs >/dev/null 2>&1 &
            echo $! > "$RS_PID" 2>/dev/null
        fi
    fi
fi

# Keepalive: libUILib rebuilds bootloop_recovery.cfg ~25-60 s after launch and
# safe_mode_util.sh sed -i's it on watchdog resets.  Restore within 2 s.
(
    while true; do
        if ! cmp -s "$D/payload.cfg" "$CFG" 2>/dev/null; then
            cp -f "$D/payload.cfg" "$CFG" 2>/dev/null
            chmod 644 "$CFG" 2>/dev/null
        fi
        sleep 2
    done
) </dev/null >/dev/null 2>&1 &
echo $! > "$KEEP_PID" 2>/dev/null

# Optional local boot action (store autostart, etc.).
if [ -f "$D/onboot.sh" ]; then
    sh "$D/onboot.sh" </dev/null >/dev/null 2>&1 &
fi

exit 0
