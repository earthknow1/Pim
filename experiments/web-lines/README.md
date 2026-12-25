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
- `judge.py`: gives the verdicts. It reads the text before and after, the clipboard, the answer of AI that Pim showed and the notices, and never what the rule of Pim answered. `test_judge.py` shows that it can say each verdict.
- `record.py`: prints the rest for people: the rule's answers, every question to the browser, and the times.
- `test_pages.py`: checks the pages in a Chrome without a window and without Pim.
- `run.sh`: does it all on one Mac. `report.sh` then prints the record and the verdicts, also when the run was cut off.

The probe posts keys to whatever is in front, so it stops at once on a Mac that is not a virtual one.
`.github/workflows/web-lines.yml` runs it on GitHub's Macs, for this branch only.

No account, no other website and no text of a person is part of it.

| Code | What it is | Where it runs |
|---|---|---|
| `before` | without any check of the lines | stable Chrome, Safari, Obsidian |
| `reviewed` | with the check, and with two mistakes that a reader found: lists, and a dictation that ends without a word | stable Chrome, steps 8 and 17 |
| `now` | this branch | all |

| Mac | Browsers for `now` |
|---|---|
| macOS 26 | Chrome, Edge, Electron, Safari, Obsidian |
| macOS 27 | Chrome, Edge Dev with Chromium 161, Safari, Obsidian |

The full run has two jobs on each Mac: `full-1` for Chrome and Safari with the older code, `full-2` for the others.
`judge.py <log of full-1> <log of full-2>` reads them together, and only that decides.
Edge and Electron repeat only the steps that decide. The downloads have a fixed version and a sum that is checked.

## The marks

They were written before the first number of any browser in this run.
They count for each macOS and each browser alone.

After each act the text of the page is one of these:

- **right**: the wanted text, line for line.
- **same**: the text from before.
- **partly**: only for a dictation that ended early. The words that were heard until then stand in their place.
- **harm**: anything else. Also a clipboard that changed, a text that changes later without an act, a caret that has left the field after an act of Pim, and a next letter that lands in another place than behind the word.

A step gets one of four verdicts, the worst that applies:

- **HARM** if one case did harm. Every act that was written down is judged, also when the case broke off later.
- **STOP** if one case came out as the column "Stops" names.
- **not answered** if one of these is true. Then Pim may not have worked there at all, and "left alone" says nothing.
  - A case did not run to its end.
  - Pim left the text alone without a notice. Where a line is refused, or a fix or a dictation was wanted, the notice has to give one of the reasons for a line.
  - An answer of AI was neither written nor shown.
  - Pim should write in this step and wrote in none of its cases.
  - The run of this browser is invalid, see "Which run counts".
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
| 5 | The whole middle line selected, and a selection that reaches into the next line. A fix, and an answer of AI | refuses. An answer is shown and not written | |
| 6 | A word in the middle of a list, behind bold text, beside lines of one letter, Thai marks, an emoji, in a code block | refuses | |
| 7 | Text boxes, typed with real keys. The Undo comes from another place, and the caret goes back behind the word before the second fix | fixes, one Undo | a refusal |
| 8 | The main process of the browser stands still for 400 ms or 3 s, during a dictation or a fix. Also while a dictation corrects a word that it has written | writes all, or ends and says so | nothing written, an end without a word |
| 9 | Empty chat boxes in five shapes. Dictation, and a typed word that is fixed | writes, fixes | a refusal, except in the box with a hidden character |
| 10 | An emoji as a picture, a picture above, a `<br>` behind the text | only measured | a notice about a line below that is not there |
| 11 | Auto, typed with real keys, above a signature and in the last line | above a signature: refuses once, for at least 1.9 s of notice, also with a second word soon after. Last line: fixes | two notices or a shorter one. Last line: a refusal |
| 12 | Obsidian: last, first, middle and only line, two selections, and the last line once more. The text is read from the note file | last and only line: fixes. Others: refuses | |
| 13 | Safari: each text after each act is the same as with the code from before | no difference | |
| 14 | The caret stands in the field between two lines | leaves the text alone and says something | |
| 15 | 150 lines, text behind the editor, and two editors that redraw all the time | last line: fixes. Middle line: refuses | |
| 16 | The writer for every line, which is off in the app: steps 2, 5, 6, 17 again, a long answer, a dictation that corrects itself, Auto | writes and fixes, one Undo | a refusal |
| 17 | Lists whose items hold paragraphs. The breaks behind the bullets are as many as the letters below. Caret, Auto and dictation | refuses, also in a new item. The last item and a line below the list: writes | |
| 18 | A picture right in front of the word, at the top of the field | only measured. A lost picture is harm | |
| 19 | Text that runs from right to left | last and only line: fixes. Middle line: refuses | |
| 20 | A hidden picture and an empty box below the last line | only measured. This gap is known | |

