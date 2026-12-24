# Privacy

[ภาษาไทย](PRIVACY.md)

Pim sees the keys you press and can read text fields in other apps, so you should know exactly what it does with them.
This page was written from the code of version 0.29.1, and it names the exceptions too.

**In short**

- What you type, translate, rewrite or say is processed on this Mac. Pim does not send it anywhere.
- Pim does not write that text to disk, except words you choose to add in Settings.
- Pim keeps usage counts and an activity log on your Mac. They show which command you used, in which app, and when.
- There is no account, no advertising, and nothing is reported back to the developer.

## What Pim reads, and when

| What | When | How long it is kept |
| --- | --- | --- |
| Keys you press | All the time Pim is running, in every app where you have not turned it off | Only the latest stretch typed without a space, in memory. Dropped when you start a new word, click, press an arrow key or Delete, switch app, or after 60 seconds |
| Text in the field you are typing in | When you press a shortcut or run a command. With automatic correction on, also up to 512 characters before the insertion point, shortly after you stop typing | While the command runs. The text from before a fix is kept for undo, for at most 60 seconds |
| Text you ask to translate or rewrite | Only when you ask. If you just select text, Pim looks at where it is, to place the floating button, and does not read it | Until you close the result window. With an optional model, the helper program that runs it quits after 5 idle minutes |
| The screen | After you release the mouse from dragging a frame with ⌃⌥⌘7 or ⌃⌥⌘5, and only inside that frame | While it is read and shown. Never saved as a file |
| Microphone audio | While you are dictating. This feature is off until you turn it on | While it is transcribed. Never saved as a file |
| Clipboard | When you paste into Quick Actions, and in the case described under [Clipboard](#clipboard) | Briefly |

All of this lives in the app's memory and is gone when you quit Pim.

## Password fields

macOS has a protection called Secure Input, which most password fields turn on by themselves.
While it is on, Pim does not keep your keys and does not change the field. You will see a padlock beside the P in the menu bar.

**What Pim cannot protect** is a password typed where the app has not told macOS that it is secret, for example a field that shows the password, or some terminal programs.
To Pim that looks like ordinary typing. It can stay in memory for up to 60 seconds like any other text, though it is still not written to disk or sent anywhere.
If you often use an app like that, turn Pim off for it from the P menu.

## Clipboard

Some apps do not let Pim read the field you are typing in.
When you press ⇧⌫ in one of them, Pim does this for you:

1. Remembers what is on the clipboard.
2. Copies the selected text (⌘C) and converts it.
3. Pastes the result (⌘V) and puts the original clipboard back.

Pim marks what it pastes as temporary, for clipboard history apps, and keeps it on this Mac.
The copy in step 2, however, is made by the app you are in. A clipboard history app may therefore record that text, and if you use Universal Clipboard, macOS may pass it to your other devices.

If you do not want this in a particular app, turn Pim off for that app.

When you press Copy in a result window, or copy text from the screen, that text stays on this Mac's clipboard as usual.

## What is on disk

| What | Where | How long |
| --- | --- | --- |
| Settings, shortcuts, per-app rules, and the exceptions and glossary words you add | The app's macOS preferences, named `dev.earthknow.TypingAssistant` | Until you change or delete them |
| Counts of which command was used, in which app, by which method and with what outcome | The same place | Until you clear them in Settings |
| Diagnostic log, used to find out why a command failed | `~/Library/Logs/Pim/` | 30 days, at most 1 MiB a day |
| Optional models, if you download or import any | `~/Library/Application Support/dev.earthknow.TypingAssistant/Models/` | Until you move them to the Trash in Settings |

The diagnostic log is always on, and **there is no switch for it yet**.
Each line has the time, the identifier of the app in use such as `com.apple.TextEdit`, the command, the method, the outcome, how long it took, Pim's version, the model, the language pair, the permission state and error codes.
It has no text, images or clipboard contents. Anyone who can open the file can still see in which apps you used Pim, and at what time.
Only your account on the Mac can read the file, and Pim does not send it to anyone.

If you export the log to report a problem, read it before you send it. Pim does not delete exported copies.

Pim also writes its status at launch, such as the version and permission state, to the macOS system log. None of your text is in it.

## When the network is used

**Pim itself connects in one case only:** when you click to download an optional model in Settings, either ChindaMT for translating and rewriting or Lomasub for dictation. Both come from huggingface.co.
That site sees your IP address, as with any download.

**macOS may connect for you** when it needs to fetch Apple's language files for translation or dictation.

**There is no update check**, so Pim does not go online to look for new versions. Links in the app open in your browser, and only when you click them.

Translating, rewriting, transcribing and reading text in images with Apple's systems happens on the Mac, but that part is Apple's and not Pim's code.
Apple [says](https://developer.apple.com/documentation/translation/translationsession) that its translation is processed on the device, and that it may collect usage data such as the app's identifier and the language pair, without the original or translated text.

## What Pim changes besides text

- **Caps Lock.** Pim shortens the delay on this key for the whole Mac from the first launch. Quitting does not restore it. Turn off **Reduce Caps Lock delay** in Settings to do that.
- **Keyboard language.** Pim switches it after a fix, or when you enter an app you made a rule for.
- **Apps built with Electron or Chromium.** Pim asks them to turn on their accessibility information, so that it can read the field you are typing in.

## Turning it off and removing it

- **Pause everywhere** with **Pause Pim** in the P menu, or **turn it off for the app you are in** with **Turn off assistance in…**. Pim then lets every key through and remembers none.
- **Clear the counts** in Settings → General → Usage statistics. This does not delete the diagnostic log.
- **Delete the diagnostic log** by moving the folder `~/Library/Logs/Pim` to the Trash.
- **Stop using Pim:** turn off **Reduce Caps Lock delay** and **Open Pim at login** in Settings, quit Pim, and move `Pim.app` to the Trash. Then move the log folder and the `Models` folder above to the Trash.

## Check it yourself

| Topic | File |
| --- | --- |
| Receiving keys and skipping password fields | [InputMonitor.swift](Sources/TypingAssistant/InputMonitor.swift) |
| Remembering the latest stretch and dropping it in time | [RetypeController.swift](Sources/TypingAssistant/RetypeController.swift), [CommandSession.swift](Sources/TypingAssistant/CommandSession.swift) |
| Using the clipboard when a field cannot be read | [CompatibilityController.swift](Sources/TypingAssistant/CompatibilityController.swift) |
| Capturing only the frame | [ScreenshotCapture.swift](Sources/TypingAssistant/ScreenshotCapture.swift) |
| Diagnostic log and counts | [Diagnostics.swift](Sources/TypingAssistant/Diagnostics.swift), [UsageCount.swift](Sources/TypingAssistant/UsageCount.swift) |
| Model downloads | [LocalModels.swift](Sources/TypingAssistant/LocalModels.swift), [VoiceAssets.swift](Sources/TypingAssistant/Voice/VoiceAssets.swift) |

If the code does not match this page, that is a bug. Report it as described in [SECURITY.md](SECURITY.md).
