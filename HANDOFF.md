# Handoff - NowTV / Roku store + persistence work

Written 2026-12-22 for another model/session. Read NOTES.md first; it has the
hard-won facts. This file has the state and the next steps.

## Environment

- NowTV 3801UK (Roku OS 16.0.4.853, ARMv7). Device `<device-ip>`, PC `<pc-ip>`.
- Workspace `~/roku-poc`: `setup.sh`, `config.jsonc`, `README.md`, `NOTES.md`,
  `appstore/` (git), `webview/` (git).
- `config.jsonc`: `installAppstore=true`, `externalTerm` enabled on port 2325,
  `launchApp=581836` (BBC Sounds wrapper), `pcIp=<pc-ip>`.

## How to operate

- Entry point is `sudo ./setup.sh <device-ip>` from `~/roku-poc`. It needs a
  sudo password and a terminal, so an agent shell without root cannot run it -
  ask the user to run it. It starts the DNS hijack (:53, must be up before a
  device reboot), webview server :3002, TLS front :80/:443, waits for the
  NowTV to reboot, launches 581836, deploys `appstore/deploy.sh` and starts the
  root listener.
- Root shell after the exploit = netshd on `:2325` (`webview/tools/devsh.py`
  for one-shot, `termsh.py` interactive). In every new netshd shell mount proc
  first: `BB=/tmp/own/busybox; $BB mkdir -p /proc; $BB mount -t proc proc /proc`
  then `/proc/1/root` is the real rootfs.
- Store daemon: `http://<device-ip>:18080/`, token
  `<store-token>` (also in `/nvram/appstore/token`).
- ECP: `http://<device-ip>:8060/query/{apps,active-app,device-info}`,
  `POST /launch/<id>`, `POST /keypress/<key>` (OK = `Select`).

## Current device state (last checked)

- Store daemon running (`:18080` 200). TV store `Gizzy Store 1.0.29` active in
  the `dev` serial slot.
- No root shell reachable on 2324/2325/5566 at the last check; re-run setup.sh
  (or reuse a listener on :4466/:5566) to get one. A listener alone is not root.
- `devlib` slot last held Data Test (registry snapshot tests). Library in
  `/nvram/appstore/library` holds the uploaded packages; they survive reboots.
- A plugin id `99999` was created by a DB edit; it is pruned at boot.

## What works (verified on device)

- Root via the webview/Mali chain; `patch6` patches libSecurity in Application.
- Multi-app: store stays in `dev`, a second app runs in `devlib`
  (`mysubmit=InstallLib`, ECP `/launch/devlib`). Verified with official
  `hello-world.zip` and Gizzy demo.
- Per-app data: helper channel `reghelper/` in devlib dumps/restores/clears the
  shared registry via `roRegistry`. `switch_app` saves the current app,
  restores the target, then installs+launches it. `delete_data` clears.
  Verified: count 4 -> relaunch 6 -> restored -> 5; clear -> 1.
- Software update block: ConfigService overrides
  `fw.swup.update.on.boot=false` and `.force=false` in `/nvram` (verified with
  `ConfigService -gs`). `/etc/hosts` is NOT persistent.
- TV store UI (`selector/`): app list with posters, per-launch PIN unlock for
  the web UI, free-space display, info-key delete-data menu.

## Hard limits (do not re-learn)

- There is NO developer-mode installer / hidden TV menu on this unit. Do not
  propose the Home x3 / Up x2 / Right Left sequence.
- `/etc/autostart` sources `/nvram/autostart` only when `/proc/cmdline` has
  `dev=1`; it does not. A root hook is staged in `/nvram/autostart` +
  `/nvram/tools` (netshd on 2324) but 2324 is closed. The cmdline comes from
  the bootloader; userspace cannot change it.
- Root does NOT survive an Application restart: the device reboots (last boot
  reason `watchdog 0x20`). Failed attempts: root-cgroup pinning,
  `/tmp/restart-application`, `wdog -k` keepalive, watchdog magic close,
  SIGHUP, holding `/dev/watchdog` open.
- Restarting only the home-screen channel does not reboot and root survives,
  but Application does not re-scan plugins.
- Dev-signed packages are pruned at boot (`dev`, `devlib`, extra ids). They
  only run in a patched session.
- `:8080` debug console is unauthenticated (`plugins`, `press`, `target`,
  `type`, `genkey`, `remove_plugin`) but has no add/reload command. `:8085`
  BrightScript console is output-only (Ctrl-C breaks, commands ignored).
- Donor-slot swaps launched once, then Roku's package-identity validation
  rejected them; experimental only. Donor 46279 was restored.

## Commits (appstore repo)

`47acea7` free space + URL in TV UI, `1657cd5` stuck-splash fix,
`3d5522a` keep root listener for setup reuse, `64bc900` reinstall TV channel
after boot, `5e000e5`/`fe8695a` registry snapshots, `dce5229` update block,
`70c9016` 20 MB free-space floor, `06bbcd0` logo. Webview: `e3fef05` etc.

## Next steps

1. Get a root shell (setup.sh). Then run the boot-hook audit: grep every boot
   script (`/etc /bin /init /sbin /usr/sbin`) for `/nvram` reads to find a hook
   that runs without `dev=1`. An audit block is in `store/setup.sh`
   (uncommitted) and was meant for `patchonly.sh`; it appends to the store log
   readable via `/cgi-bin/api/uilog?t=<token>`.
2. If no hook exists, persistent root needs the boot cmdline changed to
   `dev=1` (bootloader/rootfs change, brick risk) - requires explicit user
   consent.
3. Adding real plugin ids needs a DB edit plus an Application restart (which
   reboots); files-only addition returns 404.

## 2026-12-23 session

### Where things stand

- 581836 on disk is STOCK: `/nvram/plugins/581836.zip` md5 `8f19129b...`
  (same as the local original), running `pkg:/source/main.brs` = 4290 bytes
  from 2022. The gated build is in the `devlib` slot
  (`/nvram/incoming/devlib.zip`, ECP `devlib` = BBC Sounds).
- `persist:/poc_local` is armed to exactly `1` in the BBC Sounds persist
  store (verified from inside the running app). It survives reboots.
- Root was obtained twice today via the chain. It is gone after a reboot.
  No reboot persistence exists.
- Root is currently available over netshd `:2325` (`tools/devsh.py`) while
  the app session lives. The store daemon is not needed for it.
- In-boot slot surgery was done: `/tmp/poc-gated` (gated app extracted from
  the store library `poc2.zip`) is bind-mounted over
  `/tmp/plugin/MBAAAAxdSbXv/pkg:` in pid 1's mount namespace. Application and
  webhost both see the gated `main.brs` (4528 bytes, hook present) and
  `persist:/poc_local` = `1`, but the webhost still starts with
  `--url https://www.live.bbctvapps.co.uk/tap/sounds`. A reboot or
  `umount /tmp/plugin/MBAAAAxdSbXv/pkg:` reverts the bind.

### Key facts learned

- The wrapper compares `ReadAsciiFile("persist:/poc_local")` to `"1"`
  exactly: `echo 1 >` writes `1\n` and never matches. Use `printf 1`.
- Store runtime `/tmp/appstore/www` is rebuilt from `/nvram/appstore/www` on
  every store restart, so durable CGIs must be installed in the persistent
  `$DATA/www` (`patchonly.sh` now does).
- Installing the store channel must pass `launch=0`; the default auto-launch
  replaces the app session that holds root and kills the running script.
- Webkit apps do not start from `dev`/`devlib` slots installed by the dev
  installer: they exit ~0.8 s after the splash (armed, disarmed, harmless page
  all identical). The store channel works there because it is SceneGraph.
  The BBC wrapper only runs from a production slot.
- The payload page itself IS proven to execute in the real webview: serve
  the built `poc.html` at `/exploit/poc.html` (`server.py` maps `/exploit/*`
  to `webview/exploit/`) and navigate there; a synchronous same-origin
  beacon was recorded (`log POC-PAGE-RAN`). External `http://` beacons are
  blocked as mixed content.
- `clear_launch_caches` on the :8080 debug console did not make the gated
  `main.brs` execute.

### Next steps

1. Why does the app still run stock code when the gated source and flag are
   visible? Test by putting a unique URL marker in the bind-mounted
   `main.brs` (force the stock branch) and relaunching; if the webhost URL
   does not change, the code is compiled/cached elsewhere (Application memory,
   a different mount, or a different plugin dir). `remove_plugin` + reinstall
   would force a fresh plugin mount but risks the channel.
2. Once the gated wrapper executes, verify `tmp:/poc.html` appears and the
   local page runs (`persist:/poc_local` = `1`).
3. Reboot persistence still needs either a 581836 package replacement
   (backup `/nvram/poc-backup/581836.tar`; package identity/MAC validation
   is the blocker) or the boot cmdline `dev=1` hook (brick risk).
4. Restore the stock mount when finished: `umount /tmp/plugin/MBAAAAxdSbXv/pkg:`
   from the root shell (or just reboot).

### Changed files (uncommitted)

- `appstore/patchonly.sh` - durable root CGI + `pocarm` in `$DATA/www`,
  exact `1` flag write, CGIs installed before the store setup.
- `appstore/store/setup.sh` - `&launch=0` on the store channel install, audit
  can be disabled with `AUDIT_NVRAM_HOOKS=0`.
- `setup.sh` - new `dns` / `dns-stop` subcommands; `start` keeps an already
  running DNS instead of restarting it.
- `README.md`, `NOTES.md` - docs.

## 2026-12-24 session (latest - supersedes the device state above)

### What was done

- Root obtained via the chain twice (relaunch 581836, `PocConsole.runAll()`
  over the dev bridge `POST /__cmd`). Only the DNS hijack needed sudo; the
  root listener runs fine unprivileged (`root_patch.py` in the background).
- The boot-hook audit (old next step 1) is DONE - read NOTES.md
  "2026-12-24 session". Answer: every hook that executes or sources anything
  from `/nvram` at boot is gated on the bootloader cmdline `dev=1`. There is
  no ungated /nvram hook in `/etc/init.d`, `/etc/autostart`, `/bin`,
  `/usr/sbin`. The staged hook stays inert; do not spend more time looking
  for shell-script hooks.
- NEW: the root shell lands in the webkit sandbox (chroot + pidns), and the
  old `/proc/1/root` recipe does not apply there. Workaround documented:
  with full caps, `mknod` the backing devices and mount them directly -
  `/nvram` is now READ-WRITE accessible from any root session without the
  store daemon (mtdblock3 = major 31 minor 3, yaffs2).
- The real rootfs (dm-250 `auth_root`, 44 MB squashfs) cannot be mounted
  again (EBUSY) but reads fine with dd; it was dumped and transferred to the
  PC: `~/backups/poc-20261224-rootfs/` (`auth_root.img`, md5
  `1dee59ff4d8b2908af97a9160e6df94d`, plus the 7z-extracted `rt-root/` tree).
- The rootfs was audited and boot pipeline mapped offline: rcS -> S?? scripts;
  ZipMountServer (started from autostart, NO dev gate) is the boot-time plugin
  consumer; package validation symbols live in `lib/libUILib.so`
  (`IsDevPluginAllowed`, `Roku::RPak::calcMAC`, `/unloaded_with_mac.txt`).
  Also: `/nvram/incoming` is bind-mounted at `/www/incoming` and served by the
  device's own mongoose on :80.
