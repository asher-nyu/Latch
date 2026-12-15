#!/bin/sh
# Take an accepted archive, sign and notarize its disk image, and sign the feed.
set -eu
cd "$(dirname "$0")/.."
test "$#" = 1 || { echo 'Supply the archive.sh release directory.' >&2; exit 64; }
release=$(cd "$1" && pwd)
WORK=$(mktemp -d "${TMPDIR:-/tmp}/latch-package.XXXXXXXX")
WORK=$(cd "$WORK" && pwd -P)
cleanup() {
    staged="$WORK/Notarized/Latch.app"
    if [ -d "$staged" ]; then
        /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$staged" >/dev/null 2>&1 || :
    fi
    rm -r "$WORK"
}
trap cleanup EXIT
app="$release/Notarized/Latch.app"
if [ ! -d "$app" ] && [ -f "$release/Notarized.zip" ]; then
    ditto -x -k "$release/Notarized.zip" "$WORK"
    app="$WORK/Notarized/Latch.app"
fi
plist="$app/Contents/Info.plist"
get() { /usr/libexec/PlistBuddy -c "Print :$1" "$plist"; }
version=$(get CFBundleShortVersionString)
build=$(get CFBundleVersion)
test "$(get CFBundleIdentifier)" = com.asherbloom.Latch
test "$(get SUFeedURL)" = https://latch.asher-nyu.com/appcast.xml
codesign --verify --strict --deep "$app"
xcrun stapler validate "$app"
spctl -a -vv -t execute "$app"
SIGN_IDENTITY=${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/Developer ID Application: .*\(Q5VAMXPYZN\)/ {print $2;exit}')}
[ -n "$SIGN_IDENTITY" ] || { echo 'A local Developer ID Application certificate is needed.' >&2; exit 1; }
export SIGN_IDENTITY
profile=${NOTARY_PROFILE:-Latch}
if [ -z "${SPARKLE_BIN:-}" ]; then
    . Distribution/get-sparkle.sh
    SPARKLE_BIN="$WORK/sparkle/bin"
fi
file="Latch-$version-$build.dmg"
dir="$release/Updates"
mkdir -p "$dir"
test ! -e "$dir/appcast.xml" || { echo 'An update is already signed in this directory.' >&2; exit 1; }
if [ ! -f "$dir/$file" ]; then
    sh Distribution/DMG/build.sh "$app" "$dir/$file"
fi
image="$dir/$file"
codesign --verify --strict -R='anchor apple generic and certificate leaf[subject.OU] = "Q5VAMXPYZN" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists' "$image"
if ! xcrun stapler validate "$image" >/dev/null 2>&1; then
    xcrun notarytool submit "$image" --keychain-profile "$profile" --wait
    xcrun stapler staple "$image"
fi
xcrun stapler validate "$image"
spctl -a -vv -t open --context context:primary-signature "$image"
hdiutil verify -quiet "$image"
"$SPARKLE_BIN/generate_appcast" --account com.asherbloom.Latch --maximum-deltas 0 \
  --download-url-prefix https://latch.asher-nyu.com/downloads/ "$dir"
swift Distribution/VerifyUpdates.swift "$app" "$dir/appcast.xml" "$image"
shasum -a 256 "$image"
