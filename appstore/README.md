# On-device app store

A small app store that runs on the Roku itself, after the root harness from
the `webview` repo has started. It keeps several sideloaded channel packages,
accepts uploads over the LAN and installs the one you pick - from the web UI
on your phone/PC or from the store channel on the TV.

## Why it runs on the device

- A Roku has one sideload slot (`dev`), and a channel cannot install or launch
  other channels. The store therefore has to be a root daemon + web UI, not a
  Roku channel.
- Dev channels do not survive a reboot by themselves: registration is
  in-memory and the boot prune removes the package unless `libSecurity` is
  patched again. The store's packages live in `/nvram/appstore` and are
  reinstalled after each boot.

## Layout

    store/            the device-side daemon + web UI (see store/README.md)
    selector/         the on-TV store channel (SceneGraph): app list, posters,
                      and a per-launch PIN that unlocks the web UI
    selector.sh       build the selector package (and upload it if STORE_TOKEN)
    patchonly.sh      device script: patch libSecurity, start the store
    restore.sh        full PC-side chain: harness -> root -> patch -> install
    deploy.sh         bundle store/ (incl. reghelper + selector channel) and run restore.sh
    reset.sh          reset the device to the stock state via the store self-update API
    reset-device.sh   device-side script shipped by reset.sh
    reghelper.sh      build store/tools/reghelper.zip (registry helper channel)
    gizzy-demo.zip    example sideload package

## Usage

With the WebView console running (webview repo) and the device rooted:

    ./deploy.sh                 # deploy the store (helper + TV channel included)
    ./deploy.sh gizzy-demo.zip  # deploy and install a package
    ./restore.sh gizzy-demo.zip # re-enable a package after a reboot

`deploy.sh` is what `./setup.sh` runs when `setup.installAppstore` is true in
`config.jsonc` (the default).  It rebuilds `store/tools/reghelper.zip`, builds
the TV store channel from `selector/` into the bundle as
`tools/gizzy-store.zip`, and the device's `setup.sh` syncs it into
`library/gizzy-store.zip` and installs it into the dev slot — so a fresh
device gets the daemon, helper and TV channel from one `./setup.sh` run.
It also rebuilds the gated BBC Sounds 581836 persistence package
(`webview/tools/build_pkg.py`) and uploads it with the matching desc cache;
`patchonly.sh` stages `/nvram/plugins/581836.zip` + `/nvram/desc_cache.json.gz`
and arms `persist:/poc_local`, so after the next reboot opening BBC Sounds
re-roots the device PC-free (store daemon + TV channel restored).
`BUNDLE_ONLY=1 ./deploy.sh` builds the bundle without running the chain.

### Persisted device (gated BBC Sounds already staged)

When `persist:/poc_local=1`, BBC Sounds loads its LOCAL `poc.html` and the PC
dev bridge can never come up, so the PC cannot push files until the device
re-roots itself.  `restore.sh` (and therefore `./setup.sh`) detects this: if
the bridge does not answer, it waits for the device's own PC-free chain to
bring up the dev-web mongoose on `:80` (digest `rokudev:rokudev`), reads the
store token from `/nvram/appstore/token` through it, prints the store URL,
token and `setup.log`/`install.log` tails, and exits 0 instead of hanging.
The wait retries up to 4 times: it waits for ECP to come back, polls devweb,
and relaunches channel 581836 whenever it is not foreground (the chain
occasionally trips the device watchdog, which reboots it).
The device chain runs `patchonly.sh` -> `setup.sh` -> `devweb.sh` ->
`install_store.sh` (see `store/README.md` "Device-side pitfalls" for the
htpasswd/SIGKILL/no-wget-T/setsid/PATH fixes that make this work after a
factory reset).

Then open `http://<device-ip>:18080/` and enter the PIN shown on the TV (or
the token from `/nvram/appstore/token`). The port is stored in
`/nvram/appstore/store.conf` (`PORT=...`).

## Reset to stock

With the store daemon running, `reset.sh` pushes a one-shot reset bundle
through the store self-update API (`STORE_TOKEN=<token> ./reset.sh [ip]`;
the token is also read from the newest `/tmp/restore.*/root.log`):

- restores the stock BBC Sounds 581836 package + desc cache and a cleaned
  BBC Sounds persist image (no `poc_local` / chain markers),
