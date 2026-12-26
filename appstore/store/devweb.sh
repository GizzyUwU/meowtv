#!/bin/busybox sh
# Rebuild the dev-web chroot (/tmp/devroot) and start mongoose on :80.
# Runs inside the real root (chroot /proc/1/root).  /tmp is tmpfs, so this is
# re-run after every root cycle.  Needs /tmp/runpi2 and /tmp/nopoly.so (copied
# by setup.sh from /nvram/appstore/bin): nopoly overrides the
# ToolsCryptoConcur polyRead assert that otherwise kills plugin_install, and
# runpi2 gives plugin_install its expected argv[0] (the CGI dispatches on
# basename(argv[0])).
exec 2>&1
# The PC-free chain runs with an empty environment (launcher execve envp=0),
# so do not rely on an inherited PATH or on /usr/sbin being in it: use the
# busybox applets through $BB explicitly.
PATH=/bin:/usr/bin:/usr/sbin:/sbin
export PATH
BB=/bin/busybox
STEPS=/nvram/appstore/run/steps.log
step() { echo "$(cut -d' ' -f1 /proc/uptime 2>/dev/null) devweb: $*" >> "$STEPS" 2>/dev/null; echo "devweb: $*" > /dev/kmsg 2>/dev/null; }
step "start"
# clean previous devroot mounts (they stack; newest first wins)
for m in \
  tmp/devroot/tmp/devroot/cgi-bin/nvram tmp/devroot/tmp/devroot/incoming \
  tmp/devroot/tmp/devroot/nvram tmp/devroot/tmp/devroot/tmp \
  tmp/devroot/tmp/devroot/bin tmp/devroot/tmp/devroot/lib \
  tmp/devroot/tmp/devroot/usr tmp/devroot/tmp/devroot/etc \
  tmp/devroot/tmp/devroot/dev tmp/devroot/tmp/devroot/common \
  tmp/devroot/tmp/devroot/sdcard0 tmp/devroot/tmp/devroot/sdcard1 \
  tmp/devroot/tmp/devroot/mongoose \
  tmp/devroot/cgi-bin/pkgs tmp/devroot/cgi-bin/nvram tmp/devroot/bin \
  tmp/devroot/lib tmp/devroot/usr tmp/devroot/etc tmp/devroot/dev \
  tmp/devroot/common tmp/devroot/sdcard0 tmp/devroot/sdcard1 \
  tmp/devroot/incoming tmp/devroot/mongoose tmp/devroot/nvram \
  tmp/devroot/tmp; do
  umount /$m 2>/dev/null
done
$BB rm -rf /tmp/devroot
$BB mkdir -p /tmp/devroot/cgi-bin/incoming /tmp/devroot/cgi-bin/nvram /tmp/devroot/cgi-bin/pkgs
for d in bin lib usr etc dev common sdcard0 sdcard1 mongoose incoming nvram tmp; do
  $BB mkdir -p /tmp/devroot/$d
done
# mongoose refuses to start without its digest file ("Cannot open
# /mongoose/.htpasswd").  A factory reset wipes /nvram/mongoose; recreate it
# with the user/realm/password the store API's dev_post uses (rokudev).
$BB mkdir -p /nvram/mongoose 2>/dev/null
if [ ! -s /nvram/mongoose/.htpasswd ]; then
  ha1=$(printf 'rokudev:rokudev:rokudev' | $BB md5sum | $BB cut -d' ' -f1)
  printf 'rokudev:rokudev:%s\n' "$ha1" > /nvram/mongoose/.htpasswd 2>/dev/null
  step "created /nvram/mongoose/.htpasswd (rokudev)"
fi
mount --bind /www/bin      /tmp/devroot/bin
mount --bind /www/lib      /tmp/devroot/lib
mount --bind /www/usr      /tmp/devroot/usr
mount --bind /www/dev      /tmp/devroot/dev
mount --bind /www/common   /tmp/devroot/common
mount --bind /www/sdcard0  /tmp/devroot/sdcard0
mount --bind /www/sdcard1  /tmp/devroot/sdcard1
mount --bind /nvram/incoming /tmp/devroot/incoming
mount --bind /nvram/incoming /tmp/devroot/cgi-bin/incoming
mount --bind /nvram/mongoose /tmp/devroot/mongoose 2>/dev/null ||
  cp -f /nvram/mongoose/.htpasswd /tmp/devroot/mongoose/.htpasswd 2>/dev/null