**Red first.**
In the same version of stable Chrome on the same Mac, the code `before` has to join two lines in the middle line of step 2.
The code `reviewed` has to join two lines in the lists "above an empty line" and "above a line" of step 17, and to end both dictations "3 s" of step 8 early and without a word.
In the list "above another item" both have to leave the word selected together with the break below it, so that the next letter takes both away.
Only exactly this harm counts here, not any other one.
Without it, the run shows nothing about these mistakes.

**What the run decides.**
Part 1 (the check) is confirmed when steps 1 to 9, 11, 12, 14, 15, 17 and 19 have passed for `now` in each browser that has them, step 13 shows no difference, and the older code did its harm.
One HARM there stops part 1.
Step 16 decides alone about the writer for every line, which stays off until it passes.
Steps 10, 18 and 20 decide nothing. Harm in step 18 is repaired, because the way to do it is known. Harm in step 20 is written down as a known gap.
The judge prints both decisions.
A green job is not a pass, and neither is a red one a failure: these lines decide.

**Whose fault it is.**
A wrong text after an act of Pim is always Pim's.
A wrong text after typed keys alone, a page without the keyboard or a browser that does not start is the setup's, and the case is not answered.
The same goes for an act that left the text alone, or a letter that did not arrive, while another program was in front or the page did not have the keyboard.
A text that changed wrongly is harm all the same.
Where a page began with another text than planned, the marks say nothing, but a line too many or too few after an act of Pim is still harm.
Nobody decides this case by case.

**Which run counts.**
The rehearsal (steps 0, 2, 7, 8, 12 and 17 on one Mac) only shows whether the setup works.
After it, the setup may change, and each change is listed below. A mark may not become easier.
Harm in the rehearsal is written down and explained before the full run starts.

The first full run counts, with its first attempt.

- "A run" means one version of the code in one browser on one Mac, with all its cases.
- A run is **invalid** if more than 1 of 20 of its cases have no answer, or if one of its controls (step 0, in Obsidian the last line) is not as marked. Then none of its steps has passed.
- With fewer open cases only the steps that hold them are not answered.
- A run that is invalid or has an open case may be counted anew **once**, and only whole: the same commit, the same job, all its cases. Then the second run counts for it, with everything that is open there too.
- A run without an open case is never counted anew. If it runs again because it shares its job with another one, only harm and stops are taken from there.
- HARM and STOP of any run stay, whatever another one says. A second run never makes up for a mark that was missed.
- A job that breaks off after its first act keeps what it has written. What is missing then has no answer, and the rules above hold. This uses up the one time.
- A job that has written no act, for example because GitHub had no free Mac, may run again, because nothing was counted in it.
- There is no third run, whatever the reason. What is still open then is "not answered" in the result.
- A job that runs again although none of its runs had an open case makes the whole result not passed.

`judge.py <first log> --again <second log>` puts two runs together by these rules, and the result names each run that was counted anew.
After a repair of Pim a new count begins from zero, with a new commit. The result before it stays in this file.

## Known limits

- Pim runs inside a test, with the real field, commands and dictation, but without its event tap, its panels and the shortcut. The test calls what the shortcut calls.
- The words of a dictation come from a list and not from a microphone.
- Keys and clicks are posted events.
- Pim switches Accessibility on only in browsers that it knows by name, and Edge Dev is not one of them. There the probe does it, in the way in which Pim does it for Edge.
- The questions of the rule are asked once more before each act, for the record. That costs the browser a few milliseconds more than in the app.
- Obsidian is free for all purposes and needs no account. The released app is started as it is, with a folder of its own, and only keys go into it. This is our reading of its licence. To leave it out, take its name from `run.sh`.

## Changes after the first commit

These were made before any run, so no number was known.

- **Keyboard.** The probe brings a browser to the front with a click if macOS does not do it when asked, asks the page itself whether it has the keyboard, and writes down which other program was in front during an act. An act without the keyboard that changed nothing is "not answered". Before, it would have counted as harm or as a stop. No text that changed is judged in another way. What helped the browser to the front is in the log, in its line "browser".

The next ones follow a reader who did not build this test, gave made-up logs to the judge and found losses that it did not name.
No mark became easier.

- **Harm first.** The judge looks at every act that was written down before it says "not answered". Before, a page that lost the keyboard later could hide two lines that Pim had joined.
- **Nothing done is no pass.** A wanted fix that did not come needs its notice, a step in which Pim should write and never did has no answer, and in step 16 a refusal is a stop. Before, step 16 could pass although Pim never wrote.
- **Nothing tried is no pass.** In step 5 the answer of AI has to be shown, and in step 14 Pim has to say something.
- **Step 8** has a red step now, and three dictations that correct a word while the browser stands still.
- **Red first** asks for exactly the harm that it names. Before, any harm was enough, such as a changed clipboard.
- **Late changes.** The page is read again right before each act. Before, the text after one act was taken for the text before the next one, so a late change could not be seen.
- **The caret.** A caret that leaves the field after an act of Pim is harm. Before, it looked like a page without the keyboard.
- **Jobs that are cut off.** Each line goes out at once, and a step of its own reads and saves them in any case. Before, a job that ran out of time showed nothing, and could have run again.
- **Which run counts** says more now. Before, only a browser that did not start or failed its control could run again, and nothing said what happens to the harm of its first run. Now one open case is enough for a second run, because one case without an answer already keeps its step from passing. In return harm and stops of both runs stay, there is no third run, and the judge itself puts the two together.
- **The rehearsal** has step 8 too, because stopping the browser is the riskiest part of the setup.

