"""Fast packaging regressions; all signing/build commands use local fixtures."""
import os
import plistlib
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
import zipfile

ROOT = Path(__file__).resolve().parents[1]


class PackagingTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="frazia-packaging-")
        self.root = Path(self.temp.name)
        for name in ["Scripts", "Resources", "build", "Vendor/whisper.cpp", "Vendor/llama.cpp/build-macos15/bin", "bin", "fake-bin"]:
            (self.root / name).mkdir(parents=True, exist_ok=True)
        for name in ["build.sh", "whisper-revision.txt", "llama-revision.txt", "Scripts/sign-app.sh", "Resources/Info.plist", "Resources/AppIcon.icns"]:
            shutil.copy2(ROOT / name, self.root / name)
        shutil.copytree(ROOT / "Sources/Frazia/Resources/SpeechDetection", self.root / "Sources/Frazia/Resources/SpeechDetection")
        for catalog in (ROOT / "Sources/Frazia/Resources").glob("*.xcstrings"):
            shutil.copy2(catalog, self.root / "Sources/Frazia/Resources" / catalog.name)
        (self.root / "fake-bin/Frazia").write_text("new fixture")
        (self.root / "Vendor/llama.cpp/build-macos15/bin/llama-server").write_bytes(b"\xfe\xed\xfa\xcfllama")
        (self.root / "Vendor/llama.cpp/LICENSE").write_text("MIT llama fixture license\n")
        mlx_bundle = self.root / "fake-bin/mlx-swift_Cmlx.bundle/Contents/Resources"
        mlx_bundle.mkdir(parents=True, exist_ok=True)
        (mlx_bundle / "default.metallib").write_bytes(b"MTLBfixture")
        fw = self.root / "fake-bin/Sparkle.framework"
        (fw / "Versions/B/Updater.app/Contents/MacOS").mkdir(parents=True, exist_ok=True)
        (fw / "Versions/B/Updater.app/Contents/Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": "org.sparkle-project.Sparkle.Updater",
            "CFBundleExecutable": "Updater",
        }))
        (fw / "Versions/B/Updater.app/Contents/MacOS/Updater").write_bytes(b"\xfe\xed\xfa\xcfupdater")
        (fw / "Versions/B/XPCServices/Installer.xpc/Contents/MacOS").mkdir(parents=True, exist_ok=True)
        (fw / "Versions/B/XPCServices/Installer.xpc/Contents/MacOS/Installer").write_bytes(b"\xfe\xed\xfa\xcfinstaller")
        (fw / "Versions/B/Autoupdate").write_bytes(b"\xfe\xed\xfa\xcfautoupdate")
        (fw / "Versions/B/Sparkle").write_bytes(b"\xfe\xed\xfa\xcfsparkle")
        (fw / "Versions/B/Resources").mkdir(parents=True, exist_ok=True)
        (fw / "Versions/B/Resources/Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": "org.sparkle-project.Sparkle",
            "CFBundleExecutable": "Sparkle",
        }))
        (fw / "Versions/Current").symlink_to("B")
        for entry in ("Sparkle", "Autoupdate", "Updater.app", "XPCServices", "Resources"):
            (fw / entry).symlink_to(f"Versions/Current/{entry}")
        (self.root / "fake-bin/Sparkle-LICENSE.txt").write_text("MIT Sparkle fixture license\n")
        self.command("cmake", "exit 0")
        whisper_rev = (ROOT / "whisper-revision.txt").read_text().strip()
        llama_rev = (ROOT / "llama-revision.txt").read_text().strip()
        (self.root / "Vendor/whisper.cpp/LICENSE").write_text("MIT fixture license\n")
        self.command("git", f'''case "$*" in
  *llama.cpp*rev-parse*) printf "%s\\n" "${{VH_FIXTURE_LLAMA_REV:-{llama_rev}}}";;
  *rev-parse*) printf "%s\\n" "${{VH_FIXTURE_REV:-{whisper_rev}}}";;
esac''')
        self.command("xcodebuild", '''derived=""
prev=""
for arg in "$@"; do
  if [ "$prev" = "-derivedDataPath" ]; then derived="$arg"; break; fi
  prev="$arg"
done
out="$derived/Build/Products/Release"
mkdir -p "$out"
cp -R "$VH_FIXTURE_BIN"/. "$out"/
''')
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

    def previous_app(self, name="Frazia Dev.app"):
        old = self.root / "build" / name
        old.mkdir(parents=True, exist_ok=True)
        (old / "original").write_text("previous fixture")
        return old

    def fixture_bundle(self, name, bundle_id):
        app = self.root / name
        (app / "Contents").mkdir(parents=True, exist_ok=True)
        (app / "Contents/Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": bundle_id}))
        return app

    def test_missing_identity_uses_adhoc_and_verifies(self):
        app = self.fixture_bundle("Fixture Dev.app", "dev.voicehelper.VoiceHelper.dev")
        result = subprocess.run(["zsh", "Scripts/sign-app.sh", str(app)], cwd=self.root,
                                env=self.env, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = (self.root / "calls").read_text()
        self.assertIn("--sign -", calls)
        self.assertIn("--verify --strict", calls)

    def test_dev_signing_refuses_production_bundle_id(self):
        app = self.fixture_bundle("Frazia.app", "dev.voicehelper.VoiceHelper")
        result = subprocess.run(["zsh", "Scripts/sign-app.sh", str(app)], cwd=self.root,
                                env=self.env, capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("production bundle identifier", result.stderr)
        self.assertFalse((self.root / "calls").exists())

    def test_dev_build_refuses_overwriting_applications_frazia(self):
        self.env["VOICEHELPER_APP_OUTPUT"] = "/Applications/Frazia.app"
        result = self.run_build()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Refusing to overwrite Frazia.app in Applications", result.stderr)

    def test_failed_verification_preserves_existing_app(self):
        old = self.previous_app()
        self.env["VH_FAIL_VERIFY"] = "1"
        result = self.run_build()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual((old / "original").read_text(), "previous fixture")
        self.assertEqual(list((self.root / "build").glob(".stage.*")), [])

    def test_build_disables_llama_web_ui_and_discards_stale_assets(self):
        dist = self.root / "Vendor/llama.cpp/build-macos15/ui/apps/chat/dist"
        dist.mkdir(parents=True)
        (dist / "index.html").write_text("incomplete downloaded UI")
        self.command("cmake", '''if [ "$1" = "-S" ] && [ "$2" = "Vendor/llama.cpp" ]; then
  printf "%s\\n" "$@" > llama-cmake-args
fi''')

        result = self.run_build()

        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        flags = (self.root / "llama-cmake-args").read_text().splitlines()
        self.assertIn("-DLLAMA_BUILD_UI=OFF", flags)
        self.assertIn("-DLLAMA_USE_PREBUILT_UI=OFF", flags)
        self.assertFalse(dist.exists())

    def test_successful_replacement_isolates_dev_bundle_and_archives_backup(self):
        self.previous_app()
        result = self.run_build()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        app = self.root / "build/Frazia Dev.app"
        self.assertFalse((self.root / "build/Frazia.app").exists())
        info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
        self.assertEqual(info["CFBundleIdentifier"], "dev.voicehelper.VoiceHelper.dev")
        self.assertEqual(info["CFBundleDisplayName"], "Frazia Dev")
        self.assertEqual(info["CFBundleName"], "Frazia Dev")
        self.assertEqual(info["CFBundleExecutable"], "Frazia")
        self.assertEqual(info["CFBundleURLTypes"][0]["CFBundleURLSchemes"], ["frazia-dev"])
        self.assertIs(info["SUEnableAutomaticChecks"], False)
        self.assertEqual((app / "Contents/MacOS" / info["CFBundleExecutable"]).read_text(), "new fixture")
        sparkle = app / "Contents/Frameworks/Sparkle.framework"
        self.assertTrue((sparkle / "Versions/B/Sparkle").is_file())
        self.assertTrue((sparkle / "Sparkle").is_symlink())
        self.assertFalse((sparkle / "XPCServices").exists())
        self.assertFalse((sparkle / "XPCServices").is_symlink())
        self.assertFalse((sparkle / "Versions/B/XPCServices").exists())
        self.assertTrue((app / "Contents/Resources/AppIcon.icns").exists())
        self.assertEqual((app / "Contents/Resources/SpeechDetection/silero-v6.2.0.bin").read_bytes(),
                         (ROOT / "Sources/Frazia/Resources/SpeechDetection/silero-v6.2.0.bin").read_bytes())
        self.assertTrue((app / "Contents/Resources/SpeechDetection/LICENSE").exists())
        self.assertEqual((app / "Contents/Resources/ThirdPartyNotices/whisper.cpp-LICENSE.txt").read_text(), "MIT fixture license\n")
        self.assertEqual((app / "Contents/Resources/ThirdPartyNotices/llama.cpp-LICENSE.txt").read_text(), "MIT llama fixture license\n")
        self.assertEqual((app / "Contents/Resources/ThirdPartyNotices/Sparkle-LICENSE.txt").read_text(), "MIT Sparkle fixture license\n")
        self.assertTrue((app / "Contents/Helpers/frazia-llama-server").is_file())
        self.assertTrue((app / "Contents/Resources/mlx-swift_Cmlx.bundle/Contents/Resources/default.metallib").is_file())
        sign_lines = [line for line in (self.root / "calls").read_text().splitlines() if "--sign" in line]
        self.assertEqual(len(sign_lines), 6)
        self.assertTrue(all("--deep" not in line for line in sign_lines))
        self.assertIn("Updater.app", sign_lines[0])
        self.assertIn("Autoupdate", sign_lines[1])
        self.assertTrue(sign_lines[2].endswith("Sparkle.framework"))
        self.assertIn("frazia-llama-server", sign_lines[3])
        self.assertIn("mlx-swift_Cmlx.bundle", sign_lines[4])
        self.assertTrue(sign_lines[5].endswith("Frazia Dev.app"))
        self.assertTrue((app / "Contents/Resources/en.lproj/Localizable.strings").exists())
        self.assertTrue((app / "Contents/Resources/ru.lproj/Localizable.strings").exists())
        self.assertTrue((app / "Contents/Resources/ru.lproj/Localizable.stringsdict").exists())
        self.assertTrue((app / "Contents/Resources/ru.lproj/InfoPlist.strings").exists())
        self.assertEqual(list((self.root / "build/backups").glob("*.app")), [])
        backups = list((self.root / "build/backups").glob("*.app.zip"))
        self.assertEqual(len(backups), 1)
        with zipfile.ZipFile(backups[0]) as archive:
            self.assertEqual(archive.read("Frazia Dev.app/original").decode(), "previous fixture")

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

    def test_missing_sparkle_framework_preserves_existing_app(self):
        old = self.previous_app()
        shutil.rmtree(self.root / "fake-bin/Sparkle.framework")
        result = self.run_build()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Sparkle.framework", result.stderr)
        self.assertEqual((old / "original").read_text(), "previous fixture")


if __name__ == "__main__":
    unittest.main()
