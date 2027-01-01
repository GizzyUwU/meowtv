#!/usr/bin/env python3
"""Logging DNS forwarder for the Roku network.

Runs on the PC and answers the device's DNS queries while
logging every lookup. Point the Roku's DNS at this machine to use it.

  ./dnslog.py                      # forward everything upstream
  ./dnslog.py --override 'api.x.tv=192.168.1.10'
                                   # answer specific names with an IP

Log: stdout (timestamp, client, qtype, name, answer); also appended to
     $DNS_LOG when set.
"""
import argparse
import json
import os
import re
import socket
import ssl
import struct
import sys
import threading
import time
import urllib.parse
import urllib.request

def _detect_ip():
    """This machine's primary IPv4 address (the hotspot changes it often)."""
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.connect(("1.1.1.1", 53))
        return s.getsockname()[0]
    finally:
        s.close()


LISTEN = _detect_ip()
UPSTREAMS = ["8.8.8.8", "1.1.1.1"]
# DoH endpoints queried over HTTPS (443). Primary: the network's port-53
# traffic is DNS-hijacked by v2ray, so dnslog's own UDP upstream queries
# loop back into this process. DoH on 443 bypasses that hijack entirely.
DOH = ["https://8.8.8.8/resolve", "https://1.1.1.1/dns-query"]
_ssl_ctx = ssl.create_default_context()
_doh_cache = {}
_doh_cache_lock = threading.Lock()
LOG = os.environ.get("DNS_LOG", "")
BLOCKLIST = os.path.join(os.path.dirname(os.path.abspath(__file__)), "blocklist.txt")

# When set, override/intercept answers are only given to these client IPs.
# Every other client is forwarded upstream untouched, so other devices using
# this resolver are never hijacked.
CLIENTS = set()


def log(line):
    if LOG:
        with open(LOG, "a", encoding="utf-8") as f:
            f.write(f"[{time.strftime('%H:%M:%S')}] {line}\n")
    print(line, flush=True)


def matches(name, patterns):
    return any(p.search(name) for p in patterns)


def load_blocklist(path):
    """Read domain suffixes (one per line, # comments) for ad blocking."""
    domains = []
    try:
        with open(path, encoding="utf-8") as f:
            for line in f:
                line = line.split("#", 1)[0].strip().lower().rstrip(".")
                if line:
                    domains.append(line)
    except OSError:
        return []
    return domains


def is_blocked(name, blocked):
    n = name.lower().rstrip(".")
    return any(n == d or n.endswith("." + d) for d in blocked)


def parse_question(data):
    """Return (name, qtype, qtype_name) for a DNS query, best effort."""
    try:
        off = 12
        labels = []
        while off < len(data):
            n = data[off]
            if n == 0:
                off += 1
                break
            if n & 0xC0 == 0xC0:  # compression pointer
                off += 2
                break
            labels.append(data[off + 1:off + 1 + n].decode("latin-1"))
            off += 1 + n
        qtype = struct.unpack("!H", data[off:off + 2])[0] if off + 2 <= len(data) else 0
        names = {1: "A", 28: "AAAA", 5: "CNAME", 15: "MX", 16: "TXT", 33: "SRV", 65: "HTTPS", 12: "PTR", 255: "ANY"}
        return ".".join(labels), qtype, names.get(qtype, str(qtype))
    except Exception:
        return "?", 0, "?"


def make_override_answer(query, ip):
    """Build a minimal A/AAAA answer for a query."""
    # walk the question name to find where qtype/qclass live
    off = 12
    while off < len(query):
        n = query[off]
        if n == 0:
            off += 1
            break
        if n & 0xC0 == 0xC0:
            off += 2
            break
        off += 1 + n
    qtype = struct.unpack("!H", query[off:off + 2])[0] if off + 2 <= len(query) else 0
    qend = off + 4

    is_v4 = ":" not in ip
    want = 1 if is_v4 else 28
    addr = socket.inet_aton(ip) if is_v4 else socket.inet_pton(socket.AF_INET6, ip)
    ancount = 1 if qtype in (want, 255) else 0

    header = query[:2] + struct.pack("!HHHHH", 0x8180, 1, ancount, 0, 0)
    question = query[12:qend]
    answer = b""
    if ancount:
        answer = b"\xc0\x0c" + struct.pack("!HHIH", want, 1, 60, len(addr)) + addr
    return header + question + answer


