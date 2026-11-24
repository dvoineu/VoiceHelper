#!/usr/bin/env python3
"""Developer ID website releases. No credentials or publishing in this script.

Adapted to Frazia's static SwiftPM bundle from macos-spm-app-packaging's
sign-and-notarize workflow. Apple credentials stay in a named Keychain profile.
Only accepted, stapled and verified artifacts are moved to the final directory.
"""
import argparse
import base64
import binascii
import email.utils
import hashlib
import html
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
import xml.etree.ElementTree as ET
from xml.sax.saxutils import escape, quoteattr

ROOT = Path(__file__).resolve().parents[1]
RELEASES = ROOT / "build/releases"
SPARKLE_ACCOUNT = "dev.voicehelper.VoiceHelper"
DEFAULT_FEED_URL = "https://dvoineu.github.io/Frazia/appcast.xml"
DEFAULT_DOWNLOAD_PREFIX = "https://github.com/dvoineu/VoiceHelper-downloads/releases/download"
SPARKLE_NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"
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
    sparkle = Path(app) / "Contents/Frameworks/Sparkle.framework"
    if not sparkle.is_dir():
        raise ReleaseError("Missing embedded Sparkle.framework in app bundle")
    if ((sparkle / "XPCServices").exists() or (sparkle / "XPCServices").is_symlink()
            or (sparkle / "Versions/B/XPCServices").exists()):
        raise ReleaseError("Unused Sparkle XPCServices must be removed from non-sandboxed app bundle")
    fw_details = run(["codesign", "-d", "--verbose=4", sparkle])
    fw_description = fw_details.stdout + fw_details.stderr
    if ("Authority=Developer ID Application:" not in fw_description
            or "runtime" not in fw_description
            or (require_timestamp and "Timestamp=" not in fw_description)):
        raise ReleaseError("Sparkle.framework signature lacks Developer ID, hardened runtime or secure timestamp")


def _sign_bundle(app, *, sha, timestamp):
    app = Path(app).resolve()
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    if info.get("CFBundleIdentifier") != "dev.voicehelper.VoiceHelper":
        raise ReleaseError("Refusing to sign an unexpected bundle identifier")
    executable = (app / "Contents/MacOS" / info["CFBundleExecutable"]).resolve()
    nested_bundle_executables = {executable}
    targets = []
    for path in app.rglob("*"):
        if path.is_symlink():
            continue
        if path.is_dir() and path.suffix in (".app", ".xpc", ".framework"):
            targets.append(path)
            for plist_path in (path / "Contents/Info.plist", path / "Resources/Info.plist"):
                if plist_path.is_file():
                    nested_info = plistlib.loads(plist_path.read_bytes())
                    exe_name = nested_info.get("CFBundleExecutable")
                    if exe_name:
                        for base in (path / "Contents/MacOS", path / "Versions/B", path / "Versions/A", path):
                            candidate = (base / exe_name).resolve()
                            if candidate.is_file():
                                nested_bundle_executables.add(candidate)
    for path in app.rglob("*"):
        if path.is_symlink():
            continue
        if path.is_file() and path.resolve() not in nested_bundle_executables:
            with path.open("rb") as stream:
                if stream.read(4) in MACHO:
                    targets.append(path)
    ts_flag = "--timestamp" if timestamp else "--timestamp=none"
    # Seal embedded code and bundles from the inside out; never codesign --deep.
    for path in sorted(targets, key=lambda p: (len(p.parts), str(p)), reverse=True):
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


def decode_base64_exact(value, expected_bytes, label):
    if not isinstance(value, str) or not value.strip():
        raise ReleaseError(f"Missing {label}")
    try:
        decoded = base64.b64decode(value.strip(), validate=True)
    except (binascii.Error, ValueError) as error:
        raise ReleaseError(f"Invalid base64 for {label}") from error
    if len(decoded) != expected_bytes:
        raise ReleaseError(f"{label} must decode to {expected_bytes} bytes")
    return decoded


def sparkle_tool(name, *, work=None):
    override = os.environ.get("VOICEHELPER_SPARKLE_BIN")
    if override:
        candidate = Path(override) / name
        if candidate.is_file():
            return candidate
        raise ReleaseError(f"Missing Sparkle CLI tool '{name}' in VOICEHELPER_SPARKLE_BIN")
    roots = []
    if work is not None:
        roots.append(Path(work) / "swift-build/SourcePackages/artifacts")
        roots.append(Path(work) / "swift-build/artifacts")
    roots.append(ROOT / ".build/xcode-release/SourcePackages/artifacts")
    roots.append(ROOT / ".build/artifacts")
    for artifacts in roots:
        if not artifacts.is_dir():
            continue
        for match in sorted(artifacts.rglob(f"Sparkle/bin/{name}")):
            if "extract" in match.parts:
                continue
            if match.is_file():
                return match
    raise ReleaseError(f"Sparkle CLI tool '{name}' not found; run swift package resolve first")


