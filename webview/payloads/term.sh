#!/tmp/own/busybox sh
# Start (or restart) the network root terminal with diagnostics.
BB=/tmp/own/busybox
PORT=${1:-2324}

# Kill every netshd instance visible in /proc (app and main namespaces).
for d in /proc/[0-9]*; do
    c=$($BB cat "$d/comm" 2>/dev/null)
    case "$c" in
        netshd|netshd2|ptysh)
            echo "kill ${d#/proc/} $c"
            $BB kill -9 "${d#/proc/}" 2>/dev/null
            ;;
    esac
done
$BB sleep 1

echo "=== LISTENERS-BEFORE ==="
$BB netstat -lnp 2>/dev/null | $BB grep ":$PORT " || echo "none"

# devpts for the pty that busybox ash needs
$BB mkdir -p /tmp/ptsnew
$BB mount -t devpts -o newinstance,ptmxmode=0666 devpts /tmp/ptsnew 2>/dev/null
echo "=== DEVPTX ==="
$BB ls -la /tmp/ptsnew 2>&1

$BB rm -f /tmp/own/netshd.err
$BB chmod 755 /tmp/own/busybox /tmp/own/netshd2

( /tmp/own/netshd2 "$PORT" >/dev/null 2>&1 & )
$BB sleep 1

echo "=== SELFTEST ==="
$BB sh -c "{ echo 'id'; $BB sleep 1; } | $BB timeout 5 $BB telnet 127.0.0.1 $PORT" 2>&1 | $BB head -c 600
echo
echo "=== NETSHD ERR ==="
$BB cat /tmp/own/netshd.err 2>&1
echo "=== PTS ==="
$BB ls /tmp/ptsnew 2>&1
echo "=== PORT ==="
$BB netstat -lnp 2>/dev/null | $BB grep ":$PORT " || echo "not listening"
echo "=== RECON-DONE"
