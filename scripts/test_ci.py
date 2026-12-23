"""Offline matrix and artifact tests. No network, builds or release writes."""

import hashlib
import io
import json
import os
import subprocess
import tempfile
import unittest
import zipfile
from contextlib import chdir
from pathlib import Path
from unittest.mock import patch

import release_artifacts as builds
import yaml
from release import REPO

SHA = "a" * 40
VERSION = "0.2.6"
PUSH = dict(
    GITHUB_REPOSITORY=REPO,
    GITHUB_EVENT_NAME="push",
    GITHUB_REF="refs/heads/main",
    GITHUB_SHA=SHA,
    GITHUB_RUN_ID="100",
    GITHUB_RUN_ATTEMPT="1",
)


def workflow(name):
    return yaml.load(
        Path(f".github/workflows/{name}.yml").read_text(), Loader=yaml.BaseLoader
    )


class Routing(unittest.TestCase):
    def test_merge_filter(self):
        build = workflow("build")
        jobs = build["jobs"]
        self.assertEqual(jobs["version"]["needs"], "merge")
        self.assertEqual(
            jobs["version"]["if"], "needs.merge.outputs.eligible == 'true'"
        )
        for job in ("test", "macos", "website"):
            self.assertEqual(jobs[job]["needs"], "version")
        script = jobs["merge"]["steps"][0]["run"]
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "output"
            for event, result, eligible in [
                ("push", SHA, True),
                ("push", "", False),
                ("push", "b" * 40, False),
                ("workflow_dispatch", "", True),
            ]:
                with self.subTest(event=event, result=result):
                    out.write_text("")
                    env = dict(
                        os.environ,
                        GITHUB_EVENT_NAME=event,
                        GITHUB_SHA=SHA,
                        GITHUB_REPOSITORY=REPO,
                        GITHUB_OUTPUT=str(out),
                        GITHUB_STEP_SUMMARY=os.devnull,
                        MATCHES=result,
                    )
                    subprocess.run(
                        [
                            "bash",
                            "-c",
                            'gh() { echo "$MATCHES"; }; sleep() { :; };\n' + script,
                        ],
                        check=True,
                        env=env,
                    )
                    self.assertEqual("eligible=true" in out.read_text(), eligible)

    def test_one_mac_and_no_writer(self):
        build = workflow("build")
        self.assertEqual(build["on"]["push"], {"branches": ["main"]})
        self.assertEqual(set(build["on"]), {"push", "workflow_dispatch"})
        self.assertEqual(
            build["jobs"]["macos"]["uses"],
            "./.github/workflows/macos-swift-validation.yml",
        )
        self.assertEqual(
            build["jobs"]["test"]["uses"], "./.github/workflows/engine.yml"
        )
        self.assertEqual(set(workflow("screenshots")["on"]), {"workflow_dispatch"})
        for name in ("build", "macos-swift-validation", "screenshots", "engine"):
            self.assertEqual(workflow(name)["permissions"], {"contents": "read"})
        for name in ("macos-swift-validation", "engine"):
            config = workflow(name)
            self.assertEqual(set(config["on"]), {"workflow_call", "workflow_dispatch"})
            steps = next(iter(config["jobs"].values()))["steps"]
            self.assertFalse(any("cache" in step.get("uses", "") for step in steps))
            self.assertIn("github.event_name == 'push'", steps[-2]["if"])
            self.assertEqual(steps[-1]["if"], "steps.stage.outcome == 'success'")
        capture = Path("scripts/capture-screenshots.sh").read_text()
        self.assertNotRegex(capture, "build-engine|bundle-app|git push")
        mac = Path(".github/workflows/macos-swift-validation.yml").read_text()
        self.assertEqual(mac.count("scripts/bundle-app.sh"), 1)
        for check in (
            "RealMatchTests",
            "check-review-accessibility",
            "EPSILON_CAPTURE_TALL",
            "EPSILON_CAPTURE_VIEW=cinematic",
            "check-swiftui-mac",
            "verify-mac-zip",
        ):
            self.assertIn(check, mac)

    def test_automatic_workflows_and_benchmarks(self):
        for path in Path(".github/workflows").glob("*.yml"):
            triggers = set(workflow(path.stem)["on"])
            allowed = {"workflow_dispatch", "workflow_call", "schedule"}
            if path.stem == "build":
                allowed.add("push")
            if path.stem == "lint":
                allowed.update({"push", "pull_request"})
            self.assertFalse(triggers - allowed, path)
        for name in ("elo", "regression", "training", "nightly"):
            self.assertEqual(
                set(workflow(name)["on"]), {"schedule", "workflow_dispatch"}
            )
        for name in ("macos-swift-validation", "engine"):
            self.assertIn(
                f"./.github/workflows/{name}.yml",
                [job.get("uses") for job in workflow("nightly")["jobs"].values()],
            )
            steps = next(iter(workflow(name)["jobs"].values()))["steps"]
            for step in steps:
                command = step.get("run", "")
                if any(
                    x in command
                    for x in (
                        "swift test",
                        "cargo test",
                        "bench 6",
                        "capture-",
                        "check-review-accessibility",
                        "check-swiftui-mac",
                    )
                ):
                    self.assertEqual(
                        step.get("if"), "github.event_name != 'push'", command
                    )
        regression = workflow("regression")["jobs"]["compare"]["steps"]
        (resolve,) = [
            step["run"] for step in regression if step.get("name") == "Resolve baseline"
        ]
        self.assertIn("--first-parent", resolve)
        self.assertIn("$change^1", resolve)

    def test_lint_workflow_is_path_filtered_and_cancels_stale_runs(self):
        lint = workflow("lint")
        self.assertEqual(lint["permissions"], {"contents": "read"})
        self.assertEqual(set(lint["on"]), {"push", "pull_request", "workflow_dispatch"})
        self.assertEqual(lint["on"]["push"]["branches"], ["main"])
        self.assertEqual(
            lint["on"]["push"]["paths"], lint["on"]["pull_request"]["paths"]
        )
        self.assertIn("**/*.rs", lint["on"]["push"]["paths"])
        self.assertIn("**/*.mjs", lint["on"]["push"]["paths"])
        self.assertEqual(lint["concurrency"]["cancel-in-progress"], "true")
        steps = lint["jobs"]["lint"]["steps"]
        self.assertTrue(
            any(step.get("uses", "").startswith("actions/cache@") for step in steps)
        )
        self.assertTrue(
            any(
                step.get("uses", "").startswith("actions/setup-node@") for step in steps
            )
        )
        self.assertTrue(any(step.get("run") == "npm run check" for step in steps))