- BREAKTHROUGH: the `unloaded_with_mac.txt` MAC is fully forgeable offline.
  MAC = `SHA256(K ‖ SHA256(K ‖ msg))` with the shm RPak key
  `<redacted-hmac-key>`; msg = plugin id right-aligned in 32
  `'0'` chars + the mac-file body. Verified against 9 device file pairs.
  Full recipe, addresses and caveats: NOTES.md "The unloaded_with_mac.txt
  MAC is fully forgeable (2026-12-24)". Script: `.amp/in/calc_mac.py`.
  The 2026-12-23 claim that the MAC "cannot be computed from the package
  alone" is superseded. The MAC only binds `channelVersionType` + `devid` to
  this device; whether the package zip itself is verified at boot mount
  (`config_hash`/`pkg_checksum256` in `ZipMountServer`'s mount path) is still
  open and is now the main analysis target.
- PARTIAL answer to the zip question (NOTES.md "PluginMounter checksum check
  at mount"): the mount flow DOES compare the package's TLV
  `pkg_checksum256`/`pkg_checksum` against the `checksum=` line in
  `unloaded.txt` and rejects on mismatch - but both sides are writable
  (TLV patch + forged unloaded state), so this is not a blocker by itself.
  The remaining open question is the `sourceDigest` JWT check for
  bytecode/SDK2 packages (mount-time or sync-time only).

### Where things stand on device (this boot)

- Root shell on netshd :2325 alive with the app session (581836 running).
  Store daemon on :18080 is DOWN this boot (nobody ran deploy/patchonly yet).
- `/nvram/plugins` still holds the library (151908, 173735, 11703, ...);
  581836.zip still stock; `/nvram/autostart` hook staged but inert.
- `devlib` still holds the gated build (`/nvram/incoming/devlib.zip`).

### Next steps

1. Static analysis of the boot-time package validation (offline, rootfs tree
   in `~/backups/poc-20261224-rootfs/rt-root/`). DONE so far: the
   unloaded-MAC is forgeable and the mount flow's checksum compare (package
   TLV vs `unloaded.txt` `checksum=`) is understood - see the two new
   NOTES.md sections. REMAINING: does the `sourceDigest` JWT check for
   bytecode/SDK2 packages run at local mount or only at store sync
   (PluginMounter `0x4126d13c` + helper `0x412a0a2c`), and what
   `IsDevPluginAllowed` gates. Goal: determine whether a modified 581836
   package can boot. The RE tooling is ready in `.amp/in/` (dfunc/picfind,
   usage notes in NOTES.md) - use it, not r2 `aaa`.
1b. RESOLVED 02:40: the "swap verified but stock UI" mystery was a stale
   loop binding (see NOTES.md "Stale loop binding"): /dev/loop13 held an
   old unlinked inode, so path md5 checks proved nothing about the mount.
   force-keep-list DOES stop the launch-time re-download. A reboot forces
   the fresh bind. After the next reboot: verify the freshly mounted
   main.brs is the hook (md5 `d03997eb...`), i.e. the beacon + drop shell
   fire from the channel launch alone with no manual swap.
1c. UPDATE 03:00: force-keep-list does NOT survive reboot and did not stop
   the 02:37 re-download. New plan: `fw.plugins.syncall.always-fail=true`
   (runtime override, re-set each boot until proven otherwise) + gated zip +
   desc6 cache re-staged via the rootcmd POST-body trick (NOTES.md). Next
   test: cold boot (DNS dead for the strict proof), ECP launch, expect the
   hook's drop shell on :4466 with zero DNS. If always-fail does not cover
   the boot sync, next candidates: cpi NVRAM_SPACE persistent_plugin_ids,
   fw.ui.prevent-sync-delete, or blocking the catalog from main ns.
2. If validation is beatable (or bypassable with a root-session assist at
   boot-adjacent time), replace 581836 with the gated build (backup at
   `/nvram/poc-backup/581836.tar`), regenerate the unloaded metadata with
   `calc_mac.py` if the mount path reads it, and forge whatever identity
   state the boot path checks: that gives boot persistence without touching
   the bootloader - the local-page branch then needs no PC.
3. If not, the only remaining root-persistence path is the boot cmdline
   `dev=1` hook (brick risk) - requires explicit user consent.
4. Cheap confirmation worth one reboot cycle: after the next reboot, re-dump
   the shm key (`/tmp/own/shmdump`) and verify it is still
   `<redacted-hmac-key>` - that settles boot-stability of the
   forged MACs (expected: stable, since CreateRPakHMACKey derives it from
   constants + the device.dib-rooted AES root key).
5. Optionally: use `/www/incoming` (device-local HTTP) as a PC-independent
   delivery path for the exploit page, so a rooted session can be re-established
   with the PC doing only DNS.

## 2026-12-24 addendum (~03:30): dev=1 question answered

User asked whether `dev=1` can be set. Answer: not without bootloader
surgery. Full write-up in NOTES.md "dev=1 deep dive". Key points:

- MBoot composes bootargs from `${rokudevmode}`; there is NO persistent
  U-Boot env on flash (full 256MB NAND scanned; both firmware copies hold
  only the compiled-in default env; RW(mtd3)=/nvram yaffs2 encrypted,
  LLAT/ID erased, PC=149-byte encrypted PersistentConfig).
- MBoot sets `dev=1` itself, likely from the signed-firmware certificate
  (debug vs application) - MBoot is fully PIC, decision code not yet pinned.
- `pcedit` (official PC partition editor) works via rootcmd: backup taken
  (`/nvram/tmp/pc.bak`, local `.amp/in/dev1-flash/pc.bak`); arbitrary keys
  CAN be added, but the key that gates rokudevmode (if any) is unknown.
- Runtime /proc/cmdline spoof is useless: all dev=1 consumers run at boot.
- Recommendation: skip dev=1. Build the self-contained chain instead: replace
  the drop blob's reverse-connect-to-PC (<pc-ip>:4466) with a local
  flow - copy busybox from persistent /nvram/appstore to /tmp/own and exec
  the payload script (patchonly equivalent) on-device. Then every
  boot+channel-launch re-roots with zero PC and zero DNS. Requires: new
  static-ARM drop ELF (clang cross toolchain proven), updated page, one
  re-plant into the webview cache.
- Raw dumps from this investigation: `.amp/in/dev1-flash/` (mtd0 Boot 1.5MB,
  mtd4 LLAT, mtd5 PC, mtd6 ID, mtd1-head 67MB Active, mtd3-head 132MB RW,
  mtd7-head 154MB, default-env extracts). PC workdir dumps live in
  /tmp/roku-poc (mboot-region.bin etc.).

## 2026-12-24 addendum 2 (~03:40): MBoot patching ruled out

User asked whether MBoot itself could be patched since we have root. Answer:
no. mtd0 layout fully mapped (see NOTES.md "MBoot patch feasibility"): CIS/PARM
(dup, PARM encrypted), LDR0 x2 (plaintext 40KB AArch64 first stage), BIN0 x2
(encrypted 256KB = the LIVE MBoot, 684KB unpacked per header). LDR0
authenticates BIN0 against OTP/efuse ("app auth failed", "bump dynasty in
otp" - anti-rollback). The plaintext MBoot inside the Active partition is a
signed update payload (imgARMcC 256B headers: SHA-1 + 128-byte signature).
Conclusion: hardware secure boot is intact on this unit; Linux root does not
reach the bootloader. The self-contained webview-cache chain remains the
persistence path. Full mtd0 dump + notes in .amp/in/dev1-flash/.

## 2026-12-24 addendum 3 (~12:30): webview-cache theory dead; gated package is the path

Corrections and state (details in NOTES.md, sections "Webview cache
persistence debunked" and "Package validation rule learned from the 03:55
breakage"):

- The W7 "webview cache restores the console page across reboots" conclusion
  is WRONG: every launch fetches /tap/sounds fresh; the seq continuation was
  the page adopting the server counter via /__cmd?top=1. There is NO
  persistent webview HTTP cache (webhost has no cache fds; cachefs
  persist-dirs don't exist). The DNS hijack is needed for every stock-package
  page load. On-device persistence must come from the gated package.
- Local webview stores found: localStorage backs to
  /nvram/plugin_locale_storage/<devid>/...localstorage, cookies to
  /nvram/plugin_cookies/<devid>/, persist: to the ext2
  /nvram/plugin_persist/<devid> image (all served by ZipMountServer, all
  persistent).
- Validation rule: mount validation compares package TLV checksums to
  unloaded.txt's checksum line, which holds pkg_checksum256 (stock
  0d481419...), NOT the zip file sha256. Gated builds keep the stock TLV
  checksum, so unloaded.txt must stay untouched when swapping zips. Editing
  it caused the "could not be reinstalled from network" loop (fixed by
  restoring zip/unloaded/desc_cache/flag; channel verified healthy).
- RPak HMAC key boot-stable (offline MAC verify MATCH post-reboot).
- Recovery path when 581836 is broken: launch iPlayer (11703) -> hijack
  serves the console page at /tap/iplayer -> chain re-roots.
- /nvram/incoming/dev.zip + devlib.zip are re-processed by ZipMountServer at
  every boot WITHOUT dev=1 (fds open post-boot, metadata rewritten at boot).
  Dev slots aren't catalog-synced but can't run webkit apps.

Current device state (12:30): stock 581836 restored and healthy; root alive
via rootcmd :18080 (re-established twice today via iPlayer + hijack chain).
persist:/poc_local REMOVED (disarmed). desc_cache restored from .orig.

Next step (the corrected gated test): stage gated5 zip + arm poc_local
(printf 1, no newline) + leave unloaded.txt and desc_cache ALONE -> reboot ->
launch 581836 once -> success marker is NO /tap/sounds fetch plus the local
page's beacons; failure mode is the hijack page again (fallback intact, then
inspect what reverted the zip via the chain).

## Addendum 4 (2026-12-24 ~12:05) - decisive gated test in flight

Root cause of the failed re-roots found and fixed: mali_tbl_5566.elf had the OLD PC IP
baked at 0x1308/0x130c (see NOTES "Root chain fix"). dnslog.py now uses DoH over 443
so the hijack can stay on while everything else keeps internet.

STAGED (all verified via rootcmd before the 12:00:50 reboot):
- /nvram/plugins/581836.zip = gated5 (sha cde9dc42..., md5 545055fe)
- /nvram/desc_cache.json.gz = desc6.gz (md5 acb2945c), record id 581836 sha cde9dc42
  + sz 1146880 - exactly the installed zip, so the sync's desc-hash-vs-plugin-hash
  check should pass and keep the gated zip
- unloaded.txt UNTOUCHED (checksum 0d481419, channelSize 1146880)
- persist:/poc_local armed (reads "1")
- fw.plugins.syncall.always-fail=1 set via ConfigService -so and read back

This reboot answers three questions at once:
1. does always-fail survive a reboot (-lo after boot), i.e. is the W7 "wiped at
   reboot" observation wrong or key-specific;
2. does the boot sync keep the gated zip (sha check post-boot);
3. does the channel load the LOCAL page (expect: NO /tap/sounds fetch in site.log,
   /pocbeacon beacon arrives instead) - i.e. re-rooting without the DNS hijack.

If the zip survives: the win condition is met - after any reboot, launching BBC
Sounds serves the console page from the device itself (pkg:/html/poc.html via the
persist flag), and the exploit chain re-roots without any external server. If the
zip is reverted, check always-fail first; if it did not persist, the desc-cache match
alone must hold (re-staged identical), and the next lever is nvramonly-list +
always-fail re-set after each boot via the (now reliable) root chain.

## Addendum 5 (2026-12-24 ~12:30) - freeze attempts and what survived

See NOTES "Gated-package freeze: empirical results". Summary: record matching does
not stop the boot sync; perms do not stop it (sync runs as root; yaffs2 has no
immutable bit); always-fail=1 DOES stop it but -so overrides die at reboot;
linkdbedit writes to system.conf.persist.db persist in the file but are not adopted
at boot (MigrationChecksum suspected gate).

Device state now: stock zip (boot sync reverted again), poc_local STILL armed,
persist db contains always-fail=1 + PersistentPluginIds incl. 581836 (not adopted),
rootcmd :18080 up (re-rooted 3x today with the patched mtbl; chain is reliable).
desc7.gz (cv matched to live catalog) on the PC at /tmp/inspect/desc7.gz.

Next: the MigrationChecksum RE (subagent TU-035KF2kRi9UGXkJyugwLyV, notes will land
in /tmp/mig-re/notes.md). If cracked: recompute checksum after linkdbedit edits ->
reboot -> -lo shows always-fail -> boot sync exits early forever -> stage gated zip
+ poc_local once -> the channel serves the local console page from pkg:/ after any
reboot and re-rooting needs no DNS hijack at all.
Fallback if the checksum path fails: find any other boot-time source of overrides;
or revisit "make the re-download fail" (on-device block) knowing the writer is root.

## 2026-12-24 evening session - state

- IPs: PC <pc-ip>, stick <device-ip> (hotspot <hotspot-ssid>). dnslog.py +
  site.py + webview server.py + root_patch.py all still running from the 15:02
  setup; the iPlayer re-root chain works after every reboot (queue runAll to
  127.0.0.1:3002 BEFORE launching 11703).
- Developer/Installer=true is SET in /nvram/system.conf.db (persistent). It is
  NOT enough: verified reboot showed no mongoose/thttpd on :80 - the boot-time
  dev-installer start is gated elsewhere (likely compiled out on this brand).
  /bin/thttpd does not exist at all; the S80servers thttpd branch is dead code.
- Dev-installer surface exists and works when mongoose is started manually
  (/www/bin/mongoose, mongoose 3.7): digest auth realm "Roku", user rokudev,
  password rokudev (/nvram/mongoose/.htpasswd). A dev key is already registered
  in /nvram/incoming (devkey+devid from earlier sessions).
- Boot-hook leads audited and parked: S20 backdoor_manifest import (config
  only, setup-drop risk), S21 CPCompiler (reads /tmp, root-to-root), /custom
  partition (factory PQ/AQ, authenticated, not writable). All written to
  NOTES.md "Dev installer / mongoose investigation" section.
- User directive: stop polishing the dev-installer path; persistence must come
  from somewhere else. Root was re-established twice this session via the chain.

## Session 2026-12-24 evening: RPak forging CRACKED; reboot test staged

Goal unchanged: persistence without DNS hijack. User direction this session:
"look into partitions and that maybe we can make them writable". That
question is now answered: NO partition writes needed - the whole PakV 3.0
package format (incl. the Merkle MAC) is forged offline with the known RPak
shm key <redacted-hmac-key>. Full format, validator flow, and
proofs are in NOTES.md ("RPak PakV 3.0 package format: FULLY CRACKED").
Forger: .amp/in/build_pak.py (round-trips both stock device zips
byte-identically). On-device authmount -f rpakv3 of the forged gated7
package SUCCEEDED (first modified package ever to mount) and shows our
html/poc.html in the mount.

Only missing piece in all previous gated builds was the 32-byte header MAC
(build_pkg2.py had the tree right). gated7 = gated5 + MAC recompute.

Staged right now on device (<device-ip>, PC <pc-ip>):
- /nvram/plugins/581836.zip = forged gated7 (valid MAC, our content)
- /nvram/desc_cache.json.gz = desc9 with sha256/sz matching gated7
  (desc_cache.json.gz did not exist before; sync had deleted it)
- poc_local=1 armed in 0883cae7 persist image
NEXT STEP: reboot the stick, then via exploit chain root + rootcmd check
(1) /nvram/plugins/581836.zip md5 == b85c8793cbab73c36b1f03b38132297c,
(2) /nvram/desc_cache.json.gz md5 == cab41ec28c2477e3c37829eb385105c3,
(3) launch BBC Sounds WITHOUT the DNS hijack (PC dnslog can stay off) and
see whether the channel loads our page (beacon to http://<pc-ip>/...,
or /tap/sounds fetch absent). If the zip survives but the launch still hits
the live catalog, next investigation is the launch-time reinstall trigger
(libUILib PluginAttributes::getLocation scope table 0x42087aa0 was the last
lead in W14).

rootcmd operational notes (see NOTES.md): single-quote URLs, use the
POST-script pattern for anything with ':' or complex args, nc for file
transfer (PC python sender/receiver scripts in /tmp/send4444.py,
/tmp/recv4444.py pattern). IP changes when the phone hotspot renumbers -
update mali_tbl_5566.elf offsets 0x1308/0x130c + config.jsonc pcIp if so
(see .amp/in patch flow from W12).

## Session 2026-12-24 evening: dynamic IP + drop-port migration (IN PROGRESS)

PC IP is now fully dynamic (see NOTES.md "Dynamic IP"): config pcIp="" = auto
(SSDP finds the device, UDP-connect trick gives the PC IP). root_patch.py
patches the mali ELF callback IP in memory each run and writes
/nvram/tmp/pc_ip on device; patchonly.sh falls back to that file, then to
resolv.conf. NEW tool: webview/tools/build_pkg.py rebuilds+forges the whole
gated package from sqbuild/poc.tpl.html for the current network in one
command (outputs sqbuild/581836-gated.zip + desc-patched.gz).

The phone hotspot started blocking port 4466 after its reboot -> drop
listener moved to 4467 (config listeners.drop.port; 4467/8443/3000/5000/9000/
2325/5555/24466 verified open from the device, 4466 silently dropped).
NEEDS: PC services restarted so the new config/code is live:
  sudo bash ~/roku-poc/setup.sh restart <device-ip>

Evidence so far: gated7 (staged pre-reboot) SURVIVED the boot sync untouched
(zip md5 still b85c8793, desc cache deleted by sync, poc_local armed); BBC
Sounds launches and stays up. Post-reboot the drop shell never hit :4466
(hotspot block), which is what stalled the next steps.

STAGED on device now (needs re-stage of the 4467 build):
- /nvram/plugins/581836.zip = gated8 v1 (IP <pc-ip>, drop port 4466 -
  STALE, built before the port move; md5 5ae1800c)
- /nvram/desc_cache.json.gz = desc8 matching that zip
- /nvram/tmp/pc_ip = <pc-ip>; poc_local armed
NEW build waiting on PC: sqbuild/581836-gated.zip md5 e5e8fdf0 (port 4467)
+ desc-patched.gz md5 f51302c7. After services restart: re-root via chain,
POST-pull /tmp/pull8.sh pattern (http.server :4444 serving sqbuild) to
replace the staged zip+desc with the 4467 build, then reboot and verify:
(1) zip md5 e5e8fdf0 survives boot, (2) BBC Sounds launches our poc page,
(3) drop shell lands on PC:4467 (root_patch prints session), (4) with the
hijack OFF the page still runs (package page is self-contained).

rootcmd notes: query string is sh -c WITHOUT url-decode, no spaces (thttpd
drops); POST-script via ?cat>/tmp/s.sh + ?sh</tmp/s.sh; NEVER kill by
/proc/*/root/<global path> matching (killed half the system once).

## Session 2026-12-24 ~19:00: wrapper bug fixed, local branch PROVEN, reboot test next

- ROOT CAUSE of all "gated package shows stock UI" results: build_pkg.py never
  installed main-hooked.brs as source/main.brs. Fixed; rebuilt
  (sqbuild/581836-gated.zip md5 24119a7d, desc-patched.gz md5 8b8ab87c) and
  staged on device via rootcmd chunked binary POST (zip+desc verified on
  /nvram). poc_local still armed (= "1", verified in-session via /persist:).
- Launch test (hijack ON): Home + launch 581836 -> site.log had NO /tap/sounds
  and no console fetches; the LOCAL poc.html loaded from the mount and
  auto-dropped the shell -> ROOT shell on :5566. The on-device persistence
  mechanism (wrapper -> local page -> exploit) now works.
- NEXT (needs the user): `sudo kill $(cat /tmp/roku-poc/dns.pid)` (dnslog) to
  take the hijack down, then reboot the stick. Then: launch 581836 with NO
  hijack - expect drop shell on :4467 from the local page (root_patch is
  running with .amp/in/postboot-probe.sh which mknod-mounts mtdblock3 and
  md5s the zip/desc/pc_ip). Optional mirror check: cp the zip to
  /nvram/incoming/581836-mirror.zip while rootcmd is up, then after reboot
  `curl http://<device-ip>/www/incoming/581836-mirror.zip | md5sum`.
- If the boot sync reverts the zip again (desc mismatch handling), the next
  lever is the ServiceConfig.json injected flags or re-staging after boot -
  see NOTES "Gated-package freeze" sections.
- rootcmd is currently DOWN (store daemon dies across exploit sessions);
  bring it back with the iPlayer recovery path (launch 11703 -> queue runAll)
  with root_patch running patchonly.sh when main-namespace staging is needed.

## Session 2026-12-24 ~19:15: HIJACK-FREE PERSISTENCE PROVEN

- Rebooted with dnslog dead: the hooked 581836 package (md5 24119a7d) survived
  boot, poc_local still "1", and launching BBC Sounds loaded the LOCAL poc.html
  (no /tap/sounds fetch at all) which auto-dropped the shell -> root. No DNS
  hijack, no second device needed to re-root.
- Working end-to-end flow after any reboot (hijack optional, only needed the
  very first time to plant the package):
  1. PC: webview/tools/root_patch.py running (listens :4467 drop, :5566 root).
  2. Launch BBC Sounds (ECP /launch/581836, works with the web remote or ECP).
  3. Local page fires -> drop shell -> root shell -> script runs.
- Staging after IP changes: DEVICE_IP=<dev> python3 webview/tools/build_pkg.py
  (now installs the wrapper!), then rootcmd chunk upload
  (curl -X POST --data-binary @chunk "$RC?cat>/nvram/tmp/gated.zip", 256 KB
  chunks) + cp into /nvram/plugins + desc. rootcmd is brought up by the iPlayer
  recovery path (launch 11703 -> queue runAll) with root_patch running
  appstore/patchonly.sh; rootcmd keeps dying across exploit sessions, so stage
  promptly while it is up.
- desc_cache.json.gz is deleted by the boot sync every boot; the zip survives
  while the device cannot reach the catalog (its DNS points at the dead PC
  server). If real DNS returns, re-stage or the next boot may revert the zip.
- Useful probe idiom: read the real /nvram from the session root shell via
  /proc/1/root/nvram AFTER patch6 runs (see .amp/in/postboot-probe3.sh).
  /www/incoming is bind-mounted /nvram/incoming served on device :80 - a
  PC-readable mirror path for boot-survival checks (place the mirror while
  rootcmd is up).

## Stock-app restore: CLOSED (2026-12-24 ~23:00)

- User called it off ("js leave it lowk doesnt matter to restore it"). Do not
  reopen the dev-app route: it is structurally dead. devlib.zip is a DCL
  component library (never in the launcher); dev.zip installs need a developer
  auth token ("Auth token required to install dev channels on this device",
  sideloaded_signed_pkg_devids); and webkit apps exit ~0.8 s from any dev slot
  anyway (stock Sounds is webkit). Full write-up in NOTES.md
  "DEV-APP ROUTE CLOSED + second stock slot experiment".
- Harmless leftovers on device: /nvram/plugins/999001.zip + 999001.unloaded
  (byte-identical stock package), `999001` appended to PluginOrder in
  /nvram/system.conf.db, fw.channels.force-keep-list = "581836,999001" in
  ServiceConfig.json. Remove if ever needed; they changed nothing observable.
- Also learned and reusable: `PluginOrder` row = the plugin registry;
  `fw.channels.add-list` installs catalog channels by id;
  `fw.channels.force-keep-list` is why the gated exploit slot survives boots;
  desc_cache.json.gz at /nvram gets evicted at boot; log-tag strings in
  libUILib are table-indexed and cannot be xref'd.

## Current standing setup (unchanged)

- Device <device-ip>, PC <pc-ip> (phone hotspot "<hotspot-ssid>").
  Persistence: gated 581836 package (poc_local armed) survives hijack-free
  reboots; re-root = root_patch listeners on PC (4467 drop / 5566 root /
  2325 terminal) + `curl -X POST http://<device-ip>:8060/launch/581836`,
  wait 60-90 s, then rootcmd http://<device-ip>:18080/cgi-bin/rootcmd
  (store token <store-token>).
- DNS hijack: dnslog.py on PC (intercept ^www\.live\.bbctvapps\.co\.uk$,
  DoH upstream) + server.py; device DNS points at the PC.

## Config-driven cleanup (2026-12-24 late) - DONE, awaiting user test

- Everything PC-side now resolves through webview/tools/devnet.py (device:
  arg/env > config.jsonc device.ip > SSDP; PC: config pcIp > route-to-device
  > default route) and reads values through config.jsonc. setup.sh is the
  normal entry point: `sudo ./setup.sh [ip]` (start), stop, restart, status,
  dns, dns-stop.
- Stale hardcoded IPs removed this window: appstore/selector.sh, devsh.py,
  termsh.py (now devnet-resolved), patchonly.sh's <pc-ip> fallback
  constant (live fallbacks only: env > /nvram/tmp/pc_ip > resolv.conf),
  dnslog.py docstring IPs, setup.sh usage example.
- Config parsing is single-source: devnet.get()/devnet.load_jsonc use
  webview/tools/jsonc.py; devsh/termsh dropped their regex port parsers.
- Known: webview/public/sqbuild/patchonly.sh still carries the old constant
  but is an unreferenced artifact. Store token stays in scripts/handoff (the
  on-device store scripts cannot read config.jsonc).
- Verified: bash -n over all touched scripts, devsh/termsh/devnet resolve
  correctly (<device-ip> / <pc-ip> / 2325), selector.sh builds,
  ./setup.sh status works. User to run `sudo ./setup.sh <device-ip>` for the
  live test.

## Device returned to stock for testing (2026-12-24 ~23:30)

- 581836.zip = STOCK md5 8f19129b again; desc_cache.json.gz = stock record
  (md5 806d0cce, from the on-device .orig); poc_local removed. The gated
  exploit slot is GONE - re-rooting now needs the DNS hijack delivery path
  (harness page over /tap/sounds) like at the very start.
- To test stock: `sudo ./setup.sh dns-forward` (new command: plain DNS
  forwarder, no hijack), reboot the stick, launch Sounds -> official UI.
- To test the chain: `sudo ./setup.sh` (hijack + webview + site + listeners,
  launches 581836), then opening Sounds should drop the root shell again.
- root_patch listener (patchonly.sh arg) is still running on the PC; nothing
  serves :8898/local_on, so patchonly will NOT re-arm poc_local.

## root.js dynamic drop + proven post-stock root chain (2026-12-24 ~23:10)

- The stuck setup run was root.js's embedded drop ELF still carrying
  <pc-ip>:4466. root.js now reads pcIp + drop port from /__config at
  runtime (sync XHR) and computes its own movw/movt + SOCK2 words; nothing
  is baked in. console.js patchRootSource removed.
- Re-proven on the stock-restored device: ECP launch 581836 -> harness ->
  root.js -> drop :4467 -> root :5566 -> patchonly.sh (store daemon + terminal
  :2325, uid=0 via devsh.py) -> Home. setup.sh is unblocked; just re-run it.
- Quirk: root_patch's pc_ip publish no-ops pre-patch6 (sandbox has no
  /nvram); patchonly's resolv.conf fallback covers it.

## Store channel + setup.sh message fixes (2026-12-24 ~23:45)

- Store UI channel: store/setup.sh no longer claims success silently. It
  tries the live api/install POST, checks /query/apps for id="dev", and falls
  back to staging dev.zip + dev.zip.md5 + dev.zip.metadata.json into
  /nvram/incoming (plugin_install's exact format) for Application's boot-time
  consumer when no dev web server is on :80. Verified live via rootcmd; the
  staged files are in place - NEXT REBOOT should make the store channel
  appear in the launcher (patched session only; re-staged every root cycle).
- store/setup.sh prints the real device IP in the store UI URL (default-route
  iface via /proc/net/route + ifconfig), no more <device-ip> literal.
- setup.sh's last line: if the store daemon answers on :18080 it prints the
  rooted summary (store UI + terminal + re-root hint); the "point the device
  DNS" instruction only prints when the root cycle did not complete.
- Gotcha: do not run the full store/setup.sh standalone through rootcmd (it
  restarts the daemon under itself and the replacement may not bind; happened
  once, recovered via the chain). Full store setup belongs to patchonly.sh.
- Repo/device store copies are in sync (md5 c611ff7c). All changes still
  uncommitted.

## Install-time freeze root-caused and fixed (2026-12-25 ~20:20)

- Root cause of the watchdog reset at app close: both Mali exploits (mtbl,
  patch6) ended with a blocked repair_reader thread holding the kmalloc-96
  iovec object A while A was also the CPU-0 freelist head (A->next = 0).
  Closing the BBC Sounds app tears down the plugin sandbox -> SIGKILLs mtbl
  and patch6 -> the blocked readv's cleanup kfree(A) frees A again while it
  is the freelist head -> self-loop/cycle; the next kmalloc-96 follows a
  bogus pointer -> kernel oops -> watchdog reset (~50% of closes before).
- Fix in both exploit sources (~/webkit-analysis/tools/patch_kernel_mem.c
  and ~/webkit-analysis/shell/mali_tbl_5566.c): pre-open
  /proc/self/task/<rep_tid>/stat before any Mali activity (so the poll
  allocates nothing in kmalloc-96), and at repair time set go_rep=1, poll
  the thread until it is blocked in readv ('S'), then msgsnd() a 72-byte
  SysV message (msg_msg = 0x18 header + 72 = kmalloc-96) to pop A off the
  freelist.  The freelist becomes empty; when the sandbox kills the process,
  the readv cleanup kfree(A) returns A to the freelist exactly once.  The
  msg_msg stays in its private queue (inert).  The old failing-readv repair
  was removed (g_fail/iov_fail dropped).
- webview/tools/build_pkg.py: patch_mtbl_local now finds the literal-pool
  pair (0xbe150002, 0x0100000a) and patches the IP word to 0x0100007f
  (127.0.0.1); the old movw/movt fixed-offset path is kept as fallback.
- Persistent chain markers (diagnostics, kept): launcher/patchonly/patch6/
  mtbl append to the plugin's persist:/chain.step; the launcher rotates the
  previous run to chain.prev.step at start.  Survives a watchdog reset; read
  with rootcmd: cat /tmp/plugin/*/persist:/chain.step.
- Verified on device with fresh-boot chain_test cycles (final package
  md5 d64cfd0c067e9fc2270505c4c1db6c87, desc 1593a992de20561ab4c4f1ca8f9c695b):
  21/21 chains that started reached patch6 handoff + setup + install
  attempt 1 ("Install Success.", Gizzy Store mounted), both logs show
  "HANDOFF ... blk", kmsg has no oops, and the install's ECP Home close
  survives.  Pre-fix the close froze ~50%.
- Remaining non-chain flakes: (1) the NOW boot app's frozen home screen can
  escalate to a watchdog reset before the chain starts (no launcher markers;
  dmesg "send core due to watchdog_reset") - user said leave it; (2) the
  webkit ROP occasionally fails -> poc.html navigates to the stock URL, the
  app closes on its own, device stays alive (no launcher markers; relaunch
  581836).  The old 6s post-reboot sleep in chain_test/close_test could also
  launch into the shutdown; chain_test now waits for the device to go down.
- Repo changes (exploit ELFs, launcher, patchonly, build_pkg, chain_test)
  remain uncommitted.

## Gizzy Store: delete installed apps + self-update (2026-12-25 ~20:45)

- appstore/store/www/cgi-bin/api:
  - dev_post helper factors the plugin_install Digest POST (nc/curl) used by
    install/install_lib/DeleteLib/Install.
  - delete removes the library package + icon + saved snapshot; if it is the
    devlib app (devlib.name) it closes it (ECP Home if foreground) and
    uninstalls the slot via plugin_install mysubmit=DeleteLib, then clears
    devlib.name; refuses the active dev-slot package; releases donor slots.
  - new selfupdate (raw zip POST): store bundle (store.sh + www/cgi-bin/api +
    www/index.html, i.e. appstore/deploy.sh's store.zip) is unpacked and
    copied atomically over /nvram/appstore and /tmp/appstore (persistent
    dirs untouched), then the daemon restarts after the response; store
    channel zip (manifest title=Gizzy Store) replaces library/gizzy-store.zip
    and installs it into dev via plugin_install Install.
  - status reports store_version (STORE_VERSION=2026-12-25.1).
  - upload rejects store bundles ("upload it under Update store").
- web UI: "Update store" section (store.zip or gizzy-store.zip), STORE badge
  for the active package (Delete hidden), "installed" badge for the devlib
  app, Delete confirm mentions uninstall; fixed pollTimer TDZ so the status
  line updates when unlocking via ?t=/localStorage.
- selector (TV store channel, build 30): Info/options opens "OK: delete X
  from the store (uninstalls it)" confirm; Select/OK is consumed by the
  focused LabelList and arrives as itemSelected, so the confirm is handled
  in onSelected (Back cancels); list refreshes after delete; hint says Info
  delete.
- Verified on device: delete demo.zip (installed in devlib) -> uninstalled
  true, launch/devlib 404, devlib.name gone, active store untouched; delete
  non-installed test-app -> uninstalled false; delete gizzy-store refused;
  selfupdate store bundle (bumped version 2026-12-25.2) -> status reports .2
  after restart, /nvram + /tmp api md5 match, restored .1; selfupdate
  gizzy-store.zip -> dev_status Install Success., build 1.0.30 active,
  library md5 matches; TV Info+Select deleted hello-world.zip (re-uploaded
  from backup); store bundle via upload and non-store zip via selfupdate
  rejected. Device has the final store files + gizzy-store.zip (build 30) +
  hello-world.zip restored; library 4 packages.

## Keep the exploit's /nvram footprint small (2026-12-25 ~20:58)

- Found: /nvram was 80% full (stock channel packages in /nvram/plugins = 84 MB);
  our own footprint was /nvram/appstore 5.6 MB plus an unbounded kmsg.log
  (283 KB after 15 min: the kmsg logger kept running after the chain) and
  orphaned appstore data/backups/icons (1.4 MB data, 1.2 MB donor backups).
- appstore/store/kmsglog.sh (new): bounded kernel-log capture; rotates
  kmsg.log -> kmsg.log.1 at KMSG_MAX (512 KB) and stops after KMSG_SECS
  (300 s) via a sleep watchdog even when no messages arrive.  setup.sh runs
  it instead of `cat /dev/kmsg > kmsg.log` when present.
- appstore/store/setup.sh:
  - prune_store runs on every chain: removes icons/data for packages no
    longer in the library, donor backups (orig.zip/.unloaded.orig/.zip) and
    slots/*.dir for unassigned slots, kmsg.log.1, switch.status.
  - space probe uses statfs (`stat -f -c '%f %S' "$NVRAM"`), not df (the
    sandbox mount table lacks the real /nvram); logs `space: NKB free`.  If
    below 20 MB, drops snapshots/icons/logs and re-checks.
  - the static busybox is no longer persisted in /nvram/appstore/bin (saves
    1.8 MB): the chain's /tmp/own/busybox is copied straight to
    /tmp/appstore/bin/busybox (with a copy-out guard if the fallback inside
    /tmp/appstore is the only one).
  - slotwatch/appwatch pidfiles moved to /nvram/appstore/run (the runtime
    dir is wiped every cycle, which used to leave duplicate watchers);
    kill_pidfile checks /proc/<pid>/cmdline before killing, so stale pidfiles
    from before a reboot cannot kill unrelated processes (kmsg, hbmon too).
- appstore/store/appwatch.sh: appwatch.log capped at 64 KB (tail 100 lines);
  keeps last 2 snapshots per app (was 3); skips snapshotting packages no
  longer in the library.
- Verified on device after reboot + chain: steps.log `space: 30352KB free`,
  appstore 5.6 MB -> 827 KB (bin 5K, data empty, backup 80K, icons empty,
  run 262K), /nvram free 24.7 MB -> 30.3 MB (API 29.5 MB), store reinstalled
  attempt 1 "Install Success.", one kmsglog (+300s watchdog), one hbmon, one
  slotwatch, one appwatch.  kmsglog standalone test with MAX=20000 SECS=5
  rotated at 20 KB and exited.
- Old experiment leftovers removed at the user's request (2026-12-25 ~21:00):
  /nvram/plugins/999001.zip + 999001.unloaded (1.1 MB), /nvram/poc-backup
  (2.2 MB stock backups), /nvram/appstore/backup/db (80 KB), /nvram/appstore/tools
  (old dbswap files), dbswap.log/feed.log, /nvram/chk.sh, chk.out, st.sh,
  empty /nvram/testx.  /nvram free went 30.2 MB -> 33.9 MB; /nvram/appstore
  is 618 KB.  The 999001 PluginOrder / force-keep-list strings in
  system.conf.db were left alone (tiny, and editing the db risks the boot).
- TV store channel delete fixes (2026-12-25 ~21:08), selector build 34 +
  store 2026-12-25.4 deployed via selfupdate:
  - Info delete menu: OK deletes the app (`delete`), Left/Right toggles to
    delete saved data only (`delete_data`), Back cancels.  Verified on device:
    Info->Right->Select logged op_delete_data, dd_done_1; Info->Select logged
    op_delete_app, del_result_set, del_done and removed the package.
  - Root cause of the stuck "Deleting ... from the store...": the channel's
    `roUrlTransfer.PostFromString` calls did not return against the store's
    busybox httpd, blocking the main thread.  Every TV API call is GET now;
    `launch_channel?id=<id>` was added server-side because ECP /launch needs
    POST.  The channel only sets a failure message when the JSON says so.
  - `delete_data` returned invalid JSON (`"started":"delete "pkg""`); fixed to
    `{"ok":true,"started":"delete pkg"}` so ParseJson succeeds.
  - `dlog("dd_done_" + stri(okdata))` threw BrightScript Type Mismatch
    (`stri()` rejects Boolean) and killed the main thread right after a
    successful delete-data; replaced with dd_done_1 / dd_done_0 branches.
  - Verified: both flows complete, list refreshes, Back exits to Home, Roku
    console (port 8085) shows no runtime errors.
- Live library refresh in the TV channel (selector build 35, 2026-12-25
  ~21:23): Main's 300 ms loop polls `/cgi-bin/api/apps` every ~3 s via
  `pollApps()` and compares `appsSig()` (name/size/icon/active/slot/title;
  ignores free space).  Only a changed listing calls `loadEntries()` (icons
  re-warmed) and sets `entriesJson`; unchanged polls leave the list and focus
  alone.  Verified polling requests arriving every ~3 s (temporary device-side
  logging, removed afterwards) and the user confirmed apps uploaded/deleted
  from the web UI appear/disappear live without relaunching the channel.
  Device library after cleanup: gizzy-store.zip + playlet.zip; test uploads
  (live-test.zip, live-test2.zip) deleted.
- Delete-saved-data now actually clears a logged-in devlib app (store
  2026-12-25.5, reghelper build 4, 2026-12-25 ~21:31):
  - Root cause: reghelper.zip had been removed from the library, so
    switchapp.sh's run_helper returned early and the live devlib registry was
    never cleared; reghelper clear also only deleted keys listed in a saved
    snapshot (none existed).
  - reghelper is now bundled at store/tools/reghelper.zip (built by
    appstore/reghelper.sh) and installed into devlib via loopback
    `helper_install`, not the library. `clear` wipes every section of the
    devlib registry; restore/clear markers use GET (save still POSTs the dump).
  - delete_data only runs the helper when devlib.name matches the app; after
    the helper closes the store channel, switchapp.sh relaunches it if it was
    foreground (`was_dev`).
  - Verified on device with Playlet: Info->Right->Select logged
    switch_delete_playlet.zip then switch_deleted; /nvram/reg/<devlib hash>
    files were removed; devlib.name cleared; store came back automatically.
    Relaunching Playlet recreated a fresh registry (logged out). Switch
    away/back verified save (registry.json 1886 B) and restore; non-installed
    delete_data stays fast and leaves the live registry alone.
- Tried both faster-delete and per-app-id ideas (2026-12-25 ~21:42), store
  2026-12-25.8:
  - Direct root file wipe of /nvram/reg/<devlib hash>.* does NOT work: the
    registry service keeps the devlib registry in memory and rewrote the old
    Playlet session (timestamp 1798234143) when the app relaunched.  The
    roRegistry helper is required to clear it.
  - Kept the safe speedups: reghelper wait(2000)->wait(300), wait_job polls
    with busybox usleep (fractional `sleep 0.2` returns immediately on this
    busybox!), /tmp/appstore/run/helper.installed marker skips reinstalling
    the helper when devlib already holds it (switchapp.sh now defines RT;
    without it the marker check looked at /run and run_helper returned early
    without launching the helper), post-helper wait 3s -> 0.5s.  Measured
    delete-data: store closes ~0.9s, deleted at ~6.8s, store back at ~7.4s
    (was ~11s); registry cleared, store auto-relaunched.
  - Donor-slot per-app ids tested with donor 12564 (Webcam One, no zip) +
    hello-world as donor-test.zip: slot_install copied the zip and launched
    12564, but Roku rejected the dev package for that production channel id
    and re-downloaded/launched the official Webcam One (12564.zip 1130496 B
    PakV 3.0).  Released the slot, deleted the re-downloaded zip and SLOTS,
    removed donor-test.zip; Webcam One back to unloaded, TV on Gizzy Store.
    Dev zips lack PakV/TLV checksum metadata, so donor slots need either a
    production-format package with matching unloaded.txt checksum+MAC or a
    PluginMounter patch; synthetic id 999001 was never launchable/listed.
    Per-app data stays snapshot-based in the single devlib slot.
- Registry isolation between devlib apps (store 2026-12-25.11, reghelper
  build 5, 2026-12-25 ~21:50):
  - Holes fixed: a target app with no snapshot inherited the previous app's
    live devlib registry; reghelper restore only touched sections present in
    the snapshot, leaving other sections readable.  Now restore wipes every
    section first then writes the snapshot (if any), and switch_app always
    restores the target before install_lib+launch (except cur == target).
  - registry.clean marker (/nvram/appstore/run/registry.clean): set after a
    successful clear or snapshot-less restore, removed by save/restore-with-
    snapshot/install_lib.  Skips the wipe only when the registry is known
    empty and the target has no snapshot (fast open after delete-data).
  - run_helper returns 1 if the helper never reports; switch_app aborts with
    save_failed/restore_failed instead of launching the target with stale
    data, and puts cur back into devlib on restore failure.
  - helper.installed marker now stores the helper zip's md5 (was an empty
    touch): a store update with a newer reghelper reinstalls it (old build 4
    restore returned without reporting on a missing snapshot, causing a
    40 s restore_failed after the store update).
  - Raw `install` API now refuses non-store packages (title != Gizzy Store);
    web UI Open calls switch_app for library apps, Launch calls launch_lib
    when a.lib.  Verified: switch playlet -> app-b saved playlet snapshot
    (1884 B, Playlet section), wiped registry (no /nvram/reg/6c5b* files
    while hello-world ran), switch back saved app-b as {"sections":{}} and
    restored playlet (registry file back, Playlet foreground).  delete_data
    on a non-installed app stays fast (2 s) and leaves the registry alone.
- Store daemon lockdown (store 2026-12-25.12, 2026-12-25 ~21:53):
  - Removed the web-exposed root shell: `/cgi-bin/rootcmd` ran
    `busybox sh -c "$QUERY_STRING"` as root with NO auth (worked from the LAN
    and from any local app), and `/cgi-bin/pocarm` exposed pocarm.sh.  Both
    CGIs deleted from /nvram/appstore/www/cgi-bin and /tmp/appstore/www/cgi-bin
    (now 404); setup.sh deletes them on every chain and patchonly.sh no longer
    creates them.  The on-device 581836 package still embeds the old
    patchonly.sh, but the updated setup.sh runs right after and removes the
    CGIs before the old copy loop (which checks -f) can restore them; rebuild
    the package later to drop the old code.  pocarm.sh stays as an internal
    root script only (no CGI).  rc.py no longer works (it used rootcmd).
  - API auth gate no longer trusts all loopback: allowlist for the TV channel
    + helper only (apps, icon, pin, log, switch_status, switch_app, delete,
    delete_data, launch, launch_lib, launch_channel, helper_job,
    helper_snapshot, helper_report).  upload/selfupdate/install/install_lib/
    helper_install/helper_job_set/slots/status/uilog now need the persistent
    token even from loopback; switchapp.sh and install_store.sh pass
    t=$(cat /nvram/appstore/token).  PIN is accepted only for non-loopback
    clients (setting a PIN from loopback then reusing it as a token fails).
  - helper_snapshot/helper_report are bound to the app in the active
    helper.job (mismatch -> "snapshot not available"/"job mismatch"), so a
    local app cannot browse or overwrite other apps' snapshots.
  - Verified: LAN no token -> unauthorized; token -> ok; LAN PIN -> ok;
    loopback no token: apps ok, status/install_lib/helper_install/
    helper_job_set/upload -> unauthorized, loopback PIN -> unauthorized,
    helper_snapshot/report without job or wrong app -> denied.  TV channel
    switch via ECP Select worked (loopback switch_app, helper save+restore
    with token and job binding); switch back + delete test app ok.  Device
    left with playlet.zip foreground, library gizzy-store.zip + playlet.zip.
- Cleanup audit + prune (store 2026-12-25.13, 2026-12-25 ~21:57):
  - Device: appwatch.sh stopped creating data/<app>/snap-*.tar (unused
    read-only copies of /nvram/reg + plugin_persist, 2 x 326 KB per app); it
    keeps only the transition log.  New token-protected `prune` API action
    deletes data/*/snap-*.tar + kmsg.log.1 + switch.status; setup.sh prune_store
    also drops snap-*.tar each chain.  Ran prune with the token: freed 655 KB
    (/nvram free 30,769,152 -> 31,424,512 bytes).  Library = gizzy-store.zip +
    playlet.zip, no slots; no root shell to inspect further.
  - Workspace: removed 175 MB of duplicate/scratch from .amp/in (rt.img +
    rt-root duplicate ~/backups/poc-20261224-rootfs; Application.bin /
    APIBroker.bin / mongoose.bin duplicates of rt-root binaries; 581836.zip
    duplicate of tracked sqbuild/581836-stock.zip; p58*.b64 transfers;
    sqbuild-scratch; runs; kstack b64 duplicates; __pycache__).  .amp 179 MB
    -> 3.8 MB.  Kept dev1-flash, kstack binaries, backup-repair, artifacts,
    RE tools and current sqbuild outputs.
- Logs prune + ./setup.sh end-to-end wiring (store 2026-12-25.15):
  - `prune` API and setup.sh prune_store now delete `run/*.prev.log`,
    `kmsg.log.1`, `switch.status` and trim any `run/*.log` (and
    /tmp/appstore/run/ui.log) over 64 KB to the last 64 KB.  Ran prune on
    device: /nvram free 31,547,392 bytes (~30.1 MiB).
  - appstore/deploy.sh (called by PC ./setup.sh when setup.installAppstore is
    true) now rebuilds store/tools/reghelper.zip and builds the selector
    channel into the bundle as tools/gizzy-store.zip (deterministic dir
    timestamps; BUNDLE_ONLY=1 builds without running the chain).  Device
    setup.sh syncs tools/gizzy-store.zip into library/gizzy-store.zip and
    removes the bundle copy; selfupdate store-bundle path does the same.
    install_store.sh then installs the channel into the dev slot, so a fresh
    device gets daemon + helper + TV channel from one ./setup.sh.
  - setup.sh fills missing store.conf keys (PORT/MAX_UPLOAD/BLOCK_UPDATES)
    without overwriting existing values; config.jsonc already has
    installAppstore=true, device.ip=<device-ip>, launchApp=581836.
  - Verified: BUNDLE_ONLY deploy bundle contains tools/gizzy-store.zip
    (selector build 35) + tools/reghelper.zip + updated setup.sh/api;
    selfupdate to 2026-12-25.15 synced library and removed the tools copy;
    prune ok; library still gizzy-store.zip + playlet.zip, Playlet foreground.
- Autostart app configurable, off by default (2026-12-25 ~22:05):
  - `device.launchApp` in config.jsonc is now `""` (disabled) by default;
    set it to an app id (e.g. `"581836"`, the BBC Sounds root-exploit
    wrapper) to auto-launch that app over ECP after reboot.
  - Removed the hardcoded 581836 fallbacks: appstore/restore.sh uses the
    config value only and, when empty, prints "open the target app on the TV
    now" and waits longer for the dev bridge; setup.sh says the same;
    webview/tools/console-watch.sh requires an app id argument.
    root_patch.py already treated an empty launchApp as off (no console watch
    / relaunch).  README and webview/README updated.

## PC-driven ./setup.sh fixed + persistence staged again (2026-12-25 ~22:45)

- PC-driven ./setup.sh on the reset (stock) device was failing mid-run:
  `patchonly.sh` ran the device `setup.sh` inside the BBC Sounds plugin
  sandbox, then the detached `install_store.sh` sent ECP Home to close the
  chain app before installing the dev channel -> the sandbox teardown removed
  `/tmp/own` and `/proc/1/root` -> `setup.sh`/`patchonly.sh` died with
  `/tmp/own/busybox: not found`, empty token, and the PC flow's external
  terminal upload desynced.
- Fix (repo, uncommitted):
  - appstore/patchonly.sh: starts the device `setup.sh` detached in the real
    root namespace + root cgroup (`chroot /proc/1/root`), copies busybox to
    `/proc/1/root/tmp/own/busybox`, opens the setup log on fd 3, waits with the
    shell builtin, prints the full log even after the sandbox disappears, and
    reports `=== SANDBOX-GONE`; skips the old in-sandbox tail when gone.
  - appstore/store/setup.sh: prints `== store UI: ... token: ...` right after
    the daemon starts (before the dev install closes the app) and again at
    the end (`print_store_url`).
  - webview/tools/root_patch.py: captures the script output and returns
    cleanly on `=== SANDBOX-GONE` (or a closed root shell) instead of running
    the in-sandbox external terminal/home steps; logs a fallback RECON-DONE
    marker if the shell died before its marker.
  - setup.sh: final summary pulls the store token from the newest
    /tmp/restore.*/root.log, omits the external-terminal hint when the sandbox
    closed, and prints the persistence hint when the gated package was staged.
  - appstore/restore.sh: tails 40 log lines; uploads STORE_GATED /
    STORE_DESC extras when set.
- Persistence: the device reset had restored stock 581836 + desc-orig and
  removed `poc_local`, and the PC deploy did not re-stage the gated package,
  so after the next reboot BBC Sounds was stock and nothing re-rooted.
  - appstore/deploy.sh now rebuilds the gated 581836 package with the current
    payloads + patchonly.sh via `webview/tools/build_pkg.py` (needs
    `.amp/in/build_pak.py`; falls back to the last build if missing) and
    uploads `581836-gated.zip` + `desc-patched.gz` as extras.
  - appstore/patchonly.sh stages `/nvram/plugins/581836.zip` +
    `/nvram/desc_cache.json.gz` and runs `pocarm.sh arm` (`persist:/poc_local`
    = "1") when `/tmp/own/581836-gated.zip` is present.
  - Rebuilt package: md5 15e0d6639ba82dcdae2468c730870074 (payload 1,097,728
    <= 1,118,208; embeds the new patchonly.sh); desc-patched record verified
    to match the zip sha256/sz.  Both are gitignored sqbuild outputs.
- Verified on device: `sudo ./setup.sh` (user-run) reached patch6 PATCH-OK,
  detached setup.sh started the daemon, printed
  `http://<device-ip>:18080/ token: <store-token>`,
  devweb bound :80, install attempt 1 returned
  `"ok":true ... "dev_status":"Install Success."` (Application Received 93885
  bytes), and the PC printed the rooted summary with the token.  No
  busybox/sandbox errors.  After the run the device rebooted (user observed);
  the dev slot was pruned at boot and BBC Sounds was stock (expected: this
  run predated the persistence staging change).  Next: re-run
  `sudo ./setup.sh` once to stage the gated package + desc + poc_local, reboot
  the NowTV, open BBC Sounds and verify the PC-free reroot (store daemon +
  TV channel restored without the PC).

## Boot auto-launch app config + stale store httpd fix (2026-12-25 ~23:00)

- User confirmed PC-driven setup.sh + persistence worked, then asked to
  explain two log lines and to control the device's boot auto-launch app
  (NOW 26614) from config.jsonc (nothing set -> no auto-launch).
- Log noise explained: `store: not running` / `store: listening ...` is the
  normal `store.sh restart` output; `ls: /proc/<pid>` and
  `devweb.sh: line 68: can't open /proc/<pid>/cmdline` are harmless /proc
  races while devweb scans for an old mongoose.  devweb.sh now iterates
  `/proc/[0-9]*` and puts `2>/dev/null` before the input redirect; setup.sh's
  kill_pidfile uses the same redirect order.
- Boot auto-launch: the setting is `fw.auto-launch-channel.id` in
  `/nvram/ServiceConfig.json` (was `26614` = NOW; NOT system.conf.db).
  - config.jsonc: new `device.bootApp` (default "" = clear the setting so
    nothing auto-launches; e.g. "581836" or "dev").
  - webview/tools/root_patch.py passes it to patchonly/setup.sh as
    `POC_BOOT_APP` (shlex-quoted; empty value still passed).
  - appstore/store/setup.sh applies it to ServiceConfig.json with busybox awk
    (replace or insert the flat key, preserving the exact compact sorted
    JSON without trailing newline), echoes `== boot auto-launch app: '...'`
    when it changes, and saves the value to `/nvram/appstore/bootapp` so
    PC-free root cycles re-apply it.
  - Verified the awk edit against the device copy for "", "581836", "dev"
    and missing-key insert (byte-identical format, desc/configHash untouched).
  - Applied live via store selfupdate (bundle built 22:54) + PC-free chain:
    `/nvram/ServiceConfig.json` now has `fw.auto-launch-channel.id: ""`.
    (The chain's setup.log overwritten by a second chain, hence no echo in
    the final log; ServiceConfig mtime shows the first chain wrote it.)
- Stale store httpd found while testing: the selfupdate delayed restart and
  the following chain raced, leaving an old busybox httpd on :18080 whose
  cwd/docroot was deleted by setup.sh's `rm -rf /tmp/appstore`; it answered
  404 to every path (`store: failed to start ... httpd: bind: Address
  already in use` in /nvram/appstore/run/setup.log).  store.sh now has
  `kill_stale` (scans /proc/*/cmdline for `httpd ... 0.0.0.0:$PORT` and
  kills it) on both stop and start.  Device still runs the old store.sh
  until the next selfupdate; a reboot clears the stale httpd, then opening
  BBC Sounds reruns the PC-free chain (port free) and restores the store.
  Next: reboot -> check NOW no longer auto-launches -> open BBC Sounds ->
  selfupdate the new bundle (store.sh kill_stale) -> verify store API.
- Useful discovery: the devweb mongoose on device :80 (digest rokudev:
  rokudev) serves the /tmp/devroot chroot, which has /nvram and /tmp
  bind-mounted, so `curl --digest -u rokudev:rokudev
  http://<device>/nvram/...` can read device files (logs, setup.sh,
  ServiceConfig.json) from the PC when devweb is up.

## INCIDENT + safe reset tool (2026-12-25 ~23:15)

- User asked to reset the NowTV to normal so they could test setup.sh.
  The ad-hoc reset bundle restored stock 581836/desc-orig, cleaned the BBC
  Sounds persist image, wiped store/dev leftovers, **removed
  /nvram/CSOverride.json**, restored ServiceConfig auto-launch, and called
  `busybox reboot -f`.  The device came back in guided setup / factory
  reset ("systemdb reset"), off the network; the user set it up again.
- Likely cause: removing CSOverride.json (its `fw.plugins.syncall.always-fail`
  override) let the boot-time plugin sync run on the mismatched/restored
  state, and a failed boot sync drops this firmware into guided setup;
  `reboot -f` also skips init's clean unmount of /nvram.  (Previous reset
  kept CSOverride.json and used /sbin/reboot.)
- New repo tooling (safe reset):
  - appstore/reset.sh (PC): builds a one-shot selfupdate bundle (stock
    581836-stock.zip + desc-orig.gz + cleaned BBC Sounds persist image
    fetched via devweb mongoose and debugfs-stripped of poc_local/chain
    markers) and POSTs it to the store API using STORE_TOKEN or the newest
    /tmp/restore.*/root.log token.
  - appstore/reset-device.sh (device, runs as root): stops store daemon +
    watchers, restores the stock files, wipes appstore/incoming/dev*/
    tools/autostart/pc_ip and dev/devlib (627c*/6c5b*) registry/persist/
    cookies/locale, leaves /nvram/system.conf.db and /nvram/CSOverride.json
    untouched, syncs, and reboots via /sbin/reboot (never reboot -f).
  - Both syntax-checked; bundle logic mirrors the working one-off reset.
- Device state after user re-setup: stock, ECP enabled, BBC Sounds 581836 +
  iPlayer 11703 present, no dev slot, store down, uptime ~567s.  Ready for
  the next `sudo ./setup.sh` test.

## Factory-reset device support in setup.sh (2026-12-25 ~23:20)

- A factory reset clears Developer/Installer + Developer/Agree in
  /nvram/system.conf.db, which Application needs at startup to enable its
  dev-installer watcher (consume /nvram/incoming/dev.zip, write dev.status).
  The old reset kept those true; the new factory-reset device does not, so
  setup.sh would fail the store install without handling it.
- appstore/store/setup.sh (after store restart + print_store_url, before the
  watchers/devweb/install): checks `linkdbedit /nvram/system.conf.db -d` for
  `Developer/Installer=true` and `Developer/Agree=true`; if either is false it
  sets both (linkdbedit -s + ConfigService -so), touches
  /tmp/restart-application, restarts Application (TERM, sleep 2, KILL), waits
  for the new Application pid + ECP loopback, then re-runs patch6 on the new
  pid (`/tmp/own/patch6 <pid> 0x4174a 0x2501ead8 0x2500ead8`) to restore the
  hasPerm bypass (patch1) lost when Application restarted.  Log:
  $RUN/patch6.log, steps.log markers.
- appstore/patchonly.sh now also copies patch6 to the real root's
  /proc/1/root/tmp/own/patch6 (next to busybox) so setup.sh can re-run it,
  and streams setup.sh's log (0.2s usleep polling) while the sandbox is alive
  so the store URL/token reaches the PC before an Application restart kills
  the root shell; after the sandbox is gone it waits with the builtin and
  prints the remaining log from the open fd 3 (skipping streamed lines).
- Both scripts pass busybox sh -n; bundle build ok.  Next test: user runs
  `sudo ./setup.sh` on the re-setup stock device.

## Persisted-device chain: why it failed and the full fix set (2026-12-26 00:40)

Context: after the factory reset + re-setup, the device is in persisted state
(gated BBC Sounds 581836 + `persist:/poc_local=1`).  `sudo ./setup.sh` on the
PC hung at "== waiting for dev bridge", and the device's own PC-free chain
started the store daemon but never installed the dev channel.

### What was actually happening (verified live)

- PC side: the gated package serves the LOCAL `pkg:/html/poc.html` (because
  `persist:/poc_local=1`), never the PC web page, so the PC dev bridge
  (`jsrun` -> webview page) can never come up on a persisted device.  Nothing
  was wrong with the PC chain; it was waiting for a page that will never load.
- Device side (ECP + 0.2s port sampling + root exec via the store API):
  launch BBC Sounds -> launcher -> mtbl -> rshell -> patchonly -> patch6 ->
  setup.sh -> store daemon on :18080 comes up -> `install_store.sh` presses
  ECP Home -> app closes to Home -> the store's `plugin_install` POST goes to
  `127.0.0.1:80`, which was dead, so all 6 attempts fail (`nc: can't connect
  to remote host (127.0.0.1): Connection refused`).
- The dev-web mongoose on :80 never started.  `devweb.sh` output:
  `mount: mounting /nvram/mongoose on /tmp/devroot/mongoose failed: No such
  file or directory` then `Failed to start Mongoose. Cannot open
  /mongoose/.htpasswd: No such file or directory`.  The factory reset wipes
  `/nvram/mongoose` (the digest file); mongoose refuses to start without it.
- Second failure mode found while fixing: the store daemon was a STALE httpd
  answering 404 to everything.  `busybox httpd` ignores SIGTERM, so the
  `kill` calls in `store.sh`/`setup.sh` never killed it; `setup.sh` then
  `rm -rf /tmp/appstore` deleted its docroot, and the new httpd lost the bind
  ("httpd: bind: Address already in use").  Only `kill -9` works.
- Third failure mode: `busybox wget` (v1.35.0 static payload) does NOT support
  `-T`; passing `-T 2` makes it segfault (rc=139, "core dumped") and the
  process blocks in D state.  My first verify loop used `-T 2` and hung
  setup.sh in D state.
- Fourth: the PC-free launcher execs `mtbl` with `envp=0` (empty environment),
  so the chain's PATH is only busybox ash's fallback; scripts that call bare
  `chroot`/`setsid` (which live in /usr/sbin, /usr/bin) can miss them.  The
  PC-driven chain inherits the app sandbox's full environment, which is why
  this only broke PC-free.
- Fifth: setup.sh was started by patchonly in the chain app's session/pgid;
  when Application restarts (dev-installer flags) or the app closes, the
  sandbox teardown kills it before devweb/install_store.  `setsid` fixes it.

### Fixes (all in the repo files; deploy via store bundle + gated package)

- `appstore/store/devweb.sh`
  - creates `/nvram/mongoose/.htpasswd` when missing, with the digest line
    `rokudev:rokudev:<md5("rokudev:rokudev:rokudev")>`
    (`<htpasswd-digest>`), which is the user/realm/password the
    store API's `dev_post` uses; bind-mounts it (falls back to a copy).
  - starts mongoose via `$BB setsid` + `/bin/busybox chroot` (no PATH
    dependence), redirects the whole start to `/tmp/mg-dev.log` so errors land
    in setup.log, retries once if `:80` is not listening.
  - kills any old mongoose (including Application's stock dev-installer
    mongoose that boots on :80 when Developer flags are true) with `kill -9`.
  - exports `PATH=/bin:/usr/bin:/usr/sbin:/sbin`.
- `appstore/store/store.sh`
  - `kill_stale` and `stop` use `kill -9` (busybox httpd ignores SIGTERM).
- `appstore/store/setup.sh`
  - exports a full PATH.
  - store restart: kills any httpd on the store port (`kill -9`, pidfile and
    /proc cmdline scan), waits for the port to be free, recreates `/tmp/appstore`,
    runs `store.sh restart`, then verifies `http://127.0.0.1:18080/` with
    busybox wget (NO `-T`!) up to 10 tries and restarts once if needed.
  - dev-installer block: linkdbedit calls wrapped in `timeout 15`; flags are
    written before stopping Application and again after it is gone (so
    ConfigServer's exit flush cannot clobber them); Application is stopped
    with the `/tmp/restart-application` marker, waited on, then patch6 is
    re-applied to the new pid.  NOTE: the flags only enable Application's
    dev.zip watcher; they never start a web server - devweb.sh always starts
    our mongoose on :80.
  - ECP wget in the restart-wait loop also has no `-T`.
- `appstore/patchonly.sh`
  - exports a full PATH; launches the detached setup.sh with
    `$BB chroot /proc/1/root /bin/busybox setsid /bin/busybox sh -c ...`
    (own session + root cgroup) so it survives the app closing/Application
    restarting and can reach `=== RECON-DONE`.
- `webview/payloads/launcher.c` (+ rebuilt `launcher.elf`, 7360 bytes)
  - passes `PATH=/usr/sbin:/usr/bin:/bin:/sbin` as envp when exec'ing mtbl
    (was envp=0).
- `appstore/restore.sh` + `setup.sh` (PC)
  - when the dev bridge does not come up (5 tries), assume a persisted device:
    wait up to 150s for the device's devweb mongoose on :80 (digest
    rokudev:rokudev), read `/nvram/appstore/token`, print the store UI URL +
    token + setup.log/install.log tails, exit 0 instead of hanging.
  - the PC setup.sh summary pulls the token from devweb when there is no
    /tmp/restore.*/root.log and reports that the on-device chain ran.

### Verified end to end (device <device-ip>, token <store-token>)

- Store bundle pushed by selfupdate (store 200), gated package swapped on
  device (md5 491c649c72e3073b2f46d9e49ba91191, payload launcher 7360 bytes,
  patchonly has setsid+PATH; desc-patched matches).
- Fresh chain run (launch 581836 at 00:36:09): store 200 at 00:36:46, stock
  mongoose killed, devweb :80 200 at 00:36:50, install_store pressed Home at
  00:36:54, install.log: `attempt 1: {"ok":true,"output":"Application
  Received: 93885 bytes stored.","dev_status":"Install Success.",...}`,
  `== store UI channel installed (not launched) attempt=1`, setup.log ends
  with `=== RECON-DONE`, steps.log `installed attempt=1` + `setup done`.
- ECP `POST /launch/dev` -> 200, active-app id="dev" "Gizzy Store"; store API
  status `ok:true active_package:gizzy-store.zip pin_set:true`.
- Also verified once earlier with the pre-final bundle (00:33 run) and the
  TV store launch.
- One flaky run at 00:34:22 rebooted the device ~35s after launch (watchdog)
  and the retry at 00:36:09 was clean; if a chain run reboots, just launch
  BBC Sounds again.

### Debug access used (for future sessions)

- The store API can be extended temporarily via `selfupdate` with a bundle
  whose `www/cgi-bin/api` has extra token-gated actions (debug_exec with
  base64 command / debug_read / debug_put) - this gave root exec in the real
  root namespace while devweb was down.  ALWAYS push the clean bundle back
  afterwards (verified: `debug_*` -> "unknown action").
- Device-side logs: `/nvram/appstore/run/{setup.log,steps.log,install.log,kmsg.log,hb.log}`;
  `/tmp/mg-dev.log`; `/tmp/plugin/*/persist:/chain.step`.
- The store token is in `/nvram/appstore/token` (printed by setup.sh and
  readable via devweb mongoose `curl --digest -u rokudev:rokudev
  http://DEV/nvram/appstore/token`).

### Do-not-regress checklist

1. Never call `busybox wget -T` on device (no -T support; segfaults/hangs).
2. Kill busybox httpd with `kill -9` (it ignores SIGTERM).
3. `devweb.sh` must create `/nvram/mongoose/.htpasswd` if missing and kill
   any mongoose on :80 (stock or old) before starting ours.
4. Detached `setup.sh` must be `setsid` + root cgroup; chain scripts must
   export PATH and use `$BB` applets (empty env in PC-free mode).
5. Store restart must kill stale httpd, wait for the port, and verify :80/18080.
6. PC `restore.sh`/`setup.sh` must treat "no dev bridge" as a persisted device
   and wait for devweb instead of hanging.
7. Rebuild the gated package (`python3 webview/tools/build_pkg.py --device IP`)
   after touching patchonly.sh/launcher.c/payloads; rebuild the store bundle
   via `./appstore/deploy.sh` (or `BUNDLE_ONLY=1`) after touching store/*.sh.

## PC setup.sh on persisted devices: reboot-resilient wait (2026-12-26 ~01:12)

- User report: "setup.sh always seems to fail but persistence hits then it
  can get appstore".  Reproduced: `appstore/deploy.sh` on a persisted device
  waits for the dev bridge (never comes up), enters the persisted branch, and
  polls devweb :80 for 150s; if the chain run trips the device watchdog
  (reboot), the poll times out and deploy exits 1, so setup.sh reports
  "appstore deploy failed" - then the device's own chain installs the store
  on a later launch.
- Fixes:
  - appstore/restore.sh persisted branch: up to 4 attempts.  Each attempt
    waits for ECP (:8060 device-info 200), then polls devweb :80 (digest
    rokudev:rokudev) for 90s, and relaunches channel 581836 when the channel
    is not foreground (e.g. after a reboot or when the chain ended).  On
    success prints the store token (from /nvram/appstore/token), setup.log
    and install.log tails and exits 0.
  - appstore/store/devweb.sh: kills old mongoose (including Application's
    stock dev-installer mongoose on :80) with SIGTERM first (mongoose exits
    cleanly: "Exiting on signal ..."), waits 1s, then SIGKILLs leftovers.
  - appstore/store/setup.sh: prune_store keeps the previous run's
    hang.prev.log, hb.prev.log and kmsg.prev.log (trimmed to 64 KB) so a
    chain run that ends in a watchdog reboot leaves its evidence for the next
    run.
- Verified on device <device-ip> (token <store-token>):
  `DEVICE_IP=<device-ip> KEEP_ROOT_LISTENER=1 ./deploy.sh` on the persisted
  device exits 0 and prints the token + setup.log (devweb: kill stock
  mongoose, :80 LISTEN, install attempt 1 "Install Success.", RECON-DONE) +
  install.log; store 200, devweb 200, dev channel installed afterwards.
  Also observed the chain reboot once (deploy timed out) and once clean on the
  same build; the new wait relaunches BBC Sounds after the reboot and
  succeeds.

## setup.sh success detection, store backup/restore, PC push CLI + URL install (2026-12-26 ~12:30)

- User report: `sudo ./setup.sh` "still doesn't work correctly, it gets
  persist ... it wasn't persist before" - the PC-driven run printed
  `== waiting for patch` and exited as failed, yet the chain had actually
  hooked: the store daemon came up on :18080 ~3.5 min after the root stage
  (`== store UI: ... token: ...`), and patchonly staged persistence.
- Root cause of the false failure: `appstore/restore.sh` waited only 180s
  for `RECON-DONE` in root.log while a factory-reset chain takes ~2-4 min
  (patch6 22s sleep -> store setup -> dev-installer flags + Application
  restart (~60-110s) -> devweb -> install_store).  `root_patch.py` also
  buffered the device script output until the end and closed the root shell
  at 180s, so restore.sh saw nothing, tailed a partial log and exited; then
  `setup.sh` did one instant `curl :18080` check (store not up yet) and told
  the user to re-run.  Also the store daemon was already up from the previous
  run in re-run cases.
- Fixes (success is now verified on the device):
  - `webview/tools/root_patch.py`: `read_until(..., stream=True)` emits
    complete lines through `out()` as they arrive; the recon/chain wait is
    now 600s (was 180s) so it does not cut off a slow factory-reset chain.
  - `appstore/store/setup.sh`: prints a random `== setup run <id>` marker
    right after `step "setup start"` (used to prove devweb's setup.log is
    from this run when the root shell stream dies mid-chain).
  - `appstore/restore.sh`: `wait_chain`/`probe_device` stream root.log live
    and poll the device.  Success = store daemon answers 200 on :18080 AND
    device setup.sh finished (exact `=== RECON-DONE` line in root.log, or in
    devweb `/nvram/appstore/run/setup.log` when it carries the same
    `== setup run <id>`).  Channel install failure markers fail immediately.
    Progress heartbeat every 30s (last steps.log line).  Persisted-device
    branch uses the same check and relaunches 581836 only while the chain
    has not reached the store (never once :18080 is up - avoids racing a
    running setup.sh).  Writes this run's root log path to
    `$POC_RUN/last-rootlog` (default /tmp/roku-poc).  Prints the store URL +
    token and exits 1 with device log tails on real failure.
  - `setup.sh`: passes `POC_RUN=$RUN` to deploy.sh, captures deploy rc, polls
    :18080 briefly, reads the token live via devweb (digest rokudev) then
    falls back to last-rootlog, prints persistence status or a real failure
    (rc + last log lines + devweb setup.log tail) instead of guessing.
- New features:
  - Store API (`appstore/store/www/cgi-bin/api`, STORE_VERSION 2026-12-26.1):
    `backup_list`, `file?path=...`, `POST restore`, `fetch?b64=...&name=...`.
    All token-only (not loopback-allowlisted).  `file` path is allowlisted
    (`library/<pkg>`, `data/<pkg>/registry.json`, `store.conf`,
    `devlib.name`); `restore` validates zip magic + rejects `..` listings,
    copies library packages/snapshots/devlib.name only, never token/pin/
    store.conf.  `fetch` downloads with device busybox wget: **device wget
    has no TLS**, so device-side URL install is http:// only; https gets an
    explicit hint to use `appstore/push.sh`.  URL passed base64url (`?b64=`)
    because `qs_get` does not URL-decode (same reason the web UI passes the
    backup `file` path raw, not via URLSearchParams).
  - Web UI (`store/www/{index.html,app.js,style.css}`): *Add package* gains
    an Install-from-URL row + hint; new *Backup* card with Export backup
    (builds the zip in the browser with a small store-method ZIP writer -
    the device busybox has no zip applet) and Restore backup (POST restore).
  - `appstore/push.sh`: PC CLI - upload a zip, upload from URL (downloaded on
    the PC with curl so https works), `list`, `status`, `backup [out.zip]`
    (Python zipfile), `restore <zip>`.  Token: `--token`/`STORE_TOKEN`, else
    devweb :80 digest, else newest `/tmp/restore.*/root.log`.
- Verified (PC-side harness, busybox httpd serving the real API against a
  fake /nvram store; device was rebooting/ECP closed during this work):
  - restore.sh wait logic unit test (10 cases: root.log done, sandbox-gone
    marker not done, devweb setup.log matching run id, stale setup.log
    ignored, failure markers, persisted branch, wait_chain success/timeout/
    fail) - all pass.
  - API: status/apps/backup_list/file/restore/fetch; unauthorized rejected
    without token even from loopback; `file` rejects `../token`; restore
    rejects non-zip and GET; busybox unzip strips `../` entries.
  - push.sh: list, status, backup (valid zip incl. backup.json), delete +
    restore roundtrip, push local file, push URL, API fetch http, fetch
    https rejection, fetch bad zip.
  - Web UI: node harness ran the real app.js click handlers against the
    live API (export backup -> valid 4-file zip matching library; install
    from URL -> added package; https rejected; restore -> package+snapshot
    restored); headless Firefox screenshots desktop (900px) + mobile
    (430px) show the new Add package row/hint and Backup card rendering
    correctly (list + status populate).
- Not yet verified on the NowTV: a full `sudo ./setup.sh` run with the new
  wait/success detection, and push.sh / backup / fetch against the real
  store daemon (device rebooted right after the previous chain).
- Note: `appstore/reset.sh` still has the previous session's uncommitted
  desc-stock patch in the working tree (untouched here).

## On-device persistence: no flags, no DNS (2026-12-26 ~14:00)

- User rejected the previous session's ServiceConfig.json flag write
  ("those flags dont do shit") and requires persistence to work fully on
  device, not relying on DNS.
- Removed `set_service_cfg` from `appstore/store/setup.sh` (and the
  legacy-key cleanup: the cloud config cache re-adds those keys at boot and
  they are inert). Cleaned the leftover ConfigService override with `-ro`
  and removed the CSOverride.json experiment (it was NOT applied at boot).
- Real mechanism (verified live; see NOTES.md "Session 2026-12-26
  ~13:00-14:10" and CONFIG-FLAGS.md "2026-12-26 update"): the gated 581836
  package + `/nvram/desc_cache.json.gz` record matching the gated zip
  (`desc-orig.gz` with only the 581836 `sha256`/`sz` patched) + stock plugin
  identity -> UDC says "No plugins update" -> the boot sync never fetches
  `channels.roku.com` -> zip survives.  The cache is generated ON THE FLY by
  `appstore/store/setup.sh` (`match_desc_cache`): it patches the device's
  CURRENT `/nvram/desc_cache.json.gz` in place (only the 581836 record's
  sha256/sz; every other field/record stays, so newer catalog versions are
  kept instead of being reverted to an old snapshot); `desc-patched.gz` in
  `/nvram/appstore/` is only a fallback seed when desc_cache is missing.
  `patchonly.sh` no longer overwrites desc_cache; `setup.sh` can also install
  a gated package shipped in a store bundle (`stage_gated_package`).
- Reboot tests (normal DNS: dnslog only intercepts the BBC host): gated zip
  md5 d696a4f6 + desc fb55344a survived boots at 13:46, 13:48, 13:51, 13:55,
  13:56, 13:59 with no override set; zero `channels.roku.com` queries from
  the device; BBC Sounds loaded the local poc.html and the PC-free chain
  restored the store + dev channel each time.  Final build (md5 c1939908 /
  desc 2bd68033, shipped inside the store bundle by deploy.sh) survived the
  14:05 reboot and ran the full PC-free chain at 14:07 (store 200, devweb
  200, install attempt 1 "Install Success.", RECON-DONE).
- DO NOT: write fw.* flags into ServiceConfig.json, rely on CSOverride.json
  at boot, or make persistence depend on DNS blocking. Persistence must be
  on device.

- 14:20 on-the-fly generation verified on device: a new gated zip (md5
  ee2bf93e, sha256 09c8ec23..) shipped without desc-patched.gz was matched by
  patching the live desc cache (`desc cache matched ... on the fly`), record
  cv preserved, desc_cache + seed ed7a966d; reboot at 14:21:39 kept it (zero
  channels.roku.com queries) and the PC-free chain completed.
