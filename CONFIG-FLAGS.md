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

Superseded by the 2026-12-26 update below (the webview-cache idea in items
4-5 was debunked on 2026-12-24; the gated package + matching descriptor
cache is the on-device persistence path).

1. The fw.* flags are NOT needed for persistence: the gated BBC Sounds
   package survives the boot sync on its own when the descriptor cache
   record matches the installed zip (see below).
2. Every persistent boot hook (debug overlay, autostart, aq/pq USB) is
   `dev=1`-gated - rejected by the brick-risk constraint.
3. The dnsmasq/upstream path is regenerated per boot - there is no persistent
   DNS blackhole on device, and persistence must NOT depend on one.
4. What DOES survive reboot and is ours: the gated BBC Sounds 581836 package
   (with `persist:/poc_local=1`) plus the matching `/nvram/desc_cache.json.gz`
   and `/nvram/appstore/desc-patched.gz` copy. No DNS hijack or DNS blocking
   is required at boot.

## 2026-12-26 update: override store vs ServiceConfig.json (verified live)

The earlier "no on-device store for fw.* flags" conclusion was about the
wrong file. The facts, re-verified on the NowTV (<device-ip>):

- **`/nvram/ServiceConfig.json` is the cloud ConfigV2 cache, NOT the
  ConfigService override store.** Writing `fw.channels.force-keep-list` /
  `fs.system.desc-cache-idle-sync` into its `"config"` dict does nothing to
  ConfigService. It is also useless as a cleanup target: at boot the device
  refreshes the cloud config and puts those keys back.
- **The real persistent override store is the `ConfigServer/Overrides` row
  in `/nvram/system.conf.db` (plain store, base64 JSON).** `ConfigService -so
  <key>=<value>` writes it; Application's ConfigService init reads it at boot
  (libConfiguration `Attribute 0x84`). Verified live: `-so
  fw.channels.force-keep-list=581836` was still in `ConfigService -lo` after
  a reboot. It is cleaned again with `ConfigService -ro` + re-setting the two
  SWUP flags (setup.sh does this if it ever sees the key).
- `/nvram/CSOverride.json` and `/nvram/config_service/SafeModeOverride.json`
  are watched by libSystemConfigServiceUpdates, but in the live test a
  CSOverride.json that existed before boot was NOT applied at boot
  (`ConfigService -lo` did not show it). Do not use it for boot persistence.
- `system.conf.persist.db` raw rows are never scanned for fw.* overrides, and
  `Cfg/MigrationChecksum` is only a legacy text-migration marker - not an
  adoption gate.

### Persistence mechanism that is actually used (on-device, no DNS)

1. `webview/tools/build_pkg.py` builds the gated 581836 package keeping the
   stock manifest version and TLV checksum, plus a fallback seed
   `desc-patched.gz` (the old `desc-orig.gz` snapshot with the 581836 record's
   `sha256`/`sz` set to the gated zip).  The seed is ONLY used when
   `/nvram/desc_cache.json.gz` is missing.
2. `appstore/patchonly.sh` stages `/nvram/plugins/581836.zip` and keeps the
   seed in `/nvram/appstore/desc-patched.gz`; it does NOT overwrite the live
   descriptor cache.  `persist:/poc_local=1` is armed.
3. **On the fly:** `appstore/store/setup.sh` (`match_desc_cache`) reads the
   device's CURRENT `/nvram/desc_cache.json.gz`, keeps every record and every
   field (catalog version `cv`, `v`, config hash, other channels) as the
   device has them, and rewrites ONLY the 581836 record's `sha256`/`sz` to the
   installed gated zip.  This keeps the descriptor cache compatible with
   newer catalog updates instead of reverting it to an old build-time
   snapshot.  It runs on every root cycle (PC-driven and PC-free); when the
   record already matches it is a no-op, and the regenerated cache is also
   saved as the `/nvram/appstore/desc-patched.gz` seed.
4. At boot the device builds its plugin status from the descriptor cache and
   sends it to the UDC cloud.  With the 581836 record at the device's current
   catalog version and its `sha256`/`sz` equal to the installed gated zip,
   the cloud answers "No plugins update" -> the boot sync never fetches
   `channels.roku.com` and never re-downloads stock.  The launch-time checksum
   check also passes (record sha/sz == zip).
5. Verified across reboots with normal DNS (dnslog only intercepting the BBC
   host, catalog DNS reachable), with the ServiceConfig flags removed and no
   override set: zero `channels.roku.com` queries from the device at boot,
   gated zip and desc cache unchanged, BBC Sounds loads the local poc.html
   and runs the PC-free chain (store + dev channel restored).  Also verified
   on device that a new gated zip with a different sha256/sz is matched by
   patching the live desc cache on the fly (only sha256/sz change; `cv` kept).

Caveat: if Roku publishes a new BBC Sounds version, the cloud plugin status
differs from the device's descriptor cache and a boot sync may still refresh
the catalog once.  Once the device has the new descriptor cache, the next
root cycle patches its 581836 sha/sz to the gated zip so following boots keep
it; if the gated package itself was replaced, re-stage it with
`./appstore/deploy.sh` or a store bundle.  No flag is involved in either
direction.

**Rule:** persistence must work fully on device. Never make it depend on the
PC DNS hijack, on blocking `channels.roku.com`, or on fw.* flags.

## dev=1 (2026-12-24, 03:30)

Can the dev flag that gates all /nvram boot hooks be set? No - not via any
file, flag, or env on device. It is injected by the MStar MBoot bootloader as
`${rokudevmode}` (first cmdline token); there is no persistent U-Boot env on
flash, and the decision most likely comes from the signed-firmware
certificate. Full details and the one officially-writable lead (the encrypted
PC partition via `pcedit`) are in NOTES.md "dev=1 deep dive".
