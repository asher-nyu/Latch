"""Lay out a Latch image without scripting Finder or editing the signed app."""
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile

import dmgbuild
from ds_store import DSStore


POSITIONS = {"Latch.app": (157, 159), "Applications": (435, 159)}
SIZE = (592, 308)
ICON_SIZE = 128


def check(condition, message):
    if not condition:
        raise SystemExit(message)


def signature(path):
    subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", path], check=True)
    details = subprocess.run(["/usr/bin/codesign", "-dv", "--verbose=4", path],
                             check=True, capture_output=True, text=True).stderr.splitlines()
    return {name: next(line.split("=", 1)[1] for line in details if line.startswith(name + "="))
            for name in ("CDHash", "Authority", "TeamIdentifier")}


def verify(image, mount, expected):
    subprocess.run(["/usr/bin/hdiutil", "verify", "-quiet", image], check=True)
    mount.mkdir()
    subprocess.run(["/usr/bin/hdiutil", "attach", "-readonly", "-nobrowse", "-noautoopen",
                    "-quiet", "-mountpoint", mount, image], check=True)
    try:
        visible = {p.name for p in mount.iterdir() if not p.name.startswith(".")}
        check(visible == set(POSITIONS), "The Finder window has unexpected items.")
        check(os.readlink(mount / "Applications") == "/Applications", "Incorrect destination shortcut.")
        check(signature(mount / "Latch.app") == expected, "The packaged app signature changed.")
        check((mount / ".background.tiff").stat().st_size > 0, "Missing Finder background.")
        with DSStore.open(str(mount / ".DS_Store"), "r") as store:
            settings = store["."]["icvp"]
            check(settings["backgroundType"] == 2 and settings["backgroundImageAlias"]
                  and settings["iconSize"] == ICON_SIZE and not store["."]["bwsp"]["ShowToolbar"],
                  "Finder layout verification failed.")
            for name, position in POSITIONS.items():
                check(store[name]["Iloc"] == position, "Unexpected Finder position for " + name)
    finally:
        subprocess.run(["/usr/bin/hdiutil", "detach", "-quiet", mount], check=True)


def build(source, destination, work):
    app = source.resolve(strict=True)
    output = destination.absolute()
    check(output.suffix == ".dmg" and not output.is_symlink(), "Choose a .dmg output path.")
    check(app not in output.resolve().parents, "Keep DMGs outside the app bundle.")
    metadata = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    check(metadata["CFBundleIdentifier"] == "com.asherbloom.Latch", "Expected the Latch application.")
    expected = signature(app)
    identity = os.environ.get("SIGN_IDENTITY")
    if identity:
        check(expected["Authority"].startswith("Developer ID Application:"),
              "A release disk image needs a Developer ID Application signed app.")
    else:
        print("Building an unsigned local test image. Do not distribute it.", file=sys.stderr)

    output.parent.mkdir(parents=True, exist_ok=True)
    # Stage next to the destination so a failure can't overwrite a working release.
    with tempfile.TemporaryDirectory(prefix=".latch-", dir=output.parent) as stage:
        image = Path(stage) / "Latch.dmg"
        # Setting Finder's Hide Extension flag adds FinderInfo to the signed app
        # and breaks strict verification. Leave the original bundle untouched.
        dmgbuild.build_dmg(str(image), "Latch", settings={
            "format": "UDZO", "compression_level": 9,
            "files": [(str(app), "Latch.app")],
            "symlinks": {"Applications": "/Applications"},
            "icon": str(app / "Contents/Resources/Latch.icns"),
            "background": str(work / "background.png"),
            "window_rect": ((240, 165), SIZE),
            "icon_size": ICON_SIZE, "text_size": 13,
            "icon_locations": POSITIONS,
        })
        if identity:
            subprocess.run(["/usr/bin/codesign", "--sign", identity, "--timestamp",
                            "--identifier", "com.asherbloom.Latch.dmg", image], check=True)
            signed = signature(image)
            check(signed["Authority"].startswith("Developer ID Application:")
                  and signed["TeamIdentifier"] == expected["TeamIdentifier"],
                  "The image and app must be Developer ID signed by the same team.")
        verify(image, work / "check", expected)
        os.replace(image, output)
    print("Verified disk image", output)


if __name__ == "__main__":
    build(*map(Path, sys.argv[1:]))
