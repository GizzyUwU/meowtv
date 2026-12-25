#!/bin/busybox sh
# Install the Gizzy Store package into the dev slot through the loopback store
# API (which POSTs to the dev web server's plugin_install on :80).
#
# Runs in the REAL root namespace (setup.sh launches it with chroot $REAL +
# setsid) so it survives the foreground app closing: installing the dev
# package makes Application consume /nvram/incoming/dev.zip, which can end the
# BBC Sounds session that holds the root shell's sandbox (/tmp/own).
#
# The swup_check timestamp decides which plugin_install handler runs (see
# below); the retry loop is a safety net for 577 / transient failures.
# Success = dev.status "Install Success." AND the Gizzy Store package mounted
# under /tmp/plugin.  Log: /nvram/appstore/run/install.log
# Leave the chain app's plugin cgroup: Application tears that cgroup down when
# it closes the channel; this helper must survive to finish the install.
echo $$ > /dev/cgroup/memory/cgroup.procs 2>/dev/null
echo $$ > /dev/cgroup/cpu/cgroup.procs 2>/dev/null
BB=${STORE_BB:-/tmp/appstore/bin/busybox}
[ -x "$BB" ] || BB=/bin/busybox
NVRAM=${STORE_NVRAM:-/nvram}
AC=${STORE_ROOT:-$NVRAM/appstore}
TOK=$("$BB" cat "$AC/token" 2>/dev/null)
DEVSTATUS=${DEVCGI_HOME:-/www}/cgi-bin/pkgs/dev.status
LOG=$AC/run/install.log
# Test hook: wait while /nvram/appstore/pause_install exists (used to hold
# the chain open at the app-close step while debugging; absent normally).
while [ -f "$AC/pause_install" ]; do "$BB" sleep 1; done
"$BB" mkdir -p "$AC/run" 2>/dev/null
: > "$LOG"
log() { echo "$@" >> "$LOG"; }
STEPS=/nvram/appstore/run/steps.log
step() {
    echo "$("$BB" cut -d' ' -f1 /proc/uptime 2>/dev/null) install: $*" >> "$STEPS" 2>/dev/null
    echo "install: $*" > /dev/kmsg 2>/dev/null
}

dev_mounted() {
    for m in /tmp/plugin/*/pkg:/manifest; do
        [ -f "$m" ] || continue
        "$BB" grep -q '^title=Gizzy Store' "$m" 2>/dev/null && return 0
    done
    return 1
}

# Close the chain app (BBC Sounds, 581836) before installing.  The dev install
# makes Application close the foreground channel itself, which sometimes
# stalls Application and trips its watchdog (device reset).  This helper runs
# detached in the real root namespace, so it survives the sandbox teardown;
# pressing Home first means the install has no foreground app to close.
step "closing chain app via ECP Home"
"$BB" wget -q -O /dev/null --post-data="" \
    "http://127.0.0.1:8060/keypress/Home" 2>/dev/null
n=0
while [ "$n" -lt 10 ]; do
    a=$("$BB" wget -q -O - "http://127.0.0.1:8060/query/active-app" 2>/dev/null)
    case "$a" in
        *'type="home"'*) break ;;
    esac
    "$BB" sleep 1
    n=$((n + 1))
done
step "chain app closed after ${n}s"
"$BB" sleep 2

installed=0
status=""
attempt=0
while [ "$attempt" -lt 6 ]; do
    attempt=$((attempt + 1))
    # Drop anything staged so the installer does not short-circuit with
    # "Identical to previous version -- not replacing."
    "$BB" rm -f "$NVRAM/incoming/dev.zip" "$NVRAM/incoming/dev.zip.info" \
        "$NVRAM/incoming/dev.zip.info.md5" "$NVRAM/incoming/dev.zip.md5" \
        "$NVRAM/incoming/dev.zip.metadata.json" 2>/dev/null
    # plugin_install reads the epoch from /incoming/swup_check and takes the
    # install handler only when 1 <= now - ts <= 432000 (5 days, unsigned
    # compare after `now - ts - 1 > 431999`): missing, older than 5 days,
    # future, OR equal to now all go to the software-update handler, which
    # exits after the first field -> mongoose 577.  A fresh `date +%s` is
    # equal to now for the first second, which is what made installs flaky;
    # write a timestamp an hour in the past instead.
    ts=$("$BB" date +%s)
    "$BB" echo $((ts - 3600)) > "$NVRAM/incoming/swup_check" 2>/dev/null
    "$BB" chmod 666 "$NVRAM/incoming/swup_check" 2>/dev/null
    step "attempt $attempt POST"
    resp=$("$BB" wget -q -O - --post-data="" \
        "http://127.0.0.1:18080/cgi-bin/api/install?name=gizzy-store.zip&launch=0&t=$TOK" \
        2>/dev/null)
    log "attempt $attempt: $(printf '%s' "$resp" | "$BB" head -c 400)"
    step "attempt $attempt resp: $(printf '%s' "$resp" | "$BB" head -c 120)"
    badresp=0
    case "$resp" in
        *'"ok":true'*) ;;
        *) badresp=1 ;;
    esac
    case "$resp" in
        *577*|*'Internal Server Error'*|*'Connection refused'*) badresp=1 ;;
    esac
    # Wait for the installer status and the plugin mount (the mount trails the
    # status write by a few seconds).  A failed POST is retried promptly.
    n=0
    while [ "$n" -lt 15 ]; do
        status=$("$BB" cat "$DEVSTATUS" 2>/dev/null)
        if dev_mounted && printf '%s' "$status" | "$BB" grep -q 'Install Success'; then
            installed=1
            break
        fi
        if [ "$badresp" = 1 ] && [ "$n" -ge 2 ]; then break; fi
        "$BB" sleep 1
        n=$((n + 1))
    done
    [ "$installed" = 1 ] && break
    "$BB" sleep 1
done
if [ "$installed" = 1 ]; then
    log "== store UI channel installed (not launched) attempt=$attempt"
    step "installed attempt=$attempt"
    exit 0
fi
log "!! store UI channel install failed (dev.status: ${status:-none})"
step "FAILED status=${status:-none}"
exit 1