def question_span(query):
    """Return (end_of_question_offset, qtype) for a DNS query, best effort."""
    off = 12
    while off < len(query):
        n = query[off]
        if n == 0:
            off += 1
            break
        if n & 0xC0 == 0xC0:
            off += 2
            break
        off += 1 + n
    qtype = struct.unpack("!H", query[off:off + 2])[0] if off + 2 <= len(query) else 0
    return off + 4, qtype


def _encode_rdata(rtype, data):
    if rtype == 1:
        return socket.inet_aton(data)
    if rtype == 28:
        return socket.inet_pton(socket.AF_INET6, data)
    if rtype == 5:  # CNAME
        out = b""
        for label in data.rstrip(".").split("."):
            out += bytes([len(label)]) + label.encode("latin-1")
        return out + b"\x00"
    if rtype == 16:  # TXT
        payload = data.strip('"').encode("latin-1")
        return bytes([len(payload)]) + payload
    return None


def build_answer(query, resp):
    """Build a DNS response packet from a DoH JSON answer."""
    rcode = resp.get("Status", 2) & 0xF
    answers = resp.get("Answer") or []
    qend, _ = question_span(query)
    body = b""
    count = 0
    for a in answers:
        rtype = a.get("type", 0)
        if rtype not in (1, 28, 5, 16):
            continue
        rdata = _encode_rdata(rtype, str(a.get("data", "")))
        if rdata is None:
            continue
        body += (b"\xc0\x0c" + struct.pack("!HHIH", rtype, 1, int(a.get("TTL", 60)), len(rdata)) + rdata)
        count += 1
    header = query[:2] + struct.pack("!HHHHH", 0x8180 | rcode, 1, count, 0, 0)
    return header + query[12:qend] + body


def doh_forward(name, qtype):
    """Resolve via DoH JSON API; returns (response_body_json, ttl) or None."""
    key = (name.lower(), qtype)
    now = time.time()
    with _doh_cache_lock:
        hit = _doh_cache.get(key)
        if hit and hit[1] > now:
            return hit[0]
    for url in DOH:
        try:
            u = f"{url}?name={urllib.parse.quote(name)}&type={qtype}"
            req = urllib.request.Request(u, headers={"accept": "application/dns-json"})
            data = json.loads(urllib.request.urlopen(req, timeout=3, context=_ssl_ctx).read())
            ttls = [int(a.get("TTL", 60)) for a in (data.get("Answer") or [])] or [60]
            ttl = max(5, min(300, min(ttls)))
            with _doh_cache_lock:
                _doh_cache[key] = (data, now + ttl)
            return data
        except Exception:
            continue
    return None


def forward(query, name, qtype):
    # DoH over 443 first: UDP:53 upstream is hijacked on this network and
    # loops back into us.
    j = doh_forward(name, qtype) if name and name != "?" else None
    if j is not None:
        try:
            return build_answer(query, j)
        except Exception:
            pass
    for up in UPSTREAMS:
        try:
            s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            s.settimeout(3)
            s.sendto(query, (up, 53))
            data, _ = s.recvfrom(4096)
            s.close()
            return data
        except Exception:
            continue
    return None


def resolve_local(name, client_ip, overrides, intercept, blocked=(), qtype=1):
    """Return (ip, tag) to answer locally, or (None, None) to forward upstream.

    Blocklisted domains get 0.0.0.0 / :: for every client.  Only clients in
    CLIENTS (when CLIENTS is set) get override/intercept answers.
    """
    if blocked and is_blocked(name, blocked):
        return ("::" if qtype == 28 else "0.0.0.0"), "BLOCK"
    if CLIENTS and client_ip not in CLIENTS:
        return None, None
    ip = overrides.get(name.lower())
    if ip:
        return ip, "OVERRIDE"
    if matches(name, intercept):
        return LISTEN, "INTERCEPT"
    return None, None


