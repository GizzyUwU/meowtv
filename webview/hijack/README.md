# DNS hijack

Only DNS is needed: the device resolves the target name to this PC, and the
webview server (`server.py`) answers on the configured port (plain HTTP, no
TLS, no certificates).

    device --DNS--> PC:53 (dnslog.py)   www.live.bbctvapps.co.uk -> PC IP
    device --HTTP--> PC:<network.port>   server.py (console + exploit)

Started by `../../setup.sh` from the workspace root, configured from
`../../config.jsonc` (workspace root):

- `network.hostname` - name to hijack
- `network.port` - port the webview server listens on (default 80)
- `network.blockAds` - block ad/telemetry domains (default `true`)

`dnslog.py` answers the hijacked name and forwards every other query upstream,
so CDN traffic keeps working.  With blocking on, domains in `blocklist.txt`
(one suffix per line; subdomains match) get `0.0.0.0` / `::` instead of being
forwarded.  The default list is the ad/telemetry and firmware-update hosts
this NowTV actually references (`ads.roku.com`, `display.ravm.tv`,
`instream.web.roku.com`, `logs.roku.com`, `sw-update.cs.roku.com`,
`tvupdate.roku.com`); channel package CDNs (`channels.roku.com`,
`plugins.roku.com`) stay unblocked so channels keep updating.  `--no-block`
disables blocking, `--blocklist FILE` uses another list.  The same list is
shipped in the store bundle (`dnsblock.txt`) and applied on-device by
`appstore/store/setup.sh` via dnsmasq `address=` entries, so the device keeps
the block even when the PC DNS server is not in use.

Usage:

    ../../setup.sh start <nowtv-ip>   # dnslog + webview server
    ../../setup.sh status
    ../../setup.sh stop
