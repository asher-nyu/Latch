#!/bin/sh
# Create a universal macOS archive and send it to Apple's Developer ID notary service.
set -eu
cd "$(dirname "$0")/.."
base="$(pwd)"
release=${1:?Specify a fresh output folder for this version.}
mkdir -p "$release"
release=$(cd "$release" && pwd)
for existing in Latch.xcarchive Latch.xcarchive.zip Notarized Notarized.zip Updates; do
    [ ! -e "$release/$existing" ] || { echo 'Choose a new release directory.' >&2; exit 1; }
done
work=$(mktemp -d "${TMPDIR:-/tmp}/latch-archive.XXXXXXXX")
work=$(cd "$work" && pwd -P)
finish() {
    product="$work/DD/Build/Intermediates.noindex/ArchiveIntermediates/Latch/InstallationBuildProductsLocation/Applications/Latch.app"
    for name in LatchExtension LatchProvider; do
        /usr/bin/pluginkit -r "$product/Contents/PlugIns/$name.appex" >/dev/null 2>&1 || true
    done
    # Unregister the temporary host too, before its path disappears. Otherwise
    # Safari can retain a second row with a blank icon after the build.
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$product" >/dev/null 2>&1 || :
    rm -r "$work"
}
trap finish EXIT
sh Tests/run.sh
xcodebuild -project Latch.xcodeproj -scheme Latch -destination 'generic/platform=macOS' \
  -configuration Release -derivedDataPath "$work/DD" -archivePath "$release/Latch.xcarchive" \
  -allowProvisioningUpdates archive
test "$(/usr/libexec/PlistBuddy -c 'Print :method' Distribution/Notarize.plist)" = 'developer-id'
xcodebuild -exportArchive -allowProvisioningUpdates -archivePath "$release/Latch.xcarchive" \
  -exportPath "$work/NotaryOutput" -exportOptionsPlist "$base/Distribution/Notarize.plist"
tries=0
until xcodebuild -exportNotarizedApp -archivePath "$release/Latch.xcarchive" -exportPath "$release/Notarized"; do
    tries=$((tries + 1))
    if [ "$tries" -ge 30 ]; then echo 'Review the Apple notarization status in Xcode.' >&2; exit 1; fi
    sleep 20
done
app="$release/Notarized/Latch.app"
codesign --verify --strict --deep "$app"
xcrun stapler validate "$app"
spctl -a -vv -t execute "$app"
for binary in "$app/Contents/MacOS/Latch" "$app"/Contents/PlugIns/*.appex/Contents/MacOS/Latch*; do
    arches=$(lipo -archs "$binary")
    for arch in arm64 x86_64; do
        case " $arches " in
            *" $arch "*) ;;
            *) echo "Missing $arch in $binary" >&2; exit 1;;
        esac
    done
done
