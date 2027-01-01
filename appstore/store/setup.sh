#!/tmp/appstore/bin/busybox sh
# Deploy the store on the device and start it.
#
# The app root shell is chrooted in a sandbox.  After patch6, /proc/1/root is
# the real rootfs, so we keep canonical files in /nvram/appstore and put the
# executable runtime in the real root's /tmp/appstore (the real /nvram mount
# is noexec).  The daemon itself is launched with chroot /proc/1/root so it
# runs in the real root namespace and sees /nvram, /tmp and /www directly.
#
# Expects /tmp/own/busybox from the root harness, or restores it from
# /nvram/appstore/busybox.gz (the boot-hook path, where /tmp is fresh and the
# rootfs busybox has no httpd/chroot applets).  Idempotent.
# The PC-free chain execs us with an empty environment: always set PATH.
PATH=/bin:/usr/bin:/usr/sbin:/sbin
export PATH
BB=/tmp/own/busybox
[ -x "$BB" ] || BB=/tmp/appstore/bin/busybox
if [ ! -x "$BB" ] && [ -f /nvram/appstore/busybox.gz ]; then
    /bin/busybox mkdir -p /tmp/own 2>/dev/null
    if /bin/busybox gzip -dc /nvram/appstore/busybox.gz > /tmp/own/busybox.new 2>/dev/null &&
       /bin/busybox chmod 755 /tmp/own/busybox.new 2>/dev/null &&
       /bin/busybox mv -f /tmp/own/busybox.new /tmp/own/busybox 2>/dev/null; then
        BB=/tmp/own/busybox
    else
        /bin/busybox rm -f /tmp/own/busybox.new 2>/dev/null
    fi
fi
if [ ! -x "$BB" ]; then
    echo "!! no usable busybox (missing /tmp/own/busybox and busybox.gz)"
    exit 1
