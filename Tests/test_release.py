import argparse
import contextlib
import io
from pathlib import Path
import plistlib
import subprocess
import tempfile
import unittest
from unittest.mock import patch

from Scripts import release


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)

    def test_project_version(self):
        version, base = release.version_settings()
        self.assertRegex(version, release.VERSION)
        self.assertGreater(base, 0)

    def test_invalid_settings(self):
        path = self.root / "Version.xcconfig"
        for version, build in [("1.0", "7"), ("1.02.0", "7"), ("1.0.0", "0"), ("1.0.0", "8a")]:
            with self.subTest(version=version, build=build):
                path.write_text(f"MARKETING_VERSION = {version}\nCURRENT_PROJECT_VERSION = {build}")
                with self.assertRaises(ValueError):
                    release.version_settings(path)

    def test_duplicate_and_older_versions_are_rejected(self):
        tags = ["v1.9.9", "v1.10.0", "other", "v2.0.0-beta"]
        self.assertEqual(release.latest_version("1.11.0", tags), "v1.10.0")
        for version in ("1.10.0", "1.9.10"):
            with self.assertRaises(ValueError):
                release.latest_version(version, tags)

    def test_changelog_and_build_number(self):
        def git(*args):
            subprocess.run(["git", "-c", "user.name=Tests", "-c", "user.email=test@example.com",
                            *args], cwd=self.root, check=True, capture_output=True)

        git("init")
        git("commit", "--allow-empty", "-m", "Earlier change")
        git("tag", "v1.0.0")
        git("commit", "--allow-empty", "-m", "New change")
        args = argparse.Namespace(notes=self.root / "notes.md", run_number=3)
        output = io.StringIO()
        with patch.object(release, "ROOT", self.root), \
                patch.object(release, "version_settings", return_value=("1.0.1", 7)), \
                contextlib.redirect_stdout(output):
            release.plan(args)
            self.assertEqual(output.getvalue(), "tag=v1.0.1\nbuild=10\n")
            self.assertIn("New change", args.notes.read_text())
            self.assertNotIn("Earlier change", args.notes.read_text())
            git("tag", "v1.0.1")
            with self.assertRaises(ValueError):
                release.plan(args)

    def test_archive_checks(self):
        version, _ = release.version_settings()
        for platform in ("macOS", "iOS"):
            with self.subTest(platform=platform):
                mac = platform == "macOS"
                app = self.root / "Products/Applications/Trackfold.app"
                folder = app / "Contents" if mac else app
                binary = folder / "MacOS/Trackfold" if mac else folder / "Trackfold"
                binary.parent.mkdir(parents=True, exist_ok=True)
                binary.write_bytes(b"binary")
                info = {
                    "CFBundleIdentifier": "com.panandafog.MediaPlayer",
                    "CFBundleShortVersionString": version,
                    "CFBundleVersion": "23",
                    "CFBundleExecutable": "Trackfold",
                    "DTPlatformName": "macosx" if mac else "iphoneos",
                    "NSAppleMusicUsageDescription": "Read music",
                }
                if not mac:
                    info["UIBackgroundModes"] = ["audio"]
                plist = folder / "Info.plist"
                plist.write_bytes(plistlib.dumps(info))
                release.verify(self.root, platform, 23)
                with self.assertRaisesRegex(ValueError, "CFBundleVersion"):
                    release.verify(self.root, platform, 24)
                for key in info:
                    plist.write_bytes(plistlib.dumps({k: v for k, v in info.items() if k != key}))
                    with self.assertRaises(ValueError, msg=key):
                        release.verify(self.root, platform, 23)
