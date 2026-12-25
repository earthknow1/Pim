# Word writer

An experiment beside Pim.
The app does not use any of this code.

The question: can one word in a TextEdit document be replaced without ever harming the text around it, while a person goes on typing?

## How it writes

`WordWriter` makes one Accessibility call, `AXReplaceRangeWithText`.
The call names a place and a text.
It selects nothing, types nothing, uses no clipboard and leaves the caret with its letters.

Before the call it checks that the keys go to exactly this field, that text and caret are as they were when the change was offered, and that no key or click has come since.
Afterwards it reads the text back.
It never writes a second time to repair something.

The text can still move between the last check and the call.
Nothing rules that out, because the call names a place and not a word.
The writer looks for it afterwards and says so.
It cannot see one case: if the word itself changes in that moment, the text ends as wanted and that last change is lost.
This experiment measures how long the moment is, forces such changes into it, and counts damage while keys and clicks come at random moments.

## Parts

- `Sources/WordWriter`: the writer, the counter of keys and clicks, and the TextEdit field.
- `Tests/WordWriterTests`: everything that can be tested without a window, with a stand-in field.
- `Sources/word-writer-run`: a program that opens TextEdit, types made-up sentences and measures.

The program posts keys to whatever is in front, so it stops at once on a Mac that is not a virtual one.
`.github/workflows/word-writer.yml` runs it on GitHub's Macs, for this branch only.

| Part | What it does |
|---|---|
| `look` | Asks what TextEdit does and how long each step takes. |
| `opening` | Looks for the reason why TextEdit sometimes opens no further document. |
| `rehearsal` | Goes every way that the count will go, without the real writer: a control in which nobody writes, and each broken writer. |
| `control` | 1,500 tries of ordinary use in which nobody writes. |
| `ordinary 1`, `ordinary 2` | T2b, half each. |
| `others` | T1, T2a and T2c. |
| `letters` | T3. |

## The marks

These marks were written down before the first number of the real writer in this run.
Changes since the first version, all made on 25 December 2026 and still before that number, are listed below with their reasons.
They count for macOS 26 and for macOS 27, each alone.

A try is **right** when the whole text, the caret and one more typed letter are where they belong.
It is **refused** when nothing was written and everything else is right.
Anything else is **damaged**.
A **false alarm** is a writer that says "unsure" over a text that is right.
A **wrong word** is a writer that says "done" over a text without the new word, or "unchanged" over a text with it.

A test counts only after a broken writer has failed in the same setup, and only with enough tries.
Without that it is "not answered", never "passed".

| Test | What happens | Mark | Broken writer |
|---|---|---|---|
| T1 | Spotlight is open in front of the document, in turn with closed. 40 offers are older than the panel, half of them an Undo, and 20 are asked for while it is open. | Open: 0 writes in 60, also among tries that are thrown away. Closed: at least 38 of 40 right. | Always believes that the field has the keys. |
| T2a | Own test window. Six changes come between the last check and the call, 50 times each and 25 times more before an Undo: letters in front, the same word in front, a letter inside the word, ⌥⌫, ⌘⌫, ⌘Z. | At least 45 of the 50 harm the text. One ⌘Z repairs each. All are told, except a change inside the word, and a deletion with fewer letters behind it than the word has. Never a second call. | Reads only the same place again. |
| T2b | TextEdit in ordinary use: letters, Backspace, Return and clicks at random moments around the command, 3,000 commands, every fourth one an Undo. | 0 damaged, at least 2,700 right, at most 30 false alarms, 0 wrong words, never a second call, at least 100 tries with autocorrect at work. At least 30 keys arrive between the answer of the last look and the end of the call. The gap is at most 10 ms in 98 of 100, over all writes together. | Selects the word and types over it. At least 1 of 100 damaged. |
| T2c | ⌘⌫ or ⌘Z removes the word just before the last check, or just after it. Half of the commands are an Undo. | Before: 0 writes in 60. After: at least 100 damaged on purpose, and one ⌘Z repairs each. With one more letter typed before the ⌘Z, 50 times: the text from just before the call is back within two ⌘Z. | Has no counter of keys. |
| T3 | One letter comes during the write, also during an Undo, in the own window and in TextEdit. | In each: no letter lost, doubled or misplaced, with at least 300 letters sent between the last check and the answer. In the own window at least 100 letters come before the write and 100 behind it. | Writes the whole text back in one call. At least 10 of 30 damaged, and at most 1 of 10 without a letter. |

