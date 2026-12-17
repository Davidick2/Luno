"""Exercise the same packaging function used by the macOS job, without claiming compilation."""
import hashlib
from pathlib import Path
import plistlib
import tempfile
import unittest
import zipfile

if __package__:
    from . import build_ipa, test_verify_ipa
else:
    import build_ipa
    import test_verify_ipa


class DeviceBuildTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.app = Path(temp.name) / "Luno.app"
        self.out = self.app.parent / "output"
        self.app.mkdir()
        self.metadata = dict(test_verify_ipa.BASE, CFBundleIdentifier=build_ipa.BUNDLE, UIBackgroundModes=["audio"])
        (self.app / "Info.plist").write_bytes(plistlib.dumps(self.metadata))
        (self.app / "Assets.car").write_bytes(b"synthetic test resource")
        (self.app / "Luno").write_bytes(test_verify_ipa.macho())
        (self.app / "Luno").chmod(0o755)

    def test_release_iphone_command(self):
        command = build_ipa.build_command(Path("directory with spaces"))
        for flag, value in [("-sdk", "iphoneos"), ("-scheme", "Luno"),
                            ("-destination", "generic/platform=iOS"), ("-configuration", "Release")]:
            self.assertEqual(command[command.index(flag)+1], value)
        self.assertIn("CODE_SIGNING_ALLOWED=NO", command)
        self.assertIn("ARCHS=arm64", command)
        self.assertNotIn("-allowProvisioningUpdates", command)

    def test_pack_and_compare_checksum(self):
        info, digest = build_ipa.package(self.app, self.out)
        ipa = self.out / "Luno.ipa"
        self.assertEqual(self.metadata, info)
        self.assertEqual(digest, hashlib.sha256(ipa.read_bytes()).hexdigest())
        self.assertEqual((self.out / "Luno.ipa.sha256").read_text(), digest + "  Luno.ipa\n")
        with zipfile.ZipFile(ipa) as archive:
            self.assertEqual(set(archive.namelist()),
                             {"Payload/Luno.app/" + f for f in ["Info.plist", "Luno", "Assets.car"]})
            self.assertIsNone(archive.testzip())

    def test_fail_without_output_for_simulator(self):
        (self.app / "Luno").write_bytes(test_verify_ipa.macho(platform=7))
        with self.assertRaises(ValueError):
            build_ipa.package(self.app, self.out)
        self.assertEqual(list(self.out.iterdir()), [])

    def test_reject_incomplete_configuration(self):
        for key, bad in [("CFBundleIdentifier", "other.id"), ("UIBackgroundModes", []),
                         ("MinimumOSVersion", "27.0")]:
            with self.subTest(key=key):
                (self.app / "Info.plist").write_bytes(plistlib.dumps({**self.metadata, key: bad}))
                with self.assertRaises(ValueError):
                    build_ipa.package(self.app, self.out)
                self.assertFalse((self.out / "Luno.ipa").exists())


if __name__ == "__main__":
    unittest.main()
