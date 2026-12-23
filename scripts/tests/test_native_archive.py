"""Regression checks for the native-only distribution."""

import io
from pathlib import Path
import runpy
import unittest
import zipfile

check_native_archive = runpy.run_path(
    str(Path(__file__).resolve().parents[1] / "verify-mac-zip.py")
)["check_native_archive"]


class NativeArchiveTests(unittest.TestCase):
    def package(self, *extras):
        data = io.BytesIO()
        with zipfile.ZipFile(data, "w") as archive:
            for path in ("MacOS/EpsilonChess", "MacOS/epsilon-engine", *extras):
                archive.writestr("Epsilon Chess.app/Contents/" + path, b"fixture")
        return data

    def test_native_host_and_engine_allowed(self):
        check_native_archive(self.package())

    def test_legacy_desktop_files_rejected(self):
        for path in (
            "Frameworks/libepsilon_desktop.dylib",
            "Resources/Rune.framework/Rune",
        ):
            with (
                self.subTest(path=path),
                self.assertRaisesRegex(RuntimeError, "legacy desktop"),
            ):
                check_native_archive(self.package(path))
