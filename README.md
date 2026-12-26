# Roku / NowTV WebView PoC workspace

Two independent git repos plus a workspace setup script:

    setup.sh     start/stop everything: DNS hijack, webview server, root listener
    webview/     WebView console UI, JS exploit chain, PC-side root listener
    appstore/    on-device app store (root daemon + web UI + TV channel)

## Quick start

    sudo ./setup.sh <nowtv-ip>   # starts everything, asks you to reboot the NowTV,
                                # waits for ECP, then stays in the foreground
                                # (Ctrl-C stops it; it re-runs through sudo itself)
    sudo ./setup.sh status      # from another terminal
    sudo ./setup.sh stop
    sudo ./setup.sh dns         # keep ONLY the DNS hijack running (no device),
    sudo ./setup.sh dns-stop    # e.g. across a NowTV reboot while doing other work

Then point the device DNS at this PC and open the target app. The console on
the TV runs the OOB harness and the root stage; `setup.sh` already runs the
listener that receives the shells.

The NowTV IP is required and scopes the DNS hijack (only that client gets
the hijacked answer); it's also used for the appstore deploy.

## Persisted device

If the device already has the gated BBC Sounds 581836 package staged
(`persist:/poc_local=1`), opening BBC Sounds runs the on-device root chain by
itself and the PC dev bridge never comes up.  `sudo ./setup.sh` handles this:
when the bridge does not answer it waits for the device's dev-web mongoose on
`:80`, reads the store token from `/nvram/appstore/token`, and prints the
store URL, token and setup/install logs instead of hanging.  The device-side
scripts carry the required fixes (recreating `/nvram/mongoose/.htpasswd`,
SIGKILL for busybox httpd/mongoose, no `wget -T`, setsid'd setup.sh, PATH in
the PC-free chain).  The full root-cause write-up and a do-not-regress
checklist are in `HANDOFF.md` ("Persisted-device chain") and
`appstore/store/README.md` ("Device-side pitfalls").

Persistence is entirely on-device and does **not** need the DNS hijack or a
blocked catalog: on every root cycle `appstore/store/setup.sh` patches the
device's current `/nvram/desc_cache.json.gz` in place, changing only the
581836 record's `sha256`/`sz` to the gated zip (all other records/fields,
including the catalog version, are kept), so the device reports no plugin
update at boot and the boot sync never fetches `channels.roku.com`. See `CONFIG-FLAGS.md` ("2026-12-26 update") and
`NOTES.md` ("Session 2026-12-26 ~13:00-14:10"). Do not rely on fw.* flags
for persistence.

## Store CLI and backups

With the store daemon running, `appstore/push.sh` pushes packages from the PC
(a local zip or a URL - URLs are downloaded on the PC with curl, so https
works), lists/checks the store, and exports/restores a full backup:

    ./appstore/push.sh app.zip          # upload to the store library
    ./appstore/push.sh <url>            # download on the PC, then upload
    ./appstore/push.sh list | status
    ./appstore/push.sh backup [out.zip] # library + app data snapshots
    ./appstore/push.sh restore out.zip

The web UI has the same Backup card (Export backup / Restore backup) and an
Install-from-URL box in Add package (device-side `http://` only; the device
busybox has no TLS).  See `appstore/README.md` ("PC CLI") and
`appstore/store/README.md` ("Backup, restore and URL install").

## Config

`config.jsonc` at the workspace root is the single config for all subfolders:

- `network.hostname` / `network.port` - what the DNS hijack points at this PC
  and where the webview server listens (default 80, plain HTTP)
- the NowTV IP given to `setup.sh` is used for ECP (`:8060`) and the appstore
  deploy, not for DNS: `dnslog.py` answers the hijacked name for any client
- `network.deviceIp` - the NowTV/Roku IP (appstore deploy)
- `setup.installAppstore` - `setup.sh` also runs `appstore/deploy.sh`
- `listeners.externalTerm.enabled` / `.port` - opt-in root terminal (`netshd`; default port 2324, the workspace config uses 2325)
- `device.ecpMode` / `device.developerMode` - optional, applied from the root
  shell without the remote: ECP mode (`limited`/`permissive`/`default`) and
  developer rekey (`on`). Independent of the appstore
- `device.launchApp` - app id `setup.sh`/`restore.sh` auto-launch over ECP
  after reboot; `""` (the default) disables auto-launch and you open the app
  on the TV yourself. Set it to an app id to auto-launch it, e.g. `581836`
  (the BBC Sounds root-exploit wrapper); it warns and continues if ECP refuses
- `device.bootApp` - app the device itself auto-launches at boot; the device
  `setup.sh` writes it to `fw.auto-launch-channel.id` in
  `/nvram/ServiceConfig.json` (stock value `26614` = NOW). `""` (the default)
  clears the setting so nothing auto-launches; e.g. `"581836"` boots the
  BBC Sounds root-exploit wrapper, `"dev"` the Gizzy Store channel
- `listeners.drop` / `listeners.root` - ports the exploit needs (always started)
- `verboseLogs`, `timestamps`, `logLimit`, `autoRun`, `pcIp`, ...

Each repo has its own README. The original research tree is kept in
`~/backups/poc-20261221-214647/`.
