# Hard-won device notes (do not re-learn these)

NowTV 3801UK / Roku OS 16.0.4, ARMv7. Device <device-ip>.

## There is NO developer mode / installer / hidden TV menu to use

Do NOT propose the "Home x3, Up x2, Right/Left/Right/Left/Right" developer
screen as a solution. Enabling developer mode on the TV is not available on
this unit. Boot execution cannot be obtained that way.

## Boot execution gate

`/etc/autostart` (runs as root from init) only sources `/nvram/autostart`
when `/proc/cmdline` contains `dev=1`:

    read roku_dev_mode rest < /proc/cmdline
    if [ "$roku_dev_mode" = 'dev=1' ] && [ -f /nvram/autostart ]; then
        source /nvram/autostart
    fi

`/proc/cmdline` on this device has NO `dev=1`, so nothing in /nvram runs at
boot. The cmdline comes from the bootloader; userspace cannot change it.

A hook is already staged in `/nvram/autostart` (starts `/tmp/own/netshd` on
port 2324 via `/nvram/tools/{busybox,netshd}`). If `dev=1` ever appears, that
gives a root shell at boot with no exploit and no PC. Port 2324 is closed
today, confirming dev=1 is absent.

## Root lifecycle

- Root comes only from the webview + Mali exploit chain (`webview/exploit`).
- Root does NOT survive an Application restart: Application dying takes the
  device down (last boot reason `watchdog 0x20`). Tested and failed:
  root-cgroup pinning, `/tmp/restart-application`, `wdog -k` keepalive,
  watchdog magic close, SIGHUP, holding /dev/watchdog open.
- Restarting only the home-screen channel does NOT reboot the device and
  root survives, but Application does not re-scan plugins.

## Multi-app

- Roku has one sideload slot (`dev`) plus a second independent slot
  `devlib` (installer `mysubmit=InstallLib`, launch with ECP `/launch/devlib`).
- The store stays in `dev`; the selected app runs in `devlib`.
  Verified with Roku's official hello-world.zip and the Gizzy demo.
- Packages in the library live in `/nvram/appstore/library` (persist across
  reboots); `dev`/`devlib` installs are pruned at boot and must be reinstalled.

## App data snapshots

- `reghelper/` runs in the devlib slot and shares its registry namespace, so
  it can dump/restore/clear app data through the official `roRegistry` API.
- `switch_app` saves the current app's registry, restores the target's, then
  installs/launches it. The TV UI's info key offers "delete saved data".
- Verified: count 4 -> relaunch to 6 -> restored -> next launch 5; clear -> 1.
- Roku keys saved data by plugin id: all apps in one slot share it.

## Software update blocking (persistent)

`/etc/hosts` is NOT persistent (rootfs is RAM). The store sets ConfigService
overrides in `/nvram/system.conf.db` instead:

    fw.swup.update.on.boot=false
    fw.swup.update.on.boot.force=false

Verified on device with `ConfigService -gs`.

## Useful on-device facts

- Free flash: ~55 MB of a 120 MB plugin allowance (`df` on /nvram).
- Biggest plugins are system libraries (lib-webkit 15.5 MB, cobaltlib 14.5 MB,
  Grand Central 7.7 MB); real apps are small (NOW 3.8 MB is the largest stored).
- Debug console on :8080 is unauthenticated (`plugins`, `press`, `target`,
  `type`, `genkey`, `remove_plugin`, ...). No plugin add/reload command.
- BrightScript console on :8085 is output-only: Ctrl-C breaks into the
  debugger dump, but `print`, `bt`, `cont` commands are ignored.
- `/persist:` and plugin persist images are shared system stores; do not swap
  them under running services.

## Package format and validation (2026-12-23)

- Official package ("Roku Channel PakV 3.0"): 0x1000-byte header
  ("Roku Channel PakV 3.0", version byte 1 at 0x20), then a plain SquashFS
  payload, then TLV metadata at the next 0x1000 boundary, then zero padding.
  TLV: magic `ff fe`, repeated `a` + u16 len + key, `v` + u16 len + value.
- `dev_hash` = MD5 of the SquashFS region *including* the padding up to the
  metadata (verified for 581836 and 11703).
- `dev_id` is not always SHA1(public_key): true for 581836 (0883cae7...),
  false for 11703 (dev_id 0883cae7... but its public_key hashes to 380629f6...).
- `pkg_checksum` (SHA1) and `pkg_checksum256` (SHA256) are plain digests, not
  RSA signatures (verifyrecover fails). Their coverage was not reproduced
  offline. `/nvram/plugins/<id>.unloaded/unloaded.txt` repeats
  `checksum=<pkg_checksum256>` and `devid=<dev_id>`.
- The dev Packager emits "Roku Channel PakV 2.0" instead: 0x20 header, 0x100
  RSA-encrypted key blob, 0x10 IV, AES-CBC body; the filename is
  `P<md5 of the .pkg>.pkg`. `plugin_inspect` needs the key passphrase.
- Content verification at launch: NOT yet proven either way. A 19977
  package with a repacked SquashFS appeared active, but the old plugin mount
  can outlive a package swap, so activity alone proves nothing; a clean
  unloaded-slot swap (46279 <- hello-world) did not launch. Verify by reading
  `/tmp/plugin/<dir>/pkg:/source/main.brs` from a fresh mount, not by ECP
  active-app. YouTube 837 does not launch even unmodified on this unit.
  Repacked SquashFS builds with the device's own
  `mksquashfs` (32K/zstd for 581836, 128K/zstd for 19977) are valid.
