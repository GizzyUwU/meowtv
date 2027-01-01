#!/usr/bin/env python3
"""Key-auth remote shell client for the NowTV (RootMyRoku-style telnetd).

The device runs `busybox telnetd -l /tmp/appstore/remote/login.sh -p <port>`.
The login program sends an Ed25519 nonce, we sign it with our SSH key and it
hands us /sbin/loginsh.  Uses the same config.jsonc as the other tools.

usage: rsh.py [options] [command]
       rsh.py --genkey ~/.ssh/roku_remote_ed25519
       rsh.py --pubkey

options:
  --device IP   NowTV IP (default: config.jsonc / SSDP)
  --port N      telnet port (default: config.jsonc remote.port, 2326)
  --key PATH    Ed25519 private key (default ~/.ssh/roku_remote_ed25519)
  -c CMD        run one command and print its output
"""
import argparse
import os
import select
import socket
import sys
import termios
import time
import tty

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "webview", "tools"))
try:
    import devnet  # noqa: E402
except Exception:  # pragma: no cover
    devnet = None

DOMAIN = b"rshd-auth-v1:"
IAC, DONT, DO, WONT, WILL, SB, SE = 255, 254, 253, 252, 251, 250, 240
MARK = "__RSHD_DONE__"


def default_key():
    for p in ("~/.ssh/roku_remote_ed25519", "~/.ssh/id_ed25519"):
        p = os.path.expanduser(p)
        if os.path.isfile(p):
            return p
    return os.path.expanduser("~/.ssh/roku_remote_ed25519")


def load_key(path):
    from cryptography.hazmat.primitives import serialization
    with open(os.path.expanduser(path), "rb") as f:
        return serialization.load_ssh_private_key(f.read(), password=None)


def pubkey_line(key, comment="roku-poc remote"):
    from cryptography.hazmat.primitives import serialization
    pub = key.public_key().public_bytes(
        serialization.Encoding.OpenSSH, serialization.PublicFormat.OpenSSH
    ).decode()
    return "%s %s" % (pub, comment)


def cmd_genkey(path):
    from cryptography.hazmat.primitives import serialization
    from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
    path = os.path.expanduser(path)
    if os.path.exists(path):
        sys.exit("!! %s exists" % path)
    key = Ed25519PrivateKey.generate()
    pem = key.private_bytes(
        serialization.Encoding.PEM,
        serialization.PrivateFormat.OpenSSH,
        serialization.NoEncryption(),
    )
    with open(path, "wb") as f:
        f.write(pem)
    os.chmod(path, 0o600)
    line = pubkey_line(key)
    with open(path + ".pub", "w") as f:
        f.write(line + "\n")
    print(line)


def get_device(explicit):
    if explicit:
        return explicit
    if os.environ.get("DEVICE_IP"):
        return os.environ["DEVICE_IP"]
    if os.environ.get("ROKU_HOST"):
        return os.environ["ROKU_HOST"]
    if devnet is not None:
        cfg = devnet.load_jsonc(devnet._config_path())
        return devnet.resolve_pc(cfg)[1]
    sys.exit("!! no device IP (pass --device)")


def get_port(explicit):
    if explicit:
        return explicit
    if devnet is not None:
        try:
            return int(devnet.get("remote.port", 2326) or 2326)
        except (TypeError, ValueError):
            pass
    return 2326


class Telnet:
    """Minimal telnet client: strips IAC sequences and refuses all options."""

    def __init__(self, sock):
        self.sock = sock
        self.state = 0  # 0=data, 1=got IAC, 2=got verb+opt, 3=in SB
        self.sb_prev = 0

    def _send_iac(self, verb, opt):
        try:
            self.sock.sendall(bytes([IAC, verb, opt]))
        except OSError:
            pass

    def feed(self, data):
        """Filter incoming bytes; returns the clean data."""
        out = bytearray()
        for b in data:
            if self.state == 0:
                if b == IAC:
                    self.state = 1
                else:
                    out.append(b)
            elif self.state == 1:
                if b == IAC:
                    out.append(IAC)
                    self.state = 0
                elif b in (WILL, WONT, DO, DONT):
                    self.verb = b
                    self.state = 2
                elif b == SB:
                    self.state = 3
                    self.sb_prev = 0
                else:
                    self.state = 0
            elif self.state == 2:
                # refuse everything
                if self.verb == WILL:
                    self._send_iac(DONT, b)
                elif self.verb == DO:
                    self._send_iac(WONT, b)
                self.state = 0
            elif self.state == 3:
                if self.sb_prev == IAC and b == SE:
                    self.state = 0
                self.sb_prev = b
        return bytes(out)

    def send(self, data):
        # escape IAC in user data
        self.sock.sendall(data.replace(b"\xff", b"\xff\xff"))


def recv_clean(t, timeout=None):
    if timeout is not None:
        t.sock.settimeout(timeout)
    try:
        d = t.sock.recv(4096)
    except socket.timeout:
        return None
    finally:
        if timeout is not None:
            t.sock.settimeout(None)
    if not d:
        return b""
    return t.feed(d)


def read_line(t, deadline=10.0, buf=None):
    """Read one clean line (without CR/LF) from the telnet stream."""
    buf = bytearray() if buf is None else buf
    end = time.time() + deadline
    while time.time() < end:
        i = buf.find(b"\n")
        if i >= 0:
            line = bytes(buf[:i]).rstrip(b"\r")
            del buf[: i + 1]
            return line, buf
        d = recv_clean(t, timeout=1.0)
        if d is None:
            continue
        if d == b"":
            return None, buf
        buf.extend(d)
    return None, buf