fi
# The runtime dir is recreated below; if the only busybox is inside it, keep a
# copy outside first.
case "$BB" in
    /tmp/appstore/*|*/tmp/appstore/*)
        if [ -x "$BB" ]; then
            "$BB" mkdir -p /tmp/own 2>/dev/null
            "$BB" cp -f "$BB" /tmp/own/busybox 2>/dev/null && BB=/tmp/own/busybox
        fi ;;
esac
# Single-instance guard: the boot hook and an exploit chain can overlap.
SETUP_LOCK=/tmp/appstore.setup.lock
if "$BB" mkdir "$SETUP_LOCK" 2>/dev/null; then
    :
else
    old=$("$BB" cat "$SETUP_LOCK/pid" 2>/dev/null)
    if [ -n "$old" ] && "$BB" kill -0 "$old" 2>/dev/null; then
        echo "!! setup.sh already running (pid $old); exiting"
        exit 0
    fi
    "$BB" rm -rf "$SETUP_LOCK" 2>/dev/null
    if ! "$BB" mkdir "$SETUP_LOCK" 2>/dev/null; then
        echo "!! could not acquire $SETUP_LOCK; exiting"
        exit 0
    fi
fi
echo $$ > "$SETUP_LOCK/pid" 2>/dev/null
trap '"$BB" rm -rf "$SETUP_LOCK" 2>/dev/null' EXIT
trap '"$BB" rm -rf "$SETUP_LOCK" 2>/dev/null; exit 1' HUP INT TERM
REAL=${STORE_REAL_ROOT:-/proc/1/root}
NVRAM=${STORE_NVRAM:-$REAL/nvram}
DATA=${STORE_ROOT_DATA:-$NVRAM/appstore}
RT=${STORE_RUNTIME_OUTER:-$REAL/tmp/appstore}

# Make sure the real rootfs view is mounted (/proc may be gone after session
# teardown).
if [ ! -d "$NVRAM" ]; then
    "$BB" mkdir -p /proc 2>/dev/null
    "$BB" mount -t proc proc /proc 2>/dev/null
fi
if [ ! -d "$NVRAM" ]; then
    echo "!! real /nvram not accessible at $NVRAM (patch6 not done?)"
    exit 1
fi

# --- diagnostics: keep this run's logs for post-mortem ---------------------
# /nvram survives the watchdog reboot that a dead Application triggers, so
# capture the kernel log (includes Application[...] lines and autostart's
# "Application exit without intent to restart") plus uptime-stamped step
# markers.  Previous run's logs are rotated to *.prev.log (read them on the
# next root shell).
RUN=$DATA/run
"$BB" mkdir -p "$RUN" 2>/dev/null
for f in kmsg steps install hb hang; do
    [ -f "$RUN/$f.log" ] && "$BB" mv -f "$RUN/$f.log" "$RUN/$f.prev.log" 2>/dev/null
done
step() {
    echo "$("$BB" cut -d' ' -f1 /proc/uptime 2>/dev/null) $*" >> "$RUN/steps.log" 2>/dev/null
    "$BB" chroot "$REAL" /bin/busybox sh -c "echo 'store: $*' > /dev/kmsg" 2>/dev/null
}
# Stop a helper recorded in a pidfile, but only if that pid still runs a
# command matching $2 (a stale pidfile from before a reboot must not kill an
# unrelated process).
kill_pidfile() {
    [ -f "$1" ] || return 0
    p=$("$BB" cat "$1" 2>/dev/null)
    [ -n "$p" ] || return 0
    if [ -r "/proc/$p/cmdline" ] &&
       "$BB" tr '\0' ' ' 2>/dev/null < "/proc/$p/cmdline" | "$BB" grep -q "$2"; then
        "$BB" kill "$p" 2>/dev/null
    fi
}
if [ "${STORE_BOOT:-0}" = 1 ]; then
    step "boot auto-install start"
fi
step "setup start"
# Unique per-run id: the PC (appstore/restore.sh) reads it from the streamed
# root log to prove that devweb's /nvram/appstore/run/setup.log belongs to
# this run when the root shell stream dies mid-chain (the dev install closes
# the chain app and tears down the plugin sandbox).
RUNID=$("$BB" hexdump -n 8 -v -e '/1 "%02x"' /dev/urandom 2>/dev/null)
[ -n "$RUNID" ] || RUNID="$$-$("$BB" cut -d' ' -f1 /proc/uptime 2>/dev/null)"
echo "== setup run $RUNID"

# --- keep the exploit's /nvram footprint small ------------------------------
# /nvram is shared with the stock channel packages (~80% used).  Prune
# orphaned store artifacts (icons/data/backups for packages or slots that no
# longer exist) and, if free space is still low, drop caches/logs so the
# chain and install never run the device out of space.
prune_store() {
    for f in "$DATA"/icons/*; do
        [ -f "$f" ] || continue
        n=${f##*/}; n=${n%.ct}
        [ -f "$DATA/library/$n" ] || "$BB" rm -f "$f" "$f.ct" 2>/dev/null
    done
    for d in "$DATA"/data/*; do
        [ -d "$d" ] || continue
        n=${d##*/}
        case "$n" in
            *_restored|*_cleared) "$BB" rm -rf "$d" 2>/dev/null; continue ;;
        esac
        [ -f "$DATA/library/$n" ] || "$BB" rm -rf "$d" 2>/dev/null
    done
    # Old appwatch tarballs (unused; registry snapshots are registry.json).
    "$BB" rm -f "$DATA"/data/*/snap-*.tar 2>/dev/null
    # Old/rotated logs; trim oversized current logs to 64 KB.  Keep the
    # previous run's hang/heartbeat/kernel logs: if a chain run ends in a
    # watchdog reboot they are the only evidence of why (trimmed below).
    for f in "$RUN"/*.prev.log; do
        [ -f "$f" ] || continue
        case "${f##*/}" in
            hang.prev.log|hb.prev.log|kmsg.prev.log) continue ;;
        esac
        "$BB" rm -f "$f" 2>/dev/null
    done
    "$BB" rm -f "$RUN/kmsg.log.1" "$RUN/switch.status" 2>/dev/null
    for f in "$RUN"/*.log; do
        [ -f "$f" ] || continue
        sz=$("$BB" wc -c < "$f" 2>/dev/null)
        if [ "${sz:-0}" -gt 65536 ]; then
            "$BB" tail -c 65536 "$f" > "$f.tmp" 2>/dev/null && "$BB" mv -f "$f.tmp" "$f"
        fi
    done
    for f in "$DATA"/backup/*.orig.zip "$DATA"/backup/*.unloaded.orig "$DATA"/backup/*.zip; do
        [ -e "$f" ] || continue
        s=${f##*/}; s=${s%.orig.zip}; s=${s%.unloaded.orig}; s=${s%.zip}
        [ -f "$DATA/slots/$s.name" ] || "$BB" rm -rf "$f" 2>/dev/null
    done
    for f in "$DATA"/slots/*.dir; do
        [ -f "$f" ] || continue
        s=${f##*/}; s=${s%.dir}
        [ -f "$DATA/slots/$s.name" ] || "$BB" rm -f "$f" 2>/dev/null
    done
}
nvram_free_kb() {
    # statfs directly on the directory: df relies on the current mount table,
    # which in the sandbox does not list the real root's /nvram mount.
    set -- $("$BB" stat -f -c '%f %S' "$NVRAM" 2>/dev/null)
    if [ -n "$1" ] && [ -n "$2" ]; then
        echo $(( $1 * $2 / 1024 ))
    else
        "$BB" df -k "$NVRAM" 2>/dev/null | "$BB" awk 'END {print $4}'
    fi
}
prune_store
freekb=$(nvram_free_kb)
if [ "${freekb:-0}" -lt 20480 ]; then
    step "low space: ${freekb}KB free, pruning caches"
    "$BB" rm -f "$RUN/kmsg.log.1" "$RUN/appwatch.log" "$RUN/hang.log" "$RUN/hb.log" 2>/dev/null
    for f in "$DATA"/data/*/snap-*.tar; do
        [ -f "$f" ] && "$BB" rm -f "$f" 2>/dev/null
    done
    for f in "$DATA"/icons/*; do
        [ -f "$f" ] && "$BB" rm -f "$f" 2>/dev/null
    done
    freekb=$(nvram_free_kb)
fi
step "space: ${freekb:-?}KB free"

kill_pidfile "$RUN/kmsg.pid" kmsg
if [ -f "$DATA/kmsglog.sh" ]; then
    "$BB" chroot "$REAL" /bin/busybox setsid /bin/busybox sh /nvram/appstore/kmsglog.sh \
        >/dev/null 2>&1 </dev/null &
else
    "$BB" chroot "$REAL" /bin/busybox setsid /bin/busybox sh -c \
        'echo $$ > /dev/cgroup/memory/cgroup.procs 2>/dev/null; echo $$ > /dev/cgroup/cpu/cgroup.procs 2>/dev/null; exec cat /dev/kmsg > /nvram/appstore/run/kmsg.log 2>&1' \
        >/dev/null 2>&1 </dev/null &
fi
echo $! > "$RUN/kmsg.pid" 2>/dev/null
# Heartbeat/hang monitor: logs Application's state + ECP responsiveness and
# dumps kernel stacks if it wedges (see hbmon.sh).  Exits after 4 minutes.
if [ -f "$DATA/hbmon.sh" ]; then
    kill_pidfile "$RUN/hb.pid" hbmon.sh
    "$BB" chroot "$REAL" /bin/busybox setsid /bin/busybox sh /nvram/appstore/hbmon.sh \
        >/dev/null 2>&1 </dev/null &
    echo $! > "$RUN/hb.pid" 2>/dev/null
fi

# Remove any fw.channels.force-keep-list override an earlier build wrote: it is
# not what keeps the gated package (the matching desc cache is), and fw.*
# flags are not a persistence mechanism we rely on.  -ro clears all overrides;
# the BLOCK_UPDATES block below re-adds the two SWUP flags right after.
if [ -x "$REAL/bin/ConfigService" ]; then
    case "$("$BB" chroot "$REAL" /bin/ConfigService -lo 2>&1)" in
        *fw.channels.force-keep-list*)
            "$BB" chroot "$REAL" /bin/ConfigService -ro 2>/dev/null
            echo "== config overrides: removed legacy force-keep-list"
            ;;
    esac
fi

# Block software updates with persistent ConfigService overrides.  /etc/hosts
# lives on the RAM-backed rootfs and would not survive a reboot; the config DB
# is in /nvram.  BLOCK_UPDATES=0 in store.conf re-enables updates.
if [ "${BLOCK_UPDATES:-1}" = 1 ] && [ -x "$REAL/bin/ConfigService" ]; then
    "$BB" chroot "$REAL" /bin/ConfigService -so fw.swup.update.on.boot=false 2>/dev/null
    "$BB" chroot "$REAL" /bin/ConfigService -so fw.swup.update.on.boot.force=false 2>/dev/null
    echo "== software updates blocked (fw.swup.update.on.boot=false)"
fi

# --- boot auto-launch app ----------------------------------------------------
# /nvram/ServiceConfig.json holds the device's config overrides; its
# fw.auto-launch-channel.id is the app the firmware launches after boot (NOW
# 26614 on a stock NowTV).  POC_BOOT_APP comes from config.jsonc
# device.bootApp via root_patch.py; "" = no auto-launch.  The value is saved
# to $DATA/bootapp so PC-free root cycles re-apply the same setting.
BOOTAPP=""
if [ "${POC_BOOT_APP+x}" = x ]; then
    BOOTAPP=$POC_BOOT_APP
    "$BB" printf '%s' "$BOOTAPP" > "$DATA/bootapp" 2>/dev/null
elif [ -f "$DATA/bootapp" ]; then
    BOOTAPP=$("$BB" cat "$DATA/bootapp" 2>/dev/null)
fi
case "$BOOTAPP" in
    *[!A-Za-z0-9_-]*)
        echo "!! bootApp '$BOOTAPP' is not an app id - ignoring"
        BOOTAPP="" ;;
esac
apply_boot_app() {
    cfgf=$REAL/nvram/ServiceConfig.json
    if [ ! -f "$cfgf" ]; then
        echo "!! bootApp: $cfgf missing"
        return 0
    fi
    tmp=$RUN/ServiceConfig.tmp
    "$BB" awk -v app="$BOOTAPP" '
        BEGIN { found = 0; ins = 0 }
        {
            line = $0
            key = "\"fw.auto-launch-channel.id\":\""
            p = index(line, key)
            if (p > 0) {
                pre = substr(line, 1, p + length(key) - 1)
                rest = substr(line, p + length(key))
                q = index(rest, "\"")
                if (q > 0) { line = pre app substr(rest, q); found = 1 }
            }
            lines[NR] = line
            if (!found && ins == 0 && index(line, "\"config\":{") > 0) ins = NR
        }
        END {
            out = ""
            for (i = 1; i <= NR; i++) {
                l = lines[i]
                if (!found && i == ins) {
                    c = index(l, "\"config\":{")
                    l = substr(l, 1, c + 9) key app "\"," substr(l, c + 10)
                }
                out = out (i > 1 ? "\n" : "") l
            }
            printf "%s", out
        }
    ' "$cfgf" > "$tmp" 2>/dev/null
    if [ -s "$tmp" ]; then
        if ! "$BB" cmp -s "$cfgf" "$tmp"; then
            "$BB" cat "$tmp" > "$cfgf"
            echo "== boot auto-launch app: '${BOOTAPP:-none}' (fw.auto-launch-channel.id)"
        fi
    else
        echo "!! bootApp: could not update $cfgf"
    fi
    "$BB" rm -f "$tmp" 2>/dev/null
}
apply_boot_app

# --- persistence method: bootHook (default) or gated BBC Sounds backup -------
# The store bundle carries persist_method (written by appstore/deploy.sh from
# config.jsonc persistence.method). Anything other than "gated" selects the
# RootKu boot hook; the gated BBC Sounds wrapper is only staged/armed when
# explicitly requested.
PERSIST_METHOD=bootHook
if [ -f "$DATA/persist_method" ]; then
    PERSIST_METHOD=$("$BB" head -n 1 "$DATA/persist_method" 2>/dev/null | "$BB" tr -d '\r\n ')
fi
case "$PERSIST_METHOD" in
    gated|gatedPackage|bbcSounds|sounds) PERSIST_METHOD=gated ;;
    *) PERSIST_METHOD=bootHook ;;
esac
echo "== persistence: method $PERSIST_METHOD"

# --- on-device persistence: keep the staged 581836 across boots --------------
# No PC/DNS dependency: the gated package survives the boot sync by itself.
# The descriptor cache is patched ON DEVICE from the device's CURRENT
# /nvram/desc_cache.json.gz: every record is kept as-is and only the 581836
# record's sha256/sz is changed to the installed gated zip.  Keeping the
# device's current cache (instead of overwriting it with the build-time
# desc-patched.gz, which is a snapshot of an older catalog) keeps the plugin
# status reported to UDC current, so a newer catalog version does not trigger
# a sync that replaces the gated package.  desc-patched.gz in $DATA is only
# the fallback seed for when desc_cache.json.gz is missing.  No DNS hijack
# and no fw.* flags are involved.
if [ -f "$REAL/nvram/CSOverride.json" ] &&
   "$BB" grep -q '"fw.channels.force-keep-list"' "$REAL/nvram/CSOverride.json" 2>/dev/null; then
    "$BB" rm -f "$REAL/nvram/CSOverride.json" 2>/dev/null
fi

match_desc_cache() {
    zipf=$REAL/nvram/plugins/581836.zip
    dcf=$REAL/nvram/desc_cache.json.gz
    seed=$DATA/desc-patched.gz
    [ -f "$zipf" ] || return 0
    sha=$("$BB" sha256sum "$zipf" 2>/dev/null | "$BB" cut -d' ' -f1)
    sz=$("$BB" wc -c < "$zipf" 2>/dev/null | "$BB" tr -d ' \t')
    if [ -z "$sha" ] || [ -z "$sz" ]; then
        echo "!! desc: cannot hash 581836.zip"
        return 0
    fi
    j=$RUN/desc.json
    jn=$RUN/desc.new.json
    gz=$RUN/desc.new.gz
    base=""
    if [ -f "$dcf" ] && "$BB" gzip -dc "$dcf" > "$j" 2>/dev/null && [ -s "$j" ]; then
        base=$dcf
    elif [ -f "$seed" ] && "$BB" gzip -dc "$seed" > "$j" 2>/dev/null && [ -s "$j" ]; then
        base=$seed
    else
        echo "== desc: no usable desc_cache.json.gz or seed"
        "$BB" rm -f "$j" 2>/dev/null
        return 0
    fi
    "$BB" awk -v sha="$sha" -v sz="$sz" '
        function patch(rec,   r) {
            r = rec
            sub(/"sha256"[ \t]*:[ \t]*"[0-9a-fA-F]*"/, "\"sha256\" : \"" sha "\"", r)
            sub(/"sz"[ \t]*:[ \t]*"[0-9]*"/, "\"sz\" : \"" sz "\"", r)
            return r
        }
        BEGIN { inrec = 0; rec = ""; nrec = 0 }
        {
            line = $0
            if (!inrec) {
                if (line == "{") { inrec = 1; rec = line "\n"; next }
                print line; next
            }
            rec = rec line "\n"
            if (line == "}") {
                inrec = 0
                if (rec ~ /"id"[ \t]*:[ \t]*"581836"/) { rec = patch(rec); nrec++ }
                printf "%s", rec
                rec = ""
                next
            }
        }
        END {
            if (inrec) printf "%s", rec
            if (nrec == 0) exit 3
        }
    ' "$j" > "$jn" 2>/dev/null
    rc=$?
    if [ "$rc" != 0 ] ||
       ! "$BB" grep -q "\"sha256\" : \"$sha\"" "$jn" 2>/dev/null ||
       ! "$BB" grep -q "\"sz\" : \"$sz\"" "$jn" 2>/dev/null; then
        echo "!! desc: 581836 record not patchable in $base"
        "$BB" rm -f "$j" "$jn" "$gz" 2>/dev/null
        return 0
    fi
    sha8=$("$BB" printf '%s' "$sha" | "$BB" cut -c1-8)
    # Compare with newlines removed: the device's JSON has no trailing newline
    # while awk adds one, so a plain cmp would rewrite the cache every run.
    "$BB" tr -d '\n' < "$j" > "$j.n1" 2>/dev/null
    "$BB" tr -d '\n' < "$jn" > "$j.n2" 2>/dev/null
    if [ "$base" = "$dcf" ] && "$BB" cmp -s "$j.n1" "$j.n2" 2>/dev/null; then
        # already matching: leave the live cache untouched, keep the seed current
        "$BB" cmp -s "$dcf" "$seed" 2>/dev/null || "$BB" cp -f "$dcf" "$seed" 2>/dev/null
    else
        "$BB" gzip -c "$jn" > "$gz" 2>/dev/null
        if [ -s "$gz" ]; then
            "$BB" cat "$gz" > "$dcf.new" 2>/dev/null &&
                "$BB" mv -f "$dcf.new" "$dcf" 2>/dev/null &&
                echo "== persistence: desc cache matched to gated 581836 on the fly (sha256 ${sha8}.. sz $sz)"
            "$BB" cp -f "$gz" "$seed" 2>/dev/null
        else
            echo "!! desc: gzip failed"
        fi
    fi
    "$BB" rm -f "$j" "$jn" "$j.n1" "$j.n2" "$gz" "$dcf.new" 2>/dev/null
}

# Store-bundle persistence update: when the store bundle shipped a new gated
# 581836 package (581836-gated.zip + desc-patched.gz next to setup.sh), install
# it now so the next boot mounts the updated wrapper (the same files the
# PC-driven chain stages from /tmp/own via patchonly.sh).
stage_gated_package() {
    gp=$DATA/581836-gated.zip
    [ -f "$gp" ] || return 0
    zipf=$REAL/nvram/plugins/581836.zip
    if ! "$BB" cmp -s "$gp" "$zipf" 2>/dev/null; then
        # Atomic replace: the running BBC Sounds mount still holds the old
        # inode through dm-auth, which verifies the file's current bytes on
        # every read.  Overwriting the zip in place makes that live Merkle
        # mapping fail ("root dm-auth: corrupted ... marked for deletion" ->
        # reboot deletes the zip).  rename() swaps in a new inode and leaves
        # the running mount's old inode untouched.
        if "$BB" cp -f "$gp" "$zipf.new" 2>/dev/null; then
            "$BB" chown 501:501 "$zipf.new" 2>/dev/null
            "$BB" chmod 600 "$zipf.new" 2>/dev/null
            if "$BB" mv -f "$zipf.new" "$zipf" 2>/dev/null; then
                echo "== persistence: staged gated BBC Sounds package (atomic)"
            fi
        fi
        "$BB" rm -f "$zipf.new" 2>/dev/null
    fi
    # Only arm poc_local once the installed zip is this package.  The desc
    # cache is patched on the fly by match_desc_cache below.
    if "$BB" cmp -s "$gp" "$zipf" 2>/dev/null; then
        if [ -f "$DATA/pocarm.sh" ]; then
            "$BB" sh "$DATA/pocarm.sh" "$BB" arm 2>/dev/null
        fi
    fi
    # Keep $DATA/desc-patched.gz as the fallback seed for patchonly.sh.
    "$BB" rm -f "$gp" 2>/dev/null
}
if [ "$PERSIST_METHOD" = gated ]; then
    stage_gated_package
    match_desc_cache
else
    # Boot hook default: do not stage/arm the gated wrapper.  If an older
    # gated-method run left persist:/poc_local armed, clear it so BBC Sounds
    # behaves normally; the installed package itself is left untouched.
    if [ -f "$DATA/pocarm.sh" ]; then
        "$BB" sh "$DATA/pocarm.sh" "$BB" disarm >/dev/null 2>&1
    fi
    "$BB" rm -f "$DATA/581836-gated.zip" 2>/dev/null
    echo "== persistence: gated BBC Sounds backup not staged (bootHook selected)"
fi

# --- RootKu-derived boot hook: uid-0 shell at boot, NOT dev=1-gated ----------
# /bin/safe_mode_util.sh (sourced by /bin/launch_app.sh from /etc/autostart) reads
# /nvram/bootloop_recovery.cfg and does:
#   val=$(sed -n "s/^$1=//p" $CONFIG_FILE); eval "$1=$val"
# as uid 0. BootLoopCount=0$(...) passes the digits-only case check because the
# substitution prints nothing. This is the only non-dev boot-time code path on
# the device; it gives a persistent main-namespace root shell on :8023 with no
# app launch, DNS hijack or exploit needed. The keeper loop in hook.sh restores
# the cfg when Application/libUILib rewrites it (~25-60 s after launch).
copy_persist_file() { # copy_persist_file <src> <dst>: atomic, skip if identical
    [ -f "$1" ] || return 0
    "$BB" cmp -s "$1" "$2" 2>/dev/null && return 0
    "$BB" cp -f "$1" "$2.new" 2>/dev/null &&
        "$BB" chmod 644 "$2.new" 2>/dev/null &&
        "$BB" mv -f "$2.new" "$2" 2>/dev/null && return 0
    "$BB" rm -f "$2.new" 2>/dev/null
    return 1
}
install_persist_boot() {
    src=$DATA/persist_boot
    [ -f "$src/hook.sh" ] && [ -f "$src/rs" ] || return 0
    dst=$REAL/nvram/persist_boot
    "$BB" mkdir -p "$dst" 2>/dev/null || return 0
    copy_persist_file "$src/hook.sh" "$dst/hook.sh" || return 0
    copy_persist_file "$src/rs" "$dst/rs" || return 0
    [ -f "$src/onboot.sh" ] && copy_persist_file "$src/onboot.sh" "$dst/onboot.sh"
    # Boot-action framework config (generated from config.jsonc boot.* by
    # appstore/deploy.sh) and the bundled actions (persist_boot/onboot.d/).
    [ -f "$DATA/onboot.conf" ] && copy_persist_file "$DATA/onboot.conf" "$dst/onboot.conf"
    if [ -d "$src/onboot.d" ]; then
        "$BB" mkdir -p "$dst/onboot.d" 2>/dev/null
        for f in "$src/onboot.d"/*.sh; do
            [ -f "$f" ] || continue
            copy_persist_file "$f" "$dst/onboot.d/${f##*/}"
        done
    fi
    {
        echo 'BootLoopCount=0$(sh /nvram/persist_boot/hook.sh >/dev/null 2>&1)'
        echo 'RescueUI_BootLoopThreshold=0'
        echo 'RescueUI_RecoveryEnabled=false'
        echo 'WDBootCount=0'
    } > "$dst/payload.cfg.tmp" 2>/dev/null
    if [ -s "$dst/payload.cfg.tmp" ] && "$BB" mv -f "$dst/payload.cfg.tmp" "$dst/payload.cfg" 2>/dev/null; then
        cfg=$REAL/nvram/bootloop_recovery.cfg
        if ! "$BB" cmp -s "$dst/payload.cfg" "$cfg" 2>/dev/null; then
            "$BB" cp -f "$dst/payload.cfg" "$cfg.armed" 2>/dev/null &&
                "$BB" mv -f "$cfg.armed" "$cfg" 2>/dev/null &&
                echo "== persistence: RootKu boot hook armed (uid 0 on :8023 at boot)"
        else
            echo "== persistence: RootKu boot hook cfg already armed"
        fi
    else
        echo "!! persistence: could not write $dst/payload.cfg"
        return 0
    fi
    # Start the keeper + :8023 shell now, in the real root namespace, so the
    # cfg stays armed across the libUILib rewrite even before the next reboot.
    "$BB" chroot "$REAL" /bin/busybox sh /nvram/persist_boot/hook.sh \
        </dev/null >/dev/null 2>&1
    echo "== persistence: boot hook active (main-ns root shell :8023 + cfg keeper)"
}
if [ "$PERSIST_METHOD" = bootHook ]; then
    install_persist_boot
