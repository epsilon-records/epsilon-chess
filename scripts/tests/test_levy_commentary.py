import json
from pathlib import Path
import runpy
import tempfile
import unittest
from unittest.mock import patch

script = runpy.run_path(str(Path(__file__).resolve().parents[1] / "levy_commentary.py"))


class ClipTests(unittest.TestCase):
    @patch.dict("os.environ", {"FISH_API_KEY": "test-key"})
    @patch("shutil.which", return_value="/mock/ffprobe")
    @patch("subprocess.run")
    @patch("http.client.HTTPSConnection")
    def test_one_request_and_no_overwrite(self, connect, probe, which):
        client = connect.return_value
        response = client.getresponse.return_value
        response.status = 200
        response.read.return_value = b"fixture"
        probe.return_value.returncode = 0
        probe.return_value.stdout = b"mp3\n"
        with tempfile.TemporaryDirectory() as folder:
            script["render"]("sacrifice-rook", Path(folder))
            self.assertEqual(
                (Path(folder) / "levy-sacrifice-rook.mp3").read_bytes(), b"fixture"
            )
            with self.assertRaises(FileExistsError):
                script["render"]("sacrifice-rook", Path(folder))
            client.request.assert_called_once()
            payload = json.loads(client.request.call_args.args[2])
            self.assertEqual(
                payload,
                {
                    "reference_id": script["REFERENCE"],
                    "format": "mp3",
                    "text": script["LINES"]["sacrifice-rook"],
                },
            )
            probe.return_value.returncode = 1
            with self.assertRaises(ValueError):
                script["render"]("mate", Path(folder))
            self.assertFalse((Path(folder) / "levy-mate.mp3").exists())

    @patch("http.client.HTTPSConnection")
    @patch("sys.argv", ["levy_commentary.py"])
    @patch("builtins.print")
    def test_preview_offline(self, display, connect):
        script["main"]()
        connect.assert_not_called()
        self.assertEqual(display.call_count, len(script["LINES"]))
