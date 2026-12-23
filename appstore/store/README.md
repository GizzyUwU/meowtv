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
      bin/busybox             master copy of the static busybox
      library/*.zip           uploaded packages (survives reboots)
      icons/                  cached channel posters (extracted on demand)
      pin                     last PIN shown by the TV channel (web unlock)
      www/index.html          web UI source
      www/app.js
      www/style.css
      www/cgi-bin/api         JSON API source (busybox httpd CGI)
      token                   shared secret for the API
      pin                     last PIN shown by the TV channel
      store.conf              PORT=18080, MAX_UPLOAD=..., SLOTS=... (optional)
      devlib.name             library app installed in the devlib slot
      slots/<id>.name         donor slot -> library app assignment
      backup/<id>.orig.zip    donor package saved before a slot is borrowed
      store.sh                start/stop/status source
      setup.sh                materialize /tmp/appstore and start

    /tmp/appstore/            runtime in real root's tmpfs (exec, recreated
                              each root cycle, wiped on reboot)
      bin/busybox             copied from /nvram/appstore/bin/busybox
      www/...                 copied from /nvram/appstore/www
      store.sh                copied from /nvram/appstore/store.sh
      run/httpd.pid
      run/httpd.log

Downloaded packages, `token` and `store.conf` always live in `/nvram/appstore`
and are never copied to /tmp.

## API (calls need `t=<token-or-TV-PIN>`)

    GET  /cgi-bin/api/apps?t=...
    GET  /cgi-bin/api/status?t=...
    GET  /cgi-bin/api/icon?name=<pkg>.zip&t=...     (channel poster, cached)
    POST /cgi-bin/api/upload?name=<pkg>.zip&t=...   (raw zip body)
    POST /cgi-bin/api/install?name=<pkg>.zip&t=...  (optional &launch=0|1)
    POST /cgi-bin/api/install_lib?name=<pkg>&t=...  (separate devlib slot)
    POST /cgi-bin/api/launch_lib?t=...
    POST /cgi-bin/api/launch?t=...
    POST /cgi-bin/api/home?t=...
    POST /cgi-bin/api/delete?name=<pkg>.zip&t=...
    GET  /cgi-bin/api/uilog?t=...                   (TV channel debug log)
    GET  /cgi-bin/api/slots?t=...                   (configured donor slots)
    POST /cgi-bin/api/slot_install?name=<pkg>&slot=<id>&t=...  (&launch=0)
    POST /cgi-bin/api/slot_launch?slot=<id>&t=...
    POST /cgi-bin/api/slot_release?slot=<id>&t=...

Requests from `127.0.0.1` (the on-TV store channel) are trusted without a
token. Everything else must pass either the persistent token or the PIN that
the TV channel displays on each launch:

    POST /cgi-bin/api/pin?pin=<digits>              (loopback only)
    POST /cgi-bin/api/log?msg=<text>                (loopback only)

`apps` reports per package `title`, `size`, `active` (the package currently
installed in the single Roku sideload slot) and `icon` (an extracted poster is
cached in `/nvram/appstore/icons`). `status` adds `active_title` and
`active_package`, read from ECP plus `/nvram/incoming/dev.zip.metadata.json`.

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

## Deploy

From the PC, with the dev harness / root chain active:

    ./appstore/deploy.sh

`deploy.sh` zips `store/` and passes it as `/tmp/own/store.zip` to
`restore.sh`; `patchonly.sh` unpacks it into the persistent `/nvram/appstore`
after `patch6`, then runs `setup.sh` to materialize the real root's
`/tmp/appstore` and start the daemon inside `chroot /proc/1/root`. A plain
reboot needs a new root cycle (`restore.sh` without a package) to start the
daemon again from the files already in `/nvram`.

## App data snapshots (registry helper)

`reghelper/` is a small channel installed in the `devlib` slot. Because it
shares that plugin's registry namespace, it can enumerate and rewrite the
data of whatever app was installed there using the official `roRegistry`
API - no filesystem surgery.

- `/cgi-bin/api/helper_job_set?mode=save|restore&app=<pkg>` queues a job.
- The helper reads it from `/cgi-bin/api/helper_job`, then posts the registry
  dump to `/cgi-bin/api/helper_report` (save) or fetches a snapshot from
  `/cgi-bin/api/helper_snapshot` and writes it back (restore).
- Snapshots are JSON in `/nvram/appstore/data/<pkg>/registry.json`.
- `appwatch.sh` follows the foreground app over ECP and tars `/nvram/reg` +
  `plugin_persist` into the same data dir when a devlib app closes (read-only
  backup).
- Verified on device: count=4 saved, app relaunched to 6, helper restored the
  snapshot, next launch read 5.

### Switching and clearing from the UI

- `switch_app?name=<pkg>` runs `switchapp.sh`: it saves the current devlib
  registry, restores the target's snapshot (if one exists), then installs and
  launches the target. `switch_status` reports progress.
- `delete_data?name=<pkg>` runs the same script in delete mode: the helper
  removes the app's saved registry keys, then the snapshot is dropped.
- In the TV channel, **OK** opens the selected app through `switch_app`, and
  the **info** key opens "OK: delete saved data / Back: cancel".

Storage: `status`/`apps` report free space; new uploads/installs are refused
below `MIN_FREE` (default 20 MB, override in `store.conf`).
