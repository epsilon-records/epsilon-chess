"""Run from repository root with python3 scripts/test_release.py."""

import hashlib
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import yaml

import bundle_calibration
import release

SHA = "a" * 40
ENV = dict(
    GITHUB_REPOSITORY=release.REPO,
    GITHUB_EVENT_NAME="workflow_dispatch",
    GITHUB_REF="refs/heads/main",
    GITHUB_RUN_ATTEMPT="1",
    GITHUB_SHA=SHA,
    REQUESTED_VERSION="0.2.0",
    REQUESTED_SHA=SHA,
)


class BundleCalibration(unittest.TestCase):
    def setUp(self):
        directory = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.path = directory / "accuracy-calibration.json"
        self.original = Path(
            "Sources/ChessCore/Resources/accuracy-calibration.json"
        ).read_bytes()
        self.path.write_bytes(self.original)
        self.model = json.loads(self.original)

    def test_matching_engine_keeps_verified_model_byte_for_byte(self):
        self.assertEqual(self.model["status"], "calibrated")
        self.assertEqual(self.model["engine_depth"], 4)
        self.assertGreater(self.model["expected_score_slope_per_cp"], 0)
        self.assertLess(
            self.model["validation_brier"], self.model["validation_baseline_brier"]
        )
        bundle_calibration.prepare(self.path, self.model["engine_source_revision"])
        self.assertEqual(self.path.read_bytes(), self.original)

    def test_different_engine_gets_pending_resource_without_coefficients(self):
        revision = "0" * 40
        bundle_calibration.prepare(self.path, revision)
        pending = json.loads(self.path.read_bytes())
        self.assertEqual(pending["status"], "pending")
        self.assertEqual(pending["engine_source_revision"], revision)
        self.assertEqual(
            pending["previous_calibration_revision"],
            self.model["engine_source_revision"],
        )
        self.assertNotIn("expected_score_slope_per_cp", pending)


