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

## 2026-12-24 session: boot-hook audit + sandbox root shell

### Root shell this boot lands in the webkit sandbox

- Both chain runs today gave a `uid=0` shell that is INSIDE the webkit app
  sandbox: chroot to the app root (`ls /` shows `cachefs: common: cookies:
  ext1:.. pkg: persist: tmp`) plus a PID namespace (`/proc` shows only ~6 pids,
  `/proc/1` is the dead exploit process, `/proc/1/root/etc` does not exist).
  The old recipe "mount proc, then /proc/1/root is the real rootfs" does NOT
  work in this state - the notes above were written from shells that were NOT
  sandboxed. Reproduced twice in a row (relaunch 581836, run the chain, wait
  for :5566, then netshd on 2325).
- The sandbox shell still has full capabilities (`CapEff 0000001fffffffff`).
  `/proc/mounts` shows the GLOBAL mount table even though the paths are not
  accessible (plain chroot, not pivot_root). `/proc/net/tcp` is the global
  table and its extra pid/cmdline column leaks GLOBAL pids (Application=1820,
  netshd2=9601, mongoose=2439...). Syscalls take pidns-local pids only, so
  those global pids cannot be used for ptrace/kill from inside.
- busybox `chroot` chdirs into the new root, which pins `..` and defeats the
  classic chroot-escape. Mount-based escapes were not needed in the end (see
  next).

### NEW technique: device-node mounts from the sandboxed root shell

Full caps + global mount table = mount any backing device directly:

    BB=/tmp/own/busybox
    $BB mknod /tmp/dm/nv b 31 3          # mtdblock3 = /nvram (major 31 from /proc/devices)
    $BB mkdir -p /tmp/dm/nvmnt
    $BB mount -t yaffs2 /tmp/dm/nv /tmp/dm/nvmnt
    # -> /nvram contents, READ-WRITE, without rootcmd or the store daemon

- yaffs2 allows the second mount (the global /nvram stays mounted); treat it
  as shared: do not write anything the running system also writes.
- The real rootfs is device-mapper: `/sys/block/dm-*/dm/name` (sysfs mounted
  at /tmp/dm/sys) shows `dm-250 = auth_root`, 90312 sectors = 44.1 MB squashfs.
  `mknod /tmp/dm/auth b 253 250` + `mount -t squashfs` fails EBUSY (the dm-auth
  layer holds the bdev exclusively; `mount -o loop` and a manual losetup also
  fail). But dd READS it fine (magic `imgARMcCprod`).
- So the rootfs was dumped instead: `dd if=/tmp/dm/auth of=/tmp/dm/rt.img`
  (~2 s), then transferred as 4 MB base64 chunks over the netshd pty (11
  chunks, ~5 s each) and decoded on the PC. md5 `1dee59ff4d8b2908af97a9160e6df94d`
  matched on both ends.
- Saved at `~/backups/poc-20261224-rootfs/` (`auth_root.img` + `rt-root/`
  extracted with 7z). The tree has `etc bin init sbin usr lib custom config
  RokuOS www plugins ...`.

### Boot-hook audit result (the HANDOFF's next step 1): NO ungated /nvram hook

Searched the extracted rootfs (`etc bin init sbin usr/sbin`, 57 files mention
`/nvram`). Every place that EXECUTES or SOURCES something from /nvram is gated
on the bootloader cmdline `dev=1` - same pattern everywhere:

- `/etc/autostart` (also `config/autostart` copy): `source /nvram/autostart`
  and `/etc/autostart-dev` only when `dev_mode_enabled=1`
- `/etc/init.d/S56sound`: `source /nvram/S56sound` (dev=1)
- `/etc/bluetooth/bluetooth-setup.sh`: `source /nvram/S66bluetooth` (dev=1)
- `/etc/init.d/S21debugoverlay`: remounts `/nvram` with `exec` and bind-mounts
  every file in `/nvram/debug_overlay` over the rootfs - dev=1 gated too
- `/etc/profile`: prepends `/nvram` to LD_LIBRARY_PATH for `/nvram/*.so` (dev=1)
- `/etc/init.d/S20roku_cp_overrides`: USB/MFG AQ sideload into `/nvram/aq` (dev=1)

Other boot facts learned from the rootfs:

- `/etc/init.d/rcS` sources every `/etc/init.d/S??*` in order (`.bg.sh` ones
  in background). This is the complete boot script surface.
- `/nvram` is mounted `noexec` (S20nvram: `nodev,nosuid,noexec`) - shell
  `source` still works under noexec, binaries do not.
- `ZipMountServer` is started from `/etc/autostart` (always, no dev gate) and
  mounts plugin zips via plethora IPC (`/zip-client` `action:clear` etc.).
  It is THE boot-time package consumer.
- `S99rmdiscards` deletes `/nvram/plugins/<id>.unloaded` when
  `/nvram/plugins/<id>.delete_unloaded` exists - a writable control file.
- `S20nvram` bind-mounts `/nvram/incoming` at `/www/incoming`; mongoose serves
  `/www` on :80, so files planted in /nvram/incoming are served by the DEVICE
  at `http://<device>/www/incoming/...` with no PC involved.
- Package validation lives in `lib/libUILib.so`: symbols `IsDevPluginAllowed`,
  `removeDevChannel`, string `/unloaded_with_mac.txt`, and the message
  `developer install not allowed without channel_development auth token`.
  `bin/ZipMountServer` (81 KB, stripped) references `dev_id`.
- The MAC machinery itself is in `lib/libSecurity.so` (the lib patch6 patches):
  `Roku::RPak::calcMAC` (defined there, imported by libUILib),
  `Roku::CreateRPakHMACKey`, RPak trailer parser, and the string
  `/tmp/rpak_hmac_key` - the HMAC key is a FILE in the real /tmp, not (only)
  a shm segment. libUILib also strings `Roku.Security.RPC.LLATService` and
  both `/unloaded.txt` and `/unloaded_with_mac.txt` next to it, so unloaded
  metadata is read/written through an RPC to the security service.
- OPEN QUESTION (drives everything): is the rpak HMAC key stable across boots
  (derived from a device secret) or random per boot (`CreateRPakHMACKey`
  generating and writing the file at Application start)? If stable, a root
  session can compute valid MACs for any package offline and the 581836
  replacement becomes straightforward. Reading `/tmp/rpak_hmac_key` needs a
  real-namespace process (the sandboxed root shell cannot see the real /tmp;
  use the store daemon's rootcmd once the store is up, or decompile
  `CreateRPakHMACKey` in libSecurity).
- Local tooling gap: the PC's objdump has no ARM support and there is no pip;
  for the libUILib/libSecurity analysis install `capstone` (python) or
  `radare2` via pacman (needs sudo).

### Consequences for persistence

- The audit closes the "find a hook" path: persistent ROOT shell at boot
  without dev=1 does not exist in the boot scripts. The staged hook in
  `/nvram/autostart` (+ busybox in `/nvram/tools`) is still in place but stays
  inert without `dev=1`.
- The one remaining non-brick path is the 581836 package replacement (a
  production slot that the device itself reinstalls/launches at boot). What
  blocks it is the package identity/MAC validation; with the rootfs dumped we
  can now analyze that statically (libUILib + ZipMountServer) instead of
  guessing on the device.
- Operational win: `/nvram` is now writable from any root session (device-node
  mount) - patchonly.sh-style staging no longer needs the store daemon.

## Useful on-device facts (2026-12-22)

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
  (SUPERSEDED 2026-12-24: the MAC IS now computable offline - see
  "The unloaded_with_mac.txt MAC is fully forgeable" below.)
- `IsDevPluginAllowed()` (libUILib): allowed when
  `Roku::Brand::removeDevChannel()` returns 0, or `AppToken::allow(
  "channel_development")`, or `!Roku::GlobalData::v1::is_secure()`.
- The Packager reads `/nvram/incoming/devkey` (mode 600, uid 501) and needs
  its passphrase; the CGI runs as uid 33, so a replaced key must be mode 644
  to be readable. Packaged output is served from `/pkgs/<P...pkg>`.
- `/nvram/tools` now holds only busybox and `/nvram/autostart` is empty - the
  old dev=1 boot hook is gone.

## The unloaded_with_mac.txt MAC is fully forgeable (2026-12-24)

The device-bound MAC is broken. Verified against 9 device file pairs
(12564, 109022, 11703, 13, 19977, 26614, 46279, 54383, 155883 - all MATCH).
Reusable script: `.amp/in/calc_mac.py`.

- Key `K`: the 16-byte RPak HMAC key in SysV shm `ftok("/tmp/rpak_hmac_key",1)`.
  Dumped live this boot with the static ARM `shmdump` (deployed
  `/tmp/own/shmdump`): `<redacted-hmac-key>`. It is derived from
  constants (see derivation below), so it should be stable across boots; not
  yet re-verified after a reboot.
- MAC (the 64 hex chars at the end of `unloaded_with_mac.txt`) =
  `SHA256(K ‖ SHA256(K ‖ msg))`.
- `msg` = the plugin id **right-aligned in exactly 32 ASCII '0' chars**, then
  the mac-file body (all bytes except the last 64 = the hex MAC). The body is
  `channelVersionType=<...>\ndevid=<devid>\n`. Example for 12564:
  msg = `"00000000000000000000000000012564" + body` (27 zeros + id).
- The MAC covers only `channelVersionType` + `devid`. It binds the unloaded
  state to THIS device; it does NOT vouch for the rest of `unloaded.txt`
  (config_hash, url, checksum, ...).

Where it lives (RVAs are file offsets; load bases: libUILib = 0x41000000,
libSecurity = 0x43290000 - note the libSecurity base is NOT 0x43000000):

- Normalizer libUILib `0x41c16abc`: builds `string(32, '0')` (memset-fill
  `0x30` = '0', via the assign helper at `0x412182c8`), then memmoves the id
  right-aligned into it (helper `0x411e152c` = copy-from-range). Ids longer
  than 31 chars log `unld.txt.id.size.err` and are truncated to their first
  32 bytes. This zero-padding was the missing piece - space-padding guesses
  all failed.
- Reader `0x41c1b824`: maps `unloaded_with_mac.txt`, requires size > 0x40,
  body = size-0x40, recomputes the MAC over padded-id + body, compares the
  last 64 bytes; mismatch logs tag `set.vals.unld.mac.err` with
  `id/file/calc_mac/file_mac` and returns valid=0. Callers on valid=0 just
  skip the state load (soft fail - nothing is deleted or rewritten).
- Writer `0x41c1a1c0`: writes `unloaded.txt`, computes the MAC via wrapper
  `0x41c078f8`, writes `<dir>/unloaded_with_mac.txt`, renames atomically
  (`save.unld.txt.mac.err` on failure).
- Wrapper `0x41c078f8`: out = 33 bytes (32 MAC + 1 valid flag at [32]),
  calls calcMAC through PLT stub `0x411634e4`
  (`_ZN4Roku4RPak7calcMACEPKhi`, GOT 0x42073fbc).
- `Roku::RPak::calcMAC` libSecurity `0x432eb860`: reads the shm key,
  computes the double SHA256 above, sets out[32]=1. On shm failure it
  memsets out (valid=0) instead of failing loudly.
- `Roku::CreateRPakHMACKey` libSecurity `0x432eb678`: AES-CBC-encrypts ONE
  byte (0xb8) of a hardcoded 16-byte key (file off 0xb7297:
  `<redacted-key-const>`) with the global AES root key (rooted in
  device.dib) and writes the 16-byte result to the shm segment. That is why
  the shm dump gives the real key and why it should be boot-stable.

Call graph: the reader has 4 call sites (`0x41c1bc3c`, `0x41c1bc74`,
`0x41c1ec74`, `0x41c1edf8`), all reached only via vtable/function pointers
(no direct BL callers - indirect-call dispatch). `0x41c1ec74` is the
read-verify-update-rewrite flow: read MAC file, check the valid flag, extract
`devid` from the properties, update object fields, call the writer. So the
MAC is verified whenever the unloaded state is loaded, not only at install.

Persistence consequence: unloaded metadata for ANY plugin id can now be made
device-consistent offline (e.g. after swapping `/nvram/plugins/<id>.zip` or
rewriting `unloaded.txt`). Still unknown: whether the package zip itself is
verified at boot mount (`config_hash` / `pkg_checksum256` in unloaded.txt,
`ZipMountServer` mount path) - that is the next analysis target, not the MAC.

RE tooling that made this work (keep, do not re-learn):

- Tools in `.amp/in/`: `dfunc.py` (single-function disassembler, exidx
  bounds, pool/add-pc + PLT annotation), `picfind.py` (PIC ref + `--calls`
  BL/BLX/B scan - the trusted caller scanner), `exidx_scan.py` (function
  boundary map from .ARM.exidx), `pltscan.py` (PLT stub brute decode),
  `calc_mac.py` (the MAC).
- r2 `aaa` on libUILib: far too slow, never run it. Linear objdump desyncs
  (mixed ARM/Thumb, no mapping symbols). Word-literal searches for addresses
  are useless in libUILib (pure `ldr [pc]` + `add rX, pc` PIC idiom).
- picfind's BLX-mask bug is fixed; old pltscan caller lists are untrustworthy.
- Capstone + exidx-based function boundaries: 64955 functions in libUILib.

## PluginMounter checksum check at mount (2026-12-24)

Partial answer to "does the boot mount verify the zip": YES, there is a
checksum check in the mount flow. Function = `PluginMounter.cpp` mount,
libUILib `0x4126d13c` (size 0x1738, shared by install and boot/ZipMountServer
via the PluginPackageManager vtables).

- It reads the package's 0x24-byte PakV header, parses the TLV metadata, and
  extracts the package's own `pkg_checksum256` (fallback `pkg_checksum`) from
  it (helper `0x412a0a2c`).
- It compares that against the EXPECTED checksum from the plugin's attributes
  - `PluginAttributes::GetChecksum()`, i.e. the `checksum=` line of
  `unloaded.txt` - at `0x4126de88`/`0x4126df00` (string-equals helper
  `0x411873d0`, results ORed at `0x4126de90`: either digest matching is OK).
- Mismatch -> error log (5 values) and the reject path at `0x4126dfbc`
  (PluginPackageManager vtable call - unregister/cleanup), not a mount.
- So a modified package only needs its TLV `pkg_checksum256` and the
  `unloaded.txt` `checksum=` line to agree with each other - both are
  writable with the root shell, and the unloaded state is now forgeable
  (previous section). `pkg_checksum256` is a plain SHA256 (2026-12-23
  finding), not a signature.
- Bytecode/SDK2 caveat: `0x412a0a2c` also handles a `sourceDigest` TLV and
  logs "Bytecode package, using JWT source digest" (tag `chksum.srcd`) - for
  bytecode packages the SOURCE is verified against a server-signed JWT
  digest somewhere. Whether that JWT check runs at local mount (blocking a
  modified package) or only during download/store sync is NOT yet
  determined. If it only runs at sync, removing/replacing the `sourceDigest`
  TLV in a modified package may bypass it locally.
- Dev-signed packages: the mounter gates them on the
  `sideloaded_signed_pkg_devids` app-token list plus
  `Roku::GlobalData::v1::is_secure()` (`inst.mnt.signed.dev` /
  `inst.mnt.signed.dev.denied`).
- Disasm caveat: the mounter's middle (`0x4126dc34`-`0x4126de80`) is literal
  pools that desync linear disassembly; the flow between the header parse and
  the checksum compare is inferred from the branch structure, not fully
  decoded. The compares and the reject path themselves are solid.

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

## Stale loop binding: why swapped zips never reach the mount (2026-12-24, 02:40)

- `force-keep-list` works at launch time. After the 02:32 ECP launch,
  `/nvram/plugins/581836.zip` was still gated5 (md5 `545055fe...`) and
  `desc_cache.json.gz` still the patched desc6 - no re-download, no revert
  (checked 02:33:41 via rootcmd). The W6 launch-time sync revert did not
  happen with the override set.
- The launched channel still ran the STOCK main.brs. Root cause: the live
  BBC session's `pkg:` is `loop13.payload` over `/dev/loop13`, and
  `/dev/loop13` md5 is `65d5bc72...` - which matches NEITHER gated5
  (`545055fe`) NOR the last stock repack (`8f19129b`). The loop device was
  bound to an older, unlinked inode: every later swap of
  `/nvram/plugins/581836.zip` (path md5 verified!) never reached the mount.
  All earlier "swap verified but stock UI" results are explained by this.
