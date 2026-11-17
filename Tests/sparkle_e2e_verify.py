#!/usr/bin/env python3
"""Real Sparkle 2 end-to-end upgrade, rollback, compatibility, and fault-injection check.

Runs completely inside a disposable temporary directory using isolated local-release
Developer ID builds and a loopback HTTP server. Never touches /Applications/Frazia.app,
the live Frazia process, or the production Keychain Sparkle signing key.
"""
import argparse
import base64
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import uuid

ROOT = Path(__file__).resolve().parent.parent
SPARKLE_BIN = next(
    p.parent
    for p in sorted((ROOT / ".build/artifacts").rglob("Sparkle/bin/generate_keys"))
    if "extract" not in p.parts and p.is_file()
)
GENERATE_KEYS = SPARKLE_BIN / "generate_keys"
SIGN_UPDATE = SPARKLE_BIN / "sign_update"
RELEASE_SCRIPT = ROOT / "Scripts/release.py"


def run(args, *, env=None, check=True, timeout=180):
    res = subprocess.run(
        [str(a) for a in args],
        cwd=ROOT,
        env=env,
        capture_output=True,
        text=True,
        timeout=timeout,
    )
    if check and res.returncode != 0:
        raise RuntimeError(
            f"Command failed ({res.returncode}): {' '.join(str(a) for a in args)}\n"
            f"STDOUT:\n{res.stdout}\nSTDERR:\n{res.stderr}"
        )
    return res


def bundle_version(app_path: Path):
    info = plistlib.loads((app_path / "Contents/Info.plist").read_bytes())
    return info.get("CFBundleShortVersionString"), info.get("CFBundleVersion")


def designated_requirement(app_path: Path) -> str:
    res = run(["codesign", "-dr", "-", app_path])
    for line in (res.stdout + res.stderr).splitlines():
        if line.startswith("designated => "):
            return line.strip()
    raise AssertionError(f"No designated requirement line in codesign output for {app_path}")


def verify_codesign_strict(app_path: Path):
    run(["codesign", "--verify", "--deep", "--strict", "--verbose=2", app_path])


def make_zip(app_path: Path, zip_path: Path):
    if zip_path.exists():
        zip_path.unlink()
    run(["ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", app_path, zip_path])


def sign_zip_with_key_file(zip_path: Path, key_file: Path):
    res = run([SIGN_UPDATE, "--ed-key-file", key_file, zip_path], timeout=15)
    sig = re.search(r'sparkle:edSignature="([^"]+)"', res.stdout).group(1)
    length = int(re.search(r'length="(\d+)"', res.stdout).group(1))
    return sig, length


def stamp_and_resign_bundle(src_app: Path, dest_app: Path, version: str, build: str, *, adhoc: bool = False):
    if dest_app.exists():
        shutil.rmtree(dest_app)
    run(["ditto", src_app, dest_app])
    plist_path = dest_app / "Contents/Info.plist"
    run(["plutil", "-replace", "CFBundleShortVersionString", "-string", version, plist_path])
    run(["plutil", "-replace", "CFBundleVersion", "-string", build, plist_path])
    if adhoc:
        sparkle = dest_app / "Contents/Frameworks/Sparkle.framework"
        for target in [sparkle / "Versions/B/Updater.app", sparkle / "Versions/B/Autoupdate", sparkle, dest_app]:
            run(["codesign", "--force", "--sign", "-", target])
    else:
        run([sys.executable, RELEASE_SCRIPT, "sign-local", dest_app])


def snapshot_application_support():
    base = Path.home() / "Library/Application Support/VoiceHelper"
    if not base.exists():
        return {}
    snap = {}
    for p in sorted(base.rglob("*")):
        if p.is_file():
            st = p.stat()
            snap[str(p.relative_to(base))] = (st.st_size, int(st.st_mtime_ns))
    return snap


def read_default(key: str):
    res = run(["defaults", "read", "dev.voicehelper.VoiceHelper", key], check=False)
    return res.stdout.strip() if res.returncode == 0 else None


