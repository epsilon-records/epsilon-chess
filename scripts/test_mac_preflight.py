import hashlib
import json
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
        self.info = dict(
            CFBundlePackageType="APPL",
            CFBundleIdentifier=check.IDENTIFIER,
            CFBundleExecutable=check.HOST,
            CFBundleShortVersionString="1.2.3",
            CFBundleVersion="4",
            CFBundleIconFile="AppIcon",
        )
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
        return check.inspect_bundle(
            self.app, "1.2.3", "4", ["arm64", "x86_64"], channel
        )

    def test_installer_requires_acceptance_and_hashes_after_stapling(self):
        import stage_mac_installer as staging

        self.inspect()
        team = "0123456789"
        installer = f"Developer ID Installer: Example ({team})"
        args = (
            "1.2.3",
            "4",
            team,
            f"Developer ID Application: Example ({team})",
            installer,
            "test-profile",
        )

        def fake(*command):
            if command[0] == "pkgbuild":
                command[-1].write_bytes(b"unsigned fixture")
            if command[:2] == ("xcrun", "notarytool"):
                return json.dumps({"id": "test", "status": status})
            if command[:3] == ("xcrun", "stapler", "staple"):
                command[-1].write_bytes(b"stapled fixture")
            if command[0] == "pkgutil":
                return installer

        with (
            patch.object(staging, "verify"),
            patch.object(staging, "run", side_effect=fake),
        ):
            output = self.app.parent / "rejected"
            status = "Invalid"
            with self.assertRaisesRegex(ValueError, "Unconfirmed"):
                staging.stage(self.app, output, *args)
            self.assertFalse(list(output.glob("*.pkg.json")))
            output = self.app.parent / "accepted"
            status = "Accepted"
            staging.stage(self.app, output, *args)
            record = json.loads(
                (output / "EpsilonChess-v1.2.3-macOS-universal.pkg.json").read_text()
            )
            self.assertIs(record["approved"], False)
            self.assertEqual(
                record["sha256"], hashlib.sha256(b"stapled fixture").hexdigest()
            )

    def test_order_and_architecture(self):
        expected = [name for name in [check.HELPER, "MacOS/" + check.HOST] if name]
        self.assertEqual(self.inspect(), expected)
        self.assertEqual(
            [call.args[0] for call in self.run_tool.call_args_list],
            [
                ["/usr/bin/lipo", self.root / name, "-verify_arch", arch]
                for name in expected
                for arch in ("arm64", "x86_64")
            ],
        )
        self.run_tool.side_effect = subprocess.CalledProcessError(1, "lipo")
        with self.assertRaises(subprocess.CalledProcessError):
            self.inspect()

    def test_resources(self):
        with self.assertRaises(FileNotFoundError):
            self.inspect("store")
        (self.resources / "PrivacyInfo.xcprivacy").write_bytes(
            plistlib.dumps({"NSPrivacyTracking": False})
        )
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
        for response in [
            {},
            {"status": "Accepted", "id": "other"},
            {"status": "Invalid", "id": "job"},
            {"status": "In Progress", "id": "job"},
        ]:
            with self.assertRaises(ValueError):
                check.accepted(response, "job")

    def test_blank_submission_rejected_before_reading_result(self):
        for value in ("   ", "\t\n", "\u2003"):
            with self.subTest(value=value), self.assertRaises(ValueError):
                check.accepted({"status": "Accepted", "id": value}, value)
            args = [
                "check",
                str(self.app),
                "--channel",
                "direct",
                "--version",
                "1.2.3",
                "--build",
                "4",
                "--submission-id",
                value,
                "--notary-json",
                str(self.root / "missing.json"),
            ]
            with (
                patch("sys.argv", args),
                patch("sys.stderr"),
                self.assertRaises(SystemExit) as error,
            ):
                check.main()
            self.assertEqual(error.exception.code, 2)

    def test_empty_submission_cannot_skip_pairing(self):
        for channel in ("direct", "store"):
            args = [
                "check",
                str(self.app),
                "--channel",
                channel,
                "--version",
                "1.2.3",
                "--build",
                "4",
                "--submission-id",
                "",
            ]
            with (
                patch("sys.argv", args),
                patch("sys.stderr"),
                self.assertRaises(SystemExit) as error,
            ):
                check.main()
            self.assertEqual(error.exception.code, 2)

    def test_universal_gate(self):
        import mac_universal as universal

        self.info["LSMinimumSystemVersion"] = "14.0"
        (self.root / "Info.plist").write_bytes(plistlib.dumps(self.info))
        for name in universal.REQUIRED:
            (self.root / name).write_bytes(bytes.fromhex("cffaedfe"))

        def output(command, **kwargs):
            if command[0] == "otool":
                return (
                    "host:\n\t/usr/lib/libSystem.B.dylib (compatibility version 1.0.0)"
                )
            return "platform MACOS\n minos 14.0\n"

        with patch("subprocess.check_output", side_effect=output):
            universal.verify(self.app)
            self.assertEqual(
                [call.args[0][-1] for call in self.run_tool.call_args_list],
                ["arm64", "x86_64"] * len(universal.REQUIRED),
            )
            self.run_tool.side_effect = [None, subprocess.CalledProcessError(1, "lipo")]
            with self.assertRaises(subprocess.CalledProcessError):
                universal.verify(self.app)
            self.run_tool.side_effect = None
            (self.resources / "extra.dylib").write_bytes(bytes.fromhex("cafebabe"))
            with self.assertRaisesRegex(ValueError, "Expected"):
                universal.verify(self.app)
            (self.resources / "extra.dylib").unlink()
            for parent in (self.resources, self.app):
                script = parent / "extra.sh"
                script.write_text("#!/bin/sh\n")
                script.chmod(0o755)
                with self.assertRaisesRegex(ValueError, "Unexpected executable"):
                    universal.verify(self.app)
                script.unlink()
        for bad in ["platform MACOS\n minos 14.1", "platform IOS\n minos 13.0", ""]:
            with (
                patch("subprocess.check_output", return_value=bad),
                self.assertRaises(ValueError),
            ):
                universal.verify(self.app)

    def test_reused_intel_helper_legacy_deployment_target(self):
        import mac_universal as universal

        reports = [
            "platform MACOS\n minos 11.0",
            "engine:\n /usr/lib/libSystem.B.dylib",
            "",
            "cmd LC_VERSION_MIN_MACOSX\n cmdsize 16\n version 10.12\n sdk 15.5",
            "engine:\n /usr/lib/libSystem.B.dylib",
        ]
        with patch("subprocess.check_output", side_effect=reports):
            universal.verify_binary(self.root / check.HELPER)


if __name__ == "__main__":
    unittest.main()
