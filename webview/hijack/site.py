#!/usr/bin/env python3
"""Direct dev-surface server for the hijacked name — no MITM required.

Whatever way the device reaches this box, TLS ends here on the minted chain
(bbc-combined.pem + bbc.key, accepted by the webview) and requests route:

  entry doc + dev endpoints  ->  Vite dev server (127.0.0.1:3002)
  everything else (__devreal, app API, ...)  ->  real origin

Entry paths:
  :443  DNS hijack + https
  :80   DNS hijack + http (the app launcher fetches the entry doc this way)
  :8080 proxy mode: CONNECT www.live... is TLS-terminated here and served;
        absolute-URI requests (GET http://...) are routed normally; CONNECT
        for any other host is a plain TCP tunnel (no interception).

Only this hostname is served; CDN hosts are neither hijacked nor proxied, so
images and bundles load device->CDN directly.

Log: /tmp/site.log
"""
import http.client
import os
import random
import re
import select
import socket
import ssl
import struct
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit

def _detect_ip():
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.connect(("1.1.1.1", 53))
        return s.getsockname()[0]
    finally:
        s.close()


PC_IP = _detect_ip()
def _addr(name, default):
    v = os.environ.get(name)
    if v:
        host, _, port = v.rpartition(":")
        return (host or "0.0.0.0", int(port))
    return default


LISTEN = _addr("POC_HTTPS_LISTEN", ("0.0.0.0", 443))
HTTP_LISTEN = _addr("POC_HTTP_LISTEN", ("0.0.0.0", 80))
PROXY_LISTEN = _addr("POC_PROXY_LISTEN", ("0.0.0.0", 8080))
VITE = _addr("POC_BACKEND", ("127.0.0.1", 3002))
TARGET_HOST = os.environ.get("POC_TARGET_HOST", "www.live.bbctvapps.co.uk")
# The gateway (phone v2ray) intercepts by SNI and bounces TARGET_HOST back to
# this box, so origin fetches must use a different SNI on the same CloudFront
# distribution: the CNAME target. Host header still says TARGET_HOST, and the
# cert covers both names.
ESCAPE_SNI = "tvedge.live.bbctvapps.co.uk"
_HERE = os.path.dirname(os.path.abspath(__file__))
CERT = os.environ.get("HIJACK_CERT") or os.path.join(_HERE, "bbc-combined.pem")  # leaf + chain
KEY = os.environ.get("HIJACK_KEY") or os.path.join(_HERE, "bbc.key")
LOG = os.environ.get("SITE_LOG", "")

# Mirrors custom_html.py: dev bridge endpoints live on the Vite server, the
# entry document gets the Dev wrapper, __devreal (and all other app traffic)
# goes to the real origin. The wrapper iframe auto-appends __devreal to its
# own URL, so it works for any tap app entry (iplayer, sounds, ...).
DEV_PATH = re.compile(r"^/(webkit/.*|ps4/[^/?#]+\.js|app\.js|plugins\.js|probe\.js|tap\.js|telly\.js|playground\.js|console\.js|config\.js|style\.css|exploit/.*|__cmd|__result|__wait|__config|__events|__ws|mark|hb)([/?]|$)")
ENTRY = re.compile(r"^/tap/(telly/)?(iplayer|sounds)/?$")

HOP = {"connection", "keep-alive", "proxy-authenticate", "proxy-authorization",
       "te", "trailers", "transfer-encoding", "upgrade"}

_tls_client = ssl.create_default_context()
_tls_server = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
_tls_server.load_cert_chain(CERT, KEY)

# The local resolver is hijacked on purpose, so the origin must be resolved
# out-of-band (direct query to public resolvers) and dialled by pinned IP.
_dns_cache = {}   # name -> (ips, timestamp)


def _parse_a(data):
    if len(data) < 12:
        return []
    _, _, qd, an, _, _ = struct.unpack("!HHHHHH", data[:12])
    off = 12
    for _ in range(qd):                       # skip questions
        while off < len(data) and data[off]:
            off += 1 + data[off]
        off += 5
    out = []
    for _ in range(an):
        if off + 12 > len(data):
            break
        if data[off] & 0xC0 == 0xC0:
            off += 2
        else:
            while off < len(data) and data[off]:
                off += 1 + data[off]
            off += 1
        rtype, _, _, rdlen = struct.unpack("!HHIH", data[off:off + 10])
        off += 10
        rdata = data[off:off + rdlen]
        off += rdlen
        if rtype == 1 and rdlen == 4:
            out.append(socket.inet_ntoa(rdata))
    return out


