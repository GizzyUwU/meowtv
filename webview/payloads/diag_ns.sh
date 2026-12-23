#!/tmp/own/busybox sh
BB=/tmp/own/busybox
echo "=== ID ==="
id
echo "=== NETNS-SELF ==="
$BB readlink /proc/self/ns/net
echo "=== NETNS-PID1 ==="
$BB readlink /proc/1/ns/net
echo "=== TCP-SELF ==="
$BB cat /proc/net/tcp 2>/dev/null | $BB head -12
echo "=== TCP-PID1 ==="
$BB cat /proc/1/root/proc/net/tcp 2>/dev/null | $BB head -12
echo "=== PROC-NETSHD ==="
for d in /proc/[0-9]*; do
    c=$($BB cat "$d/comm" 2>/dev/null)
    case "$c" in netshd*|ptysh*) echo "${d#/proc/} $c";; esac
done
echo "=== MOUNTS ==="
$BB mount 2>/dev/null | $BB grep -E "tmp|devpts|root" | $BB head -15
echo "=== TMP-SELF ==="
$BB ls -la /tmp/own 2>&1 | $BB head -8
echo "=== TMP-PID1 ==="
$BB ls -la /proc/1/root/tmp/own 2>&1 | $BB head -8
echo "=== IN-CHROOT ==="
$BB chroot /proc/1/root /bin/sh -c 'echo CHROOT-OK; id; ls -la /tmp | head -6; ls -la /tmp/own 2>&1 | head -6; cat /proc/net/tcp | head -6' 2>&1 | head -30
echo "=== RECON-DONE"
