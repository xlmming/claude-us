#!/bin/zsh
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
[[ "$TMPBUILD" == /private/tmp/claudeus-release.* ]]
old="$1"
b="$TMPBUILD"
h="$b/upgrade-home"
[[ ! -e "$h" ]]
app="$h/Upgrade.app"
cfg_dir=".."
[[ -f "$cfg_dir/CodeVersion" ]] || cfg_dir="$HOME/Library/Application Support/Claude US Launcher"
v="$(cat "$cfg_dir/CodeVersion")"
v_next="$(/usr/bin/python3 -c 'import sys; p=sys.argv[1].split("."); p[-1]=str(int(p[-1])+1); print(".".join(p))' "$v")"
mkdir -p "$app/Contents/"{Helpers,MacOS} "$h/.local/share/claude/versions"
cp -c "$HOME/.local/share/claude/versions/$v" "$h/.local/share/claude/versions/$v"
cp -c "$HOME/.local/share/claude/versions/$v" "$h/.local/share/claude/versions/$v_next"
cp "$old" "$h/old-entry"
cp "$b/clean/Applications/Claude US.app/Contents/Helpers/claude-us" "$app/Contents/Helpers/"
cp Sources/Info.plist "$app/Contents/"
plutil -replace CFBundleIdentifier -string local.claudeus.upgradetest "$app/Contents/Info.plist"
plutil -replace CFBundleExecutable -string Upgrade "$app/Contents/Info.plist"
swiftc -swift-version 5 Sources/{Core,CheckProcess,CodeState,FileAccess,Installation,CodeMonitor}.swift Tests/Upgrade.swift -o "$app/Contents/MacOS/Upgrade"
codesign -s - -f "$app"
/usr/bin/env -i HOME="$h" CFFIXED_USER_HOME="$h" PATH=/usr/bin:/bin LANG=en_US.UTF-8 "$app/Contents/MacOS/Upgrade" "$v" "$v_next"
