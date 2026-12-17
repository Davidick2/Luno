#!/usr/bin/env python3
"""Build a clean iPhoneOS Release and package only the verified Luno application."""
import os
from pathlib import Path
import platform
import plistlib
import subprocess
import sys
import tempfile
import zipfile

if __package__:
    from .verify_ipa import verify_ipa
else:
    from verify_ipa import verify_ipa


ROOT = Path(__file__).resolve().parents[1]
BUNDLE = "app.luno.personal.iphone17.a1744f12"


def build_command(derived):
    return [
        "xcodebuild", "-project", "Luno.xcodeproj", "-scheme", "Luno",
        "-configuration", "Release", "-destination", "generic/platform=iOS",
        "-sdk", "iphoneos", "-derivedDataPath", str(derived), "-quiet",
        "ARCHS=arm64", "ONLY_ACTIVE_ARCH=NO", "ENABLE_DEBUG_DYLIB=NO",
        "CODE_SIGNING_ALLOWED=NO", "CODE_SIGNING_REQUIRED=NO",
        "CODE_SIGN_IDENTITY=", "DEVELOPMENT_TEAM=", "AD_HOC_CODE_SIGNING_ALLOWED=NO",
        "PRODUCT_BUNDLE_IDENTIFIER=" + BUNDLE, "build",
    ]


def package(app, output):
    if app.name != "Luno.app" or not app.is_dir() or app.is_symlink():
        raise ValueError("Missing built Luno.app")
    info = plistlib.loads((app / "Info.plist").read_bytes())
    if (info.get("CFBundleIdentifier") != BUNDLE or
            "audio" not in info.get("UIBackgroundModes", []) or
            info.get("MinimumOSVersion") != "18.0"):
        raise ValueError("Unexpected Luno identifier, minimum iOS or background audio setting")
    if not (app / "Assets.car").is_file():
        raise ValueError("Missing compiled asset catalog")
    output.mkdir(parents=True, exist_ok=True)
    # Use a new archive for each build. Publish only after checking the actual ZIP.
    with tempfile.TemporaryDirectory(dir=output) as scratch:
        ipa = Path(scratch) / "Luno.ipa"
        with zipfile.ZipFile(ipa, "x", compression=zipfile.ZIP_DEFLATED) as z:
            for path in sorted(app.rglob("*")):
                if path.is_symlink():
                    raise ValueError("Unexpected symlink in the iOS app")
                if path.is_file():
                    z.write(path, "Payload/Luno.app/" + path.relative_to(app).as_posix())
        metadata, digest = verify_ipa(ipa)
        checksum = Path(scratch) / "Luno.ipa.sha256"
        checksum.write_text(digest + "  Luno.ipa\n", encoding="ascii")
        ipa.replace(output / ipa.name)
        checksum.replace(output / checksum.name)
    return metadata, digest


def main():
    if platform.system() != "Darwin":
        sys.exit("Xcode for macOS is required. Run the private GitHub Actions workflow.")
    for command in (["xcodebuild", "-version"], ["xcrun", "--sdk", "iphoneos", "--show-sdk-version"]):
        subprocess.run(command, cwd=ROOT, check=True)
    with tempfile.TemporaryDirectory(prefix="luno-device-") as scratch:
        derived = Path(scratch) / "DerivedData"
        subprocess.run(build_command(derived), cwd=ROOT, check=True)
        app = derived / "Build" / "Products" / "Release-iphoneos" / "Luno.app"
        # -verify_arch consumes the remaining arguments as architecture names.
        subprocess.run(["xcrun", "lipo", str(app / "Luno"), "-verify_arch", "arm64"], check=True)
        info, digest = package(app, ROOT / "dist")
    summary = (
        "### Luno.ipa · Release · arm64 · iPhoneOS · unsigned\n\n"
        f"- Commit `{os.environ.get('GITHUB_SHA', 'local')}`\n"
        f"- Bundle `{info['CFBundleIdentifier']}`\n"
        f"- Minimum iOS {info['MinimumOSVersion']}\n"
        f"- SHA-256 `{digest}`\n"
    )
    print(summary)
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as file:
            file.write(summary)


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as error:
        sys.exit(error.returncode)
