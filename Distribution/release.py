"""Prepare a Latch release on the signing Mac and publish that exact installer."""

import argparse
import dataclasses
import fcntl
from fnmatch import fnmatch
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
CONFIG = Path("Config/Shared.xcconfig")
RELEASES = Path("Releases")
APP_INPUTS = ("App", "Config", "Extension", "Provider", "Shared", "Latch.xcodeproj",
              "Vendor/Sparkle.framework")
PUBLIC_PATHS = ("App", "Config", "Distribution", "Extension", "Latch.xcodeproj", "Provider",
                "Shared", "Tests", "Vendor", "Website", ".github/workflows/latch-release.yml",
                "README.md", "push-to-main.sh")
EXCLUDED = ("**/.DS_Store", "**/__pycache__/**", "**/xcuserdata/**", "**/.env*", "**/.vercel/**",
            "**/*.p12", "**/*.p8", "**/*.key", "**/*.pem", "**/*.mobileprovision", "**/*.provisionprofile")
HOST = "https://latch.asher-nyu.com"
REPO = "asher-nyu/Latch"
VERSION = r"\d+\.\d+(?:\.\d+)?"


def require(ok, message):
    if not ok:
        raise RuntimeError(message)


def run(*args, capture=False):
    result = subprocess.run(args, check=True, text=True, stdout=subprocess.PIPE if capture else None)
    if capture:
        return result.stdout.strip()


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def build_input(path):
    if any(fnmatch(str(path), rule) for rule in EXCLUDED) or path.name.startswith("._"):
        return False
    if path.parts[0] == "Website":
        return (str(path) in ("Website/index.html", "Website/support/index.html",
                              "Website/privacy/index.html", "Website/vercel.json")
                or path.parent == Path("Website/assets") and path.suffix in (".png", ".css", ".js", ".svg"))
    if path.parts[0] == "Vendor":
        return True
    if path.parts[0] == "Latch.xcodeproj":
        return path.suffix in (".pbxproj", ".xcscheme") or path.name == "Package.resolved"
    if path.parts[0] == "Config":
        return path.suffix in (".xcconfig", ".plist", ".entitlements")
    return (path.suffix.lower() not in (".md", ".rst", ".tmp", ".bak", ".swp")
            and not path.name.endswith("~"))


def fingerprint(folders):
    """Hash relative names and contents, independent of file times and checkout location."""
    h = hashlib.sha256()
    for folder in folders:
        require(Path(folder).is_dir(), f"Missing build input: {folder}")
        for path in sorted(Path(folder).rglob("*")):
            if not build_input(path):
                continue
            if path.is_symlink():
                data = b"link:" + os.fsencode(os.readlink(path))
            elif path.is_file():
                data = path.read_bytes()
            else:
                continue
            if path == CONFIG:
                # A version edit alone must never ship a new app.
                data = re.sub(rb"(?m)^(CURRENT_PROJECT_VERSION|MARKETING_VERSION)\s*=.*$", b"", data)
            if path == Path("Website/index.html"):
                data = re.sub(rb"Version [0-9.]+ <span", b"Version <span", data)
            h.update(os.fsencode(path) + b"\0" + hashlib.sha256(data).digest())
    return h.hexdigest()


def snapshot():
    return {"app": fingerprint(APP_INPUTS), "website": fingerprint(("Website",))}


def write(path, data):
    if path.exists() and path.read_text() == data:
        return
    temp = path.with_name("." + path.name + ".tmp")
    temp.write_text(data)
    temp.replace(path)


def parts(version):
    major, minor, *patch = map(int, version.split("."))
    return major, minor, patch[0] if patch else 0


@dataclasses.dataclass(frozen=True)
class Release:
    version: str
    build: int

    @property
    def folder(self):
        return RELEASES / f"{self.version}-{self.build}"

    @property
    def image(self):
        return self.folder / "Updates" / f"Latch-{self.version}-{self.build}.dmg"

    @property
    def feed(self):
        return self.image.parent / "appcast.xml"

    @property
    def receipt(self):
        return self.image.with_suffix(".dmg.published.sha256")

    @property
    def manifest(self):
        return self.folder / "inputs.json"

    @property
    def pending(self):
        return self.folder / ".awaiting-github"

    def save_manifest(self, inputs):
        write(self.manifest, json.dumps(inputs, sort_keys=True, indent=2) + "\n")

    def verify_receipt(self):
        require(self.receipt.read_text().strip() == f"{digest(self.image)}  {self.image.name}",
                f"Installer and publication receipt disagree for {self.version}.")


