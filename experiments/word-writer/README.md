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
The writer looks for it afterwards and says so, but it cannot see every case: a letter changed inside the word, or a deletion near the end of the text, can look right.
This experiment measures how long that moment is, forces such changes into it, and counts damage while keys and clicks come at random moments.

## Parts

- `Sources/WordWriter`: the writer, the counter of keys and clicks, and the TextEdit field.
- `Tests/WordWriterTests`: everything that can be tested without a window, with a stand-in field.
- `Sources/word-writer-run`: a program that opens TextEdit, types made-up sentences and measures.

The program posts keys to whatever is in front, so it stops at once on a Mac that is not a virtual one.
`.github/workflows/word-writer.yml` runs it on GitHub's Macs, for this branch only.

## Reading the log

Each `TRY` line is one try as JSON: the text before, the wanted text, the text after, the caret and what the writer said.
Each `ROW` line is one answer.
"Not answered" means that it could not be measured. It is never a pass.
