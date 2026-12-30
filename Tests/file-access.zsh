#!/bin/zsh
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
[[ "$TMPBUILD" == /private/tmp/claudeus-release.* ]]
h="$TMPBUILD/files-home"
if [[ -e "$h" ]];then mv "$h" "$TMPBUILD/files-prev-$(date +%s)";fi
mkdir -m 700 "$h"
swiftc -swift-version 5 Sources/{Core,CheckProcess,CodeState,FileAccess,AccessView,Installation}.swift Tests/FileTests.swift -o "$TMPBUILD/file-tests"
/usr/bin/env -i HOME="$h" CFFIXED_USER_HOME="$h" LANG=en_US.UTF-8 PATH=/usr/bin:/bin "$TMPBUILD/file-tests"
