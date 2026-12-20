import plistlib
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import mac_preflight as check


class Preflight(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.app = Path(temp.name) / "Example.app"
        self.root = self.app / "Contents"
        self.resources = self.root / "Resources"
        self.resources.mkdir(parents=True)
        self.info = dict(CFBundlePackageType="APPL", CFBundleIdentifier=check.IDENTIFIER,
                         CFBundleExecutable=check.HOST, CFBundleShortVersionString="1.2.3",
                         CFBundleVersion="4", CFBundleIconFile="AppIcon")
        (self.resources / "AppIcon.icns").write_bytes(b"icns\x00\x00\x00\x09x")
        for name in ["MacOS/" + check.HOST, check.HELPER]:
            if name:
                path = self.root / name
                path.parent.mkdir(exist_ok=True)
                path.touch(mode=0o755)
        mock = patch("mac_preflight.subprocess.run")
        self.run_tool = mock.start()
        self.addCleanup(mock.stop)

    def inspect(self, channel="direct"):
        (self.root / "Info.plist").write_bytes(plistlib.dumps(self.info))
        return check.inspect_bundle(self.app, "1.2.3", "4", ["arm64", "x86_64"], channel)

    def test_order_and_architecture(self):
        expected = [name for name in [check.HELPER, "MacOS/" + check.HOST] if name]
        self.assertEqual(self.inspect(), expected)
        self.assertEqual([call.args[0] for call in self.run_tool.call_args_list],
                         [["/usr/bin/lipo", self.root / name, "-verify_arch", arch]
                          for name in expected for arch in ("arm64", "x86_64")])
        self.run_tool.side_effect = subprocess.CalledProcessError(1, "lipo")
        with self.assertRaises(subprocess.CalledProcessError):
            self.inspect()

    def test_resources(self):
        with self.assertRaises(FileNotFoundError):
            self.inspect("store")
        (self.resources / "PrivacyInfo.xcprivacy").write_bytes(
            plistlib.dumps({"NSPrivacyTracking": False}))
        self.inspect("store")
        (self.resources / "AppIcon.icns").unlink()
        with self.assertRaises(FileNotFoundError):
            self.inspect()

    def test_metadata(self):
        for key in self.info:
            original = self.info[key]
            self.info[key] = ""
            with self.subTest(key=key), self.assertRaises(ValueError):
                self.inspect()
            self.info[key] = original

    def test_extra_code_and_missing_executable(self):
        extra = self.resources / "hidden"
        extra.write_bytes(bytes.fromhex("cffaedfe"))
        with self.assertRaises(ValueError):
            self.inspect()
        extra.unlink()
        (self.root / (check.HELPER or "MacOS/" + check.HOST)).unlink()
        with self.assertRaises(ValueError):
            self.inspect()

    def test_notary_response(self):
        check.accepted({"status": "Accepted", "id": "job"}, "job")
        for response in [{}, {"status": "Accepted", "id": "other"},
                         {"status": "Invalid", "id": "job"}, {"status": "In Progress", "id": "job"}]:
            with self.assertRaises(ValueError):
                check.accepted(response, "job")


if __name__ == "__main__":
    unittest.main()
