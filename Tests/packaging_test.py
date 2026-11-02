"""Fast packaging regressions; all signing/build commands use local fixtures."""
import os
import plistlib
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class PackagingTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="frazia-packaging-")
        self.root = Path(self.temp.name)
        for name in ["Scripts", "Resources", "build", "Vendor/whisper.cpp", "bin", "fake-bin"]:
            (self.root / name).mkdir(parents=True, exist_ok=True)
        for name in ["build.sh", "whisper-revision.txt", "Scripts/sign-app.sh", "Resources/Info.plist", "Resources/AppIcon.icns"]:
            shutil.copy2(ROOT / name, self.root / name)
        shutil.copytree(ROOT / "Sources/Frazia/Resources/SpeechDetection", self.root / "Sources/Frazia/Resources/SpeechDetection")
        for catalog in (ROOT / "Sources/Frazia/Resources").glob("*.xcstrings"):
            shutil.copy2(catalog, self.root / "Sources/Frazia/Resources" / catalog.name)
        (self.root / "fake-bin/Frazia").write_text("new fixture")
        self.command("cmake", "exit 0")
        revision = (ROOT / "whisper-revision.txt").read_text().strip()
        (self.root / "Vendor/whisper.cpp/LICENSE").write_text("MIT fixture license\n")
        self.command("git", f'case "$*" in *rev-parse*) printf "%s\\n" "${{VH_FIXTURE_REV:-{revision}}}";; esac')
        self.command("swift", 'case "$*" in *--show-bin-path*) printf "%s\\n" "$VH_FIXTURE_BIN";; esac')
        self.command("security", 'printf "0 valid identities found\\n"')
        self.command("codesign", 'printf "%s\\n" "$*" >> "$VH_SIGN_LOG"; case "$*" in *--verify*) test "${VH_FAIL_VERIFY:-0}" = 0;; esac')
        self.env = dict(os.environ, PATH=str(self.root / "bin") + ":" + os.environ["PATH"],
                        VOICEHELPER_SIGN_ID="", VOICEHELPER_BUILD_JOBS="1",
                        VH_FIXTURE_BIN=str(self.root / "fake-bin"), VH_SIGN_LOG=str(self.root / "calls"))

    def tearDown(self):
        self.temp.cleanup()

    def command(self, name, body):
        path = self.root / "bin" / name
        path.write_text("#!/bin/sh\n" + body + "\n")
        path.chmod(0o755)

    def run_build(self):
        return subprocess.run(["zsh", "build.sh"], cwd=self.root, env=self.env, capture_output=True, text=True)

    def previous_app(self):
        old = self.root / "build/Frazia.app"
        old.mkdir()
        (old / "original").write_text("previous fixture")
        return old

    def test_missing_identity_uses_adhoc_and_verifies(self):
        result = subprocess.run(["zsh", "Scripts/sign-app.sh", "Fixture.app"], cwd=self.root,
                                env=self.env, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = (self.root / "calls").read_text()
        self.assertIn("--sign -", calls)
        self.assertIn("--verify --strict", calls)

    def test_failed_verification_preserves_existing_app(self):
        old = self.previous_app()
        self.env["VH_FAIL_VERIFY"] = "1"
        result = self.run_build()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual((old / "original").read_text(), "previous fixture")
        self.assertEqual(list((self.root / "build").glob(".stage.*")), [])

    def test_successful_replacement_keeps_previous_app(self):
        self.previous_app()
        result = self.run_build()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        app = self.root / "build/Frazia.app"
        info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
        self.assertEqual(info["CFBundleIdentifier"], "dev.voicehelper.VoiceHelper")
        self.assertEqual(info["CFBundleDisplayName"], "Frazia")
        self.assertEqual(info["CFBundleExecutable"], "Frazia")
        self.assertEqual((app / "Contents/MacOS" / info["CFBundleExecutable"]).read_text(), "new fixture")
        self.assertTrue((app / "Contents/Resources/AppIcon.icns").exists())
        self.assertEqual((app / "Contents/Resources/SpeechDetection/silero-v6.2.0.bin").read_bytes(),
                         (ROOT / "Sources/Frazia/Resources/SpeechDetection/silero-v6.2.0.bin").read_bytes())
        self.assertTrue((app / "Contents/Resources/SpeechDetection/LICENSE").exists())
        self.assertEqual((app / "Contents/Resources/ThirdPartyNotices/whisper.cpp-LICENSE.txt").read_text(), "MIT fixture license\n")
        self.assertTrue((app / "Contents/Resources/en.lproj/Localizable.strings").exists())
        self.assertTrue((app / "Contents/Resources/ru.lproj/Localizable.strings").exists())
        self.assertTrue((app / "Contents/Resources/ru.lproj/Localizable.stringsdict").exists())
        self.assertTrue((app / "Contents/Resources/ru.lproj/InfoPlist.strings").exists())
        backups = list((self.root / "build/backups").glob("*.app"))
        self.assertEqual(len(backups), 1)
        self.assertEqual((backups[0] / "original").read_text(), "previous fixture")

    def test_corrupt_speech_detector_preserves_existing_app(self):
        old = self.previous_app()
        model = self.root / "Sources/Frazia/Resources/SpeechDetection/silero-v6.2.0.bin"
        model.write_bytes(b"corrupt model")
        result = self.run_build()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual((old / "original").read_text(), "previous fixture")

    def test_wrong_whisper_revision_preserves_existing_app(self):
        old = self.previous_app()
        self.env["VH_FIXTURE_REV"] = "wrong-revision"
        result = self.run_build()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("revision mismatch", result.stderr)
        self.assertEqual((old / "original").read_text(), "previous fixture")


if __name__ == "__main__":
    unittest.main()
