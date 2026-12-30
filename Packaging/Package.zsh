#!/bin/zsh
set -euo pipefail
umask 022
cd "${0:A:h}/.."
VERSION="$(/usr/bin/plutil -extract CFBundleShortVersionString raw Sources/Info.plist)"
BUILD="$(/usr/bin/plutil -extract CFBundleVersion raw Sources/Info.plist)"
build="${TMPBUILD:?Point TMPBUILD to a private build directory}"
app="$build/Claude US.app"
dmg="$build/Claude-US-${VERSION}-universal.dmg"
cp "$build/ClaudeUS.icns" "$app/Contents/Resources/ClaudeUS.icns"
chmod 755 "$app" "$app/Contents" "$app/Contents/"{MacOS,Resources,Helpers}
chmod 644 "$app/Contents/Resources/"* "$app/Contents/Info.plist"
chmod 755 "$app/Contents/Helpers/claude-us" "$app/Contents/MacOS/Claude US"
plutil -lint "$app/Contents/Info.plist"
codesign --force --sign - --identifier local.claudeus.gate --timestamp=none "$app/Contents/Helpers/claude-us"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --deep --strict --all-architectures "$app"
"$build/venv/bin/dmgbuild" -s Packaging/Disk.py --detach-retries 10 "Claude US ${VERSION}" "$dmg"
codesign --force --sign - --timestamp=none --identifier local.claudeus.installer "$dmg"
codesign --verify --strict "$dmg"
hdiutil verify "$dmg" | tail -2
