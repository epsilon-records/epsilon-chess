import io
import json
import os
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

import continuation as c


class Chain(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dest = Path(tmp.name) / "previous"
        self.repo = "owner/chess"
        self.run = dict(
            id=11,
            repository=dict(full_name=self.repo),
            head_repository=dict(full_name=self.repo),
            path=c.WORKFLOW,
            head_branch="main",
            event="schedule",
            run_attempt=1,
            conclusion="success",
            head_sha="abc",
        )
        self.runs = dict(total_count=1, workflow_runs=[self.run])
        self.weights = b"fixture"
        self.state = dict(
            commit="abc", run=11, total=9, seed=52, sha256=c.digest(self.weights)
        )
        self.artifact = dict(
            id=22,
            expired=False,
            name="policy-candidate",
            workflow_run=dict(id=11, head_sha="abc"),
        )
        self.pack()

    def pack(self):
        data = io.BytesIO()
        with zipfile.ZipFile(data, "w") as z:
            z.writestr("policy.bin", self.weights)
            z.writestr("state.json", json.dumps(self.state))
        self.archive = data.getvalue()
        self.artifact.update(
            size_in_bytes=len(self.archive), digest="sha256:" + c.digest(self.archive)
        )

    def fetch(self, path):
        if path.startswith("/actions/workflows/"):
            return json.dumps(self.runs)
        if path.startswith("/actions/runs/11/artifacts"):
            return json.dumps(dict(total_count=1, artifacts=[self.artifact]))
        self.assertEqual(path, "/actions/artifacts/22/zip")
        return self.archive

    def restore(self):
        c.restore(self.repo, 12, self.dest, self.fetch)

    def test_resume(self):
        self.restore()
        self.assertEqual(self.weights, (self.dest / "policy.bin").read_bytes())
        self.assertEqual(self.state, json.loads((self.dest / "state.json").read_text()))

    def test_bootstrap_only_once(self):
        self.runs = dict(total_count=0, workflow_runs=[])
        with patch.dict(os.environ, GITHUB_RUN_NUMBER="2"):
            with self.assertRaises(ValueError):
                self.restore()
        with patch.dict(os.environ, GITHUB_RUN_NUMBER="1"):
            self.restore()
        self.assertIsNone(json.loads((self.dest / "state.json").read_text())["run"])

    def test_wrong_source(self):
        for key, value in [
            ("event", "pull_request"),
            ("head_branch", "other"),
            ("run_attempt", 2),
            ("conclusion", "failure"),
            ("head_repository", dict(full_name="other/repo")),
        ]:
            with patch.dict(self.run, {key: value}), self.assertRaises(ValueError):
                self.restore()

    def test_corruption_and_expiry(self):
        for key, value in [("expired", True), ("digest", "bad")]:
            with patch.dict(self.artifact, {key: value}), self.assertRaises(ValueError):
                self.restore()
        self.state["sha256"] = "bad"
        self.pack()
        with self.assertRaises(ValueError):
            self.restore()
        self.assertFalse(self.dest.exists())
