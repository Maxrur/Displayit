#!/bin/sh
# Build a portable ZIP without embedding a personal development certificate.
set -eu
cd "$(dirname "$0")"
DISPLAYIT_DISTRIBUTION=1 ./build-mac.sh
codesign --verify --deep --strict build/Displayit.app
out=build/Displayit
rm -rf "$out"
mkdir -p "$out"
ditto build/Displayit.app "$out/Displayit.app"
cp README.md LICENSE.txt "$out/"
rm -f build/Displayit.zip
ditto -c -k --norsrc --noextattr --keepParent "$out" build/Displayit.zip
echo "Ready: $(pwd)/build/Displayit.zip"
