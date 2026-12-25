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
- `listeners.drop` / `listeners.root` - ports the exploit needs (always started)
- `verboseLogs`, `timestamps`, `logLimit`, `autoRun`, `pcIp`, ...

Each repo has its own README. The original research tree is kept in
`~/backups/poc-20261221-214647/`.
