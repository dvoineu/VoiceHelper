#!/usr/bin/env python3
"""Developer ID website releases. No credentials or publishing in this script.

Adapted to Frazia's static SwiftPM bundle from macos-spm-app-packaging's
sign-and-notarize workflow. Apple credentials stay in a named Keychain profile.
Only accepted, stapled and verified artifacts are moved to the final directory.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
RELEASES = ROOT / "build/releases"
MACHO = {b"\xfe\xed\xfa\xce", b"\xce\xfa\xed\xfe", b"\xfe\xed\xfa\xcf",
         b"\xcf\xfa\xed\xfe", b"\xca\xfe\xba\xbe", b"\xbe\xba\xfe\xca"}


class ReleaseError(Exception):
    pass


class Pending(ReleaseError):
    pass


def run(args, *, env=None, check=True, timeout=120):
    result = subprocess.run([str(a) for a in args], cwd=ROOT, env=env,
                            capture_output=True, text=True, timeout=timeout)
    if check and result.returncode:
        # Do not echo arbitrary tool output, which can contain account details.
        raise ReleaseError(f"{args[0]} {args[1] if len(args) > 1 else ''} failed "
                           f"(exit {result.returncode}); no release published")
    return result


def identity():
    requested = os.environ.get("VOICEHELPER_SIGN_ID", "")
    if not requested or requested == "-":
        raise ReleaseError("Set VOICEHELPER_SIGN_ID to a valid Developer ID Application identity")
    identities = re.findall(r'\b([A-Fa-f0-9]{40}) "([^"]+)"',
                            run(["security", "find-identity", "-v", "-p", "codesigning"]).stdout)
    matches = [(sha, name) for sha, name in identities
               if requested in (sha, name) and name.startswith("Developer ID Application: ")]
    if len(matches) != 1:
        raise ReleaseError("Selected identity is not a unique valid Developer ID Application "
                           "certificate with a private key; development/ad-hoc/expired identities are refused")
    return matches[0][0]


def local_identity():
    requested = os.environ.get("VOICEHELPER_SIGN_ID", "")
    if requested:
        return identity()
    identities = re.findall(r'\b([A-Fa-f0-9]{40}) "([^"]+)"',
                            run(["security", "find-identity", "-v", "-p", "codesigning"]).stdout)
    seen = {}
    for sha, name in identities:
        if name.startswith("Developer ID Application: "):
            seen.setdefault(sha.upper(), (sha, name))
    matches = list(seen.values())
    if len(matches) != 1:
        raise ReleaseError("No unique valid Developer ID Application certificate found; "
                           "set VOICEHELPER_SIGN_ID or use default dev mode for Frazia Dev.app")
    return matches[0][0]


def verify_app(app, *, require_timestamp=True):
    run(["codesign", "--verify", "--deep", "--strict", "--verbose=2", app])
    details = run(["codesign", "-d", "--verbose=4", app])
    description = details.stdout + details.stderr
    if ("Authority=Developer ID Application:" not in description
            or "runtime" not in description
            or (require_timestamp and "Timestamp=" not in description)):
        raise ReleaseError("Release signature lacks Developer ID, hardened runtime or secure timestamp")
    # Current codesign defaults to an abstract representation of DER entitlements.
    # --xml can be empty on DER-only signatures; older versions emit a plist.
    dump = run(["codesign", "-d", "--entitlements", "-", app]).stdout
    try:
        entitlements = plistlib.loads(dump.encode())
    except (ValueError, plistlib.InvalidFileException):
        expected = "[Dict] [Key] com.apple.security.device.audio-input [Value] [Bool] true"
        if " ".join(dump.split()) != expected:
            raise ReleaseError("Could not inspect the exact signed release entitlement allowlist")
        entitlements = {"com.apple.security.device.audio-input": True}
    if entitlements != {"com.apple.security.device.audio-input": True}:
        raise ReleaseError("Unexpected release entitlements (no sandbox, debug or runtime exceptions allowed)")


def _sign_bundle(app, *, sha, timestamp):
    app = Path(app).resolve()
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    if info.get("CFBundleIdentifier") != "dev.voicehelper.VoiceHelper":
        raise ReleaseError("Refusing to sign an unexpected bundle identifier")
    executable = app / "Contents/MacOS" / info["CFBundleExecutable"]
    targets = []
    for path in app.rglob("*"):
        if path.is_symlink():
            continue
        if path.is_file() and path != executable:
            with path.open("rb") as stream:
                if stream.read(4) in MACHO:
                    targets.append(path)
        elif path.is_dir() and path.suffix in (".app", ".xpc", ".framework"):
            targets.append(path)
    ts_flag = "--timestamp" if timestamp else "--timestamp=none"
    # Seal embedded code and bundles from the inside out; never codesign --deep.
    for path in sorted(targets, key=lambda p: len(p.parts), reverse=True):
        run(["codesign", "--force", "--options", "runtime", ts_flag, "--sign", sha, path])
    run(["codesign", "--force", "--options", "runtime", ts_flag, "--sign", sha,
         "--entitlements", ROOT / "Resources/Release.entitlements", app])
    verify_app(app, require_timestamp=timestamp)


def sign(app):
    _sign_bundle(app, sha=identity(), timestamp=True)


def sign_local(app):
    _sign_bundle(app, sha=local_identity(), timestamp=False)


def profile_check(profile):
    if not profile:
        raise ReleaseError("Set VOICEHELPER_NOTARY_PROFILE or pass --notary-profile (Keychain profile name)")
    run(["xcrun", "notarytool", "history", "--keychain-profile", profile,
         "--output-format", "json"], timeout=60)


def save(work, state):
    pending = work / "state.tmp"
    pending.write_text(json.dumps(state, indent=2) + "\n")
    pending.replace(work / "state.json")


def metadata(version, build, arch):
    if not re.fullmatch(r"\d+(?:\.\d+){0,2}", version or ""):
        raise ReleaseError("Version must contain one to three numeric components")
    if not re.fullmatch(r"[1-9]\d*", build or ""):
        raise ReleaseError("Build number must be a positive integer")
    if arch not in ("arm64", "x86_64"):
        raise ReleaseError("Only a native arm64 or x86_64 build is supported; universal is not claimed")
    return f"Frazia-{version}-{build}-{arch}"


def prepare(args):
    arch = platform.machine()
    name = metadata(args.version, args.build_number, arch)
    if run(["git", "status", "--porcelain"]).stdout.strip():
        raise ReleaseError("Commit or isolate working changes before building a traceable release")
    if (RELEASES / name).exists():
        raise ReleaseError("Release directory already exists; choose a new build number")
    RELEASES.mkdir(parents=True, exist_ok=True)
    work = Path(tempfile.mkdtemp(prefix=".work-", dir=RELEASES))
    state = {"schema": 1, "version": args.version, "build": args.build_number,
             "arch": arch, "commit": run(["git", "rev-parse", "HEAD"]).stdout.strip(),
             "signing_identity": identity(),
             "name": name, "submissions": {}, "ready": False}
    save(work, state)
    print(f"Release workspace: {work}", flush=True)
    env = dict(os.environ, VOICEHELPER_SIGNING_MODE="release",
               VOICEHELPER_APP_OUTPUT=str(work / "Frazia.app"),
               VOICEHELPER_SWIFT_SCRATCH=str(work / "swift-build"),
               VOICEHELPER_VERSION=args.version, VOICEHELPER_BUILD_NUMBER=args.build_number)
    # The real build can take minutes; log stays in the local ignored workspace.
    with (work / "build.log").open("w") as log:
        result = subprocess.run(["zsh", "build.sh"], cwd=ROOT, env=env, stdout=log, stderr=log)
    if result.returncode:
        raise ReleaseError(f"Build failed; inspect local {work / 'build.log'}")
    return work, state


def accepted(work, state, label, artifact, profile):
    submissions = state["submissions"]
    if label not in submissions:
        # Persist before upload: a lost response must not cause blind resubmission.
        submissions[label] = {"id": None,
                              "sha256": hashlib.sha256(artifact.read_bytes()).hexdigest()}
        save(work, state)
        result = run(["xcrun", "notarytool", "submit", artifact,
                      "--keychain-profile", profile, "--output-format", "json"], timeout=600)
        receipt = json.loads(result.stdout)
        submission_id = receipt.get("id", "")
        if not re.fullmatch(r"[A-Fa-f0-9-]{36}", submission_id):
            raise ReleaseError("Notarization returned no valid submission ID")
        submissions[label]["id"] = submission_id
        save(work, state)
    submission = submissions[label]
    if not submission.get("id"):
        raise ReleaseError("Upload outcome is unknown; inspect Apple history before any new submission")
    if hashlib.sha256(artifact.read_bytes()).hexdigest() != submission["sha256"]:
        raise ReleaseError("Submitted artifact changed; refusing to reuse its notarization receipt")
    command = ["xcrun", "notarytool", "info", submission["id"],
               "--keychain-profile", profile, "--output-format", "json"]
    info = json.loads(run(command).stdout)
    if info.get("status") == "In Progress":
        run(["xcrun", "notarytool", "wait", submission["id"], "--keychain-profile", profile,
             "--timeout", "45s", "--output-format", "json"], check=False, timeout=60)
        info = json.loads(run(command).stdout)
    if info.get("status") == "In Progress":
        raise Pending(f"Apple is still processing {label}; resume {work} later (no resubmission needed)")
    if info.get("status") != "Accepted":
        run(["xcrun", "notarytool", "log", submission["id"], "--keychain-profile", profile,
             work / f"{label}-notary-log.json"], check=False)
        raise ReleaseError(f"Apple did not accept {label}; inspect the local notarization log")


def archive(app, destination):
    run(["ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", app, destination])


def gatekeeper(app):
    verify_app(app)
    run(["xcrun", "stapler", "validate", app])
    run(["spctl", "--assess", "--type", "execute", "--verbose=2", app])


def cleanup_completed_workspace(work):
    # Remove staged .app bundles so LaunchServices does not treat them as duplicates of /Applications/Frazia.app.
    for directory in ("Frazia.app", "image", "swift-build", "mounted"):
        shutil.rmtree(work / directory, ignore_errors=True)
    (work / "app-for-notarization.zip").unlink(missing_ok=True)


def finish(work, state, profile):
    if state.get("ready"):
        raise ReleaseError("Workspace already completed; its final release must not be overwritten")
    name = metadata(state["version"], state["build"], state["arch"])
    if state["schema"] != 1 or name != state["name"] or (RELEASES / name).exists():
        raise ReleaseError("Invalid workspace metadata or release already exists")
    if state["signing_identity"] != identity():
        raise ReleaseError("Resume must use the same Developer ID identity as the original build")
    app = work / "Frazia.app"
    verify_app(app)
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    if (info.get("CFBundleIdentifier") != "dev.voicehelper.VoiceHelper"
            or info.get("CFBundleShortVersionString") != state["version"]
            or info.get("CFBundleVersion") != state["build"]):
        raise ReleaseError("Built app metadata does not match the release workspace")
    arches = run(["lipo", "-archs", app / "Contents/MacOS/Frazia"]).stdout.split()
    if arches != [state["arch"]]:
        raise ReleaseError("Binary architecture does not match the artifact name")
    submission_zip = work / "app-for-notarization.zip"
    if not submission_zip.exists():
        archive(app, submission_zip)
    accepted(work, state, "app", submission_zip, profile)
    run(["xcrun", "stapler", "staple", app])
    gatekeeper(app)
    final = work / "artifacts"
    final.mkdir(exist_ok=True)
    dmg = final / f"{name}.dmg"
    if not dmg.exists():
        image = work / "image"
        image.mkdir(exist_ok=True)
        run(["ditto", app, image / "Frazia.app"])
        (image / "Applications").symlink_to("/Applications")
        shutil.copy2(ROOT / "Resources/INSTALL.txt", image / "INSTALL.txt")
        run(["hdiutil", "create", "-volname", "Frazia", "-srcfolder", image,
             "-format", "UDZO", "-ov", dmg])
        run(["codesign", "--force", "--timestamp", "--sign", identity(), dmg])
    accepted(work, state, "dmg", dmg, profile)
    run(["xcrun", "stapler", "staple", dmg])
    run(["xcrun", "stapler", "validate", dmg])
    run(["codesign", "--verify", "--strict", dmg])
    run(["spctl", "--assess", "--type", "open", "--context", "context:primary-signature",
         "--verbose=2", dmg])
    zipped = final / f"{name}.zip"
    archive(app, zipped)  # ZIP must contain the STAPLED app, not the submitted app.
    with tempfile.TemporaryDirectory(prefix="verify-", dir=work) as extracted:
        run(["ditto", "-x", "-k", zipped, extracted])
        gatekeeper(Path(extracted) / "Frazia.app")
    # Inspect the app from the actual final image, then always detach it.
    mount = work / "mounted"
    mount.mkdir(exist_ok=True)
    run(["hdiutil", "attach", "-readonly", "-nobrowse", "-mountpoint", mount, dmg])
    try:
        gatekeeper(mount / "Frazia.app")
    finally:
        run(["hdiutil", "detach", mount])
    checksums = "".join(f"{hashlib.sha256(p.read_bytes()).hexdigest()}  {p.name}\n" for p in [dmg, zipped])
    (final / "SHA256SUMS").write_text(checksums)
    shutil.copy2(ROOT / "Resources/INSTALL.txt", final / "INSTALL.txt")
    manifest = dict(state, ready=True, minimum_macos=info["LSMinimumSystemVersion"])
    (final / "release.json").write_text(json.dumps(manifest, indent=2) + "\n")
    # Only this final atomic step exposes the release directory to the operator.
    final.rename(RELEASES / name)
    state["ready"] = True
    save(work, state)
    cleanup_completed_workspace(work)
    print(f"Verified release: {RELEASES / name}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="action", required=True)
    sub.add_parser("check-signing")
    sub.add_parser("check-local-signing")
    signing = sub.add_parser("sign")
    signing.add_argument("app")
    local_signing = sub.add_parser("sign-local")
    local_signing.add_argument("app")
    for action in ("check", "prepare", "release", "resume"):
        command = sub.add_parser(action)
        command.add_argument("--notary-profile", default=os.environ.get("VOICEHELPER_NOTARY_PROFILE"))
        if action in ("prepare", "release"):
            command.add_argument("--version", required=True)
            command.add_argument("--build-number", required=True)
        if action == "resume":
            command.add_argument("workspace", type=Path)
    args = parser.parse_args()
    try:
        if args.action == "check-signing":
            identity()
        elif args.action == "check-local-signing":
            local_identity()
        elif args.action == "sign":
            sign(args.app)
        elif args.action == "sign-local":
            sign_local(args.app)
        else:
            identity()
            if args.action == "prepare":
                work, _ = prepare(args)
                print(f"Signed candidate only; resume {work} after setting up notarization")
                return 0
            profile_check(args.notary_profile)
            if args.action == "check":
                print("Developer ID identity and notarization profile are available")
                return 0
            if args.action == "release":
                work, state = prepare(args)
            else:
                work = args.workspace.resolve()
                if work.parent != RELEASES.resolve() or not work.name.startswith(".work-"):
                    raise ReleaseError("Resume only an existing build/releases/.work-* workspace")
                state = json.loads((work / "state.json").read_text())
            finish(work, state, args.notary_profile)
        return 0
    except Pending as error:
        print(str(error), file=sys.stderr)
        return 2
    except (ReleaseError, OSError, ValueError, KeyError, subprocess.TimeoutExpired) as error:
        print(f"Release stopped: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