else
    echo "== persistence: RootKu boot hook not installed (gated backup selected)"
fi

echo "== store setup: $DATA (runtime /tmp/appstore in real root)"
"$BB" mkdir -p "$DATA/bin" "$DATA/library" "$DATA/www" "$RT/bin" "$RT/run"

# /dev/null can be a plain file in the chroot sandbox; make it a real device
# for the outer setup shell.
if [ ! -c /dev/null ]; then
    "$BB" rm -f /dev/null 2>/dev/null
    "$BB" mknod /dev/null c 1 3 2>/dev/null
    "$BB" chmod 666 /dev/null 2>/dev/null
fi

# The uncompressed static busybox is not persisted in /nvram; the bundle ships
# busybox.gz as the boot-hook fallback when /tmp/own/busybox is absent.  Keep
# the runtime copy created from the selected busybox below.
"$BB" rm -f "$DATA/bin/busybox" 2>/dev/null
# The store daemon must not expose a command shell: drop legacy rootcmd and
# pocarm CGIs from persistent www (apps run on this device and can reach
# 127.0.0.1:18080).
"$BB" rm -f "$DATA/www/cgi-bin/rootcmd" "$DATA/www/cgi-bin/pocarm" 2>/dev/null
"$BB" chmod 755 "$DATA/store.sh" "$DATA/www/cgi-bin/api" 2>/dev/null

