//! Word boundaries exactly as ICU 79.1 finds them (`Intl.Segmenter('th', { granularity: 'word' })`).
//!
//! Three parts, all taken from ICU 79.1:
//! * its compiled word rules (`data/rules.bin`, from `word.brk`), run by [`rule_end`],
//! * its Thai dictionary (`data/thai.bin`, the byte trie of `thaidict.dict`), read by [`Trie`],
//! * its Thai algorithm (`ThaiBreakEngine` in `dictbe.cpp`), in [`divide_thai`].
//!
//! Lao, Khmer, Burmese, Chinese, Japanese and Korean need other dictionaries, which are left out.
//! ICU may find more boundaries inside such runs, and [`Info::other_dictionary`] says when that is possible.
//!
//! No allocation, no global state, no `unsafe`. Any sequence of UTF-16 units is valid input.

mod rules;
mod thai;

/// The longest text for which the result was compared with ICU's.
/// ICU itself stops dividing a run when its list of boundaries reaches 2^28 entries.
pub const MAX_UNITS: usize = 1 << 24;

/// What [`word_breaks`] reports besides the boundaries.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Info {
    /// Some segment of two units or more has characters of a script whose dictionary is left out,
    /// so ICU may find more boundaries inside that run. All boundaries reported are ICU's all the same.
    /// While this is false they are all the boundaries of ICU 79.1.
    pub other_dictionary: bool,
}

/// Calls `found` with the end of every segment, in ascending order. The last one is `text.len()`.
/// Empty text has no segments.
pub fn word_breaks(text: &[u16], mut found: impl FnMut(usize)) -> Info {
    let mut info = Info::default();
    let mut start = 0;
    while start < text.len() {
        let (end, dictionary) = rules::rule_end(text, start);
        // ICU asks a dictionary only about segments longer than one unit.
        if dictionary && end - start > 1 {
            let mut at = start;
            while at < end {
                if thai::is_thai(text[at]) {
                    let from = at;
                    while at < end && thai::is_thai(text[at]) {
                        at += 1;
                    }
                    thai::divide_thai(&text[from..at], |position| found(from + position));
                } else {
                    let (c, next) = rules::code_point(text, at);
                    info.other_dictionary |= rules::is_dictionary(rules::category(c));
                    at = next;
                }
            }
        }
        found(end);
        start = end;
    }
    info
}

/// The boundaries of `text` as a list, without 0.
pub fn word_break_list(text: &[u16]) -> Vec<usize> {
    let mut list = Vec::new();
    word_breaks(text, |end| list.push(end));
    list
}
