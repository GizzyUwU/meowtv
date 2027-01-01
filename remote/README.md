# Remote management (key-auth telnet shell + status dashboard)

Gated by `config.jsonc` `remote.*`.  Disabled unless `remote.enabled` is true;
the dashboard also needs `remote.dashboard`.  Everything is shipped in the
store bundle by `appstore/deploy.sh` and started by the device `setup.sh` on
every root cycle (boot action / chain).

## Key-auth remote shell (RootMyRoku-style telnetd)

The shell setup is the one from
[RootMyRoku](https://github.com/llamasoft/RootMyRoku)'s `remote/payload.sh`
(`enable_telnetd`): the device's static busybox runs

    busybox telnetd -l <LOGIN> -p <PORT>

and the login program execs the stock Roku `/sbin/loginsh` (`exec /bin/sh
--login`).  Instead of RootMyRoku's unauthenticated `/sbin/loginsh`, `<LOGIN>`
is our `login.sh` which does an Ed25519 challenge-response first:

    S: RSHD1 <hex 32-byte nonce>
    C: AUTH <hex 64-byte ed25519 signature of b"rshd-auth-v1:" + nonce>
    S: OK  (then /sbin/loginsh on a PTY)      or DENIED

`rkey` (`remote/src/main.rs`, static ARMv7, built by `remote/build.sh`) is the
device-side verifier: `rkey nonce` prints a nonce, `rkey verify` checks the
signature against `/nvram/appstore/remote/authorized_keys` (normal OpenSSH
`ssh-ed25519` lines).  No key -> `DENIED`.  Auth attempts are logged to
`/nvram/appstore/run/remote.log`.

### Keys and client

    # one-time: make a dedicated key (or use any existing ed25519 SSH key)
    python3 remote/rsh.py --genkey ~/.ssh/roku_remote_ed25519
    # put the printed line in config.jsonc remote.authorizedKeys, then deploy

    python3 remote/rsh.py -c 'id; uptime'   # one-shot
    python3 remote/rsh.py                   # interactive shell (raw tty)
    python3 remote/rsh.py --pubkey          # print the authorized_keys line
    python3 remote/rsh.py --device 10.0.0.5 --port 2326 --key ~/.ssh/id_ed25519

The client speaks telnet (refuses all IAC options, strips them from the
stream), signs the nonce with the private key (`cryptography`), then relays
the terminal.  Default key: `~/.ssh/roku_remote_ed25519`, else
`~/.ssh/id_ed25519`.  Device/port default to `config.jsonc` (SSDP / `remote.port`).

## Status dashboard

`http://<device>:18080/cgi-bin/dashboard` (store daemon CGI).  Config-gated:
`remote.enabled` + `remote.dashboard` must be true, otherwise 404.  Login
gated: `remote.dashboardUser` + `remote.dashboardPassword` must be set;
`deploy.sh` stores sha256(`roku-dashboard-v1:<user>:<password>`) and a random
session token in `remote.conf` (mode 600), never the plaintext password.  The
page asks for the password (POST) and sets an HttpOnly `rokudash` session
cookie for 1 day; `log out` clears it.  Empty password keeps the dashboard
locked (404).  Shows:

- device info (model, serial, software, uptime, active app) from ECP
- store port, library package count, free space
- software update block (`fw.swup.update.on.boot=false`)
- RootKu boot hook armed / root shell state
- key-auth remote shell state, port, key count and log tail
- boot-action framework status (`onboot.d` actions, exit codes, durations)

Auto-refreshes every 10 s; read-only.

## Config (`config.jsonc`)

    "remote": {
      "enabled": true,        // master switch: deploy rkey/keys, start telnetd, enable dashboard
      "port": 2326,           // telnetd port (default 2326; RootKu rs keeps 8023)
      "dashboard": true,      // serve /cgi-bin/dashboard (also needs enabled)
      "dashboardUser": "admin",
      "dashboardPassword": "…", // login gate; empty = dashboard stays locked
      "authorizedKeys": [     // OpenSSH ssh-ed25519 lines
        "ssh-ed25519 AAAA... comment"
      ]
    }

`appstore/deploy.sh` turns this into bundle files `remote.conf`
(`REMOTE_ENABLED`, `REMOTE_PORT`, `REMOTE_DASHBOARD`,
`REMOTE_DASHBOARD_USER`, `REMOTE_DASHBOARD_HASH`, `REMOTE_DASHBOARD_TOKEN`)
and `authorized_keys`, plus `remote/rkey` + `remote/login.sh`.  Device
`setup.sh` copies them to `/tmp/appstore/remote/` (exec) and
`/nvram/appstore/remote/` (keys), and starts telnetd in the real root
namespace on `remote.port` when enabled with at least one key.  `remote.conf`
is chmod 600 because it holds the session token.

## Files

    src/main.rs              rkey: Ed25519 nonce/verify helper (static ARMv7)
    build.sh                 cargo build --target armv7-unknown-linux-musleabihf -> appstore/store/remote/rkey
    rsh.py                   PC client (interactive / -c one-shot / --genkey / --pubkey)
    ../appstore/store/remote/login.sh     telnetd login program (key auth -> /sbin/loginsh)
    ../appstore/store/remote/rkey         built verifier (gitignored, built by deploy.sh if missing)
    ../appstore/store/www/cgi-bin/dashboard   status dashboard CGI (config + password gated)
