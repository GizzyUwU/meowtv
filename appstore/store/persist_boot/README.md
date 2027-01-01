# persist_boot — non-dev boot root hook (RootKu `eval` primitive)

This is the `safe_mode_util.sh` `eval` boot hook from the RootKu project
([write-up](https://garbagebuild.github.io/rootku.html),
[source](https://github.com/ghostlabsus/rootku)) adapted to the NowTV
3801UK. Unlike every other `/nvram` boot hook, it is **not** gated on `dev=1`.

## Why it works

`/etc/autostart` runs `/bin/launch_app.sh` as uid 0. `launch_app.sh` sources
`/bin/safe_mode_util.sh` and calls `should_launch_rescueui()`, which calls
`extract_valid_config_file()` -> `params()`. `params()` does:

```sh
local val=$(sed -n "s/^$1=//p" $CONFIG_FILE)   # $CONFIG_FILE=/nvram/bootloop_recovery.cfg
eval "$1=$val"
```

So a line `BootLoopCount=0$(...)` runs the command substitution as uid 0 on
every boot, before Application starts. The substitution prints nothing, so
`eval` leaves `BootLoopCount=0` and the digits-only case check passes.

This is present byte-for-byte in the NowTV 3801UK 16.0.4.853 rootfs dump.

## Files

| file | role |
|---|---|
| `hook.sh` | installed to `/nvram/persist_boot/hook.sh`; starts `rs` on :8023 + cfg keeper and launches `onboot.sh` |
| `rs` | 1,172 B freestanding static ARM shell server (RootKu, md5 `9988449c…`) |
| `onboot.sh` | installed to `/nvram/persist_boot/onboot.sh`; runs as root at boot, follows persisted config and re-runs the appstore setup/install |
| `/nvram/persist_boot/payload.cfg` | armed copy of `/nvram/bootloop_recovery.cfg` |

When `config.jsonc` `persistence.method` is `"bootHook"` (the default),
`appstore/store/setup.sh` copies `hook.sh`, `rs` and `onboot.sh` from
`/nvram/appstore/persist_boot` (unzipped from the store bundle, along with
`persist_method`, `install_appstore`, `bootapp`, `busybox.gz` and
`patch6.gz`) to `/nvram/persist_boot`, writes `payload.cfg`, arms
`/nvram/bootloop_recovery.cfg`, and starts the hook now.  When the config
selects `"gated"` (the BBC Sounds backup), this install step is skipped.

## Boot auto-install (`onboot.sh`)

`hook.sh` starts `onboot.sh` in the background once per boot.  It reads the
persisted values from `/nvram/appstore`:

- `persist_method`: only `bootHook` runs the boot appstore action; `gated`
  leaves persistence to the BBC Sounds wrapper.
- `install_appstore`: `1` (from `setup.installAppstore=true`) means run the
  on-device store setup every boot; `0` skips it.

When enabled it restores the compressed static busybox from
`/nvram/appstore/busybox.gz` to `/tmp/own/busybox` (the stock rootfs busybox
lacks `httpd`), waits for Application/ECP on `:8060`, and runs
`/nvram/appstore/setup.sh` in the real root namespace.  `setup.sh` extracts
`patch6.gz` to `/tmp/own/patch6`, applies the `AuthToken::hasPerm` bypass to
the fresh Application process, recreates `/tmp/appstore`, starts the store
daemon, re-applies the persisted `device.bootApp` (`/nvram/appstore/bootapp`)
and reinstalls the Gizzy Store channel after the boot prune.  The log is
`/nvram/appstore/run/boot.log`.
The action is skipped if an exploit chain's `setup.sh` is already running
(`/tmp/appstore.setup.lock`), so installing the hook from the chain never
starts a second concurrent setup.

## Persistence detail

`Application` (`libUILib`, tags `rec.cfg.set`/`rec.cfg.rename`) rewrites
`bootloop_recovery.cfg` to defaults roughly 25–60 s after launch, and
`safe_mode_util.sh` itself `sed -i`s the counters on watchdog resets. The
keeper loop in `hook.sh` compares against `payload.cfg` every 2 s and restores
it. Because the keeper is rewrites the live file, bootloop rescue counting is
effectively pinned at zero while armed (same tradeoff as RootKu).

## Verify

```sh
nc <nowtv-ip> 8023          # main-namespace uid 0 shell, no app/DNS/dev needed
cat /nvram/bootloop_recovery.cfg
cat /nvram/persist_boot/payload.cfg
cat /nvram/appstore/run/boot.log   # onboot.sh log
```

After a reboot, `:8023` should answer ~20 s after the boot even with
Application sitting on the home screen and no channel launched.  With
`installAppstore=true` the store UI on `:18080` and the Gizzy Store channel
come back automatically as well (~30–60 s after boot once Application is up).

## Remove

From a root shell (8023 or the exploit chain):

```sh
rm -rf /nvram/persist_boot
printf 'BootLoopCount=0\nRescueUI_BootLoopThreshold=6\nRescueUI_RecoveryEnabled=true\nWDBootCount=0\n' \
  > /nvram/bootloop_recovery.cfg
# kill the keeper + rs
for d in /proc/[0-9]*; do
  c=$(cat "$d/comm" 2>/dev/null)
  case "$c" in sh|rs|busybox) tr '\0' ' ' < "$d/cmdline" 2>/dev/null | grep -q 'persist_boot\|/tmp/rs' && kill -9 "${d#/proc/}" ;; esac
done
```

Also disable the install step in `appstore/store/setup.sh` (`install_persist_boot`)
or remove `persist_boot/` from the store bundle if you do not want it re-armed.