T4, an app that refuses, answers late or never, or gets the command twice, needs no window and stands in the tests.
These tests were also run against 33 writers with one broken place each, such as no comparison of the text, an Undo without checks, or a second call, and noticed every one.

**The end.**
One damaged text in T1, T2b or T3, one text that ⌘Z does not bring back in T2a or T2c, one write in T1 that is not void, or one write in T2c before the last check, ends the run.
Then the cause is looked for and repaired once, and everything is counted again from zero.
After a second damage this writer is given up.

**Whose fault it is.**
A wrong text after a call is always the writer's.
A wrong text without any call is the setup's, also one that nobody can read.
Then that part says nothing and is counted anew from zero.
A text that nobody can read after a call (empty, and a caret of -1) is not excused: the part is counted anew once and the result says so, and a second time it is damage by the writer.
In T2a and T2c a write counts also in a try that is thrown away: before the last check any write is damage, and otherwise a text that ⌘Z does not bring back.
One case is no damage, only in a try that is thrown away, behind the last check and after exactly one call: the text after ⌘Z is exactly the text from just before the call with the new word at its place, and that ⌘Z did take something back, so the text before it was another one.
Then the late change came after a right write, and ⌘Z took back the change.
If the log cannot show that ⌘Z took something back, it stays damage.
In T1 a new offer that is written while all letters typed for the panel stand in the document is void, because no panel had the keys.
That holds only if the question about the keyboard, asked just before the offer, was answered with "yes": `"keyboard":"yes"` in the `TRY` line.
Fewer than 55 open tries with the panel open on one macOS means that T1 is not answered there.
An older try counts there only if the writer made its offer.
A job that breaks off after its first `TRY` line keeps its damage. Without damage its part is counted anew. No part is counted anew more than once, whatever the reason.
A second count of a part without one of these reasons, or a third one, makes the whole result not passed.
A text that nobody can read after a call, in a part that was already counted anew for any reason, is damage.
After the one repair of the writer a new count begins, and each part has its one time again.
Nobody decides this case by case.

**Which run counts.**
The first run of the count, with its first attempt.
A later one counts only for a part that is counted anew by the rules above, and the result names it.
A job that wrote no `TRY` line, for example because GitHub had no free Mac, may run again, because nothing was counted in it.
A green job is not a pass: the saved tries decide.

These values were fixed too:

- The first key of a person comes 1 ms before to 60 ms after the start of the command, and the next ones 5 to 60 ms later.
- The letter of T3 is sent 0 to 1.5 ms after the last check.
  In two of three groups of six tries the letter goes first and the call is held for 0 to 30 ms, because otherwise the letter always comes second.

The gap cannot be seen from outside.
What is measured is a little longer: from the start of the last look to the end of the call.
The held calls of T3 are not part of that number.
Neither is the way of a key from the keyboard to the counter, about 1 ms here.

### What was changed before the first number, and why

A reader who did not build the writer checked the measurement and found the faults behind most of these changes.

- **Gap, 98 instead of 99 of 100** (25 December 2026).
  The earlier look at TextEdit had already shown 9 slow writes in 800 (1.1 %) when this was changed.
  So the old mark would have failed about by the toss of a coin, whatever the writer does.
  How much text is harmed follows the usual gap and not the few slow ones.
- **T1, which tries count** (25 December 2026).
  Only the document tells now whether the keys went to the panel.
  Before, the writer's own question decided it, so a wrong answer would have removed exactly the try that shows the fault.
- **T1, 60 instead of 40 open tries** (25 December 2026).
  There are 20 of each kind now: an older offer, an older offer for an Undo, and a new one.
  A new offer should be refused already when it is asked for, so only the older ones test the check before the call.
- **T2b, false alarms** (25 December 2026).
  Those of the write before an Undo count too, because before nobody would have seen them.
- **T3, another broken writer** (25 December 2026).
  The old one did not go through the same moment as the real one, so it could not show that the test sees a letter lost there.
