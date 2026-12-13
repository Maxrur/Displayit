#!/bin/sh
# Builds Displayit for Mac, puts it in ~/Applications and adds it to Resolve's Workspace > Scripts menu.
set -e
cd "$(dirname "$0")"
./build-mac.sh
mkdir -p "$HOME/Applications"
rm -rf "$HOME/Applications/Displayit.app"
cp -R build/Displayit.app "$HOME/Applications/"
SCRIPTS="$HOME/Library/Application Support/Blackmagic Design/DaVinci Resolve/Fusion/Scripts/Utility"
mkdir -p "$SCRIPTS"
cp Resolve/Displayit.lua "$SCRIPTS/"
echo "Installed. Restart Resolve, then choose Workspace > Scripts > Displayit."
