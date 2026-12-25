#!/usr/bin/env python3
"""Dev bridge + static server for the WebView PoC console (stdlib only).

    python3 server.py            -> http://localhost:3002

Endpoints
    GET  /__config     current config.jsonc (pcIp autodetected when missing)
    GET  /__cmd        webview long-poll for commands
    POST /__cmd        queue a command: {"type":"js","code":"..."}
    GET  /__wait?since=N  long-poll for bridge events (results/logs)
    POST /__result     webview posts logs/results
    POST /__dump       webview posts memory dump chunks (written to $POC_DUMPS)
    GET  /__state      bridge counters
"""
import json
import mimetypes
import os
import socket
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ROOT = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(ROOT, "tools"))
import devnet  # noqa: E402
import jsonc  # noqa: E402

CONFIG_PATH = os.environ.get("POC_CONFIG") or os.path.join(os.path.dirname(ROOT), "config.jsonc")
PORT = int(os.environ.get("PORT", "3002"))
HISTORY = os.environ.get("POC_HISTORY") or "/tmp/roku-poc/history.log"
DUMPS = os.environ.get("POC_DUMPS") or "/tmp/roku-poc/dumps"

LOCK = threading.Condition()
CMD_QUEUE = []
EVENTS = []
EVENT_LIMIT = 500
EVENT_SEQ = 0


# ------------------------------------------------------------------ helpers --
def read_config():
    try:
        return jsonc.load(CONFIG_PATH)
    except Exception:
        return {}


def merge(base, over):
    out = dict(base)
    for k, v in (over or {}).items():
        if isinstance(v, dict) and isinstance(out.get(k), dict):
            out[k] = merge(out[k], v)
        else:
            out[k] = v
    return out


def detect_ip():
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            s.connect(("1.1.1.1", 53))
            return s.getsockname()[0]
        finally:
            s.close()
    except OSError:
        return ""


# The device IP, learned at runtime (X-Real-IP from site.py's relay).
DEVICE_IP = {"ip": ""}


def note_device_ip(ip):
    if devnet.valid_ip(ip) and not ip.startswith("127."):
        if DEVICE_IP["ip"] != ip:
            DEVICE_IP["ip"] = ip
            print("[net] device IP learned: %s" % ip, flush=True)


def pc_ip(cfg=None):
    """Current PC IP: config override, else route to the device, else default."""
    cfg = cfg if cfg is not None else read_config()
    pc = str(cfg.get("pcIp") or "")
    if devnet.valid_ip(pc):
        return pc
    dev = (cfg.get("device") or {}).get("ip") or DEVICE_IP["ip"]
    pc = devnet.ip_toward(dev)
    return pc if devnet.valid_ip(pc) else detect_ip()


def history_add(kind, value):
    try:
        os.makedirs(os.path.dirname(HISTORY), exist_ok=True)
        with open(HISTORY, "a") as f:
            f.write("%s\t%s\n" % (kind, str(value).replace("\n", " ")[:1000]))
        if os.path.getsize(HISTORY) > 200000:
            with open(HISTORY) as f:
                lines = f.read().splitlines()[-500:]
            with open(HISTORY, "w") as f:
                f.write("\n".join(lines) + "\n")
    except OSError:
        pass


def history_read(limit=50):
    try:
        with open(HISTORY) as f:
            return f.read().splitlines()[-limit:]
    except OSError:
        return []


