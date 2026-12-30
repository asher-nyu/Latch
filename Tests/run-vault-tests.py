"""Run VaultTests without installing an app or accessing real login items."""

from datetime import datetime, timezone
from hashlib import sha1
from pathlib import Path
from tempfile import TemporaryDirectory
import argparse
import plistlib
import re
import shutil
import subprocess
import uuid


PROJECT = Path(__file__).resolve().parents[1]


def development_profile():
    config = (PROJECT / "Config/Shared.xcconfig").read_text()
    team = re.search(r"(?m)^DEVELOPMENT_TEAM\s*=\s*(\w+)", config).group(1)
    identities = subprocess.check_output(["security", "find-identity", "-v", "-p", "codesigning"], text=True)
    locations = ["Developer/Xcode/UserData", "MobileDevice"]
    for location in locations:
        directory = Path.home() / "Library" / location / "Provisioning Profiles"
        for path in directory.glob("*.provisionprofile"):
            profile = subprocess.run(["security", "cms", "-D", "-i", path], capture_output=True)
            if profile.returncode:
                continue
            record = plistlib.loads(profile.stdout)
            entitlements = record["Entitlements"]
            if entitlements.get("com.apple.application-identifier") != team + ".*":
                continue
            if team + ".*" not in entitlements.get("keychain-access-groups", []):
                continue
            if record["ExpirationDate"] < datetime.now(timezone.utc).replace(tzinfo=None):
                continue
            for certificate in record["DeveloperCertificates"]:
                fingerprint = sha1(certificate).hexdigest().upper()
                if any(fingerprint in line and "Apple Development:" in line for line in identities.splitlines()):
                    return team, path, fingerprint
    raise SystemExit("Build Latch with Xcode first to obtain a wildcard Mac development profile.")


def run_tests(root, preferences_only=False, returns_only=False):
    team, profile, identity = development_profile()
    token = str(uuid.uuid4()).upper()
    service = "com.asherbloom.Latch.tests." + token
    executable = root / "VaultCheck"
    subprocess.run([
        "xcrun", "swiftc", "-D", "LATCH_VAULT_TESTS", "-swift-version", "6",
        "Shared/Site.swift", "Shared/Vault.swift", "Shared/SavePreference.swift",
        "Extension/SignInFlow.swift", "Tests/VaultTests.swift", "Tests/ReturnVisits.swift", "-o", executable,
    ], cwd=PROJECT, check=True)

    def host(role, group):
        bundle = root / (role + ".app")
        contents = bundle / "Contents"
        (contents / "MacOS").mkdir(parents=True)
        (contents / "Resources").mkdir()
        shutil.copy2(PROJECT / "Shared/public_suffix_list.txt", contents / "Resources")
        if role == "Extension" and not preferences_only:
            for script in ("Extension/Resources/forms.js", "Extension/Resources/content.js", "Tests/ReturnLayouts.js"):
                shutil.copy2(PROJECT / script, contents / "Resources")
        binary = contents / "MacOS" / executable.name
        shutil.copy2(executable, binary)
        shutil.copyfile(profile, contents / "embedded.provisionprofile")
        bundle_id = service + "." + role
        access_group = f"{team}.{service}.{group}"
        (contents / "Info.plist").write_bytes(plistlib.dumps({
            "CFBundleExecutable": binary.name, "CFBundleName": binary.name,
            "CFBundleIdentifier": bundle_id, "CFBundlePackageType": "APPL",
            "CFBundleVersion": "1", "LSBackgroundOnly": True, "LatchKeychainGroup": access_group,
        }))
        signing = root / (role + ".entitlements")
        signing.write_bytes(plistlib.dumps({
            "com.apple.application-identifier": team + "." + bundle_id,
            "com.apple.developer.team-identifier": team,
            "com.apple.security.app-sandbox": True,
            # WebKit will not launch inside the sandbox without network.client,
            # even for in-memory pages. Only the temporary WebKit host needs it.
            **({"com.apple.security.network.client": True} if role == "Extension" and not preferences_only else {}),
            "keychain-access-groups": [access_group],
        }))
        subprocess.run([
            "codesign", "--force", "--timestamp=none", "--options", "runtime",
            "--sign", identity, "--entitlements", signing, bundle,
        ], check=True)
        subprocess.run(["codesign", "--verify", "--strict", bundle], check=True)
        return binary

    app = host("App", "shared")
    extension = host("Extension", "shared")
    control = host("DifferentGroup", "other")
    try:
        phases = [(app, "opt-in"), (control, "opt-isolation"), (extension, "opt-read")]
        if not preferences_only:
            phases.append((extension, "returns"))
        if not preferences_only and not returns_only:
            phases.append((extension, "automatic"))
        phases += [(app, "opt-out"), (extension, "opt-disabled")]
        if not preferences_only and not returns_only:
            phases += [(app, "write"), (control, "isolated"), (extension, "share"),
                       (app, "check"), (app, "unicode"), (app, "legacy"), (extension, "history")]
        for binary, phase in phases:
            subprocess.run([binary, token, phase], check=True, timeout=90 if phase == "returns" else 20)
    finally:
        cleanup = "cleanup-preference" if preferences_only else "cleanup"
        subprocess.run([app, token, cleanup], check=True, timeout=20)
        for role in ("App", "Extension", "DifferentGroup"):
            container = Path.home() / "Library/Containers" / (service + "." + role)
            if container.is_dir() and not container.is_symlink():
                shutil.rmtree(container)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--preferences-only", action="store_true")
    mode.add_argument("--returns-only", action="store_true")
    args = parser.parse_args()
    with TemporaryDirectory(prefix="latch-vault-", dir=Path.home() / "Library" / "Caches") as directory:
        run_tests(Path(directory), args.preferences_only, args.returns_only)
