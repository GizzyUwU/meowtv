#!/bin/busybox sh
# Hang monitor for the PC-free chain (runs in the real root namespace).
# Started by setup.sh via chroot + setsid.  Every 2s it records uptime,
# Application's state/thread counts, the Watchdog::kicker thread's CPU time,
# the hardware watchdog's "time left", load and free memory in
# /nvram/appstore/run/hb.log.  If Application disappears or has threads stuck
# in D state in two consecutive samples, it dumps thread wchans to hang.log.
# Runs for 4 minutes, then exits.
BB=/bin/busybox
# Leave the chain app's plugin cgroup (Application tears it down on close).
echo $$ > /dev/cgroup/memory/cgroup.procs 2>/dev/null
echo $$ > /dev/cgroup/cpu/cgroup.procs 2>/dev/null
RUN=/nvram/appstore/run
LOG=$RUN/hb.log
HANG=$RUN/hang.log
start=$($BB cut -d' ' -f1 /proc/uptime)
: > "$LOG"
dd=0
dumped=0
while true; do
  up=$($BB cut -d' ' -f1 /proc/uptime)
  now=${up%.*}
  [ $((now - ${start%.*})) -ge 240 ] && break
  app=$($BB grep -l '^Application$' /proc/[0-9]*/comm 2>/dev/null | $BB head -1)
  app=${app#/proc/}; app=${app%/comm}
  if [ -n "$app" ] && [ -d "/proc/$app" ]; then
    st=$($BB awk '{print $3}' "/proc/$app/stat" 2>/dev/null)
    nthr=$($BB ls "/proc/$app/task" 2>/dev/null | $BB wc -l)
    dcount=$($BB awk '{print $3}' /proc/$app/task/*/stat 2>/dev/null |
        $BB grep -c -E '^[DZ]')
    if [ "${dcount:-0}" -gt 0 ]; then dd=$((dd + 1)); else dd=0; fi
    # Watchdog::kicker thread: state + utime+stime (fields 3,14,15)
    kc=$($BB grep -l '^Watchdog' /proc/$app/task/*/comm 2>/dev/null | $BB head -1)
    ktid=${kc%/comm}; ktid=${ktid##*/}
    kstat=$($BB awk '{print $3, $14+$15}' "${kc%comm}stat" 2>/dev/null)
    [ -n "$kstat" ] || kstat="? ?"
    wleft=$(/bin/wdog 2>/dev/null | $BB sed -n 's/^watchdog time left *//p')
    echo "$up app=$app st=$st nthr=$nthr d=$dcount kick=$ktid[$kstat] wleft=${wleft:-?} load=$($BB cat /proc/loadavg) memfree=$($BB awk '/MemFree/{print $2}' /proc/meminfo)" >> "$LOG"
    if [ "$dumped" = 0 ] && [ "$dd" -ge 2 ]; then
      dumped=1
      {
        echo "=== hang dump uptime=$up app=$app st=$st d=$dcount"
        for t in /proc/$app/task/*; do
          echo "-- tid ${t#/proc/$app/task/} comm=$($BB cat "$t/comm" 2>/dev/null) st=$($BB awk '{print $3}' "$t/stat" 2>/dev/null) wchan=$($BB cat "$t/wchan" 2>/dev/null)"
        done
        echo "=== loadavg $($BB cat /proc/loadavg)"
        echo "=== meminfo"; $BB grep -E 'MemFree|MemAvailable|SwapFree' /proc/meminfo
        echo "=== dmesg tail"; $BB dmesg | $BB tail -40
      } > "$HANG" 2>&1
    fi
  else
    echo "$up app=MISSING wleft=$(/bin/wdog 2>/dev/null | $BB sed -n 's/^watchdog time left *//p')" >> "$LOG"
  fi
  $BB sleep 2
done
