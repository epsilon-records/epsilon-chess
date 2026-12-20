"""Offline matrix and artifact tests. No network, builds or release writes."""
from contextlib import chdir
import hashlib
import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import zipfile

import yaml

import ci_paths
import release_artifacts as builds
from release import REPO

SHA = "a" * 40
VERSION = "0.2.6"
PUSH = dict(GITHUB_REPOSITORY=REPO, GITHUB_EVENT_NAME="push", GITHUB_REF="refs/heads/main",
            GITHUB_SHA=SHA, GITHUB_RUN_ID="100", GITHUB_RUN_ATTEMPT="1")


def workflow(name):
    return yaml.load(Path(f".github/workflows/{name}.yml").read_text(), Loader=yaml.BaseLoader)


class Routing(unittest.TestCase):
    def test_matrix(self):
        for paths, result in [
            (["public/index.html", "docs/screenshots/macos-main.png"], (False, False, False)),
            (["README.md", "scripts/check-site.mjs", "netlify.toml"], (False, False, False)),
            (["engine/src/search.rs", "engine/tests/search.rs"], (False, True, False)),
            (["public/a", "engine/data/book.txt"], (False, True, False)),
            (["Sources/EpsilonChessApp/A.swift", "Resources/AppIcon.png"], (True, False, True)),
            (["Sources/EpsilonChessApp/PlayHeader.swift"], (True, False, False)),
            (["Sources/EpsilonChessApp/EngineMatchView.swift"], (True, False, True)),
            (["Resources/AppIcon.png", "engine/src/search.rs"], (True, True, True)),
            (["Tests/ChessCoreTests/test.swift"], (True, False, True)),
            (["Sources/a.swift", "engine/src/rules.rs"], (True, True, True)),
            (["engine/src/ffi.rs"], (True, True, True)), (["engine/include/epsilon_engine.h"], (True, True, True)),
            (["engine/build.rs"], (True, True, True)), (["engine/Cargo.lock"], (True, True, True)),
            (["Package.swift"], (True, True, True)), (["Package.resolved"], (True, True, True)),
            (["docs/releases/v0.2.6.md"], (True, True, True)), (["scripts/release.py"], (True, True, True)),
            ([".github/workflows/build.yml"], (True, True, True)), (["unknown"], (True, True, True)),
            ([], (True, True, True)),
        ]:
            with self.subTest(paths=paths):
                self.assertEqual(ci_paths.classify(paths), result)

    def test_base_missing_or_changed_and_all_non_pr_events_run_full(self):
        for event in ("push", "workflow_dispatch", "schedule", "pull_request"):
            self.assertEqual(ci_paths.plan(event, None), (True, True, True))
        with patch("subprocess.check_output", return_value="b" * 40):
            self.assertEqual(ci_paths.plan("pull_request", SHA), (True, True, True))
        with patch("subprocess.check_output", side_effect=[SHA, b"public/a\0engine/src/ffi.rs\0"]) as git:
            self.assertEqual(ci_paths.plan("pull_request", SHA), (True, True, True))
            self.assertIn("--no-renames", git.call_args.args[0])

    def test_one_mac_and_no_writer(self):
        build = workflow("build")
        self.assertEqual(build["on"]["push"], {"branches": ["main"]})
        self.assertIn("schedule", build["on"])
        self.assertEqual(build["jobs"]["macos"]["uses"], "./.github/workflows/macos-swift-validation.yml")
        self.assertEqual(build["jobs"]["test"]["uses"], "./.github/workflows/engine.yml")
        self.assertEqual(set(workflow("screenshots")["on"]), {"workflow_dispatch"})
        for name in ("build", "macos-swift-validation", "screenshots", "engine"):
            self.assertEqual(workflow(name)["permissions"], {"contents": "read"})
        for name in ("macos-swift-validation", "engine"):
            config = workflow(name)
            self.assertEqual(set(config["on"]), {"workflow_call", "workflow_dispatch"})
            steps = next(iter(config["jobs"].values()))["steps"]
            cache, = [s for s in steps if "cache" in s.get("uses", "")]
            self.assertEqual(cache["if"], "github.event_name == 'pull_request'")
            self.assertIn("github.event_name == 'push'", steps[-2]["if"])
            self.assertEqual(steps[-1]["if"], "steps.stage.outcome == 'success'")
        capture = Path("scripts/capture-screenshots.sh").read_text()
        self.assertNotRegex(capture, "build-engine|bundle-app|git push")
        mac = Path(".github/workflows/macos-swift-validation.yml").read_text()
        self.assertEqual(mac.count("scripts/bundle-app.sh"), 1)
        for check in ("RealMatchTests", "check-review-accessibility", "EPSILON_CAPTURE_TALL",
                      "EPSILON_CAPTURE_VIEW=cinematic", "check-swiftui-mac", "verify-mac-zip"):
            self.assertIn(check, mac)

    def test_automatic_workflows_and_benchmarks(self):
        for path in Path(".github/workflows").glob("*.yml"):
            config = workflow(path.stem)
            if set(config["on"]) & {"pull_request", "push"}:
                policy = config["concurrency"]
                self.assertIn("github.workflow", policy["group"])
                self.assertIn("github.event.pull_request.number", policy["group"])
                self.assertIn("github.event_name == 'push'", policy["cancel-in-progress"])
                self.assertIn("github.event_name == 'pull_request'", policy["cancel-in-progress"])
        elo = workflow("elo")["on"]
        self.assertIn("engine/**", elo["push"]["paths"])
        self.assertIn("engine/**", elo["pull_request"]["paths"])
        self.assertTrue(elo["schedule"][0]["cron"].endswith("* * *"))
        self.assertIn("workflow_dispatch", elo)