if [ ! -s "$DATA/token" ]; then
    if [ -r "$REAL/dev/urandom" ]; then
        "$BB" hexdump -n 16 -v -e '/1 "%02x"' "$REAL/dev/urandom" > "$DATA/token" 2>/dev/null
    fi
    [ -s "$DATA/token" ] || echo "$("$BB" date +%s)-$$" > "$DATA/token"
    "$BB" chmod 600 "$DATA/token"
fi
# Ensure the store config exists and has its default keys without clobbering
# any settings the user added.
"$BB" touch "$DATA/store.conf" 2>/dev/null
"$BB" grep -q '^PORT=' "$DATA/store.conf" 2>/dev/null || echo 'PORT=18080' >> "$DATA/store.conf"
"$BB" grep -q '^MAX_UPLOAD=' "$DATA/store.conf" 2>/dev/null || echo 'MAX_UPLOAD=67108864' >> "$DATA/store.conf"
"$BB" grep -q '^BLOCK_UPDATES=' "$DATA/store.conf" 2>/dev/null || echo 'BLOCK_UPDATES=1' >> "$DATA/store.conf"

# Stop a daemon from an earlier root cycle, then materialize a clean runtime
# on the real root's exec /tmp.
# Kill any busybox httpd still bound to the store port, even if the pidfile is
# stale/missing.  An old httpd that outlives the `rm -rf $RT` below keeps a
# deleted docroot and answers 404 to everything while the new daemon loses the
# bind, so make sure the port is actually free before recreating the runtime.
store_port=$("$BB" sed -n 's/^PORT=//p' "$DATA/store.conf" 2>/dev/null | "$BB" head -1)
store_port=${store_port:-18080}
kill_store_httpd() {
    for d in /proc/[0-9]*; do
        [ -r "$d/cmdline" ] || continue
        c=$("$BB" tr '\0' ' ' 2>/dev/null < "$d/cmdline") || continue
        case "$c" in
            *httpd*"0.0.0.0:$store_port"*) "$BB" kill -9 "${d#/proc/}" 2>/dev/null ;;
        esac
    done
}
if [ -f "$RT/run/httpd.pid" ]; then
    old=$("$BB" cat "$RT/run/httpd.pid" 2>/dev/null)
    [ -n "$old" ] && "$BB" kill -9 "$old" 2>/dev/null
