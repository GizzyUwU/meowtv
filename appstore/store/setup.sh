#!/tmp/appstore/bin/busybox sh
# Deploy the store on the device and start it.
#
# The app root shell is chrooted in a sandbox.  After patch6, /proc/1/root is
# the real rootfs, so we keep canonical files in /nvram/appstore and put the
# executable runtime in the real root's /tmp/appstore (the real /nvram mount
# is noexec).  The daemon itself is launched with chroot /proc/1/root so it
# runs in the real root namespace and sees /nvram, /tmp and /www directly.
#
# Expects /tmp/own/busybox from the root harness.  Idempotent.
BB=/tmp/own/busybox
[ -x "$BB" ] || BB=/tmp/appstore/bin/busybox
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

# Block software updates with persistent ConfigService overrides.  /etc/hosts
# lives on the RAM-backed rootfs and would not survive a reboot; the config DB
# is in /nvram.  BLOCK_UPDATES=0 in store.conf re-enables updates.
if [ "${BLOCK_UPDATES:-1}" = 1 ] && [ -x "$REAL/bin/ConfigService" ]; then
    "$BB" chroot "$REAL" /bin/ConfigService -so fw.swup.update.on.boot=false 2>/dev/null
    "$BB" chroot "$REAL" /bin/ConfigService -so fw.swup.update.on.boot.force=false 2>/dev/null
    echo "== software updates blocked (fw.swup.update.on.boot=false)"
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

# Persist our static busybox in /nvram (noexec: source only, never run there).
if [ -x "$BB" ] && [ "$BB" != "$DATA/bin/busybox" ]; then
    "$BB" cp -f "$BB" "$DATA/bin/busybox" || { echo "!! could not persist busybox"; exit 1; }
fi
"$BB" chmod 755 "$DATA/bin/busybox" "$DATA/store.sh" "$DATA/www/cgi-bin/api" 2>/dev/null

if [ ! -s "$DATA/token" ]; then
    if [ -r "$REAL/dev/urandom" ]; then
        "$BB" hexdump -n 16 -v -e '/1 "%02x"' "$REAL/dev/urandom" > "$DATA/token" 2>/dev/null
    fi
    [ -s "$DATA/token" ] || echo "$("$BB" date +%s)-$$" > "$DATA/token"
    "$BB" chmod 600 "$DATA/token"
fi
if [ ! -f "$DATA/store.conf" ]; then
    printf 'PORT=18080\nMAX_UPLOAD=67108864\nBLOCK_UPDATES=1\n' > "$DATA/store.conf"
fi

# Stop a daemon from an earlier root cycle, then materialize a clean runtime
# on the real root's exec /tmp.
if [ -f "$RT/run/httpd.pid" ]; then
    old=$("$BB" cat "$RT/run/httpd.pid" 2>/dev/null)
    [ -n "$old" ] && "$BB" kill "$old" 2>/dev/null
    "$BB" sleep 1
fi
"$BB" rm -rf "$RT"
"$BB" mkdir -p "$RT/bin" "$RT/run"
"$BB" cp -f "$DATA/bin/busybox" "$RT/bin/busybox"
"$BB" cp -f "$DATA/store.sh" "$RT/store.sh"
[ -f "$DATA/slotwatch.sh" ] && "$BB" cp -f "$DATA/slotwatch.sh" "$RT/slotwatch.sh"
[ -f "$DATA/appwatch.sh" ] && "$BB" cp -f "$DATA/appwatch.sh" "$RT/appwatch.sh"
[ -f "$DATA/switchapp.sh" ] && "$BB" cp -f "$DATA/switchapp.sh" "$RT/switchapp.sh"
"$BB" cp -r "$DATA/www" "$RT/www"
"$BB" chmod 755 "$RT/bin/busybox" "$RT/store.sh" "$RT/www/cgi-bin/api" "$RT/slotwatch.sh" "$RT/switchapp.sh" 2>/dev/null

# Start inside the real root namespace (chroot to /proc/1/root).
"$BB" chroot "$REAL" /tmp/appstore/bin/busybox sh /tmp/appstore/store.sh restart

# Slot watcher: restores donor channel packages after temporary launches.
if [ -f "$RT/slotwatch.sh" ]; then
    old=$("$BB" cat "$RT/run/slotwatch.pid" 2>/dev/null)
    [ -n "$old" ] && "$BB" kill "$old" 2>/dev/null
    "$BB" chroot "$REAL" /tmp/appstore/bin/busybox setsid \
        /tmp/appstore/bin/busybox sh /tmp/appstore/slotwatch.sh \
        >/dev/null 2>&1 < /dev/null &
fi

# App watcher: follows the foreground app over ECP and snapshots the
# persistent registry when a devlib app closes (read-only).
if [ -f "$RT/appwatch.sh" ]; then
    old=$("$BB" cat "$RT/run/appwatch.pid" 2>/dev/null)
    [ -n "$old" ] && "$BB" kill "$old" 2>/dev/null
    "$BB" chroot "$REAL" /tmp/appstore/bin/busybox setsid \
        /tmp/appstore/bin/busybox sh /tmp/appstore/appwatch.sh \
        >/dev/null 2>&1 < /dev/null &
fi

# The dev channel is pruned at boot, so reinstall the TV store channel after
# every root cycle (it lives in the library).  launch=0: installing must not
# steal the foreground, otherwise it kills the app session that holds root.
if [ -f "$DATA/library/gizzy-store.zip" ]; then
    if ! "$BB" wget -q -O - "http://127.0.0.1:8060/query/apps" 2>/dev/null |
        "$BB" grep -q 'id="dev"'; then
        "$BB" wget -q -O - --post-data="" \
            "http://127.0.0.1:18080/cgi-bin/api/install?name=gizzy-store.zip&launch=0" \
            >/dev/null 2>&1
        echo "== store UI channel installed (not launched)"
    fi
fi

# Audit: which boot scripts read /nvram?  We are looking for a hook that
# runs without dev=1 (the only known one is /etc/autostart's dev-mode source).
if [ "${AUDIT_NVRAM_HOOKS:-1}" = 1 ]; then
    echo "== boot scripts reading /nvram"
    "$BB" chroot "$REAL" /bin/busybox sh -c \
        'for f in $(grep -rIl "/nvram" /etc /bin /init /sbin /usr/sbin 2>/dev/null); do echo "-- $f"; grep -n "/nvram" "$f" | head -10; done' 2>/dev/null
fi

PORT=$("$BB" sed -n 's/^PORT=//p' "$DATA/store.conf" | "$BB" head -1)
echo "== store UI: http://<device-ip>:${PORT:-18080}/  token: $("$BB" cat "$DATA/token")"
echo "=== RECON-DONE"
