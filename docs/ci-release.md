# CI, screenshots and release recovery

## What runs

[Build and test](../.github/workflows/build.yml) uses GitHub-hosted Ubuntu and macOS runners. Each automatic workflow cancels older work for the same PR or main branch. Manual publication has its own queue. The scheduler and manual runs have separate groups from pushes and PRs.

| Change or event | Validation |
| --- | --- |
| Every PR | Locked engine and neural metadata, release policy, path and artifact tests, Python harnesses |
| Site or ordinary docs only | No Mac job. Website changes run the static checks and compare the two checked-in screenshots. |
| Rust internals, data or tests only | Linux release tests, audit, UCI, perft and smoke checks. Engine changes also run paired regression and the short Elo sample. |
| Swift, app resources or tests | Hosted Mac validation. Only known presentation-only edits skip the full Stockfish pair. |
| Bridge, headers, locks, package manifests, build scripts, release notes or unknown inputs | Both platforms |
| Every main push, nightly build or manual Build and test | Both platforms and full Stockfish pair. Only a first-attempt main push can supply publication artifacts. |

The classifier compares both sides of renames in the PR merge diff. An empty diff, missing base or failed comparison runs both platforms. Mixed PRs combine coverage. Even a site-only **main push** needs new validated outputs because an earlier commit cannot supply the latest SHA.

One Mac job builds the universal engine library and standalone UCI helper. Debug tests include rendering and a real Stockfish match with stop and crash checks. The job runs accessibility, menu, camera and window captures, then release tests, one production bundle, helper identity checks and startup, migration and recovery from the relocated ZIP. The bundled helper is copied from the tested universal executable before signing. **Capture app screenshots** and **macOS Swift validation** use the same path for manual runs.

Download `macos-main` and `macos-game-window` from the build. Captures only upload artifacts. To refresh the website, review the image and submit the same PNG at `docs/screenshots/macos-main.png` and `public/images/macos-main.png` in a separate PR. No workflow pushes those files.

PR caches are scoped to the PR number, OS, architecture, toolchains, runner image, build flags, workflow and script trees, manifests and locks. Rust products include the engine tree. Swift products also include Swift sources, resources, tests and package configuration. The build commands still run on cache hits. Trusted pushes, scheduled builds and publication never use these caches.

## Rollout

- Review changes to CI, build scripts and the publisher before merging to main. Protect main against unreviewed changes and restrict workflow and release permissions to authorized maintainers. The trust boundary is reviewed main and GitHub Actions.
- Check for old screenshot writers and old release dispatches. Let them finish or have an authorized maintainer stop them before choosing a release SHA. Old runs retain their original code and permissions.
- Check branch rules for old workflow names before switching. Reusable jobs can appear as `macos / macos-build-and-test` and `test / test`. Use the actual check names from this PR. Keep required validation equivalent. Ensure hosted runners, local reusable workflows, checkout, setup-python, cache and upload-artifact are allowed. The release needs Actions read access, and only its publication job needs contents write access including tag creation.
- Verify that the final main push runs both platforms, that the uploads exist and that no release runs automatically. Every merge changes the SHA. A PR preview, scheduled job, manual build or previous push cannot substitute.

## Publishing and recovery

Follow the [manual steps](../README.md#publishing-a-release). `release.yml` accepts only `version` and `sha`. Activation resolves the repository's build workflow ID and requires one successful first-attempt main push for the exact SHA from this same repository. It pins the run ID, the two immutable artifact IDs and their server SHA-256 digests. The archives are named `release-linux-<sha>` and `release-macos-<sha>` with 30-day requested retention.

The publisher rechecks those pins, downloads by ID and verifies each archive digest, expected filenames, build manifest, origin, version and individual payload hashes. It never runs those files. It checks main and inventory again before creating the tag, then verifies draft uploads, the tag and main before promotion. Keep other writers paused through completion because the final check and promotion are separate API requests.

- Missing, expired, failed, canceled, rerun or inconsistent build evidence blocks publication. Investigate first. A new reviewed main commit must produce a clean successful push if the old build is ineligible.
- If the publisher failed, inspect remote tags, drafts and releases and resolve any lookup errors. Only when no reservation or ambiguous write exists may an operator authorize a fresh dispatch for an eligible main commit.
- A tag alone, failed upload after reservation, draft or ambiguous write consumes the version. Preserve existing state, review a new patch and repeat validation. Never delete or retarget tags, overwrite releases or rerun a publisher.

## Offline validation

Use Python 3.11+ with PyYAML from the repository root.

```sh
python3 -B scripts/test_release.py
python3 -B scripts/test_ci.py
python3 -B -m unittest discover -s scripts/tests
```

GitHub supports [queued concurrency](https://docs.github.com/en/actions/reference/workflows-and-actions/workflow-syntax#concurrency). actionlint 1.7.12 does not recognize `queue: max`. With that version, lint other workflows normally and allow only that diagnostic on `release.yml`. The offline policy tests require both publication locks to queue and forbid cancellation.
