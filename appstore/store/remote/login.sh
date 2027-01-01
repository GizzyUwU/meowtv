#!/bin/sh
# Key-auth login program for the RootMyRoku-style busybox telnetd shell.
#
# Started by `busybox telnetd -l /tmp/appstore/remote/login.sh -p <port>` as
# root with a pty on stdio.  It sends a random nonce, verifies the client's
# Ed25519 signature over b"rshd-auth-v1:"+nonce against
# /nvram/appstore/remote/authorized_keys (ssh-ed25519 lines), then execs
# /sbin/loginsh (the stock RootMyRoku login shell).  No signature -> DENIED.
#
# Env overrides (tests): RSHD_RKEY, RSHD_KEYS, RSHD_LOG, RSHD_BB.
PATH=/bin:/usr/bin:/usr/sbin:/sbin
export PATH
BB=${RSHD_BB:-}
if [ -z "$BB" ] || [ ! -x "$BB" ]; then
    for b in /tmp/own/busybox /tmp/appstore/bin/busybox /bin/busybox; do
        [ -x "$b" ] && { BB=$b; break; }
    done
fi
RK=${RSHD_RKEY:-/tmp/appstore/remote/rkey}
KEYS=${RSHD_KEYS:-/nvram/appstore/remote/authorized_keys}
LOG=${RSHD_LOG:-/nvram/appstore/run/remote.log}

log() {
    printf '%s rlogin: %s\n' "$(date +%s 2>/dev/null || cut -d' ' -f1 /proc/uptime 2>/dev/null)" "$*" >> "$LOG" 2>/dev/null
}

if [ ! -x "$RK" ]; then
    echo "remote: rkey missing"
    log "rkey missing"
    exit 1
fi
if [ ! -s "$KEYS" ]; then
    echo "remote: no authorized keys"
    log "no authorized keys"
    exit 1
fi

N=$("$RK" nonce 2>/dev/null) || { echo "remote: nonce failed"; exit 1; }
printf 'RSHD1 %s\n' "$N"

line=""
IFS= read -r line || true
# strip CR and split into "AUTH <sig>"
line=$(printf '%s' "$line" | tr -d '\r')
set -- $line
if [ "$1" = "AUTH" ] && [ -n "$2" ] && "$RK" verify "$N" "$2" "$KEYS"; then
    log "auth ok"
    printf 'OK\n'
    if [ -x /sbin/loginsh ]; then
        exec /sbin/loginsh
    fi
    exec /bin/sh --login
fi
log "auth failed"
printf 'DENIED\n'
[ -n "$BB" ] && "$BB" sleep 1
exit 1
