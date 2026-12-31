![Pim · พิมพ์ผิด ให้พิมช่วย · Type freely.](docs/design/pim.png)

# Pim

**You meant to type สวัสดี (hello), but the keyboard was still in English and you got `l;ylfu`. Press Shift and Delete (⇧⌫) and Pim turns it into สวัสดี.**

Pim is a Mac menu bar app for people who type in both Thai and English and forget to switch.
It also switches the keyboard to the right language, so you can keep typing.
It can translate, rewrite and take dictation too, though [some of that needs a newer macOS](#what-else-it-does).

- **Pim does not send your text or your voice off your Mac.** Fixing, translating, rewriting and dictation all run on this Mac, and there is no account. For the parts that use Apple's systems, see [what Apple says](PRIVACY.en.md#when-the-network-is-used).
- **Made for macOS 14 or later**, but the automated tests run only on macOS 26 so far. Nobody knows yet how well it works on older versions.
- **Works with the ABC, ABC – Extended, U.S. or Canadian keyboard together with Thai (Kedmanee)**, and no others yet.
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

If the result is not what you wanted, press ⇧⌫ again before typing anything else and the original comes back.
In Terminal, Pim cannot undo a correction that contains combining marks, such as `สวัสดี`, because it could delete more than the word.
If you have already typed on, press ⌃⌥⌘6 instead. Both work for 60 seconds, and in some apps neither can ([rough edges](#rough-edges)).

Be careful pressing it when the text was already right: Pim converts the last word to the other keyboard. Pressing it again brings the word back.
While Pim is running, ⇧⌫ no longer deletes a character.

New installations start with **Suggest** for keyboard layout mistakes.
In **Settings → General**, choose **Auto** to correct confident layout mistakes as you type and switch keyboards without waiting for Space.
If you press Return right after a word on the wrong keyboard, Pim corrects it before the message goes, when it is sure and has had time to check. ⇧⌫ cannot undo that correction.
Choose **Suggest** to return to previews as you type.
Click **Right** to apply the corrections visible in the preview or **Wrong** to skip the latest one.
Press ⇧⌫ to apply all underlined changes together.
After a correction, press ⇧⌫ before typing more, within 60 seconds, to undo the group.
Open **Settings → Labs → Correction history** to review the original and corrected words, edit a copy, or add an exception.
Both use [Labs](PRIVACY.en.md#labs) in supported Mac fields.
Turn on **Settings → Labs → Try web and Electron editors** to check supported editors as you type.
This option is off by default.
In read-only previews, ⇧⌫ keeps its usual action.
Terminals and unsupported fields keep the usual shortcuts and Auto after Space.
Without an offer, ⇧⌫ works as usual.
Choose **Off** under **Wrong keyboard layout** to stop live checks and keep using the shortcut.

In **Settings → General → Check spelling**, select Thai, English, both or neither.
Both start off on a new Mac.
An update keeps your previous Thai setting.
Enable both and type `พรุ้งนี้จะไปกินข้าวไกล้บ้าน` in a supported field.
The list above the caret suggests “พรุ่งนี้” and “ใกล้” separately.
Click **Apply** to fix one word or **×** to skip it.
Even in Auto, spelling corrections wait for a click.
Try typing `I recieve a mesage ` and fix either word first.
Pim checks common misspellings on your Mac and looks for a close match when an English word has one clear candidate.

For keyboard layout suggestions, **Settings → Labs → Counts → Details** shows the apps with the most **Wrong** answers first.
Pim saves rejected word pairs on your Mac only with your permission.

## What else it does

Turn on **Translate & Rewrite**, **Capture Text** and **Voice** independently in their own Settings pages.
Turning a feature off hides its options and releases its shortcuts to the active app.

| To do this | Press |
| --- | --- |
| Translate the selected text, Thai to English or English to Thai | ⌃⌥⌘8 |
| Rewrite the selected text in the same language | ⌃⌥⌘9 |
| Drag over text on screen to copy it, even inside a picture | ⌃⌥⌘7 |
| Drag over text on screen to translate it | ⌃⌥⌘5 |
| Open a box to type or paste text or an image, then translate or rewrite it | ⌃⌥⌘0 |
| Dictate, after turning it on in Settings | Hold Fn |
| Undo Pim's last change: a fix, or a translation or rewrite put in place of your text | ⌃⌥⌘6 |

⌃ is Control, ⌥ is Option and ⌘ is Command. Every shortcut can be changed in Settings.
When you drag to select text, a small P button also appears beside it for translating and rewriting. You can hide it from the P menu in the menu bar.

Translation uses Apple's own system and needs macOS 15 or later.
Rewriting uses Apple Intelligence on macOS 26 or later.
If your Mac has neither, or Apple does not support the language yet, you can download an optional 3.07 GB AI model and run that on your Mac instead.
Fixing the keyboard mistake needs none of this.

## Install

**If you are not a programmer,** wait for an installer on the [Releases](https://github.com/earthknow1/Pim/releases) page. There is none yet.
With a GitHub account you can choose **Watch → Custom → Releases** at the top of this page, and GitHub will tell you when there is.
Meanwhile you can check your Mac:

- For the macOS version, open the Apple menu → About This Mac.
- For the keyboards, open System Settings → Keyboard → Input Sources. You need **Thai** and one of **ABC**, **ABC – Extended**, **U.S.** or **Canadian**.

**To build the app yourself** you need a current Xcode, Rust from [rustup](https://rustup.rs) and [Homebrew](https://brew.sh). Then run:

```sh
brew install cmake
git clone https://github.com/earthknow1/Pim.git
cd Pim
ALLOW_ADHOC_SIGNING=1 sh scripts/release.sh --no-install
```

Pim makes Caps Lock respond faster across the whole Mac while it is open and normally restores the previous delay when you quit.
If you upgrade from a version that did not save the previous delay, leaving this option on may reset a manual delay of 0 to the normal delay.
If restoring the delay takes longer than two seconds at quit, Pim tries again the next time you open and quit it.
If you do not want that, turn off **Reduce Caps Lock delay** in Settings → General.

1. Open the DMG in `dist/` and drag Pim to Applications.
2. Open Pim and press ⇧⌫ in the window that appears.
   A word typed in the wrong layout, such as `l;ylfu`, turns into the one you meant.
   This needs no permission, and you can skip it.
3. Click **Allow** in the next window to use Pim in other apps.
   Before macOS 27.3, turn on Pim in the Accessibility list.
   On macOS 27.3 or later, open Privacy & Security → **System & App Protection Override** and click **+**.
   Select Pim under **Recently Requested**, or click **Choose App…** and select Pim in Applications.
   Click **Override System Protections**, read each warning and click **OK**, then click **Allow System & App Protection Override** and enter your Mac password.
   If you chose **Choose Apps**, select Pim and click **−** before adding it again.
   Pim needs access to all apps for its shortcuts.
   These steps have yet to be tested with Pim on macOS 27.3.

`ALLOW_ADHOC_SIGNING=1` builds without an Apple certificate, so macOS asks for the Accessibility permission again after every build.
[CONTRIBUTING.md](CONTRIBUTING.md#build-the-app) explains how to avoid that. To take Pim off your Mac, see [turning it off and removing it](PRIVACY.en.md#turning-it-off-and-removing-it).

## Pim Keyboard in Labs

This optional Thai and English keyboard is off by default.
Turn on **Settings → Labs → Pim Keyboard**.
If macOS asks, click **Allow**, then choose **Pim Keyboard** in the Input menu.
It uses the correction mode, exceptions and spelling languages set in Pim, even when the menu bar app is closed.
Turn off the same switch to remove the keyboard, even while approval is pending.
If Pim Keyboard is active, Pim first switches back to the previous keyboard or another enabled input source.

Press `⌥⇧Space` to switch between English and Thai.
Try typing `l;ylfu` in English mode, then press `⇧⌫` for the first suggestion or click **Apply** beside a word.
Auto corrects the keyboard layout while you type. You choose which spelling suggestions to apply.
Press `⇧⌫` again while composing to undo a layout correction and return to the previous language.
If the editor still uses the old keyboard after switching, click outside the field and then back into it.
Correcting earlier words after a space needs a field that supports reading and replacing a specific range.
Select ABC or Thai in the Input menu to return to your usual keyboard.

## Permissions

| macOS permission | When Pim asks | What it is for |
| --- | --- | --- |
| Accessibility<br>System & App Protection Override on macOS 27.3 and later | After the tutorial, for menu bar shortcuts in other apps | Receive the shortcuts, read the text field you are typing in, and put the corrected text back |
| Screen Recording | When you want ⌃⌥⌘7 or ⌃⌥⌘5 | Read the text inside the frame you drag, or in the window in front when you press Return, and nothing outside it |
| Microphone | The first time you dictate | Listen while you are dictating |
| Speech Recognition | Dictation on macOS before 26 | Transcribe with Apple's on-device recogniser |

The first permission lets Pim control the whole Mac, see every keystroke and access data in every app.
The menu bar app needs it to detect shortcuts and correct text on your usual keyboard.
Pim Keyboard can correct the word you are typing without Accessibility permission.
If macOS also asks for Input Monitoring, the menu bar app uses it to receive key presses.

## What Pim does with what you type

Pim sees the keys you press in every app where it is on. It has to wait for its shortcuts, and because some apps do not let it read their text fields, it has to remember the last word itself.

- **With shortcuts alone, it remembers what you typed since the last space.** Thai has no spaces between words, so that can be a whole sentence. It stays in memory and is dropped when you start a new word, click, switch app, or type nothing for 60 seconds.
- **Shortcuts** read your selection or up to 512 characters before the insertion point on the current line.
- **It does not save your text to a file**, except words you add yourself to the exception list or the glossary, and words you allow Labs to keep.
- **Auto, Suggest and Check spelling** read text around the caret as you type. See [Labs](PRIVACY.en.md#labs).
- **It does not send your text or your usage anywhere.** Pim itself goes online only when you click to download an optional model. macOS may fetch Apple's language files, and Apple may record which app asked for which languages, but not the text.
- **It keeps usage counts and a diagnostic log on your Mac:** which command, in which app, when, and whether it worked. There is no text in them. The log is kept for 30 days, and you can turn it off in Settings. The counts stay until you clear them.
- **Password fields:** Pim stops when macOS says a field is for a password. If an app does not tell macOS, Pim cannot tell either.
- **Clipboard:** in some apps Pim cannot read the text field directly. There, ⇧⌫ briefly copies and pastes through the clipboard and then puts back what you had. In that moment a clipboard history app, or your other Apple devices, may pick up the text.

You can turn Pim off for one app, or pause it everywhere, from the menu bar.
[Privacy](PRIVACY.en.md) has the full account, including which files it keeps and how to delete them.

## Rough edges

- The app is not notarised by Apple.
- It has been tried in real use on one Mac only, the developer's. The automated tests run only on macOS 26. Nobody knows yet how well it works on macOS 14, macOS 15 or Intel Macs.
- Recorded test results cover only a few apps, such as TextEdit. There are none for LINE, Slack, Google Docs or Excel, so do not press ⇧⌫ on text you care about there.
- A filled dot beside the P in the menu bar means that Pim will try a fix. It does not promise a correct one. A ring means that Pim finds no text to fix, and “!” that it could not confirm the last fix in that field, so check your text before you press again.
- Where Pim cannot find the insertion point, as in some terminal apps, a fix may delete the wrong characters and cannot be undone.
- In text with several paragraphs in Chrome, Obsidian and similar apps, Pim may be unable to fix a word at the end of a line that has another line below it. If so, it changes nothing and says so.
- The British and Thai Pattachote keyboards do not work yet.
- Auto-fix can guess short words wrong, such as `ทำ` and `me`.
- Settings and menus follow your Mac's language, Thai or English, and you can switch in Settings. The floating windows are in English only. The detailed [user guide](docs/guide.md) and most design notes are in Thai only.


## Taking part

- Found a problem? [Open an issue](https://github.com/earthknow1/Pim/issues/new/choose), in Thai or English. Please use made-up text, not real messages.
- Found a security hole? Do not open an issue. Report it privately as described in [SECURITY.md](SECURITY.md).
- Interested in the code? Read [CONTRIBUTING.md](CONTRIBUTING.md). The part that converts between keyboards is written in Rust and can be tested without Xcode. Code you send comes under the [licence below](#licence).

## Licence

Pim's own code is under the [Apache License 2.0](LICENSE).
You may use, change, share and sell it. If you pass it on, include the licence and [NOTICE](NOTICE), keep the notices in the files, and say in every file you changed that you changed it.

The licence does not cover everything in this repository:

- **The data of the engine that finds text typed in the wrong keyboard language.** `engine.bin` is under CC BY-SA 4.0 and was made from open texts. The [credits](rust/layout-engine/DATA-NOTICE.txt) name every source.
- **Three more data files.** `en_words.txt` is under CC BY-SA 4.0. The record of the texts behind `layout-thai.lm` and `layout-english.lm` no longer exists. Subtitle text was used at some point during development, and we do not know if any of it is in these two files, so we cannot promise that you may reuse or share them. To publish your own version of Pim, replace them with files made from texts you have the rights to. [Where the data comes from](Sources/TypingAssistantCore/Resources/DATA-NOTICE.md) says what we know and how to replace them.
- **Work by others,** which keeps its own licence. It is listed in the [third-party notices](Resources/THIRD_PARTY_NOTICES.md).
- **The name Pim and its logo.** You may say that your work is based on Pim, but give your own version its own name and icon. [Publish your own version](CONTRIBUTING.md#publish-your-own-version) lists what to change.