- `unloaded.txt`/`unloaded_with_mac.txt` are rewritten by the device; the MAC
  line is device-bound (`Roku::RPak::calcMAC` + a shm HMAC key) and cannot be
  computed from the package alone. Channel-store sync is server-driven (JWT),
  which is what prunes sideloaded packages at boot.
- `IsDevPluginAllowed()` (libUILib): allowed when
  `Roku::Brand::removeDevChannel()` returns 0, or `AppToken::allow(
  "channel_development")`, or `!Roku::GlobalData::v1::is_secure()`.
- The Packager reads `/nvram/incoming/devkey` (mode 600, uid 501) and needs
  its passphrase; the CGI runs as uid 33, so a replaced key must be mode 644
  to be readable. Packaged output is served from `/pkgs/<P...pkg>`.
- `/nvram/tools` now holds only busybox and `/nvram/autostart` is empty - the
  old dev=1 boot hook is gone.

## Root command endpoint (this boot, 2026-12-23)

- `appstore/patchonly.sh` installs a root CGI into the store runtime
  (`/tmp/appstore/www/cgi-bin/rootcmd`), so after a chain run:
  `curl 'http://<device-ip>:18080/cgi-bin/rootcmd?id'` runs as root.
  busybox httpd does not URL-decode the query, so spaces must be `${IFS}`.
  Helper: `/tmp/roku-poc/rshroot.py 'id; uname -a'`.
- The store daemon runs from the real `/tmp` (chroot /proc/1/root), so this
  endpoint survives channel exits, unlike anything in the app-sandbox /tmp
  (which is unmounted when the channel exits).
- `/nvram/poc-backup/` holds tarballs of 46279, 837, 19977 and 581836
  (package + unloaded metadata).

## Local-page flag + durable root CGI (2026-12-23, later)

- The gated BBC Sounds wrapper compares `ReadAsciiFile("persist:/poc_local")`
  to the string `"1"`. `echo 1 >` writes `1\n` and can never match; the file
  must contain exactly `1` with no trailing newline (`printf 1`).
- The store runtime `/tmp/appstore/www` is rebuilt from `/nvram/appstore/www`
  on every store restart, so root CGIs must be installed in the persistent
  `$DATA/www` as well (patchonly.sh now does both). A store daemon answering
  on :18080 does NOT prove patchonly.sh ran; check `/cgi-bin/rootcmd`.
- `appstore/patchonly.sh` installs a `pocarm` CGI
  (`http://<device>:18080/cgi-bin/pocarm?status|arm|disarm`) that scans
  `/proc/self/mountinfo`, `/proc/1/root/proc/self/mountinfo` and
  `/tmp/plugin/*/persist:`, matches the BBC Sounds manifest, and reports
  candidate / target / readback.
- Chain reliability: the OOB harness succeeds most runs, but the root stage
  often kills the webview before the drop shell connects (the app exits to
  the home screen). A run only counts when a connection appears on PC :4466
  and then :5566. Retry after relaunching 581836.
- Installing the store channel must use `launch=0`
  (`/cgi-bin/api/install?...&launch=0`): the default auto-launch replaces the
  app session that holds root, which killed patchonly.sh mid-run. The
  boot-hook audit in store/setup.sh is also too slow for that window
  (`AUDIT_NVRAM_HOOKS=0` from patchonly.sh).

## Where the gated BBC Sounds build actually is (2026-12-23, 17:00)

- It is in the `devlib` slot, not 581836: ECP lists `devlib` as BBC Sounds
  and `/nvram/incoming/devlib.zip` contains `html/poc.html` + the hooked
  `source/main.brs`. `/nvram/plugins/581836.zip` is the STOCK package (md5
  8f19129b..., same as the local `581836.zip`), and the running 581836
  `pkg:/source/main.brs` is the 2022 stock one (4290 bytes). A 16:10 reboot
  may have re-synced the 581836 slot.
- The flag itself is correct: from inside the running 581836 webview,
  `/proc/<webhost>/root/persist:/poc_local` = `1` (the BBC Sounds persist
  mount, matched by its manifest).
- The gated wrapper cannot be exercised in devlib: launching devlib with the
  BBC package exits ~0.8 s after the splash both with the flag armed and
  disarmed (and with a harmless `poc.html`), while the Gizzy demo launches
  fine in devlib. So this is a webkit/devlib limitation, not the flag.
- Consequence: the local-page branch is proven statically (exact flag value +
  wrapper source) but not by execution. Executing it needs the gated package
  active in the 581836 slot, e.g. a hot swap of the plugin package while root
  is held (backup in /nvram/poc-backup/581836.tar).
- The payload page itself IS proven to execute in the real webview: serve the
  built `poc.html` at `/exploit/poc.html` (server.py maps `/exploit/*` to
  `webview/exploit/`, and site.py routes that path to Vite) and navigate the
  console there. A synchronous same-origin beacon at the top of the page was
  recorded by the dev bridge (`log POC-PAGE-RAN`). External `http://` beacons
  are blocked as mixed content on the https page.
- Webkit apps only start from a production slot: installing the wrapper into
  `dev`/`devlib` via the dev installer makes Application enter "devlib UI"
  and exit ~0.8 s later, both with the flag and without, regardless of the
  page. So the wrapper cannot be exercised from a dev slot.
