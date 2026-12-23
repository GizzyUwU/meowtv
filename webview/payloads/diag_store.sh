#!/tmp/own/busybox sh
# Diagnose the on-device store: persistent /nvram/appstore + real-root /tmp
# runtime + daemon (started inside chroot /proc/1/root).
BB=/tmp/own/busybox
R=/proc/1/root
$BB mkdir -p /proc 2>/dev/null
$BB mount -t proc proc /proc 2>/dev/null
echo "=== REAL ROOT ==="
$BB ls -ld $R $R/nvram $R/tmp 2>&1 | $BB head -5
echo "=== NVRAM DATA ==="
$BB ls -la $R/nvram/appstore 2>&1 | $BB head -20
$BB ls -la $R/nvram/appstore/library 2>&1 | $BB head -10
echo "=== RUNTIME (real /tmp) ==="
$BB ls -la $R/tmp/appstore 2>&1 | $BB head -15
$BB ls -la $R/tmp/appstore/run 2>&1 | $BB head -10
echo "=== PID / LOG ==="
$BB cat $R/tmp/appstore/run/httpd.pid 2>&1; echo
$BB cat $R/tmp/appstore/run/httpd.log 2>&1 | $BB tail -10
echo "=== LISTEN 18080 ==="
$BB netstat -lnt 2>/dev/null | $BB grep 18080
echo "=== STORE HTTP ==="
$BB wget -S -O /dev/null http://127.0.0.1:18080/ 2>&1 | $BB grep -E 'HTTP/|Connecting' | $BB head -3
echo "=== MOUNTS ==="
$BB chroot $R /bin/busybox mount 2>&1 | $BB grep -E ' /tmp | /nvram ' | $BB head -4
echo "=== RECON-DONE"
