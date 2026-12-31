//! ICU's Thai algorithm (`ThaiBreakEngine::divideUpDictionaryRange`) and its dictionary.
//! The control flow follows the C++ step by step, because the order of its lookups decides the result.
//! Every character here is one UTF-16 unit, so ICU's separate counts of units and code points are one.

/// Words in a row that are "good enough".
const LOOKAHEAD: usize = 3;
/// A piece that is not a word joins the word before it only if that word is shorter than this.
const ROOT_COMBINE: usize = 3;
/// A piece that shares this much with a dictionary word does not join the word before it.
const PREFIX_COMBINE: usize = 3;
/// ICU leaves runs up to this length alone.
const SHORT: usize = 4;
const PAIYANNOI: u16 = 0x0e2f;
const MAIYAMOK: u16 = 0x0e46;

/// `[[:Thai:]&[:LineBreak=SA:]]`: the characters that ICU gives to its Thai engine.
pub fn is_thai(c: u16) -> bool {
    matches!(c, 0x0e01..=0x0e3a | 0x0e40..=0x0e4e)
}

fn is_mark(c: u16) -> bool {
    matches!(c, 0x0e31 | 0x0e34..=0x0e3a | 0x0e47..=0x0e4e)
}

fn can_end_word(c: u16) -> bool {
    !matches!(c, 0x0e31 | 0x0e40..=0x0e44)
}

fn can_begin_word(c: u16) -> bool {
    matches!(c, 0x0e01..=0x0e2e | 0x0e40..=0x0e44)
}

fn is_suffix(c: u16) -> bool {
    matches!(c, PAIYANNOI | MAIYAMOK)
}

/// Finds the boundaries inside `text`, which holds only characters that satisfy [`is_thai`].
/// The end of the run is not reported.
pub fn divide_thai(text: &[u16], mut found: impl FnMut(usize)) {
    let end = text.len();
    if end <= SHORT {
        return;
    }
    let mut words = [Candidates::default(); LOOKAHEAD];
    let mut n = 0; // Words found so far. `words[n % LOOKAHEAD]` holds the candidates for the next one.
    let mut at = 0;
    while at < end {
        let start = at;
        let mut length = 0;
        let count = words[n % LOOKAHEAD].look(text, &mut at);
        if count > 1 && at < end {
            // Choose the candidate that is followed by the most words, up to three in a row.
            'best: loop {
                if words[(n + 1) % LOOKAHEAD].look(text, &mut at) > 0 {
                    words[n % LOOKAHEAD].mark();
                    if at >= end {
                        break 'best;
                    }
                    loop {
                        if words[(n + 2) % LOOKAHEAD].look(text, &mut at) > 0 {
                            words[n % LOOKAHEAD].mark();
                            break 'best;
                        }
                        if !words[(n + 1) % LOOKAHEAD].back_up(&mut at) {
                            break;
                        }
                    }
                }
                if !words[n % LOOKAHEAD].back_up(&mut at) {
                    break;
                }
            }
        }
        if count > 0 {
            length = words[n % LOOKAHEAD].marked_length();
            at = start + length;
            n += 1;
        }

        // After a short word or none, a piece that is not a word is joined up to the next plausible start.
        if at < end && length < ROOT_COMBINE {
            let word_end = at;
            if words[n % LOOKAHEAD].look(text, &mut at) == 0
                && (length == 0 || words[n % LOOKAHEAD].prefix < PREFIX_COMBINE)
            {
                loop {
                    let previous = text[at];
                    at += 1;
                    if at >= end {
                        break;
                    }
                    if can_end_word(previous) && can_begin_word(text[at]) {
                        let here = at;
                        let next = words[(n + 1) % LOOKAHEAD].look(text, &mut at);
                        at = here;
                        if next > 0 {
                            break;
                        }
                    }
                }
                if length == 0 {
                    n += 1;
                }
            } else {
                at = word_end;
            }
        }

        // Never stop before a combining mark.
        while at < end && is_mark(text[at]) {
            at += 1;
        }

        // Paiyannoi and maiyamok belong to the word before them, unless a dictionary word starts there.
        if at < end {
            let word_end = at;
            if words[n % LOOKAHEAD].look(text, &mut at) == 0 {
                if text[at] == PAIYANNOI && !is_suffix(text[at - 1]) {
                    at += 1;
                }
                if at < end && text[at] == MAIYAMOK && text[at - 1] != MAIYAMOK {
                    at += 1;
                }
            } else {
                at = word_end;
            }
        }

        if at < end {
            found(at);
        }
    }
}

