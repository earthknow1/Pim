# Privacy

[ภาษาไทย](PRIVACY.md)

Pim sees the keys you press and can read text fields in other apps, so you should know exactly what it does with them.
This page describes Pim 0.32.0, including exceptions.

**In short**

- Correcting, translating, rewriting and dictation all happen on this Mac. Pim does not send your text or your voice anywhere. For the parts that use Apple's systems, see [what Apple says](#when-the-network-is-used).
- In some apps Pim has to copy through the clipboard. A clipboard history app, or your other Apple devices, may pick up that text. See [Clipboard](#clipboard).
- Pim does not save that text to a file, except words you choose to add in Settings.
- Pim keeps usage counts and a diagnostic log on your Mac. They show which command you used, in which app, and when. You can turn the log off.
- There is no account and no advertising, and Pim does not send usage data to anyone, including the developer.

## Pim Keyboard preview

When you select Pim Keyboard, macOS delivers keystrokes from supported fields to the input method through InputMethodKit.
It keeps the word in progress and recent text in memory to suggest and undo corrections in that field.
It asks the field for the caret position, the text to correct and adjacent characters to check which word would change.
The input method clears its editing state and cancels pending suggestions when the input session ends.
Pim Keyboard does not request Accessibility access, use the clipboard or write typed words to disk.
It runs independently of the menu bar app. To stop using the keyboard, select a different input source. Pausing or quitting the menu bar app leaves the keyboard active.
When you opt in through Labs, Pim remembers the previous input source ID on this Mac so it can switch back.
Turning the switch off removes the keyboard from the Input menu and moves its application to `~/Library/Application Support/Pim Keyboard/` for reuse.
The permissions and records described below apply to the menu bar app.

## What Pim reads, and when

| What | When | How long it is kept |
| --- | --- | --- |
| Keys you press | All the time Pim is running, in every app where you have not turned it off. For what happens while it is off or paused, see [below](#turning-it-off-and-removing-it) | With shortcuts alone, what you typed since the last space, which in Thai can be a whole sentence. Dropped when you start a new word, click, press an arrow key or Delete, switch app, or type nothing for 60 seconds. [Labs](#labs) remembers more |
| Text in the field you are typing in | When you press a shortcut. Only the current line before the insertion point, up to 512 characters, or only what you selected. With Auto, Suggest or Check spelling, Pim also reads as you type in supported fields | While the command runs. The text from before a fix is kept for undo, for at most 60 seconds. See the [exception for open spelling suggestions](#labs) |
| Text you ask to translate or rewrite | Only when you ask. If you just select text, Pim looks at where it is, to place the floating button, and does not read it | Until you close the result window or Quick Actions. With an optional model, the helper program that runs it quits after 5 idle minutes, and may hold the latest text in its memory until then |
| The screen | After you release the mouse from dragging a frame with ⌃⌥⌘7 or ⌃⌥⌘5, and only inside that frame. Or when you press Return instead of dragging, and only the visible part of the window in front. When you press Return, Pim also looks at where other windows are, to see whether they cover it | While it is read and shown. Never saved as a file |
| Microphone audio | While you are dictating. This feature is off until you turn it on | While it is transcribed. Never saved as a file |
| Clipboard | When you paste into Quick Actions, and in the case described under [Clipboard](#clipboard) | Briefly |

Pim holds this only in the memory of the app and its helper programs, and it is gone when you quit Pim. Text you have copied stays on the clipboard as usual.

## Password fields

macOS has a protection called Secure Input, which most password fields turn on by themselves.
While it is on, Pim does not remember your keys and does not change the field.
To check a password field in a website or app you use, click in it and look at the P in the menu bar. If a padlock appears there and goes away when you leave the field, it is protected. A padlock that was already there may come from another app that keeps Secure Input on.

**What Pim cannot protect** is a password typed where the app has not told macOS that it is secret, for example a field that shows the password, or some terminal programs.
To Pim that looks like ordinary typing. Like any other text it can stay in memory until you start a new word or type nothing for 60 seconds, but Pim does not save it to a file or send it anywhere.
With [Labs](#labs) on, it can stay across words until one of the moments named there, but Pim does not write the words to a file.
If you often use an app like that, turn Pim off for it from the P menu.

## Clipboard

Some apps do not let Pim read or change the field you are typing in.
There is no list of them yet. If there is a ring beside the P in the menu bar, the field may be one of these. Where there is a filled dot or “!”, Pim does this only if changing the text directly fails.
When you press ⇧⌫ in one of them, Pim does this for you:

1. Remembers what is on the clipboard.
2. Copies the selected text (⌘C) and converts it.
3. Pastes the result (⌘V) and puts the original clipboard back.

**If what you copied is a password**, Pim does none of this and tells you why, because an app or website that reads the clipboard late could get the password.
Pim knows this from the mark that password managers put on what they copy. Anything marked as temporary is treated the same way. Pim cannot recognise a password that was copied without a mark.

If nothing is selected, there is nothing to copy. Pim may then use the word it remembers instead: it deletes the word and types it again, without the clipboard.
Translating and rewriting do not copy your text this way.

What Pim pastes is marked as temporary for clipboard history apps, and is not shared with your other devices.
The copy in step 2 is made by the app you are in, so Pim cannot mark it. A clipboard history app may record that text, and if you use Universal Clipboard, macOS may pass it to your other devices.

If you do not want this in a particular app, turn Pim off for that app.

Repeating a shortcut to copy a result leaves a marked password or temporary item on the clipboard.
Clicking Copy in a result window or copying text from the screen deliberately replaces the clipboard, including marked items.
That text stays on this Mac and is not shared with your other devices. Clipboard history apps can still see it.

## Labs

New installations start with keyboard layout suggestions on.
Under **General → Check spelling**, Thai and English are separate choices, both off by default.
Pim checks words typed in the current sentence against local word lists without calling an external spelling service.
Each correction waits for a click.
While suggestions remain, Pim keeps the current paragraph excerpt in memory and rechecks it roughly twice a second, even after the 60-second key history expires.
The list follows the active sentence and clears when you leave the field, pause Pim or turn spelling off.
Pim never sends the spelling list to a model, adds it to layout correction history or writes the suggestions or clicks to disk.

**Auto** and **Suggest** use this local engine in supported fields, including when Auto is enabled for just one app.
Auto can change text and switch keyboards while you type, and it can correct the last word when you press Return.
Suggest waits for you to click the button on the suggestion or use the layout shortcut.
Pim checks the surrounding paragraph before and after one range replacement, without pasting or posting keys.
For Auto and a clicked suggestion, Pim keeps the original and corrected text in memory for Undo until further typing, interruption or 60 seconds.
When you accept a layout suggestion with the shortcut, Pim can keep the corrected range and its original in memory for Undo for up to 60 seconds, even if you keep typing.
If the field cannot replace a range, Suggest can still show a preview and Auto uses its older path after Space.

- Pim remembers up to 1,024 keys that you typed in the current field, also across spaces, instead of only the latest stretch. It forgets them when you click, press Return or a shortcut, or switch to another app or field, when a password field turns on Secure Input, when the Mac locks or sleeps, when you pause Pim, or when you type nothing for 60 seconds. The line goes at the same moments.
- As you type, Pim reads up to 1,000 UTF-16 units before the insertion point and 200 after it.
  It keeps only what belongs to that paragraph and adjusts the verification range by the length change of the corrected spelling.
- While the line is on screen, Pim checks the word and its place ten times a second. Several keys can share one paragraph read.
- By default, Labs skips web editors and apps that open web links.
  If you enable **Try web and Electron editors**, Pim also checks supported text fields inside web pages, including pages in desktop apps.
  In apps that handle web links, Pim requires a web page around the field to exclude browser address bars.
  Pim skips known terminal apps, protected fields and fields labelled as passwords, PINs or codes.
  The [limits described under Password fields](#password-fields) apply when an app omits or misreports this information.

Settings → Labs → Correction history shows the app name and the original and corrected words for up to 20 verified corrections.
Pim keeps these in memory until you clear the history or quit.
A successful Undo removes the corresponding entries.
You can edit and copy a word on this Mac or explicitly save the original as an exception for future use.
For layout suggestions, Pim stores the number shown and the number of right and wrong answers by app name.
An accepted suggestion counts as right once Pim verifies the replacement.
Wrong counts come from earlier versions that had a Wrong button.
Pim no longer writes the words of wrong suggestions to a file.
If you agreed to that in an earlier version, the file is still on this Mac with the day, the app, the word you typed and the suggested word.
You can open or delete it in Settings → Labs. Pim does not send it to anyone, and leaves it out of Time Machine backups.

## What is on disk

| What | Where | How long |
| --- | --- | --- |
| Settings, shortcuts, per-app rules, the exceptions and glossary words you add, and the old Caps Lock value that Pim will put back, with an ID of the time the Mac was last started | The app's macOS preferences, named `dev.earthknow.TypingAssistant` | Until you change them or [delete them](#turning-it-off-and-removing-it) |
| Counts of which command was used, in which app, by which method and with what outcome | The same place | Until you clear them in Settings |
| Counts from [Labs](#labs): shown, right and wrong, by app name | The same place | Until you clear them in Settings → Labs → Counts → Details |
| Words of suggestions that you marked as wrong in [Labs](#labs) of an earlier version, if you agreed to keep them | `~/Library/Application Support/dev.earthknow.TypingAssistant/Labs/wrong-suggestions.txt` | Until you delete the file in Settings → Labs |
| Diagnostic log, used to find out why a command failed | `~/Library/Logs/Pim/` | 30 days, at most 1 MiB a day, or until you turn it off and choose to delete it |
| Optional models, if you download or import any | `~/Library/Application Support/dev.earthknow.TypingAssistant/Models/` | Until you move them to the Trash in Settings |
| The part of a model that has arrived so far, in a file whose name starts with `Partial-` | The same folder | Until the download finishes, you cancel it or you move it to the Trash in Settings, or until a new version of Pim offers another version of the model |

The diagnostic log is on from the start. **You can turn it off** in Settings → General → Usage statistics → **Keep a diagnostic log**.
Pim then stops writing at once and asks whether to delete the files it already has. If you keep them, they still expire after 30 days.
Each line has the time, the identifier of the app in use such as `com.apple.TextEdit`, the command, the method, the outcome, how long it took, Pim's version, the model, the language pair, the permission state and error codes.
It has no text, images or clipboard contents. Anyone who can open the file can still see in which apps you used Pim, and at what time.
Other user accounts on the Mac cannot open the file. Administrators, other programs you run and your backups can. Pim does not send it to anyone.

If you export the log to report a problem, read it before you send it. Pim does not delete exported copies.

Pim also writes its status, such as the version and permission state, to the macOS system log, for example at launch and when you open Settings. None of your text is in it. This stays on when the diagnostic log is off.

## When the network is used

**Pim connects only when you request a model download in Settings.**
ChindaMT for translation and rewriting (3.07 GB) and Lomasub for dictation (about 337 MB) both come from huggingface.co.
If the connection fails before the first byte arrives after you click Download, Resume or Retry, Pim may stop immediately.
Once data starts arriving, Pim retries until 30 minutes pass without new data, excluding time the Mac spends asleep.
If the file changes or the server cannot confirm it is the same file, Pim may restart from the beginning up to three times per click.
After Pim stops trying or you quit, it waits for your next click.
Cancel removes only unfinished files and keeps completed voice files.
Pim may remove obsolete partial downloads when it starts or when Settings closes.
Before using a file, Pim checks its size and SHA-256 against values written in the code. Models you import are checked the same way.
That site sees your IP address, as with any download.

**macOS may connect for you** when it needs to fetch Apple's language files for translation or dictation.

**There is no update check**, so Pim does not go online to look for new versions. Links in the app open in your browser, and only when you click them.

When you use Apple's systems, that part is Apple's code and Pim cannot inspect it. This is what Apple says:

- [Translation](https://developer.apple.com/documentation/translation/translationsession) is processed on the device. Apple may collect usage data such as the app's identifier and the language pair, without the original or translated text.
- The [language model](https://developer.apple.com/documentation/foundationmodels/systemlanguagemodel) Pim calls is the on-device one, not the one on Apple's servers.
- [Reading text in images](https://developer.apple.com/documentation/vision/recognizing-text-in-images) always happens on the device.
- For dictation on macOS before 26, Pim [requires on-device recognition](https://developer.apple.com/documentation/speech/sfspeechrecognitionrequest/requiresondevicerecognition). From macOS 26 it uses a [transcriber](https://developer.apple.com/documentation/speech/dictationtranscriber) that Apple says has the same models as on-device recognition, though that page does not state outright that nothing leaves the Mac.

## What Pim changes besides text

- **Caps Lock.** Pim shortens the delay for the whole Mac from the first launch and normally restores the previous value when you quit.
  If you choose a different delay while Pim is open, Pim leaves it alone.
  If you upgrade from a version that did not save the previous delay, leaving this option on may reset a manual delay of 0 to the normal delay.
  If restoring the delay takes longer than two seconds at quit, Pim tries again the next time you open and quit it.
  After an unexpected quit, open and quit Pim again or restart your Mac.
  You can turn off **Reduce Caps Lock delay** in Settings → General.
- **Keyboard language.** Pim switches it after a fix, or when you enter an app you made a rule for.
- **Apps built with Electron or Chromium.** Pim asks them to turn on their accessibility information, so that it can read the field you are typing in.

## Turning it off and removing it

- **Pause everywhere:** P menu in the menu bar → **Pause Pim**.
- **Turn it off for the app you are in:** P menu → **Turn off Pim in…**.
- While paused or off, macOS still delivers your keys to Pim, but Pim passes them on at once and remembers none. If you do not want them delivered at all, quit Pim.
- **Clear the counts** in Settings → General → Usage statistics. This does not delete the diagnostic log.
- **Turn off the diagnostic log** in the same place, and choose whether to delete the files it already has. You can also move the folder `~/Library/Logs/Pim` to the Trash yourself.

To remove Pim completely:

1. Click the P in the menu bar and choose **Settings…**. Under **General**, turn off **Open Pim at login** if it is on.
2. Click the P again and choose **Quit Pim**, which normally restores the previous Caps Lock delay. Then move Pim from the Applications folder to the Trash.
3. In Finder choose **Go → Go to Folder…** and enter `~/Library/Logs`. Move the `Pim` folder you find there to the Trash. Do the same with the folder `dev.earthknow.TypingAssistant` in `~/Library/Application Support`. It holds optional models and the file of Labs, and may not exist.
4. Open Terminal, paste `defaults delete dev.earthknow.TypingAssistant` and press Return. This deletes your settings, usage counts, exceptions and glossary. It prints nothing when it works.
5. In System Settings → Privacy & Security, remove Pim from Accessibility and from any other permission you gave it.

If Pim did not quit properly before you removed it, restart the Mac, or run this to get the normal Caps Lock delay back:

```sh
hidutil property --set '{"CapsLockDelayOverride":-1}'
```

## Check it yourself

| Topic | File |
| --- | --- |
| Receiving keys and skipping password fields | [InputMonitor.swift](Sources/TypingAssistant/InputMonitor.swift) |
| Remembering the latest stretch and dropping it in time | [RetypeController.swift](Sources/TypingAssistant/RetypeController.swift), [CommandSession.swift](Sources/TypingAssistant/CommandSession.swift) |
| Reading at most 512 characters before the insertion point | [InsertionPoint.swift](Sources/TypingAssistantCore/InsertionPoint.swift) |
| Using the clipboard when a field cannot be read | [CompatibilityController.swift](Sources/TypingAssistant/CompatibilityController.swift) |
| Capturing only the frame | [ScreenshotCapture.swift](Sources/TypingAssistant/ScreenshotCapture.swift) |
| Labs: which fields it reads, when it forgets, what it writes | [SuggestionReader.swift](Sources/TypingAssistantCore/SuggestionReader.swift), [SuggestionSession.swift](Sources/TypingAssistant/SuggestionSession.swift), [LabsRecord.swift](Sources/TypingAssistant/LabsRecord.swift) |
| Diagnostic log and counts | [Diagnostics.swift](Sources/TypingAssistant/Diagnostics.swift), [UsageCount.swift](Sources/TypingAssistant/UsageCount.swift) |
| Transcribing, and calling Apple's model | [AppleVoice.swift](Sources/TypingAssistant/Voice/AppleVoice.swift), [AppleFoundationAI.swift](Sources/TypingAssistant/AppleFoundationAI.swift) |
| Downloading models and checking the files | [ModelDownload.swift](Sources/TypingAssistant/ModelDownload.swift), [LocalModels.swift](Sources/TypingAssistant/LocalModels.swift), [VoiceAssets.swift](Sources/TypingAssistant/Voice/VoiceAssets.swift) |

If the code does not match this page, that is a bug. Report it as described in [SECURITY.md](SECURITY.md).
