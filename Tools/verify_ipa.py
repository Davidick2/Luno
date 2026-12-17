#!/usr/bin/env python3
"""Check the unsigned Luno device IPA without extracting or running it.

Python 3.9+, standard library only. This is a structure and platform check,
not proof of the archive's origin. Compare the digest to the trusted build.
Mach-O definitions follow Apple's mach-o/{loader,fat}.h and mach/machine.h.
"""

import argparse
import hashlib
import plistlib
import re
import stat
import struct
import sys
import unicodedata
import zipfile
import zlib
from pathlib import Path
from xml.parsers.expat import ExpatError


APP = "Payload/Luno.app"
INFO = APP + "/Info.plist"
EXECUTABLE = APP + "/Luno"
ARM64 = 0x0100000C
MH_MAGIC_64 = 0xFEEDFACF
MH_EXECUTE = 2
PLATFORM_IOS = 2
LC_BUILD_VERSION = 0x32
LC_CODE_SIGNATURE = 0x1D
FAT = {
    b"\xca\xfe\xba\xbe": ">IIIII",
    b"\xbe\xba\xfe\xca": "<IIIII",
    b"\xca\xfe\xba\xbf": ">IIQQII",
    b"\xbf\xba\xfe\xca": "<IIQQII",
}
MACH_MAGIC = {struct.pack("<I", MH_MAGIC_64), b"\xce\xfa\xed\xfe",
              b"\xfe\xed\xfa\xcf", b"\xfe\xed\xfa\xce", *FAT}
# Bounds for the small, self-contained Luno build, not iOS platform limits.
MAX_SIZE = 256 * 1024 * 1024
MAX_FILES = 4096


class InvalidIPA(ValueError):
    """Only fixed, safe descriptions from this class are shown in CI."""


def require(condition, reason):
    if not condition:
        raise InvalidIPA(reason)


def check_slice(data, main, expected_subtype=None):
    require(len(data) >= 32, "Truncated Mach-O header")
    magic, cpu, subtype, kind, count, size, _, _ = struct.unpack_from("<8I", data)
    require(magic == MH_MAGIC_64 and cpu == ARM64, "Expected little-endian ARM64 Mach-O")
    require(expected_subtype is None or expected_subtype == subtype, "Inconsistent FAT architecture")
    require(kind == MH_EXECUTE if main else kind in (6, 8), "Unexpected Mach-O file type")
    end = 32 + size
    require(0 < count <= 65536 and count * 8 <= size and end <= len(data),
            "Invalid Mach-O load command table")
    pos = 32
    platform = None
    for _ in range(count):
        require(pos + 8 <= end, "Truncated Mach-O load command")
        command, length = struct.unpack_from("<II", data, pos)
        require(length >= 8 and length % 8 == 0 and pos + length <= end,
                "Invalid Mach-O load command length")
        require(command != LC_CODE_SIGNATURE, "Mach-O contains LC_CODE_SIGNATURE")
        if command == LC_BUILD_VERSION:
            require(length >= 24 and platform is None, "Invalid LC_BUILD_VERSION")
            platform, _, _, tools = struct.unpack_from("<4I", data, pos + 8)
            require(length == 24 + tools * 8, "Invalid LC_BUILD_VERSION tool table")
            require(platform == PLATFORM_IOS, "Mach-O is not for an iOS device (simulator or other platform)")
        elif command in (0x21, 0x2C):  # LC_ENCRYPTION_INFO / LC_ENCRYPTION_INFO_64
            require(length >= 24 and struct.unpack_from("<I", data, pos + 16)[0] == 0,
                    "Encrypted or malformed Mach-O image")
        pos += length
    require(pos == end, "Mach-O load command count does not match size")
    require(platform == PLATFORM_IOS, "Missing iOS LC_BUILD_VERSION")


def check_macho(content, main):
    """Validate all slices. An ARM64 simulator slice is not an iPhone slice."""
    data = memoryview(content)
    layout = FAT.get(content[:4])
    if layout is None:
        check_slice(data, main)
        return
    require(len(data) >= 8, "Truncated FAT header")
    count = struct.unpack_from(layout[0] + "I", data, 4)[0]
    stride = struct.calcsize(layout)
    table_end = 8 + count * stride
    require(0 < count <= 64 and table_end <= len(data), "Invalid FAT architecture table")
    slices = []
    for i in range(count):
        cpu, subtype, offset, length, align, *_ = struct.unpack_from(layout, data, 8 + i * stride)
        require(cpu == ARM64, "Non-ARM64 slice in device binary")
        require(table_end <= offset and 32 <= length and offset + length <= len(data)
                and align <= 31 and offset % (1 << align) == 0, "Invalid FAT slice bounds")
        slices.append((offset, offset + length, subtype))
    previous_end = table_end
    for start, end, subtype in sorted(slices):
        require(start >= previous_end, "Overlapping FAT slices")
        check_slice(data[start:end], main, subtype)
        previous_end = end


