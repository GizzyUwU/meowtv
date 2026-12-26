#!/bin/busybox sh
# Device-side one-shot reset to the stock (pre-exploit) state.  Runs as root
# from the store self-update restart (see appstore/reset.sh).
#
# Safety rules (learned the hard way):
#  - Leave /nvram/system.conf.db and /nvram/CSOverride.json untouched.
#    Removing CSOverride.json lets the boot-time plugin sync run, and a failed
#    sync drops the device into guided setup (factory reset / "system reset").
#  - Reboot gracefully (/sbin/reboot, never `reboot -f`) so init stops the
#    services and unmounts /nvram cleanly.
BB=/bin/busybox
N=/nvram
R=/tmp/appstore
exec >/tmp/reset.log 2>&1
echo "reset start"

# Stop the store daemon and watchers first so they don't write to /nvram while
# it is being wiped.
for f in "$N"/appstore/run/*.pid /tmp/appstore/run/httpd.pid; do
    [ -f "$f" ] || continue
    p=$($BB cat "$f" 2>/dev/null)
    [ -n "$p" ] && $BB kill "$p" 2>/dev/null
done
$BB sleep 1

# 1) restore stock BBC Sounds 581836, desc cache and a clean persist image
#    (no poc_local / chain markers; the image comes from appstore/reset.sh)
$BB mkdir -p "$N/plugins"
$BB cat "$R/stock/581836-stock.zip" > "$N/plugins/581836.zip"
$BB cat "$R/stock/desc-orig.gz" > "$N/desc_cache.json.gz"
if [ -f "$R/stock/bbc-persist.img" ]; then
    $BB cat "$R/stock/bbc-persist.img" > "$N/plugin_persist/0883cae7ef78325c9aa33a8e288b32533798731a"
fi
echo "stock zip: $($BB md5sum "$N/plugins/581836.zip" 2>/dev/null)"
echo "desc: $($BB md5sum "$N/desc_cache.json.gz" 2>/dev/null)"

# 2) wipe store + dev/devlib leftovers only
$BB rm -rf "$N/appstore" /tmp/appstore /tmp/devroot /tmp/own /tmp/mg-dev.log 2>/dev/null
$BB rm -f "$N"/incoming/dev* "$N/autostart" "$N/tmp/pc_ip" 2>/dev/null
$BB rm -rf "$N/tools" 2>/dev/null
for d in "$N"/reg/627c* "$N"/reg/6c5b* \
         "$N"/plugin_persist/627c* "$N"/plugin_persist/6c5b* \
         "$N"/plugin_cookies/627c* "$N"/plugin_cookies/6c5b* \
         "$N"/plugin_locale_storage/627c* "$N"/plugin_locale_storage/6c5b*; do
    [ -e "$d" ] && { $BB rm -rf "$d"; echo "removed $d"; }
done
$BB sync
$BB sleep 1
$BB sync
echo "reset done, rebooting"
/sbin/reboot 2>/dev/null || $BB reboot
