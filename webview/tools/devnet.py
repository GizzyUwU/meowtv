"""PC/device IP resolution shared by the webview PoC tools.

Goal: after a hotspot renumber nothing should need hand-editing. The
resolution order everywhere is:

  1. explicit argument/env ($DEVICE_IP, --device)
  2. config.jsonc device.ip
  3. SSDP discovery
and for the PC:
  1. config.jsonc pcIp       (explicit override)
  2. source IP toward the device - always correct
  3. source IP toward the default route
"""
import re
import socket

import jsonc


def valid_ip(s):
    p = str(s or "").strip().split(".")
    if len(p) != 4:
        return False
    return all(x.isdigit() and 0 <= int(x) <= 255 for x in p)


def ip_toward(dst):
    """Local source IP used to reach dst (UDP connect trick; no packets sent)."""
    if not valid_ip(dst):
        return ""
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.connect((dst, 9))
        return s.getsockname()[0]
    except OSError:
        return ""
    finally:
        s.close()


def ip_default_route():
    return ip_toward("1.1.1.1")


def ssdp_find_device(timeout=5.0):
    """Find the Roku/NowTV ECP endpoint via SSDP. Returns its IP or ''."""
    msg = ("\r\n".join([
        "M-SEARCH * HTTP/1.1",
        "HOST: 239.255.255.250:1900",
        'MAN: "ssdp:discover"',
        "MX: 2",
        "ST: roku:ecp",
        "", ""])).encode()
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM, socket.IPPROTO_UDP)
        s.settimeout(timeout)
        s.sendto(msg, ("239.255.255.250", 1900))
        while True:
            try:
                data, _addr = s.recvfrom(2048)
            except socket.timeout:
                break
            text = data.decode("latin1", "replace")
            m = re.search(r"LOCATION:\s*http://(\d+\.\d+\.\d+\.\d+)", text, re.I)
            if m:
                s.close()
                return m.group(1)
        s.close()
    except OSError:
        pass
    return ""


def load_jsonc(path):
    """JSONC reader (shared parser in jsonc.py); {} on a missing/bad file."""
    try:
        with open(path) as f:
            return jsonc.loads(f.read())
    except (OSError, ValueError):
        return {}


def get(key, default=""):
    """Config value at a dotted key path, or default."""
    cur = load_jsonc(_config_path())
    for part in key.split("."):
        if not isinstance(cur, dict) or part not in cur:
            return default
        cur = cur[part]
    return cur


def resolve_pc(cfg, device_ip_env=""):
    """Return (pc_ip, device_ip): device from the explicit env, else config,
    else SSDP; PC from config override, else the route toward the device."""
    dev = cfg.get("device") or {}
    pc = str(cfg.get("pcIp") or "")
    device = str(device_ip_env or dev.get("ip") or "")
    if not valid_ip(device):
        device = ssdp_find_device()
    pc = pc if valid_ip(pc) else ip_toward(device)
    pc = pc if valid_ip(pc) else ip_default_route()
    return pc, device


def _config_path():
    import os
    here = os.path.dirname(os.path.abspath(__file__))
    return (os.environ.get("POC_CONFIG")
            or os.path.join(os.path.dirname(os.path.dirname(here)),
                            "config.jsonc"))


def main(argv):
    """devnet.py resolve|pc|device|cfg <key> [default] [--device IP]."""
    if argv and argv[0] == "cfg":
        key = argv[1]
        default = argv[2] if len(argv) > 2 else ""
        print(get(key, default))
        return 0
    cmd = argv[0] if argv else "resolve"
    device_env = argv[argv.index("--device") + 1] if "--device" in argv else ""
    cfg = load_jsonc(_config_path())
    pc, device = resolve_pc(cfg, device_env)
    if cmd == "pc":
        print(pc)
    elif cmd == "device":
        print(device)
    else:
        print("pc=%s" % pc)
        print("device=%s" % device)
    return 0 if pc and device else 1


if __name__ == "__main__":
    import sys
    sys.exit(main(sys.argv[1:]))