fi
kill_store_httpd
"$BB" sleep 1
kill_store_httpd
n=0
while [ "$n" -lt 10 ] && "$BB" netstat -ltn 2>/dev/null | "$BB" grep -q ":$store_port "; do
    "$BB" sleep 1
    kill_store_httpd
    n=$((n + 1))
done
"$BB" rm -rf "$RT"
"$BB" mkdir -p "$RT/bin" "$RT/run"
"$BB" cp -f "$BB" "$RT/bin/busybox" || { echo "!! busybox copy failed"; exit 1; }
"$BB" cp -f "$DATA/store.sh" "$RT/store.sh"
[ -f "$DATA/slotwatch.sh" ] && "$BB" cp -f "$DATA/slotwatch.sh" "$RT/slotwatch.sh"
[ -f "$DATA/appwatch.sh" ] && "$BB" cp -f "$DATA/appwatch.sh" "$RT/appwatch.sh"
[ -f "$DATA/switchapp.sh" ] && "$BB" cp -f "$DATA/switchapp.sh" "$RT/switchapp.sh"
"$BB" cp -r "$DATA/www" "$RT/www"
"$BB" rm -f "$RT/www/cgi-bin/rootcmd" "$RT/www/cgi-bin/pocarm" 2>/dev/null
"$BB" chmod 755 "$RT/bin/busybox" "$RT/store.sh" "$RT/www/cgi-bin/api" "$RT/www/cgi-bin/dashboard" "$RT/slotwatch.sh" "$RT/switchapp.sh" 2>/dev/null

# Start inside the real root namespace (chroot to /proc/1/root).
step "store restart"
"$BB" chroot "$REAL" /tmp/appstore/bin/busybox sh /tmp/appstore/store.sh restart
# Verify the daemon actually serves the UI; one retry if the first start lost
# a bind race or the old httpd was still shutting down.
n=0
while [ "$n" -lt 10 ]; do
    "$BB" wget -q -O /dev/null "http://127.0.0.1:$store_port/" 2>/dev/null && break
    n=$((n + 1))
    "$BB" sleep 1
done
if [ "$n" -ge 10 ]; then
    echo "!! store did not answer on :$store_port; restarting once"
    "$BB" chroot "$REAL" /tmp/appstore/bin/busybox sh /tmp/appstore/store.sh restart
fi
step "store restarted"