def sparkle_preflight(*, work=None):
    info = plistlib.loads((ROOT / "Resources/Info.plist").read_bytes())
    if info.get("SUFeedURL") != DEFAULT_FEED_URL:
        raise ReleaseError(f"Resources/Info.plist SUFeedURL must be {DEFAULT_FEED_URL}")
    if info.get("SUSendProfileInfo") is not False:
        raise ReleaseError("Resources/Info.plist SUSendProfileInfo must be false")
    plist_pub = info.get("SUPublicEDKey", "")
    plist_pub_bytes = decode_base64_exact(plist_pub, 32, "Resources/Info.plist SUPublicEDKey")
    generate_keys = sparkle_tool("generate_keys", work=work)
    result = subprocess.run(
        [str(generate_keys), "--account", SPARKLE_ACCOUNT, "-p"],
        cwd=ROOT, capture_output=True, text=True, timeout=15,
    )
    if result.returncode:
        raise ReleaseError("Sparkle EdDSA key lookup failed in macOS Keychain; run generate_keys first")
    keychain_pub = result.stdout.strip()
    if decode_base64_exact(keychain_pub, 32, "Keychain Sparkle public key") != plist_pub_bytes:
        raise ReleaseError("Keychain Sparkle public key does not match Resources/Info.plist SUPublicEDKey")
    return plist_pub.strip()


def sign_sparkle_archive(zip_path, *, key_file=None, work=None):
    zip_path = Path(zip_path)
    if not zip_path.is_file():
        raise ReleaseError(f"Archive not found for Sparkle signing: {zip_path}")
    sign_update = sparkle_tool("sign_update", work=work)
    command = [str(sign_update)]
    if key_file:
        command.extend(["--ed-key-file", str(key_file)])
    else:
        command.extend(["--account", SPARKLE_ACCOUNT])
    command.append(str(zip_path))
    result = subprocess.run(command, cwd=ROOT, capture_output=True, text=True, timeout=15)
    if result.returncode:
        raise ReleaseError(f"Sparkle sign_update failed for {zip_path.name}")
    sig_match = re.search(r'sparkle:edSignature="([^"]+)"', result.stdout)
    len_match = re.search(r'length="(\d+)"', result.stdout)
    if not sig_match or not len_match:
        raise ReleaseError("Sparkle sign_update returned unexpected output format")
    signature = sig_match.group(1)
    decode_base64_exact(signature, 64, "Sparkle EdDSA signature")
    actual_length = zip_path.stat().st_size
    reported_length = int(len_match.group(1))
    if reported_length != actual_length:
        raise ReleaseError("Sparkle sign_update length does not match ZIP size")
    if not key_file:
        verify = subprocess.run(
            [str(sign_update), "--account", SPARKLE_ACCOUNT, "--verify", str(zip_path), signature],
            cwd=ROOT, capture_output=True, text=True, timeout=15,
        )
        if verify.returncode:
            raise ReleaseError("Sparkle EdDSA signature verification failed after signing")
    return signature, actual_length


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
    ed_signature, zip_length = sign_sparkle_archive(zipped, work=work)
    manifest = dict(
        state,
        ready=True,
        minimum_macos=info["LSMinimumSystemVersion"],
        sparkle={"ed_signature": ed_signature, "length": zip_length},
    )
    (final / "release.json").write_text(json.dumps(manifest, indent=2) + "\n")
    # Only this final atomic step exposes the release directory to the operator.
    final.rename(RELEASES / name)
    state["ready"] = True
    save(work, state)
    cleanup_completed_workspace(work)
    print(f"Verified release: {RELEASES / name}")


def _format_inline_markdown(text):
    escaped = html.escape(text, quote=False)
    escaped = re.sub(r"`([^`]+)`", r"<code>\1</code>", escaped)
    escaped = re.sub(r"\*\*([^*]+)\*\*", r"<strong>\1</strong>", escaped)
    escaped = re.sub(
        r"\[([^\]]+)\]\((https://[^)\s]+)\)",
        lambda m: f'<a href="{html.escape(m.group(2), quote=True)}">{m.group(1)}</a>',
        escaped,
    )
    return escaped


