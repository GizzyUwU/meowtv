# WebView PoC

A self-contained PoC for the NowTV / Roku WebView (Qt WebKit / JSC on ARMv7):
a web console that loads the working exploit chain, runs it inside the
webview and streams a live text log.

This is the working chain only. All the historical probe stages live in the
research backup, not here.

## Layout

    public/index.html    console page (loaded by the webview)
    public/console.js    full-screen console: runs the chain, live log
    public/config.js     config defaults/merge helpers
    public/telly.js      Roku TV UI helpers (not loaded by the console)
    public/tap.js        TAP shim
    public/app.js        dev bridge inside the webview (/__cmd, /__result)
    exploit/harness.js   OOB harness: sort UAF -> OOB array -> window.__nc
    exploit/root.js      root shell: writes the drop payload, execve()s it
    payloads/            native pieces used by the PC side (drop shell,
                         Mali exploit, unlock, patch6, busybox, netshd)
    payloads/netshd.c    TCP root shell daemon (real PTY per connection)
    payloads/term.sh     mounts devpts and starts netshd after root
    tools/root_patch.py  PC listener: receives the shells, patches, runs scripts
    tools/devsh.py       one-shot command over the netshd port (config port)
    tools/termsh.py      interactive raw-terminal client for netshd
    hijack/dnslog.py     DNS hijack: resolves the target name to this PC
    server.py            dev bridge / static server (python3, stdlib)
    tools/jsrun.mjs      send JS to the webview through the dev bridge

The workspace setup script (`../setup.sh`) starts the DNS hijack and this
server; see the workspace README.

## Running

1. Workspace root: `./setup.sh` starts the DNS hijack, the webview server and
   the root listener (see `../config.jsonc`).
2. Device: point its DNS at the PC and open the target app.
3. Console on the TV: **Run all** -> OOB harness -> root shell. The drop
   payload connects back to the PC; the root listener started by `setup.sh`
   takes it from there.

The console can also be driven remotely: `tools/jsrun.mjs` sends JS through
the dev bridge (`POST /__cmd`, `GET /__wait`); clients can also connect to
`ws://<pc>:3002/__ws?client=dev` and send `{type:'js', code}` commands.

## Config

`../config.jsonc` (workspace root) is read by both the console UI and
`tools/root_patch.py`.
The console toggles write it back via `POST /__config`; it is also cached in
`localStorage` on the device.

| key | default | meaning |
|-----|---------|---------|
| `network.hostname` | `www.live.bbctvapps.co.uk` | name the DNS hijack points at the PC |
| `network.port` | `80` | port the webview server listens on |
| `network.blockAds` | `true` | PC DNS server blocks the ad/telemetry domains in `hijack/blocklist.txt` (answers 0.0.0.0/::) |
| `setup.installAppstore` | `false` | workspace `setup.sh` also runs `appstore/deploy.sh` |
| `device.ecpMode` | `""` | after root: set ECP mode (`limited`, `permissive`, `default`); empty leaves it. Takes effect after Application restarts |
| `device.developerMode` | `""` | after root: `on` rekeys the developer id (`genkey` on :8080); `off` is not supported |
| `device.launchApp` | `""` | app id `setup.sh`/`restore.sh` auto-launch over ECP after reboot; `""` disables (open the app manually), e.g. `"581836"` for the BBC Sounds exploit wrapper |
| `device.goHome` | `true` | send ECP Home when the root session ends (set `false` if the shell dies on your device) |
| `device.showConsole` | `false` | after root, relaunch the wrapper once so the console shows the log again |
| `device.consoleWatch` | `true` | device-side watchdog: relaunch the console and keep re-opening it for the boot |
| `autoRun` | `false` | run the chain on page load |
| `verboseLogs` | `false` | extra progress lines in the log |
| `timestamps` | `true` | prefix log lines with a timestamp |
| `logLimit` | `500` | lines kept in the on-screen log |
| `pcIp` | local LAN IP | where the drop payload connects back |
| `listeners.drop.port` | `4466` | drop shell port |
| `listeners.root.port` | `5566` | root shell port |
| `listeners.externalTerm.enabled` | `false` | start `netshd` root terminal on :2324 |
| `listeners.externalTerm.port` | `2324` | external terminal port |
| `exploit.harness` | `/exploit/harness.js` | OOB stage |
| `exploit.root` | `/exploit/root.js` | root stage |

External root listeners that the exploit does not need (the `netshd`
terminal) are **off by default**. Set `listeners.externalTerm.enabled` to
`true` (or toggle *External terminal* in the console) to enable it.

## External root terminal (`netshd`)

After root, `root_patch.py` runs `term.sh` on the device: it mounts a fresh
devpts instance at `/tmp/ptsnew`, uploads/starts `netshd` on
`listeners.externalTerm.port` (the workspace `config.jsonc` uses **2325**),
and runs a loopback selftest. `netshd` allocates a real devpts PTY per TCP
connection (`setsid` + `TIOCSCTTY` + `/tmp/own/busybox sh -i`) and relays
socket <-> pty master. Busybox ash needs a controlling tty; without one it
exits silently, which was the cause of the earlier empty shells.

The app sandbox session can tear down its `/tmp` after the root session ends.
`netshd` keeps a copy of busybox in its BSS (`g_bb_store`) and rewrites
`/tmp/own/busybox` (checking ELF magic) and remounts devpts on demand.

From the PC:

    python3 tools/termsh.py                 # interactive shell in a terminal
    python3 tools/devsh.py 'id; uname -a'   # one-shot command

Both read the port from `../config.jsonc` (`ROKU_HOST` overrides the host).
`termsh.py` uses raw tty mode and can be launched in its own terminal, e.g.
`kitty python3 tools/termsh.py`.

`patch6` also clears the grsec chroot task-hiding globals, so after the patch
`/proc/1/root` resolves to the real rootfs (`/nvram`, `/bin/sh`, `/www`).
The root shell itself still lives in the app session's chroot/mount view;
programs can be launched in the real root namespace with
`chroot /proc/1/root ...` (the appstore uses this to run its daemon).

## Notes

- ES5 only: the webview is an old Qt WebKit / JSC (no `let`, arrows, `Promise`).
- Logs are mirrored to the PC server and persisted in
  `/tmp/roku-poc/history.log`, so after the webview dies the relaunched console
  shows what happened (and keeps following new events).
- The harness leaks addresses and builds an OOB array (`window.__nc`); the root
  stage uses it to write and execute a native payload.
- The drop payload connects to the fixed `pcIp`/port, patched into
  `exploit/root.js` at load time by the console.