class Provenance(unittest.TestCase):
    def setUp(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(chdir(root))
        self.output = root / "restored"
        self.run = dict(
            id=100,
            workflow_id=7,
            path=builds.WORKFLOW,
            event="push",
            repository=dict(id=42, full_name=REPO),
            head_repository=dict(id=42, full_name=REPO),
            head_branch="main",
            head_sha=SHA,
            run_attempt=1,
            status="completed",
            conclusion="success",
        )
        self.runs = dict(total_count=1, workflow_runs=[self.run])
        self.artifacts = dict(total_count=2, artifacts=[])
        self.payloads = {}
        self.enterContext(patch("subprocess.check_output", return_value=SHA))
        self.enterContext(
            patch.object(
                builds, "download", side_effect=lambda repo, i: self.payloads[i]
            )
        )
        for i, platform in enumerate(builds.PLATFORMS, 1):
            for file in builds.files(platform, VERSION).values():
                file.parent.mkdir(exist_ok=True)
                file.write_bytes(file.name.encode())
            directory = root / platform
            builds.stage(PUSH, REPO, VERSION, platform, directory)
            self.artifacts["artifacts"].append(
                dict(
                    id=i,
                    name=f"release-{platform}-{SHA}",
                    expired=False,
                    workflow_run=dict(
                        id=100,
                        head_branch="main",
                        head_sha=SHA,
                        repository_id=42,
                        head_repository_id=42,
                    ),
                )
            )
            self.pack(i, {p.name: p.read_bytes() for p in directory.iterdir()})

    def pack(self, i, entries):
        data = io.BytesIO()
        with zipfile.ZipFile(data, "w") as archive:
            for name, value in entries.items():
                archive.writestr(name, value)
        self.payloads[i] = data.getvalue()
        self.artifacts["artifacts"][i - 1].update(
            digest="sha256:" + hashlib.sha256(self.payloads[i]).hexdigest(),
            size_in_bytes=len(self.payloads[i]),
        )

    def api(self, path):
        return {
            "actions/workflows/build.yml": dict(
                id=7, path=builds.WORKFLOW, state="active"
            ),
            f"actions/workflows/7/runs?event=push&branch=main&head_sha={SHA}": self.runs,
            "actions/runs/100/artifacts?per_page=100": self.artifacts,
        }[path]

    def select(self):
        return builds.select(self.api, REPO, SHA)

    def restore(self):
        builds.restore(self.api, REPO, SHA, VERSION, self.select(), self.output)

    def test_round_trip(self):
        self.restore()
        self.assertEqual(
            {p.name for p in self.output.iterdir()},
            {"epsilon-engine-macos-universal", "epsilon-engine-linux-x86_64"},
        )
        for platform in builds.PLATFORMS:
            for name, original in builds.files(platform, VERSION).items():
                self.assertEqual(
                    (self.output / name).read_bytes(), original.read_bytes()
                )

    def test_review_zip_rejected_even_with_matching_archive_digest(self):
        with zipfile.ZipFile(io.BytesIO(self.payloads[2])) as package:
            entries = {name: package.read(name) for name in package.namelist()}
        self.assertEqual(
            set(entries), {"epsilon-engine-macos-universal", "manifest.json"}
        )
        entries[f"EpsilonChess-v{VERSION}-macOS.zip"] = b"review only"
        self.pack(2, entries)
        with self.assertRaisesRegex(SystemExit, "Unexpected"):
            self.restore()

    def test_stage_rejects_non_main_or_stale_checkout(self):
        for key, value in dict(
            GITHUB_REF="refs/heads/feature",
            GITHUB_SHA="b" * 40,
            GITHUB_EVENT_NAME="pull_request",
            GITHUB_RUN_ATTEMPT="2",
            GITHUB_REPOSITORY="fork/repo",
        ).items():
            with self.subTest(key=key), self.assertRaises(SystemExit):
                builds.stage(
                    dict(PUSH, **{key: value}), REPO, VERSION, "linux", self.output
                )

    def test_bad_run_or_artifact(self):
        artifact = self.artifacts["artifacts"][0]
        for record, changes in [
            (self.runs, dict(total_count=0, workflow_runs=[self.run, self.run])),
            (
                self.run,
                dict(
                    workflow_id=8,
                    event="pull_request",
                    path="other.yml",
                    head_branch="other",
                    head_sha="b" * 40,
                    run_attempt=2,
                    conclusion="failure",
                    status="in_progress",
                ),
            ),
            (self.run["repository"], dict(full_name="another/repo")),
            (self.run["head_repository"], dict(id=43, full_name="fork/repo")),
            (self.artifacts, dict(total_count=3, artifacts=[artifact, artifact])),
            (
                artifact,
                dict(expired=True, name="other", digest="", id=2, size_in_bytes=0),
            ),
            (
                artifact["workflow_run"],
                dict(
                    head_repository_id=43,
                    repository_id=43,
                    id=99,
                    head_sha="b" * 40,
                    head_branch="other",
                ),
            ),
        ]:
            for key, value in changes.items():
                with (
                    self.subTest(key=key),
                    patch.dict(record, {key: value}),
                    self.assertRaises(SystemExit),
                ):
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
        for key, value in dict(
            version="0.2.5",
            sha="b" * 40,
            run_id=101,
            attempt=2,
            event="pull_request",
            platform="macos",
            sha256={},
        ).items():
            entries["manifest.json"] = json.dumps(dict(manifest, **{key: value}))
            self.pack(1, entries)
            with (
                self.subTest(key=key),
                tempfile.TemporaryDirectory() as temp,
                self.assertRaises(SystemExit),
            ):
                builds.restore(
                    self.api, REPO, SHA, VERSION, self.select(), Path(temp) / "out"
                )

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
