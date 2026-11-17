"""Disposable external-tool fixtures for release_test.py. Never invokes Apple services."""
import base64
import json
import os
from pathlib import Path
import shutil
import sys
import zipfile

FIXTURE_SPARKLE_PUB = base64.b64encode(b"S" * 32).decode()
FIXTURE_SPARKLE_SIG = base64.b64encode(b"E" * 64).decode()

name, args = sys.argv[1], sys.argv[2:]
with open(os.environ["VH_RELEASE_CALLS"], "a") as log:
    log.write(json.dumps([name] + args) + "\n")
scenario = os.environ.get("VH_RELEASE_FAILURE", "")
if name == "security":
    if scenario == "multiple-identities":
        print(f'  1) {"A" * 40} "Developer ID Application: Fixture One (TEAMONE)"')
        print(f'  2) {"B" * 40} "Developer ID Application: Fixture Two (TEAMTWO)"')
    elif scenario != "missing-identity":
        kind = "Apple Development" if scenario == "wrong-identity" else "Developer ID Application"
        print(f'  1) {"A" * 40} "{kind}: Fixture (TESTTEAM)"')
elif name == "codesign":
    if scenario == "sign" and "--sign" in args:
        sys.exit(1)
    if "--sign" in args and Path(args[-1]).is_dir():
        marker = Path(args[-1]) / ".fixture-no-timestamp"
        if "--timestamp=none" in args:
            marker.write_text("1")
        elif marker.exists():
            marker.unlink()
    if scenario == "verify" and "--verify" in args:
        sys.exit(1)
    if "--entitlements" in args and "-d" in args:
        print('[Dict]\n\t[Key] com.apple.security.device.audio-input\n\t[Value]\n\t\t[Bool] true')
        if scenario == "extra-entitlements":
            print('[Key] com.apple.security.get-task-allow\n[Value]\n[Bool] true')
    elif "-d" in args:
        no_timestamp = scenario == "no-timestamp" or (Path(args[-1]) / ".fixture-no-timestamp").exists()
        lines = ["Authority=Developer ID Application: Fixture (TESTTEAM)", "flags=0x10000(runtime)"]
        if not no_timestamp:
            lines.append("Timestamp=fixture")
        print("\n".join(lines))
elif name == "generate_keys":
    if scenario == "sparkle-keychain-fail":
        sys.exit(1)
    if scenario == "sparkle-key-mismatch":
        print(base64.b64encode(b"M" * 32).decode())
    else:
        print(FIXTURE_SPARKLE_PUB)
elif name == "sign_update":
    if "--verify" in args:
        sys.exit(0 if args[-1] == FIXTURE_SPARKLE_SIG else 1)
    if scenario == "sparkle-sign-fail":
        sys.exit(1)
    zip_path = Path(args[-1])
    print(f'sparkle:edSignature="{FIXTURE_SPARKLE_SIG}" length="{zip_path.stat().st_size}"')
elif name == "lipo":
    import platform
    print(platform.machine())
elif name == "xcrun":
    if args[0] == "xcstringstool":
        # Package fixtures still exercise the real string-catalog compiler.
        os.execv(os.environ["VH_REAL_XCRUN"], [os.environ["VH_REAL_XCRUN"]] + args)
    elif args[0] == "stapler":
        if scenario == "staple":
            sys.exit(1)
    elif args[0] == "notarytool":
        action = args[1]
        if action == "history":
            if scenario == "profile":
                sys.exit(1)
            print('{"history": []}')
        elif action == "submit":
            if scenario == "upload-response":
                sys.exit(1)
            value = "1" if args[2].endswith(".zip") else "2"
            print(json.dumps({"id": f'{value * 8}-{value * 4}-{value * 4}-{value * 4}-{value * 12}'}))
        elif action in ("info", "wait"):
            status = {"pending": "In Progress", "notarization": "Invalid"}.get(scenario, "Accepted")
            if scenario == "dmg-notarization" and args[2].startswith("2"):
                status = "Invalid"
            print(json.dumps({"status": status}))
        elif action == "log":
            Path(args[-1]).write_text('{"status": "Invalid"}')
elif name == "ditto":
    if "-x" in args:
        with zipfile.ZipFile(args[-2]) as archive:
            archive.extractall(args[-1])
    elif "-c" in args:
        source, target = Path(args[-2]), Path(args[-1])
        with zipfile.ZipFile(target, "w") as archive:
            for path in source.rglob("*"):
                if path.is_file():
                    archive.write(path, path.relative_to(source.parent))
    else:
        shutil.copytree(args[-2], args[-1], dirs_exist_ok=True)
elif name == "hdiutil":
    if args[0] == "create":
        Path(args[-1]).write_bytes(b"DMG fixture")
    elif args[0] == "attach":
        mount = Path(args[args.index("-mountpoint") + 1])
        image = Path(args[-1]).parent.parent / "image/Frazia.app"
        shutil.copytree(image, mount / "Frazia.app", dirs_exist_ok=True)
    elif args[0] == "detach":
        shutil.rmtree(Path(args[-1]) / "Frazia.app")
elif name == "spctl" and scenario == "gatekeeper":
    sys.exit(1)