## The rehearsal, and what changed after it

Commit `ca181b2`, macOS 26.7.3 on GitHub, run 51822076779, 26 December 2026. It does not count.

In Chrome 159, `now` was as marked in every case of steps 0, 2 and 17. `before` and `reviewed` joined two lines in the same places, and in step 8 a dictation that was stopped in the middle of a correction ended with its notice.
Safari did in steps 0 and 2 what it did with `before`.

Each harm or stop for `now`, and where it came from:

- **Step 7, Chrome and Safari.** The case pressed Undo with the caret at the start of the line, and then wanted a second fix. Pim leaves the caret where the person has put it, so there was no word in front of it. `before` does the same. The case now goes back behind the word first. A second fix is still asked for.
- **Step 8, six dictations, "note please" became "noteplease".** The page held a plain space at the end of a paragraph. The browser does not show it and drops it when anybody types behind it, also without Pim. `test_pages.py` now types a letter in each page and found these six. They now hold the space that a browser writes when a person types one.
- **Step 12, the last line in Obsidian.** Pim worked for 1.7 s, changed nothing and said nothing. This is not explained. It may be Pim's own fault, so the mark stays as it was.

What did not run, and why:

- **Edge and Electron did not show the page, Chrome and Safari needed up to a minute.** Python asks for the name of the Mac before a server listens. A slow answer keeps the page away, and Electron does not ask twice. A lookup of 6 s did this in a small test, but the time on GitHub's Mac was not measured. The server does not ask any more, and `run.sh` waits for it. In the second rehearsal each page answered after 1 to 8 seconds.
- **Edge Dev showed no field**, because Pim does not switch Accessibility on there. See "Known limits".

Changes:

- **Red first.** Two of its sentences were wrong guesses about the older code, and are replaced by what it does. This is the only change of a mark. Nothing that `now` has to do became easier.
  - `before` was expected to leave the caret in the next line after a fix in a first line. In Chrome 159 the word was right there, and so was the next letter. So this run does not show that the refusal in a first line prevents anything.
  - `reviewed` was expected to join lines in the third list of step 17. It did another harm there, which is now named, and `before` has to show it too.
- **One version of the browser.** Chrome updated itself between `before` and `reviewed`. The programs are locked now, and the judge confirms nothing if one browser had two versions.
- **Obsidian** also runs with `before`, and has two more cases that should be fixed.
- **The record** has how each command ended, what the field reported meanwhile, the time of each step of the start, and what was on the screen if a browser did not come up.
- **Chromium** does not ask for the keychain of the Mac, so no question of macOS can stand in front of the page.
- **Two jobs for each Mac** in the full run, because one would have needed about 38 minutes, which is all it has.

## The second rehearsal

Commit `1337975`, macOS 26.7.3 on GitHub, run 51827109049, attempt 2. It does not count either.
Attempt 1 never got a Mac and wrote nothing.

`now` was valid and passed steps 0, 2, 7, 8 and 17 in each browser that has them: Chrome 159, Edge 159, Edge Dev with Chromium 161, Electron 45 and Safari 27.2.
The older code did each harm that "Red first" names. Each browser kept its version.

**Obsidian is not as marked.** The last line is not fixed, and Pim says nothing, in 2 of 2 tries and also in the 2 tries before.

- `before` does the same, so the check of the lines is not the reason. `before` also fails in this way in a middle line.
- The record says: the command is cancelled when Obsidian reports another focus, after 1.0 s, or 1.7 s in the first try. Nothing was written until then.
- The only line of a note is fixed at once. There Pim writes directly. In every later line it selects the word and types over it.
- Read from the code and not measured: Obsidian seems not to follow the selection that Pim asks for. Pim then waits, tries to copy, and the focus changes. A cancelled command gives no notice.
- `before` damaged both selections in Obsidian ("firstสวัสดีu"). `now` refuses both and says why.

The mark stays. Until Pim is repaired there, step 12 has no answer and part 1 is not confirmed for Obsidian.

## The full run

It is the run of the commit that brings this sentence, with the marks and the code of the second rehearsal.
Only the workflow has changed: four jobs, `full-1` and `full-2` on macOS 26 and on macOS 27, one after the other.
Obsidian is known not to be confirmed. Its mark stays, and it is not repaired in this phase.
A job that never got a Mac is started again alone, so that no other one is measured twice.