class Policy(unittest.TestCase):
    def setUp(self):
        self.calls = []
        self.tags = []
        self.releases = []
        self.main = SHA
        self.draft = dict(id=42, draft=True, tag_name="v0.2.0", assets=[])
        self.enterContext(patch.object(release, "api", self.api))
        self.enterContext(patch.object(release, "version", return_value="0.2.0"))
        self.directory = Path(self.enterContext(tempfile.TemporaryDirectory()))
        for name in ("epsilon-engine-macos-universal", "epsilon-engine-linux-x86_64"):
            (self.directory / name).write_bytes(b"fixture")

    def api(self, path, *args):
        self.calls.append(path)
        if path.startswith("tags?") or path.startswith("releases?"):
            self.assertEqual(args, ("--paginate", "--slurp"))
            return [[], self.tags if path.startswith("tags?") else self.releases]
        if path == "git/ref/heads/main":
            return {"object": {"sha": self.main}}
        if path == "git/refs":
            self.assertIn("ref=refs/tags/v0.2.0", args)
            self.assertIn("sha=" + SHA, args)
            if self.tags:
                raise RuntimeError("422 already reserved")
            self.tags.append(dict(name="v0.2.0"))
            return {"object": {"sha": SHA}}
        if path == "git/ref/tags/v0.2.0":
            return {"object": {"sha": SHA}}
        if path.startswith("https://uploads.github.com/"):
            file = Path(args[-1])
            asset = dict(
                name=file.name,
                state="uploaded",
                digest="sha256:" + hashlib.sha256(file.read_bytes()).hexdigest(),
            )
            self.draft["assets"].append(asset)
            return asset
        if path == "releases":
            self.assertIn("draft=true", args)
            notes = Path("docs/releases/v0.2.0.md").read_text(encoding="utf-8").strip()
            self.assertIn(f"body={notes}\n\nSource commit: {SHA}", args)
            return self.draft
        self.assertEqual(path, "releases/42")
        if args:
            self.assertIn("draft=false", args)
            self.assertEqual(
                {a["name"] for a in self.draft["assets"]},
                {
                    "epsilon-engine-macos-universal",
                    "epsilon-engine-linux-x86_64",
                    "SHA256SUMS.txt",
                },
            )
            self.draft["draft"] = False
        return self.draft

    def test_review_zip_blocks_publication_before_tag_reservation(self):
        (self.directory / "EpsilonChess-v0.2.0-macOS.zip").write_bytes(b"review only")
        with self.assertRaisesRegex(SystemExit, "Unexpected assets"):
            release.publish(ENV, self.directory)
        self.assertEqual(self.calls, [])

    def test_activation(self):
        release.publish(ENV, self.directory)
        self.assertFalse(self.draft["draft"])
        self.assertEqual(self.calls.count("git/refs"), 1)

    def test_missing_notes_keep_source(self):
        with patch.object(Path, "is_file", return_value=False):
            self.assertEqual(
                release.release_body("v0.2.0", SHA), f"Source commit: {SHA}"
            )

    def test_refusals(self):
        for key, values in dict(
            GITHUB_EVENT_NAME=["push", "pull_request", "schedule", "workflow_run"],
            GITHUB_REF=["refs/tags/v0.2.0", "refs/heads/topic"],
            GITHUB_RUN_ATTEMPT=["2"],
            GITHUB_REPOSITORY=["fork/repo"],
            REQUESTED_VERSION=["", "v0.2.0", "0.2.1"],
            REQUESTED_SHA=["", SHA[:7], "b" * 40],
        ).items():
            for value in values:
                with self.subTest(key=key, value=value), self.assertRaises(SystemExit):
                    release.activate({**ENV, key: value}, "0.2.0")
        self.assertFalse(self.calls)
        self.main = "b" * 40
        with self.assertRaises(SystemExit):
            release.activate(ENV, "0.2.0")

    def test_first_release(self):
        env = {**ENV, "REQUESTED_VERSION": "0.1.0"}
        self.assertEqual(release.activate(env, "0.1.0"), SHA)
        for name in ("v0.1.0", "v0.1.0+build." + "b" * 40):
            self.tags[:] = [dict(name=name)]
            with self.assertRaises(SystemExit):
                release.activate(env, "0.1.0")

    def test_duplicates(self):
        for tag in ("v1.12.0", "v1.1.1"):
            with self.assertRaises(SystemExit):
                release.check_unused(tag)
        for tag in ("v0.2.0", "v0.2.0+build." + "b" * 40):
            for records, key in ((self.tags, "name"), (self.releases, "tag_name")):
                records.append({key: tag})
                with self.assertRaises(SystemExit):
                    release.activate(ENV, "0.2.0")
                records.clear()
        self.tags.append(dict(name="v0.2.10"))
        release.check_unused("v0.2.1")
        self.assertNotIn("git/refs", self.calls)

    def test_race_and_partial(self):
        self.tags.append(dict(name="v0.2.0"))
        with patch.object(release, "check_unused"), self.assertRaises(RuntimeError):
            release.publish(ENV, self.directory)
        self.assertNotIn("releases", self.calls)
        with self.assertRaises(SystemExit):
            release.activate(ENV, "0.2.0")

    def test_lookup_failure(self):
        for error in (RuntimeError("403"), [], [None]):
            with patch.object(
                release, "api", side_effect=[{"object": {"sha": SHA}}, [[]], error]
            ) as api:
                with self.assertRaises((RuntimeError, SystemExit)):
                    release.publish(ENV, self.directory)
                self.assertEqual(api.call_count, 3)
            (self.directory / "SHA256SUMS.txt").unlink()

    def test_main_moves_after_upload(self):
        def moved(path, *args):
            if path == "git/ref/tags/v0.2.0":
                self.main = "b" * 40
            return self.api(path, *args)

        with patch.object(release, "api", moved), self.assertRaises(SystemExit):
            release.publish(ENV, self.directory)
        self.assertTrue(self.draft["draft"])

    def test_corrupt_upload(self):
        def corrupt(path, *args):
            result = self.api(path, *args)
            if path.startswith("https://"):
                result["digest"] = "wrong"
            return result

        with patch.object(release, "api", corrupt), self.assertRaises(SystemExit):
            release.publish(ENV, self.directory)
        self.assertTrue(self.draft["draft"])
        with self.assertRaises(SystemExit):
            release.activate(ENV, "0.2.0")

    def test_main_moves_during_build_before_reservation(self):
        release.activate(ENV, "0.2.0")
        self.main = "b" * 40
        with self.assertRaisesRegex(SystemExit, "main moved"):
            release.publish(ENV, self.directory)
        self.assertNotIn("git/refs", self.calls)
        self.assertNotIn("releases", self.calls)

    def test_unverified_build_never_reaches_reservation(self):
        env = dict(ENV, BUILD_PINS="{}")
        with patch.object(
            release.release_artifacts, "restore", side_effect=SystemExit("invalid")
        ):
            with self.assertRaisesRegex(SystemExit, "invalid"):
                release.publish_build(env, self.directory)
        self.assertNotIn("git/refs", self.calls)
        self.assertNotIn("releases", self.calls)

    def test_verified_build_publishes_only_after_restoring_pinned_inputs(self):
        env = dict(ENV, BUILD_PINS='{"run_id": 100}')
        with patch.object(release.release_artifacts, "restore") as restore:
            release.publish_build(env, self.directory)
            restore.assert_called_once_with(
                release.api, release.REPO, SHA, "0.2.0", {"run_id": 100}, self.directory
            )
        self.assertFalse(self.draft["draft"])
        self.assertEqual(self.calls.count("git/refs"), 1)

    def test_workflow(self):
        path = Path(".github/workflows/release.yml")
        workflow = yaml.load(path.read_text(), Loader=yaml.BaseLoader)
        self.assertEqual(set(workflow["on"]), {"workflow_dispatch"})
        inputs = workflow["on"]["workflow_dispatch"]["inputs"]
        self.assertEqual(set(inputs), {"version", "sha"})
        for key in inputs:
            self.assertEqual(inputs[key]["required"], "true")
            self.assertEqual(inputs[key]["type"], "string")
        self.assertEqual(
            workflow["permissions"], {"contents": "read", "actions": "read"}
        )
        self.assertEqual(set(workflow["jobs"]), {"version", "publish-assets"})
        for job in workflow["jobs"].values():
            self.assertEqual(
                job["if"],
                "github.event_name == 'workflow_dispatch' && "
                "github.ref == 'refs/heads/main' && github.run_attempt == '1' && "
                "github.repository == 'epsilon-records/epsilon-chess'",
            )
            checkout = job["steps"][0]
            self.assertEqual(
                checkout["with"],
                {"ref": "${{ github.sha }}", "persist-credentials": "false"},
            )
            self.assertEqual(
                [s["uses"] for s in job["steps"] if "uses" in s],
                ["actions/checkout@v4"],
            )
        self.assertNotIn("permissions", workflow["jobs"]["version"])
        publish = workflow["jobs"]["publish-assets"]
        self.assertEqual(
            publish["permissions"], {"contents": "write", "actions": "read"}
        )
        self.assertEqual(publish["needs"], "version")
        self.assertEqual(
            publish["steps"][-1]["env"]["BUILD_PINS"],
            "${{ needs.version.outputs.pins }}",
        )
        self.assertIn("needs.version.outputs.version", publish["concurrency"]["group"])
        for lock in (workflow["concurrency"], publish["concurrency"]):
            self.assertEqual(lock["queue"], "max")
            self.assertEqual(lock["cancel-in-progress"], "false")
        self.assertNotRegex(
            path.read_text(),
            r"cargo |swift |bundle-app|actions/cache|download-artifact",
        )


if __name__ == "__main__":
    unittest.main()