/// The dictionary words that start at one position (`PossibleWord`).
#[derive(Clone, Copy)]
struct Candidates {
    at: usize,
    count: usize,
    /// Characters read before the dictionary stopped, the one that did not fit included.
    prefix: usize,
    marked: usize,
    current: usize,
    lengths: [usize; 20],
}

impl Default for Candidates {
    fn default() -> Self {
        Self {
            at: usize::MAX,
            count: 0,
            prefix: 0,
            marked: 0,
            current: 0,
            lengths: [0; 20],
        }
    }
}

impl Candidates {
    /// Loads the words at `at`, selects the longest, moves `at` behind it and returns their number.
    fn look(&mut self, text: &[u16], at: &mut usize) -> usize {
        if self.at != *at {
            self.at = *at;
            (self.count, self.prefix) = matches(&text[*at..], &mut self.lengths);
        }
        self.current = self.count.saturating_sub(1);
        self.marked = self.current;
        if self.count > 0 {
            *at = self.at + self.lengths[self.current];
        }
        self.count
    }

    fn back_up(&mut self, at: &mut usize) -> bool {
        if self.current == 0 {
            return false;
        }
        self.current -= 1;
        *at = self.at + self.lengths[self.current];
        true
    }

    fn mark(&mut self) {
        self.marked = self.current;
    }

    fn marked_length(&self) -> usize {
        self.lengths[self.marked]
    }
}

/// Lengths of the dictionary words that `text` starts with, shortest first, and the characters read.
fn matches(text: &[u16], lengths: &mut [usize; 20]) -> (usize, usize) {
    let mut trie = Trie::default();
    let mut count = 0;
    for (i, &c) in text.iter().enumerate() {
        let step = trie.next((c - 0x0e00) as u8);
        if matches!(step, Step::Word | Step::LastWord) && count < lengths.len() {
            lengths[count] = i + 1;
            count += 1;
        }
        if matches!(step, Step::None | Step::LastWord) {
            return (count, i + 1);
        }
    }
    (count, text.len())
}

static DATA: &[u8] = include_bytes!("../data/thai.bin");

/// Position in ICU's `BytesTrie`. The format is described in ICU's bytestrie.h.
/// The dictionary is small enough that no jump or value needs the four and five byte forms.
#[derive(Clone, Copy, Default)]
struct Trie {
    at: usize,
    /// Bytes left of a linear match node.
    linear: usize,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Step {
    None,
    Prefix,
    Word,
    LastWord,
}

const MIN_LINEAR: u8 = 0x10;
const MIN_VALUE: u8 = 0x20;
const MAX_LINEAR_SEARCH: usize = 5;

impl Trie {
    fn next(&mut self, byte: u8) -> Step {
        if self.linear > 0 {
            if DATA[self.at] != byte {
                return Step::None;
            }
            self.at += 1;
            self.linear -= 1;
            return self.arrived();
        }
        let mut at = self.at;
        loop {
            let node = DATA[at];
            at += 1;
            if node < MIN_LINEAR {
                return self.branch(at, node, byte);
            }
            if node < MIN_VALUE {
                if DATA[at] != byte {
                    return Step::None;
                }
                self.at = at + 1;
                self.linear = usize::from(node - MIN_LINEAR);
                return self.arrived();
            }
            if node & 1 != 0 {
                return Step::None; // A final value: no longer word.
            }
            at += value(at, node).1;
        }
    }

