#!/tmp/appstore/bin/busybox sh
# Switch the app in the devlib slot, carrying its saved registry data along.
#
#   1. run reghelper in devlib and save the current app's registry
#   2. run reghelper again and restore the target app's snapshot (if any)
#   3. install the target into devlib and launch it
#
# The store itself stays installed in the dev slot.  Progress goes to
# /nvram/appstore/run/switch.status and the store log.
BB=/tmp/appstore/bin/busybox
AC=/nvram/appstore
B=http://127.0.0.1:18080/cgi-bin/api
ECP=http://127.0.0.1:8060
ST=$AC/run/switch.status

say() {
    echo "$*" >> "$ST"
    "$BB" wget -q -O - "$B/log?msg=switch_$1" 2>/dev/null
}
post() { "$BB" wget -q -O - --post-data="" "$1" 2>/dev/null; }

wait_job() {
    i=0
    while [ -f "$AC/helper.job" ] && [ $i -lt 40 ]; do
        "$BB" sleep 1; i=$((i + 1))
    done
}

run_helper() { # mode app
    post "$B/helper_job_set?mode=$1&app=$2"
    post "$B/install_lib?name=reghelper.zip&launch=0&track=0"
    post "$ECP/launch/devlib"
    wait_job
    post "$ECP/keypress/Home"
    "$BB" sleep 3
}

target=$1
[ -n "$target" ] || exit 1
"$BB" mkdir -p "$AC/run"
: > "$ST"

case "$target" in
delete:*)
    app=${target#delete:}
    say "delete_$app"
    run_helper clear "$app"
    "$BB" rm -rf "$AC/data/$app"
    "$BB" rm -f "$AC/devlib.name"
    say deleted
    exit 0
    ;;
esac
cur=$("$BB" cat "$AC/devlib.name" 2>/dev/null)
say "start_${cur}_to_${target}"

if [ "$cur" = "$target" ]; then
    post "$B/launch_lib"
    say launched
    exit 0
fi

if [ -n "$cur" ]; then
    run_helper save "$cur"
    say saved
fi

if [ -f "$AC/data/$target/registry.json" ]; then
    run_helper restore "$target"
    say restored
fi

post "$B/install_lib?name=$target&launch=1"
say done
