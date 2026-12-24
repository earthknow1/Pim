![Pim · พิมพ์ผิด ให้พิมช่วย · Type freely.](docs/design/pim.png)

# Pim

**You meant to type สวัสดี, but the keyboard was still in English and you got `l;ylfu`. Press ⇧⌫ and Pim fixes it where it stands.**

Pim is a Mac menu bar app for people who type in both Thai and English and forget to switch.
Press Shift and Delete (⇧⌫) once: the text is corrected and the keyboard moves to the right language, so you can keep typing.

- **Your text stays on your Mac.** Fixing, translating and transcribing all happen on the machine. There is no account.
- **Runs on macOS 14 or later**, with the ABC and Thai (Kedmanee) keyboards only.
- **There is no download yet.** For now you have to [build it from source](#install).

[ภาษาไทย](README.md) · [Privacy](PRIVACY.en.md) · [Contributing](CONTRIBUTING.md) · [Issues](https://github.com/earthknow1/Pim/issues)

## How it works

| What came out | After ⇧⌫ | Meaning |
| --- | --- | --- |
| `gpHoouhwxdbo-hk;fh;pdyows,` | เย็นนี้ไปกินข้าวด้วยกันไหม | Want to get dinner together tonight? |
| `-v[86I8iy[` | ขอบคุณครับ | Thank you |
| `ทำำะรืเ` | meeting | |

Pim fixes the last word, or the whole sentence if all of it was typed on the wrong keyboard.
To choose the part yourself, select it first and then press the shortcut.
If the result is not what you wanted, press ⇧⌫ again within 60 seconds to get the original back.

If you would rather not press anything, turn on **Auto-correct keyboard layout mistakes** in Settings.
Pim then fixes a word after you press Space, when it is confident the keyboard was wrong.
This is off on a new install.

## What else it does

| To do this | Press |
| --- | --- |
| Translate the selected text, Thai to English or English to Thai | ⌃⌥⌘8 |
| Rewrite the selected text in the same language | ⌃⌥⌘9 |
| Drag over text on screen to copy it, even inside a picture | ⌃⌥⌘7 |
| Drag over text on screen to translate it | ⌃⌥⌘5 |
| Open a box to type or paste text or an image, then translate or rewrite it | ⌃⌥⌘0 |
| Dictate, once you turn on Voice in Settings | Hold Fn |
| Get back the text from before the last change, within 60 seconds | ⌃⌥⌘6 |

⌃ is Control, ⌥ is Option and ⌘ is Command. Every shortcut can be changed in Settings.

Translation uses Apple's own system and needs macOS 15 or later.
Rewriting uses Apple Intelligence on macOS 26 or later.
If your Mac has neither, or Apple does not support the language yet, you can choose to download an optional 3.07 GB model instead.
Fixing the keyboard mistake needs none of this.

## Install

There is no installer on the [Releases](https://github.com/earthknow1/Pim/releases) page yet.
If you have never used Terminal, it is better to wait: choose **Watch → Custom → Releases** at the top of this GitHub page and GitHub will tell you when there is one.

To build the app yourself you need a current Xcode, Rust from [rustup](https://rustup.rs) and [Homebrew](https://brew.sh). Then run:

```sh
brew install cmake
git clone https://github.com/earthknow1/Pim.git
cd Pim
ALLOW_ADHOC_SIGNING=1 sh scripts/release.sh --no-install
```

1. Open the DMG in `dist/` and drag Pim to Applications.
2. In **System Settings → Keyboard → Input Sources**, make sure both **ABC** and **Thai** are in the list, and add whichever is missing.
3. Open Pim, click **Allow** in the window that appears, and turn on Pim in the macOS Accessibility list.
4. A practice window opens by itself. Type `l;ylfu` there and press ⇧⌫.

macOS asks for the Accessibility permission again after every build you sign this way.
[CONTRIBUTING.md](CONTRIBUTING.md#build-the-app) explains why and how to avoid it.

## Permissions

| macOS permission | When Pim asks | What it is for |
| --- | --- | --- |
| Accessibility | First launch. Required | Receive the shortcuts, read the text field you are typing in, and put the corrected text back |
| Screen Recording | When you want ⌃⌥⌘7 or ⌃⌥⌘5 | Read the text inside the frame you drag, and nothing outside it |
| Microphone | The first time you dictate | Listen while you are dictating |
| Speech Recognition | Dictation on macOS before 26 | Transcribe with Apple's on-device recogniser |

If you only want to fix keyboard mistakes, the first one is enough.
Some Macs may also ask for Input Monitoring, because Pim has to know which keys you press.

## What Pim does with what you type

Pim has to see your keys. Without that it could not fix the word you just typed.

- **It remembers only the latest stretch** of typing without a space. That lives in memory and is dropped when you start a new word, click, switch app, or after 60 seconds. The text from before a fix is kept for undo, also for no more than 60 seconds.
- **It does not write your text to disk**, except words you add yourself to the exception list or the glossary.
- **It does not send your text anywhere.** There are no accounts and no analytics. Pim itself goes online only when you click to download an optional model.
- **It keeps an activity log on your Mac** for 30 days: which command, in which app, when, and whether it worked. The log has no text in it.
- **Password fields:** Pim stops when macOS says a field is for a password. If an app does not tell macOS, Pim cannot tell either.
- **Clipboard:** in some apps Pim cannot read the text field directly. There, ⇧⌫ briefly copies and pastes through the clipboard and then puts back what you had.

You can turn Pim off for one app, or pause it everywhere, from the menu bar.
[Privacy](PRIVACY.en.md) has the full account, including which files it keeps and how to delete them.

## Rough edges

- The app is not notarised by Apple.
- It has been used for real on one Mac, the developer's. The automated tests run on macOS 26. There are no test results for macOS 14, macOS 15 or Intel Macs.
- The U.S., British and Thai Pattachote keyboards do not work yet.
- Where Pim cannot find the insertion point, as in some terminal apps, a fix may delete the wrong characters and cannot be undone.
- Automatic correction can guess short words wrong, such as `ทำ` and `me`.
- From the first launch Pim shortens the Caps Lock delay for the whole Mac, and quitting does not restore it. If you do not want this, turn off **Reduce Caps Lock delay** in Settings.
- The detailed [user guide](docs/guide.md) and most design notes are in Thai only.

**Next:** a new version of automatic correction that can show a suggestion first is being designed. It is not in this version.

## Taking part

- Found a problem? [Open an issue](https://github.com/earthknow1/Pim/issues/new/choose), in Thai or English. Made-up text is fine in place of your own.
- Found a security hole? Please read [SECURITY.md](SECURITY.md) before opening an issue.
- Want to change the code? Start with [CONTRIBUTING.md](CONTRIBUTING.md). The part that converts between keyboards is written in Rust and can be tested on Linux.

## Licence

**[Not chosen yet]**
Until one is named here, there is no licence to modify or redistribute the code.
