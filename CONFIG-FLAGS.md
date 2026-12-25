# System config / flags audit - NowTV 3801UK (Roku OS)

Audit date: 2026-12-24, ~03:15. Sources: live device via rootcmd (root shell),
`/tmp/roku-poc/fresh-*` pulls, rootfs dump `~/backups/poc-20261224-rootfs/rt-root`,
static strings from `bin/ConfigService`, `lib/libConfiguration.so`,
`lib/libUILib.so`, `lib/libSystemConfigServiceUpdates.so`.
Full extracted key lists: `/tmp/roku-poc/dotted-keys2.txt` (dotted keys, 13004
raw, ~1100 real `fw.*` + 34 `svc.*` after fixing the regex to keep `-`/`_`),
`/tmp/roku-poc/sysconf.strings` (sysconf.db strings).

## How config works on this device

Two separate stores plus an override layer:

1. **fw.*/svc.* flags** (dotted lowercase keys) - read by firmware code through
   the ConfigService API. They are **not stored anywhere on the device**: a
   grep of all of /nvram for `fw.swup`, `syncall`, `force-keep-list` matches
   only our own scripts. Values arrive from the Roku cloud config service at
   boot and live in RAM. Defaults are baked into the binaries.
2. **system.conf.db** (`/nvram/system.conf.db`, 64 KB, live-written; plus
   `system.conf.persist.db` 12 KB and `timezones.conf.db`) - CamelCase
   key/value DB (plugin order, recent plugins, account/link state, boot
   counters). Managed by `linkdbedit` (`linkdbedit /nvram/system.conf.db -g
   <Key>` / `-s <Key> <value>`). These writes DO persist.
3. **CloudRegistry.json** (`/nvram/CloudRegistry.json`) - user preference
   flags synced from the account (accessibility.autoplay_enabled,
   audio.digital_format, ...). Not fw.* flags.

**ConfigService CLI** (real binary `/bin/ConfigService`, NOT a busybox applet;
the store busybox lacks it):

```
ConfigService -gb <key>=<default:true|false>   # get bool
ConfigService -gs <key>=<default>              # get string
ConfigService -so <key>=<value>                # set override
ConfigService -ro                              # reset all overrides
ConfigService -lo                              # list overrides
```

**Critical property (verified twice): `-so` overrides are RAM-only and are
WIPED BY REBOOT.** After the 02:59 reboot only two overrides remained,
`fw.swup.update.on.boot=false` and `fw.swup.update.on.boot.force=false` -
those are re-set in-process by the Application binary every boot (they exist
only in `bin/Application` strings, no init script sets them). There is no
on-device file that persists fw.* flags.

## Boot-time /nvram hooks (persistence surface)

Everything the init system will do with /nvram without dev mode:

| Hook | Gating | Usable? |
|---|---|---|
| `/nvram/debug_overlay/<path>` bind-mounted over any rootfs file (S21debugoverlay) | `dev=1` cmdline only | no (brick-risk hook, rejected) |
| `/nvram/autostart` full autostart script replacement (launch_app.sh) | `dev=1` only | no |
| `/nvram/S56sound` | dev context | no |
| USB `aq/`, `pq/` sideload (S20/S23) | `dev=1` or MFG | no |
| `/nvram/tools` | ? | unexamined |
| `/nvram/incoming` | store install drop dir | part of the normal store flow |
| system.conf.db / persist.db | none - always processed | yes (but no fw.* flags in it) |

Conclusion: **there is no non-dev persistent hook that runs code or config at
boot.** Every boot-time override mechanism (debug overlay, autostart
replacement, USB aq/pq) is `dev=1`-gated, and dev=1 is off the table.

## DNS path (relevant to the sync problem)

- dnsmasq (usr/sbin/dnsmasq) runs chrooted at /var/run/dnsmasq, started by
  `/etc/init.d/S50dns` with `-7 /etc/dnsmasq.d` (conf-dir, RO squashfs,
  single file `roku.conf`: port=53, bogus-priv, cache-size=300,
  `resolv-file=/tmp/dns/upstream`, interface lo+sbx_bridge).
- `/etc/hosts` and `/etc/dnsmasq.d` are bind-mounted into the chroot from the
  read-only rootfs - not editable.
- Upstream: `/tmp/dns/upstream` (`nameserver <dhcp dns>`, currently the router
  <router-ip>, which forwards to our dnslog). Regenerated every
  boot/connection by NetworkConnection / S64dnsip - not persistent.
- S50dns supports the debug overlay only for the rcla log rules file (and only
  under dev=1 anyway).

So the catalog domain cannot be persistently blackholed via dnsmasq config
either, without dev=1.

## fw.* flags relevant to plugin/channel sync (all exist in libUILib)

Set with `ConfigService -so`, RAM-only (re-apply every boot after root):