mount --bind /nvram        /tmp/devroot/nvram
mount --bind /nvram        /tmp/devroot/cgi-bin/nvram
mount --bind /tmp          /tmp/devroot/tmp
# /etc must be writable to drop ld.so.preload; copy it instead of binding it.
$BB cp -a /www/etc/. /tmp/devroot/etc/ 2>/dev/null
# The chroot's /tmp is a bind mount of /tmp; the Roku sandbox refuses
# PROT_EXEC mappings from that bind for the app user, so keep nopoly.so on
# the devroot's own tmpfs (cgi-bin) and preload it from there.
echo /cgi-bin/nopoly.so > /tmp/devroot/etc/ld.so.preload
# cgi-bin: writable copy; plugin_install wrapper runs the real binary with the
# correct argv[0] via runpi2.
$BB cp -a /www/cgi-bin/. /tmp/devroot/cgi-bin/ 2>/dev/null
$BB cp -f /tmp/runpi2 /tmp/devroot/cgi-bin/runpi2 2>/dev/null && chmod 755 /tmp/devroot/cgi-bin/runpi2
$BB cp -f /tmp/nopoly.so /tmp/devroot/cgi-bin/nopoly.so 2>/dev/null && chmod 755 /tmp/devroot/cgi-bin/nopoly.so
$BB mv -f /tmp/devroot/cgi-bin/plugin_install /tmp/devroot/cgi-bin/plugin_install.real
printf '#!/bin/sh\nexec /cgi-bin/runpi2 /cgi-bin/plugin_install.real "$@"\n' > /tmp/devroot/cgi-bin/plugin_install
$BB chmod 755 /tmp/devroot/cgi-bin/plugin_install /tmp/devroot/cgi-bin/plugin_install.real
# pkgs: the real tmpfs must be visible to the CGI (dev.status is written here
# and read by the store api at /www/cgi-bin/pkgs/dev.status).
$BB mkdir -p /www/cgi-bin/pkgs /tmp/devroot/cgi-bin/pkgs
mount --bind /www/cgi-bin/pkgs /tmp/devroot/cgi-bin/pkgs
# kill any old mongoose BY PID, then start ours on :80.  Try SIGTERM first
# (mongoose exits cleanly: "Exiting on signal ..."), then SIGKILL leftovers:
# Application's stock dev-installer mongoose is managed by Application, and
# killing it abruptly may upset the APIBroker.
for d in /proc/[0-9]*; do
  p=${d#/proc/}
  cmd=$(tr '\0' ' ' 2>/dev/null < "$d/cmdline") || continue
  case "$cmd" in *mongoose*) step "kill $p $cmd"; kill "$p" 2>/dev/null;; esac
done
sleep 1
for d in /proc/[0-9]*; do
  p=${d#/proc/}
  cmd=$(tr '\0' ' ' 2>/dev/null < "$d/cmdline") || continue
  case "$cmd" in *mongoose*) kill -9 "$p" 2>/dev/null;; esac
done
start_mongoose() {
  LD_PRELOAD=/tmp/nopoly.so $BB setsid /bin/busybox sh -c \
    'echo $$ > /dev/cgroup/memory/cgroup.procs 2>/dev/null; echo $$ > /dev/cgroup/cpu/cgroup.procs 2>/dev/null; exec /bin/busybox chroot /tmp/devroot /bin/mongoose -r /cgi-bin -p 80 -g /mongoose/.htpasswd -R rokudev -C "/cgi-bin/plugin_install$|/cgi-bin/plugin_inspect$|/cgi-bin/plugin_package$|/cgi-bin/plugin_swup$|/cgi-bin/plugin_voice$" -u app -z 300000' \
    >/tmp/mg-dev.log 2>&1 </dev/null &
}
start_mongoose
sleep 2
echo "-- mongoose --"
netstat -ltn 2>/dev/null | grep ':80 '
if ! netstat -ltn 2>/dev/null | grep -q ':80 '; then
  echo "!! devweb: mongoose not listening after first start, retrying"
  cat /tmp/mg-dev.log 2>/dev/null
  sleep 1
  start_mongoose
  sleep 2
  netstat -ltn 2>/dev/null | grep ':80 '
fi
step "netstat $(netstat -ltn 2>/dev/null | grep ':80 ' | tr '\n' ' ')"
cat /tmp/mg-dev.log 2>/dev/null
echo DEVWEB-DONE