- Loop size is 2240 sectors = 1146880 B = current file size, so the device
  md5 is a true content read, not padding - the stale-inode conclusion holds.
- In-place teardown is unreliable: `umount` of the session `pkg:` worked,
  `dmsetup remove loop13.payload/loop13.auth` and `losetup -d /dev/loop13`
  reported success, yet `/dev/loop13` still read the old content afterward
  and the session dir (MBAAAAJf21OJ) kept all its other mounts. A fresh
  bind needs the session gone or a reboot. Reboot issued ~02:38 to force it.
- Launch topology 02:32: `IAAAAA5x8Yr6` = "Roku Ecosystem" (loop5);
  `MBAAAAJf21OJ` = BBC Sounds (loop13 pkg: + loop15 persist:, 0883cae7 armed).
- rootcmd no-space trick: the CGI feeds the query to sh, so redirect-only
  commands work without staging: `cat</proc/mounts`, `md5sum</dev/loop13`.
  Needed because the sandbox root's nvram mount (`/tmp/dm/nvmnt`) vanished
  this session and remounting is denied pre-unlock (`mount: Permission
  denied` on `mknod b 31 3` + yaffs2 mount).

## Cold-boot test #1 contaminated; sync knobs + main-ns transfer solved (2026-12-24, 03:00)

- Reboot test at 02:38 (DNS dead) went to the OFFICIAL BBC UI: the hook never
  ran. Cause found afterward: the 02:37 relaunch sync (DNS still alive at that
  point) had ALREADY re-downloaded the stock zip - /nvram/plugins/581836.zip
  was stock (8f19129b, mtime 02:37) before the reboot. The gated zip never got
  a cold-boot chance. Also: desc_cache.json.gz was refreshed from the network
  at 02:50 (33085 B, CDN values) - the launch/periodic sync rewrites the cache
  whenever it can reach the catalog, then re-downloads on mismatch.
- force-keep-list did NOT survive reboot (config overrides are runtime-only,
  re-set it every boot) and did NOT stop the 02:37 re-download either.
- Fix staged: `fw.plugins.syncall.always-fail=true` (readback true, via
  /bin/ConfigService) + keep-list re-set + gated5 zip re-staged (545055fe) +
  desc6 cache re-staged (304acf52). With the sync failing early nothing should
  rewrite the zip or cache, so the cold boot should fresh-bind the gated zip.
- Main-ns file transfer without any sandbox: the store CGI's stdin is the
  HTTP request body, so `curl -X POST --data-binary @file
  'http://<dev>:18080/cgi-bin/rootcmd?cat>/dest'` writes files as root in one
  shot (1.1 MB zip verified byte-exact). rootcmd query quirks: `${IFS}` works
  for ls/md5sum, but the store daemon mangles some queries (echo/wget tests
  returned empty, ConfigService args got spaces turned into "."). Robust
  pattern: POST the script to /nvram/tmp/x.sh (mkdir -p /nvram/tmp first -
  it does not exist after a fresh boot), then `sh</nvram/tmp/x.sh`.
- /bin/ConfigService is the real binary (store busybox lacks it as an applet);
  call it bare in scripts (PATH=/sbin:/usr/sbin:/bin:/usr/bin).
- root_patch + patchonly needed TWO chain runs this boot: the first drop
  session died during ext-terminal setup (ConnectionResetError) after patch6
  had patched; the second runAll (console page from webview cache, bridge
  alive ~30 s after relaunch, NO /tap/sounds fetch needed) completed it and
  rootcmd came back. The webview cache keeps the console page across boots -
  the bridge returns after relaunching the app even when nothing is fetched
  from the network.
- DNS-dead window evidence: dns.log grew only +433 B between mark and kill,
  no bbctvapps queries in it. The device made no hijack lookups while DNS was
  up and idle; with DNS dead nothing could resolve at all.

## Config/flags audit (2026-12-24, 03:15) - full write-up in CONFIG-FLAGS.md

- fw.*/svc.* flags are NOT stored on device (grep of all /nvram: only our
  scripts match); they come from the cloud config service each boot.
  `ConfigService -so` overrides are RAM-only, wiped by reboot (verified twice;
  only fw.swup.update.on.boot=false survives, re-set in-process by
  Application). No persistent flag path exists.
- All persistent /nvram boot hooks (debug_overlay bind-mounts, autostart
  replacement, USB aq/pq sideload) are dev=1-gated - unusable.
- dnsmasq: chroot /var/run/dnsmasq, conf-dir /etc/dnsmasq.d is RO bind-mount,
  upstream /tmp/dns/upstream regenerated per boot. No persistent DNS block.
- system.conf.db (CamelCase keys, linkdbedit) persists but only records state.
- SURVIVING REBOOT and ours: the webview HTTP cache (persist:-backed).
  Console page restored from cache ~30 s after relaunch with no /tap/sounds
  fetch, twice (02:49, 03:04). Drop shell connects by raw IP.
- New persistence design (no DNS hijack): one-time plant of a self-contained
  auto-running exploit page in the webview cache; every boot+launch then
  restores it and re-roots via the IP-direct drop shell. Catalog sync fight
  becomes irrelevant.

## dev=1 deep dive (2026-12-24, 03:30) - can it be set?

Question: is there any way to get `dev=1` into the kernel cmdline so
`/nvram/autostart` runs at boot (full persistence, no exploit needed)?

**Every dev=1 consumer, mapped (all read `/proc/cmdline` at BOOT time only):**

| Script | Check | What it unlocks |
|---|---|---|
| `/etc/autostart` | `dev=1` must be the FIRST cmdline token (`read roku_dev_mode rest`) | sources `/nvram/autostart` as root, before the app supervisor loop |
| `/etc/init.d/S80servers` | first token | root telnetd on :23 (`/usr/sbin/telnetd -l /sbin/loginsh`) |
| `/etc/init.d/S21debugoverlay` | `grep -q dev=1` (ANYWHERE in cmdline) | bind-mounts `/nvram/debug_overlay/<path>` over rootfs files |
| `/etc/init.d/S11grsec` | first token | disables grsec `roku_proc_pid_maps`/`roku_proc_page_monitor` sysctls |
| `/etc/init.d/S20roku_cp_overrides`, `S23aqpq_script.bg.sh` | first token | USB aq/pq script sideload |
| `/etc/init.d/S56sound` | first token + `/nvram/S56sound` | ALSA init replacement |
| `/etc/bluetooth/bluetooth-setup.sh` | first token + `/nvram/S66bluetooth` | bluetooth init replacement |
| `/etc/automount.sh` | first token | USB mounts rw instead of ro |
| `/etc/init.d/S68rclogd` | first token | console size only |

- CORRECTION to earlier note: `bin/launch_app.sh` does NOT read
  `/proc/cmdline` at all. The autostart hook lives only in `/etc/autostart`.
- **Runtime cmdline spoof is useless**: every consumer runs once at boot,
  before any of our code can run. `automount.sh` re-reads on USB events only.
  A bind-mount of a doctored cmdline over `/proc/cmdline` (needs main-ns root
  anyway, which we only get post-boot) arms nothing that has not already run.

**Where the cmdline comes from (MStar MBoot / U-Boot):**

- `/proc/cmdline` = `setenv bootargs "${rokudevmode} ${rokumemconfig}
  ${rokucpuconfig} vmalloc=512m ${miscmdline} ${rokuconsole} ethaddr=...
  ${rokurootfs} init=/init ${mtdkernel}"` + pwrpulses appended (from MBoot's
  compiled-in `bootcmd`). So `dev=1` enters as the value of the MBoot env var
  `rokudevmode` - first token, exactly what `/etc/autostart` wants.
- The compiled-in DEFAULT env (found in both firmware copies at NAND abs
  ~58980639 Update and ~126376223 Active) contains only: baudrate, rokuautoboot
  (rokuboot print_banner_simple; rokuboot kernel), rokucpuconfig(empty),
  rokupowermode, rokurootfs (root=/dev/mtdblock_robbs1 ro rootfstype=cramfs),
  rokukernel=nand, rokurev=23, bootcmd, fullstartupcmd, uboot_break=no,
  loadaddr=0x28500000, power test vars, osd_language. NOT in it:
  rokudevmode/rokumemconfig/miscmdline/rokuconsole/rokunet/mtdkernel - those
  are set per boot by MBoot's own commands (`rokusetup`, `rokumtd`,
  `rokuboard init`, `rokusecure`).
- **There is NO live/persistent U-Boot env on flash.** Full plaintext coverage
  of the whole 256MB NAND (mtd7 head 154MB + full mtd3 + mtd0 + mtd4/5/6): the
  only env text anywhere is the two compiled-in copies. mtd3 "RW enc" is
  encrypted from byte 0 (it is /nvram: yaffs2 on /dev/mtdblock3, mounted
  noexec,nodev,nosuid - that is why executables get copied to /tmp). mtd4
  LLAT and mtd6 ID are fully erased (all 0xFF); mtd5 PC holds 149 bytes.
  If MBoot has an env read area it is erased (falls back to default env) or
  encrypted. `ubappedit` (U-Boot env editor) exists only on gilbert/amarillo
  platforms, not this one.
- MBoot image copies exist in Update (at mtd1-relative ~46.2-57.2MB windows)
  and Active; the Boot partition (mtd0, 1.5MB) holds the live loader,
  compressed (CIS at 0 and +128k, MXIC MX30LF2G28AB).
- The `dev=1` / `rokudevmode` / `** Dev Mode: ` strings in MBoot sit right
  next to signature-certificate-looking strings (`u-boot`, `debug`,
  `application`, `identity`, `platform=`, `expires=`, `version=`,
  `manufacturing`). Working theory: dev=1 comes from the SIGNED FIRMWARE
  certificate (a debug-signed build), not from any writable config. MBoot is
  fully position-independent (no absolute string pointers in the image), so
  pinning the exact decision code needs PIC-aware RE of a 4.6MB ARM binary.

**The PC partition = encrypted PersistentConfig, officially writable:**

- `/bin/pcedit` (rootfs) reads/writes mtd5 via `Roku::PersistentConfiguration`
  (CustomInfo/GlobalData 2v1-style, encrypted at rest). Via rootcmd it works:
  `pcedit -b /nvram/tmp/pc.bak` (backup), `pcedit KEY` (read),
  `pcedit KEY=VALUE -w` (write). Usage: `pcedit [HELP] | [OPTION | KEY |
  KEY=VALUE]...`, `-w` write, `-wf` force, `-b/-r` backup/restore, `-c` checks
  auto-restore (can trigger reboot - do not use casually).
- Current keys: mfgdatemonth=8, mfgdateyear=2019, pid=D4,
  wifimac=<wifi-mac>, countrycode=GB, guidedsetupdone=false.
