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
| `rehearsal` | Runs the setup without the real writer: a control in which nobody writes, and each broken writer. |
| `ordinary 1`, `ordinary 2` | Half of the ordinary use each. |
| `others` | All other tests. |

## The marks

These marks were written down before the first number of the real writer, and they stay as they are.
They count for macOS 26 and for macOS 27, each alone.

A try is **right** when the whole text, the caret and one more typed letter are where they belong.
It is **refused** when nothing was written and everything else is right.
Anything else is **damaged**.
A **false alarm** is a writer that says "unsure" over a text that is right.

A test counts only after a broken writer has failed in the same setup, and only with enough tries.
Without that it is "not answered", never "passed".

| Test | What happens | Mark | Broken writer |
|---|---|---|---|
| T1 | Spotlight is open in front of the document, in turn with closed. | Open: 0 writes in 40. Closed: at least 38 of 40 right. | Always believes that the field has the keys. |
| T2a | Own test window. Six changes come between the last check and the call, 50 times each: letters in front, the same word in front, a letter inside the word, ⌥⌫, ⌘⌫, ⌘Z. | One ⌘Z repairs each. All are told, except a change inside the word, and a deletion with fewer letters behind it than the word has. Never a second write. | Reads only the same place again. |
| T2b | TextEdit in ordinary use: letters, Backspace, Return and clicks at random moments around the command, 3,000 commands, every fourth one an Undo. | 0 damaged, at least 2,700 right, at most 30 false alarms, at least 100 tries with autocorrect at work. The gap is at most 10 ms in 99 of 100. | Selects the word and types over it. At least 1 of 100 damaged. |
| T2c | ⌘⌫ or ⌘Z removes the word just before the last check, or just after it. | Before: 0 writes in 60. After: at least 100 damaged on purpose, and one ⌘Z repairs each. | Has no counter of keys. |
| T3 | One letter comes during the write, also during an Undo, in the own window and in TextEdit. | In each: no letter lost, doubled or misplaced, with at least 300 letters sent between the last check and the answer. | Selects the word and types over it. At least 10 of 30 damaged. |

T4, an app that refuses, answers late or never, or gets the command twice, needs no window and stands in the tests.

**The end.**
One damaged text in T1, T2b or T3, or one ⌘Z that does not repair in T2a or T2c, ends the run.
Then the cause is looked for and repaired once, and everything is counted again from zero.
After a second damage this writer is given up.

These values were also fixed before, after a look at TextEdit and without a number of the real writer:

- The first key of a person comes 1 ms before to 60 ms after the start of the command, and the next ones 5 to 60 ms later.
- The letter of T3 is sent 0 to 1.5 ms after the last check.
  In every second group of six tries the letter goes first and the call is held for 0 to 10 ms, because otherwise the letter nearly always comes second.

The gap cannot be seen from outside.
What is measured is a little longer: from the start of the last look to the end of the call.
The held calls of T3 are not part of that number.

The control without a writer shows whether the setup itself changes a text.
A fault of the setup is not damage by the writer, but it is told.

## Reading the log

Each `TRY` line is one try as JSON: the text before, the wanted text, the text if nothing is written, the text after, the caret, the keys with their times in milliseconds and what the writer said.
After each command one more letter is typed, a 5.
It stands in the text after and is counted in all carets, but not in the wanted text.
Each `ROW` line is one answer.
"Not answered" means that it could not be measured. It is never a pass.
`STOP` is damage that was not made on purpose.