def add_event(obj):
    global EVENT_SEQ
    with LOCK:
        EVENT_SEQ += 1
        obj["seq"] = EVENT_SEQ
        EVENTS.append(obj)
        del EVENTS[:-EVENT_LIMIT]
        LOCK.notify_all()
    if obj.get("type") in ("log", "result") and obj.get("value") is not None:
        history_add(obj["type"], obj["value"])


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    # ------------------------------------------------------------- plumbing --
    def send_json(self, obj, status=200):
        body = json.dumps(obj).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def send_file(self, path, status=200):
        ctype = mimetypes.guess_type(path)[0] or "application/octet-stream"
        if path.endswith(".js"):
            ctype = "text/javascript"
        with open(path, "rb") as f:
            body = f.read()
        self.send_response(status)
        self.send_header("Content-Type", ctype)
        self.send_header("Cache-Control", "no-cache")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def read_body(self):
        n = int(self.headers.get("Content-Length") or 0)
        return self.rfile.read(n) if n else b""

    def log_message(self, fmt, *args):
        print("[http] %s" % (fmt % args), flush=True)

    # ------------------------------------------------------------------ GET --
    def do_GET(self):
        path = self.path.split("?", 1)[0]
        query = self.path.split("?", 1)[1] if "?" in self.path else ""
        note_device_ip(self.headers.get("X-Real-IP") or "")

        if path in ("/mark", "/hb"):
            body = b"ok"
            self.send_response(200)
            self.send_header("Content-Type", "text/plain")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return

        if path == "/__config":
            cfg = read_config()
            cfg["pcIp"] = pc_ip(cfg)
            self.send_json(cfg)
            return

        if path == "/__cmd":
            deadline = time.time() + 8
            with LOCK:
                while not CMD_QUEUE and time.time() < deadline:
                    LOCK.wait(deadline - time.time())
                cmd = CMD_QUEUE.pop(0) if CMD_QUEUE else None
            self.send_json({"cmd": cmd})
            return

        if path == "/__wait":
            since = 0
            for kv in query.split("&"):
                if kv.startswith("since="):
                    try:
                        since = int(kv[6:])
                    except ValueError:
                        since = 0
            deadline = time.time() + 25
            with LOCK:
                while EVENT_SEQ <= since and time.time() < deadline:
                    LOCK.wait(deadline - time.time())
                events = [ev for ev in EVENTS if ev.get("seq", 0) > since]
                total = EVENT_SEQ
            self.send_json({"since": since, "total": total, "events": events})
            return

        if path == "/__state":
            with LOCK:
                self.send_json({
                    "queuedCommands": len(CMD_QUEUE),
                    "events": EVENT_SEQ,
                    "recentLogs": history_read(30),
                })
            return

        # Static files: /exploit/* from exploit/, everything else from public/.
        base = os.path.join(ROOT, "public")
        rel = path.lstrip("/")
        if path.startswith("/exploit/"):
            base = os.path.join(ROOT, "exploit")
            rel = path[len("/exploit/"):]
        full = os.path.normpath(os.path.join(base, rel))
        if path != "/" and full.startswith(base) and os.path.isfile(full):
            self.send_file(full)
            return

        self.send_file(os.path.join(ROOT, "public", "index.html"))

    # ----------------------------------------------------------------- POST --
    def do_POST(self):
        path = self.path.split("?", 1)[0]
        body = self.read_body()

        if path == "/__config":
            # Read-only: config.jsonc is edited by hand.
            self.send_json({"ok": False, "error": "config is read-only (edit config.jsonc)"}, 405)
            return

        if path == "/__cmd":
            try:
                cmd = json.loads(body or b"{}")
            except ValueError as e:
                self.send_json({"ok": False, "error": str(e)})
                return
            with LOCK:
                CMD_QUEUE.append(cmd)
                del CMD_QUEUE[:-20]
                LOCK.notify_all()
            self.send_json({"ok": True})
            return

        if path == "/__dump":
            try:
                obj = json.loads(body or b"{}")
            except ValueError as e:
                self.send_json({"ok": False, "error": str(e)})
                return
            name = "".join(c for c in str(obj.get("name", "dump"))
                           if c.isalnum() or c in "._-") or "dump"
            os.makedirs(DUMPS, exist_ok=True)
            dst = os.path.join(DUMPS, name + ".bin")
            if obj.get("done"):
                with open(dst + ".json", "w") as f:
                    json.dump(obj, f)
            else:
                data = bytes.fromhex(obj.get("data", ""))
                mode = "r+b" if os.path.exists(dst) else "w+b"
                with open(dst, mode) as f:
                    f.seek(int(obj.get("offset", 0)))
                    f.write(data)
            self.send_json({"ok": True})
            return

        if path == "/__result":
            try:
                obj = json.loads(body or b"{}")
            except ValueError as e:
                self.send_json({"ok": False, "error": str(e)})
                return
            print("[WEBVIEW->SERVER] %s" % json.dumps(obj)[:500], flush=True)
            add_event(obj)
            self.send_json({"ok": True})
            return

        self.send_json({"ok": False, "error": "not found"}, 404)


def main():
    server = ThreadingHTTPServer(("0.0.0.0", PORT), Handler)
    server.daemon_threads = True
    print("PoC console at http://localhost:%d" % PORT, flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
