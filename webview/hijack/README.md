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

`dnslog.py` answers only the hijacked name and forwards every other query
upstream, so CDN traffic keeps working.

Usage:

    ../../setup.sh start <nowtv-ip>   # dnslog + webview server
    ../../setup.sh status
    ../../setup.sh stop
