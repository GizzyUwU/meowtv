#!/usr/bin/env python3
"""JSONC (JSON with // and /* */ comments) loader shared by the PoC scripts.

The config is read-only for the code: config.jsonc is written by hand.

CLI (used by setup.sh):
    jsonc.py <config.jsonc> [key path...]
prints the value at the key path (empty if missing).
"""
import json
import sys


def strip_comments(s):
    out = []
    i, n = 0, len(s)
    in_str = False
    while i < n:
        c = s[i]
        if in_str:
            out.append(c)
            if c == "\\" and i + 1 < n:
                out.append(s[i + 1])
                i += 2
                continue
            if c == '"':
                in_str = False
            i += 1
            continue
        if c == '"':
            in_str = True
            out.append(c)
            i += 1
        elif c == "/" and i + 1 < n and s[i + 1] == "/":
            while i < n and s[i] != "\n":
                i += 1
        elif c == "/" and i + 1 < n and s[i + 1] == "*":
            i += 2
            while i + 1 < n and not (s[i] == "*" and s[i + 1] == "/"):
                i += 1
            i += 2
        else:
            out.append(c)
            i += 1
    return "".join(out)


def loads(s):
    return json.loads(strip_comments(s))


def load(path):
    with open(path) as f:
        return loads(f.read())


def main():
    if len(sys.argv) < 2:
        print("usage: jsonc.py <config.jsonc> [key path...]", file=sys.stderr)
        return 2
    cfg = load(sys.argv[1])
    for k in sys.argv[2:]:
        cfg = cfg.get(k) if isinstance(cfg, dict) else None
    print("" if cfg is None else cfg)
    return 0


if __name__ == "__main__":
    sys.exit(main())
