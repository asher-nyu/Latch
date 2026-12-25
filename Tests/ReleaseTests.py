"""Exercise the release command with disposable files and an in-memory command runner."""
import contextlib
import io
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from Distribution import release as flow


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.addCleanup(os.chdir, Path.cwd())
        os.chdir(work.name)
        self.calls = []
        self.branch = "main"
        self.staged = "README.md"
        self.reject = None
        self.live = b"feed 9"
        self.published = {}
        self.previous = flow.Release("1.0.8", 9)
        self.next = flow.Release("1.0.9", 10)
        for item in (*flow.APP_INPUTS, "Website"):
            Path(item).mkdir(parents=True, exist_ok=True)
        flow.CONFIG.write_text("MARKETING_VERSION = 1.0.8\nCURRENT_PROJECT_VERSION = 9\n")
        self.web = Path("Website/index.html")
        self.web.write_text("Version 1.0.8 <span>Mac</span>")
        self.previous.image.parent.mkdir(parents=True)
        self.previous.image.write_bytes(b"image 9")
        self.previous.feed.write_bytes(self.live)
        self.previous.save_manifest(flow.snapshot())
        self.receipt(self.previous)
        for obj, key, fn in [(flow.subprocess, "run", self.command), (flow.time, "sleep", lambda _: None)]:
            stub = patch.object(obj, key, fn)
            stub.start()
            self.addCleanup(stub.stop)

    def receipt(self, r):
        self.published[r.image.name] = r.image.read_bytes()
        r.receipt.write_text(f"{flow.digest(r.image)}  {r.image.name}\n")

    def command(self, args, **kwargs):
        # No process may reach Git, signing services, Keychain, Vercel or GitHub.
        args = tuple(map(str, args))
        self.calls.append(args)
        program, op, *rest = args
        if self.reject == op:
            raise subprocess.CalledProcessError(1, args)
        output = ""
        if program == "git":
            if op == "branch":
                output = self.branch
            elif op == "remote":
                output = "git@github.com:asher-nyu/Latch.git"
            elif op == "ls-remote":
                output = "abc\trefs/heads/main"
            elif op == "diff" and "--cached" in rest:
                output = self.staged
            else:
                self.assertIn(op, ["diff", "commit", "add", "merge-base", "push"])
        elif program == "curl":
            path = Path(args[args.index("-o")+1])
            if path.name == "appcast.xml":
                path.write_bytes(self.live)
            else:
                path.write_bytes(self.published[path.name])
                output = "200"
        elif program == "ditto":
            Path(args[-1]).write_bytes(b"zip")
        elif program == "sh":
            folder = Path(rest[0])
            r = flow.configured()
            if op == "Distribution/archive.sh":
                (folder / "Notarized").mkdir(parents=True)
                (folder / "Latch.xcarchive").mkdir()
            elif op == "Distribution/package.sh":
                (folder / "Updates").mkdir()
                (folder / "Updates" / r.image.name).write_bytes(f"image {r.build}".encode())
                (folder / "Updates/appcast.xml").write_bytes(f"feed {r.build}".encode())
            elif op == "Distribution/publish.sh":
                self.assertEqual(folder, r.folder)
                self.live = r.feed.read_bytes()
                self.receipt(r)
            else:
                self.fail(op)
        else:
            self.fail(program)
        return subprocess.CompletedProcess(args, 0, stdout=output)

    def execute(self, **kwargs):
        with contextlib.redirect_stdout(io.StringIO()):
            flow.release(**kwargs)

    def scripts(self):
        return [Path(args[1]).name for args in self.calls if args[0] == "sh"]

    def commits(self):
        return [args[-1] for args in self.calls if args[:2] == ("git", "commit")]

    def edit(self):
        Path("Extension/content.js").write_text("change")

    def test_dry_run_is_offline_and_read_only(self):
        self.edit()
        self.execute(dry_run=True)
        self.assertEqual([], self.calls)
        self.assertEqual(flow.configured(), self.previous)

    def test_unrelated_changes_do_not_publish(self):
        Path("README.md").write_text("updated")
        Path("App/README.md").write_text("updated")
        Path("Distribution/DMG").mkdir(parents=True)
        Path("Distribution/DMG/build.sh").write_text("changed packaging only")
        Path("App/.DS_Store").write_text("ignore")
        self.execute()
        self.assertEqual(self.scripts(), [])
        self.assertEqual(self.commits(), ["Update Latch project"])
        self.assertFalse(any(c[0] == "curl" for c in self.calls))

    def test_clean_worktree(self):
        self.staged = ""
        self.execute()
        self.assertEqual(self.commits(), [])
        self.assertEqual(self.scripts(), [])
        self.assertFalse(any(c[0] == "curl" for c in self.calls))

    def test_previously_staged_files(self):
        self.edit()
        for path in ["App/.env.local", "private.zip", "Config/Signing.p12", "Releases/copy.dmg"]:
            self.staged = "README.md\0" + path + "\0"
            with self.assertRaisesRegex(RuntimeError, "private files"):
                self.execute()
        self.assertEqual(self.scripts(), [])
        self.assertEqual(self.commits(), [])

    def test_website_only_reuses_signed_assets(self):
        self.web.write_text("Revised website")
        self.previous.image.unlink()
        self.execute()
        self.execute()
        self.assertEqual(self.scripts(), ["publish.sh"])
        self.assertEqual(flow.configured(), self.previous)
        self.assertEqual(self.live, b"feed 9")
        self.assertTrue(all(not c.startswith("Release Latch ") for c in self.commits()))

    def test_auto_version_and_repeat(self):
        self.edit()
        self.execute()
        self.assertEqual(flow.configured(), self.next)
        self.assertIn("Version 1.0.9", self.web.read_text())
        self.assertEqual(self.commits(), ["Release Latch 1.0.9 (build 10)"])
        self.assertFalse(self.next.pending.exists())
        self.execute()
        self.assertEqual(self.scripts(), ["archive.sh", "package.sh", "publish.sh"])
        self.assertEqual(self.live, b"feed 10")

    def test_reuse_tested_candidate_and_explicit_version(self):
        self.edit()
        chosen = flow.Release("1.1.0", 14)
        flow.assign(chosen)
        self.execute(prepare_only=True)
        self.assertEqual(self.scripts(), ["archive.sh", "package.sh"])
        self.assertFalse(any(c[0] == "git" for c in self.calls))
        before = flow.digest(chosen.image)
        self.execute()
        self.assertEqual(self.scripts(), ["archive.sh", "package.sh", "publish.sh"])
        self.assertEqual(before, flow.digest(chosen.image))
        self.assertEqual(flow.configured(), chosen)

    def test_manual_version_without_code_is_rejected(self):
        flow.assign(self.next)
        with self.assertRaisesRegex(RuntimeError, "Only the version"):
            self.execute()
        self.assertFalse(self.calls)

    def test_reissue_is_prepared_locally_and_published_once(self):
        original = flow.snapshot()
        self.execute(prepare_reissue=True)
        self.assertEqual(flow.configured(), self.next)
        self.assertEqual(original, flow.snapshot())
        self.assertFalse(self.next.receipt.exists() or self.next.pending.exists())
        self.execute(prepare_reissue=True)
        self.execute(dry_run=True)
        self.assertFalse(any(c[0] in ("git", "curl") for c in self.calls))
        self.assertEqual(self.scripts(), ["archive.sh", "package.sh"])
        self.execute()
        self.staged = ""
        self.execute()
        self.assertEqual(self.commits(), ["Release Latch 1.0.9 (build 10)"])
        self.assertEqual(self.scripts(), ["archive.sh", "package.sh", "publish.sh"])
        self.assertEqual(self.live, b"feed 10")

    def test_reissue_rejects_replaced_installer_or_feed(self):
        self.execute(prepare_reissue=True)
        for path in (self.next.image, self.next.feed):
            original = path.read_bytes()
            path.write_bytes(b"replaced")
            with self.assertRaisesRegex(RuntimeError, "reissue"):
                self.execute()
            path.write_bytes(original)
        self.assertNotIn("publish.sh", self.scripts())

    def test_reissue_failure_is_retryable_without_publishing(self):
        self.reject = "Distribution/package.sh"
        with self.assertRaises(subprocess.CalledProcessError):
            self.execute(prepare_reissue=True)
        with self.assertRaisesRegex(RuntimeError, "Only the version"):
            self.execute()
        self.reject = None
        self.execute(prepare_reissue=True)
        self.assertEqual(flow.configured(), self.next)
        self.assertFalse(any(c[0] == "git" for c in self.calls))

    def test_reissue_does_not_mask_new_code(self):
        self.execute(prepare_reissue=True)
        self.edit()
        with self.assertRaisesRegex(RuntimeError, "app has changes"):
            self.execute(prepare_reissue=True)
        self.execute()
        self.assertEqual(flow.configured(), flow.Release("1.0.9", 11))
        self.assertEqual(self.scripts().count("archive.sh"), 2)

    def test_app_inputs(self):
        original = flow.snapshot()
        for folder in flow.APP_INPUTS:
            path = Path(folder) / {"Config": "test.entitlements",
                                   "Latch.xcodeproj": "project.pbxproj"}.get(folder, "resource.swift")
            path.write_text("new")
            self.assertNotEqual(original["app"], flow.snapshot()["app"], folder)
            path.unlink()

    def test_stale_candidate_gets_new_build(self):
        self.edit()
        self.execute(prepare_only=True)
        original = flow.digest(self.next.image)
        Path("App/changed.swift").touch()
        self.execute(prepare_only=True)
        self.assertEqual(flow.configured(), flow.Release("1.0.9", 11))
        self.assertEqual(flow.digest(self.next.image), original)
        self.assertNotIn("publish.sh", self.scripts())
        self.execute()
        self.assertEqual(self.commits(), ["Release Latch 1.0.9 (build 11)"])
        self.assertEqual(self.scripts().count("archive.sh"), 2)

    def test_branch_guard(self):
        self.branch = "other"
        self.edit()
        with self.assertRaisesRegex(RuntimeError, "main branch"):
            self.execute()
        self.assertEqual([], self.scripts())

    def test_failed_build_or_deploy_never_pushes(self):
        self.edit()
        for failure in ["Distribution/archive.sh", "Distribution/package.sh", "Distribution/publish.sh"]:
            self.reject = failure
            with self.assertRaises(subprocess.CalledProcessError):
                self.execute()
            self.assertFalse(any(c[:2] == ("git", "push") for c in self.calls))
        self.reject = None
        self.execute()
        self.assertEqual(flow.configured(), self.next)
        self.assertEqual(self.scripts().count("archive.sh"), 3)

    def test_retry_after_push_failure(self):
        self.edit()
        self.reject = "push"
        with self.assertRaises(subprocess.CalledProcessError):
            self.execute()
        self.assertTrue(self.next.pending.exists())
        self.reject = None
        self.execute()
        self.assertEqual(self.scripts(), ["archive.sh", "package.sh", "publish.sh"])
        self.assertEqual(self.commits(), ["Release Latch 1.0.9 (build 10)"]*2)
        self.assertFalse(self.next.pending.exists())

    def test_live_feed_drift(self):
        self.live = b"newer release"
        self.edit()
        with self.assertRaisesRegex(RuntimeError, "live appcast"):
            self.execute()
        self.assertNotIn("publish.sh", self.scripts())

    def test_github_bytes_must_match(self):
        self.edit()
        self.reject = "push"
        with self.assertRaises(subprocess.CalledProcessError):
            self.execute()
        self.reject = None
        self.published[self.next.image.name] = b"different"
        with self.assertRaisesRegex(RuntimeError, "GitHub installer differs"):
            self.execute()
        self.assertTrue(self.next.pending.exists())


if __name__ == "__main__":
    unittest.main()
