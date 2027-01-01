# On-device app store - device-side files

This directory is the store that runs on the Roku after the root harness has
started (see `../README.md` for the architecture and constraints).

Persistent files live in the real `/nvram/appstore/` (the chrooted app root
shell reaches them via `/proc/1/root/nvram/appstore` after `patch6`). Because
`/nvram` is mounted `noexec`, `setup.sh` copies the executable runtime to the
real root's `/tmp/appstore/` at each root cycle and starts the daemon there
with `chroot /proc/1/root`, so the daemon sees `/nvram`, `/tmp` and `/www` as
normal root-namespace paths:

    /nvram/appstore/          persistent (noexec, survives reboot)
      bin/                    nopoly.so, runpi2 (devweb helpers; no busybox copy)
      library/*.zip           uploaded packages (survives reboots)
      icons/                  cached channel posters (extracted on demand)
      pin                     last PIN shown by the TV channel (web unlock)
      www/index.html          web UI source
      www/app.js
      www/style.css
      www/cgi-bin/api         JSON API source (busybox httpd CGI)
      token                   shared secret for the API
      store.conf              PORT=18080, MAX_UPLOAD=..., SLOTS=... (optional)
      devlib.name             library app installed in the devlib slot
      slots/<id>.name         donor slot -> library app assignment
      backup/<id>.orig.zip    donor package saved before a slot is borrowed
      store.sh                start/stop/status source
      setup.sh                materialize /tmp/appstore and start
      persist_method          bootHook (default) or gated (from config)
      install_appstore        1/0 from config setup.installAppstore
      bootapp                 persisted device.bootApp value
      onboot.conf             boot-action config from config.jsonc boot.*
      remote.conf             remote management gate from config.jsonc remote.*
      dnsblock.txt            ad/telemetry/firmware-update blocklist for on-device
                              dnsmasq (from webview/hijack/blocklist.txt)
      authorized_keys         remote.authorizedKeys (ssh-ed25519 lines)
      remote/                 login.sh (telnetd key-auth login) + rkey verifier
      www/cgi-bin/dashboard   status dashboard (gated by remote.enabled+dashboard,
                              password login via remote.dashboardUser/dashboardPassword)
      busybox.gz              compressed static busybox for the boot hook
      patch6.gz               compressed patch6 hasPerm bypass for boot installs
      persist_boot/           RootKu hook + onboot.d boot-action framework
      kmsglog.sh              bounded kernel-log capture (512 KB cap, 5 min)
      run/                    logs: kmsg.log (+.1), hb.log, hang.log, steps.log,
                              install.log, appwatch.log, onboot.log (+.prev),
                              onboot/<action>.log + .status, remote.log,
                              *.prev.log

    /tmp/appstore/            runtime in real root's tmpfs (exec, recreated
                              each root cycle, wiped on reboot)
      bin/busybox             copied from /tmp/own/busybox
      www/...                 copied from /nvram/appstore/www
      store.sh                copied from /nvram/appstore/store.sh
      run/httpd.pid
      run/httpd.log

The uncompressed static busybox is not persisted in /nvram: the exploit chain
supplies `/tmp/own/busybox`, while the store bundle ships `busybox.gz` for the
boot hook.  `setup.sh` uses `/tmp/own/busybox` if present and otherwise
restores `busybox.gz` into `/tmp/own/busybox` (the stock rootfs busybox lacks
`httpd`), then copies it into the runtime `/tmp/appstore/bin/busybox`.  The
bundle likewise ships `patch6.gz`; `setup.sh` extracts it to `/tmp/own/patch6`
when the chain did not upload one, so boot-time setup can re-apply the
`AuthToken::hasPerm` bypass to the fresh Application process before installing
the dev channel.  In `bootHook` mode `/nvram/persist_boot/onboot.sh` runs
`setup.sh` on every boot when `install_appstore` is 1, recreating the runtime
and reinstalling the Gizzy Store channel; see `persist_boot/README.md`.  `setup.sh` also prunes orphaned store
artifacts on every run (icons/data snapshots for packages no longer in the
library, old `data/*/snap-*.tar` appwatch tarballs, `*.prev.log`/rotated logs,
oversized logs trimmed to 64 KB, donor backups for slots no longer assigned)
and, when /nvram is below 16 MB free, drops caches/logs before continuing.
`setup.sh` also fills in missing `store.conf` defaults (`PORT`, `MAX_UPLOAD`,
`BLOCK_UPDATES`) without clobbering existing settings, and syncs the bundled
`tools/gizzy-store.zip` into `library/` on a fresh device.

Downloaded packages, `token` and `store.conf` always live in `/nvram/appstore`
and are never copied to /tmp.

## API (calls need `t=<token-or-TV-PIN>`)

    GET  /cgi-bin/api/apps?t=...
    GET  /cgi-bin/api/status?t=...                  (includes store_version)
    GET  /cgi-bin/api/icon?name=<pkg>.zip&t=...     (channel poster, cached)
    POST /cgi-bin/api/upload?name=<pkg>.zip&t=...   (raw zip body)
    POST /cgi-bin/api/install?name=<pkg>.zip&t=...  (optional &launch=0|1)
    POST /cgi-bin/api/install_lib?name=<pkg>&t=...  (separate devlib slot)
    POST /cgi-bin/api/launch_lib?t=...
    POST /cgi-bin/api/launch?t=...
    POST /cgi-bin/api/home?t=...
    POST /cgi-bin/api/delete?name=<pkg>.zip&t=...   (removes package + snapshot;
                                                    uninstalls devlib if installed)
    POST /cgi-bin/api/selfupdate?t=...              (raw zip: store bundle or
                                                    store channel; updates itself)
    GET  /cgi-bin/api/switch_app?name=<pkg>&t=...   (detached; poll switch_status)
    GET  /cgi-bin/api/delete_data?name=<pkg>&t=...  (detached; clears saved data)
    GET  /cgi-bin/api/switch_status?t=...           (switchapp.sh progress)
    GET  /cgi-bin/api/launch_channel?id=<appid>&t=...  (ECP launch any channel id)
    GET  /cgi-bin/api/uilog?t=...                   (TV channel debug log)
    GET  /cgi-bin/dashboard                         (remote status page; 404 unless
                                                    remote.enabled + remote.dashboard;
                                                    password login -> session cookie)
    GET  /cgi-bin/api/onboot?t=...                  (boot-action framework status:
                                                    run state + per-action state;
                                                    &name=<action> -> its log tail)
    GET  /cgi-bin/api/prune?t=...                   (drops appwatch tarballs, old logs; trims logs > 64 KB)
    GET  /cgi-bin/api/slots?t=...                   (configured donor slots)
    POST /cgi-bin/api/slot_install?name=<pkg>&slot=<id>&t=...  (&launch=0)
    POST /cgi-bin/api/slot_launch?slot=<id>&t=...
    POST /cgi-bin/api/slot_release?slot=<id>&t=...
    GET  /cgi-bin/api/backup_list?t=...             (files in a full backup)
    GET  /cgi-bin/api/file?path=<backup_list path>&t=...  (download one backup file)
    POST /cgi-bin/api/restore?t=...                 (raw backup zip: library +
                                                    snapshots + devlib.name)
    GET  /cgi-bin/api/fetch?b64=<base64url url>&name=<pkg>&t=...
                                                    (device downloads http:// URL)

Loopback is NOT blanket-trusted: a sideloaded app runs on this device and can
call `127.0.0.1:18080` too. Only the actions the on-TV store channel and the
registry helper need are allowed from loopback without a token (`apps`,
`icon`, `pin`, `log`, `switch_status`, `switch_app`, `delete`, `delete_data`,
`launch`, `launch_lib`, `launch_channel`, `helper_job`, `helper_snapshot`,
`helper_report`). Everything else (`upload`, `selfupdate`, `install`,
`install_lib`, `helper_install`, `helper_job_set`, `slot_*`, `status`,
`uilog`, `onboot`, `backup_list`, `file`, `restore`, `fetch`, ...) requires the
persistent token even from loopback; the root scripts (`switchapp.sh`,
`install_store.sh`) read it from `/nvram/appstore/token`.
The PIN is accepted only from non-loopback clients (the LAN web UI), so a
local app cannot set a PIN and reuse it as a token. `helper_snapshot` and
`helper_report` only answer for the app named in the current `helper.job`.

The daemon serves no command shell: legacy `rootcmd`/`pocarm` CGIs are
removed by `setup.sh` and are no longer created by `patchonly.sh`. The only
CGI in `www/cgi-bin` is `api`.

    GET  /cgi-bin/api/pin?pin=<digits>              (loopback only)
    GET  /cgi-bin/api/log?msg=<text>                (loopback only)

`apps` reports per package `title`, `size`, `active` (the package currently
installed in the single Roku sideload slot) and `icon` (an extracted poster is
cached in `/nvram/appstore/icons`). `status` adds `active_title` and
`active_package`, read from ECP plus `/nvram/incoming/dev.zip.metadata.json`,
and `store_version` (bumped when the web UI/API changes).

### Backup, restore and URL install

- **Backup** (web UI *Backup* card, or `appstore/push.sh backup`): `backup_list`
  returns `library/<pkg>`, `data/<pkg>/registry.json`, `devlib.name` and
  `store.conf`; `file?path=` serves each one (attachment header, path
  allowlisted, token required because snapshots hold other apps' registry
  data).  The web UI builds the zip in the browser with a small store-method
  ZIP writer (the device busybox has no `zip` applet); `push.sh` uses Python's
  `zipfile`.  `token`/`pin` are never included.
- **Restore** (`POST /cgi-bin/api/restore`, web UI or `push.sh restore`): a
  backup zip's `library/*.zip|*.pkg` (must start with `PK`) replaces/adds
  packages and drops their cached icons; `data/<pkg>/registry.json` is copied
  only for packages present in the library; `devlib.name` is kept when its
  package exists.  `store.conf`, token and PIN stay as on the device.  Zip
  entries are extracted with busybox `unzip` (which strips leading `../`);
  only the backup paths above are read from the temp dir.
- **Install from URL** (`GET /cgi-bin/api/fetch?b64=...&name=...`, web UI *Add
  package*): the URL travels base64url-encoded so query encoding cannot
  mangle it; the device downloads it with busybox `wget` and validates it like
  an upload (zip magic, store-bundle rejection, free-space check).  **The
  device busybox wget has no TLS**, so only `http://` works on the device;
  `https://` URLs get a clear error pointing at `appstore/push.sh <url>`,
  which downloads with PC curl and uploads.  The web UI also rejects `https://`
  client-side with the same hint.

### Delete

`delete` removes the library package, its icon and its saved data snapshot
(`data/<pkg>/registry.json`). If the package is the one installed in the
`devlib` slot, it also closes it (ECP Home if foreground) and uninstalls the
slot with `plugin_install` `mysubmit=DeleteLib`, then clears `devlib.name`.
The active dev-slot package (the store channel itself) is refused: update it
with `selfupdate` instead. Any donor slot using the package is released
first. The web UI hides Delete on the active package and confirms that an
installed app is uninstalled from the TV.

### Self-update

`selfupdate` takes a raw zip POST body and detects what it is:

- **store bundle** (`store.zip` from `appstore/deploy.sh`, containing
  `store.sh` + `www/cgi-bin/api` + `www/index.html`): unpacks it and installs
  every file atomically over `/nvram/appstore` and the `/tmp/appstore`
  runtime (persistent state dirs are not in the bundle and stay untouched),
  then restarts the store daemon after the response. The web UI reloads to
  pick up the new UI; `status.store_version` reports the new version.
- **store channel** (`gizzy-store.zip` from `appstore/selector.sh`, manifest
  `title=Gizzy Store`): replaces `library/gizzy-store.zip` and installs it
  into the dev slot with `plugin_install` `Install` (the running store
  channel closes and the new build is installed).

The normal `upload` action rejects store bundles and points at Update store.
In the web UI both cases are handled by the **Update store** section.

Because Roku keeps one sideloaded channel (`dev`), the store is a library with
quick switching: installing a package replaces the running dev channel, and
per-app data under `/nvram/plugin_persist` is kept per plugin, so switching
back restores the app's saved state.

## Blocking software updates

`setup.sh` sets persistent ConfigService overrides on the device:

    fw.swup.update.on.boot=false
    fw.swup.update.on.boot.force=false

They live in `/nvram/system.conf.db`, so they survive reboots (unlike
`/etc/hosts`, which is on the RAM-backed rootfs). `BLOCK_UPDATES=0` in
`store.conf` skips this. To undo it by hand in a root shell:

    chroot /proc/1/root /bin/ConfigService -so fw.swup.update.on.boot=true

## Donor slots (multi-app without replacing the store)

After `patch6`, a dev-signed package also runs under an already installed
channel id. `SLOTS` in `store.conf` lists such donor ids; `slot_install`
backs up the donor zip, copies a library app over `/nvram/plugins/<id>.zip`
and launches it. `slotwatch.sh` (detached, started by `setup.sh`) restores the
donor package once that app has left the foreground and unmounts the replaced
package first, so the official channel works again.

Experimental: the first swap launched, but Roku also validates the package
against the channel's cached identity and later swaps were rejected. The donor
package and its `.unloaded` metadata are backed up and restored, so the
official channel is handed back unchanged.

Saved app data is still keyed to the channel id, so a borrowed slot shares the
donor's data sandbox; packages are restored, data is not isolated yet.

## Install path

The API builds a multipart `POST /plugin_install` request with a Digest
Authorization header (busybox `md5sum`) and pipes the raw request into
busybox `nc` against `127.0.0.1:80`; it also fetches the 401 Digest challenge
with `nc` because busybox `wget -S` omits the `WWW-Authenticate` header. This
is binary-safe; `wget --post-file` would truncate at the first NUL and the
static busybox `httpd` has no reverse proxy support. If `curl` exists it is
used as a fallback.

## Device-side pitfalls (hard-won, do not regress)

The device rootfs busybox (v1.35.0 static payload) and the PC-free chain have
several traps that broke the persisted reroot repeatedly:

- **Never pass `-T` to busybox `wget`** on the device: this build has no `-T`
  option and segfaults (`rc=139`, core dump blocked in D state).  All device
  `wget` calls must omit `-T`.
- **`busybox httpd` ignores SIGTERM.**  Kill it with `kill -9` (`store.sh`
  `kill_stale`/`stop`, `setup.sh` store-port scan).  Otherwise the old daemon
  survives `rm -rf /tmp/appstore` and answers 404 forever while the new one
  fails with `bind: Address already in use`.
- **mongoose refuses to start without `/mongoose/.htpasswd`**
  (`Failed to start Mongoose. Cannot open /mongoose/.htpasswd`).  A factory
  reset wipes `/nvram/mongoose`; `devweb.sh` recreates it with the digest line
  `rokudev:rokudev:<md5("rokudev:rokudev:rokudev")>` (the same user/realm/
  password `dev_post` uses) before bind-mounting it into `/tmp/devroot`.
- **Kill any mongoose on :80 before starting ours** (`devweb.sh` scans /proc
  for `mongoose`, sends SIGTERM first - mongoose exits cleanly - waits 1s,
  then SIGKILLs leftovers).  When `Developer/Installer` + `Developer/Agree`
  are true at Application start, Application itself starts a stock mongoose
  on :80 (chroot `/www`, no nopoly preload, 404 for /nvram); ours must
  replace it.  The flags only enable Application's dev.zip watcher and its
  own mongoose - they never start our dev web server.  Killing the stock
  mongoose abruptly with SIGKILL may upset Application's APIBroker.
- **Keep the previous run's diagnostic logs**: `prune_store` deliberately
  keeps `hang.prev.log`, `hb.prev.log` and `kmsg.prev.log` (trimmed to
  64 KB).  If a chain run ends in a watchdog reboot they are the only
  evidence of why.
- **The PC-free chain runs with an empty environment**: `launcher.c` execs
  `mtbl` with `envp=0`.  Pass `PATH=/usr/sbin:/usr/bin:/bin:/sbin` from the
  launcher, export a full PATH in `patchonly.sh`/`setup.sh`/`devweb.sh`, and
  use `$BB` applets (`$BB chroot`, `$BB setsid`) instead of bare commands
  (`chroot` lives in `/usr/sbin`).
- **Detached `setup.sh` must be `setsid`'d** (own session + root cgroup,
  `patchonly.sh` does this): installing the dev channel presses ECP Home,
  which closes the chain app and tears down the plugin sandbox/session.
  Without setsid setup.sh dies before devweb/install_store and never reaches
  `=== RECON-DONE`.
- **Store restart order**: kill any httpd on the store port (`kill -9`), wait
  for the port to be free, `rm -rf /tmp/appstore`, copy the runtime, then
  `store.sh restart`; verify `http://127.0.0.1:18080/` with wget (no `-T`)
  and retry once.  Also remove the `/tmp/appstore/run/httpd.pid` pidfile
  before/after so `running()` cannot trust a stale pid.
- **Dev-installer flags** (`setup.sh`): wrap `linkdbedit` in `timeout 15`;
  write the flags before stopping Application and again after it is gone so
  ConfigServer's exit flush cannot clobber the DB; stop Application with the
  `/tmp/restart-application` marker so autostart relaunches it, then re-run
  patch6 on the new pid.
- **Chain timing / PC success check**: a factory-reset chain takes ~2-4 min
  (patch6 22s sleep, store setup, dev-installer flags + Application restart,
  devweb, channel install), so the PC must not time out early.  `setup.sh`
  prints `== setup run <id>` (random per run) at the start; `root_patch.py`
  streams the device output into the PC root.log, and `appstore/restore.sh`
  treats the run as successful only when the store daemon answers on `:18080`
  AND device `setup.sh` printed its final `=== RECON-DONE` (in root.log, or in
  devweb's `setup.log` when the log carries the same run id - the root shell
  stream can die mid-chain when the dev install closes the chain app).  A
  stale `setup.log` from an earlier run has a different run id and is ignored.
  Do not reintroduce a fixed 180s RECON-DONE grep: it gave up right before the
  store came up and made `./setup.sh` report failure on a working device.

## Deploy

From the PC, with the dev harness / root chain active:

    ./appstore/deploy.sh

`deploy.sh` zips `store/` and passes it as `/tmp/own/store.zip` to
`restore.sh`; `patchonly.sh` unpacks it into the persistent `/nvram/appstore`
after `patch6`, then starts `setup.sh` detached in the real root namespace and
root cgroup (log: `/nvram/appstore/run/setup.log`).  That matters because the
dev-channel install closes the chain app (ECP Home), which tears down the
plugin sandbox (`/tmp/own`, `/proc/1/root`) that holds the root shell;
`setup.sh` must survive it to finish the install and print the store URL and
token.  `setup.sh` materializes the real root's `/tmp/appstore` and starts the
daemon inside `chroot /proc/1/root`.  On a factory-reset device it also sets
`Developer/Installer` + `Developer/Agree` in `/nvram/system.conf.db` (the
dev-installer watcher gate), restarts Application once, and re-runs patch6 on
the new Application pid so the hasPerm bypass is still in place.  The bundle
carries `persist_method` from `config.jsonc` `persistence.method`,
`install_appstore` from `setup.installAppstore`, `bootapp` from
`device.bootApp`, the compressed static busybox (`busybox.gz`) and the
compressed `patch6` payload (`patch6.gz`).  With the default `"bootHook"`,
`setup.sh` installs `store/persist_boot/` (hook, `rs`, `onboot.sh`,
`onboot.d/*.sh`, `onboot.conf`) into `/nvram/persist_boot` and arms the RootKu
`/nvram/bootloop_recovery.cfg` hook
(the `safe_mode_util.sh` `eval` hook from
[RootKu](https://garbagebuild.github.io/rootku.html),
[source](https://github.com/ghostlabsus/rootku); main-namespace uid 0 on
`:8023` at boot), and clears any leftover
`persist:/poc_local`; it does not stage the gated package.  On every boot
`onboot.sh` is the boot-action framework: it runs the enabled
`onboot.d/*.sh` actions in parallel, each with its own timeout, log and
status file (config from `onboot.conf`, generated from `config.jsonc`
`boot.*`), so one slow or failing action never blocks the others.  The
bundled `onboot.d/appstore.sh` action follows the persisted config: when
`install_appstore=1` and the method is `bootHook`, it waits for Application,
restores `/tmp/own/busybox` from `busybox.gz`, and re-runs `setup.sh` to start
the store daemon, re-apply `bootapp`, patch the new Application process with
`patch6`, and reinstall the Gizzy Store channel (log:
`/nvram/appstore/run/onboot/appstore.log`; framework status:
`/nvram/appstore/run/onboot.log` and `GET /cgi-bin/api/onboot`).  When
`config.jsonc` `remote.enabled` is true, `setup.sh` also copies
`remote/{login.sh,rkey}` to `/tmp/appstore/remote/`, the keys to
`/nvram/appstore/remote/authorized_keys`, and starts the RootMyRoku-style
key-auth telnet shell (`busybox telnetd -l /tmp/appstore/remote/login.sh -p
<remote.port>`); see `../../remote/README.md`.  An active
exploit-chain `setup.sh` holds `/tmp/appstore.setup.lock`, so the action does
not launch a second one.  With `"gated"` (backup) the deploy also stages the
gated BBC Sounds persistence package
(`/nvram/plugins/581836.zip` + `/nvram/desc_cache.json.gz`)
and arms `persist:/poc_local`, so after a reboot opening BBC Sounds runs the
PC-free launcher, which re-runs `patchonly.sh` and `setup.sh` to start the
daemon and reinstall the TV channel.  On every root cycle in that mode
`setup.sh` (`match_desc_cache`) generates the patched descriptor cache ON THE
FLY from the device's CURRENT `/nvram/desc_cache.json.gz`: it changes only the
581836 record's `sha256`/`sz` to the installed gated zip, keeping every other
field and record (including the catalog version), so newer catalog updates are
not reverted to an old snapshot.  `desc-patched.gz` in `/nvram/appstore/` is
only the fallback seed used when desc_cache is missing.  That matching record
is the whole gated persistence mechanism: at boot the device reports the same
plugin status to the cloud ("No plugins update"), so the boot sync never
fetches `channels.roku.com` and the gated zip survives.  No DNS hijack, no DNS
blocking and no fw.* flags are needed.
`setup.sh` does not write flags to `ServiceConfig.json` (that file is the
cloud config cache, not the override store); it only removes a leftover
`fw.channels.force-keep-list` override from older builds.  In `"bootHook"` mode
the daemon/channel are restored on every boot by the `appstore` boot action
(`onboot.d/appstore.sh`) when `install_appstore=1`; in `"gated"` mode opening
BBC Sounds runs the PC-free chain to do the same.

## App data snapshots (registry helper)

`reghelper/` is a small channel installed in the `devlib` slot. Because it
shares that plugin's registry namespace, it can enumerate and rewrite the
data of whatever app was installed there using the official `roRegistry`
API - no filesystem surgery.

The built package ships inside the store bundle at `store/tools/reghelper.zip`
(rebuilt with `appstore/reghelper.sh`), so it stays available even when the
user removes apps from the library. `switchapp.sh` installs it straight into
`devlib` through the loopback-only `/cgi-bin/api/helper_install` action.

- `/cgi-bin/api/helper_job_set?mode=save|restore|clear&app=<pkg>` queues a job.
- The helper reads it from `/cgi-bin/api/helper_job`, then posts the registry
  dump to `/cgi-bin/api/helper_report` (save) or fetches a snapshot from
  `/cgi-bin/api/helper_snapshot` and writes it back (restore).
- `clear` wipes every section of the devlib registry (the slot is managed as
  single-app), so it works even when no per-app snapshot exists.
- Snapshots are JSON in `/nvram/appstore/data/<pkg>/registry.json`.
- `appwatch.sh` follows the foreground app over ECP and logs transitions to
  `appwatch.log` (diagnostics only; it no longer creates `snap-*.tar`
  tarballs, which duplicated `/nvram/reg` + `plugin_persist` per app).
- Verified on device: count=4 saved, app relaunched to 6, helper restored the
  snapshot, next launch read 5.

### Switching and clearing from the UI

- `switch_app?name=<pkg>` runs `switchapp.sh`: it saves the current devlib
  registry, then always restores the target before installing and launching
  it. `restore` wipes every section of the devlib registry first and writes
  the target's snapshot (or leaves it empty when the target has none), so an
  app never sees another app's registry data. If the save or restore helper
  fails, the switch aborts without launching the target (`save_failed` /
  `restore_failed` in `switch_status`). `switch_status` reports progress.
- The raw `install` action only accepts the store channel (`title=Gizzy
  Store`); library apps must use `switch_app` so they run in `devlib` with
  isolated data. The web UI's Open button calls `switch_app`, and Launch calls
  `launch_lib` for the installed app.
- `delete_data?name=<pkg>` runs the same script in delete mode: when the app
  is the one installed in `devlib` (`devlib.name`), the helper wipes the
  devlib registry and the snapshot is dropped. The helper briefly runs in
  `devlib`, so `switchapp.sh` relaunches the store channel afterwards if it
  was foreground. Apps not installed in `devlib` only lose their snapshot.
  The helper must go through `roRegistry`: deleting `/nvram/reg/<devid>.*`
  from the root shell does not clear the registry service's in-memory copy,
  which rewrites the old data when the app next launches.
  `helper_install` leaves `/tmp/appstore/run/helper.installed` so the
  save+restore pair of one switch only installs the helper once; `install_lib`
  clears it when an app replaces the helper.
- In the TV channel, **OK** opens the selected app through `switch_app`, and
  the **info** key opens the delete menu: `OK` deletes the app (`delete`),
  `Left`/`Right` toggles to delete saved data only (`delete_data`), `Back`
  cancels.
- The channel calls the API with GET (not POST): `roUrlTransfer.PostFromString`
  against busybox httpd did not return reliably and stalled the main thread.
  Only `upload`/`selfupdate` require POST; every action works over GET.
- `delete_data` returns `{"ok":true,"started":"delete <pkg>"}`; the channel
  parses it and polls `switch_status` for `deleted` before refreshing.

Storage: `status`/`apps` report free space; new uploads/installs are refused
below `MIN_FREE` (default 20 MB, override in `store.conf`).