def authenticate(sock, key):
    t = Telnet(sock)
    buf = bytearray()
    end = time.time() + 15.0
    nonce_hex = None
    while time.time() < end:
        line, buf = read_line(t, deadline=max(0.5, end - time.time()), buf=buf)
        if line is None:
            if not buf:
                continue
            break
        s = line.decode("latin1", "replace").strip()
        if s.startswith("RSHD1 "):
            nonce_hex = s.split(None, 1)[1]
            break
        if s in ("OK", "DENIED") or s.startswith("remote:"):
            sys.exit("!! remote login error: %s" % s)
    if not nonce_hex:
        sys.exit("!! no RSHD1 greeting from device (is rshd/telnetd enabled?)")
    try:
        nonce = bytes.fromhex(nonce_hex)
    except ValueError:
        sys.exit("!! bad nonce from device")
    sig = key.sign(DOMAIN + nonce).hex()
    t.send(("AUTH %s\n" % sig).encode())
    end = time.time() + 10.0
    while time.time() < end:
        line, buf = read_line(t, deadline=max(0.5, end - time.time()), buf=buf)
        if line is None:
            break
        s = line.decode("latin1", "replace").strip()
        if s == "OK":
            return t, buf
        if s == "DENIED":
            sys.exit("!! login denied (key not in authorized_keys?)")
        if s.startswith("remote:"):
            sys.exit("!! remote login error: %s" % s)
    sys.exit("!! no login response from device")


def run_interactive(t, buf):
    fd_in = sys.stdin.fileno()
    is_tty = os.isatty(fd_in)
    old = None
    if is_tty:
        old = termios.tcgetattr(fd_in)
        tty.setraw(fd_in)
    stdin_open = True
    try:
        if buf:
            os.write(sys.stdout.fileno(), bytes(buf))
            buf.clear()
        while True:
            watch = [t.sock] + ([fd_in] if stdin_open else [])
            r, _, _ = select.select(watch, [], [])
            if t.sock in r:
                d = recv_clean(t)
                if not d:
                    if is_tty:
                        sys.stdout.write("\n[remote shell closed]\n")
                        sys.stdout.flush()
                    break
                os.write(sys.stdout.fileno(), d)
            if fd_in in r and stdin_open:
                d = os.read(fd_in, 1024)
                if not d:
                    stdin_open = False
                    if is_tty:
                        break
                    continue
                t.send(d)
    finally:
        if old is not None:
            termios.tcsetattr(fd_in, termios.TCSADRAIN, old)


def run_command(t, buf, cmd):
    t.send((cmd + "\necho %s:$?\n" % MARK).encode())
    data = bytearray(buf)
    end = time.time() + 60.0
    marker_at = -1
    rc = 0
    checked = 0
    while time.time() < end:
        # Look for the marker output line (not the echoed command).
        while True:
            nl = data.find(b"\n", checked)
            if nl < 0:
                break
            ln = bytes(data[checked:nl]).replace(b"\r", b"")
            if ln.startswith(MARK.encode() + b":"):
                try:
                    rc = int(ln.split(b":", 1)[1].strip() or 0)
                except ValueError:
                    rc = 0
                marker_at = checked
                break
            checked = nl + 1
        if marker_at >= 0:
            break
        d = recv_clean(t, timeout=1.0)
        if d is None:
            continue
        if d == b"":
            break
        data.extend(d)
    if marker_at < 0:
        sys.stderr.write(data.decode("latin1", "replace"))
        sys.exit("!! command timed out")
    text = bytes(data[:marker_at]).decode("latin1", "replace")
    lines = text.replace("\r", "").split("\n")
    out = []
    for ln in lines:
        if ln == cmd or ln.endswith(cmd):
            continue
        if ln == ("echo %s:$?" % MARK) or ln.endswith("echo %s:$?" % MARK):
            continue
        # drop bare login-shell prompts like "# " / "~ # "
        s = ln.strip()
        if s in ("#", "$", "~ #", "~ $"):
            continue
        out.append(ln)
    while out and out[-1] == "":
        out.pop()
    sys.stdout.write("\n".join(out) + ("\n" if out else ""))
    sys.exit(rc)


def main():
    ap = argparse.ArgumentParser(add_help=True)
    ap.add_argument("command", nargs="*")
    ap.add_argument("--device", default="")
    ap.add_argument("--port", type=int, default=0)
    ap.add_argument("--key", default=default_key())
    ap.add_argument("-c", "--cmd", default="")
    ap.add_argument("--genkey", default="")
    ap.add_argument("--pubkey", action="store_true")
    args = ap.parse_args()

    if args.genkey:
        print(cmd_genkey(args.genkey))
        return
    key = load_key(args.key)
    if args.pubkey:
        print(pubkey_line(key))
        return

    host = get_device(args.device)
    port = get_port(args.port)
    sock = socket.create_connection((host, port), timeout=10)
    sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
    t, buf = authenticate(sock, key)
    cmd = args.cmd or (" ".join(args.command) if args.command else "")
    if cmd:
        run_command(t, buf, cmd)
    else:
        run_interactive(t, buf)


if __name__ == "__main__":
    main()