- **T3, held calls** (25 December 2026).
  In two of three groups instead of one of two, and for up to 30 ms instead of 10.
  The first rehearsal of the new broken writer showed that a letter does harm only when it really comes first, and that this happened too seldom.
  The mark stayed.
  The test is harder where the letter comes first, and thinner where it comes behind the write: in TextEdit about 100 letters instead of about 160, by a reader's model.
  No mark guards that order in TextEdit. The own window has one, 100 letters.
- **T2a and T2c, which tries count** (25 December 2026).
  Only those in which the change really came in time, because without the change nothing is tested.
- **Undo** (25 December 2026).
  It is now part of T1, T2a and T2c, because an Undo writes too.
- **New marks** (25 December 2026).
  No wrong words, no second call, enough keys in the gap, both orders in T3, enough harmed texts in T2a, ⌘Z after one more letter.
  Without them a part could pass although it had tested too little, or although the writer had said something wrong.
- **⌘Z after one more letter** (25 December 2026).
  The first ⌘Z may take that letter together with the write.
  That is told and is no damage, because TextEdit always takes back a stretch of typing as one, and ⇧⌘Z brings it again.
  Text that stood there before the write must never stay lost.
- **The end, "one text that ⌘Z does not bring back" instead of "one ⌘Z that does not repair"** (25 December 2026).
  Only the tries with one more letter may need a second ⌘Z.
  In all others of T2a and T2c still one ⌘Z has to repair the text.
- **The end, writes** (25 December 2026).
  A write in T1 that is not void, and one in T2c before the last check, are named now too, because the program already stopped there.
- **Whose fault it is, and which run counts** (25 December 2026).
  Both sections are new.
  Before, nothing said when a part may be counted anew, and after a bad number that would have been an excuse.
  Another reader then found four gaps in them, and the rules for these were added on the same day: a text that nobody can read after a call, writes in tries that are thrown away, T1 without a panel and its smallest number of tries, and jobs that break off.
  The one case that is no damage was added with them.
  Without it, a deletion that comes too late would be blamed on a right write.
- **Autocorrect** (25 December 2026).
  It corrects words only. Capitals, quotes and dashes by themselves are off, because they changed sentences before the writer did anything.
  The offer comes only after the text stood still for 1 s, the sentences are all English, and the wrong words are as long as the right ones.
  So this part became gentler: it tests autocorrect behind a pause, with words of equal length.
- **The setup** (25 December 2026).
  It ends TextEdit when a document does not open, writes a line for every number, and does not sleep in the last 20 ms before a key.
  The reason for the closed documents was found: while macOS shows its small bubble with a correction, TextEdit opens no other document, and after Escape it goes on.

### What this run cannot show

- T2b shows that the call and ordinary keys do not disturb each other.
  None of its keys can move the word inside the short gap, so a writer that checks nothing passes T2b as well, and the rehearsal prints that.
  The checks are tested by T1, T2a and T2c only.
- "Never damages" is not a possible answer.
  When the word is removed inside the gap, the text is harmed, and T2c does that on purpose.
  The question is whether that is rare, told, and repaired by ⌘Z.
- 0 damaged of 3,000 means at most 1 in 1,000 with a certainty of 95 %, for these keys, short plain texts, posted keys instead of a keyboard, and the virtual Macs of GitHub with the macOS versions that the log names.
- Not tested: a panel that is just opening, an accent that is still unfinished when the call comes, a correction by macOS exactly in the gap, a call that arrives seconds later while the person types on, and input that no key or click announces, such as text dropped from another app.

The control without a writer shows how often the setup itself changes a text.

## Reading the log

Each `TRY` line is one try as JSON: the text before, the wanted text, the text if nothing is written, the text after, the caret, the keys with their times in milliseconds and what the writer said.
After each command one more letter is typed, a 5.
It stands in the text after and is counted in all carets, but not in the wanted text.
Each `ROW` line is one answer.
Each number that did not become a try has a line too, with the reason.
"Not answered" means that it could not be measured. It is never a pass.
`STOP` is damage that was not made on purpose, `VOID` a fault of the setup.
The program ends with 3 after either of them, with 1 when its time is up, and with 4 when another row is not as wanted.
T2b is an exception: there only damage and too few tries are not as wanted.
A missed mark, such as too many false alarms or too long a gap, stands in the row and still ends with 0.
So a 0 is not a pass.
