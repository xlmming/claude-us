#!/bin/zsh
set -euo pipefail
umask 077
cd "${0:A:h}/.."
[[ "$TMPBUILD" == /private/tmp/claudeus-release.* ]]
b="$TMPBUILD"
VERSION="$(/usr/bin/plutil -extract CFBundleShortVersionString raw Sources/Info.plist)"
dmg="$b/Claude-US-${VERSION}-universal.dmg"
test -f "$dmg"

cfg_dir=".."
[[ -f "$cfg_dir/CodeVersion" ]] || cfg_dir="$HOME/Library/Application Support/Claude US Launcher"
v="$(cat "$cfg_dir/CodeVersion")"

h="$b/appupd-home"
if [[ -e "$h" ]]; then mv "$h" "$b/appupd-prev-$(date +%s)"; fi
mkdir -m 700 "$h"

app="$h/AppUpdateTest.app"
mkdir -p "$app/Contents/"{Helpers,MacOS} "$h/.local/share/claude/versions"
cp -c "$HOME/.local/share/claude/versions/$v" "$h/.local/share/claude/versions/$v"
cp "$b/clean/Applications/Claude US.app/Contents/Helpers/claude-us" "$app/Contents/Helpers/"
cp Sources/Info.plist "$app/Contents/"
plutil -replace CFBundleIdentifier -string local.claudeus.appupdatetest "$app/Contents/Info.plist"
plutil -replace CFBundleExecutable -string AppUpdateTest "$app/Contents/Info.plist"

# Compile a distinct tiny signed fixture with identifier local.claudeus.gate so byte-equality distinguishes old vs new
printf 'int main(void){return 0;}\n' > "$h/old_gate.c"
/usr/bin/cc "$h/old_gate.c" -o "$h/old-gate-fixture"
chmod 700 "$h/old-gate-fixture"
codesign --force --sign - --identifier local.claudeus.gate --timestamp=none "$h/old-gate-fixture"

# Compile a tiny ad-hoc signed sleeper fixture in versions/0.0.7 for active-session testing
printf '#include <unistd.h>\nint main(void){sleep(20);return 0;}\n' > "$h/sleeper.c"
/usr/bin/cc "$h/sleeper.c" -o "$h/.local/share/claude/versions/0.0.7"
chmod 700 "$h/.local/share/claude/versions/0.0.7"
codesign --force --sign - --timestamp=none "$h/.local/share/claude/versions/0.0.7"

cp Tests/AppUpdate.swift "$h/AppUpdateTests.swift"
swiftc -D TESTING -swift-version 5 \
    Sources/{Core,CheckProcess,CodeState,FileAccess,Installation,CLIUpdate,AppUpdate,UpdateView,Settings,AccessView,Panel,MainWindowView}.swift \
    "$h/AppUpdateTests.swift" \
    -o "$app/Contents/MacOS/AppUpdateTest"
codesign -s - -f "$app"

/usr/bin/env -i HOME="$h" CFFIXED_USER_HOME="$h" USER="$USER" LOGNAME="$USER" \
    PATH=/usr/bin:/bin:/usr/sbin:/sbin LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8 \
    "$app/Contents/MacOS/AppUpdateTest" "$dmg" "$h/old-gate-fixture" "$v"