```
fw.channels.force-keep-list        # csv plugin ids the sync must keep
fw.channels.force-update-list      # csv plugin ids force re-download
fw.channels.ignore-list            # csv plugin ids sync ignores
fw.channels.add-list / remove-list / install-list / required-list
fw.channels.mod-cache-list
fw.channels.no-background-install-list
fw.channels.force-load
fw.plugins.syncall.always-fail     # make SyncAll fail early (tested: set ok)
fw.plugins.syncall.logprov(.interval.hours|.threshold)
fw.plugins.sync.channel-centric-ordering
fw.plugins.sync.descriptor-graph-ordering
fw.plugins.sync.flush-timeout-sec
fw.plugins.periodic-update.{min,max}-sleep-secs, sleep-min-clamp-secs
fw.plugins.screensaver-sync-suppressor-enabled
fw.plugins.purge.persistentdir.devid
fw.plugin.scan.remove-corrupted
fw.plugin.defer-launch-post-swup
fw.plugin.prestart.forced / .max
fw.plugin.readahead.forced / .max
fw.plugin_uri.cache.enabled
fw.service.plugin.cachedir.enable
fw.persist.mount.disabled / fw.persist.mount.fake
fw.syncall.watchdog.timeout
fw.idle.sync.jitter
svc.sync.enable
```

Set-but-useless-for-persistence: none of these survive reboot, and the boot
sync runs before any root exists, so they cannot protect the first boot after
a reboot. They are still useful mid-session (e.g. stop a launch-time
re-download while iterating).

## system.conf.db keys relevant to plugins (from the live db strings)

```
Boot/SyncSuccessCount=116          IdleSyncer/UpdateDeferTime
Channel/LaunchCount=522            LinkPluginSyncActive=false
Channel/ReloadCount=13             LastPluginRun=581836
ChannelStore/ActiveProfile=master  MigratePluginPersist
PluginOrder=...csv of ids...       Plugins/AddedFromConfig=272343,681045:
RecentPlugins=581836,11703,...     UnloadPluginList=...csv...
Plugins/Addon/* (DbgTools 773668, MediaPlayer 617829, SwDec 785014)
Plugins/UsageDay / Plugins/Invalid
ChannelStore/Profiles / DunningStatus
```

Editable via `linkdbedit` and persistent - but nothing here gates the sync
revert behavior; they record state, they don't configure it.

## Do the fw.* flags actually come from the cloud? (2026-12-24, 03:25)

Verified empirically, not just statically:

- Every sync-related flag read back via `ConfigService -gs` / `-gb` returns
  EMPTY/default (`fw.plugins.syncall.always-fail`, `fw.channels.*`,
  `svc.sync.enable`, `fw.persist.mount.disabled`, ...). The device is running
  on baked-in DEFAULTS - the cloud is not supplying values for these keys on
  this box.
- The UDC sync (Unified Device Config = SWUP + Config + Plugins, all in
  libUILib's ChannelStore/ConfigV2.cpp) fetches its data, not its flags, from
  the cloud: the catalog comes from `channels.roku.com` (visible in dns.log),
  the configv2 calls build a `.../cloudservices/...` URL (fragments
  `/cloudservices`, `https://api.staging.roku.com/`, `syncConfigV2 ... url=%s`
  strings). There is no per-boot cloud FLAG payload we could intercept or
  replay - `syncConfigV2` syncs config DATA; the flags that gate the sync are
  local defaults plus RAM overrides.
- `/nvram/serverblock{,4,5}` are the encrypted, cloud-SIGNED ServerBlock
  blobs (Roku::ServerBlock2v1 in Application/SdkLauncher/libDRM: load /
  decrypt_password / "serverblock%d verified OK"). A real remote
  server-blocking feature - but the blobs are signed, so we cannot forge one
  to blackhole the catalog.
- Consequence: "set our own cloud addr" cannot carry persistence either. Any
  fake config/catalog cloud still needs a DNS-level redirect on every boot,
  which is exactly the dependency we are removing.

## What this audit means for the persistence goal

1. Flag-based persistence is dead: no on-device store for fw.* flags, and
   the boot sync runs before any root session exists to re-set them.
2. Every persistent boot hook (debug overlay, autostart, aq/pq USB) is
   `dev=1`-gated - rejected by the brick-risk constraint.
3. The dnsmasq/upstream path is regenerated per boot - no persistent DNS
   blackhole without the overlay.
4. What DOES survive reboot and is ours: the **webview HTTP cache** (backed
   by the app's persist: storage). Proven 2026-12-24: the console exploit
   page restored from cache and its bridge came alive ~30 s after a relaunch,
   with no /tap/sounds fetch logged. The drop shell connects to the PC by raw
   IP (<pc-ip>:4466) - no DNS involved.
5. Therefore the persistence design that needs no DNS hijack: get a
   self-contained auto-running exploit page (inline harness+root JS, drop
   shell by raw IP) into the webview cache once (one-time, while the hijack
   is still available), after which every reboot + channel launch restores it
   and re-roots with the PC only listening. The gated-package swap and the
   catalog sync fight become unnecessary.

## dev=1 (2026-12-24, 03:30)

Can the dev flag that gates all /nvram boot hooks be set? No - not via any
file, flag, or env on device. It is injected by the MStar MBoot bootloader as
`${rokudevmode}` (first cmdline token); there is no persistent U-Boot env on
flash, and the decision most likely comes from the signed-firmware
certificate. Full details and the one officially-writable lead (the encrypted
PC partition via `pcedit`) are in NOTES.md "dev=1 deep dive".
