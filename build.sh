#!/bin/sh
set -e
cd "$(dirname "$0")"
# swiftc targets the Mac it runs on, and a build for a newer macOS won't launch on an older one.
swiftc="swiftc -target $(uname -m)-apple-macos26.0"
mkdir -p build/Hop.app/Contents/MacOS build/Hop.app/Contents/Resources build/Hop.app/Contents/Library/LaunchAgents
$swiftc checks/main.swift Sources/Fuzzy.swift Sources/Plugins/Math.swift Sources/LoadAlarm.swift -o build/check && build/check
cp Info.plist build/Hop.app/Contents/
cp Resources/Hop.icns Resources/JetBrainsMono.woff2 build/Hop.app/Contents/Resources/
cp -R Resources/Fonts build/Hop.app/Contents/Resources/
cp dev.hop.launcher.suite.plist build/Hop.app/Contents/Library/LaunchAgents/
rm -rf build/Hop.dSYM
$swiftc -O -g Sources/*.swift Sources/Plugins/*.swift -o build/Hop
# Function names live in build/Hop.dSYM so crash reports stay readable, the shipped binary goes without them.
strip -x build/Hop
mv build/Hop build/Hop.app/Contents/MacOS/Hop
# A real identity keeps the same designated requirement across builds, so macOS keeps Hop's permissions.
# The hardened runtime stops other programs from injecting code into Hop, which can hold a browser's site login while downloading.
identity=$(security find-identity -v -p codesigning | awk '/Apple Development/ { print $2; exit }')
codesign -s "${identity:--}" --force --options runtime build/Hop.app
if [ "$1" = "install" ]; then
  pkill -x Hop || true
  rm -rf ~/Applications/Hop.app && mkdir -p ~/Applications && cp -R build/Hop.app ~/Applications/
  open ~/Applications/Hop.app
fi
if [ "$1" = "package" ]; then
  # A folder another Mac can install from without Xcode or a signing identity.
  folder=build/Hop-$(date +%Y-%m-%d)
  rm -rf $folder $folder.zip && mkdir -p $folder
  cp -R build/Hop.app $folder/ && cp install.sh INSTALL.md $folder/
  ditto -c -k --keepParent $folder $folder.zip
  echo "Send $PWD/$folder.zip"
fi
