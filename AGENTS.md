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
