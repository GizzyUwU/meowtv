#!/bin/bash
# Build rkey (static ARMv7 Ed25519 verifier for the key-auth telnet login) and
# copy it into the store bundle at appstore/store/remote/rkey.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/.." && pwd)

echo "== building rkey (armv7-unknown-linux-musleabihf)"
( cd "$HERE" && cargo build --release --target armv7-unknown-linux-musleabihf )
BIN="$HERE/target/armv7-unknown-linux-musleabihf/release/rkey"
file "$BIN" | sed 's/^/   /'

mkdir -p "$HERE/bin" "$REPO/appstore/store/remote"
cp -f "$BIN" "$HERE/bin/rkey"
cp -f "$BIN" "$REPO/appstore/store/remote/rkey"
chmod 755 "$HERE/bin/rkey" "$REPO/appstore/store/remote/rkey"
