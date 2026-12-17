#!/usr/bin/env python3
"""Synthetic ZIP and Mach-O metadata tests. No Xcode, real app or network."""

import hashlib
import plistlib
import stat
import struct
import subprocess
import sys
import tempfile
import unittest
import warnings
import zipfile
from pathlib import Path

if __package__:
    from . import verify_ipa as verifier
else:
    import verify_ipa as verifier


ROOT = "Payload/Luno.app/"
BASE = {
    "CFBundlePackageType": "APPL",
    "CFBundleSupportedPlatforms": ["iPhoneOS"],
    "CFBundleExecutable": "Luno",
    "CFBundleIdentifier": "com.example.luno.iphone17",
    "CFBundleVersion": "1",
    "CFBundleShortVersionString": "1.0",
    "MinimumOSVersion": "18.0",
    "UIDeviceFamily": [1],
    "DTPlatformName": "iphoneos",
    "DTSDKName": "iphoneos26.0",
    "LSRequiresIPhoneOS": True,
}


def macho(platform=2, cpu=0x0100000C, subtype=0, kind=2, signed=False, extra=b""):
    build = struct.pack("<8I", 0x32, 32, platform, 18 << 16, 26 << 16, 1, 3, 1)
    if signed:
        extra = struct.pack("<4I", 0x1D, 16, 80, 8)
    commands = build + extra
    header = struct.pack("<8I", 0xFEEDFACF, cpu, subtype, kind, 1 + bool(extra), len(commands), 0, 0)
    return header + commands + bytes(8)


def fat(images, wide=False, endian=">"):
    header = struct.pack(endian + "II", 0xCAFEBABF if wide else 0xCAFEBABE, len(images))
    for i, image in enumerate(images):
        cpu, subtype = struct.unpack_from("<II", image, 4)
        values = (cpu, subtype, 256 * (i + 1), len(image), 8)
        header += (struct.pack(endian + "IIQQII", *values, 0) if wide
                   else struct.pack(endian + "IIIII", *values))
    return header.ljust(256, b"\0") + b"".join(x.ljust(256, b"\0") for x in images)


