#!/bin/sh
# Set LATCH_PREVIEW_DIR to an existing directory for synthetic light and dark previews.
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/latch-account-menu.XXXXXXXX")
trap 'rm -r "$work"' EXIT

# Compile the same private views as Safari, without its handler or Keychain access.
{
    echo 'import SwiftUI'
    awk '/^struct (PasswordHistoryEntry|Login|SiteLogins):/ { emit=1 }
         /^private struct (AccountList|AccountButtonStyle):/ { emit=1 }
         emit { print }
         /^}/ { emit=0 }' Shared/Vault.swift Extension/SafariExtensionHandler.swift
} > "$work/AccountMenuTests.swift"
if grep -Eq 'arrow\.turn\.down\.left|↩|systemName: "return"' "$work/AccountMenuTests.swift"; then
    echo "Account rows must not suggest that filling a login submits it." >&2
    exit 1
fi
cat Tests/AccountMenuTests.swift >> "$work/AccountMenuTests.swift"
swiftc -D LATCH_ACCOUNT_MENU_TESTS Shared/Site.swift "$work/AccountMenuTests.swift" -o "$work/account-menu-tests"
"$work/account-menu-tests"