def handle(data, addr, sock, overrides, intercept, blocked=()):
    name, qtype, qname = parse_question(data)
    ip, tag = resolve_local(name, addr[0], overrides, intercept, blocked, qtype)
    if ip:
        resp = make_override_answer(data, ip)
        log(f"QUERY  {addr[0]:>15}  {qname:<6} {name}  -> {tag} {ip}")
    else:
        resp = forward(data, name, qtype)
        log(f"QUERY  {addr[0]:>15}  {qname:<6} {name}  -> {'upstream' if resp else 'FAIL'}")
    if resp:
        sock.sendto(resp, addr)


def tcp_server(overrides, intercept, blocked=()):
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind((LISTEN, 53))
    srv.listen(20)
    log(f"TCP DNS listening on {LISTEN}:53")
    while True:
        conn, addr = srv.accept()
        threading.Thread(target=tcp_client, args=(conn, addr, overrides, intercept, blocked), daemon=True).start()


def tcp_client(conn, addr, overrides, intercept, blocked=()):
    try:
        while True:
            hdr = conn.recv(2)
            if len(hdr) < 2:
                break
            (ln,) = struct.unpack("!H", hdr)
            data = b""
            while len(data) < ln:
                chunk = conn.recv(ln - len(data))
                if not chunk:
                    break
                data += chunk
            name, qtype, qname = parse_question(data)
            ip, tag = resolve_local(name, addr[0], overrides, intercept, blocked, qtype)
            resp = make_override_answer(data, ip) if ip else forward(data, name, qtype)
            log(f"QUERY/TCP {addr[0]:>12}  {qname:<6} {name}  -> {tag + ' ' + ip if ip else 'upstream' if resp else 'FAIL'}")
            if resp:
                conn.sendall(struct.pack("!H", len(resp)) + resp)
    except Exception:
        pass
    finally:
        conn.close()


def main():
    global LISTEN, CLIENTS

    ap = argparse.ArgumentParser()
    ap.add_argument("--listen", default=LISTEN,
                    help="address to bind (default %(default)s)")
    ap.add_argument("--client", action="append", default=[],
                    help="client IP allowed to receive override/intercept "
                         "answers (repeatable). Other clients are forwarded "
                         "upstream untouched. Omit to allow all clients.")
    ap.add_argument("--override", action="append", default=[],
                    help="name=ip to answer locally (repeatable)")
    ap.add_argument("--intercept", action="append", default=[],
                    help="regex: answer matching names with this machine so "
                         "traffic is MITM'd via sniproxy+mitmproxy (repeatable)")
    ap.add_argument("--blocklist", default=BLOCKLIST,
                    help="domain suffixes to block, one per line "
                         "(default: blocklist.txt next to this script)")
    ap.add_argument("--no-block", action="store_true",
                    help="disable the ad/telemetry blocklist")
    args = ap.parse_args()

    LISTEN = args.listen
    CLIENTS = set(args.client)

    intercept = [re.compile(x, re.IGNORECASE) for x in args.intercept]

    overrides = {}
    for o in args.override:
        if "=" in o:
            k, v = o.split("=", 1)
            overrides[k.strip().lower()] = v.strip()

    blocked = [] if args.no_block else load_blocklist(args.blocklist)
    if not args.no_block and not blocked:
        log(f"WARNING: blocklist empty or missing: {args.blocklist}")

    log(f"DNS logger starting on {LISTEN}:53 upstream={UPSTREAMS} "
        f"clients={sorted(CLIENTS) or 'ALL'} "
        f"overrides={overrides} intercept={[x.pattern for x in intercept]} "
        f"blocked={len(blocked)}")

    threading.Thread(target=tcp_server, args=(overrides, intercept, blocked), daemon=True).start()

    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    sock.bind((LISTEN, 53))
    while True:
        try:
            data, addr = sock.recvfrom(4096)
            threading.Thread(target=handle, args=(data, addr, sock, overrides, intercept, blocked), daemon=True).start()
        except KeyboardInterrupt:
            break
        except Exception as e:
            log(f"ERR {e}")


if __name__ == "__main__":
    main()
