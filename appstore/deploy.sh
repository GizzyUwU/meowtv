#!/bin/bash
# Deploy the on-device store (and optionally install a package).
#   usage: ./deploy.sh [package.zip]
# Reuses the restore chain: the store bundle is shipped as /tmp/own/store.zip
# and unpacked onto the device by patchonly.sh.
set -u
AP=$(cd "$(dirname "$0")" && pwd)
cd "$AP" || exit 1
ZIP=$(mktemp /tmp/store.XXXXXX.zip)

python3 - "$ZIP" "$AP/store" <<'PY'
import os, sys, zipfile
out, root = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(out, 'w', zipfile.ZIP_DEFLATED) as z:
    for dp, dn, fn in os.walk(root):
        dn.sort()
        for f in sorted(fn):
            p = os.path.join(dp, f)
            z.write(p, os.path.relpath(p, root))
print("== bundled %s" % out)
PY

STORE_ZIP=$ZIP exec "$AP/restore.sh" "${1:-}"