def configured():
    config = CONFIG.read_text()
    def value(key, pattern):
        matches = re.findall(rf"(?m)^{key}[ \t]*=[ \t]*({pattern})[ \t]*$", config)
        require(len(matches) == 1, f"Invalid {key} in {CONFIG}.")
        return matches[0]
    return Release(value("MARKETING_VERSION", VERSION), int(value("CURRENT_PROJECT_VERSION", r"\d+")))


def publications():
    published = []
    for path in RELEASES.glob("*/Updates/Latch-*.dmg.published.sha256"):
        match = re.fullmatch(rf"({VERSION})-(\d+)", path.parent.parent.name)
        require(match, f"Unexpected release folder: {path}")
        release = Release(match[1], int(match[2]))
        require(path == release.receipt, f"Unexpected publication receipt: {path}")
        published.append(release)
    require(published, "Restore the published Latch releases before releasing.")
    return sorted(published, key=lambda r: r.build)


def reissue_record(previous, image, feed):
    return {"previous": previous.folder.name, "image": digest(image), "feed": digest(feed)}


def plan(previous, current, inputs, *, prepare_reissue=False):
    baseline = json.loads(previous.manifest.read_text())
    require(current.build >= previous.build and parts(current.version) >= parts(previous.version),
            "This copy is older than the last release. Sync it before publishing.")
    unchanged = inputs["app"] == baseline["app"]
    if prepare_reissue:
        require(unchanged, "The app has changes. Use --prepare to build the patch.")
    elif unchanged:
        if current == previous:
            return ("website" if inputs["website"] != baseline["website"] else "source"), previous
        # A normal push can only reissue an unchanged app after explicit preparation.
        require(current.build > previous.build and parts(current.version) > parts(previous.version)
                and current.manifest.is_file(), "Only the version changed. Prepare the reissue first.")
        candidate = json.loads(current.manifest.read_text())
        require(candidate.get("app") == inputs["app"] and current.image.is_file() and current.feed.is_file()
                and candidate.get("reissue") == reissue_record(previous, current.image, current.feed),
                "The reissue does not match its prepared installer and feed.")
        return "app", current
    major, minor, patch = parts(previous.version)
    version = (current.version if parts(current.version) > parts(previous.version)
               else f"{major}.{minor}.{patch + 1}")
    target = Release(version, max(previous.build + 1, current.build))
    # Edits after testing need a new build, without replacing a prepared DMG.
    while target.manifest.exists() and json.loads(target.manifest.read_text())["app"] != inputs["app"]:
        require(not target.pending.exists(), "Finish the interrupted deployment before changing this candidate.")
        target = Release(version, target.build + 1)
    return "app", target


def assign(release):
    config = CONFIG.read_text()
    for key, value in [("MARKETING_VERSION", release.version), ("CURRENT_PROJECT_VERSION", release.build)]:
        config = re.sub(rf"(?m)^{key}[ \t]*=.*$", f"{key} = {value}", config)
    write(CONFIG, config)
    require(configured() == release, "Version assignment failed.")
    home = Path("Website/index.html")
    write(home, re.sub(r"Version [0-9.]+ <span", f"Version {release.version} <span", home.read_text()))


