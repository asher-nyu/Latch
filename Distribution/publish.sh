#!/bin/sh
# Publish precisely the site assets, signed feed, and approved public downloads.
set -eu
cd "$(dirname "$0")/.."
base=$(pwd)
[ "$#" = 1 ] || { echo 'Supply the release folder containing Updates and Notarized.' >&2; exit 64; }
release=$(cd "$1" && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/latch-publish.XXXXXXXX")
tmp=$(cd "$tmp" && pwd -P)
cleanup() {
    if [ -d "$tmp/mounted/Latch.app" ]; then
        hdiutil detach -quiet "$tmp/mounted" || return 1
    fi
    # A local signature check can register this temporary app with Launch Services.
    staged="$tmp/Notarized/Latch.app"
    if [ -d "$staged" ]; then
        /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$staged" >/dev/null 2>&1 || :
    fi
    rm -r "$tmp"
}
trap cleanup EXIT
app="$release/Notarized/Latch.app"
if [ ! -d "$app" ] && [ -f "$release/Notarized.zip" ]; then
    ditto -x -k "$release/Notarized.zip" "$tmp"
    app="$tmp/Notarized/Latch.app"
fi
# On a fresh checkout, a website-only deployment can use the existing
# notarized app inside the checksum-verified, previously published DMG.
if [ ! -d "$app" ]; then
    set -- "$release"/Updates/Latch-*.dmg
    test "$#" -eq 1 && test -f "$1.published.sha256" || exit 1
    (cd "$release/Updates" && shasum -a 256 -c "$(basename "$1").published.sha256")
    codesign --verify --strict -R='anchor apple generic and certificate leaf[subject.OU] = "Q5VAMXPYZN" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists' "$1"
    mkdir "$tmp/mounted"
    hdiutil attach -quiet -readonly -nobrowse -noautoopen -mountpoint "$tmp/mounted" "$1"
    app="$tmp/mounted/Latch.app"
fi
codesign --verify --deep --strict "$app"
xcrun stapler validate "$app"
plist="$app/Contents/Info.plist"
get() { /usr/libexec/PlistBuddy -c "Print :$1" "$plist"; }
version=$(get CFBundleShortVersionString)
build=$(get CFBundleVersion)
name="Latch-$version-$build.dmg"
test "$(basename "$release")" = "$version-$build" || { echo 'Version and release folder disagree.' >&2; exit 1; }
image="$release/Updates/$name"
feed="$release/Updates/appcast.xml"
host=https://latch.asher-nyu.com
verify_image() {
    codesign --verify --strict -R='anchor apple generic and certificate leaf[subject.OU] = "Q5VAMXPYZN" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists' "$1"
    xcrun stapler validate "$1"
    spctl -a -vv -t open --context context:primary-signature "$1"
    hdiutil verify -quiet "$1"
}
verify_image "$image"
swift Distribution/VerifyUpdates.swift "$app" "$feed" "$image"
mkdir -p "$tmp/site/downloads" "$tmp/site/support" "$tmp/site/privacy" "$tmp/site/assets"
cp Website/index.html Website/vercel.json "$tmp/site/"
cp Website/support/index.html "$tmp/site/support/"
cp Website/privacy/index.html "$tmp/site/privacy/"
cp Website/assets/*.png Website/assets/*.css Website/assets/*.js Website/assets/*.svg "$tmp/site/assets/"
cp "$feed" "$tmp/site/appcast.xml"
cp "$image" "$tmp/site/downloads/$name"
cp "$image" "$tmp/site/downloads/Latch.dmg"
# Keep previously published immutable names available if an older feed was cached.
for old in "$base"/Releases/*/Updates/Latch-*.dmg; do
    [ -f "$old" ] || continue
    [ -f "$old.published.sha256" ] || continue
    [ "$(basename "$old")" != "$name" ] || continue
    (cd "$(dirname "$old")" && shasum -a 256 -c "$(basename "$old").published.sha256")
    verify_image "$old"
    previous="$(dirname "$old")/../Notarized.zip"
    if [ -f "$previous" ]; then
        unzip -p "$previous" Notarized/Latch.app/Contents/Info.plist > "$tmp/previous.plist"
        swift Distribution/VerifyUpdates.swift "$app" "$feed" "$image" "$tmp/previous.plist"
    fi
    cp "$old" "$tmp/site/downloads/"
done
python3 - "$tmp/site" "$version" <<'PY'
from pathlib import Path
import sys,re
for html in Path(sys.argv[1]).rglob("*.html"):
    page=html.read_text().replace("<!--release-->", "").replace("<!--/release-->", "")
    page=re.sub(r"<!--preview .*? -->", "", page, flags=re.S)
    page=re.sub(r"Version [0-9.]+ <span", "Version "+sys.argv[2]+" <span",page)
    html.write_text(page)
PY
export VERCEL_TELEMETRY_DISABLED=1
vc() { npx --yes vercel@61.0.0 "$@" --scope asher-nyu --no-color --non-interactive; }
cd "$tmp/site"
vc link --yes --project latch
if [ -f .env.local ]; then rm .env.local; fi
vc deploy --prod --yes
vc domains verify latch.asher-nyu.com
cd "$base"
fetch() { curl -fsSL --proto '=https' --proto-redir '=https' --max-time 90 --retry 3 "$host/$1" -o "$tmp/$2"; }
fetch "" home.html
grep -q 'href="/downloads/Latch.dmg"' "$tmp/home.html"
grep -Fq "Version $version <span" "$tmp/home.html"
for path in support privacy; do
    fetch "$path/" "$path.html"
    cmp "$tmp/site/$path/index.html" "$tmp/$path.html"
done
fetch "downloads/$name" "$name"
fetch "downloads/Latch.dmg" Latch.dmg
fetch appcast.xml appcast.xml
cmp "$image" "$tmp/$name"
cmp "$image" "$tmp/Latch.dmg"
cmp "$feed" "$tmp/appcast.xml"
swift Distribution/VerifyUpdates.swift "$app" "$tmp/appcast.xml" "$tmp/$name"
verify_image "$tmp/Latch.dmg"
(cd "$release/Updates" && shasum -a 256 "$name" > "$name.sha256.tmp" && mv "$name.sha256.tmp" "$name.published.sha256")
printf 'Verified %s/downloads/Latch.dmg\n' "$host"
