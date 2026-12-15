#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/latch-site-icon.XXXXXXXX")
trap 'rm -r "$work"' EXIT
# The existing fixture flag loads the bundled suffix list from the source tree.
swiftc -D APPLE_IMPORT_TESTS -D SITE_ICON_TESTS Shared/Site.swift App/SiteIcon.swift Tests/SiteIconTests.swift -o "$work/site-icons"
"$work/site-icons"
