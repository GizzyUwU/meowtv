#!/tmp/appstore/bin/busybox sh
# Watch the foreground app over ECP and snapshot the persistent registry when
# a devlib app closes.  Read-only: it never writes the live registry.
#
# Snapshots land in /nvram/appstore/data/<app>/snap-<ts>.tar (last 2 kept).
# Restoring them automatically would mean writing under the running registry
# service, so restore is left manual for now.  The log is capped at 64 KB.
# Leave the chain app's plugin cgroup (Application tears it down on close).
echo $$ > /dev/cgroup/memory/cgroup.procs 2>/dev/null
echo $$ > /dev/cgroup/cpu/cgroup.procs 2>/dev/null
AC=/nvram/appstore
RT=/tmp/appstore
BB=$RT/bin/busybox
[ -x "$BB" ] || BB=/bin/busybox
ECP=http://127.0.0.1:8060

"$BB" mkdir -p "$RT/run" "$AC/run" "$AC/data"
# pidfile in /nvram so setup.sh can stop the previous instance (the runtime
# /tmp/appstore is wiped on every root cycle).
echo $$ > "$AC/run/appwatch.pid"

active_id() {
    "$BB" wget -q -O - "$ECP/query/active-app" 2>/dev/null |
        "$BB" sed -n 's/.*<app id="\([^"]*\)".*/\1/p' | "$BB" head -1
}

logcap() {
    L=$AC/run/appwatch.log
    sz=$("$BB" wc -c < "$L" 2>/dev/null)
    if [ "${sz:-0}" -gt 65536 ]; then
        "$BB" tail -n 100 "$L" > "$L.tmp" 2>/dev/null && "$BB" mv -f "$L.tmp" "$L"
    fi
}

snapshot() {
    name=$1
    [ -n "$name" ] || return 0
    # Stale devlib.name after a reboot: only snapshot packages still in the
    # library (prune_store in setup.sh drops orphaned data dirs too).
    [ -f "$AC/library/$name" ] || return 0
    d=$AC/data/$name
    "$BB" mkdir -p "$d"
    ts=$("$BB" date +%s)
    "$BB" tar -cf "$d/snap-$ts.tar" -C /nvram reg plugin_persist 2>/dev/null
    # keep the newest two snapshots
    "$BB" ls -1t "$d"/snap-*.tar 2>/dev/null | "$BB" tail -n +3 |
        while read -r f; do "$BB" rm -f "$f"; done
    echo "$ts snapshot $name $("$BB" ls -la "$d/snap-$ts.tar" 2>/dev/null | "$BB" awk '{print $5}')" \
        >> "$AC/run/appwatch.log"
    logcap
}

prev=""
while true; do
    cur=$(active_id)
    if [ "$cur" != "$prev" ]; then
        echo "$("$BB" date +%s) app $prev -> $cur" >> "$AC/run/appwatch.log"
        logcap
        if [ "$prev" = devlib ]; then
            snapshot "$("$BB" cat "$AC/devlib.name" 2>/dev/null)"
        fi
        prev=$cur
    fi
    "$BB" sleep 2
done
