#!/bin/sh
# This script is sourced by the release workflow, which supplies WORK.
set -eu
sparkle_version=2.11.0
archive="$WORK/Sparkle-$sparkle_version.tar.xz"
checksum=34940e60a4f8a0b1c3bcbb8a6ecc15a0708b55d0b667e9a3bfc732df354bb89e
curl -fsSL --proto '=https' --proto-redir '=https' --retry 3 \
    "https://github.com/sparkle-project/Sparkle/releases/download/$sparkle_version/Sparkle-$sparkle_version.tar.xz" -o "$archive"
printf '%s  %s\n' "$checksum" "$archive" | shasum -a 256 -c -
mkdir -p "$WORK/sparkle"
tar -xJf "$archive" -C "$WORK/sparkle" bin
