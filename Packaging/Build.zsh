#!/bin/zsh
set -euo pipefail
umask 022
cd "${0:A:h}/.."
VERSION="$(/usr/bin/plutil -extract CFBundleShortVersionString raw Sources/Info.plist)"
BUILD="$(/usr/bin/plutil -extract CFBundleVersion raw Sources/Info.plist)"
CORE_VERSION="$(/usr/bin/sed -n 's/^let appVersion = "\([^"]*\)"$/\1/p' Sources/Core.swift)"
if [[ "$VERSION" != "$CORE_VERSION" || -z "$VERSION" || -z "$BUILD" ]]; then
    echo "Version mismatch: Info.plist=${VERSION} (${BUILD}), Core.swift=${CORE_VERSION}" >&2
    exit 1
fi
build="${TMPBUILD:?Point TMPBUILD to a private build directory}"
app="$build/Claude US.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Helpers"
cp Sources/Info.plist "$app/Contents/Info.plist"
/usr/bin/sed "s/@VERSION@/$VERSION/g" Packaging/Guide.txt > "$app/Contents/Resources/使用说明.txt"
cd Sources
for a in arm64 x86_64; do
    opts=(-target "$a-apple-macosx14.0" -O -whole-module-optimization -swift-version 5 -file-prefix-map "$PWD=Sources" -file-prefix-map "$HOME=/home/user" -Xlinker -no_adhoc_codesign)
    /usr/bin/swiftc "$opts[@]" -module-name ClaudeUS Core.swift CheckProcess.swift CodeState.swift FileAccess.swift Installation.swift CLIUpdate.swift AppUpdate.swift UpdateView.swift Settings.swift AccessView.swift CodeMonitor.swift Panel.swift MainWindowView.swift Launcher.swift -o "$build/gui-$a"
    /usr/bin/swiftc "$opts[@]" -module-name ClaudeUSGate Core.swift CheckProcess.swift CodeState.swift FileAccess.swift CLIRetry.swift CodeGate.swift -o "$build/gate-$a"
done
/usr/bin/lipo -create "$build/gui-arm64" "$build/gui-x86_64" -output "$app/Contents/MacOS/Claude US"
/usr/bin/lipo -create "$build/gate-arm64" "$build/gate-x86_64" -output "$app/Contents/Helpers/claude-us"
chmod 755 "$app/Contents/MacOS/Claude US" "$app/Contents/Helpers/claude-us"
/usr/bin/lipo -archs "$app/Contents/MacOS/Claude US"
/usr/bin/lipo -archs "$app/Contents/Helpers/claude-us"
