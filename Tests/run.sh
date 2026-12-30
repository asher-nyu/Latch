#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
tempdir=$(mktemp -d "${TMPDIR:-/tmp}/latch-tests.XXXXXXXX")
trap 'rm -rf "$tempdir"' EXIT
python3 -B Tests/ReleaseTests.py
swift Tests/FormsTests.swift
swift Tests/StandaloneTests.swift
swift Tests/ContentTests.swift
sh Tests/run-popup-tests.sh
sh Tests/run-shutterstock-frame-tests.sh
sh Tests/run-same-path-tests.sh
swiftc -D APPLE_IMPORT_TESTS Shared/Site.swift App/AppleImport.swift Tests/AppleImportTests.swift -o "$tempdir/import"
"$tempdir/import"
python3 Tests/run-vault-tests.py
# Use the checkout's public suffix list in the unbundled sign-in test binary.
swiftc -D APPLE_IMPORT_TESTS Shared/Site.swift Shared/Vault.swift Extension/SignInFlow.swift Tests/SignInTests.swift -o "$tempdir/flow"
"$tempdir/flow"
sh Tests/run-library-tests.sh
sh Tests/run-account-menu-tests.sh
sh Tests/run-site-icon-tests.sh
swiftc -D LATCH_SETUP_TESTS Shared/SavePreference.swift App/LatchSetup.swift Tests/SetupTests.swift -o "$tempdir/setup"
"$tempdir/setup"
