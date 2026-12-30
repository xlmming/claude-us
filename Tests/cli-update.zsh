#!/bin/zsh
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
[[ "$TMPBUILD" == /private/tmp/claudeus-release.* ]]
b="$TMPBUILD"
h="$b/cliupd-home"
if [[ -e "$h" ]]; then mv "$h" "$b/cliupd-prev-$(date +%s)"; fi
mkdir -m 700 "$h"

cfg_dir=".."
[[ -f "$cfg_dir/CodeVersion" ]] || cfg_dir="$HOME/Library/Application Support/Claude US Launcher"
v="$(cat "$cfg_dir/CodeVersion")"
v_next="$(/usr/bin/python3 -c 'import sys; p=sys.argv[1].split("."); p[-1]=str(int(p[-1])+1); print(".".join(p))' "$v")"
app="$h/CLIUpdateTest.app"
mkdir -p "$app/Contents/"{Helpers,MacOS} "$h/.local/share/claude/versions"
cp -c "$HOME/.local/share/claude/versions/$v" "$h/.local/share/claude/versions/$v"
cp "$b/clean/Applications/Claude US.app/Contents/Helpers/claude-us" "$app/Contents/Helpers/"
cp Sources/Info.plist "$app/Contents/"
plutil -replace CFBundleIdentifier -string local.claudeus.cliupdatetest "$app/Contents/Info.plist"
plutil -replace CFBundleExecutable -string CLIUpdateTest "$app/Contents/Info.plist"

cp Tests/CLIUpdate.swift "$h/CLIUpdateTests.swift"
swiftc -D TESTING -swift-version 5 \
    Sources/{Core,CheckProcess,CodeState,FileAccess,Installation,CLIUpdate}.swift \
    "$h/CLIUpdateTests.swift" \
    -o "$app/Contents/MacOS/CLIUpdateTest"
codesign -s - -f "$app"

S="$HOME/Library/Application Support/Claude US Launcher"
snapshot_real() {
    local out="$1"
    {
        ls -la "$HOME/.local/bin/claude"
        shasum -a 256 "$HOME/.local/bin/claude"
        ls -la "$HOME/.local/share/claude/versions"
        find "$HOME/.local/share/claude/versions" -maxdepth 2 -type f -print0 | sort -z | xargs -0 shasum -a 256
        for p in "$HOME/.claude" "$HOME/.claude.json"; do
            if [[ -e "$p" || -L "$p" ]]; then
                ls -lad "$p"
                if [[ -d "$p" ]]; then
                    find "$p" -print0 | sort -z | while IFS= read -r -d '' f; do
                        if [[ -f "$f" && ! -L "$f" ]]; then shasum -a 256 "$f"; else ls -lad "$f"; fi
                    done
                elif [[ -f "$p" ]]; then
                    shasum -a 256 "$p"
                fi
            else
                echo "ABSENT: $p"
            fi
        done
        find "$S/Code US Profile" -print0 | sort -z | while IFS= read -r -d '' f; do
            if [[ -f "$f" && ! -L "$f" ]]; then shasum -a 256 "$f"; else ls -lad "$f"; fi
        done
        for rc in "$HOME/.zshrc" "$HOME/.zprofile" "$HOME/.bashrc" "$HOME/.bash_profile" "$HOME/.profile"; do
            if [[ -e "$rc" || -L "$rc" ]]; then ls -la "$rc"; shasum -a 256 "$rc"; else echo "ABSENT: $rc"; fi
        done
        if [[ -e "$HOME/.lm/userdata/settings.json" ]]; then
            ls -la "$HOME/.lm/userdata/settings.json"
            shasum -a 256 "$HOME/.lm/userdata/settings.json"
        fi
    } > "$out"
}

snapshot_real "$b/cliupd-real-before.txt"
/usr/bin/plutil -extract expectedIPv4 raw "$cfg_dir/LauncherPolicy.json" | \
    /usr/bin/env -i HOME="$h" CFFIXED_USER_HOME="$h" USER="$USER" LOGNAME="$USER" \
    PATH=/usr/bin:/bin:/usr/sbin:/sbin LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8 \
    "$app/Contents/MacOS/CLIUpdateTest" "$v" "$v_next"
snapshot_real "$b/cliupd-real-after.txt"
diff -u "$b/cliupd-real-before.txt" "$b/cliupd-real-after.txt"
echo "PASS U8 real environment snapshot completely unchanged"
