#!/usr/bin/env python3
"""Live-patch the gated BBC Sounds (581836) package on every chain connection.

root_patch.py calls run() at the start of each session, after busybox is on
the device and before the store bundle is uploaded.  It probes the device's
live catalog record (/nvram/desc_cache.json.gz) and the installed
/nvram/plugins/581836.zip over the root shell:

  * if the device holds a package that is not our current gated build, pull
    it over a short-lived busybox httpd.  When it is a stock RPak (Roku
    shipped a new BBC Sounds, or the device still had stock) it becomes the
    new sqbuild/581836-stock.zip template and build_pkg.py forges the gated
    package from it.  When it is an older gated build it is ignored and the
    pristine stock template is used.
  * align the gated package's TLV pkg_checksum / pkg_checksum256 with the
    device's live desc record (ck / stock sha256) when the catalog moved,
    rebuilding the Merkle tree + header MAC (build_pak.py) so the device's
    mount check (TLV digest == unloaded.txt checksum) and boot sync keep
    accepting the package.
  * refresh sqbuild/581836-gated.zip + desc-patched.gz and rebuild the store
    bundle so patchonly.sh / store setup.sh stage the fresh package
    atomically (new inode + rename) on the device.

Any failure leaves the existing gated zip and bundle untouched; the chain
then runs exactly as before.
"""
import hashlib
import os
import re
import shutil
import socket
import struct
import subprocess
import sys
import time
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)                       # webview/
REPO = os.path.dirname(ROOT)                       # roku-poc
SQ = os.path.join(ROOT, "public", "sqbuild")
GATED = os.path.join(SQ, "581836-gated.zip")
STOCK = os.path.join(SQ, "581836-stock.zip")
STOCK_PREV = os.path.join(SQ, "581836-stock.prev.zip")
DESC_SEED = os.path.join(SQ, "desc-patched.gz")
BUILD_PKG = os.path.join(HERE, "build_pkg.py")
DEPLOY = os.path.join(REPO, "appstore", "deploy.sh")
HTTPD_PORT = 18899
BS = 0x1000
TRAILER_MAGIC = 0xD3CFA6B3

sys.path.insert(0, HERE)
import build_pak  # noqa: E402


def _sha256(data):
    return hashlib.sha256(data).hexdigest()


def _send(conn, cmd):
    conn.sendall(cmd.encode("latin1") + b"\n")


def _collect(conn, marker, timeout=20.0):
    """Read until marker appears; returns raw bytes (nothing printed)."""
    conn.settimeout(timeout)
    data = b""
    try:
        while marker not in data:
            c = conn.recv(65536)
            if not c:
                break
            data += c
    except socket.timeout:
        pass
    finally:
        conn.settimeout(None)
    return data


def _section(raw, start, end):
    i = raw.find(start)
    if i < 0:
        return b""
    i += len(start)
    j = raw.find(end, i)
    if j < 0:
        j = len(raw)
    return raw[i:j]


def _tlv_info(d):
    """Parse the PakV TLV block: returns {tlv_off, tlv_end, fields}."""
    off = BS
    while True:
        off = d.find(b"\xff\xfe", off)
        if off < 0:
            raise ValueError("no TLV block")
        if off % BS == 0:
            break
        off += 1
    o = off + 2
    key = None
    fields = {}
    while o < len(d) and d[o:o + 1] in (b"a", b"v"):
        tag = d[o:o + 1]
        o += 1
        ln = struct.unpack("<H", d[o:o + 2])[0]
        o += 2
        val = d[o:o + ln]
        o += ln
        if tag == b"a":
            key = val.decode("latin1", "replace")
        elif key is not None:
            fields[key] = val
    return off, o, fields


def _is_rpak(d):
    if len(d) < 2 * BS or d[:16] != b"Roku Channel Pak":
        return False
    if struct.unpack_from("<I", d, len(d) - BS)[0] != TRAILER_MAGIC:
        return False
    try:
        _tlv_info(d)
    except ValueError:
        return False
    return True


def _has_our_payload(d):
    """True when the RPak payload squashfs already carries our gated files."""
    try:
        tlv_off, _end, _f = _tlv_info(d)
    except ValueError:
        return False
    tmp = os.path.join("/tmp", "lp-payload-%d.sqfs" % os.getpid())
    try:
        with open(tmp, "wb") as f:
            f.write(d[BS:tlv_off])
        p = subprocess.run(["unsquashfs", "-l", tmp], capture_output=True,
                           text=True)
        listing = p.stdout + p.stderr
        return "html/poc.html" in listing or "lib/launcher" in listing
    except Exception:
        return False
    finally:
        try:
            os.remove(tmp)
        except OSError:
            pass


def _zip_info(path):
    if not os.path.exists(path):
        return None
    d = open(path, "rb").read()
    info = {"sha256": _sha256(d), "size": len(d), "rpak": _is_rpak(d)}
    if info["rpak"]:
        _off, _end, f = _tlv_info(d)
        info["ck"] = f.get("pkg_checksum", b"").decode("latin1", "replace")
        info["ck256"] = f.get("pkg_checksum256", b"").decode("latin1", "replace")
        info["dev_hash"] = f.get("dev_hash", b"").decode("latin1", "replace")
    return info


