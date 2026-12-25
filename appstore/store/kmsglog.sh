#!/bin/busybox sh
# Bounded kernel-log capture for post-mortem (started by setup.sh).
# Appends /dev/kmsg to /nvram/appstore/run/kmsg.log, rotates it to kmsg.log.1
# when it exceeds KMSG_MAX (512 KB) and stops after KMSG_SECS (300 s) even if
# no more kernel messages arrive, so a long-running device cannot fill /nvram.
BB=/bin/busybox
# Leave the chain app's plugin cgroup (Application tears it down on close).
echo $$ > /dev/cgroup/memory/cgroup.procs 2>/dev/null
echo $$ > /dev/cgroup/cpu/cgroup.procs 2>/dev/null
RUN=/nvram/appstore/run
LOG=$RUN/kmsg.log
MAX=${KMSG_MAX:-524288}
SECS=${KMSG_SECS:-300}
$BB mkdir -p "$RUN" 2>/dev/null
FIFO=/tmp/kmsglog.$$
$BB rm -f "$FIFO" 2>/dev/null
$BB mkfifo "$FIFO" 2>/dev/null || exit 0
$BB cat /dev/kmsg > "$FIFO" 2>/dev/null &
catpid=$!
# Stop capturing after SECS even if no more kernel messages arrive.
( $BB sleep "$SECS"; $BB kill "$catpid" 2>/dev/null ) >/dev/null 2>&1 &
wdpid=$!
{
    n=0
    while IFS= read -r line; do
        printf '%s\n' "$line" >> "$LOG"
        n=$((n + 1))
        if [ $((n % 50)) -eq 0 ]; then
            sz=$($BB wc -c < "$LOG" 2>/dev/null)
            if [ "${sz:-0}" -gt "$MAX" ]; then
                $BB mv -f "$LOG" "$LOG.1" 2>/dev/null
            fi
        fi
    done
} < "$FIFO"
$BB kill "$catpid" "$wdpid" 2>/dev/null
$BB rm -f "$FIFO" 2>/dev/null