class VerifyIPATests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.ipa = Path(temp.name) / "Luno fixture.ipa"

    def pack(self, *, exe=None, metadata=None, plist=None, extras=(), skip=(),
             mode=stat.S_IFREG | 0o755, compression=zipfile.ZIP_DEFLATED):
        if plist is None:
            plist = plistlib.dumps({**BASE, **(metadata or {})}, fmt=plistlib.FMT_BINARY)
        records = [
            ("Payload/", b""),
            (ROOT, b""),
            (ROOT + "Info.plist", plist),
            (ROOT + "Luno", macho() if exe is None else exe),
            (ROOT + "Assets.car", b"fixture resource"),
            *extras,
        ]
        with zipfile.ZipFile(self.ipa, "w") as archive, warnings.catch_warnings():
            warnings.simplefilter("ignore", UserWarning)  # Deliberately duplicated test member.
            for name, content in records:
                if name in skip:
                    continue
                entry = zipfile.ZipInfo(name)
                entry.create_system = 3
                permissions = stat.S_IFDIR | 0o755 if name.endswith("/") else stat.S_IFREG | 0o644
                entry.external_attr = (mode if name == ROOT + "Luno" else permissions) << 16
                archive.writestr(entry, content, compress_type=compression)

    def invalid(self, **kwargs):
        self.pack(**kwargs)
        with self.assertRaises(verifier.InvalidIPA):
            verifier.verify_ipa(self.ipa)

    def cli(self):
        return subprocess.run([sys.executable, "-B", verifier.__file__, str(self.ipa)],
                              text=True, capture_output=True, timeout=15, check=False)

    def test_device_archive_digest_and_cli(self):
        self.pack()
        before = self.ipa.read_bytes()
        expected = hashlib.sha256(before).hexdigest()
        info, digest = verifier.verify_ipa(self.ipa)
        self.assertEqual(info, BASE)
        self.assertEqual(digest, expected)
        result = self.cli()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(expected, result.stdout)
        self.assertIn("iPhoneOS", result.stdout)
        self.assertIn("unsigned", result.stdout)
        self.assertNotIn(str(self.ipa), result.stdout)
        self.assertEqual(self.ipa.read_bytes(), before)
        self.assertEqual(list(self.ipa.parent.iterdir()), [self.ipa])

    def test_xml_and_implicit_directories(self):
        self.pack(plist=plistlib.dumps(BASE), skip=("Payload/", ROOT), compression=zipfile.ZIP_STORED)
        self.assertEqual(verifier.verify_ipa(self.ipa)[0], BASE)

    def test_universal_file_and_embedded_library(self):
        for wide in (False, True):
            for endian in (">", "<"):
                with self.subTest(wide=wide, endian=endian):
                    self.pack(exe=fat([macho(), macho(subtype=2)], wide, endian),
                              extras=[(ROOT + "Frameworks/Example.framework/Example", macho(kind=6))])
                    self.assertEqual(verifier.verify_ipa(self.ipa)[0], BASE)

    def test_rejects_non_device_and_malformed_mach_headers(self):
        for image in [b"", b"not an executable", macho(cpu=0x01000007), macho(kind=6),
                      macho(platform=7), macho(platform=1), macho(signed=True), macho()[:39],
                      macho(extra=struct.pack("<II", 0x1B, 0)),
                      macho(extra=struct.pack("<II", 0x1B, 16)),
                      macho(extra=struct.pack("<6I", 0x2C, 24, 0, 4, 1, 0)),
                      macho(extra=struct.pack("<6I", 0x32, 24, 2, 0, 0, 0)),
                      macho()[:32] + struct.pack("<I", 0x1B) + macho()[36:],
                      fat([macho(), macho(platform=7, subtype=2)]),
                      fat([macho(), macho(signed=True, subtype=2)], wide=True),
                      fat([macho()])[:60]]:
            with self.subTest(header=image[:40]):
                self.invalid(exe=image)

    def test_rejects_invalid_fat_offsets(self):
        for offset in (0, 128, 256, 4096):
            image = bytearray(fat([macho(), macho(subtype=2)]))
            struct.pack_into(">I", image, 36, offset)
            self.invalid(exe=bytes(image))

    def test_rejects_invalid_app_metadata(self):
        for key, value in [
            ("CFBundleSupportedPlatforms", ["iPhoneSimulator"]),
            ("CFBundleSupportedPlatforms", ["iPhoneOS", "iPhoneSimulator"]),
            ("DTPlatformName", "iphonesimulator"), ("DTSDKName", "iphonesimulator26.0"),
            ("UIDeviceFamily", [2]), ("LSRequiresIPhoneOS", False),
            ("CFBundlePackageType", "FMWK"), ("CFBundleExecutable", "../Luno"),
            ("CFBundleIdentifier", "$(PRODUCT_BUNDLE_IDENTIFIER)"),
            ("CFBundleVersion", "1\n::error::not-trusted"), ("MinimumOSVersion", 18)
        ]:
            with self.subTest(key=key):
                self.invalid(metadata={key: value})
        for data in [b"broken", b"bplist00", plistlib.dumps([]), plistlib.dumps({})]:
            self.invalid(plist=data)

    def test_rejects_missing_files_and_unsafe_paths(self):
        for name in (ROOT + "Info.plist", ROOT + "Luno"):
            self.invalid(skip=(name,))
        for name in ["Payload/Foreign.app/Info.plist", "Luno.app/Info.plist", ROOT + "../outside",
                     ROOT + "Luno", ROOT + "INFO.PLIST", ROOT + "Luno/child", ROOT + "dir//name",
                     ROOT + "other.app/file", ROOT + "C:/file"]:
            with self.subTest(name=name):
                self.invalid(extras=[(name, b"")])
        self.invalid(mode=stat.S_IFREG | 0o644)
        self.invalid(mode=stat.S_IFLNK | 0o777)

    def test_backslash_in_raw_archive(self):
        # Windows ZipInfo normalizes a backslash on creation. Modify the local
        # header and central directory after writing so the fixture is portable.
        self.pack(extras=[(ROOT + "sub/file", b"")])
        before = self.ipa.read_bytes()
        self.assertEqual(before.count(b"sub/file"), 2)
        self.ipa.write_bytes(before.replace(b"sub/file", b"sub\\file"))
        with self.assertRaises(verifier.InvalidIPA):
            verifier.verify_ipa(self.ipa)

    def test_rejects_profiles_signatures_and_nested_signed_binary(self):
        for path in ["embedded.mobileprovision", "data/secret.provisionprofile", "CodeResources",
                     "Frameworks/X.framework/_CodeSignature/CodeResources", "archived-expanded-entitlements.xcent"]:
            self.invalid(extras=[(ROOT + path, b"")])
        self.invalid(extras=[(ROOT + "Frameworks/Library.framework/Library", macho(kind=6, signed=True))])

    def test_bad_zip_and_resource_crc(self):
        self.ipa.write_bytes(b"not a zip")
        with self.assertRaises(verifier.InvalidIPA):
            verifier.verify_ipa(self.ipa)
        self.pack(compression=zipfile.ZIP_STORED)
        self.ipa.write_bytes(self.ipa.read_bytes().replace(b"fixture resource", b"changed resource"))
        with self.assertRaises(verifier.InvalidIPA):
            verifier.verify_ipa(self.ipa)

    def test_diagnostics_do_not_echo_untrusted_data(self):
        self.pack(metadata={"CFBundleIdentifier": "\n::error::sensitive"})
        result = self.cli()
        self.assertEqual(result.returncode, 1)
        self.assertIn("Invalid IPA", result.stderr)
        for text in ["sensitive", str(self.ipa), "Traceback"]:
            self.assertNotIn(text, result.stderr + result.stdout)


if __name__ == "__main__":
    unittest.main()
