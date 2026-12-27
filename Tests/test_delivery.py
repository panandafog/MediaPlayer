import base64
from datetime import datetime, timedelta
import hashlib
import io
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock, patch

from Scripts.delivery import cli, sign, store


class SigningTests(unittest.TestCase):
    def setUp(self):
        self.profile = {
            "UUID": "fcf63951-3128-40e6-a358-84880385fb2e",
            "ExpirationDate": datetime.now() + timedelta(days=5),
            "Entitlements": {"application-identifier": sign.APP_ID},
            "TeamIdentifier": [sign.TEAM], "Platform": ["iOS"],
            "DeveloperCertificates": [b"test certificate"],
        }

    def test_profile_restrictions(self):
        sign.check_profile(self.profile, "ios")
        for override in ({"ExpirationDate": datetime(2001, 1, 1)}, {"Platform": ["OSX"]},
                         {"TeamIdentifier": ["OTHER"]}, {"ProvisionedDevices": ["phone"]},
                         {"ProvisionsAllDevices": True}, {"UUID": "../foo"},
                         {"Entitlements": {"application-identifier": sign.TEAM + ".*"}},
                         {"Entitlements": {**self.profile["Entitlements"], "get-task-allow": True}}):
            with self.subTest(override=override), self.assertRaises(ValueError):
                sign.check_profile({**self.profile, **override}, "ios")

    def test_certificate_must_match_profile_and_installer(self):
        sha = hashlib.sha1(b"test certificate").hexdigest()
        app = (sha, f"Apple Distribution: Test ({sign.TEAM})")
        installer = ("x", f"3rd Party Mac Developer Installer: Test ({sign.TEAM})")
        self.assertEqual(sign.select_identity(self.profile, "macos", [app, installer]), (sha, installer[1]))
        for identities in ([app], [installer], [("mismatch", app[1]), installer], [app, app, installer]):
            with self.assertRaises(ValueError):
                sign.select_identity(self.profile, "macos", identities)

    def test_disposable_keychain_is_removed_on_failure(self):
        with tempfile.TemporaryDirectory() as work, patch.object(sign, "PROFILES", Path(work)), \
                patch.object(sign, "read_profile", return_value=self.profile), \
                patch.object(sign, "run", return_value=b'"original.keychain-db"') as run, \
                patch.dict(os.environ, {k: "a2V5" for k in cli.SIGNING_KEYS["ios"]}):
            with self.assertRaisesRegex(RuntimeError, "archive failed"):
                with sign.credentials("ios", True) as (_, chain):
                    self.assertTrue(list(Path(work).iterdir()))
                    raise RuntimeError("archive failed")
            self.assertFalse(list(Path(work).iterdir()))
            run.assert_any_call("security", "list-keychains", "-d", "user", "-s", "original.keychain-db")
            run.assert_any_call("security", "delete-keychain", chain)
            self.assertFalse(chain.parent.exists())


class AppleTests(unittest.TestCase):
    def setUp(self):
        self.store = store.Store.__new__(store.Store)
        self.store.app = "123"

    def test_inventory_includes_pending_receipts_and_other_platform(self):
        self.store.list = Mock(side_effect=[
            [{"attributes": {"version": "10"}}], [],
            [{"attributes": {"version": "14.1"}}], [{"attributes": {"cfBundleVersion": "19"}}],
        ])
        self.assertEqual(self.store.highest(["ios", "macos"]), 19)

    def test_pagination_refuses_external_hosts_and_cycles(self):
        with self.assertRaises(ValueError):
            self.store.get("https://example.org/v1/builds")
        self.store.get = Mock(return_value={"data": [], "links": {"next": store.API + "/v1/next"}})
        with self.assertRaisesRegex(RuntimeError, "Repeated"):
            self.store.list("/v1/builds", {})

    def test_processing_is_checked_for_the_requested_build(self):
        self.store.get = Mock(return_value={"data": {"attributes": {"version": "1.0.0", "platform": "IOS"}}})
        for status, platform, expected in [("VALID", "ios", None), ("INVALID", "ios", RuntimeError),
                                           ("PROCESSING", "ios", TimeoutError), ("VALID", "macos", ValueError)]:
            self.store.list = Mock(return_value=[{"id": "42", "attributes": {"version": "17", "processingState": status}}])
            if expected:
                with self.assertRaises(expected):
                    self.store.wait_valid(platform, "1.0.0", 17, attempts=1)
            else:
                self.store.wait_valid(platform, "1.0.0", 17, attempts=1)


class DeliveryTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        env = {"MODE": "upload", "TARGET": "both", "CONFIRM_VERSION": cli.version_settings()[0],
               "GITHUB_REPOSITORY": "panandafog/MediaPlayer", "GITHUB_REF": "refs/heads/master",
               "GITHUB_EVENT_NAME": "workflow_dispatch", "BUILD_NUMBER": "11", "RUNNER_TEMP": temp.name}
        patcher = patch.dict(os.environ, env, clear=True)
        patcher.start()
        self.addCleanup(patcher.stop)
        for file in ("ios/export/Trackfold.ipa", "macos/Trackfold.pkg"):
            path = self.root / "packages" / file
            path.parent.mkdir(parents=True)
            path.write_bytes(b"fixture")

    @patch.object(cli, "Store")
    @patch.object(cli, "transport")
    def test_guardrails(self, transport, api):
        for key, value in [("MODE", "package"), ("MODE", "status"), ("CONFIRM_VERSION", "wrong"),
                           ("GITHUB_EVENT_NAME", "push"), ("GITHUB_REF", "refs/heads/dev"),
                           ("GITHUB_REPOSITORY", "other/MediaPlayer")]:
            with patch.dict(os.environ, {key: value}), self.assertRaises(ValueError):
                cli.upload()
        api.assert_not_called()
        api.return_value.highest.return_value = 11
        with self.assertRaises(ValueError):
            cli.upload()
        transport.assert_not_called()

    @patch.object(cli, "Store")
    @patch.object(cli, "transport")
    def test_both_platforms_use_the_same_number(self, transport, api):
        api.return_value.highest.return_value = 10
        with patch("sys.stdout", new=io.StringIO()):
            cli.upload()
        self.assertEqual([call.args[1].suffix for call in transport.call_args_list], [".ipa", ".pkg"])
        for target in ("ios", "macos"):
            api.return_value.wait_valid.assert_any_call(target, cli.version_settings()[0], 11)

    def test_status_reports_missing_secrets_without_writes(self):
        with patch.dict(os.environ, MODE="status"), patch("sys.stdout", new=io.StringIO()) as output, \
                patch.object(cli, "Store") as api:
            cli.plan()
            self.assertIn("ASC_KEY_ID", output.getvalue())
            api.assert_not_called()
        with patch("sys.stdout", new=io.StringIO()), self.assertRaises(ValueError):
            cli.plan()

    @patch.object(cli, "identities_for")
    @patch.object(cli, "credentials")
    @patch.object(cli, "Store")
    def test_plan_uses_one_number_above_receipts(self, api, creds, identities):
        env = {key: "a2V5" for key in cli.API_KEYS + cli.SIGNING_KEYS["ios"] + cli.SIGNING_KEYS["macos"]}
        output = self.root / "output"
        api.return_value.highest.return_value = 41
        creds.return_value.__enter__.return_value = (Mock(), Mock())
        with patch.dict(os.environ, env, GITHUB_RUN_NUMBER="2", GITHUB_OUTPUT=str(output)), \
                patch.object(cli, "version_settings", return_value=(os.environ["CONFIRM_VERSION"], 7)), \
                patch("sys.stdout", new=io.StringIO()):
            cli.plan()
        self.assertEqual(output.read_text(), "build=42\n")
        self.assertEqual(identities.call_count, 2)
        api.return_value.highest.assert_called_once_with(["ios", "macos"])

    @patch.object(cli, "identities_for")
    @patch.object(cli, "credentials")
    @patch.object(cli, "Store")
    def test_signing_only_is_scoped_to_one_platform_and_offline(self, api, creds, identities):
        env = {key: "a2V5" for key in cli.SIGNING_KEYS["ios"]}
        output = self.root / "output"
        creds.return_value.__enter__.return_value = (Mock(), Mock())
        with patch.dict(os.environ, env, MODE="package", TARGET="ios", GITHUB_RUN_NUMBER="3",
                        GITHUB_OUTPUT=str(output)), patch("sys.stdout", new=io.StringIO()):
            cli.plan()
        self.assertEqual(output.read_text(), f"build={cli.version_settings()[1] + 3}\n")
        creds.assert_called_once_with("ios", ci=True)
        identities.assert_called_once()
        api.assert_not_called()

    def test_transport_cleanup_and_no_credentials_in_command(self):
        def fake_run(args, cwd, env, **kwargs):
            self.assertNotIn("ASC_PRIVATE_KEY_P8_BASE64", env)
            self.assertNotIn("example-private-material", str(args))
            self.key = Path(cwd) / "private_keys/AuthKey_ABC.p8"
            self.assertEqual(self.key.read_bytes(), b"example-private-material")
            return Mock(returncode=1, stderr=b"ITMS-1234", stdout=b"")

        with patch.dict(os.environ, ASC_KEY_ID="ABC", ASC_ISSUER_ID="test",
                        ASC_PRIVATE_KEY_P8_BASE64=base64.b64encode(b"example-private-material").decode()), \
                patch.object(cli.subprocess, "run", side_effect=fake_run), self.assertRaisesRegex(RuntimeError, "ITMS-1234"):
            cli.transport("ios", self.root / "packages/ios/export/Trackfold.ipa")
        self.assertFalse(self.key.exists())