def resolve_real(name):
    now = time.time()
    hit = _dns_cache.get(name)
    if hit and now - hit[1] < 300:
        return hit[0]
    ips = []
    for server in ("1.1.1.1", "8.8.8.8"):
        try:
            qid = random.randint(0, 65535)
            msg = struct.pack("!HHHHHH", qid, 0x0100, 1, 0, 0, 0)
            msg += b"".join(bytes([len(p)]) + p.encode() for p in name.split(".")) + b"\x00"
            msg += struct.pack("!HH", 1, 1)
            s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            s.settimeout(3)
            s.sendto(msg, (server, 53))
            data, _ = s.recvfrom(4096)
            s.close()
            ips = [ip for ip in _parse_a(data) if ip != PC_IP]
            if ips:
                break
        except Exception:
            continue
    if ips:
        _dns_cache[name] = (ips, now)
    return ips


class PinnedHTTPS(http.client.HTTPSConnection):
    """Dial a fixed IP but keep SNI/verification on the real hostname."""

    def __init__(self, hostname, ip, **kw):
        super().__init__(hostname, **kw)
        self._ip = ip

    def connect(self):
        sock = socket.create_connection((self._ip, self.port), self.timeout)
        self.sock = self._context.wrap_socket(sock, server_hostname=self.host)


def log(line):
    line = f"[{time.strftime('%H:%M:%S')}] {line}"
    print(line, flush=True)
    if LOG:
        with open(LOG, "a", encoding="utf-8") as f:
            f.write(line + "\n")


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def do_GET(self):
        self.dispatch()

    do_POST = do_PUT = do_DELETE = do_HEAD = do_OPTIONS = do_PATCH = do_GET

    def norm(self):
        """Return (host, path) for both origin-form and absolute-form URIs."""
        p = self.path or "/"
        if p.startswith("http://") or p.startswith("https://"):
            u = urlsplit(p)
            return (u.netloc.split(":")[0].lower(),
                    u.path + (("?" + u.query) if u.query else ""))
        return (self.headers.get("Host") or TARGET_HOST).split(":")[0].lower(), p

    def dispatch(self):
        t0 = time.monotonic()
        host, path = self.norm()

        if host != TARGET_HOST:
            log(f"{self.command} {path} -> REJECT (host {host} not routed)")
            self.send_error(502, "no route for host")
            return

        clean = path.split("?", 1)[0]
        is_doc = "text/html" in (self.headers.get("Accept") or "")
        if "__devreal" in path or not (DEV_PATH.match(clean) or (is_doc and ENTRY.match(clean))):
            # Origin fetch with the escape SNI so the gateway's interception
            # does not bounce us back to this very box.
            ips = resolve_real(ESCAPE_SNI)
            ip = ips[0] if ips else TARGET_HOST   # fallback: system resolution
            route = "origin"
            conn = PinnedHTTPS(ESCAPE_SNI, ip, timeout=30, context=_tls_client)
        else:
            route, conn = "vite", http.client.HTTPConnection(*VITE, timeout=30)

        try:
            self.relay(conn, route, path, t0)
        except Exception as e:
            log(f"{self.command} {path} -> {route} ERR {e!r}")
            try:
                self.send_error(502, str(e))
            except Exception:
                pass
        finally:
            conn.close()

    def relay(self, conn, route, path, t0):
        body = None
        n = int(self.headers.get("Content-Length") or 0)
        if n:
            body = self.rfile.read(n)

        hdrs = {k: v for k, v in self.headers.items()
                if k.lower() not in HOP and k.lower() != "content-length"}
        hdrs["Host"] = TARGET_HOST
        if route == "vite":
            # Let the backend learn the real client (the device) even though
            # this relay connects from localhost.
            hdrs["X-Real-IP"] = self.client_address[0]

        conn.request(self.command, path, body=body, headers=hdrs)
        resp = conn.getresponse()
        data = resp.read()

        self.send_response(resp.status)
        for k, v in resp.getheaders():
            if k.lower() in HOP or k.lower() == "content-length":
                continue
            self.send_header(k, v)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(data)

        ms = int((time.monotonic() - t0) * 1000)
        log(f"{self.command} {path} -> {route} {resp.status} {ms}ms "
            f"({self.client_address[0]})")