def check_info(data):
    try:
        info = plistlib.loads(data)
    except (ValueError, TypeError, IndexError, ExpatError, OverflowError, RecursionError,
            AttributeError, plistlib.InvalidFileException, struct.error) as error:
        raise InvalidIPA("Unreadable Info.plist") from error
    require(isinstance(info, dict), "Info.plist must be a dictionary")
    require(info.get("CFBundlePackageType") == "APPL" and info.get("CFBundleExecutable") == "Luno",
            "Expected Luno application and executable")
    require(info.get("CFBundleSupportedPlatforms") == ["iPhoneOS"]
            and info.get("DTPlatformName", "iphoneos") == "iphoneos"
            and info.get("LSRequiresIPhoneOS", True) is True, "Expected iPhoneOS in Info.plist")
    sdk = info.get("DTSDKName", "iphoneos")
    require(isinstance(sdk, str) and re.fullmatch(r"iphoneos[0-9.]*", sdk), "Unexpected SDK platform")
    family = info.get("UIDeviceFamily", [1])
    require(isinstance(family, list) and any(type(x) is int and x == 1 for x in family),
            "Bundle does not support iPhone")
    bundle = info.get("CFBundleIdentifier")
    require(isinstance(bundle, str) and len(bundle) <= 255
            and re.fullmatch(r"[a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)+", bundle), "Invalid bundle identifier")
    for key in ("CFBundleShortVersionString", "CFBundleVersion", "MinimumOSVersion"):
        value = info.get(key)
        require(isinstance(value, str) and re.fullmatch(r"[0-9]{1,12}(?:\.[0-9]{1,6}){0,2}", value),
                "Missing or invalid app version, build number or deployment target")
    return info


def check_archive(archive):
    entries = archive.infolist()
    require(0 < len(entries) <= MAX_FILES and sum(e.file_size for e in entries) <= MAX_SIZE,
            "Unexpected archive size or entry count")
    files, names = set(), set()
    for entry in entries:
        name = entry.filename
        path = name.removesuffix("/")
        components = path.split("/")
        require(name == entry.orig_filename and "\\" not in name and ":" not in name
                and all(part not in ("", ".", "..") and part.rstrip(". ") == part for part in components)
                and all(ord(c) >= 32 for c in name), "Unsafe ZIP path")
        require(name in ("Payload/", APP + "/") or name.startswith(APP + "/"),
                "Expected only Payload/Luno.app in IPA")
        key = unicodedata.normalize("NFC", path).casefold()
        require(key not in names, "Duplicate or conflicting ZIP entry")
        names.add(key)
        for part in key.split("/")[2:]:
            require(part not in ("_codesignature", "coderesources", "embedded.mobileprovision")
                    and not part.endswith((".mobileprovision", ".provisionprofile", ".xcent")),
                    "Bundled signature, entitlements or provisioning profile detected")
            require(not part.endswith((".app", ".appex", ".xctest")), "Unexpected nested app or extension")
        require(entry.compress_type in (zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED)
                and not (entry.flag_bits & 1), "Unsupported or encrypted ZIP member")
        mode = entry.external_attr >> 16 if entry.create_system == 3 else 0
        kind = stat.S_IFMT(mode)
        require(kind in (0, stat.S_IFDIR if entry.is_dir() else stat.S_IFREG),
                "Unexpected symlink or special file")
        if entry.is_dir():
            require(entry.file_size == 0, "Nonempty ZIP directory")
        else:
            files.add(key)
        if name == EXECUTABLE and kind == stat.S_IFREG:
            require(mode & 0o111, "Luno executable is missing the Unix execute bit")
        if name == INFO:
            require(entry.file_size <= 1024 * 1024, "Oversized Info.plist")
    require({INFO, EXECUTABLE}.issubset(archive.namelist()), "Missing Luno executable or Info.plist")
    for key in names:
        parts = key.split("/")
        require(not any("/".join(parts[:i]) in files for i in range(1, len(parts))),
                "ZIP file used as directory")
    info = check_info(archive.read(INFO))
    for entry in entries:
        if entry.filename == INFO:
            continue
        data = archive.read(entry)  # Verifies CRC even for ordinary resources.
        main = entry.filename == EXECUTABLE
        if main or data[:4] in MACH_MAGIC or entry.filename.lower().endswith(".dylib"):
            check_macho(data, main)
    return info


def verify_ipa(path):
    """Return parsed metadata and archive SHA-256 or raise InvalidIPA."""
    try:
        with Path(path).open("rb") as stream:
            require(0 < stream.seek(0, 2) <= MAX_SIZE, "Unexpected IPA file size")
            stream.seek(0)
            digest = hashlib.sha256()
            for block in iter(lambda: stream.read(1024 * 1024), b""):
                digest.update(block)
            stream.seek(0)
            with zipfile.ZipFile(stream) as archive:
                info = check_archive(archive)
        return info, digest.hexdigest()
    except InvalidIPA:
        raise
    except (OSError, EOFError, ValueError, RuntimeError, zipfile.BadZipFile, zlib.error, struct.error) as error:
        raise InvalidIPA("Cannot open IPA or validate ZIP contents and CRC") from error


def main(argv=None):
    parser = argparse.ArgumentParser(description="Check an unsigned Luno IPA for physical iPhone.")
    parser.add_argument("ipa", type=Path)
    args = parser.parse_args(argv)
    try:
        info, digest = verify_ipa(args.ipa)
    except InvalidIPA as error:
        print(f"Invalid IPA: {error}", file=sys.stderr)
        return 1
    print(f"OK  {APP}  arm64  iPhoneOS  unsigned")
    print(f"Bundle {info['CFBundleIdentifier']}  version {info['CFBundleShortVersionString']} "
          f"build {info['CFBundleVersion']}  minimum iOS {info['MinimumOSVersion']}")
    print(f"SHA-256 {digest}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