- The namespace is open (any key readable; unset shows "(unset)"): probed
  dev_mode/devmode/developer/firmware_type/secure/security/identity/
  manufacturing/debug/platform/region/info/model/flags/* - all unset.
  MBoot does reference PC keys (`info/model`, `flags/MODEL_HAS_USB`,
  `flags/MODEL_HAS_ETHERNET`, `speaker_demo_mode`, `board/power_test/*`,
  `board/temp_test/*`), so PC keys ARE read at boot - but the key that gates
  `rokudevmode` (if any) is unidentified.
- Backup kept: device `/nvram/tmp/pc.bak`, local `.amp/in/dev1-flash/pc.bak`.

**Conclusion:** dev=1 cannot be set via any file, flag, or env on device.
Remaining routes: (a) identify the MBoot PC key / cert logic via deep PIC RE
of the MBoot binary (uncertain payoff), or (b) patch the MBoot loader in mtd0
(plus both firmware copies, or an update reverts it) - brick risk, possibly
signature-checked, needs explicit user consent. Neither is recommended.
The practical persistence path stays the self-contained webview-cache chain
(section above).

## MBoot patch feasibility (2026-12-24, ~03:40) - flash layout + secure boot

Follow-up to the dev=1 question: "can we just patch MBoot, we have root?"

**mtd0 (Boot, 1.5MB) layout - fully mapped, every region duplicated 2x
(byte-identical pairs, NAND redundancy):**

| Offset | Size | Content |
|---|---|---|
| 0x00000 | 128k | CIS #1 (`MSTARSEMIUNFDCIS`, MXIC MX30LF2G28AB, hw config) |
| 0x20000 | 128k | CIS #2 (identical copy) |
| 0x40000 | 128k | PARM #1 - `PARM` magic, header, then ENCRYPTED data (uniform ~8.0 entropy from 0x100 on) |
| 0x60000 | 128k | PARM #2 (identical copy) |
| 0x80000 | ~40k | LDR0 #1 - `LDR0` magic, load 0x3ff8a000, size 0xa010, PLAINTEXT AArch64 first-stage code |
| 0xA0000 | | LDR0 #2 (identical copy) |
| 0xC0000 | 256k | BIN0 #1 - `BIN0` magic; header says compressed 253,175 / uncompressed 684,128 bytes; content ENCRYPTED (no compression magic anywhere, uniform entropy) |
| 0x120000 | | BIN0 #2 (identical copy) |
| rest | | erased (0xFF) |

**Boot chain (from LDR0's strings + structure):**

- LDR0 (plaintext, 40KB) authenticates and runs BIN0: strings `Hit BIN`,
  `Invalid BIN_Entry, MIUPos or size`, `BINE`, `app auth failed`,
  `check BINE failed`, `dynasty fail`, `PFAIL`, `bump dynasty in otp`,
  `not secure ok`, `partnum check fail`, `chip 0x`, `range check fail`,
  `Samarillo1080_mvpd1.0.0.48`. The `dynasty`/`otp` strings = MStar
  efuse-keyed authentication with anti-rollback counters.
- BIN0 (encrypted, 684KB unpacked) IS the live MBoot: size matches the MBoot
  code inside the Active partition's update package (same code + appended
  splash assets there: `splash_h264.ts`, `splashpowerfail.jpg`,
  `splashhot.jpg`). It composes bootargs (`${rokudevmode}` first token) and
  verifies+boots the kernel (`rokuboot - find, verify and boot signed image
  (either kernel, uboot)`).
- Firmware packages (inside Active/Update) use `imgARMcC` headers (256B):
  name(`prod`/other), type, total size, data size, 0x100 header size, load
  addr, magic 0x6ae1560x, **20-byte SHA-1 + 128-byte signature blob**.
  The 11.4MB package at Active+46.4MB (load 0x26500000) contains the
  plaintext MBoot + splash assets + default env - it is the SIGNED UPDATE
  PAYLOAD, not the executed loader. The kernel image (Active+8) has the same
  header style.
- The rootfs itself is additionally dm-verity'd (`roothash=` in cmdline,
  auth_root device dm-250).

**Why root does not help below the kernel:**

1. The live MBoot is BIN0: encrypted with (presumably) an OTP/efuse-derived
   key. We cannot decrypt, patch, or re-encrypt it; PARM (also encrypted)
   likely holds its table/keys. Root gives flash write, not key material.
2. Even with the bytes, `dynasty` anti-rollback in OTP gates it.
3. Patching LDR0 itself (the only plaintext executable) is gated by the mask
   ROM's own verification - a wrong LDR0 = instant brick, and the ROM's
   verification is not visible to us at all.
4. The plaintext MBoot copy in Active sits inside an RSA-signed package;
   and if the loader even accepts the package, the signature fails.

**What WOULD have worked (for reference on softer devices/firmware):** if
BIN0 had been plain LZMA, the patch would be trivial and override-proof:
edit the compiled-in `bootcmd` string inside the compressed image, replacing
`${rokudevmode}` (14 bytes) with `dev=1` + 9 spaces (14 bytes, length
preserved) - no env logic to defeat, dev=1 lands as the first cmdline token
at every boot. Documented here so it does not get re-derived.

**Conclusion:** MBoot modification is NOT feasible on this unit. Hardware
secure boot covers the boot chain; Linux root does not extend below the
kernel. The practical persistence path remains the self-contained
webview-cache exploit chain.

## Can anything persistent fake dev=1? (2026-12-24, ~03:50) - no

Question: is there any persistent writable location that could make the dev=1
checks pass without the bootloader?

The gate is NOT a file. Every consumer does `read x rest < /proc/cmdline` (or
`grep -q dev=1 /proc/cmdline`), and `/proc/cmdline` is regenerated fresh each
boot by the locked bootloader (MBoot in encrypted BIN0). Persistent storage
plays no part in it, so nothing persistent can influence it.

Inventory of writable persistent storage on the device and its boot-time use:

- `/nvram` (yaffs2 on mtdblock3, rw but noexec,nodev,nosuid) - the ONLY
  writable persistent store. Boot-time consumers of /nvram content:
  `/etc/autostart` sources `/nvram/autostart`, S56sound sources
  `/nvram/S56sound`, bluetooth-setup sources `/nvram/S66bluetooth`,
  S21debugoverlay bind-mounts `/nvram/debug_overlay/<path>` over rootfs
  paths - ALL dev=1-gated (verified by grep over every init script and
  autostart; nothing else sources or executes from /nvram at boot).
- `/www/incoming` is literally a bind mount of mtdblock3 (/nvram) with
  `rokubind` - the device's own web server (mongoose/rokushell) serves
  persistent nvram content over HTTP. Useful as a PC-independent payload
  delivery path, not a boot hook.
- `/custom` is a SECOND authenticated read-only cramfs
  (`/dev/mapper/auth-mtdblock_robbs1 /custom cramfs ro,noexec`) holding
  factory PQ/AQ calibration (`/custom/pq`, `/custom/projects`). Same
  authenticated-image protection as the rootfs; not writable.
- `/` rootfs: squashfs ro + dm-verity. Kernel: signed. Boot chain: OTP-locked.

The only "fake" possible is a runtime bind-mount of a doctored cmdline over
`/proc/cmdline`, which requires root first (circular) and dies at reboot -
and every dev=1 consumer has already run by then. Dead end confirmed.

## Webview "cache persistence" debunked; real webview stores mapped (2026-12-24, ~12:00)

The W7 conclusion "the webview cache restores the console exploit page across
reboots with no /tap/sounds fetch" is WRONG. Evidence this session:

- site.log shows `GET /tap/sounds` after EVERY post-boot launch: 03:04:57
  (first launch after the 03:03 boot), 03:17:51, 03:47:17, 11:16:00. The page
  is fetched fresh from the hijack every time.
- The "seq continues across reboot" observation (658 -> 688) is an artifact:
  on every load the page calls `GET /__cmd?top=1` and adopts the PC server's
  current seq as its poll position. A fresh page looks like a resumed one.
- In-page ground truth via the bridge: `performance.navigation.type = 0`
  (fresh navigate), `applicationCache.status = 0` (UNCACHED), no service
  worker, localStorage keys are only `users`/`device` (BBC's own).
- The webhost process (QtWebKit 4.10, `pkglib-webkit:/webhost`, exec'd
  directly by `/bin/Application`, PPid 1824) holds NO disk-cache fd at all;
  its sandbox cachefs mount is a `rokubind` alias of the global RAM cachefs,
  and the cachefs daemon's `--persist-dirs=/sdcard0/cachefs,/nvram/cachefs`
  point at directories that do not exist. There is no persistent webview
  HTTP cache on this box.

Consequence: with the stock package the DNS hijack is required for every
single page load. There is no cache to harden. On-device persistence has to
come from the package/persist layer instead (the gated-wrapper path).

Where the webview's persistent stores actually live (all confirmed live via
ZipMountServer fds and the webhost fd table):

- localStorage: html5_storage FUSE (served by ZipMountServer) is backed by
  `/nvram/plugin_locale_storage/<devid>/https_www.live.bbctvapps.co.uk_0.localstorage`
  (3072 B, survives reboot).
- cookies: `/nvram/plugin_cookies/<devid>/` (Tikn4190, XMTJ4190, nSLh4190 -
  BBC session cookies).
- persist: = the ext2 image `/nvram/plugin_persist/<devid>` loop-mounted at
  `/tmp/persist_mounts/<devid>`; the BBC one contains only our `poc_local`.
- ZipMountServer (`/bin/ZipMountServer`, 10 fuse fds) serves the per-plugin
  `pkg:` zip fuses plus `cookies:` and `html5_storage:`; the single global
  `memcachemount` process serves only /var/cache/cachefs (+ rokubind aliases).

/dev/nvram/incoming is processed at boot WITHOUT dev=1: ZipMountServer holds
open fds on `/nvram/incoming/dev.zip` and `devlib.zip` after a fresh boot and
`dev.zip.metadata.json` is rewritten at boot time (03:05). Both are OUR
packages (dev.zip = the SceneGraph store, devlib.zip = the webkit wrapper
testbed). Dev slots are re-installed from incoming every boot and are NOT
catalog-synced - but webkit apps still cannot run from dev slots (0.8 s exit,
prior finding), so this is a persistence primitive for BrightScript dev
packages only.

## Package validation rule learned from the 03:55 breakage (2026-12-24)

What happened: staged gated5 + edited `unloaded.txt` checksum to the zip's
file sha256 (cde9dc42...) + staged desc6 record (same sha, sz 1146880) ->
reboot -> launching 581836 gave "can't open app: bbc sounds could not be run
because it could not be reinstalled from network". Webview never opened.

The rule: the launch-time mount validation compares the package's INTERNAL
TLV checksums against `unloaded.txt`'s `checksum=` line. That line holds the
package's `pkg_checksum256` value (stock = 0d481419fbfd...), NOT the zip
file's sha256 (stock file = 290d2f84...). build_pkg2.py's gated builds keep
every stock TLV except dev_hash + merkle root, so gated5's TLV checksum is
STILL 0d481419 - the correct move was to leave `unloaded.txt` untouched.
My edit made validation fail; the automatic reinstall then also failed
because my poisoned desc_cache record (sha cde9dc42) can never match the
CDN artifact (1121200 B, different sha), so the error looped.

Recovery (all via rootcmd after re-rooting): restore zip (8f19129b),
unloaded.txt (checksum 0d481419), desc_cache from the on-device
`desc_cache.json.gz.orig`, remove `persist:/poc_local`. Verified the channel
launches normally afterwards.

Also settled this session:
- The RPak HMAC key is boot-stable: the device's current
  unloaded_with_mac.txt verifies with the same offline key
  (<redacted-hmac-key>...) post-reboot (`calc_mac.py --verify` -> MATCH). HANDOFF
  open item 4 closed.
- iPlayer is a valid recovery path when 581836 is broken: launch 11703,
  the hijack serves the console page at `/tap/iplayer` (intercept rule is
  host-based, any path), and the full chain re-roots from there.
- The installed 11703.zip is OUR gated iPlayer build (121b5269 = cur11703.zip)
  and it launches fine - its wrapper does not hook the URL (pre-flag design);
  its webview still fetched /tap/iplayer through the hijack.
- `/nvram/tmp` does not exist after a fresh boot: `mkdir -p` before the
  POST-body script pattern.
- desc_cache.json.gz is Roku's non-standard JSON (`"k", v :` pair syntax,
  newline-indented, top-level list of records); BBC Sounds = record index 22.
  desc5.gz had gated5's sha256 but stock's sz (inconsistent);
  desc_cache_patched.json had gated3's sha + right size. Rebuilt as desc6.gz
  (sha cde9dc42 + sz 1146880, md5 acb2945c) - correctness of the sz semantics
  for the boot sync is still an open question.
- The launch "sync" writes desc_cache from the live catalog and re-downloads
  stock when it can; with the sync failing (DNS down) it leaves zip + cache
  untouched. force-keep-list prevented the launch-time revert in the 02:32
  test but does not survive reboot.

## Channel sync reverse engineering (libUILib) - what rewrites desc_cache and what to do about it (2026-12-24 ~12:05)

Subagent RE of `lib/libUILib.so` (rootfs dump, link-time base 0x41000000; scratch in
/tmp/sync-re/, notes.md + picfind2.py). Answers:

- `desc_cache.json.gz` is the plugin descriptor cache, owned by `DescriptorCacheImpl`
  (singleton init 0x41244548, path "/nvram/desc_cache" + ".json.gz", tag persist_dc).
  Restore 0x41242390 (gz->Json::parse->map<id,value>), persist 0x4124d938
  (per-record toStyledString, tmp-file+rename, logs "persisted %d %lluKiB").
- Sync drivers: BrightScript::Plugins::SyncAll wrapper 0x41296fc4 ("Packages started.
  syncOnly=%d plugin=%.*s source=%u server=%s reason=%s"); boot/periodic UDC watcher
  ("Triggering async syncAll from UDC response" ~0x41c67274); IdleSyncer::Run
  0x4125af4c (thread bs.plugs.bckg., sleeps per fw.plugins.periodic-update.*-secs +
  fw.idle.sync.jitter, skips guest profiles); single-plugin launch sync 0x412965b4
  (getChannelItem; "sync.single.plugver.overrid", x-roku-reserved-test header);
  Plugin::UpdateIfPending 0x41361ec5.
- Re-download trigger: per-channel "desc hash vs plugin hash" -
  "ePendingUpdate: %s %s %d desc hash %s plugin hash %s" (0x41c66c70 in the
  PluginSyncV2 RCO path 0x412a06b4) sets IsUpdatePending (Plugin::IsUpdatePending
  0x41361e3f, flag at this+0x11e, recurses over library dependents). Install cluster
  logs "Setting cached checksum for %s to %s" (0x41c6082e), "channelVersionID's dont
  match !!! %s %s" (cv compare), "( %s) - rom: %i running: %i, cached: %i,
  invalid_cache: %i, checksum_matches: %i" (0x41c608c7). The installed zip's sha256 is
  computed via BrightScript::PluginUtils::ncovChecksum ("Calculated sha256sum of %s:
  %s, size: %d", 0x41c655ac) and compared against the RECORD's checksum field. So the
  desc_cache record sha256/sz IS what the sync compares - desc6 (gated sha+sz) should
  make the sync keep the gated zip.
- Channel download URL comes from the record's url/bc.u field (no unloaded.txt url=
  parsing found in libUILib). Static system plugins use fw.service.static-plugins-url.
  PluginInstall state machine 0x41293e8c re-downloads on invalid_cache and validates
  the download against the record's sha256+sz; on success it REWRITES unloaded.txt
  (writer 0x41c1a1c0, MAC-protected). The "could not be reinstalled from network"
  dialog string is at 0x41d68d40 - it is the consequence of download/validation
  failing, not a separate check.
- Persistent on-device knobs (LinkDB config store /nvram/system.conf.db; all fw.*/fs.*
  flags read via ConfigService/AttributeValues; /bin/ConfigService -so sets an override
  WITHOUT dev mode, -lo lists, -ro resets):
  1. fw.plugins.syncall.always-fail=1 - read as bool at 0x4129710e INSIDE the SyncAll
     wrapper 0x41296fc4, before any catalog fetch/descriptor refresh/install:
     if set, logs and returns -10 immediately. Blocks desc_cache rewrite and stock
     re-download entirely (all channels, syncs report failed).
  2. fs.system.desc-cache-idle-sync=0 - IdleSyncer routes to startPluginSync(true)
     instead of the full descriptor sync (mitigation only).
  3. Idle timing: fw.system.force-idle-sync, fw.idle.sync.jitter,
     fw.plugins.periodic-update.{min,max,sleep-min-clamp}-secs,
     fw.system.hs-markup-idle-sync-idle-minutes/-threshold-hour.
  4. Per-channel lists: fw.channels.force-keep-list / force-update-list / force-load /
     no-background-install-list / add-list / remove-list / ignore-list / install-list,
     fw.ui.prevent-sync-delete, fw.system.nvramonly-list (exempt from makespace;
     defaults 155883,12,13,837 - add 581836 to protect the zip from deletion, does NOT
     stop the checksum re-download), fw.system.sync-pkgs-no-fslock.
  5. debug.*: debug.plugins.syncall.force.emptydevid, debug.plugin.install.download.
     fail.simulate, debug.plugin.install.force (consumers not located; may be
     dev-gated). Runtime-only: svc.sync.disable/enable commands (SyncAllSuppressor).
  Unknowns: exact JSON field -> PackageDescriptorField enum mapping; the -so override
  physical record layout in system.conf.db; whether -so survives reboot (W7 said no,
  testing now with always-fail).

## Root chain fix: mali_tbl baked callback IP (2026-12-24 ~11:55)

After the phone-hotspot reboot (<old-subnet> -> <new-subnet>) every root attempt failed with
"[!] no root shell yet": the drop shell (:4466) arrived, mtbl ran to uid 0 and printed
"root shell requested", but the root-shell callback never hit the PC's :5566. Cause:
the callback IP is baked into `webview/payloads/mali_tbl_5566.elf` as ARM immediates
at file offset 0x1308 `movw r0,#<lo16>` + 0x130c `movt r0,#<hi16>` =
<pc-ip> (<ip-word>). The page payloads get their IP patched at runtime
(console.js patchRootSource), but root_patch.py uploads mtbl as-is. Evidence: all 9
"ROOT shell from" lines in root-po1.log are from <device-ip> - zero from the new
network.

