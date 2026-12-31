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
