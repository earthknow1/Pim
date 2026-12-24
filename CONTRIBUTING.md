# Contributing to Pim

เขียน issue และ pull request เป็นภาษาไทยหรืออังกฤษก็ได้

Bug reports, small fixes and tests are all welcome.
For a new feature or a large change, please open an issue first, so that nobody builds something that will not be merged.

> **The licence has not been chosen.** Until the README names one, it is not settled on what terms your contribution would be used. If that matters to you, wait for the licence before sending code.

## Pick your route

| You have | You can work on | Start with |
| --- | --- | --- |
| Linux, or a Mac without Xcode | The Rust engine that converts between keyboards and decides whether a word was typed on the wrong one, plus the Python checks | [Test the engine](#test-the-engine) |
| A Mac with Xcode | Everything | [Build the app](#build-the-app) |

Get the code:

```sh
git clone https://github.com/earthknow1/Pim.git
cd Pim
```

The language models (`*.lm`) are ordinary files in the repository. You do not need Git LFS, although some messages in the scripts still mention it.

## Test the engine

You need Python 3, a C compiler and stable Rust from [rustup](https://rustup.rs) with `rustfmt` and `clippy`.
There are no crates to download.

```sh
sh scripts/test-local.sh
```

This runs the Python checks, `cargo fmt`, `clippy`, the Rust tests, the tests against the real language models, and a small C program that calls the engine the way Swift does.
On a Mac it also checks the UI rules and Swift formatting, which needs Xcode. Without Xcode, use `sh scripts/test-rust.sh` instead.
It does not open windows, launch Pim or touch your settings.
A successful run ends with `C ABI smoke passed` on Linux.

While you work, you can run the Rust part alone:

```sh
sh scripts/test-rust.sh
```

`Cargo.toml` names Rust 1.85 as the minimum, but that version is reported not to compile the code. Use current stable.

## Build the app

You need a Mac with a current Xcode (Swift 6), stable Rust from [rustup](https://rustup.rs), and CMake.
Do not use Homebrew's Rust: its standard library may require a newer macOS than 14, and the build script refuses it.

```sh
brew install cmake
ALLOW_ADHOC_SIGNING=1 sh scripts/build-app.sh
```

The result is `dist/Pim.app`.
The first build downloads the llama.cpp source and, on Apple silicon, the MLX library. Both are pinned by version and SHA-256.
To get a DMG as well, run `ALLOW_ADHOC_SIGNING=1 sh scripts/release.sh --no-install`.

**Signing.** With `ALLOW_ADHOC_SIGNING=1`, macOS treats every build as a different app, and you have to grant Accessibility again each time.
If you have an Apple Development certificate in your Keychain, leave the variable out. The script finds the certificate and the permission survives rebuilds.

**Do not run `scripts/release.sh` without `--no-install`.** That is the maintainer's install command: it quits the running Pim and replaces the copy in `/Applications`.

Your build uses the same bundle identifier and settings as any Pim you already have installed, so run only one at a time.

## Run the Swift tests

These tests open real windows, take keyboard focus and may switch your input source.
**The easiest way is to let GitHub Actions run them:** open a pull request and the full set runs on macOS 26.

| Command | What it does to your Mac |
| --- | --- |
| `sh scripts/test-local.sh` | Nothing visible. Safe on the Mac you work on |
| `sh scripts/test.sh --filter <test name>` | Runs the matching tests only. Whether windows appear depends on the test |
| `sh scripts/test.sh` | Opens windows and takes focus for the whole run. Save your work and leave the Mac alone |
| `PIM_ISOLATED_MAC=1 sh scripts/test-isolated.sh` | Also changes the display resolution and input sources. Only on a spare Mac or a CI runner |
| `sh scripts/test-cloud.sh` | For the maintainer. It sends the tests to a cloud Mac through the Grok CLI, and you do not need it |

Some tests need a real model, a microphone or Accessibility permission. They are skipped unless you set the variables described in [the reference](docs/reference.md#build-และตรวจสอบ).
Say in your pull request which ones you skipped.

## Try it by hand

Changes to how text is replaced behave differently from app to app, and the tests cannot cover all of them.
Try your build in at least TextEdit and one browser or Electron app, using made-up text, and list the apps and macOS version you used.
[Typing checks](docs/verification/typing-reliability.md) (Thai) has the cases worth trying.

## Commits

```
<type>: <subject>
```

Use `feat`, `fix`, `perf`, `refactor`, `test`, `docs`, `build`, `ci`, `chore`, `style` or `revert`, and write the subject in English in the imperative, for example `fix: preserve the reading position on unchanged result updates`.
Code, comments and identifiers are in English. Most documents are in Thai.

**A `feat:` commit needs a diagnostics plan**, a short JSON file in `docs/diagnostics/` that says how anyone could tell where the feature stopped working without seeing the user's text.
CI rejects the commit without one.
[The format](docs/diagnostics.md) is described in Thai, and [screenshot-ocr.json](docs/diagnostics/screenshot-ocr.json) is a complete example. If you get stuck, open the pull request anyway and ask.
Check it yourself after committing:

```sh
python3 scripts/check-diagnostics.py --base HEAD^ --head HEAD
```

You do not need to change the version number.

## Rules that protect users

Pim sees what people type, so these are not negotiable:

- Never write typed text, selections, clipboard contents, images, prompts or model answers to a log, a file or an error message.
- Never send any of it over the network.
- Use invented text in tests, issues and screenshots. No real messages or recordings.
- If you change what Pim reads, keeps or sends, update [PRIVACY.md](PRIVACY.md) and [PRIVACY.en.md](PRIVACY.en.md) in the same pull request.

## Find your way around

| Path | What is there |
| --- | --- |
| `rust/src/` | The keyboard engine: conversion, word ranges and the language model |
| `Sources/TypingAssistantCore/` | The Swift side of the engine, and reading and replacing text through Accessibility |
| `Sources/TypingAssistant/` | The app: menu bar, shortcuts, Settings, floating panels, translation, voice |
| `Sources/PimOCR/`, `Sources/PimVision/` | Reading text from images |
| `native/` | Helper programs that run the optional models |
| `Tests/` | Swift tests |
| `scripts/` | Build, test and release scripts, described in [scripts/README.md](scripts/README.md) (Thai) |

The code still uses the app's former name, `TypingAssistant`.
Words with a fixed meaning in this project are listed in [GLOSSARY.md](GLOSSARY.md), and the reasons behind larger decisions are in [docs/adr/](docs/adr/). Both are in Thai.

## Security problems

Please do not open a public issue. See [SECURITY.md](SECURITY.md).
