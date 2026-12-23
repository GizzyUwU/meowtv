#!/tmp/own/busybox sh
# Device-side settings, applied from the root shell by tools/root_patch.py.
#   device_config.sh <ecpMode> <developerMode>
#     ecpMode:       "" | limited | permissive | default
#     developerMode: "" | on | off
BB=/tmp/own/busybox
ECP=$1
DEV=$2

if [ -n "$ECP" ]; then
    case "$ECP" in
        limited|permissive|default)
            echo "ECP set: enabled-$ECP"
            su app -c "ConfigService -so ExternalControl/NetworkMode=enabled-$ECP" 2>&1
            echo "ECP-NOTE: takes effect after Application restarts"
            ;;
        *) echo "ECP-BAD: $ECP (limited|permissive|default)" ;;
    esac
fi

if [ "$DEV" = on ]; then
    # The debug console on :8080 can (re)key the developer id with genkey.
    if $BB grep -qi ':1F90 ' /proc/net/tcp 2>/dev/null; then
        echo "DEVMODE: genkey on :8080"
        printf 'genkey\n' | $BB telnet 127.0.0.1 8080
    else
        echo "DEVMODE-NODEV: :8080 is closed - enable Developer settings on the device"
    fi
elif [ "$DEV" = off ]; then
    echo "DEVMODE-OFF-UNSUPPORTED: disable it in the device settings"
fi
echo "=== DEVCFG-DONE"
