//! The engine segments projected keyboard runs, never arbitrary field text.
//! These use Thai and non-dictionary symbols only. No ICU library is loaded.
pub fn split(text: &[u16]) -> Vec<(usize, usize)> {
    let mut start = 0;
    let mut spans = Vec::new();
    thaibreak::word_breaks(text, |end| {
        spans.push((start, end));
        start = end;
    });
    spans
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn empty_and_malformed_utf16() {
        assert!(split(&[]).is_empty());
        let t = [0xd800, 0xd83d, 0xde00, 0xdc00, 0xe01];
        let runs = split(&t);
        assert_eq!(runs.first().unwrap().0, 0);
        assert_eq!(runs.last().unwrap().1, t.len());
        assert!(runs.iter().all(|&(a, b)| a < b && b != 2));
    }

    #[test]
    fn mapped_keys_do_not_need_other_dictionaries() {
        let m = crate::model();
        for c in 33u8..=126 {
            let mapped = m.flip(c as u16, crate::E);
            assert!(!thaibreak::word_breaks(&[mapped; 8], |_| {}).other_dictionary);
        }
    }

    #[test]
    fn maximum_length_runs_progress_without_materializing_breaks() {
        for unit in ['ก' as u16, 0xd800] {
            let text = vec![unit; thaibreak::MAX_UNITS];
            let mut last = 0;
            let info = thaibreak::word_breaks(&text, |end| {
                assert!(last < end && end <= text.len());
                last = end;
            });
            assert_eq!(last, text.len());
            assert!(!info.other_dictionary);
        }
    }
}
