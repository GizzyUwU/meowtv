#!/usr/bin/env python3
"""Interactive raw terminal client for the device netshd (config port)."""
import os
import select
import socket
import sys
import termios
import time
import tty

import devnet

HERE = os.path.dirname(os.path.abspath(__file__))
HOST = os.environ.get('ROKU_HOST') or devnet.resolve_pc(
    devnet.load_jsonc(devnet._config_path()))[1]


def port():
    return int(devnet.get('listeners.externalTerm.port', 2325))


def main():
    s = socket.create_connection((HOST, port()), timeout=10)
    fd_in = sys.stdin.fileno()
    is_tty = os.isatty(fd_in)
    old = None
    if is_tty:
        old = termios.tcgetattr(fd_in)
        tty.setraw(fd_in)
    try:
        while True:
            r, _, _ = select.select([fd_in, s], [], [])
            if s in r:
                try:
                    d = s.recv(4096)
                except OSError:
                    d = b''
                if not d:
                    sys.stdout.write('\n[root shell closed]\n')
                    sys.stdout.flush()
                    break
                os.write(sys.stdout.fileno(), d)
            if fd_in in r:
                d = os.read(fd_in, 1024)
                if not d:
                    break
                s.sendall(d)
    finally:
        if old is not None:
            termios.tcsetattr(fd_in, termios.TCSADRAIN, old)
        try:
            s.close()
        except OSError:
            pass


if __name__ == '__main__':
    main()