# --- device-side DNS block (dnsmasq) -----------------------------------------
# Ads/telemetry and firmware-update domains (the same list the PC dnslog.py
# uses: webview/hijack/blocklist.txt, shipped as $DATA/dnsblock.txt in the
# store bundle) must also be blocked on the device itself, so blocking does
# not depend on the PC DNS server.  dnsmasq runs in its own rokubind mount
# scope (/etc/dnsmasq.d bind mounts are not visible to it), so replace the
# init-started dnsmasq with one started here reading $RT/dnsmasq-block.conf
# (original roku.conf + address=/domain/0.0.0.0 and :: lines).  Runs after
# the runtime dir is rebuilt so the config file stays in /tmp/appstore.
# network.blockAds=false ships a comment-only dnsblock.txt -> original config.
DNSBLOCK=$DATA/dnsblock.txt
DNSBLOCK_CONF=$RT/dnsmasq-block.conf
if [ -x "$REAL/usr/sbin/dnsmasq" ] || [ -x /usr/sbin/dnsmasq ]; then
    {
        cat "$REAL/etc/dnsmasq.d/roku.conf" 2>/dev/null ||
            printf 'port=53\nbogus-priv\ncache-size=300\nresolv-file=/tmp/dns/upstream\ninterface=lo\ninterface=sbx_bridge\nbind-dynamic\n'
        dn=0
        if [ -f "$DNSBLOCK" ]; then
            while IFS= read -r line; do
                line=$("$BB" printf '%s' "$line" | "$BB" sed 's/#.*//; s/[[:space:]]//g')
                case "$line" in ''|*[!a-z0-9._-]*) continue ;; esac
                printf 'address=/%s/0.0.0.0\naddress=/%s/::\n' "$line" "$line"
                dn=$((dn + 1))
            done < "$DNSBLOCK"
        fi
    } > "$DNSBLOCK_CONF" 2>/dev/null
    # stop the running dnsmasq (init-started or our previous run)
    dpid=""
    for d in /proc/[0-9]*; do
        dc=$( ( "$BB" tr '\0' ' ' < "$d/cmdline" ) 2>/dev/null )
        case "$dc" in /usr/sbin/dnsmasq*) dpid=${d#/proc/}; break ;; esac
    done
    [ -n "$dpid" ] && "$BB" kill "$dpid" 2>/dev/null
    dw=0
    while [ -n "$dpid" ] && [ -d "/proc/$dpid" ] && [ "$dw" -lt 5 ]; do
        "$BB" sleep 1
        dw=$((dw + 1))
    done
    [ -n "$dpid" ] && [ -d "/proc/$dpid" ] && "$BB" kill -9 "$dpid" 2>/dev/null
    if [ "$dn" -gt 0 ]; then
        "$BB" chroot "$REAL" /tmp/appstore/bin/busybox setsid /usr/sbin/dnsmasq \
            -u dnsmasq -g dnsmasq -x /tmp/appstore/dnsmasq.pid \
            --conf-file=/tmp/appstore/dnsmasq-block.conf \
            --log-facility /tmp/dnsmasq-log.fifo >/dev/null 2>&1 < /dev/null &
    else
        "$BB" chroot "$REAL" /tmp/appstore/bin/busybox setsid /usr/sbin/dnsmasq \
            -u dnsmasq -g dnsmasq -x /dnsmasq.pid -7 /etc/dnsmasq.d \
            --log-facility /tmp/dnsmasq-log.fifo >/dev/null 2>&1 < /dev/null &
    fi
    "$BB" sleep 1
    ndpid=""
    for d in /proc/[0-9]*; do
        dc=$( ( "$BB" tr '\0' ' ' < "$d/cmdline" ) 2>/dev/null )
        case "$dc" in /usr/sbin/dnsmasq*) ndpid=${d#/proc/}; break ;; esac
    done
    if [ -z "$ndpid" ]; then
        # never leave the device without DNS: fall back to the original config
        echo "!! dnsmasq did not start with blocklist - restarting original"
        "$BB" chroot "$REAL" /tmp/appstore/bin/busybox setsid /usr/sbin/dnsmasq \
            -u dnsmasq -g dnsmasq -x /dnsmasq.pid -7 /etc/dnsmasq.d \
            --log-facility /tmp/dnsmasq-log.fifo >/dev/null 2>&1 < /dev/null &
        "$BB" sleep 1
    else
        step "device DNS block: $dn domains (dnsmasq pid $ndpid)"
    fi
fi

# Print the URL with the device's real address (default-route interface first,
# else any non-loopback address) and the token.  Called before the dev install
# too: that step closes the chain app and tears down the caller's sandbox.
print_store_url() {
    PORT=$("$BB" sed -n 's/^PORT=//p' "$DATA/store.conf" | "$BB" head -1)
    DEVIP=""
    for d in $("$BB" awk '$2=="00000000"{print $1}' /proc/net/route 2>/dev/null); do
        DEVIP=$("$BB" ifconfig "$d" 2>/dev/null |
            "$BB" sed -n 's/.*inet addr:\([0-9.]*\).*/\1/p' | "$BB" head -1)
        [ -n "$DEVIP" ] && break
    done
    [ -n "$DEVIP" ] || DEVIP=$("$BB" ifconfig 2>/dev/null |
        "$BB" sed -n 's/.*inet addr:\([0-9.]*\).*/\1/p' |
        "$BB" grep -v '^127\.' | "$BB" head -1)
    echo "== store UI: http://${DEVIP:-<device-ip-unavailable>}:${PORT:-18080}/  token: $("$BB" cat "$DATA/token")"
}
print_store_url

# --- dev installer gate ------------------------------------------------------
# Application's dev-installer watcher (consumes /nvram/incoming/dev.zip, writes
# /www/cgi-bin/pkgs/dev.status) is enabled at Application START when
# Developer/Installer and Developer/Agree are true in system.conf.db.  It does
# NOT start any web server (devweb.sh always starts our mongoose on :80).
# A factory-reset device has both flags false.  Application's ConfigServer
# owns the DB while it runs, so stop Application FIRST (with the restart
# marker so autostart brings it back), then edit the DB with linkdbedit, then
# wait for the new Application and re-apply patch6's hasPerm bypass to its
# new pid (patchonly.sh copied patch6 to /tmp/own/patch6 in the real root; on
# boot the bundle's /nvram/appstore/patch6.gz is extracted there instead).
# setup.sh runs setsid'd from patchonly.sh, so it survives the Application
# restart even though the chain app's sandbox closes.
PATCH6=/tmp/own/patch6
ensure_patch6() {
    [ -x "$PATCH6" ] && return 0
    [ -f "$DATA/patch6.gz" ] || return 1
    "$BB" mkdir -p /tmp/own 2>/dev/null
    if "$BB" gzip -dc "$DATA/patch6.gz" > "$PATCH6.new" 2>/dev/null &&
       "$BB" chmod 755 "$PATCH6.new" 2>/dev/null &&
       "$BB" mv -f "$PATCH6.new" "$PATCH6" 2>/dev/null; then
        return 0
    fi
    "$BB" rm -f "$PATCH6.new" 2>/dev/null
    return 1
}
# Apply the AuthToken::hasPerm bypass to a running Application pid.  patch6
# prints PATCH4-DONE after fixing the mapping and then stays alive; wait for
# the marker (or a short deadline) and kill it.
patch_application() { # patch_application <pid> <why>
    p=$1; why=$2
    ensure_patch6 || { step "patch6 missing ($why)"; return 1; }
    log=$RUN/patch6.log
    step "patching Application pid=$p ($why)"
    "$BB" sleep 2
    "$PATCH6" "$p" 0x4174a 0x2501ead8 0x2500ead8 > "$log" 2>&1 &
    p6=$!
    n=0; ok=0
    while [ "$n" -lt 40 ]; do
        if "$BB" grep -qE 'PATCH4-DONE|ALREADY-PATCHED' "$log" 2>/dev/null; then
            ok=1; break
        fi
        "$BB" grep -qE 'PATCH-FAIL|TEST2-FAIL|FAIL ' "$log" 2>/dev/null && break
        "$BB" kill -0 "$p6" 2>/dev/null || break
        "$BB" sleep 1
        n=$((n + 1))
    done
    "$BB" kill -9 "$p6" 2>/dev/null
    wait "$p6" 2>/dev/null
    if [ "$ok" = 1 ]; then
        step "patch6 done after ${n}s: $("$BB" grep -E 'PATCH4-DONE|PATCH-OK|ALREADY-PATCHED' "$log" 2>/dev/null | "$BB" tail -n 1)"
        return 0
    fi
    step "patch6 failed after ${n}s: $("$BB" tail -n 1 "$log" 2>/dev/null)"
    return 1
}
ensure_patch6 || step "patch6 not available (patch6.gz missing)"
APP_PATCHED=0
NEED_DEV=0
"$BB" chroot "$REAL" /bin/linkdbedit /nvram/system.conf.db -d 2>/dev/null |
    "$BB" grep -q '^Developer/Installer=true' || NEED_DEV=1
"$BB" chroot "$REAL" /bin/linkdbedit /nvram/system.conf.db -d 2>/dev/null |
    "$BB" grep -q '^Developer/Agree=true' || NEED_DEV=1
if [ "$NEED_DEV" = 1 ]; then
    step "enabling dev installer flags"
    # Write the flags first (in case this process does not survive the
    # Application stop), then again after Application is gone so its
    # ConfigServer exit flush cannot clobber the edit.
    "$BB" timeout 15 "$BB" chroot "$REAL" /bin/linkdbedit \
        /nvram/system.conf.db -s Developer/Installer true >/dev/null 2>&1
    "$BB" timeout 15 "$BB" chroot "$REAL" /bin/linkdbedit \
        /nvram/system.conf.db -s Developer/Agree true >/dev/null 2>&1
    "$BB" touch "$REAL/tmp/restart-application" 2>/dev/null
    apid=$("$BB" pidof Application 2>/dev/null | "$BB" awk '{print $1}')
    if [ -n "$apid" ]; then
        step "stopping Application pid=$apid for dev installer"
        "$BB" kill -TERM "$apid" 2>/dev/null
        n=0
        while [ "$n" -lt 10 ] && "$BB" kill -0 "$apid" 2>/dev/null; do
            "$BB" sleep 1
            n=$((n + 1))
        done
        "$BB" kill -9 "$apid" 2>/dev/null
        n=0
        while [ "$n" -lt 10 ] && "$BB" kill -0 "$apid" 2>/dev/null; do
            "$BB" sleep 1
            n=$((n + 1))
        done
    fi
    # Application/ConfigServer is stopped now: the DB edit cannot be
    # clobbered by its shutdown flush.
    "$BB" timeout 15 "$BB" chroot "$REAL" /bin/linkdbedit \
        /nvram/system.conf.db -s Developer/Installer true >/dev/null 2>&1
    "$BB" timeout 15 "$BB" chroot "$REAL" /bin/linkdbedit \
        /nvram/system.conf.db -s Developer/Agree true >/dev/null 2>&1
    step "db flags: $("$BB" chroot "$REAL" /bin/linkdbedit /nvram/system.conf.db -g Developer/Installer 2>/dev/null)/$("$BB" chroot "$REAL" /bin/linkdbedit /nvram/system.conf.db -g Developer/Agree 2>/dev/null)"
    if [ -n "$apid" ]; then
        npid=""
        n=0
        while [ "$n" -lt 30 ]; do
            "$BB" sleep 1
            npid=$("$BB" pidof Application 2>/dev/null | "$BB" awk '{print $1}')
            [ -n "$npid" ] && [ "$npid" != "$apid" ] && break
            npid=""
            n=$((n + 1))
        done
        n=0
        while [ "$n" -lt 20 ]; do
            "$BB" wget -q -O /dev/null "http://127.0.0.1:8060/query/device-info" 2>/dev/null && break
            "$BB" sleep 1
            n=$((n + 1))
        done
        step "Application back pid=${npid:-none}"
        if [ -n "$npid" ] && patch_application "$npid" "after restart"; then
            APP_PATCHED=1
        fi
    fi
fi

# Boot-hook path: Application came up fresh after reboot without the exploit
# chain's patch6, so its AuthToken::hasPerm check rejects dev installs ("Auth
# token required") and dev-slot operations.  Patch the running Application on
# every boot-action run; PC chains already patched it in patchonly.sh
# (STORE_BOOT is unset), so do not touch them here.
if [ "${STORE_BOOT:-0}" = 1 ] && [ "$APP_PATCHED" != 1 ]; then
    npid=""
    n=0
    while [ "$n" -lt 30 ]; do
        npid=$("$BB" pidof Application 2>/dev/null | "$BB" awk '{print $1}')
        [ -n "$npid" ] && break
        "$BB" sleep 1
        n=$((n + 1))
    done
    if [ -n "$npid" ] && patch_application "$npid" "boot"; then
        APP_PATCHED=1
    fi
fi

# Slot watcher: restores donor channel packages after temporary launches.
if [ -f "$RT/slotwatch.sh" ]; then
    kill_pidfile "$DATA/run/slotwatch.pid" slotwatch.sh
    "$BB" chroot "$REAL" /tmp/appstore/bin/busybox setsid \
        /tmp/appstore/bin/busybox sh /tmp/appstore/slotwatch.sh \
        >/dev/null 2>&1 < /dev/null &
fi

# App watcher: follows the foreground app over ECP and snapshots the
# persistent registry when a devlib app closes (read-only).
if [ -f "$RT/appwatch.sh" ]; then
    kill_pidfile "$DATA/run/appwatch.pid" appwatch.sh
    "$BB" chroot "$REAL" /tmp/appstore/bin/busybox setsid \
        /tmp/appstore/bin/busybox sh /tmp/appstore/appwatch.sh \
        >/dev/null 2>&1 < /dev/null &
fi

# --- remote management: key-auth telnet shell (RootMyRoku-style) ------------
# config.jsonc remote.* -> remote.conf (in the bundle).  Same shell setup as
# RootMyRoku's payload: busybox `telnetd -l LOGIN -p PORT`; our LOGIN
# (store/remote/login.sh) checks an Ed25519 challenge with rkey against
# /nvram/appstore/remote/authorized_keys, then execs /sbin/loginsh.
REMOTE_ENABLED=0; REMOTE_PORT=2326; REMOTE_DASHBOARD=0
[ -f "$DATA/remote.conf" ] && . "$DATA/remote.conf"
"$BB" chmod 600 "$DATA/remote.conf" "$RT/remote.conf" 2>/dev/null
case "$REMOTE_PORT" in ''|*[!0-9]*) REMOTE_PORT=2326 ;; esac
# Stop any running telnetd for our login program (pidfile or /proc scan: the
# process comm is "busybox", so pidof telnetd does not find it).
kill_pidfile "$RUN/remote.pid" telnetd
for d in /proc/[0-9]*; do
    rcmd=$( ( "$BB" tr '\0' ' ' < "$d/cmdline" ) 2>/dev/null )
    case "$rcmd" in *telnetd*"/tmp/appstore/remote/login.sh"*) "$BB" kill "${d#/proc/}" 2>/dev/null ;; esac