    fn arrived(&self) -> Step {
        match DATA[self.at] {
            node if self.linear > 0 || node < MIN_VALUE => Step::Prefix,
            node if node & 1 == 0 => Step::Word,
            _ => Step::LastWord,
        }
    }

    fn branch(&mut self, mut at: usize, node: u8, byte: u8) -> Step {
        let mut length = usize::from(node);
        if length == 0 {
            length = usize::from(DATA[at]);
            at += 1;
        }
        length += 1;
        while length > MAX_LINEAR_SEARCH {
            let less = byte < DATA[at];
            let (jump, size) = delta(at + 1);
            at += 1 + size;
            if less {
                length >>= 1;
                at += jump;
            } else {
                length -= length >> 1;
            }
        }
        while length > 1 {
            let node = DATA[at + 1];
            let (jump, size) = value(at + 2, node);
            if DATA[at] == byte {
                if node & 1 != 0 {
                    self.at = at + 1;
                } else {
                    self.at = at + 2 + size + jump;
                }
                return self.arrived();
            }
            length -= 1;
            at += 2 + size;
        }
        if DATA[at] != byte {
            return Step::None;
        }
        self.at = at + 1;
        self.arrived()
    }
}

/// The value whose lead byte is `node` and whose other bytes start at `at`, and their number.
fn value(at: usize, node: u8) -> (usize, usize) {
    match usize::from(node >> 1) {
        lead if lead < 0x51 => (lead - 0x10, 0),
        lead if lead < 0x6c => ((lead - 0x51) << 8 | usize::from(DATA[at]), 1),
        lead => (
            (lead - 0x6c) << 16 | usize::from(DATA[at]) << 8 | usize::from(DATA[at + 1]),
            2,
        ),
    }
}

/// The jump that is stored at `at` and the bytes it takes.
fn delta(at: usize) -> (usize, usize) {
    match usize::from(DATA[at]) {
        lead if lead < 0xc0 => (lead, 1),
        lead if lead < 0xf0 => ((lead - 0xc0) << 8 | usize::from(DATA[at + 1]), 2),
        lead => (
            (lead - 0xf0) << 16 | usize::from(DATA[at + 1]) << 8 | usize::from(DATA[at + 2]),
            3,
        ),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::rules;

    /// Visits every path of the dictionary, so every node, jump and value is read once.
    fn all_words(trie: Trie, word: &mut Vec<u8>, found: &mut Vec<Vec<u8>>) {
        for byte in 0..=255 {
            let mut next = trie;
            let step = next.next(byte);
            if step == Step::None {
                continue;
            }
            word.push(byte);
            if step != Step::Prefix {
                found.push(word.clone());
            }
            if step != Step::LastWord {
                all_words(next, word, found);
            }
            word.pop();
        }
    }

    #[test]
    fn whole_dictionary_is_readable() {
        let mut found = Vec::new();
        all_words(Trie::default(), &mut Vec::new(), &mut found);
        assert!(found
            .iter()
            .flatten()
            .all(|&b| is_thai(0x0e00 + u16::from(b))));
        // FNV-1a over the words, computed from ICU 79.1's thaidict.txt by tools/check-dict.py.
        let mut hash = 0xcbf2_9ce4_8422_2325_u64;
        for &b in found.iter().flat_map(|w| w.iter().chain(&[0])) {
            hash = (hash ^ u64::from(b)).wrapping_mul(0x100_0000_01b3);
        }
        assert_eq!((found.len(), hash), include!("../data/words.in"));
    }

    #[test]
    fn thai_characters_are_dictionary_characters() {
        for c in 0..=0xffff {
            if is_thai(c) {
                assert!(rules::is_dictionary(rules::category(u32::from(c))));
            }
        }
    }
}