class FeedServer:
    def __init__(self):
        self.appcast_xml = b""
        self.files = {}
        self.truncated_paths = set()
        parent = self

        class Handler(BaseHTTPRequestHandler):
            def do_GET(self):
                if self.path == "/appcast.xml":
                    payload = parent.appcast_xml
                    self.send_response(200)
                    self.send_header("Content-Type", "application/xml; charset=utf-8")
                    self.send_header("Content-Length", str(len(payload)))
                    self.end_headers()
                    self.wfile.write(payload)
                    return
                if self.path in parent.files:
                    payload = parent.files[self.path]
                    self.send_response(200)
                    self.send_header("Content-Type", "application/octet-stream")
                    self.send_header("Content-Length", str(len(payload)))
                    self.end_headers()
                    if self.path in parent.truncated_paths:
                        half = max(1, len(payload) // 2)
                        try:
                            self.wfile.write(payload[:half])
                            self.wfile.flush()
                        except OSError:
                            pass
                        self.connection.close()
                        return
                    try:
                        self.wfile.write(payload)
                    except OSError:
                        pass
                    return
                self.send_response(404)
                self.end_headers()

            def log_message(self, format, *args):
                pass

        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.port = self.server.server_address[1]
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    @property
    def feed_url(self):
        return f"http://127.0.0.1:{self.port}/appcast.xml"

    def asset_url(self, name: str):
        return f"http://127.0.0.1:{self.port}/{name}"

    def close(self):
        self.server.shutdown()
        self.server.server_close()


def build_appcast_xml(items):
    entries = []
    for it in items:
        chan_xml = f"\n      <sparkle:channel>{it['channel']}</sparkle:channel>" if it.get("channel") else ""
        hw = it.get("hardware", "arm64")
        min_os = it.get("min_macos", "13.0")
        entries.append(
            f"""    <item>
      <title>Frazia {it['short']} ({it['build']})</title>
      <pubDate>Tue, 17 Nov 2026 00:00:00 GMT</pubDate>
      <sparkle:version>{it['build']}</sparkle:version>
      <sparkle:shortVersionString>{it['short']}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>{min_os}</sparkle:minimumSystemVersion>
      <sparkle:hardwareRequirements>{hw}</sparkle:hardwareRequirements>{chan_xml}
      <enclosure url="{it['url']}" length="{it['length']}" type="application/octet-stream" sparkle:edSignature="{it['sig']}" />
    </item>"""
        )
    body = "\n".join(entries)
    return (
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">\n'
        "  <channel>\n"
        "    <title>Frazia E2E</title>\n"
        f"{body}\n"
        "  </channel>\n"
        "</rss>\n"
    ).encode("utf-8")


def run_e2e_case(app_path: Path, feed_url: str, report_path: Path, extra_args=None, timeout=30):
    if report_path.exists():
        report_path.unlink()
    cmd = [
        str(app_path / "Contents/MacOS/Frazia"),
        "-SUEnableAutomaticChecks", "NO",
        "--sparkle-verify-feed", feed_url,
        "--sparkle-e2e-report", str(report_path),
    ]
    if extra_args:
        cmd.extend(extra_args)
    res = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
    if res.returncode != 0:
        raise RuntimeError(
            f"App exited {res.returncode}: {' '.join(cmd)}\nSTDOUT:\n{res.stdout}\nSTDERR:\n{res.stderr}"
        )
    if not report_path.is_file():
        raise RuntimeError(f"Missing E2E report at {report_path}")
    return json.loads(report_path.read_text())


def wait_for_bundle_version(app_path: Path, expected_build: str, timeout=15):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        try:
            _, b = bundle_version(app_path)
            if b == expected_build:
                verify_codesign_strict(app_path)
                return
        except Exception:
            pass
        time.sleep(0.15)
    raise AssertionError(f"{app_path} did not reach build {expected_build} within {timeout}s (got {bundle_version(app_path)})")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--json-out", type=Path)
    args = parser.parse_args()

    temp_keychain_acct = f"frazia.sparkle.e2e.{uuid.uuid4().hex[:10]}"
    sentinel_key = "sparkle.e2e.sentinel"
    sentinel_val = f"e2e-{uuid.uuid4().hex}"
    readonly_dirs = []
    server = FeedServer()

    with tempfile.TemporaryDirectory(prefix="frazia-sparkle-e2e-") as td_raw:
        td = Path(td_raw)
        try:
            # 1. Generate disposable Ed25519 key pair, export private seed, delete Keychain entry immediately.
            gen = run([GENERATE_KEYS, "--account", temp_keychain_acct], timeout=15)
            pub_match = re.search(r"<string>([A-Za-z0-9+/=]{40,})</string>", gen.stdout)
            assert pub_match, f"Could not parse public key from: {gen.stdout}"
            test_pub_key = pub_match.group(1)
            key_file = td / "e2e.key"
            run([GENERATE_KEYS, "--account", temp_keychain_acct, "-x", key_file], timeout=15)
            run(["security", "delete-generic-password", "-a", temp_keychain_acct], check=False, timeout=10)

            # 2. Build canonical local-release Developer ID app (1.1 build 10) in temp dir.
            canon_10 = td / "canon-10/Frazia.app"
            build_env = dict(
                os.environ,
                VOICEHELPER_SIGNING_MODE="local-release",
                VOICEHELPER_APP_OUTPUT=str(canon_10),
                VOICEHELPER_VERSION="1.1",
                VOICEHELPER_BUILD_NUMBER="10",
                VOICEHELPER_SPARKLE_PUBLIC_KEY=test_pub_key,
                VOICEHELPER_SPARKLE_FEED_URL=server.feed_url,
            )
            run(["zsh", "build.sh"], env=build_env, timeout=300)
            verify_codesign_strict(canon_10)

            canon_9 = td / "canon-9/Frazia.app"
            canon_11 = td / "canon-11/Frazia.app"
            canon_12 = td / "canon-12/Frazia.app"
            rogue_12 = td / "rogue-12/Frazia.app"
            stamp_and_resign_bundle(canon_10, canon_9, "1.1", "9")
            stamp_and_resign_bundle(canon_10, canon_11, "1.1", "11")
            stamp_and_resign_bundle(canon_10, canon_12, "1.2", "12")
            stamp_and_resign_bundle(canon_10, rogue_12, "1.2", "12", adhoc=True)

            # 3. Verify Designated Requirement continuity against published releases 1.1 (9) & 1.1 (10).
            dr_new_10 = designated_requirement(canon_10)
            dr_new_12 = designated_requirement(canon_12)
            assert 'identifier "dev.voicehelper.VoiceHelper"' in dr_new_10
            assert "5W9K96U25G" in dr_new_10
            assert dr_new_10 == dr_new_12

            published_drs = {}
            for rel_name in ("Frazia-1.1-9-arm64", "Frazia-1.1-10-arm64"):
                zip_src = ROOT / "build/releases" / rel_name / f"{rel_name}.zip"
                if zip_src.is_file():
                    extract_dir = td / f"pub-{rel_name}"
                    extract_dir.mkdir()
                    run(["ditto", "-x", "-k", zip_src, extract_dir])
                    pub_app = extract_dir / "Frazia.app"
                    pub_dr = designated_requirement(pub_app)
                    assert pub_dr == dr_new_10, f"DR mismatch vs {rel_name}: {pub_dr} != {dr_new_10}"
                    published_drs[rel_name] = pub_dr

            # Package ZIPs and sign them with disposable test EdDSA key.
            zip_12 = td / "Frazia-1.2-12-arm64.zip"
            make_zip(canon_12, zip_12)
            sig_12, len_12 = sign_zip_with_key_file(zip_12, key_file)

            zip_9 = td / "Frazia-1.1-9-arm64.zip"
            make_zip(canon_9, zip_9)
            sig_9, len_9 = sign_zip_with_key_file(zip_9, key_file)

            zip_rogue = td / "Frazia-1.2-12-rogue.zip"
            make_zip(rogue_12, zip_rogue)
            sig_rogue, len_rogue = sign_zip_with_key_file(zip_rogue, key_file)

            server.files["/Frazia-1.2-12-arm64.zip"] = zip_12.read_bytes()
            server.files["/Frazia-1.1-9-arm64.zip"] = zip_9.read_bytes()
            server.files["/Frazia-1.2-12-rogue.zip"] = zip_rogue.read_bytes()
            corrupt_bytes = bytearray(server.files["/Frazia-1.2-12-arm64.zip"])
            corrupt_bytes[len(corrupt_bytes) // 2] ^= 0xFF
            server.files["/Frazia-1.2-12-corrupt.zip"] = bytes(corrupt_bytes)

            results = {"published_designated_requirements": published_drs, "scenarios": {}}

            # Snapshot user data & set non-destructive sentinel.
            app_support_before = snapshot_application_support()
            install_id_before = read_default("analytics.installationID")
            run(["defaults", "write", "dev.voicehelper.VoiceHelper", sentinel_key, sentinel_val])

            installed_dir = td / "installed"
            installed_dir.mkdir()
            installed_app = installed_dir / "Frazia.app"
            report_file = td / "report.json"

            # Scenario A: Upgrade 1.1 (10) -> 1.2 (12) + launch replaced binary + data preservation.
            run(["ditto", canon_10, installed_app])
            server.appcast_xml = build_appcast_xml([{
                "short": "1.2", "build": "12", "url": server.asset_url("Frazia-1.2-12-arm64.zip"),
                "length": len_12, "sig": sig_12,
            }])
            rep = run_e2e_case(
                installed_app, server.feed_url, report_file,
                ["--sparkle-e2e-action", "install", "--sparkle-e2e-no-relaunch"],
            )
            wait_for_bundle_version(installed_app, "12")
            assert designated_requirement(installed_app) == dr_new_10
            check_after = run_e2e_case(
                installed_app, server.feed_url, report_file,
                ["--sparkle-e2e-action", "check-only"],
            )
            assert check_after["currentBuild"] == "12"
            assert check_after["errorCode"] == 1001  # SUNoUpdateError (on latest)
            assert read_default(sentinel_key) == sentinel_val
            assert read_default("analytics.installationID") == install_id_before
            assert snapshot_application_support() == app_support_before
            results["scenarios"]["upgrade_10_to_12"] = {"report": rep, "post_check": check_after}

            # Scenario B: Upgrade 1.1 (11) -> 1.2 (12).
            run(["rm", "-rf", installed_app])
            run(["ditto", canon_11, installed_app])
            rep_11 = run_e2e_case(
                installed_app, server.feed_url, report_file,
                ["--sparkle-e2e-action", "install", "--sparkle-e2e-no-relaunch"],
            )
            wait_for_bundle_version(installed_app, "12")
            results["scenarios"]["upgrade_11_to_12"] = rep_11

            # Scenario C: Rollback 1.2 (12) -> 1.1 (10) and confirm data & DR survival.
            run(["rm", "-rf", installed_app])
            run(["ditto", canon_10, installed_app])
            verify_codesign_strict(installed_app)
            assert designated_requirement(installed_app) == dr_new_10
            assert bundle_version(installed_app) == ("1.1", "10")
            assert read_default(sentinel_key) == sentinel_val
            assert read_default("analytics.installationID") == install_id_before
            assert snapshot_application_support() == app_support_before
            results["scenarios"]["rollback_12_to_10"] = {"bundle": bundle_version(installed_app)}

            # Scenario D: Corrupt ZIP payload rejected (SUSignatureError = 3001 or SUInstallationError = 4005).
            server.appcast_xml = build_appcast_xml([{
                "short": "1.2", "build": "12", "url": server.asset_url("Frazia-1.2-12-corrupt.zip"),
                "length": len_12, "sig": sig_12,
            }])
            rep_corrupt = run_e2e_case(
                installed_app, server.feed_url, report_file,
                ["--sparkle-e2e-action", "install", "--sparkle-e2e-no-relaunch"],
            )
            assert rep_corrupt["errorCode"] in (3001, 4005), rep_corrupt
            assert rep_corrupt["installed"] is False and rep_corrupt["willRelaunch"] is False
            assert bundle_version(installed_app) == ("1.1", "10")
            verify_codesign_strict(installed_app)
            results["scenarios"]["corrupt_zip"] = rep_corrupt

            # Scenario E: Forged EdDSA signature rejected (SUSignatureError = 3001 or SUInstallationError = 4005).
            bad_sig = base64.b64encode(b"F" * 64).decode()
            server.appcast_xml = build_appcast_xml([{
                "short": "1.2", "build": "12", "url": server.asset_url("Frazia-1.2-12-arm64.zip"),
                "length": len_12, "sig": bad_sig,
            }])
            rep_forged = run_e2e_case(
                installed_app, server.feed_url, report_file,
                ["--sparkle-e2e-action", "install", "--sparkle-e2e-no-relaunch"],
            )
            assert rep_forged["errorCode"] in (3001, 4005), rep_forged
            assert rep_forged["installed"] is False and rep_forged["willRelaunch"] is False
            assert bundle_version(installed_app) == ("1.1", "10")
            results["scenarios"]["forged_eddsa"] = rep_forged

            # Scenario F: Ad-hoc signed app inside valid EdDSA-signed ZIP rejected by our pre-swap Apple Code Signing gate (SUValidationError = 3002).
            server.appcast_xml = build_appcast_xml([{
                "short": "1.2", "build": "12", "url": server.asset_url("Frazia-1.2-12-rogue.zip"),
                "length": len_rogue, "sig": sig_rogue,
            }])
            rep_rogue = run_e2e_case(
                installed_app, server.feed_url, report_file,
                ["--sparkle-e2e-action", "install", "--sparkle-e2e-no-relaunch"],
            )
            assert rep_rogue["errorCode"] == 3002, rep_rogue
            assert rep_rogue["installed"] is False and rep_rogue["willRelaunch"] is False
            assert bundle_version(installed_app) == ("1.1", "10")
            assert designated_requirement(installed_app) == dr_new_10
            verify_codesign_strict(installed_app)
            results["scenarios"]["adhoc_inside_valid_eddsa"] = rep_rogue

            # Scenario G: Minimum OS version filter (99.0 rejected with SUNoUpdateError = 1001, reason = 3).
            server.appcast_xml = build_appcast_xml([{
                "short": "1.2", "build": "12", "url": server.asset_url("Frazia-1.2-12-arm64.zip"),
                "length": len_12, "sig": sig_12, "min_macos": "99.0",
            }])
            rep_min_os = run_e2e_case(
                installed_app, server.feed_url, report_file,
                ["--sparkle-e2e-action", "check-only"],
            )
            assert rep_min_os["errorCode"] == 1001 and rep_min_os["notFoundReason"] == 3, rep_min_os
            results["scenarios"]["incompatible_min_os"] = rep_min_os

            # Scenario H: Downgrade protection (build 11 offered only build 9 -> SUNoUpdateError = 1001, reason = 2).
            downgrade_app = td / "downgrade-check/Frazia.app"
            run(["ditto", canon_11, downgrade_app])
            server.appcast_xml = build_appcast_xml([{
                "short": "1.1", "build": "9", "url": server.asset_url("Frazia-1.1-9-arm64.zip"),
                "length": len_9, "sig": sig_9,
            }])
            rep_downgrade = run_e2e_case(
                downgrade_app, server.feed_url, report_file,
                ["--sparkle-e2e-action", "check-only"],
            )
            assert rep_downgrade["errorCode"] == 1001 and rep_downgrade["notFoundReason"] == 2, rep_downgrade
            results["scenarios"]["downgrade_guard"] = rep_downgrade

            # Scenario I: Beta channel isolation (stable ignores beta build 12; beta installs build 12).
            server.appcast_xml = build_appcast_xml([{
                "short": "1.2", "build": "12", "url": server.asset_url("Frazia-1.2-12-arm64.zip"),
                "length": len_12, "sig": sig_12, "channel": "beta",
            }])
            rep_stable = run_e2e_case(
                installed_app, server.feed_url, report_file,
                ["--sparkle-e2e-action", "check-only", "--sparkle-e2e-channel", "stable"],
            )
            assert rep_stable["errorCode"] == 1001, rep_stable
            rep_beta = run_e2e_case(
                installed_app, server.feed_url, report_file,
                ["--sparkle-e2e-action", "install", "--sparkle-e2e-no-relaunch", "--sparkle-e2e-channel", "beta"],
            )
            wait_for_bundle_version(installed_app, "12")
            results["scenarios"]["channel_isolation"] = {"stable": rep_stable, "beta": rep_beta}

            # Reset installed_app back to 10 for network, cancel, disk, and dictation tests.
            run(["rm", "-rf", installed_app])
            run(["ditto", canon_10, installed_app])

            # Scenario J: Mid-download network truncation (SUDownloadError = 2001), cancel, then retry succeeds.
            server.truncated_paths.add("/Frazia-1.2-12-arm64.zip")
            server.appcast_xml = build_appcast_xml([{
                "short": "1.2", "build": "12", "url": server.asset_url("Frazia-1.2-12-arm64.zip"),
                "length": len_12, "sig": sig_12,
            }])
            rep_trunc = run_e2e_case(
                installed_app, server.feed_url, report_file,
                ["--sparkle-e2e-action", "install", "--sparkle-e2e-no-relaunch"],
            )
            assert rep_trunc["errorCode"] == 2001, rep_trunc
            assert bundle_version(installed_app) == ("1.1", "10")
            server.truncated_paths.clear()

            rep_cancel = run_e2e_case(
                installed_app, server.feed_url, report_file,
                ["--sparkle-e2e-action", "cancel"],
            )
            assert rep_cancel["cancelled"] is True
            assert bundle_version(installed_app) == ("1.1", "10")

            rep_retry = run_e2e_case(
                installed_app, server.feed_url, report_file,
                ["--sparkle-e2e-action", "install", "--sparkle-e2e-no-relaunch"],
            )
            wait_for_bundle_version(installed_app, "12")
            results["scenarios"]["network_drop_cancel_and_retry"] = {
                "truncated": rep_trunc, "cancelled": rep_cancel, "retry": rep_retry,
            }

            # Scenario K: Disk write failure during swap (read-only parent dir) leaves old app intact.
            ro_parent = td / "ro-parent"
            ro_parent.mkdir()
            readonly_dirs.append(ro_parent)
            ro_app = ro_parent / "Frazia.app"
            run(["ditto", canon_10, ro_app])
            rep_ro = run_e2e_case(
                ro_app, server.feed_url, report_file,
                ["--sparkle-e2e-action", "install", "--sparkle-e2e-no-relaunch", "--sparkle-e2e-readonly-before-swap"],
            )
            time.sleep(2.5)
            os.chmod(ro_parent, 0o755)
            assert bundle_version(ro_app) == ("1.1", "10"), f"Expected old app preserved, got {bundle_version(ro_app)}"
            verify_codesign_strict(ro_app)
            results["scenarios"]["readonly_swap_failure"] = {"report": rep_ro, "preserved_bundle": bundle_version(ro_app)}

            # Scenario L: Active dictation deferral during live Sparkle update.
            dict_dir = td / "dictation-defer"
            dict_dir.mkdir()
            dict_app = dict_dir / "Frazia.app"
            run(["ditto", canon_10, dict_app])
            rep_dict = run_e2e_case(
                dict_app, server.feed_url, report_file,
                [
                    "--sparkle-e2e-action", "install",
                    "--sparkle-simulate-active-recording-ms", "2000",
                    "--sparkle-e2e-postpone-then-no-relaunch",
                ],
                timeout=35,
            )
            wait_for_bundle_version(dict_app, "12")
            assert rep_dict["postponedForDictation"] is True, rep_dict
            results["scenarios"]["active_dictation_deferral"] = rep_dict

            if args.json_out:
                args.json_out.parent.mkdir(parents=True, exist_ok=True)
                args.json_out.write_text(json.dumps(results, indent=2) + "\n")
            print("ALL SPARKLE E2E SCENARIOS PASSED:", json.dumps(list(results["scenarios"].keys())))
            return 0
        finally:
            server.close()
            for p in readonly_dirs:
                if p.exists():
                    os.chmod(p, 0o755)
            run(["security", "delete-generic-password", "-a", temp_keychain_acct], check=False, timeout=10)
            run(["defaults", "delete", "dev.voicehelper.VoiceHelper", sentinel_key], check=False)


if __name__ == "__main__":
    sys.exit(main())