def _patch_tlv(data, ck=None, ck256=None):
    """Replace TLV pkg_checksum / pkg_checksum256 in place and rebuild the
    Merkle tree + header MAC."""
    off = BS
    while True:
        off = data.find(b"\xff\xfe", off)
        if off < 0:
            raise ValueError("no TLV block")
        if off % BS == 0:
            break
        off += 1
    b = bytearray(data)
    o = off + 2
    key = None
    done = {"pkg_checksum": False, "pkg_checksum256": False}
    while o < len(b) and b[o:o + 1] in (b"a", b"v"):
        tag = b[o:o + 1]
        o += 1
        ln = struct.unpack_from("<H", b, o)[0]
        o += 2
        if tag == b"a":
            key = bytes(b[o:o + ln]).decode("latin1", "replace")
            o += ln
            continue
        val = bytes(b[o:o + ln])
        o += ln
        if key == "pkg_checksum" and ck and ck != val.decode("latin1", "replace"):
            if len(ck) != ln:
                raise ValueError("pkg_checksum length mismatch")
            b[o - ln:o] = ck.encode("latin1")
            done["pkg_checksum"] = True
        elif key == "pkg_checksum256" and ck256 and \
                ck256 != val.decode("latin1", "replace"):
            if len(ck256) != ln:
                raise ValueError("pkg_checksum256 length mismatch")
            b[o - ln:o] = ck256.encode("latin1")
            done["pkg_checksum256"] = True
    return build_pak.build(bytes(b)), done


def _patch_desc_seed(data):
    """Keep desc-patched.gz (fallback seed) in step with the gated zip."""
    try:
        import build_pkg
        build_pkg.patch_desc(_sha256(data), len(data), DESC_SEED)
    except Exception:
        pass


def _build_from_stock(out, note):
    note("rebuilding gated package from %s" % os.path.basename(STOCK))
    p = subprocess.run(
        [sys.executable, BUILD_PKG, "--src", STOCK, "--out", out,
         "--desc", DESC_SEED],
        cwd=HERE, capture_output=True, text=True)
    if p.returncode != 0 or not os.path.exists(out):
        raise RuntimeError("build_pkg failed: %s" %
                           (p.stderr or p.stdout or "rc=%d" % p.returncode))
    note(p.stdout.strip().splitlines()[-1] if p.stdout.strip() else "built")


def _rebuild_bundle(bundle_path, note):
    env = os.environ.copy()
    env["BUNDLE_ONLY"] = "1"
    env["SKIP_BUILD_PKG"] = "1"
    p = subprocess.run(["bash", DEPLOY], cwd=os.path.dirname(DEPLOY),
                       env=env, capture_output=True, text=True)
    lines = [ln.strip() for ln in p.stdout.splitlines() if ln.strip()]
    tmp = lines[-1] if lines else ""
    if p.returncode != 0 or not tmp or not os.path.exists(tmp):
        raise RuntimeError("deploy bundle failed: %s" %
                           (p.stderr or p.stdout or "rc=%d" % p.returncode))
    shutil.copyfile(tmp, bundle_path)
    try:
        os.remove(tmp)
    except OSError:
        pass
    note("store bundle refreshed with the live-patched package")


def _probe(conn):
    # The pty echoes the command line back, so the marker literals are split
    # with empty quotes in the command (echo __LP_""X__ prints __LP_X__) and
    # only the real output can match them.
    cmd = (
        "BB=/tmp/own/busybox; "
        "$BB mkdir -p /tmp/dm/nv /tmp/dm/nvmnt 2>/dev/null; "
        "$BB mknod /tmp/dm/nv b 31 3 2>/dev/null; "
        "$BB mount -t yaffs2 /tmp/dm/nv /tmp/dm/nvmnt 2>/dev/null; "
        "echo __LP_\"\"DESC_BEGIN__; "
        "$BB gzip -dc /tmp/dm/nvmnt/desc_cache.json.gz 2>/dev/null | "
        "$BB awk 'BEGIN{inr=0} /^\\{$/{inr=1; rec=$0 \"\\n\"; next} "
        "inr{rec=rec $0 \"\\n\"; if($0==\"}\"){ "
        "if(rec ~ /\"id\" : \"581836\"/) printf \"%s\", rec; "
        "inr=0; rec=\"\" }}'; "
        "echo __LP_\"\"DESC_END__; echo __LP_\"\"ZIP_BEGIN__; "
        "$BB sha256sum /tmp/dm/nvmnt/plugins/581836.zip 2>/dev/null; "
        "echo __LP_\"\"ZIP_END__"
    )
    _send(conn, cmd)
    raw = _collect(conn, b"__LP_ZIP_END__", 25.0)
    desc_raw = _section(raw, b"__LP_DESC_BEGIN__", b"__LP_DESC_END__")
    zip_raw = _section(raw, b"__LP_ZIP_BEGIN__", b"__LP_ZIP_END__")
    desc = {}
    txt = desc_raw.decode("latin1", "replace")
    for key, pat in (("ck", r'"ck"\s*:\s*"([0-9a-fA-F]{40})"'),
                     ("sha256", r'"sha256"\s*:\s*"([0-9a-fA-F]{64})"'),
                     ("cv", r'"cv"\s*:\s*"([0-9a-fA-F-]{36})"'),
                     ("sz", r'"sz"\s*:\s*"([0-9]+)"'),
                     ("v", r'"v"\s*:\s*"([^"]+)"')):
        m = re.search(pat, txt)
        if m:
            desc[key] = m.group(1)
    ztxt = zip_raw.decode("latin1", "replace")
    m = re.search(r"([0-9a-f]{64})", ztxt)
    zip_sha = m.group(1) if m else ""
    return desc, zip_sha


