#!/tmp/appstore/bin/busybox sh
# Hand borrowed channel slots back to their official apps.
#
# A slot is a donor channel id (store.conf SLOTS) whose package is temporarily
# replaced with a library app.  After that app has been in the foreground and
# the user leaves it, this watcher unmounts the replaced package and restores
# the donor's own zip.  Runs detached in the real root namespace.
# Leave the chain app's plugin cgroup (Application tears it down on close).
echo $$ > /dev/cgroup/memory/cgroup.procs 2>/dev/null
echo $$ > /dev/cgroup/cpu/cgroup.procs 2>/dev/null
AC=/nvram/appstore
RT=/tmp/appstore
BB=$RT/bin/busybox
[ -x "$BB" ] || BB=/bin/busybox
ECP=http://127.0.0.1:8060
[ -f "$AC/store.conf" ] && . "$AC/store.conf"
SLOTS=${SLOTS:-}

"$BB" mkdir -p "$RT/run" "$AC/run"
# pidfile in /nvram so setup.sh can stop the previous instance (the runtime
# /tmp/appstore is wiped on every root cycle).
echo $$ > "$AC/run/slotwatch.pid"

active() {
    "$BB" wget -q -O - "$ECP/query/active-app" 2>/dev/null |
        "$BB" sed -n 's/.*<app id="\([^"]*\)".*/\1/p' | "$BB" head -1
}

title_of() {
    "$BB" unzip -p "$AC/library/$1" manifest 2>/dev/null |
        "$BB" sed -n 's/^title=//p' | "$BB" head -1
}

find_dir() {
    title=$1; best=""
    for d in /tmp/plugin/*/pkg:; do
        [ -d "$d" ] || continue
        t=$("$BB" sed -n 's/^title=//p' "$d/manifest" 2>/dev/null | "$BB" head -1)
        [ "$t" = "$title" ] || continue
        if [ -z "$best" ] || [ "$d" -nt "$best" ]; then best=$d; fi
    done
    printf '%s' "$best"
}

while true; do
    aid=$(active)
    for s in $SLOTS; do
        R=$AC/slots/$s.restore
        [ -f "$R" ] || continue
        name=$("$BB" cat "$AC/slots/$s.name" 2>/dev/null)
        if [ "$aid" = "$s" ]; then
            # Remember which plugin dir belongs to this slot while it runs.
            if [ ! -s "$AC/slots/$s.dir" ] && [ -n "$name" ]; then
                d=$(find_dir "$(title_of "$name")")
                [ -n "$d" ] && printf '%s\n' "$d" > "$AC/slots/$s.dir"
            fi
            continue
        fi
        # Grace period: the app may still be starting/foregrounding.
        ts=$("$BB" cat "$R" 2>/dev/null); now=$("$BB" date +%s)
        [ $((now - ${ts:-0})) -ge 20 ] || continue
        d=$("$BB" cat "$AC/slots/$s.dir" 2>/dev/null)
        if [ -n "$d" ]; then
            "$BB" umount "$d" 2>/dev/null || "$BB" umount -l "$d" 2>/dev/null
        fi
        if [ -f "$AC/backup/$s.orig.zip" ]; then
            "$BB" cp -f "$AC/backup/$s.orig.zip" "/nvram/plugins/$s.zip"
        else
            "$BB" rm -f "/nvram/plugins/$s.zip"
        fi
        "$BB" rm -f "$AC/slots/$s.name" "$AC/slots/$s.dir" "$R"
    done
    "$BB" sleep 5
done
