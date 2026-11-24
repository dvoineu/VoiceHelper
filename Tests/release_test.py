"""Integration tests of actual release scripts, with Apple/build tools replaced by fixtures."""
import base64
import json
import hashlib
import os
from pathlib import Path
import plistlib
import shlex
import shutil
import subprocess
import unittest
import xml.etree.ElementTree as ET

import packaging_test

ROOT = packaging_test.ROOT
FIXTURE_SPARKLE_PUB = base64.b64encode(b"S" * 32).decode()
FIXTURE_SPARKLE_SIG = base64.b64encode(b"E" * 64).decode()


class ReleaseTests(unittest.TestCase):
    command = packaging_test.PackagingTests.command
    tearDown = packaging_test.PackagingTests.tearDown

    def setUp(self):
        packaging_test.PackagingTests.setUp(self)
        for name in ["Scripts/release.py", "Resources/Release.entitlements", "Resources/INSTALL.txt"]:
            shutil.copy2(ROOT / name, self.root / name)
        info_path = self.root / "Resources/Info.plist"
        info = plistlib.loads(info_path.read_bytes())
        info["SUPublicEDKey"] = FIXTURE_SPARKLE_PUB
        info_path.write_bytes(plistlib.dumps(info))
        fixture = ROOT / "Tests/release_fixture_tool.py"
        self.env.update(VOICEHELPER_SIGN_ID="Developer ID Application: Fixture (TESTTEAM)",
                        VOICEHELPER_SPARKLE_BIN=str(self.root / "bin"),
                        VH_RELEASE_CALLS=str(self.root / "release-calls"),
                        VH_REAL_XCRUN=shutil.which("xcrun"))
        for tool in ["security", "codesign", "xcrun", "lipo", "ditto", "hdiutil", "spctl", "generate_keys", "sign_update"]:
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
        zip_file = next(output.glob("*.zip"))
        self.assertEqual(manifest["sparkle"], {"ed_signature": FIXTURE_SPARKLE_SIG, "length": zip_file.stat().st_size})
        sign_calls = [x for x in self.calls() if x[0] == "codesign" and "--sign" in x]
        self.assertTrue(all("--deep" not in x for x in sign_calls))
        sparkle_idx = next(i for i, x in enumerate(sign_calls) if x[-1].endswith("Sparkle.framework"))
        app_idx = next(i for i, x in enumerate(sign_calls) if x[-1].endswith("Frazia.app"))
        self.assertLess(sparkle_idx, app_idx)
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

    def test_missing_or_mismatched_sparkle_key_stops_before_build(self):
        for scenario in ["sparkle-keychain-fail", "sparkle-key-mismatch"]:
            with self.subTest(scenario=scenario):
                self.env["VH_RELEASE_FAILURE"] = scenario
                result = self.release("prepare", "--version", "1.1", "--build-number", "3")
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(self.final_dirs(), [])
                self.assertFalse((self.root / "build/releases").exists() and list((self.root / "build/releases").glob(".work-*")))

    def test_appcast_generation_channels_https_and_rollback(self):
        sparkle_ns = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
        out = self.root / "site/appcast.xml"
        notes = self.root / "notes.md"
        notes.write_text("# Release 1.1 (10)\n\n- Improved updates\n")

        z10 = self.root / "Frazia-1.1-10-arm64.zip"
        z10.write_bytes(b"zip-10")
        z11 = self.root / "Frazia-1.2-11-arm64.zip"
        z11.write_bytes(b"zip-11-beta")
        z9 = self.root / "Frazia-1.1-9-arm64.zip"
        z9.write_bytes(b"zip-9-rollback")

        insecure = self.release(
            "appcast", "--zip", str(z10), "--version", "1.1", "--build-number", "10",
            "--arch", "arm64", "--download-prefix", "http://insecure.example.com", "--output", str(out)
        )
        self.assertNotEqual(insecure.returncode, 0)
        self.assertFalse(out.exists())

        res10 = self.release(
            "appcast", "--zip", str(z10), "--version", "1.1", "--build-number", "10",
            "--arch", "arm64", "--channel", "stable", "--notes", str(notes), "--output", str(out)
        )
        self.assertEqual(res10.returncode, 0, res10.stderr)

        res11 = self.release(
            "appcast", "--zip", str(z11), "--version", "1.2", "--build-number", "11",
            "--arch", "arm64", "--channel", "beta", "--output", str(out)
        )
        self.assertEqual(res11.returncode, 0, res11.stderr)

        tree = ET.parse(out)
        items = tree.getroot().findall("channel/item")
        self.assertEqual(len(items), 2)
        self.assertEqual(items[0].findtext(sparkle_ns + "version"), "11")
        self.assertEqual(items[0].findtext(sparkle_ns + "channel"), "beta")
        self.assertEqual(items[1].findtext(sparkle_ns + "version"), "10")
        self.assertIsNone(items[1].find(sparkle_ns + "channel"))
        self.assertIn("<ul><li>Improved updates</li></ul>", items[1].findtext("description"))

        # Rolling back the stable channel replaces build 10 with build 9 while preserving beta.
        res9 = self.release(
            "appcast", "--zip", str(z9), "--version", "1.1", "--build-number", "9",
            "--arch", "arm64", "--channel", "stable", "--output", str(out)
        )
        self.assertEqual(res9.returncode, 0, res9.stderr)
        items = ET.parse(out).getroot().findall("channel/item")
        stable = [item for item in items if item.find(sparkle_ns + "channel") is None]
        beta = [item for item in items if item.findtext(sparkle_ns + "channel") == "beta"]
        self.assertEqual([i.findtext(sparkle_ns + "version") for i in stable], ["9"])
        self.assertEqual([i.findtext(sparkle_ns + "version") for i in beta], ["11"])

    def test_appcast_localizes_bilingual_notes_and_strips_technical_sections(self):
        xml_lang = "{http://www.w3.org/XML/1998/namespace}lang"
        out = self.root / "site/appcast.xml"
        notes = self.root / "bilingual.md"
        notes.write_text(
            "# Frazia 1.2 (12) · macOS · Apple Silicon\n\n"
            "[English](#english) · [Русский](#русский)\n\n"
            "## English\n\n"
            "- **Faster dictation:** Cleaner offline text.\n\n"
            "## Русский\n\n"
            "- **Быстрее диктовка:** Чистый офлайн-текст.\n\n"
            "## Installation & Requirements / Установка и требования\n\n"
            "- Run `brew upgrade --cask frazia`.\n\n"
            "## Verification and limitations / Проверки и ограничения\n\n"
            "379 Swift tests passed, sign_update --verify ok.\n\n"
            "## SHA-256\n\n"
            "```text\n"
            "deadbeef  Frazia-1.2-12-arm64.dmg\n"
            "```\n",
            encoding="utf-8",
        )
        z12 = self.root / "Frazia-1.2-12-arm64.zip"
        z12.write_bytes(b"zip-12")
        z13 = self.root / "Frazia-1.2-13-arm64.zip"
        z13.write_bytes(b"zip-13-beta")

        res12 = self.release(
            "appcast", "--zip", str(z12), "--version", "1.2", "--build-number", "12",
            "--arch", "arm64", "--channel", "stable", "--notes", str(notes), "--output", str(out)
        )
        self.assertEqual(res12.returncode, 0, res12.stderr)

        # Adding a beta item must preserve both localized descriptions on the existing stable item.
        res13 = self.release(
            "appcast", "--zip", str(z13), "--version", "1.2", "--build-number", "13",
            "--arch", "arm64", "--channel", "beta", "--output", str(out)
        )
        self.assertEqual(res13.returncode, 0, res13.stderr)

        sparkle_ns = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
        items = ET.parse(out).getroot().findall("channel/item")
        stable = next(item for item in items if item.find(sparkle_ns + "channel") is None)
        descs = {el.attrib.get(xml_lang): (el.text or "") for el in stable.findall("description")}
        self.assertEqual(set(descs.keys()), {"en", "ru"})
        self.assertIn("Faster dictation", descs["en"])
        self.assertNotIn("Быстрее диктовка", descs["en"])
        self.assertIn("Быстрее диктовка", descs["ru"])
        self.assertNotIn("Faster dictation", descs["ru"])
        combined = descs["en"] + descs["ru"]
        for forbidden in ("Verification", "Проверки", "SHA-256", "deadbeef", "379 Swift", "sign_update", "brew upgrade"):
            self.assertNotIn(forbidden, combined)


if __name__ == "__main__":
    unittest.main()