def prepare(release, inputs, *, reissue_of=None):
    if release.folder.exists():
        require(release.manifest.exists() and (release.folder / "Notarized.zip").is_file() and release.image.is_file()
                and release.feed.is_file(), f"Incomplete candidate in {release.folder}.")
        if reissue_of:
            require(json.loads(release.manifest.read_text()).get("reissue")
                    == reissue_record(reissue_of, release.image, release.feed),
                    "Existing files do not match the requested reissue.")
        assign(release)
        print(f"Reusing the signed candidate in {release.folder}.", flush=True)
        return
    assign(release)
    # Keep incomplete archives and extra copies of the extension out of the project.
    with tempfile.TemporaryDirectory(prefix="latch-build-") as tmp:
        stage = Path(tmp) / "candidate"
        run("sh", "Distribution/archive.sh", stage)
        for name in ("Latch.xcarchive", "Notarized"):
            run("ditto", "-c", "-k", "--keepParent", stage / name, stage / (name + ".zip"))
            shutil.rmtree(stage / name)
        run("sh", "Distribution/package.sh", stage)
        require(snapshot()["app"] == inputs["app"] and configured() == release,
                "App inputs changed during the build. Run again.")
        require((stage / "Updates" / release.image.name).is_file() and
                (stage / "Updates/appcast.xml").is_file(), "Packaging produced a different version.")
        manifest = dict(inputs)
        if reissue_of:
            manifest["reissue"] = reissue_record(reissue_of, stage / "Updates" / release.image.name,
                                                  stage / "Updates/appcast.xml")
        (stage / release.manifest.name).write_text(json.dumps(manifest, sort_keys=True, indent=2) + "\n")
        stage.rename(release.folder)
    print(f"Prepared {release.image}.", flush=True)


def check_index(target):
    staged = run("git", "diff", "--cached", "--name-only", "--no-renames", "-z", capture=True)
    for name in filter(None, staged.split("\0")):
        if Path(name) in (target.receipt, target.manifest, target.feed):
            continue
        allowed = any(name == path or name.startswith(path + "/") for path in PUBLIC_PATHS)
        require(allowed and not any(fnmatch(name, rule) for rule in EXCLUDED),
                "Unrelated or private files are staged. Keep them separate from the Latch release.")
    return bool(staged)


def check_checkout(target):
    require(run("git", "branch", "--show-current", capture=True) == "main",
            "Run this command from Latch's main branch.")
    check_index(target)
    origin = run("git", "remote", "get-url", "--push", "--all", "origin", capture=True)
    require(origin.removesuffix(".git") in (f"git@github.com:{REPO}", f"https://github.com/{REPO}",
                                           f"ssh://git@github.com/{REPO}"),
            "The push destination must be asher-nyu/Latch.")
    remote = run("git", "ls-remote", "--exit-code", origin, "refs/heads/main", capture=True)
    run("git", "merge-base", "--is-ancestor", remote.split()[0], "HEAD")
    require(not run("git", "diff", "--name-only", "--diff-filter=U", capture=True),
            "Resolve merge conflicts before publishing.")


def check_production(previous, target):
    # Refuse to roll back a newer deployment or publish different bytes under
    # a URL that Sparkle clients may already have cached.
    with tempfile.TemporaryDirectory() as tmp:
        feed = Path(tmp) / "appcast.xml"
        run("curl", "-fsS", "--proto", "=https", "--retry", "2", "--max-time", "30",
            f"{HOST}/appcast.xml", "-o", feed)
        require(feed.read_bytes() in (previous.feed.read_bytes(), target.feed.read_bytes()),
                "The live appcast differs from both local releases. Check the deployment before retrying.")


def publish(previous, target, inputs):
    check_production(previous, target)
    # A clean checkout contains receipts. Recover missing public installers
    # before replacing a deployment that still serves those downloads.
    for old in publications():
        if not old.image.exists():
            with tempfile.TemporaryDirectory(dir=old.image.parent) as tmp:
                local = Path(tmp) / old.image.name
                run("curl", "-fsS", "--proto", "=https", "--max-time", "90", "--retry", "3",
                    f"{HOST}/downloads/{old.image.name}", "-o", local)
                require(old.receipt.read_text().strip() == f"{digest(local)}  {old.image.name}",
                        f"Unexpected download for {old.image.name}.")
                local.rename(old.image)
        old.verify_receipt()
    if target != previous:
        write(target.pending, digest(target.image) + "\n")
    run("sh", "Distribution/publish.sh", target.folder)
    target.verify_receipt()
    target.save_manifest(inputs)