class Provenance(unittest.TestCase):
    def setUp(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(chdir(root))
        self.output = root / "restored"
        self.run = dict(id=100, workflow_id=7, path=builds.WORKFLOW, event="push",
                        repository=dict(id=42, full_name=REPO), head_repository=dict(id=42, full_name=REPO),
                        head_branch="main", head_sha=SHA, run_attempt=1, status="completed", conclusion="success")
        self.runs = dict(total_count=1, workflow_runs=[self.run])
        self.artifacts = dict(total_count=2, artifacts=[])
        self.payloads = {}
        self.enterContext(patch("subprocess.check_output", return_value=SHA))
        self.enterContext(patch.object(builds, "download", side_effect=lambda repo, i: self.payloads[i]))
        for i, platform in enumerate(builds.PLATFORMS, 1):
            for file in builds.files(platform, VERSION).values():
                file.parent.mkdir(exist_ok=True)
                file.write_bytes(file.name.encode())
            directory = root / platform
            builds.stage(PUSH, REPO, VERSION, platform, directory)
            self.artifacts["artifacts"].append(dict(
                id=i, name=f"release-{platform}-{SHA}", expired=False,
                workflow_run=dict(id=100, head_branch="main", head_sha=SHA,
                                  repository_id=42, head_repository_id=42)))
            self.pack(i, {p.name: p.read_bytes() for p in directory.iterdir()})

    def pack(self, i, entries):
        data = io.BytesIO()
        with zipfile.ZipFile(data, "w") as archive:
            for name, value in entries.items():
                archive.writestr(name, value)
        self.payloads[i] = data.getvalue()
        self.artifacts["artifacts"][i - 1].update(
            digest="sha256:" + hashlib.sha256(self.payloads[i]).hexdigest(), size_in_bytes=len(self.payloads[i]))

    def api(self, path):
        return {"actions/workflows/build.yml": dict(id=7, path=builds.WORKFLOW, state="active"),
                f"actions/workflows/7/runs?event=push&branch=main&head_sha={SHA}": self.runs,
                "actions/runs/100/artifacts?per_page=100": self.artifacts}[path]

    def select(self):
        return builds.select(self.api, REPO, SHA)

    def restore(self):
        builds.restore(self.api, REPO, SHA, VERSION, self.select(), self.output)

    def test_round_trip(self):
        self.restore()
        self.assertEqual(len(list(self.output.iterdir())), 3)
        for platform in builds.PLATFORMS:
            for name, original in builds.files(platform, VERSION).items():
                self.assertEqual((self.output / name).read_bytes(), original.read_bytes())

    def test_stage_rejects_non_main_or_stale_checkout(self):
        for key, value in dict(GITHUB_REF="refs/heads/feature", GITHUB_SHA="b" * 40,
                               GITHUB_EVENT_NAME="pull_request", GITHUB_RUN_ATTEMPT="2",
                               GITHUB_REPOSITORY="fork/repo").items():
            with self.subTest(key=key), self.assertRaises(SystemExit):
                builds.stage(dict(PUSH, **{key: value}), REPO, VERSION, "linux", self.output)

    def test_bad_run_or_artifact(self):
        artifact = self.artifacts["artifacts"][0]
        for record, changes in [
            (self.runs, dict(total_count=0, workflow_runs=[self.run, self.run])),
            (self.run, dict(workflow_id=8, event="pull_request", path="other.yml", head_branch="other",
                            head_sha="b" * 40, run_attempt=2, conclusion="failure", status="in_progress")),
            (self.run["repository"], dict(full_name="another/repo")),
            (self.run["head_repository"], dict(id=43, full_name="fork/repo")),
            (self.artifacts, dict(total_count=3, artifacts=[artifact, artifact])),
            (artifact, dict(expired=True, name="other", digest="", id=2, size_in_bytes=0)),
            (artifact["workflow_run"], dict(head_repository_id=43, repository_id=43, id=99,
                                            head_sha="b" * 40, head_branch="other")),
        ]:
            for key, value in changes.items():
                with self.subTest(key=key), patch.dict(record, {key: value}), self.assertRaises(SystemExit):
                    self.select()

    def test_changed_id_after_activation(self):
        pins = self.select()
        self.artifacts["artifacts"][0]["id"] = 99
        with self.assertRaisesRegex(SystemExit, "changed"):
            builds.restore(self.api, REPO, SHA, VERSION, pins, self.output)

    def test_bad_archive_digest(self):
        self.payloads[1] += b"changed"
        with self.assertRaisesRegex(SystemExit, "digest"):
            self.restore()

    def test_wrong_version_or_source_even_if_archive_hash_matches(self):
        entries = {p.name: p.read_bytes() for p in Path("linux").iterdir()}
        manifest = json.loads(entries["manifest.json"])
        for key, value in dict(version="0.2.5", sha="b" * 40, run_id=101, attempt=2,
                               event="pull_request", platform="macos", sha256={}).items():
            entries["manifest.json"] = json.dumps(dict(manifest, **{key: value}))
            self.pack(1, entries)
            with self.subTest(key=key), tempfile.TemporaryDirectory() as temp, self.assertRaises(SystemExit):
                builds.restore(self.api, REPO, SHA, VERSION, self.select(), Path(temp) / "out")

    def test_wrong_payload(self):
        entries = {p.name: p.read_bytes() for p in Path("linux").iterdir()}
        entries["epsilon-engine-linux-x86_64"] = b"wrong"
        self.pack(1, entries)
        with self.assertRaisesRegex(SystemExit, "checksum"):
            self.restore()

    def test_extra_file(self):
        entries = {p.name: p.read_bytes() for p in Path("linux").iterdir()}
        self.pack(1, {**entries, "../other": b"unexpected"})
        with self.assertRaisesRegex(SystemExit, "entries"):
            self.restore()


if __name__ == "__main__":
    unittest.main()