def markdown_to_html(markdown_text):
    lines = markdown_text.splitlines()
    blocks = []
    list_items = []
    code_lines = []
    in_code = False

    def flush_list():
        nonlocal list_items
        if list_items:
            items_html = "".join(f"<li>{item}</li>" for item in list_items)
            blocks.append(f"<ul>{items_html}</ul>")
            list_items = []

    for raw in lines:
        line = raw.rstrip()
        stripped = line.strip()
        if stripped.startswith("```"):
            flush_list()
            if in_code:
                blocks.append("<pre><code>" + html.escape("\n".join(code_lines), quote=False) + "</code></pre>")
                code_lines = []
                in_code = False
            else:
                in_code = True
            continue
        if in_code:
            code_lines.append(line)
            continue
        if not stripped:
            flush_list()
            continue
        if re.fullmatch(r"\[[^\]]+\]\(#[^)]+\)(?:\s*·\s*\[[^\]]+\]\(#[^)]+\))*", stripped):
            flush_list()
            continue
        if stripped.startswith("### "):
            flush_list()
            blocks.append(f"<h4>{_format_inline_markdown(stripped[4:].strip())}</h4>")
        elif stripped.startswith("## "):
            flush_list()
            blocks.append(f"<h3>{_format_inline_markdown(stripped[3:].strip())}</h3>")
        elif stripped.startswith("# "):
            flush_list()
            blocks.append(f"<h3>{_format_inline_markdown(stripped[2:].strip())}</h3>")
        elif stripped.startswith("- ") or stripped.startswith("* "):
            list_items.append(_format_inline_markdown(stripped[2:].strip()))
        else:
            flush_list()
            blocks.append(f"<p>{_format_inline_markdown(stripped)}</p>")
    flush_list()
    if code_lines:
        blocks.append("<pre><code>" + html.escape("\n".join(code_lines), quote=False) + "</code></pre>")
    return "\n".join(blocks)


XML_LANG_ATTR = "{http://www.w3.org/XML/1998/namespace}lang"
APPCAST_LANGUAGE_HEADINGS = {
    "english": "en",
    "русский": "ru",
}
APPCAST_EXCLUDED_HEADING_PREFIXES = (
    "verification",
    "проверк",
    "sha-256",
    "sha256",
    "checksum",
    "installation",
    "установка",
    "requirements",
    "требования",
    "compatibility",
    "совместимость",
    "downloads",
    "загрузк",
)


def _is_excluded_appcast_heading(heading_text):
    normalized = heading_text.strip().lower()
    return any(normalized.startswith(prefix) for prefix in APPCAST_EXCLUDED_HEADING_PREFIXES)


def _split_h2_sections(markdown_text):
    preamble = []
    sections = []
    current_heading = None
    current_lines = []
    in_code = False

    for raw in markdown_text.splitlines():
        stripped = raw.strip()
        if stripped.startswith("```"):
            in_code = not in_code
        if not in_code and stripped.startswith("## "):
            if current_heading is not None:
                sections.append((current_heading, "\n".join(current_lines).strip()))
            current_heading = stripped[3:].strip()
            current_lines = []
        elif current_heading is None:
            preamble.append(raw)
        else:
            current_lines.append(raw)

    if current_heading is not None:
        sections.append((current_heading, "\n".join(current_lines).strip()))
    return "\n".join(preamble).strip(), sections


def appcast_descriptions_from_markdown(markdown_text):
    """Extract clean user-facing Sparkle descriptions, localized by xml:lang when bilingual."""
    cleaned = re.sub(r"<!--.*?-->", "", markdown_text, flags=re.DOTALL)
    preamble, sections = _split_h2_sections(cleaned)

    localized = []
    for heading, body in sections:
        lang = APPCAST_LANGUAGE_HEADINGS.get(heading.strip().lower())
        if lang and body:
            rendered = markdown_to_html(body)
            if rendered:
                localized.append((lang, rendered))
    if localized:
        return localized

    kept_chunks = []
    if preamble:
        kept_chunks.append(preamble)
    for heading, body in sections:
        if _is_excluded_appcast_heading(heading):
            continue
        kept_chunks.append(f"## {heading}\n\n{body}" if body else f"## {heading}")
    rendered = markdown_to_html("\n\n".join(kept_chunks))
    return [(None, rendered)] if rendered else []


