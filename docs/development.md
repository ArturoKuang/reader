# Developing Reader in parallel worktrees

Run `./reader` at the repo root with Python 3.9 or newer. SwiftPM, Xcode, the app driver and Node socket tests need an unsandboxed Mac shell. Use a separate Git worktree per session.

## Start a change

1. Run `./reader setup` on a new checkout. It reuses the CI dependency installer, prepares the Python validator and mobile packages, runs Core, Sync and corpus tests and builds the Debug test host. Use `--no-warm` for dependencies alone. A changed mobile lockfile or Node major version triggers a fresh npm install.
2. Run `./reader doctor --fetch highlights` to check prerequisites, refresh the local main reference and see other worktrees editing the same source or test paths. Without `--fetch`, the comparison is offline. A reported overlap means two branches touch a file. Compare their hunks before choosing where to edit. Inactive worktrees may still contain changes.
3. Use `./reader describe` to list features and `./reader describe highlights` for JSON with paths, test selectors, entry points and the behavior to preserve. The registry in `Scripts/dev/features.json` is checked by lint.
4. Iterate with `./reader test highlights`. Use `./reader verify highlights` for integration coverage. Focused testing does not replace the PR checks.

## Verification

| Command suffix after `./reader verify` | Behavior checked |
| --- | --- |
| `highlights` | Hosted PDF and web margin tests plus an isolated yellow highlight, save, sidecar and book hash |
| `marks` | Isolated local mark, save, sidecar and book hash |
| `storage`, `vault` | Damaged anchors, external edits and vault transitions in hosted tests |
| `navigation`, `markdown` | Pinch, split panes, restore, repeated quotes and live reload |
| `ai` | Hosted conversations, focus, lookup, diagnostics and notes with fake transports |
| `tts`, `audiobooks` | System voice, seeking, synchronization, fallback and pause |
| `mermaid`, `lightbox` | Offline diagrams, error fallback and image interactions in the test host |
| `sync` | Spec validation and a two-client test against a local fake server |
| `mobile` | TypeScript, Node, Jest and ESLint. Device checks are separate. |

The app commands use one worktree-local DerivedData directory. An incremental build runs before targeted tests. The PR runner passes the products of its successful build to the hosted suite. Avoid concurrent writers to this directory. To drive other UI paths use the [verification map](../.claude/skills/verify/features/README.md).

CLI logs are under `build/reader-check/<timestamp>-<pid>/`. Run `python3 Scripts/ci/render-summary.py <log-directory>` for the check summary and per-operation corpus times. Times summed across workers can exceed elapsed time. The two interactive journeys keep screenshots, state and saved files in `.verify-evidence/<run-id>/`, even after cleanup.

## Finish a change

Use `./reader check --plan` to inspect the PR selection and `./reader check` to run it. The CLI follows the CI Release guard selection in `plan.json`. For an unconditional Release build and guard use `Scripts/check.sh app`. Commit only your intended changes. Run `./reader finish --dry-run` for offline branch and clean-tree checks. Run `./reader finish` to publish and **merge into main**. Production Mac changes trigger release. Supply `--title` and `--body` to customize a new PR.

Finish fetches origin, requires a clean non-main branch based on current main, checks the committed change locally, pushes that commit without force, and creates or reuses the branch's open PR. It waits up to 30 minutes for the Checks job, other reported statuses, reviews and GitHub merge readiness. It pins the head SHA for the merge. A failed check, changed revision or stale base stops the operation. Review the changes, integrate current main as needed and run finish again. No checks or reviews are bypassed.

## Measure improvements

`./reader bench` lists ten tasks by historical PR number. For a quick test-route baseline use `./reader bench --run all --label before`. For current integration routes use `./reader bench --verify all --label before`. Substitute a PR number for `all` to run one task. Repeat with a new label after each change, using the same machine and cache state. `./reader bench --report` groups results by label, measurement type and task. Raw results live in `build/bench/results.jsonl`.

To measure agent productivity, replay each task in a fresh worktree based on the merge commit's first parent. Supply the task description without the solution and apply the workflow tooling being compared. Keep the model, tool budget, machine and starting cache conditions fixed. Run the applicable acceptance tests against the completed change in an isolated checkout. Do not publish replay branches. Measure elapsed time from assignment through verification. Collect token and tool counts from the session, count human interventions, record whether the first CI-equivalent run passed, and count regressions found in review. Include unsuccessful trials when reporting the completion rate.

Import observed outcomes using `./reader bench --record outcomes.json --label before`. Use a JSON array with one object per session. The following values illustrate the format only.

```json
[{"task":"89","seconds":300,"tokens":12000,"tool_calls":32,"interventions":1,"regressions":0,"first_ci_pass":1}]
```

Compare like tasks across labels and inspect failures before interpreting timing changes. Test-route times measure command latency only. Estimating an end-to-end multiplier needs actual session records.
