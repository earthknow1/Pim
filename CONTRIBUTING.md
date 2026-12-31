# Contributing to Pim

Issues and pull requests can be in Thai or English. เขียนเป็นภาษาไทยหรืออังกฤษก็ได้

Pim's own code is under the [Apache License 2.0](LICENSE). Unless you say otherwise, code and documents you send for Pim come in under the same licence, as its section 5 describes. Changes to the word list `en_words.txt` come in under its own licence, CC BY-SA 4.0.
Send only what you wrote yourself or have the right to pass on. If any code, text or data comes from somewhere else, name its source and licence in the pull request. The README lists [what the licence does not cover](README.en.md#licence).

For a new feature or a large change, open an issue first, so that nobody builds something that will not be merged.

## Pick your route

| You have | You can work on | Start with |
| --- | --- | --- |
| A Mac without Xcode | The Rust engine, which converts between keyboards and decides whether a word was typed on the wrong one. You can edit Swift too, but only the pull request's CI can build and test it | [Test the engine](#test-the-engine) |
| A Mac with Xcode | Everything | [Build the app](#build-the-app) |

Get the code. The clone is about 11 MB:

```sh
git clone https://github.com/earthknow1/Pim.git
cd Pim
```

To send a change, fork the repository on GitHub and clone your fork instead. The steps are in [Send a change](#send-a-change).

The language models (`*.lm`) are ordinary files in the repository.

## Test the engine

You need Python 3, a C compiler and current stable Rust from [rustup](https://rustup.rs), which includes `rustfmt` and `clippy`.
There are no crates to download. Rust 1.100 is the oldest version that was tried.

```sh
sh scripts/test-local.sh
```

This runs the rules for code, documents and workflows, `cargo fmt`, `clippy`, the Rust tests, the tests against the real language models, and a small C program that calls the engine the way Swift does.
The rules for Swift and its formatting need Xcode. Without Xcode, use `sh scripts/test-rust.sh` instead.
It does not open windows, launch Pim or touch your settings.
A successful run ends with `C ABI smoke passed`.

While you work, you can run the Rust part alone:

```sh
sh scripts/test-rust.sh
```

Rust tests live in `rust/tests/core.rs`.

The rules that need no test run are in one script. It takes a few seconds, shows everything it finds at once, and each message says what to do instead:

```sh
sh scripts/lint.sh
```

`sh scripts/hooks/install.sh` puts two hooks into your clone.
One runs these rules before each commit. The other stops a push whose commits show an address that is not your [GitHub noreply address](https://github.com/settings/emails), or carry data that is not cleared for a public repository.

## Build the app

You need a Mac with a current Xcode (Swift 6), current stable Rust from [rustup](https://rustup.rs), and CMake, installed below with [Homebrew](https://brew.sh).
CI builds with the default Xcode on GitHub's `macos-26` image. Other combinations have not been tried.
Do not use Homebrew's Rust: its standard library may require a newer macOS than 14, and the build script refuses it.

```sh
brew install cmake
ALLOW_ADHOC_SIGNING=1 sh scripts/build-app.sh
open dist/Pim.app
```

The build is finished when it prints the path of `dist/Pim.app`.
The [README](README.en.md#install) says which permission to grant, and that Pim changes the Caps Lock delay on first launch.
The first build downloads the llama.cpp source and, on Apple silicon, the MLX library. Both are pinned by version and SHA-256.
Everything it makes or downloads goes into `.build/`, `target/` and `dist/` in the repository, so you can move those to the Trash to clean up.
To get a DMG as well, run `ALLOW_ADHOC_SIGNING=1 sh scripts/release.sh --no-install`.

**Signing.** With `ALLOW_ADHOC_SIGNING=1`, macOS treats every build as a different app, and you have to grant Accessibility again each time.
If Pim is already in the Accessibility list but does nothing, remove that entry and add the new build.
If you have an Apple Development certificate in your Keychain, leave the variable out. The script finds the certificate and the permission survives rebuilds.
Xcode can make one for you with an Apple Account: Settings → Accounts → Manage Certificates.

**Do not run `scripts/release.sh` without `--no-install`.** That is the maintainer's install command: it quits the running Pim and replaces the copy in `/Applications`.

Your build uses the same bundle identifier and settings as any Pim you already have installed, so run only one at a time.
To undo what running Pim did to your Mac, follow [turning it off and removing it](PRIVACY.en.md#turning-it-off-and-removing-it).

## Run the Swift tests

These tests open real windows, take keyboard focus and may switch your input source.
**The easiest way is to let GitHub Actions run them.** A pull request, draft or not, runs the full set on macOS 26. Recent runs took about 20 to 30 minutes, and your first one may wait until the maintainer approves it.
If you changed Swift without Xcode, this is the only check there is, so say so in the pull request.

| Command | What it does to your Mac |
| --- | --- |
| `sh scripts/test-local.sh` | Nothing visible. Safe on the Mac you work on |
| `sh scripts/test.sh --filter <test name>` | Runs only the tests whose function name matches, for example `rustTypingRun`. Read the test first: names do not tell you which ones open a window |
| `sh scripts/test.sh` | Opens windows and takes focus during the run. Save your work and leave the Mac alone until it ends |
| `PIM_ISOLATED_MAC=1 sh scripts/test-isolated.sh` | Also changes the display resolution and input sources. Only on a spare Mac or a CI runner |
| `sh scripts/test-cloud.sh` | For the maintainer. It sends the tests to a cloud Mac through the Grok CLI, and you do not need it |

Some tests need a real model, a microphone or Accessibility permission. They are skipped unless you set the variables described in [the reference](docs/reference.md#build-และตรวจสอบ).
Say in your pull request which ones you skipped.

## Try it by hand

Changes to how text is replaced behave differently from app to app, and the tests cannot cover all of them.
Try your build in at least TextEdit and one browser or Electron app, using made-up text, and list the apps and macOS version you used.
[Typing checks](docs/verification/typing-reliability.md) (Thai) has the cases worth trying.

## Send a change

1. Fork the repository on GitHub, clone your fork, and make a branch from `main`, for example `git switch -c fix/short-name`.
2. Make the change and add or update a test for it.
3. Run `sh scripts/test-local.sh`, or `sh scripts/test-rust.sh` on a Mac without Xcode.
4. Commit in the format below, push the branch to your fork, and open a pull request against `main`.
5. Fill in the short template: what changed, how you checked it, and what you did not check.

There is no promised review time.

### Commit messages

```
<type>: <subject>
```

Use `feat`, `fix`, `perf`, `refactor`, `test`, `docs`, `build`, `ci`, `chore`, `style` or `revert`, and write the subject in English in the imperative, for example `fix: preserve the reading position on unchanged result updates`.
Code, comments and identifiers are in English. Most documents are in Thai.

**A `feat:` commit needs a diagnostics plan**, a short JSON file in `docs/diagnostics/` that says how anyone could tell where the feature stopped working without seeing the user's text.
CI rejects the commit without one. Other types, such as `fix:`, do not need a plan.
On a pull request, CI also rejects a subject without a type.
[The format](docs/diagnostics.md) is described in Thai, and [screenshot-ocr.json](docs/diagnostics/screenshot-ocr.json) is a complete example. If you get stuck, open the pull request anyway and ask.
Check both yourself after committing:

```sh
python3 scripts/check-repo.py --commits HEAD^ HEAD
python3 scripts/check-diagnostics.py --base HEAD^ --head HEAD
```

You do not need to change the version number.

## Rules that protect users

Pim sees what people type, so these are not negotiable:

- Never write typed text, selections, clipboard contents, images, prompts or model answers to a log, a file or an error message.
- Never send any of it over the network.
- Use invented text in tests, issues and screenshots. No real messages or recordings.
- If you change what Pim reads, keeps or sends, update [PRIVACY.md](PRIVACY.md) and [PRIVACY.en.md](PRIVACY.en.md) in the same pull request. If you do not write Thai, update the English one and say so.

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

## Publish your own version

The [README](README.en.md#licence) says what you may do with the code. Before you publish a changed Pim under your own name:

- Change the name and the icon. Start with `Resources/Info.plist`, `Resources/Pim.svg`, `scripts/generate-icon.swift` and `Sources/TypingAssistant/Settings/PimWordmark.swift`.
- Change the identifier `dev.earthknow.TypingAssistant` everywhere in `Resources/`, `Sources/` and `scripts/`. Otherwise your app and Pim share their settings.
- Replace the two `.lm` files, as [DATA-NOTICE.md](Sources/TypingAssistantCore/Resources/DATA-NOTICE.md) describes. The old ones stay in the Git history of a fork.
- Keep `LICENSE`, `NOTICE` and the notices of the works that are still in your app.

## Security problems

Please do not open a public issue. See [SECURITY.md](SECURITY.md).
