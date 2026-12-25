#!/bin/sh
# Optional: set LATCH_PREVIEW_DIR to an existing directory to keep the two PNGs.
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/latch-library.XXXXXXXX")
trap 'rm -r "$work"' EXIT

# Test the real models and view in one file so fixtures can set the disclosure
# state and record password changes. Exclude both the app entry point and Vault.
{
    echo 'import Foundation'
    echo 'import Combine'
    awk '/^struct (AccountID|AccountRow|PasswordHistoryEntry|Login|SiteLogins|LibraryChanges):/ { emit=1 }
         emit { print }
         /^}/ { emit=0 }' Shared/Vault.swift App/LatchApp.swift
    cat App/LoginDetail.swift Tests/LibraryTests.swift
} > "$work/LibraryTests.swift"
swiftc -D LATCH_LIBRARY_TESTS Shared/Site.swift App/SiteIcon.swift "$work/LibraryTests.swift" -o "$work/library-tests"
"$work/library-tests"