- wipes `/nvram/appstore`, `/nvram/incoming/dev*`, `/nvram/tools`,
  `/nvram/autostart`, `/nvram/tmp/pc_ip` and the dev/devlib registry,
  persist, cookies and locale data,
- **leaves `/nvram/system.conf.db` and `/nvram/CSOverride.json` alone** and
  reboots gracefully with `/sbin/reboot`.

Do not remove `/nvram/CSOverride.json` (`fw.plugins.syncall.always-fail=1`)
or force-reboot while resetting: letting the boot-time plugin sync run on a
mismatched state (or an unclean `/nvram` unmount) can drop the device into
guided setup / factory reset.

## On-TV store channel

`selector/` is a normal Roku channel (SceneGraph) that talks to the store
daemon on `127.0.0.1:18080`:

    ./selector.sh                                  # build /tmp/gizzy-store.zip
    STORE_TOKEN=<token> ./selector.sh               # ... and upload it to the library

Open it once from the web UI (or install it with the API). On launch it:

- generates a fresh 6-digit PIN, shows it on screen and hands it to the daemon
  (`/cgi-bin/api/pin`); the web UI accepts that PIN instead of the token,
- lists the packages in the library (hiding the store channel itself), with the
  selected app's channel poster,
- opens the selected app (`OK`) in the separate `devlib` slot, so the store stays installed in `dev`,
- opens the delete menu with `Info`: `OK` calls `api/delete` (removes the
  library package, its saved data and, if it is installed in `devlib`,
  uninstalls it from the device); `Left`/`Right` switches to delete saved
  data only (`api/delete_data`); `Back` cancels. Deleting saved data for the
  app installed in `devlib` briefly runs the bundled registry helper there,
  which wipes the devlib registry; the store channel relaunches itself when
  the helper finishes,
- polls `/cgi-bin/api/apps` every ~3 s while open and refreshes the list when
  it changes, so apps uploaded, installed or removed from the web UI appear
  without relaunching the channel (a changed listing triggers a full reload,
  icons included; unchanged polls do not rebuild the list or move focus),
- shows "No apps in the library yet" when there is nothing to open.
- talks to the store daemon over loopback; the daemon only allows the
  channel's own actions without the store token, and serves no shell CGI.

## Updating the store itself

The web UI has an **Update store** section (`POST /cgi-bin/api/selfupdate`)
that accepts either half of the appstore:

- `store.zip` (bundle of `store/` built like `deploy.sh` does) updates the
  daemon/web UI files in `/nvram/appstore` and `/tmp/appstore` and restarts
  the daemon; the page reloads and `status.store_version` shows the new
  version.
- `gizzy-store.zip` (built by `selector.sh`) replaces the library copy and
  installs the new store channel into the `dev` slot.

`api/delete?name=<pkg>` now also uninstalls the app from `devlib`
(`plugin_install` `mysubmit=DeleteLib`) when that package is the installed
one, and removes its saved data snapshot. Deleting the active dev-slot
package is refused; use Update store instead.

The official Roku `hello-world.zip` sample has been used to verify that
ordinary Roku apps install and launch through the channel.

## More than one app at a time (devlib slot)

Roku's dev installer also understands `mysubmit=InstallLib` ("Component
Library"), which installs a package into a second, independent plugin slot
named `devlib`. It is not listed in `/query/apps`, but it is a real channel:
`POST /launch/devlib` starts it, and it runs while the store keeps the `dev`
slot. The store uses this for its Open button:

- The TV channel asks the daemon to install the selected library package with
  `InstallLib`, then launches `devlib`.
- Each app's saved registry is isolated: `switch_app` saves the current
  app's registry to `/nvram/appstore/data/<pkg>/registry.json`, wipes the
  devlib registry and restores the target's snapshot (or starts empty when it
  has none). The web UI's Open button uses the same path.
- `devlib` holds one app at a time; the library keeps every package, so
  switching just reinstalls the chosen one.
- The store remains installed in `dev` and can be relaunched from the Home
  screen at any time.
- Verified with Roku's official `hello-world.zip` sample and the Gizzy demo:
  both ran as `devlib` while `Gizzy Store` stayed installed as `dev`.

Donor slots (replacing an installed channel's package) were an earlier
experiment; they are unreliable and the TV channel no longer uses them.
