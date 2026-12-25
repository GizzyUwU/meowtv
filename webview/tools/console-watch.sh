#!/tmp/own/busybox sh
# console-watch.sh - keep the console page in the foreground for this boot.
#   console-watch.sh <pc-ip> <app-id>
# Started detached after root (only when device.launchApp is set). It
# relaunches the wrapper over ECP loopback and, if the app drops to the home
# screen, reopens it - but only while the hijacked name still resolves to the
# PC (so a dead DNS cannot silently open the app).
BB=/tmp/own/busybox
PC_IP=$1
APP=${2:-}
[ -n "$APP" ] || { echo "usage: console-watch.sh <pc-ip> <app-id>" >&2; exit 1; }
HOST=www.live.bbctvapps.co.uk
ECP=http://127.0.0.1:8060
HOME_ID=562859
LOG=/tmp/own/console-watch.log

note() { echo "$("$BB" date +%H:%M:%S) $*" >> "$LOG"; }

active() {
    "$BB" wget -q -O - "$ECP/query/active-app" 2>/dev/null |
        "$BB" sed -n 's/.*<app id="\([^"]*\)".*/\1/p'
}

pinned() { "$BB" grep -q "$HOST" /etc/hosts 2>/dev/null; }

hijack_ok() {
    [ -n "$PC_IP" ] || return 1
    "$BB" nslookup "$HOST" 2>/dev/null | "$BB" grep -q "$PC_IP"
}

wait_active() { # wait_active <id> <seconds>
    i=0
    while [ $i -lt "$2" ]; do
        [ "$(active)" = "$1" ] && return 0
        "$BB" sleep 1
        i=$((i+1))
    done
    return 1
}

relaunch() {
    local attempt
    # go home once if something else is foreground
    if [ "$(active)" != "$HOME_ID" ]; then
        "$BB" wget -q -O /dev/null --post-data='' "$ECP/keypress/Home" 2>/dev/null
        wait_active "$HOME_ID" 10 || note "home did not become active"
    fi
    for attempt in 1 2 3 4 5; do
        note "launch $APP (attempt $attempt)"
        "$BB" wget -q -O /dev/null --post-data='' "$ECP/launch/$APP" 2>/dev/null
        if wait_active "$APP" 15; then
            note "relaunched $APP"
            return 0
        fi
    done
    note "relaunch failed"
    return 1
}

# Best effort: pin the name so a dead DNS still opens the console.
if [ -n "$PC_IP" ] && ! pinned; then
    if echo "$PC_IP $HOST" >> /etc/hosts 2>/dev/null; then
        note "pinned $HOST -> $PC_IP in /etc/hosts"
    else
        note "could not write /etc/hosts (read-only)"
    fi
fi

note "watchdog start (pc=$PC_IP app=$APP)"
relaunch

while :; do
    "$BB" sleep 15
    a=$(active)
    if [ "$a" = "$HOME_ID" ] || [ -z "$a" ]; then
        if hijack_ok || pinned; then
            relaunch
        else
            note "app closed and $HOST does not resolve to $PC_IP - not relaunching"
        fi
    fi
done
