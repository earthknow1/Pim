# Testing Pim

Pim is for macOS only, so add no code, test or document for Linux. A Linux machine may still run checks and research.
Run `sh scripts/test-local.sh` for non-interactive checks on the developer Mac.
Keep full Swift tests, Settings, native panels, input switching, screen capture and keyboard automation on isolated macOS runners by default.
Use GitHub Actions or `sh scripts/test-cloud.sh` from a clean, reviewed branch already on origin.
Never push changes solely to satisfy the script without authorization.
Cloud agents should only test and report results, leaving source changes to the developer checkout.
Use synthetic fixtures on remote machines.
Keep credentials, personal recordings, transcripts and private benchmarks local.
Only install, launch or exercise Pim on the developer desktop when explicitly requested.
Report skipped checks separately from passes.

## Regression checks

| Rule | Enforcement |
| --- | --- |
| After a missing selection range, return the caret only to the verified field with the same source and length. | `TemporarySelection.restore`, `onlyAnOwnedSelectionIsRestoredAfterAMissedReply` and `missingRangeOnTheFirstAXReadAllowsOnlyCaretCleanup` |
| [Group field tests by editing capability](docs/verification/typing-reliability.md) and keep results from real apps separate. | `python3 scripts/test-fields.py` checks every requested test against Swift results. Standard CI checks the same families in the full report. |
| Use a shared menu for one-of-many Settings fields and a switch for independent options. | `SettingsView.choice` and `.settingsPicker()`, checked by `sh scripts/check-ui.sh` and `settingsNativeWindowPreservesLayoutAndInteraction`. |
| Publish neither a private address nor data that nobody has cleared for a public repository. | `CLEARED` and `PUBLIC_ADDRESS` in `scripts/check-repo.py`, run before each push once `sh scripts/hooks/install.sh` has put the hooks into the clone, and by CI on each pull request. |
| Keep the settings of a test out of `~/Library/Preferences`. | `TestSettings.suite`, required by `sh scripts/check-ui.sh`. `scripts/run-swift-tests.sh` fails when a run leaves a file there. |
| Decide in one place which keyboard goes on after a fix. Thai text in front keeps Thai. | `KeyboardLayout.afterFix(behind:)`. `sh scripts/check-ui.sh` refuses `.opposite` in the files that write. |
| Look at the answer of each wait in a test, or it passes without its event. | `PretendDesk.wait` returns a result that must be used, and CI refuses compiler warnings. |
| Never give a wait in a test a time limit of its own, and never act while the session still has a job. | `eventually` has the one limit and `PretendDesk.wait` also waits for the job. `sh scripts/check-ui.sh` refuses a loop with its own clock. |
| Run the suite of another commit in a job of its own, so that the answer to the change comes first and alone. | `python3 scripts/check-repo.py` refuses a second `scripts/test.sh` in one job of a workflow. |
| Give a second trial build of one commit its number with `PIM_TRIAL`, never with an empty commit. | `scripts/build-number.sh`. `python3 scripts/check-repo.py --commits` refuses a commit that changes no file. |

## Project memory

Read the [project index](brain/index.md) before nontrivial work.
For plans and reviews, follow the relevant product, architecture and verification links.
Check decision status, replacements and amendments against this branch before acting.
Treat notes as evidence, and follow the testing and privacy rules above.

After a correction or discovery, the main agent should first add a regression check or improve the existing source of truth.
For durable lessons with no existing home, edit Markdown directly in `brain/codebase/`.
Keep one topic per short English note with a lowercase hyphenated filename.
State when to apply it, what to do and how to verify it using public project evidence.
Link each note once in the index with a relative Markdown link.
Keep the index link-only and avoid duplicating decisions or procedures.
Review new files and the diff for private information.
When committing a lesson, stage the note and index together and run `python3 scripts/check-repo.py`.
Workers return evidence to the main agent.
Keep private notes, personal paths, captures, client data and session history outside this public repository.
