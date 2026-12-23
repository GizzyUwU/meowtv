#!/usr/bin/env python3
"""Send a command to the device netshd (port from config.jsonc) and print its output.
usage: tools/devsh.py '<shell command>'
       echo 'multi line' | tools/devsh.py
"""
import os
import re
import socket
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
CONFIG = os.path.join(HERE, '..', '..', 'config.jsonc')
HOST = os.environ.get('ROKU_HOST', '<device-ip>')
MARK = '.__DEVSH_DONE__'


def port():
    try:
        txt = open(CONFIG).read()
        m = re.search(r'"externalTerm"\s*:\s*\{[^}]*"port"\s*:\s*(\d+)', txt)
        if m:
            return int(m.group(1))
    except OSError:
        pass
    return 2325


def main():
    if len(sys.argv) > 1:
        cmd = ' '.join(sys.argv[1:])
    else:
        cmd = sys.stdin.read()
    s = socket.create_connection((HOST, port()), timeout=5)
    s.settimeout(0.3)
    # drain initial banner/prompt
    time.sleep(0.15)
    try:
        while True:
            d = s.recv(4096)
            if not d:
                break
    except socket.timeout:
        pass
    full = cmd + "\necho " + MARK + ":$?\n"
    s.sendall(full.encode())
    buf = b''
    deadline = time.time() + 30
    while time.time() < deadline:
        try:
            d = s.recv(65536)
            if not d:
                break
            buf += d
            if MARK.encode() in buf:
                break
        except socket.timeout:
            continue
    s.close()
    txt = buf.decode('latin1', 'replace')
    idx = txt.find(MARK)
    if idx >= 0:
        txt = txt[:idx]
    sys.stdout.write(txt)
    sys.stdout.flush()


if __name__ == '__main__':
    main()