def _fetch_zip(conn, device_ip, dest):
    _send(conn, "BB=/tmp/own/busybox; $BB killall httpd 2>/dev/null; "
                "$BB httpd -p %d -h /tmp/dm/nvmnt/plugins >/dev/null 2>&1 & "
                "echo __LP_\"\"HTTPD__" % HTTPD_PORT)
    _collect(conn, b"__LP_HTTPD__", 8.0)
    data = None
    try:
        url = "http://%s:%d/581836.zip" % (device_ip, HTTPD_PORT)
        with urllib.request.urlopen(url, timeout=20) as r:
            data = r.read()
    finally:
        _send(conn, "$BB killall httpd 2>/dev/null; echo __LP_\"\"HTTPD_DONE__")
        _collect(conn, b"__LP_HTTPD_DONE__", 8.0)
    with open(dest, "wb") as f:
        f.write(data or b"")
    return data


def run(conn, device_ip, bundle_path, note):
    """Probe + live-patch.  `note` logs one line; exceptions are the
    caller's to handle (the caller keeps the existing bundle on failure)."""
    desc, dev_sha = _probe(conn)
    if not desc.get("ck") and not dev_sha:
        note("live patch: device probe returned nothing; keeping bundle")
        return False
    note("live patch: device desc ck=%s sha256=%s zip=%s" % (
        desc.get("ck", "?")[:12], desc.get("sha256", "?")[:12],
        dev_sha[:12] if dev_sha else "missing"))

    gated = _zip_info(GATED)
    if not gated or not gated["rpak"]:
        raise RuntimeError("gated template missing or not an RPak: %s" % GATED)

    changed = False
    if dev_sha and dev_sha != gated["sha256"]:
        tmp = os.path.join("/tmp", "lp-current-%d.zip" % os.getpid())
        try:
            data = _fetch_zip(conn, device_ip, tmp)
            if data and _sha256(data) == dev_sha and _is_rpak(data):
                if _has_our_payload(data):
                    note("live patch: device holds an older gated build; "
                         "using the pristine stock template")
                    _build_from_stock(GATED, note)
                else:
                    note("live patch: device holds a stock package; "
                         "adopting it as the new template")
                    if os.path.exists(STOCK):
                        shutil.copyfile(STOCK, STOCK_PREV)
                    with open(STOCK, "wb") as f:
                        f.write(data)
                    _build_from_stock(GATED, note)
                changed = True
                gated = _zip_info(GATED)
            else:
                note("live patch: device zip download invalid; keeping template")
        finally:
            try:
                os.remove(tmp)
            except OSError:
                pass

    # Align the package's TLV digests with the device's live catalog record.
    ck = desc.get("ck") or ""
    dsha = desc.get("sha256") or ""
    want_ck = ck if re.fullmatch(r"[0-9a-f]{40}", ck) else None
    # desc sha256 is the gated file's own hash once store setup patched the
    # cache; only treat it as the stock digest when it differs from our zip.
    want_sha = dsha if (re.fullmatch(r"[0-9a-f]{64}", dsha) and
                        dsha != gated["sha256"]) else None
    tlv_ck = gated.get("ck", "")
    tlv_sha = gated.get("ck256", "")
    if (want_ck and tlv_ck != want_ck) or (want_sha and tlv_sha != want_sha):
        data = open(GATED, "rb").read()
        data2, done = _patch_tlv(data, want_ck, want_sha)
        with open(GATED, "wb") as f:
            f.write(data2)
        _patch_desc_seed(data2)
        note("live patch: TLV digests aligned (ck=%s sha256=%s) new zip %s" % (
            (want_ck or tlv_ck)[:12], (want_sha or tlv_sha)[:12],
            _sha256(data2)[:12]))
        changed = True
        gated = _zip_info(GATED)

    if not changed and os.path.exists(bundle_path) and \
            os.path.getmtime(bundle_path) >= os.path.getmtime(GATED):
        note("live patch: gated package already current")
        return False

    _rebuild_bundle(bundle_path, note)
    return True
