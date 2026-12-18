#!/bin/sh
# Installs the Hop build that sits next to this script. Run it as: sh install.sh
set -e
cd "$(dirname "$0")"
[ "$(uname -m)" = arm64 ] || { echo "This build is for Apple silicon Macs. On an Intel Mac, build from source: see INSTALL.md"; exit 1; }
[ "$(sw_vers -productVersion | cut -d. -f1)" -ge 26 ] || { echo "Hop needs macOS 26 or newer"; exit 1; }
pkill -x Hop && while pgrep -x Hop >/dev/null; do sleep 0.2; done || true
mkdir -p ~/Applications
rm -rf ~/Applications/Hop.app && cp -R Hop.app ~/Applications/
# This build isn't notarized by Apple, so macOS would refuse to open a downloaded copy.
xattr -dr com.apple.quarantine ~/Applications/Hop.app 2>/dev/null || true
open ~/Applications/Hop.app
echo "Hop is in ~/Applications. Press Option+Space to open it."
