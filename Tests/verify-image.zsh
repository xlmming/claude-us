#!/bin/zsh
set -euo pipefail
umask 077
cd "${0:A:h}/.."
VERSION="$(/usr/bin/plutil -extract CFBundleShortVersionString raw Sources/Info.plist)"
BUILD="$(/usr/bin/plutil -extract CFBundleVersion raw Sources/Info.plist)"
b="$TMPBUILD"
dmg="$b/Claude-US-${VERSION}-universal.dmg"
test -f "$dmg"
codesign --verify --strict "$dmg"
mkdir -p "$b/mnt" "$b/clean/Applications"
hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$b/mnt" "$dmg"
trap 'hdiutil detach "$b/mnt" >/dev/null' EXIT
app="$b/mnt/Claude US.app"
test "$(readlink "$b/mnt/Applications")" = /Applications
codesign --verify --all-architectures --deep --strict "$app"
test "$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")" = "$VERSION"
test "$(plutil -extract CFBundleVersion raw "$app/Contents/Info.plist")" = "$BUILD"
ls -A "$b/mnt"
find "$app" -type f -print | sed 's|^.*Claude US.app/||'
for bin in "$app/Contents/MacOS/Claude US" "$app/Contents/Helpers/claude-us"; do
    localArchs="$(/usr/bin/lipo -archs "$bin")"
    [[ "$localArchs" == "arm64 x86_64" || "$localArchs" == "x86_64 arm64" ]]
done
/usr/bin/python3 - "$b/mnt" "$VERSION" <<'PY'
import ipaddress, json, pathlib, re, sys

mnt = pathlib.Path(sys.argv[1])
version = sys.argv[2]

root_entries = {p.name for p in mnt.iterdir()}
expected_root = {'.background.tiff', '.DS_Store', '.VolumeIcon.icns', 'Applications', 'Claude US.app'}
assert root_entries == expected_root, f"Unexpected DMG root entries: {sorted(root_entries)}"

app_contents = mnt / 'Claude US.app' / 'Contents'
app_files = {str(f.relative_to(app_contents)) for f in app_contents.rglob('*') if not f.is_symlink() and f.is_file()}
expected_app = {
    'MacOS/Claude US',
    'Info.plist',
    'Resources/ClaudeUS.icns',
    'Resources/使用说明.txt',
    'Helpers/claude-us',
    '_CodeSignature/CodeResources',
}
assert app_files == expected_app, f"Unexpected app files: {sorted(app_files)}"

guide = (app_contents / 'Resources/使用说明.txt').read_text(encoding='utf8')
assert version in guide and '@VERSION@' not in guide, 'Guide.txt version placeholder check failed'

policy_candidates = [
    pathlib.Path('../LauncherPolicy.json'),
    pathlib.Path.home() / 'Library/Application Support/Claude US Launcher/LauncherPolicy.json',
]
ip = None
for cand in policy_candidates:
    if cand.is_file():
        ip = json.loads(cand.read_text())['expectedIPv4']
        break
home = str(pathlib.Path.home())
user = pathlib.Path.home().name
forbidden_all = tuple(x for x in (ip, home, user, '/Users/', '/private/tmp/claudeus-release', '/private/var/folders/') if x)
# These three files intentionally name the blocked sandbox directory "/private/var/folders" (no trailing slash).
sandbox_rule_files = {
    'Claude US.app/Contents/MacOS/Claude US',
    'Claude US.app/Contents/Helpers/claude-us',
    'Claude US.app/Contents/Resources/使用说明.txt',
}

ipv4_re = re.compile(rb'(?<![0-9.])(?:[0-9]{1,3}\.){3}[0-9]{1,3}(?![0-9.])')
doc_net = ipaddress.IPv4Network('192.0.2.0/24')

scanned = []
for f in sorted(mnt.rglob('*')):
    if f.is_symlink() or not f.is_file():
        continue
    rel = str(f.relative_to(mnt))
    scanned.append(rel)
    data = f.read_bytes()
    patterns = list(forbidden_all)
    if rel not in sandbox_rule_files:
        patterns.append('/private/var/folders')
    for raw in patterns:
        for enc in ('utf8', 'utf-16le'):
            assert raw.encode(enc) not in data, f"Residual pattern {raw!r} ({enc}) found in {rel}"
    if f.suffix in ('.plist', '.txt') or f.name in ('CodeResources', '.DS_Store'):
        for m in ipv4_re.findall(data):
            s = m.decode('ascii')
            try:
                addr = ipaddress.IPv4Address(s)
            except ValueError:
                continue
            assert addr in doc_net, f"Unexpected IPv4 {s} in {rel}"

print(f"PASS DMG root whitelist ({len(expected_root)} entries), {len(scanned)} regular files scanned cleanly, version {version}, no local home/user/tmp/IP residue")
PY
ditto "$app" "$b/clean/Applications/Claude US.app"
hdiutil detach "$b/mnt"
trap - EXIT
./Tests/first-run.sh
