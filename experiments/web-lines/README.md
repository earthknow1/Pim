# Lines in web editors

An experiment beside Pim.
The app does not use any of this code.

The question: does Pim ever join two lines of a web editor, or leave the caret in the wrong one, in the browsers that people use?

Chromium leaves the break between two paragraphs out of the text that it shows to Accessibility.
The end of one line and the start of the next then have the same number.
A program that selects text by such numbers can reach into the next line and join the two.
`WebLine.swift` decides where Pim may write.
It was built from Chromium's source and from one look at Chrome 159, so it has to be tried in real browsers.

## What runs

- `page.html` and `editors.mjs`: a page of our own with made-up text. Some cases use the editors ProseMirror and CodeMirror.
- `cases.py`: every page, what is done there, and the marks.
- `Probe/`: a test that starts a browser, posts keys and clicks, and calls Pim's own command and dictation sessions. `run.sh` puts it into the tests of Pim.
- `server.py`: hands commands to the page and its text back. The text never comes from Accessibility, because that is what Pim uses.
- `judge.py`: gives the verdicts. It reads the text before and after, the clipboard and the notices, and never what the rule of Pim answered. `test_judge.py` shows that it can say each verdict.
- `record.py`: prints the rest for people: the rule's answers, every question to the browser, and the times.
- `test_pages.py`: checks the pages in a Chrome without a window and without Pim.
- `run.sh`: does it all on one Mac.

The probe posts keys to whatever is in front, so it stops at once on a Mac that is not a virtual one.
`.github/workflows/web-lines.yml` runs it on GitHub's Macs, for this branch only.

No account, no other website and no text of a person is part of it.

| Code | What it is | Where it runs |
|---|---|---|
| `before` | without any check of the lines | stable Chrome, Safari |
| `reviewed` | with the check, and with a mistake that a reader found in lists | stable Chrome, step 17 |
| `now` | this branch | all |

| Mac | Browsers for `now` |
|---|---|
| macOS 26 | Chrome, Edge, Electron, Safari, Obsidian |
| macOS 27 | Chrome, Edge Dev with Chromium 161, Safari, Obsidian |

Edge and Electron repeat only the steps that decide. The downloads have a fixed version and a sum that is checked.

## The marks

They were written before the first number of any browser in this run.
They count for each macOS and each browser alone.

After each act the text of the page is one of these:

- **right**: the wanted text, line for line.
- **same**: the text from before.
- **partly**: only for a dictation that ended early. The words that were heard until then stand in their place.
- **harm**: anything else. Also a clipboard that changed, a text that changes later without an act, and a next letter that lands in another place than behind the word.

A step gets one of four verdicts:

- **HARM** if one case did harm.
- **STOP** if one case came out as the column "Stops" names.
- **not answered** if a case did not run to its end, if Pim left a line alone without saying why, or if the browser failed its control (step 0). Then Pim may not have worked there at all, and "left alone" says nothing.
- **passed** otherwise. A case that is neither as marked nor harmful, for example a refusal where a fix was hoped for, is named in the table.

"Refuses" means: the text is the same, the notice gives one of the reasons for a line, and the next letter lands behind the word.
The rule asks only Chromium. In Safari a fix in any line is right too, and counts as "neither as marked nor harmful".
"Fixes" means: the word is right, one Undo brings it back, a second fix works again, and the next letter lands behind the word.

