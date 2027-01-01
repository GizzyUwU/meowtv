# MeowTV

MeowTV is a setup to gain root access and install custom channels on NowTV devices, specifically the 3801UK. This may work on other Roku devices or other NowTV devices, but there is no guarantee.

## Heavily vibe-coded warning
While some of this I did myself, it heavily relied on the use of AI, including SubQ Savant, DeepSeek V4.1 Flash and some other AI models. Even this README is mostly written with AI. I kept all of the AI's MD files in the repo in case anyone wants to modify this project.

## Quick start

    sudo ./setup.sh <nowtv-ip>   # starts everything, asks you to reboot the NowTV,
                                # waits for ECP, then stays in the foreground
                                # (Ctrl-C stops it; it re-runs through sudo itself)
    sudo ./setup.sh status      # from another terminal
    sudo ./setup.sh stop
    sudo ./setup.sh dns         # keep ONLY the DNS hijack running (no device),
                                # e.g. across a NowTV reboot while doing other work
    sudo ./setup.sh dns-stop

Then point the device DNS at this PC and open the target app. The console on
the TV runs the OOB harness and the root stage; `setup.sh` already runs the
listener that receives the shells.

The target apps need to be BBC ones. Specifically, this exploit is made to work with BBC iPlayer and BBC Sounds because they use a very old WebKit engine.

The NowTV IP is required for ECP and the appstore deploy. The DNS hijack
answers the hostname for every client that queries this PC, so the device's
DNS needs to point at the PC.

This can be flaky, so if a reboot happens, just try again.

This has been confirmed to work on software version 16.0.4 (16.0.4.853) but may not work in the future.

## How It Works

### The Web Engine
BBC iPlayer/Sounds appear to use a 2012-era QtWebKit engine (the webhost process reports QtWebKit 4.10) based on the bugs present, though I can't fully confirm this. The exploit uses WebKit bug 160680, which shares the same root cause as CVE-2012-3748, to get an out-of-bounds read and write.

### Mali Utgard GPU Kernel Driver
This is the GPU driver used for NowTV 3801UK and it has a bug that frees a `mali_mem_allocation` while a VMA still references it, so we reclaim it with a fake object. The reclaim turns a `list_del` into an arbitrary write which overwrites `security_ops` with a fake table in a user page. A `prctl` call then runs `commit_creds(&init_cred)` for root, with us restoring `security_ops` afterwards. This is also the same primitive used again to zero grsec's chroot globals and patch libSecurity through the page cache. This closely matches CVE-2022-34830 but it's not confirmed to be the exact same bug.

### libSecurity and the permission patch
`patch6` patches libSecurity in the running Application process so permission checks pass. Combined with changing `Developer/Installer` and `Developer/Agree` in `/nvram/system.conf.db`, this unlocks the dev installer, which on NowTV devices is supposed to be fully inaccessible.

### Custom App Store
The custom app store needed some modifications to the developer setup. Stock mongoose in Application rejects POST requests to `plugin_install` with `Invalid action` (HTTP 577 for larger bodies) because `/nvram/incoming/swup_check` is missing or stale, which makes `plugin_install` route the request to its software-update handler instead of the install handler. To get around this, a custom mongoose dev server is run with `nopoly.so` preloaded (it overrides the `ToolsCryptoConcur` polyRead assert that otherwise kills `plugin_install`) and a fresh `swup_check`, allowing `plugin_install` to accept the upload and work.

The custom app store then allows multiple dev apps to be installed through root. It keeps every package in its library and runs one app at a time in a second dev slot (`devlib`) while the store stays in `dev`. Because all apps in a slot share one registry namespace, it snapshots each app's data with a root helper and swaps the target's snapshot in before launching, so apps can't read each other's registry data.

### Persistence

`config.jsonc` selects the method with `persistence.method`:

- `"bootHook"` (default): **RootKu boot hook** — main-namespace uid 0 at boot,
  no app/DNS/dev needed. It uses the `safe_mode_util.sh` `eval` boot hook
  found by the RootKu project
  ([write-up](https://garbagebuild.github.io/rootku.html),
  [source](https://github.com/ghostlabsus/rootku)); the `:8023` shell server
  (`rs`) is RootKu's freestanding static ARM shell server. `/etc/autostart`
  sources `/bin/launch_app.sh` as root, which sources `/bin/safe_mode_util.sh`;
  its `params()` reads `/nvram/bootloop_recovery.cfg` and runs
  `eval "$1=$val"`. A line
  `BootLoopCount=0$(sh /nvram/persist_boot/hook.sh >/dev/null 2>&1)` therefore
  runs as uid 0 on every boot — this path is **not** `dev=1`-gated. `hook.sh`
  serves a root shell on `:8023` (`rs`) and keeps the armed cfg restored when
  Application/`libUILib` rewrites it. `onboot.sh` is a boot-action framework:
  the enabled scripts in `/nvram/persist_boot/onboot.d/*.sh` run in parallel,
  each with its own timeout, log and status file, so one slow or failing
  action never blocks the rest (config from `config.jsonc` `boot.*`, shipped
  as `onboot.conf`; status/logs at `GET /cgi-bin/api/onboot?t=<token>`). Its
  bundled `appstore` action follows the persisted config values: when
  `setup.installAppstore` is true it restores the static busybox from
  `/nvram/appstore/busybox.gz`, waits for Application, and re-runs
  `appstore/store/setup.sh` on every boot (extracting the bundled `patch6.gz`
  to re-apply the hasPerm bypass, then starting the store daemon, applying
  persisted `device.bootApp`, and reinstalling the Gizzy Store channel after
  the boot prune). When
  `setup.installAppstore` is false or `persistence.method` is `"gated"`, that
  boot auto-install is skipped. Installed by `appstore/store/setup.sh` from
  `appstore/store/persist_boot/`; see its README. In this mode the gated BBC
  Sounds package is not built, staged or armed (an existing backup's
  `persist:/poc_local` flag is cleared).
- `"gated"` (backup): **Gated BBC Sounds package.** The stock 581836 package
  is replaced with a forged, gated version that boot sync can't tell from the
  stock app: it keeps the stock manifest version and TLV checksum the same,
  and the store patches the 581836 record in the device's live
  `/nvram/desc_cache.json.gz` on the fly so its `sha256`/`sz` match the gated
  zip. At boot the device builds its plugin status from that descriptor cache
  and sends it to UDC, which answers "No plugins update", so the device never
  fetches from `channels.roku.com` and never re-downloads the stock package
  until an app update. `deploy.sh` builds/bundles it, `patchonly.sh` and store
  `setup.sh` stage it atomically and arm `persist:/poc_local`; opening BBC
  Sounds then re-roots the device PC-free.

Any value other than `"gated"` (aliases `gatedPackage`, `bbcSounds`, `sounds`)
selects `"bootHook"`. The selection flows from `config.jsonc` through
`setup.sh` / `appstore/deploy.sh` -> `restore.sh` -> bundle `persist_method` and
`/tmp/own/persist_method`; the bundle also carries `install_appstore` and
`bootapp` from `setup.installAppstore` / `device.bootApp`, which the boot hook
reapplies on every boot. Switching an already-hooked device to `"gated"`
stages the backup without removing the existing boot hook; switching back to
`"bootHook"` stops arming the gated wrapper.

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

## Remote management

Gated by `config.jsonc` `remote.*` (disabled unless `remote.enabled`):

- **Key-auth remote shell** — the RootMyRoku-style telnet shell setup
  ([RootMyRoku](https://github.com/llamasoft/RootMyRoku) `remote/payload.sh`):
  `busybox telnetd -l <login> -p <port>` (default port 2326; RootKu `rs` keeps
  8023).  The login program is our key-auth `remote/login.sh` instead of
  RootMyRoku's unauthenticated `/sbin/loginsh`: it sends an Ed25519 nonce,
  verifies the signature with the static `rkey` helper against
  `remote.authorizedKeys`, then execs the stock `/sbin/loginsh`.

      python3 remote/rsh.py -c 'id'    # one-shot (uses ~/.ssh/roku_remote_ed25519)
      python3 remote/rsh.py            # interactive
      python3 remote/rsh.py --genkey ~/.ssh/roku_remote_ed25519

- **Status dashboard** — `http://<device>:18080/cgi-bin/dashboard` on the store
  daemon (needs `remote.dashboard`; password login from
  `remote.dashboardUser` / `remote.dashboardPassword` sets a session cookie):
  device info, store, update block, RootKu boot hook, remote shell state/log
  and the `onboot.d` boot-action status.

`appstore/deploy.sh` ships `remote.conf`, `authorized_keys`, `remote/rkey` and
`remote/login.sh` in the store bundle; the device `setup.sh` starts/stops
telnetd on every root cycle.  See `remote/README.md`.

## Config

`config.jsonc` at the workspace root is the single config for all subfolders:

- `network.hostname` / `network.port` - the name the DNS hijack points at this
  PC and the public HTTP port `site.py` listens on (default 80, plain HTTP);
  `network.backendPort` is the internal webview server port (default 3002)
- `network.blockAds` - block ad/telemetry and firmware-update domains the
  NowTV resolves (`ads.roku.com`, `display.ravm.tv`,
  `instream.web.roku.com`, `logs.roku.com`, `sw-update.cs.roku.com`,
  `tvupdate.roku.com`; list in `webview/hijack/blocklist.txt`) on the PC DNS
  server (`dnslog.py`, 0.0.0.0/::) and on the device itself: `deploy.sh` ships
  the list as `dnsblock.txt` and `store/setup.sh` starts dnsmasq with
  `address=/domain/0.0.0.0` + `::` lines for it (plus the on-device
  `fw.swup.update.on.boot=false` ConfigService block). On by default;
  Roku/NowTV APIs, search, images and channel installs/updates
  (`channels.roku.com`, `plugins.roku.com`) are not blocked
- `device.ip` - the NowTV/Roku IP (ECP on `:8060` and the appstore deploy);
  the IP given to `setup.sh` overrides it
- `setup.installAppstore` - `setup.sh` also runs `appstore/deploy.sh`
- `persistence.method` - `"bootHook"` (default) or `"gated"` backup; see
  Persistence above
- `boot.enabled` / `boot.defaultTimeout` / `boot.actions` - RootKu boot hook
  actions (`onboot.d/*.sh`): global switch, default per-action timeout, and
  per-action `enabled` / `timeout` overrides (e.g. `boot.actions.appstore`);
  see `appstore/store/persist_boot/README.md`
- `remote.enabled` / `remote.port` / `remote.dashboard` /
  `remote.dashboardUser` / `remote.dashboardPassword` / `remote.authorizedKeys`
  - remote management gate: key-auth telnet shell (RootMyRoku-style busybox
  telnetd + key login, default port 2326) and the password-gated store
  dashboard page; see `remote/README.md`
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