def push(target, deliver):
    # Stage product files and public release metadata only. Keep signing
    # archives, credentials, temporary app bundles and local state off GitHub.
    run("git", "add", "-A", "--", *PUBLIC_PATHS, *(":(exclude)" + rule for rule in EXCLUDED))
    run("git", "add", "-f", "--", target.receipt, target.manifest, target.feed)
    changed = check_index(target)
    if deliver:
        # A retry can be empty when the previous push succeeded but Actions failed.
        run("git", "commit", "--allow-empty", "-m", f"Release Latch {target.version} (build {target.build})")
    elif changed:
        run("git", "commit", "-m", "Update Latch project")
    run("git", "push", "origin", "main:main")


def verify_github(target):
    target.verify_receipt()
    expected = digest(target.image)
    require(target.pending.read_text().strip() == expected, "The pending release DMG has changed.")
    tag = f"v{target.version}"
    url = f"https://github.com/{REPO}/releases/download/{tag}/{target.image.name}"
    print(f"Checking the GitHub release for {tag}…", flush=True)
    with tempfile.TemporaryDirectory() as tmp:
        asset = Path(tmp) / target.image.name
        for attempt in range(24):
            if attempt:
                time.sleep(10)
            result = subprocess.run(["curl", "-sL", "--proto", "=https", "--proto-redir", "=https",
                                     "--max-time", "45", "-o", asset, "-w", "%{http_code}", url],
                                    capture_output=True, text=True)
            if result.returncode == 0 and result.stdout == "200":
                require(digest(asset) == expected, "The GitHub installer differs from the verified Vercel DMG.")
                target.pending.unlink()
                print(f"Verified https://github.com/{REPO}/releases/tag/{tag}")
                return
    raise RuntimeError("Vercel is live. GitHub delivery is unconfirmed. Check the Actions run, then retry this command.")


def release(*, dry_run=False, prepare_only=False, prepare_reissue=False):
    prepare_only = prepare_only or prepare_reissue
    previous = publications()[-1]
    inputs = snapshot()
    mode, target = plan(previous, configured(), inputs, prepare_reissue=prepare_reissue)
    if previous.pending.exists():
        require(mode != "app", "Finish the pending GitHub release before starting another patch.")
    action = {"app": "Prepare a new signed update" if not target.folder.exists() else "Reuse prepared update",
              "website": "Website only, keep the current installer and feed",
              "source": "Source only, no deployment or new DMG"}[mode]
    print(f"{action} · Latch {target.version} (build {target.build})", flush=True)
    if previous.pending.exists():
        print("GitHub delivery pending for the published installer.", flush=True)
    if dry_run:
        return
    if not prepare_only:
        check_checkout(target)
    if mode == "app":
        prepare(target, inputs, reissue_of=previous if prepare_reissue else None)
    if prepare_only:
        return
    if mode in ("app", "website"):
        check_checkout(target)
        publish(previous, target, inputs)
    require(snapshot() == inputs and configured() == target,
            "Release inputs changed during publication. Inspect them before pushing.")
    deliver = target.pending.exists()
    if deliver:
        target.verify_receipt()
        require(target.pending.read_text().strip() == digest(target.image), "Pending DMG differs from the publication.")
    push(target, deliver)
    if deliver:
        verify_github(target)


if __name__ == "__main__":
    os.chdir(ROOT)
    parser = argparse.ArgumentParser(description=__doc__)
    options = parser.add_mutually_exclusive_group()
    options.add_argument("--dry-run", action="store_true", help="Inspect local changes without writing or contacting services")
    options.add_argument("--prepare", dest="prepare_only", action="store_true",
                         help="Sign and package a candidate without publishing or pushing")
    options.add_argument("--prepare-reissue", action="store_true",
                         help="Prepare a one-time new version of the same app without publishing or pushing")
    try:
        with open(__file__, "rb") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            release(**vars(parser.parse_args()))
    except BlockingIOError:
        sys.exit("A Latch release is already running.")
    except (RuntimeError, OSError, ValueError, KeyError, subprocess.CalledProcessError) as error:
        sys.exit(f"Latch release stopped. {error}")
