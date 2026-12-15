#!/bin/sh
# SIGN_IDENTITY=<Developer ID Application SHA1> sh build.sh Latch.app Latch.dmg
# Without an identity this only creates a local, unsigned layout test.
set -eu
if [ "$#" -ne 2 ]; then
    echo "Usage: $0 /path/to/Latch.app /path/to/Latch.dmg" >&2
    exit 64
fi

here=$(CDPATH= cd "$(dirname "$0")" && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/latch-dmg.XXXXXXXX")
trap 'rm -r "$work"' EXIT
trap 'exit 1' HUP INT TERM

# Keep packaging dependencies isolated. For offline builds set PIP_NO_INDEX=1
# and point PIP_FIND_LINKS at a directory containing the three pinned wheels.
/usr/bin/python3 -I -m venv "$work/venv"
python="$work/venv/bin/python"
"$python" -I -m pip install --quiet --disable-pip-version-check --no-input \
    --no-deps --only-binary=:all: --require-hashes -r "$here/requirements.txt"
/usr/bin/xcrun swift "$here/Artwork.swift" "$work"
"$python" -I "$here/package.py" "$1" "$2" "$work"
