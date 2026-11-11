"""Integration tests of actual release scripts, with Apple/build tools replaced by fixtures."""
import json
import hashlib
import os
from pathlib import Path
import plistlib
import shlex
import shutil
import subprocess
import unittest

import packaging_test

ROOT = packaging_test.ROOT


class ReleaseTests(unittest.TestCase):
    command = packaging_test.PackagingTests.command
    tearDown = packaging_test.PackagingTests.tearDown

    def setUp(self):
        packaging_test.PackagingTests.setUp(self)
        for name in ["Scripts/release.py", "Resources/Release.entitlements", "Resources/INSTALL.txt"]:
            shutil.copy2(ROOT / name, self.root / name)
        fixture = ROOT / "Tests/release_fixture_tool.py"
        self.env.update(VOICEHELPER_SIGN_ID="Developer ID Application: Fixture (TESTTEAM)",
                        VH_RELEASE_CALLS=str(self.root / "release-calls"),
                        VH_REAL_XCRUN=shutil.which("xcrun"))
        for tool in ["security", "codesign", "xcrun", "lipo", "ditto", "hdiutil", "spctl"]:
            self.command(tool, f'exec {shlex.quote(os.sys.executable)} {shlex.quote(str(fixture))} {tool} "$@"')

    def release(self, *args):
        command = list(args) or ["release", "--version", "1.1", "--build-number", "3", "--notary-profile", "Fixture"]
        return subprocess.run([os.sys.executable, "Scripts/release.py"] + command, cwd=self.root,
                              env=self.env, capture_output=True, text=True, timeout=90)

    def calls(self):
        path = self.root / "release-calls"
        return [json.loads(line) for line in path.read_text().splitlines()] if path.exists() else []

    def final_dirs(self):
        root = self.root / "build/releases"
        return list(root.glob("Frazia-*")) if root.exists() else []

    def test_release_preconditions_never_emit_artifacts(self):
        for scenario in ["missing-identity", "wrong-identity", "profile", "extra-entitlements"]:
            with self.subTest(scenario=scenario):
                self.env["VH_RELEASE_FAILURE"] = scenario
                result = self.release()
                self.assertNotEqual(result.returncode, 0, result.stdout)
                self.assertEqual(self.final_dirs(), [])
                self.assertFalse(any(x[:3] == ["xcrun", "notarytool", "submit"] for x in self.calls()))

    def test_missing_profile_stops_before_build(self):
        self.env.pop("VOICEHELPER_NOTARY_PROFILE", None)
        result = self.release("check")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("NOTARY_PROFILE", result.stderr)
        self.assertEqual(self.final_dirs(), [])

    def test_prepare_without_notary_access_then_resume(self):
        self.env.pop("VOICEHELPER_NOTARY_PROFILE", None)
        result = self.release("prepare", "--version", "1.1", "--build-number", "3")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        work = next((self.root / "build/releases").glob(".work-*"))
        self.assertTrue((work / "Frazia.app").exists())
        self.assertEqual(self.final_dirs(), [])
        self.assertFalse(any(x[:2] == ["xcrun", "notarytool"] for x in self.calls()))
        result = self.release("resume", str(work), "--notary-profile", "Fixture")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_expired_or_unusable_identity_stops_signing(self):
        # security's valid-only list excludes expired certificates; a keychain/sign failure
        # can still occur after that check and must also stop before submission.
        self.env["VH_RELEASE_FAILURE"] = "sign"
        result = self.release()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.final_dirs(), [])
        self.assertFalse(any(x[:3] == ["xcrun", "notarytool", "submit"] for x in self.calls()))

    def test_rejected_notarization_never_emits_release(self):
        self.env["VH_RELEASE_FAILURE"] = "notarization"
        result = self.release()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.final_dirs(), [])
        self.assertTrue(list((self.root / "build/releases").glob(".work-*/app-notary-log.json")))

    def test_rejected_dmg_after_accepted_app_never_emits_release(self):
        self.env["VH_RELEASE_FAILURE"] = "dmg-notarization"
        result = self.release()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.final_dirs(), [])
        self.assertTrue(list((self.root / "build/releases").glob(".work-*/dmg-notary-log.json")))

    def test_staple_or_gatekeeper_failure_never_emits_release(self):
        for scenario in ["staple", "gatekeeper"]:
            self.env["VH_RELEASE_FAILURE"] = scenario
            result = self.release()
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(self.final_dirs(), [])

    def test_pending_resumes_without_duplicate_app_submission(self):
        self.env["VH_RELEASE_FAILURE"] = "pending"
        result = self.release()
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        work = next((self.root / "build/releases").glob(".work-*"))
        self.assertEqual(self.final_dirs(), [])
        self.env.pop("VH_RELEASE_FAILURE")
        result = self.release("resume", str(work), "--notary-profile", "Fixture")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        submits = [x for x in self.calls() if x[:3] == ["xcrun", "notarytool", "submit"]]
        self.assertEqual(len(submits), 2)  # one app ZIP and one final DMG
        output = self.final_dirs()[0]
        manifest = json.loads((output / "release.json").read_text())
        self.assertTrue(manifest["ready"])
        self.assertEqual(manifest["build"], "3")
        self.assertEqual(len(list(output.glob("*.dmg"))), 1)
        self.assertEqual(len(list(output.glob("*.zip"))), 1)
        self.assertEqual(len((output / "SHA256SUMS").read_text().splitlines()), 2)
        for line in (output / "SHA256SUMS").read_text().splitlines():
            expected, name = line.split("  ")
            self.assertEqual(hashlib.sha256((output / name).read_bytes()).hexdigest(), expected)
        self.assertFalse((self.root / "build/Frazia.app").exists())
        self.assertFalse(list(work.rglob("*.app")))
        self.assertTrue((work / "state.json").is_file())
        rerun = self.release("resume", str(work), "--notary-profile", "Fixture")
        self.assertNotEqual(rerun.returncode, 0)
        self.assertIn("already completed", rerun.stderr)

    def test_modified_submission_cannot_reuse_receipt(self):
        self.env["VH_RELEASE_FAILURE"] = "pending"
        self.assertEqual(self.release().returncode, 2)
        work = next((self.root / "build/releases").glob(".work-*"))
        (work / "app-for-notarization.zip").write_bytes(b"changed")
        self.env.pop("VH_RELEASE_FAILURE")
        result = self.release("resume", str(work), "--notary-profile", "Fixture")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.final_dirs(), [])

    def test_lost_upload_response_does_not_blindly_resubmit(self):
        self.env["VH_RELEASE_FAILURE"] = "upload-response"
        self.assertNotEqual(self.release().returncode, 0)
        work = next((self.root / "build/releases").glob(".work-*"))
        self.env.pop("VH_RELEASE_FAILURE")
        result = self.release("resume", str(work), "--notary-profile", "Fixture")
        self.assertNotEqual(result.returncode, 0)
        submits = [x for x in self.calls() if x[:3] == ["xcrun", "notarytool", "submit"]]
        self.assertEqual(len(submits), 1)
        self.assertEqual(self.final_dirs(), [])

    def test_local_release_builds_developer_id_app_with_production_bundle_id(self):
        self.env.pop("VOICEHELPER_SIGN_ID", None)
        self.env["VOICEHELPER_SIGNING_MODE"] = "local-release"
        result = subprocess.run(["zsh", "build.sh"], cwd=self.root, env=self.env, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        app = self.root / "build/Frazia.app"
        info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
        self.assertEqual(info["CFBundleIdentifier"], "dev.voicehelper.VoiceHelper")
        self.assertEqual(info["CFBundleDisplayName"], "Frazia")
        sign_calls = [x for x in self.calls() if x[0] == "codesign" and "--sign" in x]
        self.assertTrue(any("--timestamp=none" in x and "A" * 40 in x for x in sign_calls))

    def test_local_release_refuses_missing_wrong_ambiguous_or_adhoc_identity(self):
        for scenario, sign_id in [("missing-identity", ""), ("wrong-identity", ""),
                                  ("multiple-identities", ""), ("", "-")]:
            with self.subTest(scenario=scenario or "adhoc"):
                if scenario:
                    self.env["VH_RELEASE_FAILURE"] = scenario
                else:
                    self.env.pop("VH_RELEASE_FAILURE", None)
                self.env["VOICEHELPER_SIGN_ID"] = sign_id
                result = self.release("check-local-signing")
                self.assertNotEqual(result.returncode, 0)

    def test_release_still_requires_secure_timestamp(self):
        self.env["VH_RELEASE_FAILURE"] = "no-timestamp"
        result = self.release("prepare", "--version", "1.1", "--build-number", "3")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.final_dirs(), [])


if __name__ == "__main__":
    unittest.main()
