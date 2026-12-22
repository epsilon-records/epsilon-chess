# CI, screenshots and release recovery

## What runs

[Build and test](../.github/workflows/build.yml) listens for pushes to main so that release artifacts retain their exact push provenance. A read-only job checks that the head SHA matches a pull request merged into main. Direct pushes only run that check. Opening or updating a PR starts no Actions workflows. Manual builds remain available for targeted validation.

| Event or daily time (UTC) | Work |
| --- | --- |
| Merge into main | Check release policy and locks, build and smoke-test both engines, audit the classical binary, verify the review-only Mac ZIP, and stage only the two standalone engines for publication. Check the website when its inputs change. |
| 00:13 | Mistake Replay and neural pilot tests |
| 01:41 | Rust and Swift tests, perft and speed, harness tests, Stockfish pair, recovery, accessibility and screenshot checks |
| 02:17 | Full Elo gauntlet |
| 05:37 | Paired strength comparison against the parent of the latest first-parent change to engine sources or data |

Scheduled jobs and manual runs have separate concurrency groups. Only the successful first attempt of the exact main push can supply publication artifacts. Scheduled results are independent of release eligibility. Manual publication retains its own queue.

Download `macos-main` and `macos-game-window` from **Nightly regression tests** or **Capture app screenshots**. Review the image and submit the same PNG at `docs/screenshots/macos-main.png` and `public/images/macos-main.png` in a separate PR. No workflow pushes those files.

## Rollout

- Review changes to CI, build scripts and the publisher before merging to main. Protect main against unreviewed changes and restrict workflow and release permissions to authorized maintainers. The trust boundary is reviewed main and GitHub Actions.
- Check for old screenshot writers and old release dispatches. Let them finish or have an authorized maintainer stop them before choosing a release SHA. Old runs retain their original code and permissions.
- Check branch rules for old workflow names before switching. Reusable jobs can appear as `macos / macos-build-and-test` and `test / test`. Do not require post-merge jobs as pre-merge checks. Ensure hosted runners, local reusable workflows, checkout, setup-python and upload-artifact are allowed. The release needs Actions read access, and only its publication job needs contents write access including tag creation.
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
