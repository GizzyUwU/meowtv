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

## 2026-12-23 session (latest - supersedes the device state above)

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
