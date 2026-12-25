#!/tmp/appstore/bin/busybox sh
# Watch the foreground app over ECP and log app transitions (diagnostics).
# Per-app saved registry data is handled by the registry helper's snapshots
# (data/<app>/registry.json); no tarballs are kept here (the old
# snap-*.tar copies duplicated /nvram/reg + plugin_persist per app).
# The log is capped at 64 KB.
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

prev=""
while true; do
    cur=$(active_id)
    if [ "$cur" != "$prev" ]; then
        echo "$("$BB" date +%s) app $prev -> $cur" >> "$AC/run/appwatch.log"
        logcap
        prev=$cur
    fi
    "$BB" sleep 2
done
