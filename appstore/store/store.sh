#!/tmp/appstore/bin/busybox sh
# Gizzy Store daemon control.
#   store.sh start|stop|restart|status
#
# Runs inside the real root namespace (chroot /proc/1/root).  Runtime files
# live on exec /tmp (/tmp/appstore); persistent data (packages, token,
# store.conf) stays in /nvram/appstore.
RT=${STORE_RUNTIME:-/tmp/appstore}
AC=${STORE_ROOT:-/nvram/appstore}
BB=$RT/bin/busybox
[ -x "$BB" ] || BB=/bin/busybox
PIDF=$RT/run/httpd.pid
LOG=$RT/run/httpd.log
EMPTY=$RT/run/empty
[ -f "$AC/store.conf" ] && . "$AC/store.conf"
PORT=${PORT:-18080}

running() {
    [ -f "$PIDF" ] || return 1
    pid=$("$BB" cat "$PIDF" 2>/dev/null)
    [ -n "$pid" ] && "$BB" kill -0 "$pid" 2>/dev/null
}

case "$1" in
start)
    if running; then
        echo "store: already running on :$PORT (pid $("$BB" cat "$PIDF"))"
        exit 0
    fi
    "$BB" mkdir -p "$RT/run"
    : > "$EMPTY"
    cd "$RT" 2>/dev/null || cd /tmp
    # The inner shell writes its pid and then execs httpd, so PIDF is the
    # httpd pid. setsid detaches it from the root shell.
    # Move to the root cgroup first: this daemon is started from the chain
    # app's sandbox shell, and Application tears the plugin cgroup down when
    # it closes the channel (the daemon must survive that).
    "$BB" setsid "$BB" sh -c 'echo $$ > /dev/cgroup/memory/cgroup.procs 2>/dev/null; echo $$ > /dev/cgroup/cpu/cgroup.procs 2>/dev/null; echo $$ > "$1"; exec "$2" httpd -f -p "0.0.0.0:$3" -h "$4"' \
        sh "$PIDF" "$BB" "$PORT" "$RT/www" >"$LOG" 2>&1 <"$EMPTY" &
    "$BB" sleep 1
    if running; then
        echo "store: listening on 0.0.0.0:$PORT (pid $("$BB" cat "$PIDF"))"
    else
        echo "store: failed to start; see $LOG"
        "$BB" cat "$LOG" 2>/dev/null
        "$BB" rm -f "$PIDF"
        exit 1
    fi
    ;;
stop)
    if running; then
        "$BB" kill "$("$BB" cat "$PIDF")" 2>/dev/null
        echo "store: stopped"
    else
        echo "store: not running"
    fi
    "$BB" rm -f "$PIDF"
    ;;
restart)
    "$BB" sh "$0" stop
    "$BB" sleep 1
    "$BB" sh "$0" start
    ;;
status)
    if running; then
        echo "store: running on :$PORT (pid $("$BB" cat "$PIDF"))"
    else
        echo "store: stopped"
        exit 1
    fi
    ;;
*)
    echo "usage: $0 start|stop|restart|status"
    exit 1
    ;;
esac
