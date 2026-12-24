//! ICU's compiled word rules and the machine that runs them (`RuleBasedBreakIterator::handleNext`).
include!("../data/consts.rs");

static DATA: &[u8; 256 + STATES * CATEGORIES + STATES + RANGES * 4] =
    include_bytes!("../data/rules.bin");
const NEXT: usize = 256;
const ACCEPTING: usize = NEXT + STATES * CATEGORIES;
const RANGE: usize = ACCEPTING + STATES;
/// Category of the end of the text.
const END: u8 = 1;

/// The code point at `at` and the position after it. A lone surrogate stands for itself.
pub fn code_point(text: &[u16], at: usize) -> (u32, usize) {
    let unit = u32::from(text[at]);
    if unit & 0xfc00 == 0xd800 {
        if let Some(&low) = text.get(at + 1) {
            let low = u32::from(low);
            if low & 0xfc00 == 0xdc00 {
                return (0x10000 + ((unit & 0x3ff) << 10) + (low & 0x3ff), at + 2);
            }
        }
    }
    (unit, at + 1)
}

pub fn category(c: u32) -> u8 {
    if c < 0x80 {
        return DATA[c as usize];
    }
    if c & !0x7f == 0xe00 {
        return DATA[0x80 + (c & 0x7f) as usize];
    }
    let range = |i: usize| {
        let p = RANGE + i * 4;
        u32::from_le_bytes([DATA[p], DATA[p + 1], DATA[p + 2], DATA[p + 3]])
    };
    // The last range that starts at or before `c`. The first one starts at 0.
    let (mut low, mut high) = (0, RANGES);
    while high - low > 1 {
        let middle = (low + high) / 2;
        if range(middle) >> 8 <= c {
            low = middle;
        } else {
            high = middle;
        }
    }
    range(low) as u8
}

pub fn is_dictionary(category: u8) -> bool {
    category >= FIRST_DICTIONARY_CATEGORY
}

/// End of the segment that starts at `start` according to the rules alone, and whether the machine
/// has read a dictionary character. `start` must be inside the text.
pub fn rule_end(text: &[u16], start: usize) -> (usize, bool) {
    let (mut state, mut at, mut end) = (1, start, start);
    let mut dictionary = false;
    loop {
        let last = at >= text.len();
        let category = if last {
            END
        } else {
            let (c, next) = code_point(text, at);
            at = next;
            category(c)
        };
        dictionary |= !last && is_dictionary(category);
        state = usize::from(DATA[NEXT + state * CATEGORIES + usize::from(category)]);
        if DATA[ACCEPTING + state] != 0 {
            end = at;
        }
        if last || state == 0 {
            break;
        }
    }
    if end == start {
        // The rules always match one character. ICU steps over it if they ever did not.
        end = code_point(text, start).1;
    }
    (end, dictionary)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ranges_are_sorted_and_agree_with_the_direct_table() {
        let start = |i: usize| {
            u32::from_le_bytes(DATA[RANGE + i * 4..RANGE + i * 4 + 4].try_into().unwrap()) >> 8
        };
        assert_eq!(start(0), 0);
        assert!((1..RANGES).all(|i| start(i - 1) < start(i)));
        assert!((0..STATES * CATEGORIES).all(|i| usize::from(DATA[NEXT + i]) < STATES));
        assert!((0..=0x10ffff).all(|c| usize::from(category(c)) < CATEGORIES));
    }

    #[test]
    fn categories_are_those_of_icu() {
        // FNV-1a over the category of every code point, computed with ICU 79.1 by compare/check-sets.cpp.
        let hash = (0..=0x10ffff).fold(0xcbf2_9ce4_8422_2325_u64, |hash, c| {
            (hash ^ u64::from(category(c))).wrapping_mul(0x100_0000_01b3)
        });
        assert_eq!(hash, include!("../data/categories.in"));
    }

    #[test]
    fn surrogates() {
        assert_eq!(code_point(&[0xd83d, 0xde00], 0), (0x1f600, 2));
        assert_eq!(code_point(&[0xd83d], 0), (0xd83d, 1));
        assert_eq!(code_point(&[0xd83d, 0xd83d], 0), (0xd83d, 1));
        assert_eq!(code_point(&[0xde00, 0xd83d], 0), (0xde00, 1));
    }
}