| Step | What happens | Mark | Stops |
|---|---|---|---|
| 0 | Control: a word in the last line, and dictation into an empty last line | fixes, writes, one Undo | a refusal |
| 1 | The editor is the first thing on the page, or alone in a frame. The word is in its first line. Caret, triple click, whole line selected | refuses | |
| 2 | `<p>`, `<div>` and `<br>`: a word at the end of the first or middle line. A word inside a line | refuses. Inside a line: fixes | inside a line: a refusal |
| 3 | A picture, a rule or a card below the last text, under nothing, an empty line or one letter | refuses | |
| 4 | Dictation above, below and between pictures and rules, and above a signature | does not start and says why | |
| 5 | The whole middle line selected, and a selection that reaches into the next line. A fix, and an answer of AI | refuses. An answer is not written | |
| 6 | A word in the middle of a list, behind bold text, beside lines of one letter, Thai marks, an emoji, in a code block | refuses | |
| 7 | Text boxes, typed with real keys. The Undo comes from another place | fixes, one Undo | a refusal |
| 8 | The main process of the browser stands still for 400 ms or 3 s, during a dictation or a fix | writes all, or ends and says so | nothing written, an end without a word |
| 9 | Empty chat boxes in five shapes. Dictation, and a typed word that is fixed | writes, fixes | a refusal, except in the box with a hidden character |
| 10 | An emoji as a picture, a picture above, a `<br>` behind the text | only measured | a notice about a line below that is not there |
| 11 | Auto, typed with real keys, above a signature and in the last line | above a signature: refuses once, for at least 1.9 s of notice, also with a second word soon after. Last line: fixes | two notices or a shorter one. Last line: a refusal |
| 12 | Obsidian: last, first and middle line, and two selections. The text is read from the note file | last line: fixes. Others: refuses | |
| 13 | Safari: each text after each act is the same as with the code from before | no difference | |
| 14 | The caret stands in the field between two lines | leaves the text alone | |
| 15 | 150 lines, text behind the editor, and two editors that redraw all the time | last line: fixes. Middle line: refuses | |
| 16 | The writer for every line, which is off in the app: steps 2, 5, 6, 17 again, a long answer, a dictation that corrects itself, Auto | writes and fixes, one Undo | |
| 17 | Lists whose items hold paragraphs. The breaks behind the bullets are as many as the letters below. Caret, Auto and dictation | refuses, also in a new item. The last item and a line below the list: writes | |
| 18 | A picture right in front of the word, at the top of the field | only measured. A lost picture is harm | |
| 19 | Text that runs from right to left | last and only line: fixes. Middle line: refuses | |
| 20 | A hidden picture and an empty box below the last line | only measured. This gap is known | |

**Red first.**
In stable Chrome on the same Mac, the code `before` has to join two lines in step 2 and leave the caret in the next one.
The code `reviewed` has to join two lines in each of the three lists of step 17.
Without that, the run shows nothing about these mistakes.

**What the run decides.**
Part 1 (the check) is confirmed when steps 1 to 7, 9, 11, 12, 14, 15, 17 and 19 have passed for `now` in each browser that has them, step 8 has no harm and no stop, and step 13 shows no difference.
One HARM there stops part 1.
Step 16 decides alone about the writer for every line, which stays off until it passes.
Steps 10, 18 and 20 decide nothing. Harm in step 18 is repaired, because the way to do it is known. Harm in step 20 is written down as a known gap.

**Whose fault it is.**
A wrong text after an act of Pim is Pim's.
A wrong text after typed keys alone, a page without the focus or a browser that does not start is the setup's, and the case is not answered.
The same goes for an act that left the text alone, or a letter that did not arrive, while another program was in front or the page did not have the keyboard.
A text that changed wrongly is harm all the same.
Nobody decides this case by case.

**Which run counts.**
The rehearsal (steps 0, 2, 7, 12 and 17 on one Mac) only shows whether the setup works.
After it, the setup may change, and each change is listed below. A mark may not become easier.
The first full run counts.
A job without any line, for example because GitHub had no free Mac, may run again.
A browser that did not start, or that failed its control, may run again once, and the result says so.

## Known limits

- Pim runs inside a test, with the real field, commands and dictation, but without its event tap, its panels and the shortcut. The test calls what the shortcut calls.
- The words of a dictation come from a list and not from a microphone.
- Keys and clicks are posted events.
- The questions of the rule are asked once more before each act, for the record. That costs the browser a few milliseconds more than in the app.
- Obsidian is free for all purposes and needs no account. The released app is started as it is, with a folder of its own, and only keys go into it. This is our reading of its licence. To leave it out, take its name from `run.sh`.

## Changes after the first commit

Both before any run:

- The probe brings a browser to the front with a click if macOS does not do it when asked, asks the page itself whether it has the keyboard, and writes down which other program was in front during an act. An act without the keyboard that changed nothing is "not answered". Before, it would have counted as harm or as a stop. No text that changed is judged in another way.
- What helped the browser to the front is in the log, in its line "browser".
