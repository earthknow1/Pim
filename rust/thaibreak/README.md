# thaibreak

Word boundaries exactly as ICU 79.1 finds them for `Intl.Segmenter('th', { granularity: 'word' })`.
No dependencies, no allocation, no global state, no network.

Rust: `thaibreak::word_breaks(&utf16, |end| ...)` or `word_break_list(&utf16)`.
Offsets are UTF-16 units.

Lao, Khmer, Burmese, Chinese, Japanese and Korean dictionaries are left out.
If such text comes in, `Info::other_dictionary` says that ICU may find more boundaries inside those runs.

## Data

`data/` holds ICU 79.1's own compiled tables and is checked in. To rebuild it for another ICU version:
`python3 gen-data.py <word.brk> <thaidict.dict> data` (kept with the port's report, outside this repository), then `gen-golden.mjs` with a Node of that ICU version, and compare again.
The generator stops if the format, the look-ahead rules or the dictionary encoding ever change.

Licence: `NOTICE.txt` must go with every copy that Pim ships.