class ProxyHandler(Handler):
    """HTTP proxy mode: the stick may still be configured to proxy here."""

    def do_CONNECT(self):
        hostport = self.path
        host, _, port = hostport.partition(":")
        port = int(port or 443)
        peer = self.client_address[0]
        log(f"CONNECT {hostport} ({peer})")

        if host.lower() != TARGET_HOST:
            # plain tunnel, no interception
            try:
                up = socket.create_connection((host, port), timeout=15)
            except Exception as e:
                log(f"CONNECT {hostport} -> tunnel ERR {e!r}")
                self.send_error(502, str(e))
                return
            self.connection.sendall(b"HTTP/1.1 200 Connection established\r\n\r\n")
            self.close_connection = True
            pipe(self.connection, up)
            return

        # our name: end TLS here (or plain HTTP on :80) and serve the routes
        self.connection.sendall(b"HTTP/1.1 200 Connection established\r\n\r\n")
        self.close_connection = True
        sock = self.connection
        if port == 443:
            try:
                sock = _tls_server.wrap_socket(sock, server_side=True)
            except Exception as e:
                log(f"CONNECT {hostport} -> TLS handshake failed: {e!r}")
                return
        log(f"CONNECT {hostport} -> serving ({'tls' if port == 443 else 'plain'})")
        try:
            Handler(sock, self.client_address, self.server)
        except Exception as e:
            log(f"CONNECT {hostport} -> session ERR {e!r}")


def pipe(a, b):
    sockets = [a, b]
    try:
        while True:
            r, _, _ = select.select(sockets, [], [], 300)
            if not r:
                break
            for s in r:
                data = s.recv(65536)
                if not data:
                    return
                (b if s is a else a).sendall(data)
    except Exception:
        pass
    finally:
        for s in sockets:
            try:
                s.close()
            except Exception:
                pass


class Srv(ThreadingHTTPServer):
    daemon_threads = True

    def handle_error(self, request, client_address):
        log(f"CONN-ERR from {client_address}: connection died (TLS handshake?)")
        super().handle_error(request, client_address)


class TLSSrv(Srv):
    """Accept loop that reports failed handshakes (swallowed by socketserver)."""

    def get_request(self):
        try:
            return super().get_request()
        except ssl.SSLError as e:
            log(f"TLS-ERR: handshake failed: {e!r}")
            raise


def guard_upstream():
    """Fail early if local DNS would make the origin resolve back to us."""
    try:
        ips = {ai[4][0] for ai in socket.getaddrinfo(TARGET_HOST, 443)}
        if PC_IP in ips:
            log(f"WARN: {TARGET_HOST} resolves to {PC_IP} locally — origin loop "
                f"risk. answers: {sorted(ips)}")
    except Exception as e:
        log(f"WARN: could not resolve {TARGET_HOST}: {e!r}")


def serve_plain():
    srv = Srv(HTTP_LISTEN, Handler)
    log(f"http   on {HTTP_LISTEN[0]}:{HTTP_LISTEN[1]} -> vite {VITE} / origin {TARGET_HOST}")
    srv.serve_forever()


def serve_tls():
    srv = TLSSrv(LISTEN, Handler)
    srv.socket = _tls_server.wrap_socket(srv.socket, server_side=True)
    log(f"https  on {LISTEN[0]}:{LISTEN[1]} cert={CERT} -> vite {VITE} / origin {TARGET_HOST}")
    srv.serve_forever()


def serve_proxy():
    srv = Srv(PROXY_LISTEN, ProxyHandler)
    log(f"proxy  on {PROXY_LISTEN[0]}:{PROXY_LISTEN[1]} -> CONNECT {TARGET_HOST} "
        f"served, other hosts tunnelled")
    srv.serve_forever()


if __name__ == "__main__":
    guard_upstream()
    threading.Thread(target=serve_plain, daemon=True).start()
    threading.Thread(target=serve_proxy, daemon=True).start()
    serve_tls()
