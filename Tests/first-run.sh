#!/bin/zsh
set -euo pipefail
umask 077
cd "${0:A:h}/.."
b="$TMPBUILD"
testcopy="$b/clean/Applications/Claude US.app"
test -x "$testcopy/Contents/Helpers/claude-us"
codesign --verify --strict --deep "$testcopy"
cfg_dir=".."
[[ -f "$cfg_dir/CodeVersion" ]] || cfg_dir="$HOME/Library/Application Support/Claude US Launcher"
code="$(cat "$cfg_dir/CodeVersion")"
mkdir -p "$b/clean/.local/share/claude/versions"
test -e "$b/clean/.local/share/claude/versions/$code" || cp -c "$HOME/.local/share/claude/versions/$code" "$b/clean/.local/share/claude/versions/$code"
testapp="$b/FirstUseFixture.app"
mkdir -p "$testapp/Contents/"{Helpers,MacOS,Resources}
cp "$testcopy/Contents/Helpers/claude-us" "$testapp/Contents/Helpers/"
cp "$testcopy/Contents/Resources/ClaudeUS.icns" "$testapp/Contents/Resources/"
cp Sources/Info.plist "$testapp/Contents/"
plutil -replace CFBundleIdentifier -string local.claudeus.tests "$testapp/Contents/Info.plist"
plutil -replace CFBundleExecutable -string FirstUse "$testapp/Contents/Info.plist"
swiftc -swift-version 5 Sources/{Core,CheckProcess,CodeState,FileAccess,Installation,CLIUpdate,AppUpdate,UpdateView,Settings,AccessView,Panel,MainWindowView}.swift Tests/FirstRun.swift -o "$testapp/Contents/MacOS/FirstUse"
codesign -s - -f "$testapp"
clean=(/usr/bin/env -i PATH="/usr/bin:/bin" HOME="$b/clean" CFFIXED_USER_HOME="$b/clean" LANG=en_US.UTF-8)
/usr/bin/plutil -extract expectedIPv4 raw "$cfg_dir/LauncherPolicy.json" | "$clean[@]" "$testapp/Contents/MacOS/FirstUse" "$b"
if [[ -d /Applications/Claude.app || -d "$b/clean/Applications/Claude.app" ]]; then
    "$clean[@]" "$testcopy/Contents/MacOS/Claude US" --check-only
else
    result=0
    "$clean[@]" "$testcopy/Contents/MacOS/Claude US" --check-only > "$b/no-desktop.txt" || result=$?
    [[ "$result" == 1 ]] && grep -q '未找到 Claude' "$b/no-desktop.txt" || exit 110
    echo 'PASS desktop check reports unavailable without opening anything'
fi
"$clean[@]" "$b/clean/.local/bin/claude" --claude-us-check | sed 's/[0-9]\{1,3\}\.[0-9]\{1,3\}\.[0-9]\{1,3\}\.[0-9]\{1,3\}/[redacted]/g'
"$clean[@]" "$b/clean/.local/bin/claude" --version