def _parse_existing_appcast(path):
    if not path.is_file():
        return []
    tree = ET.parse(path)
    channel_el = tree.getroot().find("channel")
    if channel_el is None:
        return []
    items = []
    sparkle_prefix = f"{{{SPARKLE_NS}}}"
    for item_el in channel_el.findall("item"):
        enclosure = item_el.find("enclosure")
        if enclosure is None:
            continue
        version_text = (item_el.findtext(sparkle_prefix + "version") or "").strip()
        short_text = (item_el.findtext(sparkle_prefix + "shortVersionString") or "").strip()
        min_os = (item_el.findtext(sparkle_prefix + "minimumSystemVersion") or "13.0").strip()
        hw = (item_el.findtext(sparkle_prefix + "hardwareRequirements") or "arm64").strip()
        chan = (item_el.findtext(sparkle_prefix + "channel") or "stable").strip() or "stable"
        descriptions = []
        for desc_el in item_el.findall("description"):
            if desc_el.text:
                lang = desc_el.attrib.get(XML_LANG_ATTR) or desc_el.attrib.get("lang")
                descriptions.append((lang, desc_el.text))
        items.append({
            "title": (item_el.findtext("title") or f"Version {short_text} ({version_text})").strip(),
            "link": (item_el.findtext("link") or "").strip(),
            "pub_date": (item_el.findtext("pubDate") or "").strip(),
            "version": version_text,
            "short_version": short_text,
            "min_macos": min_os,
            "hardware": hw,
            "channel": chan,
            "descriptions": descriptions,
            "url": enclosure.attrib.get("url", ""),
            "length": int(enclosure.attrib.get("length", "0")),
            "ed_signature": enclosure.attrib.get(sparkle_prefix + "edSignature", ""),
        })
    return items


def _serialize_appcast(items):
    lines = [
        '<?xml version="1.0" encoding="utf-8"?>',
        '<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" xmlns:dc="http://purl.org/dc/elements/1.1/">',
        "  <channel>",
        "    <title>Frazia</title>",
        "    <link>https://dvoineu.github.io/Frazia/</link>",
        "    <description>Updates for Frazia</description>",
        "    <language>en</language>",
    ]
    for item in items:
        lines.append("    <item>")
        lines.append(f"      <title>{escape(item['title'])}</title>")
        if item.get("link"):
            lines.append(f"      <link>{escape(item['link'])}</link>")
        lines.append(f"      <pubDate>{escape(item['pub_date'])}</pubDate>")
        lines.append(f"      <sparkle:version>{escape(item['version'])}</sparkle:version>")
        lines.append(f"      <sparkle:shortVersionString>{escape(item['short_version'])}</sparkle:shortVersionString>")
        lines.append(f"      <sparkle:minimumSystemVersion>{escape(item['min_macos'])}</sparkle:minimumSystemVersion>")
        lines.append(f"      <sparkle:hardwareRequirements>{escape(item['hardware'])}</sparkle:hardwareRequirements>")
        if item["channel"] != "stable":
            lines.append(f"      <sparkle:channel>{escape(item['channel'])}</sparkle:channel>")
        for lang, desc_html in item.get("descriptions") or []:
            safe_cdata = desc_html.replace("]]>", "]]]]><![CDATA[>")
            lang_attr = f" xml:lang={quoteattr(lang)}" if lang else ""
            lines.append(f"      <description{lang_attr}><![CDATA[{safe_cdata}]]></description>")
        lines.append(
            f"      <enclosure url={quoteattr(item['url'])} "
            f"length={quoteattr(str(item['length']))} "
            f'type="application/octet-stream" '
            f"sparkle:edSignature={quoteattr(item['ed_signature'])} />"
        )
        lines.append("    </item>")
    lines.extend(["  </channel>", "</rss>"])
    return "\n".join(lines) + "\n"


