#!/usr/bin/env python3
"""Roku Channel PakV 3.0 (RPak) package builder with forged Merkle tree + MAC.

Verified format (against device zips 581836 / 11703, Dec 2026):
  file = [PakV hdr page 0x1000][payload datasz-0x1000][tree pages][trailer page 0x1000]
  tree start offset = datasz (MerkleHeader field +0x18)
  leaves  = md5(file page i) for i in 0..datasz/0x1000-1  (includes PakV hdr page)
            written 16B each from tree start, padded with 0xee to page boundary
  level1  = md5(each L0 page), padded 0xee  (single page for our sizes)
  header.root (+0x50) = md5(top tree page)
  header.MAC (+0x110) = SHA256(K || SHA256(K || header[0:0x110]))
  K = RPak shm HMAC key (ftok("/tmp/rpak_hmac_key",1)), read from
      $RPAK_HMAC_KEY or webview/tools/rpak.key (untracked)
Trailer page = header(0x110) + MAC(0x20) + zeros.
"""
import hashlib, os, struct, sys

def _load_key():
    k = os.environ.get('RPAK_HMAC_KEY', '').strip()
    if not k:
        p = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'rpak.key')
        try:
            k = open(p).read().strip()
        except OSError:
            k = ''
    if len(k) != 32:
        sys.exit('!! RPAK HMAC key missing: set RPAK_HMAC_KEY or create '
                 'webview/tools/rpak.key with the 32-hex key')
    return bytes.fromhex(k)


K = _load_key()
BS = 0x1000
EE = b'\xee'
MAGIC = 0xd3cfa6b3

def calc_mac(data: bytes) -> bytes:
    return hashlib.sha256(K + hashlib.sha256(K + data).digest()).digest()

def pad_page(b: bytes) -> bytes:
    return b + EE * ((-len(b)) % BS)

def parse(d: bytes):
    assert d[:16] == b'Roku Channel Pak', d[:16]
    assert d[0x20] == 1, 'PakV version byte'
    t = d[-BS:]
    magic, ver, x, hdrsz, pagsz, pagsz2, datasz, levels = struct.unpack('<8I', t[:0x20])
    assert magic == MAGIC, hex(magic)
    assert hdrsz == 0x110
    algo = t[0x20:0x24]
    assert algo == b'md5\x00', algo
    assert t[0x130:] == b'\x00' * (BS - 0x130)  # trailer = header + MAC + zeros
    return datasz, bytearray(t[:0x110])

def build(src: bytes, payload: bytes = None) -> bytes:
    """Rebuild tree+header+MAC. payload=None keeps src pages 0..(datasz/BS-1)."""
    datasz, hdr = parse(src)
    tree_start = datasz
    npages = tree_start // BS
    region = bytearray(src[:tree_start])
    if payload is not None:
        want = tree_start - BS           # bytes available for payload (page 1..n-1)
        assert len(payload) <= want, (len(payload), want)
        region[BS:BS + len(payload)] = payload
        # zero-fill the tail of the payload area only if src had data there we drop
    leaves = b''.join(hashlib.md5(bytes(region[i*BS:(i+1)*BS])).digest() for i in range(npages))
    l0 = pad_page(leaves)
    n_l0 = len(l0) // BS
    l1 = pad_page(b''.join(hashlib.md5(l0[i*BS:(i+1)*BS]).digest() for i in range(n_l0)))
    tree = l0 + l1
    hdr[0x50:0x60] = hashlib.md5(l1).digest()
    hdr[0x1c:0x20] = struct.pack('<I', 2)
    mac = calc_mac(bytes(hdr))
    out = bytes(region) + tree + bytes(hdr) + mac + b'\x00' * (BS - 0x130)
    assert len(out) == len(src), (len(out), len(src))
    return out

def selftest(path: str) -> bool:
    d = open(path, 'rb').read()
    out = build(d)
    ok = out == d
    print(f'{path}: selftest roundtrip {"OK" if ok else "FAIL"} (len {len(out)})')
    if not ok:
        diffs = [i for i in range(len(d)) if d[i] != out[i]]
        print('  first diffs:', [hex(x) for x in diffs[:10]], 'total', len(diffs))
    return ok

def build_file(src_path: str, payload_path: str, out_path: str):
    d = open(src_path, 'rb').read()
    datasz, hdr = parse(d)
    payload = open(payload_path, 'rb').read()
    out = build(d, payload)
    open(out_path, 'wb').write(out)
    print(f'{out_path}: built, size {len(out)}')

if __name__ == '__main__':
    if sys.argv[1] == 'selftest':
        sys.exit(0 if all(selftest(p) for p in sys.argv[2:]) else 1)
    build_file(sys.argv[1], sys.argv[2], sys.argv[3])
