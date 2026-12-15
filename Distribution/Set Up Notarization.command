#!/bin/bash
set -eu
printf '%s\n' 'Latch • Apple notarization for the Mac disk image' '' \
'Use the Apple Account for team Q5VAMXPYZN.' \
'Create an app-specific password for Latch Notarization at account.apple.com.' \
'Enter it only in the hidden prompt from Apple’s notarytool. Do not use your Mac password.' \
'The tool will validate it with Apple and keep it in this Mac’s Keychain.' ''
apple_id=${LATCH_APPLE_ID:-asherbloom@nyu.edu}
[ -n "$apple_id" ] || exit 1
xcrun notarytool store-credentials Latch --team-id Q5VAMXPYZN --apple-id "$apple_id"
printf '\nLatch notarization is ready. You can close this window.\n'
