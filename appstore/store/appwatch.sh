#!/tmp/appstore/bin/busybox sh
# Watch the foreground app over ECP and snapshot the persistent registry when
# a devlib app closes.  Read-only: it never writes the live registry.
#
# Snapshots land in /nvram/appstore/data/<app>/snap-<ts>.tar (last 3 kept).
# Restoring them automatically would mean writing under the running registry
# service, so restore is left manual for now.
# Leave the chain app's plugin cgroup (Application tears it down on close).
echo $$ > /dev/cgroup/memory/cgroup.procs 2>/dev/null
echo $$ > /dev/cgroup/cpu/cgroup.procs 2>/dev/null
AC=/nvram/appstore
RT=/tmp/appstore
BB=$RT/bin/busybox
[ -x "$BB" ] || BB=/bin/busybox
ECP=http://127.0.0.1:8060

"$BB" mkdir -p "$RT/run" "$AC/run" "$AC/data"
echo $$ > "$RT/run/appwatch.pid"

active_id() {
    "$BB" wget -q -O - "$ECP/query/active-app" 2>/dev/null |
        "$BB" sed -n 's/.*<app id="\([^"]*\)".*/\1/p' | "$BB" head -1
}

snapshot() {
    name=$1
    [ -n "$name" ] || return 0
    d=$AC/data/$name
    "$BB" mkdir -p "$d"
    ts=$("$BB" date +%s)
    "$BB" tar -cf "$d/snap-$ts.tar" -C /nvram reg plugin_persist 2>/dev/null
    # keep the newest three snapshots
    "$BB" ls -1t "$d"/snap-*.tar 2>/dev/null | "$BB" tail -n +4 |
        while read -r f; do "$BB" rm -f "$f"; done
    echo "$ts snapshot $name $("$BB" ls -la "$d/snap-$ts.tar" 2>/dev/null | "$BB" awk '{print $5}')" \
        >> "$AC/run/appwatch.log"
}

prev=""
while true; do
    cur=$(active_id)
    if [ "$cur" != "$prev" ]; then
        echo "$("$BB" date +%s) app $prev -> $cur" >> "$AC/run/appwatch.log"
        if [ "$prev" = devlib ]; then
            snapshot "$("$BB" cat "$AC/devlib.name" 2>/dev/null)"
        fi
        prev=$cur
    fi
    "$BB" sleep 2
done