Fix: patched the two immediates to <pc-ip> (<ip-word> -> movw #<lo16> /
movt #<hi16>; 0x1308: <movw-word> -> <movw-word>, 0x130c: <movt-word> -> <movt-word>). Original
saved at /tmp/mali_tbl_5566.elf.bak-<subnet>. First run after the patch got uid 0 and
rootcmd :18080 came up. WHEN THE HOTSPOT IP CHANGES AGAIN, re-patch: find the
movw/movt pair at 0x1308/0x130c and write the new imm16 halves (low, high of the
LE u32 of the IP), or generalize root_patch.py to patch it from config pcIp.

## dnslog.py now resolves via DoH (2026-12-24 ~11:45)

The network's port-53 traffic is DNS-hijacked by magic v2ray, which previously meant:
hijack off -> device falls back to its secondary DNS; hijack on -> the PC's own DNS
(and dnslog's upstream UDP queries) loop back into dnslog, so the PC lost internet.
dnslog.py now resolves every non-hijacked name over DoH (https://8.8.8.8/resolve,
https://1.1.1.1/dns-query, JSON API, 5-300s TTL cache) and only falls back to plain
UDP:53 upstreams. Hijack stays ON permanently now: device DNS answers are hijacked
exactly as before, everything else gets real answers over 443, and the PC (whose
system resolver traffic v2ray bounces into dnslog) has internet again. Verified:
dig example.com -> real IPs; dig www.live.bbctvapps.co.uk -> <pc-ip>.

## Gated-package freeze: empirical results from four boot/launch tests (2026-12-24 12:00-12:30)

Test matrix (all via rootcmd after the fixed root chain; device <device-ip>):
- 12:01 boot, desc6 staged (record sha cde9dc42 + sz 1146880 = the gated zip):
  REVERTED to stock during boot. A matching desc_cache record does NOT stop the
  boot sync when the catalog is reachable. This also reinterprets W5's "3 boots
  kept the zip": those boots most likely had the catalog UNREACHABLE (DNS down),
  and a failing sync leaves the zip+cache alone - the record match was never the
  mechanism.
- fw.plugins.syncall.always-fail=1 via `ConfigService -so`: GONE after reboot
  (-lo empty of it). But while set in-session it works: launch at 12:12 with the
  override set -> catalog was reachable, yet the zip stayed gated AND desc_cache
  was not rewritten for 5+ min. So the RE-predicted early-exit at 0x4129710e does
  block the whole sync. It just needs to survive reboot.
- root:root 444 perms on /nvram/plugins/581836.zip (chown+chmod persisted):
  12:26 boot still REVERTED the zip. The boot-sync writer runs as uid 0, and
  unix perms/ownership do not stop it. Perms path dead.
- /nvram is yaffs2 (/dev/mtdblock3), NOT ext2: chattr +i fails with "Inappropriate
  ioctl for device" - no immutable bit available on /nvram. The ext2 images are
  only the per-plugin persist: loop mounts.
- /nvram/system.conf.persist.db edits via /bin/linkdbedit DO persist in the file
  across reboot (fw.plugins.syncall.always-fail=1 and
  Plugins/PersistentPluginIds=738563,770895,581836 both still present post-boot),
  but the runtime does NOT adopt them as overrides (ConfigService -lo shows
  nothing after boot). Suspected gate: Cfg/MigrationChecksum (lQInQ/dMfsVlaMfKhm7Hcg==,
  16 bytes = likely MD5) verified at boot; on mismatch the keys are ignored.
  RE of libConfiguration.so is underway to crack the checksum and the adoption path.
- launch-time sync note: relaunching an ALREADY-FOREGROUND app does not trigger a
  fresh sync; use Home -> launch for a real launch sync.
- desc7.gz built (md5 1bfd988a): desc6 with the record cv changed to the live
  catalog's channelVersionID 24d11788-6f1e-4602-84a0-60635d7aad60 (the stock
  zip's cv per its unloaded.txt). Kept for the next attempt; sha/sz still
  cde9dc42/1146880.
- Careless rootcmd `echo x >> file` test appended junk to zip+desc+unloaded and
  corrupted them; repaired from pristine copies (gated5 zip cde9dc42, desc
  acb2945c/desc7, unloaded.txt checksum 0d481419, 726 bytes). Lesson: NEVER
  append-test on the real files; test writes on a scratch copy.

## Setup-screen drop: cause narrowed to the persistent syncall override (2026-12-24 ~13:10-15:10)

What happened at ~13:10: after `gc1.sh` (merged override row `syncall.always-fail=1`
+ swup flags into /nvram/system.conf.db via linkdbedit -s, then -z gc leaving one row)
plus staging gated5/desc7/poc_local, the `?reboot` boot came up on the "Let's get
started" first-run screen, completely OFF the network (no ping/ECP/DNS on the hotspot;
only the Wi-Fi Direct group <p2p-group>, ch36, BSSID <p2p-mac>, was
up, advertising WPS-PBC).

Recovery without a physical remote (the stick has none: Wi-Fi Direct only, no IR, no
USB port, batteries dead) - full recipe that WORKS on 3801UK / Roku OS 16.0.4:

### Wi-Fi Direct remote emulation (PC as RC-AL2), verified end to end
1. WPS PBC pairing: standalone wpa_supplicant (NetworkManager stopped) with
   `wps_vendor_ext_m1=c83a6b01<chip4LE>` (chip = bytes 25-32 of /etc/machine-id),
   `config_methods=physical_push_button`, `wps_cred_processing=1`, plus the
   assoc-request vendor IE `vendor_elem_add 13 dd05c83a6b0000` (without it the stick
   deauths generic clients), then `WPS_PBC <bssid>`. Stick shows its pairing screen,
   EAP-WSC completes, `WPS-CRED-RECEIVED` fires with a 250-hex-char blob.
   Script: .amp/in/roku-remote3.sh (capture). Credential blob is saved to
   /run/roku-cred.txt.
2. The blob is one top-level WPS attribute 0x100E (Credential) wrapping nested TLVs:
   0x1045 SSID, 0x1003 auth, 0x100F encr, 0x1027 = network key as 64 ASCII hex chars
   (a raw 256-bit PMK), 0x1020 MAC. Parser fixed in roku-remote3.sh and
   .amp/in/roku-finish.sh (unwrap 0x100E, read typed attrs).
3. Reconnect: restart supplicant with network{ssid=DIRECT-roku-*, bssid, psk=<64hex>,
   proto=RSN, key_mgmt=WPA-PSK, pairwise=CCMP}, vendor IE again, reassociate ->
   COMPLETED. PMK stays valid across stick reboots as long as the group persists;
   no re-pairing needed.
4. DHCP: the stick's DHCP server offers only with our raw-socket client
   (.amp/in/dhcp.py, rewritten on AF_PACKET - it must build Ethernet/IP/UDP itself
   because the client has no IP yet and Python 3.14 rejects bytearray.append(bytes);
   echo opt54 only if the OFFER carried one). Lease lands in <stick-subnet>/27, stick
   = <stick-ip> (= its P2P device address, same on every Roku per Roam).
   busybox udhcpc (pacman -S busybox) is wired as fallback in roku-finish.sh.
5. IMPORTANT: do NOT stop NetworkManager for the session - it gets D-Bus-reactivated
   and steals wlan0 back. Use `nmcli dev set wlan0 managed no` instead; NM keeps
   serving ethernet/USB-tether so the PC keeps internet while wlan0 is on the stick.
   restore-net.sh flips it back.
6. Input: the repo's TCP 8080 debug console does NOT exist on 3801UK/16.0.4 (full
   TCP scan on the private link: only 8060/8061 open; ECP is "limited" 403 during
   guided setup). The real remote path is UDP 7700, reverse-engineered by
   msdrigg/roam (Roam/Voice/WifiRemoteProtocol.swift + WifiRemoteLink.swift +
   tools/wireshark/roku_wifi_remote.lua):
   - 18-byte BE header: u16 len, 6B remote MAC (TV sends zeros), u16 type,
     u32 seq (echoed in TV ack), u8 (1 from TV, 0 from remote), u8 cipher=0.
   - types: 1 version, 3 signal, 4 key, 6 battery, 12 time, 0x1000 ack,
     0x1001 requestReport (payload = wanted type), 0x1006 microphone.
   - remote sends signal (i32 BE dB) -> TV acks; TV sends requestReport -> remote
     answers version (0x68 bytes: firmware "rtn.4052"@0, serial "ROAM"+MACHEX@0x20,
     MAC@0x38, feature u32 BE @0x48 = 4), battery ([0,2,0,0]+u16 mV), time (u64 ms).
   - key payload [flags,code,0,0]; flags bit 0x80 = repeat; code 0 = release.
     Codes: play 0x04, rew 0x06, down 0x07, back 0x08, left 0x0f, right 0x15,
     select 0x16, up 0x18, info 0x20, home 0x21, replay 0x23, fwd 0x25, search 0x40.
   - .amp/in/roku-remote-server.py serves a d-pad web UI on http://localhost:8899
     (hold-to-repeat, PC keyboard: arrows/Enter/Backspace/Esc/I). This drove the
     whole first-run setup by hand.
7. After setup completes, the stick rejoins the hotspot; ECP leaves limited mode.

### Post-setup forensics (2026-12-24 15:08, rootcmd dump)
- The failed boot did NOT trip the bootloop counter: /nvram/bootloop_recovery.cfg
  has BootLoopCount=0, RescueUI_BootLoopThreshold=14, RescueUI_RecoveryEnabled=true.
  So the setup drop was not a bootloop-count rescue.
- Setup re-downloaded the whole plugin set (all zips stamped 14:35-14:56) and
  rewrote system.conf.db (md5 0a7fae42): our merged override row is gone; -lo now
  shows only {"fw.swup.update.on.boot":"false","fw.swup.update.on.boot.force":"false"}.
- BUT /nvram/CSOverride.json (md5 content {"fw.plugins.syncall.always-fail":"1"},
  mtime 12:54) SURVIVED setup. W10 established overrides are adopted at boot from the
  db row AND/OR CSOverride.json. Working theory: at the bad boot the loader adopted
  syncall.always-fail=1, the boot-time plugin sync failed, and something in the boot
  path treated the failed sync as fatal -> guided setup. The db row may or may not
  have been the trigger; CSOverride.json is the surviving landmine.
- persist images were reset by setup: 0883cae7 (BBC Sounds) no longer contains
  poc_local (re-armed below). 4688be44 = Spotify, 95e8db0f = a third plugin.

### Experiment A (staged 15:09-15:12, rebooted 15:12): isolate the setup-drop cause
Staged WITHOUT touching system.conf.db and with the CSOverride landmine removed:
- /nvram/plugins/581836.zip = gated5 (md5 545055fe, chown app:app, chmod 600),
- /nvram/desc_cache.json.gz = desc7 (md5 1bfd988a), backup of stock desc at
  /nvram/tmp/desc_cache.pre-expA.gz, stock zip at /nvram/tmp/581836.stock.zip (8f19129b),
- CSOverride.json removed (backup /nvram/tmp/CSOverride.json.removed),
- persist:/poc_local armed via pocarm CGI (readback=[1]) while the Sounds session
  was mounted (persist tree /tmp/plugin/BCAAAAhwK3ZD/persist:, owner BBC Sounds).
Outcomes: normal boot + gated page = CSOverride/syncall was the setup trigger and the
gated package survives boots on its own; setup screen again = the gated staging
itself is the trigger; normal boot + stock UI = boot sync reverted the zip and we
still need a working freeze (then test the db row WITHOUT syncall, no gc).

## Dev installer / mongoose investigation + remaining boot-hook leads (2026-12-24 evening)

### Developer/Installer flag set; mongoose does NOT auto-start on this firmware

- `linkdbedit /nvram/system.conf.db -s Developer/Installer true` was set and
  read back as true (persistent plain-db row, adopted at boot per the W10 RE).
  S80servers would start thttpd on :80 for it - but **/bin/thttpd does not
  exist anywhere in the rootfs**, so the S80servers branch is dead code here.
- The live equivalent is mongoose: bin/Application controls a mongoose web
  server via APIBroker (`START_MONGOOSE`/`STOP_MONGOOSE` pylon ops, strings
  "starting mongoose via api broker", mounts `/nvram/mongoose` -> `/www/mongoose`
  for the .htpasswd, serves `/www` with CGIs matching
  `/cgi-bin/plugin_{install,inspect,package,voice,swup}$`).
- Application has the official debug command `enable_dev_installer <password>`
  and logs "dev installer: %i, rva_enabled: %i" at startup, plus
  "Development Application installer is not enabled." - the boot-time mongoose
  start is gated by more than the Developer/Installer row (likely a
  platform/brand cap compiled in).
- EMPIRICAL: with Developer/Installer=true in the db, a clean reboot
  (uptime verified 126 s, normal boot, no setup screen) did NOT open port 80
  and did NOT start mongoose. The flag alone does not enable the dev
  installer on this firmware (user's call: boot autostart for it is likely
  compiled out; path PARKED).
- Manual verification that the surface itself works when mongoose IS running:
  `/www/bin/mongoose -r /www -p 80 -C '<cgi pattern>' -g /www/mongoose/.htpasswd
  -R Roku` listens on :80; digest auth user `rokudev`, password `rokudev`
  (both realms "Roku" and "rokudev" exist in the 2018-era .htpasswd).
  GET /cgi-bin/plugin_install with auth served the raw ELF instead of
  executing it (my -C pattern was not honored); the APIBroker-started instance
  presumably passes the correct args. Do not trust manual-flag invocations.
- `/nvram/incoming/` already contains a REGISTERED dev key from earlier
  sessions: `devkey` (PEM RSA, mode 600 app:app), `devid`, plus
  `dev.zip.info`, `dev.zip.metadata.json`, `devlib.zip`. With root we can
  replace devkey/devid with our own keypair (mode must be 644 for the uid-33
  CGI to read it). plugin_install packages uploads with this key and
  sideloads a dev channel ("Install with squashfs", DCL cap, dev_autolaunch,
  remotedebug options; "Packager (no dev key)" vs Packager link in the UI).
- IsDevPluginAllowed (NOTES earlier): allowed when
  Roku::Brand::removeDevChannel()==0 OR AppToken::allow("channel_development")
  OR !Roku::GlobalData::v1::is_secure(). A dev-sideloaded package should be
  exempt from the catalog-sync pruning that kept killing the gated 581836
  swap. If the dev path is ever revived (e.g. via ECP dev endpoints, which
  ignore ECP-1 auth on DevInstaller devices), sideloading through it is the
  catalog-proof way to plant a package.

### Remaining boot-hook leads audited (all weak)

- S20nvram_load_credentials: at boot, if plain-db FirstNetworkSetup is empty
  or "true", imports `/nvram/backdoor_manifest.persist` rows into
  system.conf.db via `linkdbedit -i`. Pure config import (no exec). Arming it
  risks re-triggering guided setup. PARKED unless a high-value import is found.
- S21CPCompiler: runs on this platform (amarillo1080_mvpd is NOT in the
  austin/briscoe/ftworth/liberty/littlefield exclusion list). It reads
  `/tmp/custom_pkg/custom_info.flex` (+.md5) - tmpfs, wiped each boot, needs
  root to populate - so it is a root-to-root hook, not a persistence hook.
  Application strings ("Auto update disabled by custom_pkg", "Updated
  persistent plugin Ids to match custom_pkg") are for operator builds;
  `/custom` on this stick is the factory PQ/AQ authenticated cramfs
  (NOTES dev=1 section) and not writable.
- S35memcache: memcachefs persists `/var/cache/backing` to
  `/sdcard0/cachefs` + `/nvram/cachefs` on file events. Only relevant if the
  webview HTTP cache lives there - the cache-persistence theory is already
  debunked at the HTTP layer (pages are re-fetched every launch).

### Device DNS has no persistent input (verified live 2026-12-24 ~17:40)

`/tmp/dns/upstream` ("; generated by NetworkConnection\nnameserver <dhcp-dns>")
is written at runtime from the DHCP-provided resolver by the NetworkConnection
process; the stick runs dnsmasq chrooted at /var/run/dnsmasq with /etc/hosts,
resolv.conf and conf-dir ALL rokubind-mounted ro from the authenticated rootfs
(auth_root squashfs). /nvram contains no netcfg/dns file. So there is no
writable on-device input to the resolver chain: making the webview resolve the
BBC hijack domain to anything without the PC DNS server requires code exec
first (circular). The PC hotspot's DHCP still supplies the resolver address;
dnslog.py remains the only workable interception point.

## RPak PakV 3.0 package format: FULLY CRACKED (2026-12-24 evening)

Disassembly of the RPak trailer/Merkle validator (libSecurity 0x432ede48,
load base 0x43290000, disassembly in /tmp/rpakfn.txt) plus byte analysis of
the two device-rewritten packages in /tmp/inspect (581836.zip 1146880 B,
cur11703.zip 1142784 B) gives the complete on-disk format:

    file = [PakV hdr page 0x1000][payload datasz-0x1000][tree pages][trailer page 0x1000]
    PakV hdr page: "Roku Channel PakV 3.0" + zeros, version byte 1 at +0x20
    trailer page:  MerkleHeader(0x110) + MAC(0x20) + zeros to page end
    MerkleHeader:
      +0x00 magic 0xd3cfa6b3
      +0x04 u32 1, +0x08 u32 1
      +0x0c u32 0x110 (header size)
      +0x10 u32 0x1000 (page size), +0x14 u32 0x1000
      +0x18 u32 datasz = byte offset where the Merkle tree starts
      +0x1c u32 2 (levels)
      +0x20 "md5\0" (tree hash algo)
      +0x50 16-byte root = md5(top tree page)
    tree: L0 pages = md5(file page i) for every page i < tree_start
          (includes the PakV header page as leaf 0), 16 B per leaf,
          padded with 0xee to page boundaries;
          L1 page = md5(each L0 page), padded 0xee
          (one L0 page holds 256 leaves; 2 L0 + 1 L1 pages for ~1.1 MB pkgs)
    MAC   = SHA256(K || SHA256(K || header[0:0x110])) at header+0x110
    K     = the RPak shm HMAC key <redacted-hmac-key>
            (same key as unloaded.txt calcMAC; boot-stable, shm id 32769)

The validator: fread PakV hdr (magic, version==1) at file start -> seek to
tree_start -> read leaves/levels -> isMerkleHeaderValid (structure only) ->
calcMAC(header,0x110) vs stored 32 B -> memcmp. If MAC MATCHES it branches
straight to the mount path and NEVER touches the RSA fallback; only on
mismatch does it load /etc/keys/uplug.pem (PEM_read_PUBKEY +
EVP_DigestVerifyInit/Update/Final with EVP_sha256) - tags key.fail.* /
key.valid.sig. So a package needs EITHER the device HMAC MAC (we have the
key) OR a valid signature; we forge the MAC.

Verification (all done):
- Offline: computed MAC == stored MAC for stock 581836 device zip (exact
  match); round-trip rebuild reproduces both device zips BYTE-IDENTICALLY
  (selftest in .amp/in/build_pak.py).
- On device: forged package 581836-gated7.zip (= gated5 payload + correctly
  rebuilt tree + forged MAC; md5 b85c8793cbab73c36b1f03b38132297c) copied to
  /nvram/tmp, losetup /dev/loop20, `authmount -v -f rpakv3` -> SUCCESS
  (rpak.mount.success, dm auth+payload devices created, tree mounted) and
  the mount shows html/poc.html + html/sd.html - i.e. our modified payload
  mounts through the authenticated chain. First ever mount of a modified
  package on this device.
- Correction of an earlier wrong belief: build_pkg2.py's tree model was
  actually correct (L0 leaves -> L1 = md5 of each L0 page -> root in
  header); the ONLY thing every gated build was missing was recomputing the
  header MAC. gated7 = gated5 + 32 MAC bytes changed, nothing else.

Tool: .amp/in/build_pak.py  (build_pak.py selftest <zips>; build_file src
payload out). For same-size content edits: build(src) with payload=None
rebuilds tree+MAC from src's pages; pass payload bytes to replace pages
1..n-1 (page 0 = PakV header is always preserved).

Conclusion for the "make partitions writable" question: we do not need to
write any partition. Any PakV 3.0 package can be forged offline with the
known shm key, and forged packages mount at boot time via ZipMountServer
(which is ungated). mtd partitions stay untouched.

### rootcmd CGI quirks (learned the hard way, 2026-12-24 ~17:45)

- `?cmd` with ${IFS} works ONLY when the URL is SINGLE-quoted so the PC
  shell does not expand it; the device-side sh expands ${IFS}. In double
  quotes the PC shell turns ${IFS} into a space and curl splits/mangles the
  URL (empty replies, exit 3).
- Args containing ':' or multi-space+'*' sequences get mangled by the CGI
  (e.g. `echo a.b c` ran as `echo.b`; wget with an http:// URL broke). For
  anything nontrivial use the POST-script pattern:
    curl -s -X POST --data-binary @script.sh "$RC?cat>/nvram/tmp/s.sh"
    curl -s "$RC?sh</nvram/tmp/s.sh"
- File transfer PC->device: python listener on PC 4444 that SENDs the file;
  device script `nc -w 120 <pc-ip> 4444 > /nvram/tmp/f` (busybox nc,
  no wget curl on device; wget exists but arg-mangling breaks URLs with
  ':'). Device->PC: device `nc -w 30 IP 4445 < file`, PC receives.

### Persistence experiment staged (awaiting reboot, 2026-12-24 ~18:00)

New hypothesis for why the boot/launch sync kept reverting our package: the
installed zip FAILED package validation (stale Merkle MAC), so the sync
treated it as corrupt and re-downloaded stock - not because the package was
"foreign". gated7 is the first package that passes full validation.

Staged on device now:
- /nvram/plugins/581836.zip = gated7 (md5 b85c8793cbab73c36b1f03b38132297c,
  sha256 7dc42766ac1dee03aeacf0b053cd990e28c38c36c8b5d83b18d31e6d31ce152e)
- /nvram/desc_cache.json.gz = desc9 (md5 cab41ec28c2477e3c37829eb385105c3)
  = desc-orig with the 581836 record's sha256 -> gated7's and sz ->
  1146880 (v left at stock 1.0.105000009 to match the package TLV; note
  desc_cache.json.gz did NOT exist on device before staging - the last sync
  had deleted it; .orig backup is at /nvram/desc_cache.json.gz.orig)
- poc_local=1 still armed in /nvram/plugin_persist/0883cae7... (verified)
Reboot test to observe: (1) does the zip survive the boot sync, (2) does
desc_cache survive, (3) does launching BBC Sounds run our content (beacon /
poc page) without the DNS hijack. Restore points: stock zip + desc at
/nvram/tmp/581836.stock.zip (older) and desc-orig.gz; fresh stock zip also
re-downloadable via the normal sync.

## Dynamic IP: the whole chain now self-configures (2026-12-24 ~18:40)

Motive: every hotspot renumber broke five hand-edited IP constants. Now the PC
IP is resolved at runtime, in one shared way, and the package is rebuilt with
one command.

Resolution order (webview/tools/devnet.py, used by server.py,
tools/root_patch.py and tools/build_pkg.py):

1. `config.jsonc` `pcIp` if set (explicit override; it is now "" = auto).
2. Source IP toward the device: `device.ip` from config, `$DEVICE_IP`, or SSDP
   discovery (`ST: roku:ecp`, works: found <device-ip>). UDP-connect trick
   gives the exact local source IP - always the right interface.
3. Default-route source IP (old behavior, last resort).

What was made dynamic:

- `webview/server.py`: `/__config` fills `pcIp` with the resolved IP, so
  console.js's `patchRootSource` always patches root.js's SOCK2 word and the
  movw/movt shellcode immediates correctly. server.py also learns the device
  IP from a new `X-Real-IP` header that site.py adds on its vite relay
  (device IP seen on every /__cmd poll), used when config gives nothing.
- `webview/tools/root_patch.py`: at startup it patches the mali_tbl_5566.elf
  root-callback IP IN MEMORY (offsets 0x1308 movw / 0x130c movt, encoding
  `base | (imm16>>12)<<16 | imm16&0xfff`, LE u32) before uploading, and
  refuses to patch if the bytes there don't look like movw/movt. It rewrites
  `POC_PC=${POC_PC:-...}` defaults in any uploaded script, writes the PC IP
  to `/nvram/tmp/pc_ip` right after root, and passes the resolved IP to
  console-watch. The ELF on disk is never modified.
- `appstore/patchonly.sh` (+ sqbuild copy): on-device fallback chain
  `POC_PC env -> /nvram/tmp/pc_ip -> resolv.conf nameserver (the PC while the
  hijack is up) -> old literal`.
- `setup.sh`: `detect_pc_ip` now takes an optional target and start resolves
  PC IP as `config pcIp -> route-to-device -> default route`.
- `webview/tools/build_pkg.py` (NEW): one command that rebuilds + forges the
  gated package for the CURRENT network: renders html/poc.html from
  `webview/public/sqbuild/poc.tpl.html` (markers `__IP_WORD__`,
  `__MOVW_LO__`, `__MOVT_HI__`, `__PORT_WORD__`, `__MOVT_PORT__`), extracts
  the stock payload squashfs from `sqbuild/581836-stock.zip` (repo copy of
  the stock zip), overlays our pages, `mksquashfs -comp zstd -b 131072
  -no-xattrs -all-root`, patches dev_hash in the TLV, rebuilds the Merkle
  tree + header MAC via .amp/in/build_pak.py, writes
  `sqbuild/581836-gated.zip`, and patches the desc_cache record (sha256/sz of
  the forged zip) from `sqbuild/desc-orig.gz` into `sqbuild/desc-patched.gz`.
  Verified offline: roundtrip identity, MAC recompute, page identical to
  gated7's when built with the old IP. NOT yet device-verified: whether the
  kernel accepts a PC-built zstd squashfs (gated2 was built by the device's
  own mksquashfs).

## Phone hotspot now blocks port 4466 (2026-12-24 ~18:30)

After the phone rebooted, the drop shell stopped reaching PC:4466 - root chain
logged "> root shell" but root_patch never saw a connection, while site.py
kept receiving the page's HTTPS polls. Port scan FROM THE DEVICE webview
(Image() beacons): 8443/3000/5000/9000/2325/5555/4467/24466 all reach the PC,
4466 does not (5566 untested - root_patch holds it). v2ray on the phone
intercepts 4466. Fix: `config.jsonc` `listeners.drop.port` moved to 4467.
console.js's patcher already rewrites the port immediate in root.js, and
build_pkg.py now renders the port into the package page. If the ROOT port
(5566, baked in mali_tbl) is ever blocked too, root_patch must patch the port
movt as well - not implemented yet.

## Boot-sync result: gated7 survived a whole boot (2026-12-24 ~18:10)

Post-reboot state check: `/nvram/plugins/581836.zip` md5 b85c8793... =
gated7, untouched (mtime = staging time), with `poc_local` still armed and
desc_cache.json.gz DELETED by the sync (again), yet the zip was left alone.
With no desc cache to contradict it, the boot sync kept the installed zip.
BBC Sounds launched and stayed up (no more splash-then-close). So: desc cache
absent or matching = zip survives; desc mismatch = re-download/delete.

## rootcmd CGI quirks (stable)

- The query string is passed to `sh -c` WITHOUT URL-decoding: `?id`, `?mount`,
  `?cat</path` work; spaces in the query make thttpd drop the connection
  (`${IFS}` expands locally in curl but the URL then contains a raw space -
  also dropped). Multi-word work goes through the POST-script pattern:
  `curl -X POST --data-binary @script.sh "$RC?cat>/tmp/s.sh"` then
  `"$RC?sh</tmp/s.sh"`.
- DANGER: kill loops that match `/proc/*/root/<global path>` from the
  main-namespace root shell match EVERY process whose root sees /tmp (i.e.
  nearly all) - that killed half the system once (device survived; init
  ignores SIGKILL). Never kill by global-path matching; kill by exact exe
  or explicit pid.

## Wrapper was never installed: the "persistence sign" was fake (2026-12-24 19:00)

- `webview/tools/build_pkg.py` overlaid ONLY html/poc.html + sd.html onto the
  stock payload. It never installed the gated wrapper, so every "dynamic"
  rebuild shipped a STOCK source/main.brs. The wrapper always took the network
  branch: with hijack ON the webview fetched /tap/sounds (console page), with
  hijack OFF it fetched the real BBC UI over the internet. The earlier
  "post-reboot BBC Sounds stays active with zero PC traffic" observation was
  the OFFICIAL UI loading, not our page. Persistent-local-branch never actually
  executed before today.
- FIX: build_pkg.py now copies `sqbuild/main-hooked.brs` over
  `source/main.brs` in the extracted tree (fails loudly if source/ is
  missing). Verified in the built zip: payload main.brs == main-hooked.brs
  (4528 bytes, checks ReadAsciiFile("persist:/poc_local") = "1").
- New build (IP <pc-ip>, drop 4467): sqbuild/581836-gated.zip
  md5 24119a7d7258c867c6478b4fb5d095ed, sha256 3872e7bb..., desc-patched.gz
  md5 8b8ab87c8a2e7b4738f0ac8cd1ebcd2e (record sha256/sz patched to match).

## Launch test with the hooked wrapper: LOCAL BRANCH WORKS (2026-12-24 19:02)

- Staged via rootcmd CGI binary upload: `curl -X POST --data-binary @chunk
  "$RC?cat>/nvram/tmp/gated.zip"` in 256 KB chunks (5 chunks, md5 verified
  byte-perfect; 34 KB desc in one POST). The device's own /bin/busybox wget
  refuses with "wget not authorized" (auth-locked); the sandbox's uploaded
  busybox wget is fine. /nvram/tmp had been wiped again (recreated).
- After Home + launch 581836: NO /tap/sounds fetch, no console.js/app.js/
  harness.js fetches (site.log silent) - the webview loaded the LOCAL
  poc.html from the package mount and the page auto-ran the chain: drop shell
  on PC :4467 -> ROOT shell on :5566, attempt 1. The wrapper's local branch
  now executes for real.

## Namespace facts learned from the session probes

- The :2325 external terminal (netshd namespace) has NO /nvram AT ALL - the
  earlier "zip/desc/pc_ip missing" reading was namespace masking, not the
  sync deleting them. Check /nvram state only from rootcmd (main namespace)
  or via the mknod device-node mount from a sandbox root shell.
- The BBC Sounds session's sandbox root shell also has NO /nvram (cp into
  /nvram/plugins fails "No such file or directory"), but /persist: IS there
  and poc_local reads back exactly "1" (od -c: `1`). The iPlayer (11703)
  console session DID allow patchonly.sh (patch6 unlock -> /proc/1/root).
- rootcmd (:18080) dies repeatedly across exploit sessions; patchonly.sh
  sometimes hangs in patch6's TEST2 retry loop when run from a Sounds session
  but completed from the iPlayer session. Staging must go through rootcmd
  while it is up (chunked binary POST), not through the sandbox shell.
- Boot state after the ~18:12 reboot: /nvram/plugins/581836.zip had md5
  5ae1800c (matches NO local build - origin unknown, 1146880 bytes), desc_cache
  deleted, pc_ip deleted, poc_local still armed. Boot sync definitely rewrites
  things when desc does not match the installed zip.
- Post-boot verification without any shell: /nvram/incoming is bind-mounted at
  /www/incoming and served by the device on :80, so a mirror copy
  (`cp /nvram/plugins/581836.zip /nvram/incoming/581836-mirror.zip`) can be
  fetched from the PC (`curl http://<device>/www/incoming/581836-mirror.zip`)
  to prove boot survival. (Mirror copy not yet placed - rootcmd died first.)
- Post-boot probe script: .amp/in/postboot-probe.sh (mknod b 31 3 -> yaffs2
  mount -> md5 zip/desc/pc_ip) run by root_patch as the drop-shell script.

## HIJACK-FREE PERSISTENCE PROVEN (2026-12-24 19:15)

- dnslog killed (hijack OFF), device rebooted. root_patch running with
  .amp/in/postboot-probe3.sh (unlock + patch6 + /proc/1/root read).
- Launching 581836 with NO hijack: the package's own main.brs wrapper saw
  persist:/poc_local = "1", served the LOCAL poc.html, the page auto-ran the
  chain -> drop shell on PC :4467 -> ROOT shell on :5566. site.log stayed
  silent (no /tap/sounds, no console fetches). No DNS, no second device.
- Post-boot /nvram (read via /proc/1/root after patch6, APP pid found by
  walking parents from $$):
  - /nvram/plugins/581836.zip md5 24119a7d = OUR HOOKED BUILD, SURVIVED BOOT.
  - /nvram/desc_cache.json.gz deleted by the boot sync again (zip survives
    anyway - the catalog is unreachable without DNS, so the sync cannot act).
  - /nvram/tmp/pc_ip deleted (harmless; root_patch rewrites it each session).
  - persist:/poc_local = "1" still armed.
- The app closing after the splash is the known root-stage collateral (the
  exploit kills the webview); each launch of the channel yields a root shell.
- CAVEAT: persistence was verified while the device has NO working DNS (it
  points at the PC). If the device later gets normal DNS again, a boot sync
  with a reachable catalog could re-download stock and revert the zip -
  re-stage (build_pkg.py + rootcmd chunk upload) if that happens.
- Probe-script notes: unlock blocks reading stdin - always run as
  `unlock </dev/null >out 2>&1 &`. The Sounds-session sandbox denies mknod/
  mount even after unlock (Permission denied), and /proc/1/root/nvram only
  exists AFTER patch6 runs (it patches the Application task, not this shell).

## Session 2026-12-24 ~19:30-20:20: stock-app-as-dev-app install path findings

- Root + store daemon (18080) + rootcmd verified up again after the hotspot
  IP change cycle. Store token: <store-token>.
- Freed /nvram (deleted old store library zips, testx/bb, tools/busybox, extra
  poc backup tars; kept 581836.tar + 11703.zip.orig) -> ~25 MB free.
- Extracted the STOCK BBC Sounds payload: webview/public/sqbuild/581836-stock.zip
  is a PakV3 image; payload bytes [0x1000:datasz] unsquashfs to
  certs/html/images/lib/manifest/qt/qt.conf/source; zipped the tree contents as
  a plain PK zip -> /tmp/bbc-sounds-stock.zip (1,187,517 bytes) and uploaded it
  to the store library as /nvram/appstore/library/bbc-sounds-stock.zip
  (api/upload verified). The repeatable extraction uses .amp/in/build_pak.py
  parse() on the stock zip.
- Install path is the missing piece: store api install_lib POSTs to the device
  dev-installer CGI on port 80, which is NOT listening (connection refused).
  Everything below is the reverse engineering of how to get an install through.
- plugin_install IS a real CGI: /bin/plugin_install == /www/cgi-bin/plugin_install
  (hardlinks). It parses the RAW stdin stream itself (getchar loop until two CRs
  or 100 chars; field extraction in sub_18268: mysubmit, archive,
  dev_autolaunch, installed_applications). Both a standard multipart body and a
  raw HTTP request returned the landing page with messages:null - protocol not
  reproduced by black-box testing. Header cap is 100 chars.
- Identity facts: /tmp is 775 app:app; www-data (uid 33) aborts with
  std::system_error Permission denied; running as root or uid 501 (app) works.
  Built static ARM setuid helpers .amp/in/su33.c -> su33 (setgid 46/setuid 23)
  and .amp/in/su501.c -> su501 (setgid 46/setuid 501): raw syscalls that read
  argc/argv/envp FROM THE STACK (r0-r2 are NOT set at entry on this kernel),
  then execve argv[1]. Compile:
  clang --target=arm-linux-gnueabi -march=armv7-a -nostdlib -static \
    -fuse-ld=lld -O1 su501.c -o su501
  Both uploaded to /tmp/own/ and verified: `su501 /bin/busybox id` prints the
  right uid. Use these instead of guessing CGI identity.
- Manual mongoose recipe (proven, needs a WRITABLE docroot):
  1) kill any prior mongoose BY PID first (pkill silently fails in rootcmd
     context and old instances hold :80, invalidating every test after),
  2) bind-mount /nvram/incoming over /tmp/devwww/incoming,
  3) copy /www/cgi-bin/* into /tmp/devwww/cgi-bin and
     cp -f /www/cgi-bin/plugin_install /tmp/devwww/plugin_install and also as
     /tmp/devwww/cgi-bin/plugin_install.cgi,
  4) /www/bin/mongoose -r /tmp/devwww -p 80 -C "**" -g /www/mongoose/.htpasswd \
       -R rokudev -e /tmp/mgt.log
  With -R rokudev the store api digest works; GET /cgi-bin/plugin_install.cgi
  returns the full page (200, 4968 bytes). Large POST (1.2 MB) to it returns
  HTTP 577 - unresolved. NOTE /www/mongoose is an empty mountpoint: bind-mount
  /nvram/mongoose there first or .htpasswd checks fail (recheck: a later
  `cat /nvram/mongoose/.htpasswd` said missing - verify before relying on it).
- BIG UNTESTED LEAD: /bin/Application contains the strings
  "/www/incoming/dev.zip", "/www/incoming/dev.zip.md5", "md5sumCheck",
  "MD5 check failed (replace USB drive?)", "exec chmod 666 /www/cgi-bin/pkgs/*",
  "/www/cgi-bin/pkgs/" - i.e. Application ITSELF watches /www/incoming
  (bind-mounted /nvram/incoming) for dev.zip + dev.zip.md5 and installs it into
  the DEV slot, no web server involved. plugin_install writes
  ../incoming/dev.zip (dev slot) or ../incoming/devlib.zip (InstallLib; verified
  strings "../incoming/devlib.zip", "devlib_dcl_", ".info.md5"). Whether
  Application also watches devlib.zip is unverified (only one "devlib" string =
  IsDevLib symbol; no devlib.zip/InstallLib hits in Application).
- `/www/cgi-bin/pkgs/` is a tmpfs (default:default 777, currently empty);
  /nvram/incoming/dev.zip.metadata.json currently
  {"archiveFilename":"gizzy-store.zip","hash":"97c128d489c475148c4fe25a124c5c72"}
  (hash = md5 of the zip - matches gizzy-store.zip), dev.zip.info has
  remotedebug=0, remotedebug_connect_early=0, dev_autolaunch=1, inspect=0.
- `plethora tickle-plugin-installer` returns rc=0 but does NOT start mongoose -
  dead end for starting the dev web server. /tmp/ipc/servers/* has many service
  sockets; /tmp/pylon/Registry.sock is 777 (pylon is not the blocker).

## DEV-APP ROUTE CLOSED + second stock slot experiment (2026-12-24 ~20:20-23:00)

Final verdict: the stock BBC Sounds cannot be delivered through the dev
mechanism, for three independent reasons found by RE + experiment:

1. `devlib.zip` is a DCL **component library** (libUILib: "Side loaded library
   . may not be usable.", `devlib_dcl_` slots, "loaddevlibs"). It is consumed
   by channels that declare it, and can never appear in the app launcher.
   Every plugin_install "InstallLib" attempt was therefore structurally wrong.
2. The real dev channel path (`dev.zip`, plugin id `dev`) requires a developer
   auth token on this box: libUILib logs "Auth token required to install dev
   channels on this device" and gates signed dev packages through
   `sideloaded_signed_pkg_devids` / "inst.mnt.signed.dev.denied". No local
   bypass found.
3. Even if installed, NOTES "Webkit apps only start from a production slot"
   already proved dev/devlib webkit apps exit ~0.8 s after splash. Stock
   BBC Sounds is a webkit app (`dep: lib-webkit`), so a perfect dev install
   would still not run.

plugin_install details that close the loop (binary copy
/tmp/coredl/root/cgi-bin/plugin_install, vaddr = file+0x10000):
- main (0x17928) dispatches on basename(argv[0]); argv[0] must be exactly
  `plugin_install` (runpi2 launcher built for this). POST handler 0x1c734;
  Package dispatcher 0x22300, Utilities dispatcher 0x22fd0.
- "Please enter a password" toast = missing `passwd` field, not a wrong one.
  ServerBlock::decrypt_password (0x13fbb) area is the password consumer.
- InstallLib branch (0x1d3e8+) renames the upload into a free
  `../incoming/devlib_dcl_<n>` slot (n=1..5), writes `<name>.metadata.json`
  via 0x1b284 (keys "hash", "archiveFilename"), prints "Success.", then waits
  for an ack that never comes: "timeout. Results unknown." The ack path was
  not identified (EventfdSubscriptionManager is a candidate channel).
- Working manual-CGI recipe (real namespace, no chroot): cwd /www/cgi-bin,
  env REQUEST_METHOD/QUERY_STRING/SCRIPT_NAME/SERVER_PROTOCOL/
  REMOTE_USER=rokudev/REMOTE_ADDR, LD_PRELOAD=/tmp/nopoly.so (read_poly
  interposer; the ToolsCryptoConcur placeholder singleton assert(0)s
  otherwise), argv[0]="plugin_install" via runpi2.
- Application's official mongoose launcher (Application.bin ~0x231258, file
  md5 dd08f6e9): `chroot /www /bin/mongoose -r /cgi-bin -p 80
  -g /mongoose/.htpasswd -R rokudev -C "/cgi-bin/plugin_install$|..." -u
  www-data -z 300000 &`, gated behind "Dev installer enabled. You may have to
  reboot for this to take...". It only chmods incoming files - Application
  does NOT parse dev.zip itself in that function.
- ECP launch permission check (Application 0x4c216a, "mndk.app."): launching
  "dev"/"devlib" needs a client AppToken "dev"/"devlib" or the
  "magnum_launch_any_plugin" permission; same-DevID clients are allowed
  (launch.match.devid). A PC-side /launch/devlib 404 can be a permission
  failure, not a missing install.

Second-slot experiment (what actually works, and how far it got):

- The app grid is NOT the plugin directory: /nvram/plugins holds ~34 zips but
  /query/apps lists 19; the unlisted ones are libs/screensavers/services.
  Listing = plugin registry ∩ catalog data.
- Plugin registry discovered: `PluginOrder` row in /nvram/system.conf.db
  (linkdbedit) - 35 ids, exactly the union of installed channels incl. hidden
  ones. Companion rows: `Plugins/AddedFromConfig`, `UnloadPluginListAll`,
  `PendingUpdate`, `Plugins/PersistentPluginIds` (persist db).
- Config service flags live in the `config` dict of
  /nvram/ServiceConfig.json (survive reboots; sorted-compact JSON,
  configHash format-only checked):
  - `fw.channels.add-list` = "272343,681045" mirrors `Plugins/AddedFromConfig`
    ("Adding via config: %s (previously added: %s). Skipping adding: %s.").
    This path installs channels FROM THE ROKU CATALOG by id - useless for a
    fake id.
  - `fw.channels.force-keep-list` = "581836" - this is why the gated exploit
    slot has been surviving every boot regardless of desc_cache state.
  - `debug.plugin.install.download.fail.simulate` was removed again on
    2026-12-24 ~23:15 (it simulates install download failures and could poison
    catalog install tests); `fs.system.desc-cache-idle-sync=0` is still set.
- 999001 experiment: copied the untouched stock zip (md5 8f19129b,
  sha256 290d2f84..., byte-identical copy of the original device package) to
  /nvram/plugins/999001.zip + cloned 581836.unloaded/ to 999001.unloaded/
  (unloaded.txt carries the stock TLV checksum 0d481419 which is still valid
  for the unmodified copy). It SURVIVED two reboots - boot sync does not
  delete unknown plugin files on its own - but it was never listed in
  /query/apps.
- Injected /nvram/desc_cache.json.gz (desc-patched.gz + cloned 999001 record,
  app.sha256 = stock zip sha256, l.n = "BBC Sounds Stock") - the file was
  consumed/evicted at boot (gone afterwards; no trace of where records went).
  Channel did not appear either way.
- Final state (user called the restore off): 999001.zip + 999001.unloaded
  staged, `999001` appended to PluginOrder, force-keep-list now
  "581836,999001". Harmless leftovers; delete 999001* and revert the two rows
  if they ever bother anything. The exploit slot 581836 (gated, md5 24119a7d)
  is untouched and re-rooting through it keeps working.

xref mechanics learned this session (for future RE):
- libUILib.so is PIE, text va = file offset + 0x41000000 (phdr), .text
  0x41167470-0x41c22504. String literals referenced from .data.rel.ro tables
  carry R_ARM_RELATIVE-style relocs whose in-place addend is the va;
  r_offset in .rel.dyn is a VIRTUAL address (must convert -0x41000000 before
  reading the file). ~10k relocs point into .rodata.
- The dotted log-tag strings ("init.devplugin.unlink", "sync.plug", ...) are
  NOT pointer-referenced anywhere (no pools, no relocs, no movw/movt) - Roku
  compiles log tags into an indexed table, so log strings alone cannot be
  xref'd. Don't burn time on them again.
- Scanner that works: /tmp/appxref.py (ET_EXEC, base arg) +
  /tmp/appxref2-style sed for other bases; movw/movt immediate-pair scan for
  built addresses.

## CONFIG-DRIVEN CLEANUP (2026-12-24 late)

User request: everything behind config.jsonc + setup.sh, setup.sh behaving
normally, and a pass over all code for duplicate logic and stale hardcoded
values.

What was already in place from the start of the pass (previous window):
- webview/tools/devnet.py: single resolver for device IP (arg > config
  device.ip > SSDP) and PC IP (config pcIp > route-to-device > default
  route), plus a CLI: `devnet.py resolve|pc|device|cfg <key> [default]
  [--device IP]`. `_config_path()` points at the repo-root config.jsonc
  (POC_CONFIG env overrides).
- setup.sh: rewritten around it. resolve_network() calls devnet resolve
  (3 retries for the flaky SSDP answer), stop_pidfile()/dns_pattern()/
  start_dns() helpers shared by start()/dns_only(); KEEP_DNS keeps an
  already-running hijack alive across restarts (restarting dnslog is what
  made the device's cached answer go stale). Commands: start (default),
  stop, restart, status, dns, dns-stop; optional device IP argument.
- appstore/restore.sh resolves the device via devnet and reads
  device.launchApp from config for the ECP launch calls.

Finished in this window:
- appstore/selector.sh: dropped the hardcoded <device-ip>; DEVICE_IP now
  resolves via devnet (env > config > SSDP).
- webview/tools/devsh.py + termsh.py: dropped the hardcoded <device-ip>
  fallback; HOST = $ROKU_HOST else devnet resolve. Their port() regex
  parsers (duplicated config reading) were replaced with devnet.get();
  devnet itself now uses the shared webview/tools/jsonc.py parser instead
  of its own regex-based JSONC reader, so the config is parsed in exactly
  one place (jsonc.py) everywhere.
- appstore/patchonly.sh: removed the dead <pc-ip> POC_PC constant
  (both call sites). Fallbacks now: POC_PC env > /nvram/tmp/pc_ip (written
  by root_patch.py every run) > resolv.conf nameserver. webview/public/
  sqbuild/patchonly.sh still has the old copy with the constant - it is an
  unused build artifact, nothing references it.
- setup.sh usage example uses a generic IP now.
- appstore/restore.sh: stale ":4466" comment updated (drop port is 4467).

Checks run: bash -n over setup.sh + appstore/*.sh + appstore/store/*.sh,
py_compile-equivalent parse of devnet/devsh/termsh, selector.sh build,
`./setup.sh status` (dns/webview/site up; root listener DOWN - stale
pidfile, kill_matching frees it on next start), devsh/termsh HOST resolve
to <device-ip>, devnet cfg/resolve correct. Full `sudo ./setup.sh
<ip>` start test handed to the user (root needed for :53).

Remaining accepted duplication (on purpose): setup.sh's launch_app/ECP
helpers vs restore.sh's inline ECP loop (separate entry points, device
side vs PC side); the on-device store scripts (busybox, 127.0.0.1) keep
their own logic because they cannot read config.jsonc.

## STOCK RESTORE FOR TESTING + setup.sh dns-forward (2026-12-24 ~23:30)

User asked to return the Roku to its previous state so BBC Sounds is the
normal stock app again (test baseline). Done via rootcmd while the store
daemon was up (rootcmd dies across exploit sessions, so it was done before
any re-root test):

- /nvram/plugins/581836.zip: gated (24119a7d) -> STOCK (md5 8f19129b,
  uploaded in five 256 KB rootcmd chunks to 581836.stock-new, md5-verified,
  then mv'd into place).
- /nvram/desc_cache.json.gz: was ABSENT (boot sync had evicted it); copied
  the on-device stock backup desc_cache.json.gz.orig (md5 806d0cce =
  sqbuild/desc-orig.gz) into place, so the desc record matches the stock zip.
- poc_local: REMOVED from the BBC Sounds plugin persist
  (/tmp/plugin/BCAAAAlidxZX/persist:/poc_local, title-verified BBC Sounds),
  both session and /proc/1/root paths.
- NOT touched: 999001.zip + PluginOrder entry + force-keep-list leftovers
  (documented earlier as harmless), root_patch listener, store daemon.

New setup.sh command for this state: `sudo ./setup.sh dns-forward` - stops
the intercepting dnslog and starts it as a pure logging forwarder (no
--intercept), so the device resolves everything for real and behaves like
stock. `sudo ./setup.sh dns` / `start` switch back to the hijack
(start_dns gained a hijack|forward mode argument).

Expected test flow:
1. sudo ./setup.sh dns-forward
2. reboot the stick (remounts the stock zip; the running app still holds
   the old mount until then)
3. launch BBC Sounds -> official UI, no PC involvement
4. when the exploit is wanted again: sudo ./setup.sh (hijack + listeners +
   app launch), launch Sounds -> harness page -> drop shell -> root.
   With the stock zip back, the delivery path is the webview fetch of
   /tap/sounds again; the gated-package shortcut is gone until build_pkg
   stages a fresh forged package.

## Root.js stale drop sockaddr fixed - root.js is now self-configuring (2026-12-24 ~23:10)

Symptom: the first post-stock `sudo ./setup.sh` hung at "waiting for patch" -
harness NC RESULT was fine, but no drop shell ever reached :4467 (root log
empty). Page polled /__cmd normally, so delivery was fine.

Root cause: webview/exploit/root.js embeds the drop ELF as immediate words,
and its connect-back sockaddr was still the OLD hotspot IP: whi[40]
movw <movw-word> = <lo-octets> lo, wlo[41] movt <movt-word> = <hi-octets> hi
(= <pc-ip>), wlo[44] movt 0xe3470211 = port 4466. The console page
used to fix these at runtime (console.js patchRootSource), but restore.sh's
root.js trigger (`cat exploit/root.js | node tools/jsrun.mjs`) bypassed that
patcher, so the raw stale values went out. The SOCK2 fallback line had been
hand-patched to the current IP earlier but with the old port 4466.

Fix: root.js now resolves everything itself - a sync XHR to /__config gives
pcIp (server-autodetected) and listeners.drop.port, and it computes the
movw/movt words (armMov, same encoding as root_patch.py/build_pkg.py) and
the SOCK2 word pair at runtime. No IP or port is baked into the file
anymore; any runner (console page, restore.sh jsrun, future ones) gets
current values. console.js's patchRootSource + validIp/armMov helpers were
removed (dead once root.js self-configures). Encoder cross-check: JS and
Python produce identical words for <pc-ip>:4467
(<movw-word> / <movt-word> / e3470311 / 73110002 <ip-word>).

Verified end to end on the stock-restored device: relaunch 581836 over ECP,
jsrun harness (NC RESULT), jsrun root.js -> drop shell ESTAB on :4467, root
shell on :5566, patchonly.sh ran (store daemon restarted 23:04:31 = tick
551 after the 22:55 boot, slotwatch/appwatch up), external terminal on
:2325 answers with uid=0 via tools/devsh.py, session ended with the
config-driven Home keypress.

Also learned: root_patch.py's /nvram/tmp/pc_ip publish happens BEFORE
patch6 runs, when the root shell still sits in the sandbox where /nvram is
invisible, so it silently no-ops; patchonly.sh's POC_PC fallback chain
(resolv.conf nameserver) covers it. rootcmd cannot see the real /tmp/own
(namespace), but the :2325 terminal can - use devsh.py to inspect it.

## Store UI channel install fixed + message fixes (2026-12-24 ~23:45)

Why the store channel "installed" but never appeared: store/setup.sh posted to
api/install and threw the output away. The api actually returned
ok:true with `"output":" nc: can't connect to remote host (127.0.0.1):
Connection refused"` inside - nothing listens on device :80 (thttpd does not
exist on this firmware, no dev web server running), so plugin_install never
got the package and the dev slot stayed empty. The api call itself was fine
(loopback REMOTE_ADDR is trusted, no token needed).

Fix in appstore/store/setup.sh (runs every root cycle):
- skip when id="dev" is already in /query/apps (unchanged);
- POST api/install?name=gizzy-store.zip&launch=0, wait 3 s, re-check
  /query/apps for id="dev" and only then say "installed";
- if the dev channel still is not there, stage the files Application's
  boot-time consumer reads (/www/incoming = bind-mounted /nvram/incoming) in
  plugin_install's exact format: dev.zip (copy of the library zip),
  dev.zip.md5 ("<md5>\n"), dev.zip.metadata.json
  ({"archiveFilename":"gizzy-store.zip","hash":"<md5>"}), and print
  "staged in /nvram/incoming - appears after the next boot" instead of the
  false "installed". Failure to stage prints "!!".

store UI line: store/setup.sh now computes the device's real IP on device
(default-route interface from /proc/net/route + ifconfig inet addr, fallback
any non-loopback address) instead of printing the literal <device-ip>.
Verified live: DEVIP=<device-ip>.

setup.sh final line: now curls the store daemon on :18080 first. When the
root cycle succeeded it prints the rooted summary (store UI URL + terminal
command + re-root hint) instead of the misleading "point the device DNS at
$PC_IP, then open the target app"; that DNS line is kept only for the case
where the root cycle did not complete.

Live verification of the block via rootcmd (daemon untouched): api response
showed the connection-refused output, block detected no dev channel, staged
dev.zip/md5/metadata (md5 97c128d4... = gizzy-store.zip), DEVIP correct.
PENDING: next reboot should consume the staged dev.zip and the store channel
should appear in the launcher (dev packages only run in a patched session;
staging repeats every root cycle, so the loop is self-sustaining).

Incident, for future runs: invoking the FULL store/setup.sh standalone
through rootcmd (detached) killed the running daemon and the replacement
never bound -> :18080 down until the next root cycle. Recovered by re-running
the chain (ECP launch 581836 -> jsrun harness -> jsrun root.js -> root_patch
auto-ran patchonly.sh -> store back). Rule: full store setup goes through
patchonly.sh; rootcmd is fine for the install block alone. Note the first
root.js attempt silently killed the app (NOW took the foreground); a relaunch
+ harness + root.js re-run connected immediately.

## Session 2026-12-25 ~13:00-13:30: live dev install root cause (swup_check) + store launches

Root cause of the mongoose 577 / plugin_install "Invalid action" loop:
`/nvram/incoming/swup_check` was missing. plugin_install's main reads an
epoch timestamp from `/incoming/swup_check` (istream >> long); if the file
is missing (or older than 5 days vs the device clock) it calls the
software-update POST handler (0x21cb0, looks for mysubmit="Reboot") instead
of the install handler (0x1c734, 9 fields). That handler exits after the
first field, so mongoose's forward_body_data fails -> HTTP 577 for bodies
larger than the pipe buffer, and "Invalid action" pages for tiny ones.
Confirmed with a small ptrace debugger + patched copy of plugin_install
(BKPT at parser addresses, emulated on hit) and a getchar/getenv LD_PRELOAD
tracer. With swup_check = `date +%s` (device clock: Oct 28 2026) the
install handler runs and the POST returns "Application Received: 92785
bytes stored.".

Second gate: Application must consume /nvram/incoming/dev.zip and write
/www/cgi-bin/pkgs/dev.status ("Install Success."). That dev-installer
watcher is enabled at Application start by Developer/Installer +
Developer/Agree (system.conf.db whitelisted keys). The boot after the
12:53 reset had them false; setting both true (linkdbedit + ConfigService
-so) and restarting Application (touch /tmp/restart-application, kill
Application; autostart loop relaunches it) makes Application start its own
dev web server (mongoose -u www-data chroot /www) and consume dev.zip.
Caveat: that stock mongoose chroot lacks the nopoly preload, so
plugin_install asserts/dies there (577 again); setup.sh now always runs
devweb.sh, which kills any mongoose by PID and binds :80 with nopoly.
ConfigService -gb only reflects ServiceConfig.json overrides (wiped at
boot); Application reads the DB values, which persist.

Verified live after re-root: setup.sh (uploaded to /nvram/appstore/setup.sh,
md5 eafca687...) wrote swup_check, devweb.sh (4194-byte device version with
explicit unmount list, synced back to appstore/store/devweb.sh) served :80,
api/install returned {"ok":true,"output":"Application Received: 92785 bytes
stored.","dev_status":"Install Success."}, Gizzy Store mounted
(/tmp/plugin/LGAAAAuaDUPM/pkg:/manifest, 1.0.29, host gizzy), and
ECP POST /launch/dev returned 200 with active-app id="dev" "Gizzy Store"
(stayed running). /query/apps still omits id="dev" as expected.

## Session 2026-12-25 ~15:00: swup_check exact condition + detached store reinstall

The 577 flakiness is now fully explained from plugin_install's main (0x17928,
Thumb-2, vaddr = file+0x10000, local copy .amp/in/rt-root/www/cgi-bin/plugin_install):
- `ifstream("/incoming/swup_check", ios::in) >> long` (0x179d6..0x179ec),
  then `time(0)` and `r6 = now - ts` (0x179f0..0x179f8).
- 0x17a38 `subs r6, #1`; 0x17a4a `ldr r3, =0x6977f` (431999); 0x17a4c
  `cmp r6, r3; bhi 0x17a8c`. So the install handler (0x1c734) runs only when
  `(unsigned)(now - ts - 1) <= 431999`, i.e. `1 <= now - ts <= 432000`.
  Missing file, older than 5 days, a FUTURE ts, or ts == now all fall through
  to the swup handler (0x21cb0 for POST; exits after the first field ->
  mongoose 577; non-POST -> "Invalid action").
- Consequence: writing a fresh `date +%s` is wrong for the first second
  (ts == now) - that was the intermittent 577. Fix: write `date +%s - 3600`.
  Verified: with ts = now-3600, api/install succeeds on attempt 1.

Reinstall is now a detached real-root helper: appstore/store/install_store.sh
- setup.sh copies it to /tmp/appstore and runs `chroot $REAL ... setsid
  /tmp/appstore/bin/busybox sh /tmp/appstore/install_store.sh`; waits up to
  30 s for the verdict line, then cats /nvram/appstore/run/install.log.
- Helper loop (up to 6 attempts): clean /nvram/incoming/dev.zip* (incl.
  dev.zip.info.md5), write swup_check = now-3600 (0666), POST
  api/install?name=gizzy-store.zip&launch=0, retry fast on 577/connection
  error, else poll up to 15 s for dev.status "Install Success." AND the Gizzy
  Store package mounted under /tmp/plugin.
- Why detached: a successful dev install makes Application consume dev.zip,
  which closes the foreground BBC Sounds app (~right after the install) and
  tears down the root shell's sandbox (/tmp/own, /proc/1/root disappear).
  The old inline loop died there with "/tmp/own/busybox: not found"; the
  detached helper lives in real root and finishes/logs anyway.
- setup.sh message when the sandbox is gone: "== install helper detached
  (root sandbox closed; see /nvram/appstore/run/install.log)".

Verified end to end (reboot test, 2026-12-25 ~14:55):
- /sbin/reboot via rootcmd -> device up, Home -> ECP POST /launch/581836 ->
  local poc page (poc_local=1) -> drop shell -> root shell -> patch6 PATCH-OK
  -> patchonly.sh -> setup.sh -> devweb (:80) -> detached helper.
- install.log: attempt 1 `Application Received: 92785 bytes stored.` /
  `Install Success.`; dev.status "Install Success."; Gizzy Store mounted
  /tmp/plugin/EGAAAA7X84XR; store daemon :18080 and devweb :80 up. The BBC
  Sounds session closed to Home during the install (expected now).
- ECP POST /launch/dev -> 200, active-app id="dev" 1.0.29 Gizzy Store,
  stayed running.
- Device files: /nvram/appstore/setup.sh md5 44d12d16..., install_store.sh
  ce6c27ac..., devweb.sh 958d59e6... (repo matches). Debug copies
  (api.dbg/api.dbg2, /tmp/apidbg*) removed.
- Note: api/install deletes /www/cgi-bin/pkgs/dev.status before POSTing; an
  "Identical to previous version -- not replacing." reply leaves it empty
  (do not call api/install just to probe when the store is already mounted).
- Note: get_or_install check is dev.status + mount; /query/apps still never
  lists id="dev".

## Session 2026-12-26 ~13:00-14:10: ON-DEVICE PERSISTENCE (no flags, no DNS)

User rejected the previous session's ServiceConfig.json flag write ("those
flags dont do shit") and asked for persistence that works fully on device
without depending on DNS. Root cause of the confusion and the working
mechanism, verified live on <device-ip>:

### Why the ServiceConfig.json flags were useless (and keep coming back)
- `/nvram/ServiceConfig.json` is the **cloud ConfigV2 cache**, not the
  ConfigService override store. `set_service_cfg` writing
  `fw.channels.force-keep-list=581836` / `fs.system.desc-cache-idle-sync=0`
  into its `"config"` dict did nothing.
- Trying to delete those keys is whack-a-mole: after a cleanup the next boot
  refreshes the cloud config and puts them back (seen at 13:42, 13:45, 13:52
  and 14:00 chain runs). They are inert cloud-config values; setup.sh no
  longer writes OR cleans them (cleanup removed).
- The real ConfigService override store is the `ConfigServer/Overrides` row
  in `/nvram/system.conf.db` (plain store, base64 JSON; see CONFIG-FLAGS.md
  "2026-12-26 update"). `ConfigService -so` does persist across reboot
  (verified: force-keep-list still in `-lo` after the 13:46/13:48/13:51
  boots). We do NOT use it: the user does not want flag-based persistence,
  and setup.sh now removes a leftover force-keep-list with `ConfigService
  -ro` + re-setting the two SWUP flags.
- `/nvram/CSOverride.json` written before boot was NOT applied at boot
  (`-lo` showed only the two SWUP flags 100 s later). Do not use it for boot
  persistence.
- Earlier notes about a `Cfg/MigrationChecksum` adoption gate were a false
  lead (it is a legacy text-migration marker; persist-db raw fw.* rows are
  never scanned).

### What actually keeps the gated 581836 zip across boots (on device, no DNS)
1. `build_pkg.py` keeps the stock manifest version + TLV checksum and builds
   a fallback seed `desc-patched.gz` = `desc-orig.gz` (old snapshot) with
   ONLY the 581836 record's `sha256`/`sz` changed to the gated zip.
2. `patchonly.sh` stages `/nvram/plugins/581836.zip`, keeps the seed in
   `/nvram/appstore/desc-patched.gz`, arms `persist:/poc_local=1`, and does
   NOT overwrite the live descriptor cache.
3. On the fly: `appstore/store/setup.sh` `match_desc_cache()` patches the
   device's CURRENT `/nvram/desc_cache.json.gz` in place: all records and all
   fields (cv, v, config hash, other channels) stay as the device has them;
   only the 581836 record's `sha256`/`sz` become the installed gated zip's.
   This keeps the cache compatible with newer catalog versions instead of
   reverting it to the old build-time snapshot.  The seed is only the base
   when desc_cache.json.gz is missing.  No-op when already matching.
4. At boot the device builds its plugin status from the descriptor cache and
   sends it to UDC; with the 581836 record at the device's current catalog
   version and sha/sz matching the gated zip the cloud answers "No plugins
   update" -> syncAll never runs -> NO `channels.roku.com` DNS query, no
   catalog fetch, no re-download. The launch-time checksum check also passes.

### Reboot-test evidence (normal DNS: dnslog only intercepts BBC host)
- 13:39/13:41 boots with ServiceConfig flags removed + CSOverride.json
  present (not applied): gated zip 42fca8a0 + desc 66c3d606 survived; chain
  ran PC-free at 13:42; zero channels.roku.com queries from the device.
- Rebuilt gated package with the new patchonly (md5 d696a4f6, desc
  fb55344a) staged at 13:45; survived boots at 13:46, 13:48, 13:51, 13:55,
  13:56, 13:59; zero channels.roku.com queries in dns.log across all of
  them; chain ran PC-free (store :18080 + devweb :80 + install attempt 1
  "Install Success.").
- Final build (after deploy.sh was changed to ship the persistence package
  inside the store bundle): gated zip md5 c1939908 (sha256 3e768233), desc
  2bd68033.  The 14:04 store bundle staged it (setup.sh stage_gated_package),
  the 14:05 reboot kept it (zero channels.roku.com/www.live queries; device
  resolved 15 other hosts normally), and the 14:07 PC-free chain completed
  (store 200, devweb 200, install attempt 1 "Install Success.", RECON-DONE).
- Override row cleaned at 13:54 (`removed legacy force-keep-list`); the
  13:59 boot's setup.log had no override-removal line -> the row stayed clean.
- Chain-triggered watchdog reboots still happen sometimes during the dev
  install (13:50, 13:58) and the one-shot reboot bundle causes a second
  watchdog reboot ~55 s after boot (13:47, 13:56); both are unrelated to
  persistence (gated package survived them too).

### Code changes (uncommitted)
- `appstore/store/setup.sh`: removed `set_service_cfg` and the legacy-key
  cleanup; cleans a leftover force-keep-list override (`-ro` + SWUP flags)
  and removes `/nvram/CSOverride.json`; new `stage_gated_package` accepts
  `581836-gated.zip` + `desc-patched.gz` shipped in a store bundle.
- `appstore/patchonly.sh`: keeps `desc-patched.gz` in `/nvram/appstore` and
  re-matches `/nvram/desc_cache.json.gz` on PC-free cycles.
- `CONFIG-FLAGS.md`: corrected override-store facts + the on-device
  persistence mechanism and the rule: persistence must work on device, no
  DNS hijack/blocking, no fw.* flags.

### 2026-12-26 ~14:20: on-the-fly desc cache generation (compatible with updates)
- Local harness (busybox awk/gzip/sha256sum, 5 cases): matching cache is a
  no-op (no rewrite, seed kept current); a newer-version record (changed
  cv/v/ck) gets ONLY sha256/sz rewritten (other fields + all other records
  byte-identical); missing desc_cache seeds from desc-patched.gz; corrupt
  desc_cache falls back to the seed; no 581836 record logs an error and
  leaves the file untouched.
- Device test: store bundle with a new gated zip (md5 ee2bf93e, sha256
  09c8ec23..) but WITHOUT desc-patched.gz (old seed fbf89d6b stayed), chain
  run -> `== persistence: desc cache matched to gated 581836 on the fly
  (sha256 09c8ec23.. sz 1146880)`; record cv 24d11788.. preserved, other
  records untouched; desc_cache + seed both ed7a966d.
- Reboot at 14:21:39: zero channels.roku.com/www.live queries (14 other
  hosts resolved); BBC Sounds ran the PC-free chain (new package + new
  patchonly; match_desc_cache no-op as expected), store 200, devweb 200,
  install attempt 1 "Install Success.", RECON-DONE.

## Screen mirror latency: live player flags do not reach the running player (2026-12-26 ~18:40)

- User allowed live-only ConfigService overrides (set during the stream,
  restored when the stream/app ends) to try to cut the ~1.8 s Roku player
  lag.  Implemented + tested on device (synthetic WFD source, lag sampled
  via /status `srcpts - pos`).
- Result: overrides are applied during the stream and reset cleanly after
  (`ConfigService -lo` shows only the two SWUP flags afterwards; a fresh
  `ConfigService -gs` process does see the override values while active),
  but playback lag is unchanged (~1.8-2.5 s, same as baseline) with
  fw.mp.liveprebufferinglimit=10, fw.mp.min-frontbuffer=10,
  fw.mp.max-buffer-level=1, fw.mp.prebufdurationlimit=1000,
  fw.mp.mp4.vprebufdur=1, fw.mp.prebuff-duration.params.live=max_value=500,
  even when the Screen Mirror channel creates a fresh Video node only after
  the overrides are set (rules out player-session timing).
- Why: the running Application/media player reads ConfigService through its
  in-process snapshot (libConfiguration: "KVPersistentConfiguration ...
  already loaded, values are not being reloaded"); overrides written to the
  ConfigService/Overrides row after Application start are not re-read.
  libMediaPlayer does read the keys per playback (ProgMediaPlayer reads
  fw.mp.liveprebufferinglimit, default 40000 ms, at open;
  fw.mp.prebuff-duration.algo.live is an int, params.live is a
  "k=v,k=v" string with base/exponent/rate_window/ratio_window/max_value/
  slope/wait_chunks/wait_content/chunk_shortage/fresh_only/wait_beta), but
  only from the stale snapshot.  Making them apply needs an Application
  restart/reboot (loses root; out of scope).
- Tuning plumbing removed from mirror/mirror-sink: it no longer touches
  ConfigService at all (verified overrides stay SWUP-only mid-stream).
  Screen Mirror channel restored to the static-Video version that worked.
- Side observation: if the channel sits on "Waiting for a phone or PC..."
  until the Roku screensaver (NOW Screensaver) kicks in, the channel's poll
  loop is throttled to ~every 7-10 s and the mirror does not start until the
  screensaver is dismissed (Home + relaunch Screen Mirror).

## Screen mirror lag metric corrected + catch-up hack tested (2026-12-26 ~19:20)

- The old lag metric `srcpts - pos` was wrong: Roku's Video.position is
  relative to the first PTS the player received, so the old number included
  `p0` = source PTS at /live.ts subscribe (~1.3-1.5 s in tests).
  mirror-sink now reports `p0` in /status (srcpts at subscribe, logged as
  "live.ts subscribe at srcpts N ms").  True display lag = srcpts - pos - p0.
- Measured on synthetic rig (test_cbr.ts): old metric median ~1.79 s,
  corrected lag median ~0.25 s (p10 ~-0.16 s, min -0.3 s; negative values
  are pos extrapolation/rounding).  With content.live=true the Roku player
  starts playback at the live edge of its buffer (first pos jumps to ~2.8 s
  right at start) and stays ~0.2-0.3 s behind the source PTS.  The "1.8 s
  player prebuffer floor" from earlier sessions was the p0 join offset, not
  buffer delay; the 8 Mbps null padding already removed the real buffer.
- Catch-up hack implemented and tested (rewrite PES PTS/DTS + TS PCR by
  +1000 ms on forwarded /live.ts packets, triggered by /catchup?ms=1000):
  the player jumped ~2.5 s forward (1.4 s ahead of the source PTS), froze
  ~1.7 s until the source caught up, then resumed at the same ~0.25 s lag.
  No gain, visible stall.  Hack code and /catchup removed again; p0
  telemetry kept.
- Remaining perceived lag is phone capture/encode + Wi-Fi + Roku decode/
  display (~0.2-0.5 s), not something the sink can cut further.

## Live-TS padding bitrate sweep with corrected lag metric (2026-12-26 ~20:00)

- LIVE_TS_BPS is now a runtime env var on mirror-sink (default 8 Mbps) and
  `mirrorctl?op=restart&bps=N` passes it (store api); startup log prints
  `live_bps=N`.  Swept on the synthetic rig (test_cbr.ts, ~0.75 Mbps video,
  true lag = srcpts - pos - p0 at pos updates, median):
    8 Mbps: 166 ms (min -11)      6 Mbps: 149 ms (min -96)
    4 Mbps: -7 / -52 ms (2 runs)  3.5 Mbps: 356 ms (min 15)
    3 Mbps: 463 ms (min 356)      2 Mbps: 1593 ms (min 1323)
  (negative = player position slightly ahead of the latest video PES PTS;
  pos is reported once per second so values carry up to ~1 s staleness)
- Below ~4 Mbps the player's byte-based read-ahead fills with real video
  again and the buffer grows back (1.6 s at 2 Mbps).  4-8 Mbps all hold the
  live edge for a 0.75 Mbps stream, but a real phone can send 4-8+ Mbps, so
  the default stays 8 Mbps (padding disappears once video bitrate reaches
  the cap).  No change to the default; the env knob stays for diagnostics.

## Padding default decision (2026-12-26 ~20:10)

- Decision: keep LIVE_TS_BPS default at 8 Mbps (no code change beyond the
  runtime knob).  Rationale: the 4 Mbps vs 8 Mbps difference (median -7/-52
  vs 166 ms) is inside the 1 Hz Video.position sampling noise (pos is
  reported once per second with up to ~1 s staleness) and contradicts the
  byte-buffer model (higher fill rate should shrink buffered video time,
  N/R).  A 4 Mbps cap also sits just above the measured knee (3.5 Mbps
  already 356 ms, 3 Mbps 463 ms), so a phone streaming at 3-4 Mbps would
  get little/no padding and land in the slow zone, whereas 8 Mbps pads all
  phones below 8 Mbps to the tight operating point and matches the value
  validated with the real phone.  The env knob / mirrorctl bps param remain
  for per-phone testing.

- Follow-up: user chose 6 Mbps.  Default in Cfg::from_env is now
  LIVE_TS_BPS=6000000 (deployed, helper log live_bps=6000000).  Synthetic
  re-check at 6 Mbps: true lag at pos updates median -36 ms (min -383,
  max 55), all-samples median 319 ms, old metric median 2100 ms.

## Default padding -> 4.5 Mbps + real-phone observation (2026-12-26 ~20:30)

- Default LIVE_TS_BPS is now 4500000 (deployed; helper restarted with no
  bps override -> live_bps=4500000).
- During the deploy the user's phone (9e:73:b1:49:97:c5) was mirroring with
  the Screen Mirror channel open for ~67 s on the new build.  Telemetry:
  source stream ~1.34 Mbps (bytes counter), phone PTS advances 1.00x wall
  time, padding to 4.5 Mbps active.
- Corrected lag on the real phone (srcpts - pos - p0 at pos updates):
  1367 ms and 1868 ms (two valid samples before the channel closed), i.e.
  ~1.4-1.9 s, versus ~0.0-0.35 s on the synthetic rig at the same padding.
  pos is reported at 1 Hz (up to ~1 s staleness), so the real lag is likely
  ~0.5-1.9 s.  The phone stream has something extra the test TS does not
  (candidates: audio/video PES PTS offset from phone audio encoder delay,
  long GOP/keyframe wait, VBR peaks, PES layout).  Not investigated yet.

- 4.5 Mbps check: first synthetic run right after relaunching the channel
  showed ~6 s lag (looks like the channel's TS->HLS fallback/cold start, not
  padding: helper was live_bps=4500000 and /live.ts throughput ~4.5 Mbps);
  two follow-up runs on the same helper: true lag at pos updates median
  340 ms (min -42, max 456), all-samples median 703 ms.  In line with the
  4-6 Mbps zone (0-0.35 s).

## Real-phone lag cause found + fixed: padding gap after I-frames (2026-12-26 ~21:10)

- Real phone (9e:73:b1:49:97:c5) mirroring on 4.5 Mbps build: true lag
  (srcpts - pos - p0 at pos updates) median ~1.7 s (range 1.4-2.1 s),
  vs 0.2-0.35 s on test_cbr.ts.  Phone TS inspected via /live.m3u8
  segments: 30 fps H.264, 1 s GOP with in-band SPS/PPS, no B-frames,
  AAC-LC 21.3 ms, A/V PTS offset -28 ms, PCR on separate PID 4096 in sync
  with video PTS (median 17 ms), PTS base ~88,086 s.  Very VBR: 64 KB
  IDR every second, P-frames ~269 B median.  Source ~1.0-1.3 Mbps.
- Repro: saved 3 phone segments, looped them to 60 s (phone_loop.ts) and
  streamed via fake_phone.py: lag median 1526 ms (min 1357) at 4.5 Mbps ->
  content shape is the cause (not Wi-Fi/RTSP).  Zero-based PTS copy
  (phone_loop0.ts) still 1632 ms -> PTS base not the cause.
- Cause: in rtp_loop the padding budget went negative by the size of the
  64 KB I-frame burst (~-60 KB) and took ~120 ms to recover, so the padded
  stream paused after every keyframe.  The Roku player reacted by holding
  ~1.7 s of buffer.
- Fix: clamp pad_budget at -188 after subtracting the payload
  (`pad_budget = (pad_budget - out.len()).max(-188.0)`), so padding resumes
  with the very next packet after a burst.  Measured on phone_loop0.ts:
  median -516 ms at 4.5 Mbps (min -755, max -286), -442 ms at 8 Mbps
  (min -706); test_cbr control -443 ms (negative = player pos ahead of the
  latest video PES PTS, same as before).  Default LIVE_TS_BPS back to
  8 Mbps (user asked); helper restarted with live_bps=8000000.
- Regression fixture: /tmp/mirror-test/phone_loop0.ts +
  /tmp/roku-poc/mcast/join_stream_phone0.sh (recreate from /live.m3u8
  segments while a phone streams).

## Live-TS lag root cause: forwarded PTS base vs Roku live-edge startup (2026-12-26 ~21:40)

- Real-phone lag (~1.3-2 s) was NOT the PCR PID (earlier conclusion was
  confounded: the `-mpegts_start_pid 4113 -mpegts_pcr_pid 4096` ffmpeg
  remux had garbage PCR values and the zero-based loop file had audio PTS
  wrapped near 2^33).  Rebuilt faithful phone loop fixtures:
  /tmp/mirror-test/phone_loop2f.ts (continuous CCs, video PTS 10.0 s,
  audio 9.933 s, PCR on PID 4096) via /tmp/build_loop.py.
- Rig sweep on a good ffmpeg remux (PCR on video PID, PTS/PCR in sync):
  the Roku player jumps to the live edge at startup (lag ~0/-0.7 s) ONLY
  when the PTS it sees at/after subscribe is small: video PTS start
  1.467 s -> good; 3.0 s -> good; 5.0 / 7.0 / 10.0 s -> bad (+1.7-2.6 s,
  plays from first buffered keyframe).  Delaying the channel subscribe on
  the 1.467 s stream until p0=9.17 s also flips it to bad (+2.0 s) -> the
  trigger is the PTS value at subscribe, not the stream start.
- mirror-sink had been normalizing forwarded PTS/PCR to start at 10 s
  (`pts normalized: -N ms`), which puts the subscribe point (~1.5 s in)
  at ~11.5 s -> always in the bad zone.  Changed the normalization target
  from 10 s to 0.5 s (rtp_loop first_ts_90k shift).  phone_loop2f on the
  rig: +2077 ms -> +564 ms median.
- Also kept: PCR relocation from the phone's separate PID 4096 onto the
  video PID (PMT PCR_PID patched, orphan PID 4096 packets replaced by
  nulls), the 5 ms 8 Mbps pacer, and the pad-budget floor (pacer).
  (PCR relocation alone did not fix the lag; the PTS base was the cause.)
- Real phone (9e:73:b1:49:97:c5) on the new build (norm 0.5 s):
  true-lag metric srcpts-pos-p0 median -830 ms (range -1046..-13) vs
  +1332 ms (1132-1600) on the pad-floor build.  Player now starts at the
  live edge (pos tracks elapsed-since-subscribe + ~0.3 s) instead of the
  first IDR after subscribe.  ~2 s metric improvement.
- Remaining: audio-PES layout / PES flags difference between raw phone
  stream and ffmpeg remux accounts for ~0.5-1 s on the rig (fflike variant
  +464 ms vs remux -711 ms); not isolated (audio regrouping was the next
  candidate).  User confirmed real-phone mirroring feels much better.
- Regression fixtures kept: /tmp/mirror-test/phone_loop2f.ts (rebuild with
  /tmp/build_loop.py from /tmp/phoneseg2/seg4[6-8].ts) and
  /tmp/roku-poc/mcast/join_stream_phone2f.sh.

## Chasing the last lag: pos origin, diagnostics, direct forwarding, 24 Mbps (2026-12-26 ~22:10)

- Added /status diagnostics: fwdpts (latest forwarded video PES PTS ms in the
  shifted timeline) and fwd0 (first forwarded video PES PTS after the
  current /live.ts subscriber connected; reset on subscribe before the
  subscriber is added).  /status GETs are no longer logged (they flooded the
  log).  PTS_START_MS env (mirrorctl?op=restart&pts=N) sets the forwarded
  timeline start (default 500 ms).
- Determined Video.position semantics on the live-edge (small-PTS) path:
  pos tracks the ABSOLUTE forwarded PTS (origin ~0): PTS_START_MS 500 vs
  3000 shifted pos by the same 2.5 s while fwd-pos stayed ~1.4 s.  In the
  old large-PTS path pos was relative to the first received PTS (origin
  ~fwd0).  So on the good path true lag behind the forwarded edge is
  fwdpts - pos (~1.0-1.3 s at 24 Mbps; 1.3-1.7 s at 8 Mbps; 1.9 s for the
  ffmpeg remux control), i.e. the Roku player still holds ~1 s (GOP/buffer).
- Removed the 5 ms pacer: live TS is forwarded immediately per RTP payload
  with the pad-budget floor (nulls fill gaps at LIVE_TS_BPS).  Neutral to
  slightly better on the rig (removes up to ~120 ms burst queueing).
- LIVE_TS_BPS default now 24000000 (was 8000000).  Rig fwd-pos medians
  (phone_loop2f, direct, 0.2 s channel poll): 8M 1317/1300, 16M 1186,
  24M 1019/1335/1066, 32M 1241, 40M 1037.  Run-to-run noise ~±300 ms plus
  occasional ~2 s startup outliers (player lands on an older keyframe;
  longer startup el~4 s).
- Channel Timer poll duration was temporarily 0.2 s for pos traces and is
  back to 1 s (mirror.zip reinstalled).
- Real-phone session on the previous build (norm 0.5 s + PCR rewrite +
  pacer 8M): old metric srcpts-pos-p0 median -830 ms (range -1046..-13),
  pos tracked elapsed-since-subscribe (~live edge); user: "feels much
  better now".  New build (direct + 24M) awaits real-phone comparison.

## Final real-phone measurement on direct + 24 Mbps build (2026-12-26 ~23:30)

- Real phone (9e:73:b1:49:97:c5) on the direct-forwarding + 24 Mbps build:
  fwdpts-pos at pos updates median 1263 ms (898-1504), old metric
  srcpts-pos-p0 median -1047 ms (-1412..-806).  Same as the pacer/8 Mbps
  build (~-830 old metric) -> direct forwarding + 24M is neutral on the
  real phone; user: "feels same as before" then "Leave it here, feels fine".
- Real phone stream shape confirmed from /live.m3u8 segment: 1 s segments
  ~168 KB (~1.34 Mbps), 30 fps, 30 frames/segment (1 s GOP), audio PES 21 ms
  (47/s), A/V offset -29 ms, PCR on 4096 rewritten to video PID in
  forwarded stream.  Matches phone_loop2f.ts fixture.
- Remaining ~1.2 s is the Roku player's own live buffering / GOP margin
  (not isolated further; CBR/remux rig comparison was skipped per user).
- Final device state: store selfupdate installed, mirror-sink running with
  defaults live_bps=24000000 pts_start=500 (direct forwarding, PCR on video
  PID, 0.5 s PTS normalization), Screen Mirror channel (mirror.zip) with
  1 s status poll installed in devlib.