done
if [ "$REMOTE_ENABLED" = 1 ] && [ -f "$DATA/remote/rkey" ] && [ -f "$DATA/remote/login.sh" ]; then
    "$BB" mkdir -p "$RT/remote" "$DATA/remote" 2>/dev/null
    "$BB" cp -f "$DATA/remote/rkey" "$RT/remote/rkey" 2>/dev/null
    "$BB" cp -f "$DATA/remote/login.sh" "$RT/remote/login.sh" 2>/dev/null
    "$BB" chmod 755 "$RT/remote/rkey" "$RT/remote/login.sh" 2>/dev/null
    [ -f "$DATA/authorized_keys" ] && "$BB" cp -f "$DATA/authorized_keys" "$DATA/remote/authorized_keys" 2>/dev/null
    "$BB" chmod 600 "$DATA/remote/authorized_keys" 2>/dev/null
    if [ -s "$DATA/remote/authorized_keys" ] && [ -x "$RT/bin/busybox" ]; then
        "$BB" chroot "$REAL" /tmp/appstore/bin/busybox setsid /tmp/appstore/bin/busybox sh -c \
            'echo $$ > /dev/cgroup/memory/cgroup.procs 2>/dev/null; echo $$ > /dev/cgroup/cpu/cgroup.procs 2>/dev/null; exec /tmp/appstore/bin/busybox telnetd -l /tmp/appstore/remote/login.sh -p '"$REMOTE_PORT" \
            >> "$RUN/remote.log" 2>&1 < /dev/null &
        "$BB" sleep 1
        rpid=""
        for d in /proc/[0-9]*; do
            rcmd=$( ( "$BB" tr '\0' ' ' < "$d/cmdline" ) 2>/dev/null )
            case "$rcmd" in *telnetd*"/tmp/appstore/remote/login.sh"*) rpid=${d#/proc/}; break ;; esac
        done
        [ -n "$rpid" ] && echo "$rpid" > "$RUN/remote.pid" 2>/dev/null
        step "remote telnet shell on :$REMOTE_PORT (pid ${rpid:-?})"
    else
        step "remote: enabled but no authorized_keys/busybox - shell not started"
    fi
fi

# The store bundle ships the TV store channel as tools/gizzy-store.zip (built
# by appstore/deploy.sh) so a fresh device gets it in the library.
if [ -f "$DATA/tools/gizzy-store.zip" ]; then
    if ! "$BB" cmp -s "$DATA/tools/gizzy-store.zip" "$DATA/library/gizzy-store.zip"; then
        "$BB" cp -f "$DATA/tools/gizzy-store.zip" "$DATA/library/gizzy-store.zip" 2>/dev/null
        "$BB" rm -f "$DATA/icons/gizzy-store.zip" "$DATA/icons/gizzy-store.zip.ct" 2>/dev/null
        echo "== store channel package updated from bundle"
    fi
    # The library copy is what install_store.sh uses; drop the bundle copy.
    "$BB" rm -f "$DATA/tools/gizzy-store.zip" 2>/dev/null
fi

# The dev channel is pruned at boot, so reinstall the TV store channel after
# every root cycle (it lives in the library).  launch=0: installing must not
# steal the foreground, otherwise it kills the app session that holds root.
# The live path needs the dev web server on :80 (mongoose in a chroot with
# plugin_install + nopoly.so); devweb.sh starts it.  /query/apps never lists
# the dev slot (that list is the plugin registry intersected with catalog
# data), so verify against the mounted package and dev.status instead.
pkg=$DATA/library/gizzy-store.zip
dev_mounted() {
    for m in "$REAL"/tmp/plugin/*/pkg:/manifest; do
        [ -f "$m" ] || continue
        "$BB" grep -q '^title=Gizzy Store' "$m" 2>/dev/null && return 0
    done
    return 1
}
if [ -f "$pkg" ] && ! dev_mounted; then
    # 1) dev web server on :80 (rebuilt every root cycle; /tmp is tmpfs).
    #    Always run it: Application's own mongoose (started when the dev
    #    installer is enabled) runs in the stock /www chroot without the
    #    nopoly preload, so plugin_install asserts/dies there (mongoose 577).
    #    devweb.sh kills any existing mongoose by PID and binds :80 itself.
    "$BB" cp -f "$DATA/devweb.sh" "$REAL/tmp/devweb.sh" 2>/dev/null
    "$BB" cp -f "$DATA/bin/runpi2" "$REAL/tmp/runpi2" 2>/dev/null
    "$BB" cp -f "$DATA/bin/nopoly.so" "$REAL/tmp/nopoly.so" 2>/dev/null
    "$BB" chmod 755 "$REAL/tmp/devweb.sh" "$REAL/tmp/runpi2" "$REAL/tmp/nopoly.so" 2>/dev/null
    step "devweb start"
    "$BB" chroot "$REAL" /tmp/appstore/bin/busybox sh /tmp/devweb.sh
    step "devweb done"
    # 2) install through the loopback store API from a DETACHED real-root
    #    helper: installing the dev package makes Application consume
    #    /nvram/incoming/dev.zip, which can close the foreground app and tear
    #    down this root shell's sandbox (/tmp/own).  The helper keeps
    #    retrying (first POST can 577) and verifying dev.status + the mount
    #    after the sandbox is gone.  Log: $DATA/run/install.log
    "$BB" cp -f "$DATA/install_store.sh" "$RT/install_store.sh" 2>/dev/null
    "$BB" chmod 755 "$RT/install_store.sh" 2>/dev/null
    "$BB" rm -f "$DATA/run/install.log" 2>/dev/null
    step "install helper launch"
    "$BB" chroot "$REAL" /tmp/appstore/bin/busybox setsid \
        /tmp/appstore/bin/busybox sh /tmp/appstore/install_store.sh \
        >/dev/null 2>&1 < /dev/null &
    ilog=$DATA/run/install.log
    n=0
    while [ "$n" -lt 30 ]; do
        if [ -f "$ilog" ] && "$BB" grep -qE '^(== |!! )' "$ilog" 2>/dev/null; then
            break
        fi
        "$BB" sleep 1
        n=$((n + 1))
    done
    step "install wait done: $("$BB" head -n 1 "$ilog" 2>/dev/null | "$BB" head -c 160)"
    if [ -f "$ilog" ]; then
        "$BB" cat "$ilog"
    elif [ ! -x "$BB" ]; then
        # The app session closed (installing dev.zip can do that) and took
        # this sandbox with it; the detached helper keeps going in real root.
        echo "== install helper detached (root sandbox closed; see /nvram/appstore/run/install.log)"
    else
        echo "!! install helper produced no log"
    fi
fi

# Audit: which boot scripts read /nvram?  We are looking for a hook that
# runs without dev=1 (the only known one is /etc/autostart's dev-mode source).
if [ "${AUDIT_NVRAM_HOOKS:-1}" = 1 ]; then
    echo "== boot scripts reading /nvram"
    "$BB" chroot "$REAL" /bin/busybox sh -c \
        'for f in $(grep -rIl "/nvram" /etc /bin /init /sbin /usr/sbin 2>/dev/null); do echo "-- $f"; grep -n "/nvram" "$f" | head -10; done' 2>/dev/null
fi

print_store_url
step "setup done"
echo "=== RECON-DONE"