def generate_appcast_command(args):
    download_prefix = args.download_prefix.rstrip("/")
    if not download_prefix.startswith("https://"):
        raise ReleaseError("Appcast enclosure download URL must use https://")
    if args.release_dir is not None:
        manifest_path = args.release_dir / "release.json"
        if not manifest_path.is_file():
            raise ReleaseError(f"Missing release.json in {args.release_dir}")
        manifest = json.loads(manifest_path.read_text())
        if not manifest.get("ready"):
            raise ReleaseError("Refusing to publish an incomplete release directory (ready != true)")
        version = manifest["version"]
        build = manifest["build"]
        arch = manifest["arch"]
        min_macos = manifest["minimum_macos"]
        name = metadata(version, build, arch)
        zip_path = args.release_dir / f"{name}.zip"
        sparkle_meta = manifest.get("sparkle") or {}
        if sparkle_meta.get("ed_signature") and sparkle_meta.get("length"):
            ed_signature = sparkle_meta["ed_signature"]
            decode_base64_exact(ed_signature, 64, "release.json Sparkle EdDSA signature")
            byte_length = int(sparkle_meta["length"])
            if byte_length != zip_path.stat().st_size:
                raise ReleaseError("release.json Sparkle length does not match ZIP size")
        else:
            ed_signature, byte_length = sign_sparkle_archive(zip_path, key_file=args.sparkle_key_file)
    else:
        if not args.zip or not args.version or not args.build_number or not args.arch:
            raise ReleaseError("Provide --release-dir or all of --zip, --version, --build-number, and --arch")
        version = args.version
        build = args.build_number
        arch = args.arch
        min_macos = args.minimum_macos
        metadata(version, build, arch)
        zip_path = args.zip
        if args.ed_signature:
            decode_base64_exact(args.ed_signature, 64, "Sparkle EdDSA signature")
            ed_signature = args.ed_signature.strip()
            byte_length = zip_path.stat().st_size
        else:
            ed_signature, byte_length = sign_sparkle_archive(zip_path, key_file=args.sparkle_key_file)
    descriptions = appcast_descriptions_from_markdown(args.notes.read_text(encoding="utf-8")) if args.notes else []
    new_item = {
        "title": f"Frazia {version} ({build})",
        "link": f"https://github.com/dvoineu/VoiceHelper-downloads/releases/tag/v{version}-build.{build}",
        "pub_date": args.pub_date or email.utils.formatdate(usegmt=True),
        "version": str(build),
        "short_version": version,
        "min_macos": min_macos,
        "hardware": arch,
        "channel": args.channel,
        "descriptions": descriptions,
        "url": f"{download_prefix}/v{version}-build.{build}/{zip_path.name}",
        "length": byte_length,
        "ed_signature": ed_signature,
    }
    existing = _parse_existing_appcast(args.output)
    kept = [item for item in existing if (item["channel"], item["hardware"]) != (args.channel, arch)]
    kept.append(new_item)
    kept.sort(key=lambda item: (-int(item["version"]), item["channel"] != "stable", item["hardware"]))
    args.output.parent.mkdir(parents=True, exist_ok=True)
    pending = args.output.with_suffix(".xml.tmp")
    pending.write_text(_serialize_appcast(kept), encoding="utf-8")
    pending.replace(args.output)
    print(f"Updated appcast: {args.output} ({args.channel}, {version} build {build}, {arch})")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="action", required=True)
    sub.add_parser("check-signing")
    sub.add_parser("check-local-signing")
    signing = sub.add_parser("sign")
    signing.add_argument("app")
    local_signing = sub.add_parser("sign-local")
    local_signing.add_argument("app")
    appcast_cmd = sub.add_parser("appcast")
    appcast_cmd.add_argument("--release-dir", type=Path)
    appcast_cmd.add_argument("--zip", type=Path)
    appcast_cmd.add_argument("--version")
    appcast_cmd.add_argument("--build-number")
    appcast_cmd.add_argument("--arch", choices=("arm64", "x86_64"))
    appcast_cmd.add_argument("--minimum-macos", default="13.0")
    appcast_cmd.add_argument("--channel", choices=("stable", "beta"), default="stable")
    appcast_cmd.add_argument("--notes", type=Path)
    appcast_cmd.add_argument("--download-prefix", default=DEFAULT_DOWNLOAD_PREFIX)
    appcast_cmd.add_argument("--output", type=Path, default=ROOT / "site/appcast.xml")
    appcast_cmd.add_argument("--pub-date")
    appcast_cmd.add_argument("--ed-signature")
    appcast_cmd.add_argument("--sparkle-key-file", default=os.environ.get("VOICEHELPER_SPARKLE_KEY_FILE"))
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
        elif args.action == "appcast":
            generate_appcast_command(args)
        else:
            identity()
            if args.action == "prepare":
                sparkle_preflight()
                work, _ = prepare(args)
                print(f"Signed candidate only; resume {work} after setting up notarization")
                return 0
            profile_check(args.notary_profile)
            sparkle_preflight()
            if args.action == "check":
                print("Developer ID identity, notarization profile, and Sparkle key are available")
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
