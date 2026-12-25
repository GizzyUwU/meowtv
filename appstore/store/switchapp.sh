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
RT=/tmp/appstore
B=http://127.0.0.1:18080/cgi-bin/api
ECP=http://127.0.0.1:8060
ST=$AC/run/switch.status
# Privileged API actions need the persistent store token even from loopback.
TOK=$("$BB" cat "$AC/token" 2>/dev/null)

say() {
    echo "$*" >> "$ST"
    "$BB" wget -q -O - "$B/log?msg=switch_$1" 2>/dev/null
}
post() { "$BB" wget -q -O - --post-data="" "$1" 2>/dev/null; }

wait_job() {
    i=0
    while [ -f "$AC/helper.job" ] && [ $i -lt 200 ]; do
        "$BB" usleep 200000; i=$((i + 1))
    done
}

run_helper() { # mode app ; returns 1 if the helper did not finish the job
    # The helper is bundled with the store (tools/reghelper.zip) and installed
    # straight into devlib, so it does not depend on a reghelper.zip sitting
    # in the user-visible library.
    hz=$AC/tools/reghelper.zip
    [ -f "$hz" ] || hz=$RT/tools/reghelper.zip
    [ -f "$hz" ] || return 1
    post "$B/helper_job_set?mode=$1&app=$2&t=$TOK"
    # helper_install writes the installed zip's md5 to this marker;
    # install_lib removes it when an app replaces the helper, so save+restore
    # in one switch only installs once, and a store update with a newer
    # helper always reinstalls it.
    hmd5=$("$BB" md5sum "$hz" 2>/dev/null | "$BB" cut -d' ' -f1)
    imd5=$("$BB" cat "$RT/run/helper.installed" 2>/dev/null | "$BB" head -1)
    if [ -z "$hmd5" ] || [ "$hmd5" != "$imd5" ]; then
        post "$B/helper_install?t=$TOK"
        imd5=$("$BB" cat "$RT/run/helper.installed" 2>/dev/null | "$BB" head -1)
        if [ -z "$hmd5" ] || [ "$hmd5" != "$imd5" ]; then
            "$BB" rm -f "$AC/helper.job"
            return 1
        fi
    fi
    post "$ECP/launch/devlib"
    wait_job
    if [ -f "$AC/helper.job" ]; then
        # Timed out: the helper never reported; do not pretend it ran.
        "$BB" rm -f "$AC/helper.job"
        return 1
    fi
    post "$ECP/keypress/Home"
    "$BB" usleep 500000
    return 0
}

active_id() {
    "$BB" wget -q -O - "$ECP/query/active-app" 2>/dev/null |
        "$BB" sed -n 's/.*<app id="\([^"]*\)".*/\1/p' | "$BB" head -1
}

target=$1
[ -n "$target" ] || exit 1
"$BB" mkdir -p "$AC/run"
: > "$ST"
CLEAN=$AC/run/registry.clean

case "$target" in
delete:*)
    app=${target#delete:}
    say "delete_$app"
    cur=$("$BB" cat "$AC/devlib.name" 2>/dev/null)
    was_dev=0
    [ "$(active_id)" = dev ] && was_dev=1
    if [ "$cur" = "$app" ]; then
        # The app is the one installed in devlib: wipe the live devlib
        # registry through the helper (the slot is single-app).
        if run_helper clear "$app"; then
            "$BB" touch "$CLEAN"
        fi
        "$BB" rm -f "$AC/devlib.name"
    fi
    "$BB" rm -rf "$AC/data/$app"
    say deleted
    # The helper ran in devlib and closed the store channel; bring the store
    # back if it was the foreground app when delete was requested.
    [ "$was_dev" = 1 ] && post "$ECP/launch/dev"
    exit 0
    ;;
esac
cur=$("$BB" cat "$AC/devlib.name" 2>/dev/null)
say "start_${cur}_to_${target}"

if [ "$cur" = "$target" ]; then
    post "$B/launch_lib?t=$TOK"
    say launched
    exit 0
fi

if [ -n "$cur" ]; then
    if run_helper save "$cur"; then
        "$BB" rm -f "$CLEAN"
        say saved
    else
        say save_failed
        exit 1
    fi
fi

# The target always starts from its own snapshot or an empty registry; never
# from the previous app's data.  Skip the wipe only when the registry is
# known empty (registry.clean) and the target has no snapshot.
if [ -f "$AC/data/$target/registry.json" ] || [ ! -f "$CLEAN" ]; then
    if run_helper restore "$target"; then
        if [ -f "$AC/data/$target/registry.json" ]; then
            "$BB" rm -f "$CLEAN"
        else
            "$BB" touch "$CLEAN"
        fi
        say restored
    else
        say restore_failed
        [ -n "$cur" ] && post "$B/install_lib?name=$cur&launch=0&track=0&t=$TOK"
        exit 1
    fi
fi

post "$B/install_lib?name=$target&launch=1&t=$TOK"
say done
