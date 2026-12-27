use crate::model::CharacterModel;
use std::collections::HashMap;

pub const READ_LIMIT: usize = 512;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u32)]
pub enum Layout {
    English = 1,
    Thai = 2,
}

impl Layout {
    pub fn from_id(id: u32) -> Option<Self> {
        match id {
            1 => Some(Self::English),
            2 => Some(Self::Thai),
            _ => None,
        }
    }
    fn mapping<'a>(self, english: &'a Mapping, thai: &'a Mapping) -> &'a Mapping {
        match self {
            Self::English => english,
            Self::Thai => thai,
        }
    }

    pub fn opposite(self) -> Self {
        match self {
            Self::English => Self::Thai,
            Self::Thai => Self::English,
        }
    }
}

pub type Mapping = HashMap<char, String>;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct TextRange {
    pub location: usize,
    pub length: usize,
}

#[derive(Debug, PartialEq, Eq)]
pub struct ConversionSpan {
    pub range: TextRange,
    pub extended: bool,
}

#[derive(Debug, PartialEq, Eq)]
pub struct Candidate {
    pub range: TextRange,
    pub converted: String,
    pub layout: Layout,
}

#[derive(Debug, PartialEq, Eq)]
pub enum Reading {
    Genuine,
    Whole,
    Tail(usize),
}

#[derive(Clone, Copy)]
pub struct Thresholds {
    pub auto: f64,
    pub suggest: f64,
    pub cut_penalty: f64,
}

#[derive(Clone, Copy)]
pub struct DetectionOptions {
    pub suggest: bool,
    pub truncated: bool,
    pub on_space: bool,
    pub thresholds: Thresholds,
}

impl Default for DetectionOptions {
    fn default() -> Self {
        Self {
            suggest: false,
            truncated: false,
            on_space: true,
            thresholds: Thresholds::default(),
        }
    }
}

impl Default for Thresholds {
    fn default() -> Self {
        Self {
            auto: 3.0,
            suggest: 2.0,
            cut_penalty: 1.0,
        }
    }
}

pub struct Engine {
    english: Option<CharacterModel>,
    thai: Option<CharacterModel>,
    words: Vec<String>,
}

impl Engine {
    pub fn new(english: &[u8], thai: &[u8], words: &str) -> Self {
        let unavailable = Self {
            english: None,
            thai: None,
            words: Vec::new(),
        };
        // The models alone would convert commands and names that only the list protects.
        if english.is_empty() || thai.is_empty() || words.trim().is_empty() {
            return unavailable;
        }
        let mut words: Vec<_> = words.lines().map(|s| s.trim().to_lowercase()).collect();
        words.sort_unstable();
        words.dedup();
        let Some(english) = CharacterModel::parse(english) else {
            return unavailable;
        };
        let Some(thai) = CharacterModel::parse(thai) else {
            return unavailable;
        };
        Self {
            english: Some(english),
            thai: Some(thai),
            words,
        }
    }

    pub fn available(&self) -> bool {
        self.english.is_some() && self.thai.is_some()
    }

    fn model(&self, layout: Layout) -> Option<&CharacterModel> {
        match layout {
            Layout::English => self.english.as_ref(),
            Layout::Thai => self.thai.as_ref(),
        }
    }

    pub fn reading(
        &self,
        word: &str,
        layout: Layout,
        mapping: &Mapping,
        margin: f64,
        cut_penalty: f64,
    ) -> Reading {
        match self.reading_tail(word, layout, mapping, margin, cut_penalty) {
            None => Reading::Genuine,
            Some(tail) if tail.len() == word.len() => Reading::Whole,
            Some(tail) => Reading::Tail(word[..word.len() - tail.len()].encode_utf16().count()),
        }
    }

    fn reading_tail<'a>(
        &self,
        word: &'a str,
        layout: Layout,
        mapping: &Mapping,
        margin: f64,
        cut_penalty: f64,
    ) -> Option<&'a str> {
        let (Some(own), Some(opposite), Some(converted)) = (
            self.model(layout),
            self.model(layout.opposite()),
            convert(word, mapping, false),
        ) else {
            return None;
        };
        let scalars: Vec<_> = word.chars().collect();
        let other: Vec<_> = converted.chars().collect();
        let mut best = (opposite.score(&other) - own.score(&scalars), 0);
        if layout == Layout::Thai && other.len() == scalars.len() {
            let typed = own.scores(&scalars, true);
            let unsplit = own.length_probability(scalars.len());
            let mut tail = typed.ends[scalars.len()];
            for cut in (1..scalars.len()).rev() {
                tail += typed.letters[cut];
                if scalars.len() - cut < 2 {
                    continue;
                }
                if scalars.len() - cut > 40 {
                    break;
                }
                let gain =
                    opposite.score(&other[cut..]) + typed.ends[cut] - tail + unsplit - cut_penalty;
                if gain > best.0 {
                    best = (gain, cut);
                }
            }
        }
        if best.0 <= margin || !best.0.is_finite() {
            return None;
        }
        let cut: usize = scalars[..best.1].iter().map(|c| c.len_utf8()).sum();
        Some(&word[cut..])
    }

    pub fn detect(
        &self,
        text: &str,
        english_map: &Mapping,
        thai_map: &Mapping,
        options: DetectionOptions,
    ) -> Option<Candidate> {
        let DetectionOptions {
            suggest,
            truncated,
            on_space,
            thresholds,
        } = options;
        let length = text.encode_utf16().take(READ_LIMIT + 1).count();
        if length > READ_LIMIT {
            return None;
        }
        let line = after_hard_boundary(text);
        let body = insertion_body(line)?;
        let trailing = &line[body.len()..];
        let completed = !trailing.is_empty();
        let truncated = truncated && line.len() == text.len();
        let words = words(body)
            .rev()
            .filter(|word| !truncated || start_of(body, word) != 0);
        let last = words.clone().next()?;
        let layout = word_script(last)?;
        if !completed
            && (suggest
                || layout == Layout::Thai
                || on_space
                || self.has_continuation(&last.to_lowercase()))
        {
            return None;
        }
        let mapping = layout.mapping(english_map, thai_map);
        let margin = if suggest {
            thresholds.suggest
        } else {
            thresholds.auto
        };
        // A completed, ambiguous two-letter tail can use the weaker threshold only
        // when a directly adjacent word already meets the Auto threshold.
        let weak_tail = !suggest
            && completed
            && layout == Layout::English
            && last.len() == 2
            && words.clone().nth(1).is_some_and(|previous| {
                word_script(previous) == Some(layout)
                    && one_space_between(body, previous, last)
                    && !self.protected_token(previous, english_map)
                    && self.reading_tail(previous, layout, mapping, margin, thresholds.cut_penalty)
                        == Some(previous)
            });
        let mut start = None;
        for (index, word) in words.enumerate() {
            if word_script(word) != Some(layout) || self.protected_token(word, english_map) {
                break;
            }
            let word_margin = if index == 0 && weak_tail {
                thresholds.suggest
            } else {
                margin
            };
            let Some(tail) =
                self.reading_tail(word, layout, mapping, word_margin, thresholds.cut_penalty)
            else {
                break;
            };
            start = Some(start_of(body, tail));
            if tail.len() != word.len() {
                break;
            }
        }
        let source = &body[start?..];
        source.chars().nth(1)?;
        let mut converted = convert(source, mapping, false)?;
        converted.push_str(trailing);
        let start = text[..start_of(text, source)].encode_utf16().count();
        Some(Candidate {
            range: TextRange {
                location: start,
                length: length - start,
            },
            converted,
            layout,
        })
    }

    pub fn conversion_span(
        &self,
        text: &str,
        truncated: bool,
        english_map: &Mapping,
        thai_map: &Mapping,
        thresholds: Thresholds,
        active_layout: Option<Layout>,
    ) -> Option<ConversionSpan> {
        let line = after_hard_boundary(text);
        let truncated = truncated && line.len() == text.len();
        let body = insertion_body(line)?;
        let mut words = words(body).rev();
        let last = words.next()?;
        if standalone_number(last) {
            return None;
        }
        let (source, source_layout) = if let Some((suffix, layout)) = insertion_suffix(body) {
            (suffix, Some(layout))
        } else {
            let mapping = active_layout?.mapping(english_map, thai_map);
            let suffix = &line[start_of(line, last)..];
            if !last.chars().all(is_neutral)
                || (truncated && last.len() == body.len())
                || list_marker(line, last)
                || convert(suffix, mapping, false)? == suffix
            {
                return None;
            }
            (last, None)
        };
        if source_layout == Some(Layout::Thai) {
            if let Some(tail) = self
                .reading_tail(source, Layout::Thai, thai_map, 0.0, thresholds.cut_penalty)
                .filter(|tail| tail.len() < source.len())
            {
                return Some(ConversionSpan {
                    range: suffix_range(text, start_of(text, tail)),
                    extended: false,
                });
            }
        }
        if source.len() == body.len() && truncated {
            return None;
        }
        let mut start = source;
        if let Some(layout) = source_layout
            .or(active_layout)
            .filter(|_| last.len() == source.len())
        {
            let mapping = layout.mapping(english_map, thai_map);
            let reading = |word| {
                self.reading_tail(
                    word,
                    layout,
                    mapping,
                    thresholds.suggest,
                    thresholds.cut_penalty,
                )
            };
            let mut right_whole = source_layout.is_some() && reading(last) == Some(last);
            let mut right = last;
            let mut pending = false;
            for word in words {
                if (truncated && start_of(line, word) == 0)
                    || self.protected_token(word, english_map)
                    || list_marker(line, word)
                {
                    break;
                }
                let single_space = one_space_between(line, word, right);
                let same_layout = word_script(word) == Some(layout);
                let ambiguous = ambiguous_bridge(word, layout, same_layout, mapping);
                if pending && (!single_space || ambiguous) {
                    break;
                }
                match same_layout.then(|| reading(word)).flatten() {
                    Some(tail) if tail.len() == word.len() => {
                        start = word;
                        right_whole = !ambiguous;
                        pending = false;
                    }
                    Some(tail) if !pending => {
                        start = tail;
                        break;
                    }
                    None if right_whole && !pending && single_space && ambiguous => {
                        right_whole = false;
                        pending = true;
                    }
                    _ => break,
                }
                right = word;
            }
        }
        Some(ConversionSpan {
            range: suffix_range(text, start_of(text, start)),
            extended: start_of(body, start) != start_of(body, source),
        })
    }

    /// Repairs a mixed-script Selection and returns the unanimous source layout, if any.
    pub fn repair_mixed(
        &self,
        text: &str,
        english_map: &Mapping,
        thai_map: &Mapping,
        thresholds: Thresholds,
    ) -> Option<(String, Option<Layout>)> {
        if !text.chars().any(|c| script(c) == Some(Layout::Thai))
            || !text.chars().any(|c| script(c) == Some(Layout::English))
        {
            return None;
        }
        let flip = |word| {
            let layout = word_script(word)?;
            let mapping = layout.mapping(english_map, thai_map);
            let tail = self.reading_tail(
                word,
                layout,
                mapping,
                thresholds.suggest,
                thresholds.cut_penalty,
            )?;
            let mut converted = word[..word.len() - tail.len()].to_owned();
            converted.push_str(&convert(tail, mapping, false)?);
            (converted != word).then_some((converted, layout))
        };
        let mut tokens = selection_parts(text)
            .map(|(word, code)| {
                let protected =
                    code || list_marker(text, word) || self.protected_token(word, english_map);
                SelectionToken {
                    word,
                    protected,
                    flip: (!protected).then(|| flip(word)).flatten(),
                }
            })
            .peekable();

        let mut output = String::with_capacity(text.len());
        let mut cursor = 0;
        let mut source_layout = None;
        let mut unanimous = true;
        let mut previous: Option<SelectionToken<'_>> = None;
        while let Some(token) = tokens.next() {
            let word = token.word;
            let start = start_of(text, word);
            output.push_str(&text[cursor..start]);
            cursor = start + word.len();
            // A bridge uses both independently converted neighbors as evidence.
            let mut bridge = || {
                let left = previous.as_ref()?;
                let right = tokens.peek()?;
                let (_, layout) = left.flip.as_ref()?;
                let (_, right_layout) = right.flip.as_ref()?;
                let mapping = layout.mapping(english_map, thai_map);
                if layout != right_layout
                    || !one_space_between(text, left.word, word)
                    || !one_space_between(text, word, right.word)
                    || !ambiguous_bridge(word, *layout, word_script(word) == Some(*layout), mapping)
                {
                    return None;
                }
                let converted = convert(word, mapping, false)?;
                (converted != word).then_some((converted, *layout))
            };
            let bridged = if token.flip.is_none() && !token.protected {
                bridge()
            } else {
                None
            };
            let flip = token.flip.as_ref().or(bridged.as_ref());
            if let Some((converted, layout)) = flip {
                output.push_str(converted);
                unanimous &= *source_layout.get_or_insert(*layout) == *layout;
            } else {
                output.push_str(word);
            }
            previous = Some(token);
        }
        output.push_str(&text[cursor..]);
        (output != text).then_some((output, source_layout.filter(|_| unanimous)))
    }

    fn known_word(&self, word: &str) -> bool {
        let lower = word.to_ascii_lowercase();
        self.words.binary_search(&lower).is_ok()
    }

    fn protected_token(&self, word: &str, english_map: &Mapping) -> bool {
        if hard_code_shape(word) || secret(word) || standalone_number(word) {
            return true;
        }
        if word_script(word) != Some(Layout::English) {
            return false;
        }
        let thai_beats = |source, english| self.thai_beats_english(source, english, english_map);
        if let Some(command) = word.strip_prefix('/') {
            let known_command = command.split('-').all(|part| {
                part.bytes().all(|c| c.is_ascii_alphabetic())
                    && (matches!(part, "ls" | "cd" | "pwd" | "grill")
                        || (part.len() >= 3 && self.known_word(part)))
            });
            let english = if command.len() <= 2 {
                word.to_owned()
            } else {
                command.replace('-', " ")
            };
            return known_command || !thai_beats(word, &english);
        }
        if let Some((left, right)) = word.split_once('/') {
            let english = if left.len() > 1 && right.len() > 1 {
                word.replace('/', " ")
            } else {
                word.to_owned()
            };
            return !thai_beats(word, &english);
        }
        if self.english_transposition(word, english_map) {
            return true;
        }
        if !word.as_bytes().first().is_some_and(u8::is_ascii_alphabetic)
            || !word.bytes().all(|c| c.is_ascii_alphanumeric())
        {
            return false;
        }
        let letters = word.bytes().filter(u8::is_ascii_alphabetic);
        if letters.clone().count() >= 2 && letters.clone().all(|c| c.is_ascii_uppercase()) {
            const ACRONYMS: &[&str] = &[
                "API", "URL", "HTTP", "HTTPS", "JSON", "SQL", "SDK", "CLI", "SSH", "DNS", "TCP",
                "UDP", "CPU", "RAM", "GPU", "UI", "UX", "AI", "PR", "CI", "CD", "OS", "ID", "EOF",
                "NULL", "TRUE", "FALSE", "README", "TODO", "FIXME",
            ];
            return ACRONYMS.contains(&word) || self.known_word(word) || !thai_beats(word, word);
        }
        let mut parts = Vec::new();
        let mut start = 0;
        for (i, pair) in word.as_bytes().windows(2).enumerate() {
            if pair[0].is_ascii_lowercase() && pair[1].is_ascii_uppercase() {
                parts.push(&word[start..=i]);
                start = i + 1;
            }
        }
        if parts.is_empty() {
            return false;
        }
        parts.push(&word[start..]);
        parts.iter().any(|part| {
            part.len() >= 2
                && (self.known_word(part)
                    || matches!(part.to_ascii_lowercase().as_str(), "id" | "url"))
        }) && !thai_beats(word, &parts.join(" "))
    }

    fn thai_beats_english(&self, source: &str, english: &str, mapping: &Mapping) -> bool {
        let (Some(thai_model), Some(english_model), Some(converted)) =
            (&self.thai, &self.english, convert(source, mapping, false))
        else {
            return false;
        };
        let english_score: f64 = english
            .split_whitespace()
            .map(|part| english_model.score(&part.chars().collect::<Vec<_>>()))
            .sum();
        thai_model.score(&converted.chars().collect::<Vec<_>>()) > english_score
    }

    fn english_transposition(&self, word: &str, mapping: &Mapping) -> bool {
        if !(3..=5).contains(&word.len()) || !word.bytes().all(|c| c.is_ascii_lowercase()) {
            return false;
        }
        let (Some(english), Some(thai)) = (&self.english, &self.thai) else {
            return false;
        };
        let mut letters = word.as_bytes().to_vec();
        for i in 0..letters.len() - 1 {
            letters.swap(i, i + 1);
            let candidate = std::str::from_utf8(&letters).expect("ASCII letters");
            // A rare dictionary hit (e.g. doy) should not beat a clear Thai reading (กัน).
            if candidate != word
                && self
                    .words
                    .binary_search_by(|entry| entry.as_str().cmp(candidate))
                    .is_ok()
            {
                if let Some(converted) = convert(word, mapping, false) {
                    if english.score(&candidate.chars().collect::<Vec<_>>())
                        >= thai.score(&converted.chars().collect::<Vec<_>>())
                    {
                        return true;
                    }
                }
            }
            letters.swap(i, i + 1);
        }
        false
    }

    fn has_continuation(&self, prefix: &str) -> bool {
        let index = self.words.partition_point(|word| word.as_str() < prefix);
        self.words
            .get(index)
            .is_some_and(|word| word.starts_with(prefix))
    }
}

pub fn script(c: char) -> Option<Layout> {
    if ('\u{0e00}'..='\u{0e7f}').contains(&c) {
        Some(Layout::Thai)
    } else if c.is_ascii_alphabetic() {
        Some(Layout::English)
    } else {
        None
    }
}

pub fn is_neutral(c: char) -> bool {
    c.is_ascii_graphic() && !c.is_ascii_alphabetic()
}

fn word_script(word: &str) -> Option<Layout> {
    let mut layout = None;
    if word.chars().all(|c| in_script(c, &mut layout)) {
        layout
    } else {
        None
    }
}

fn in_script(c: char, layout: &mut Option<Layout>) -> bool {
    match script(c) {
        Some(current) => *layout.get_or_insert(current) == current,
        None => c.is_ascii_graphic(),
    }
}

fn is_inline_space(c: char) -> bool {
    matches!(c, ' ' | '\u{a0}')
}

fn one_space_between(text: &str, left: &str, right: &str) -> bool {
    let end = start_of(text, left) + left.len();
    matches!(&text[end..start_of(text, right)], " " | "\u{a0}")
}

fn is_hard_marker(c: char) -> bool {
    matches!(c, '\u{200b}' | '\u{fffc}' | '\u{feff}')
}

fn is_line_break(c: char) -> bool {
    matches!(c, '\n' | '\r' | '\u{85}' | '\u{2028}' | '\u{2029}')
}

fn is_hard_boundary(c: char) -> bool {
    is_hard_marker(c) || is_line_break(c)
}

fn after_hard_boundary(text: &str) -> &str {
    text.rsplit(is_hard_boundary).next().unwrap_or(text)
}

fn insertion_body(text: &str) -> Option<&str> {
    let body = text.strip_suffix(is_inline_space).unwrap_or(text);
    let last = body.chars().next_back()?;
    (script(last).is_some() || is_neutral(last)).then_some(body)
}

pub fn insertion_range(text: &str, truncated: bool) -> Option<TextRange> {
    let body = insertion_body(text)?;
    let (suffix, _) = insertion_suffix(body)?;
    let start = start_of(text, suffix);
    (!truncated || start != 0).then(|| suffix_range(text, start))
}

fn insertion_suffix(body: &str) -> Option<(&str, Layout)> {
    let mut layout = None;
    let (start, _) = body
        .char_indices()
        .rev()
        .take_while(|&(_, c)| in_script(c, &mut layout))
        .last()?;
    Some((&body[start..], layout?))
}

fn suffix_range(text: &str, start: usize) -> TextRange {
    TextRange {
        location: text[..start].encode_utf16().count(),
        length: text[start..].encode_utf16().count(),
    }
}

fn start_of(text: &str, part: &str) -> usize {
    // These slices come from the same original string.
    part.as_ptr().addr() - text.as_ptr().addr()
}

fn is_word_boundary(c: char) -> bool {
    c.is_whitespace() || is_hard_marker(c)
}

fn words(text: &str) -> impl DoubleEndedIterator<Item = &str> + Clone {
    text.split(is_word_boundary).filter(|word| !word.is_empty())
}

struct SelectionToken<'a> {
    word: &'a str,
    protected: bool,
    flip: Option<(String, Layout)>,
}

fn selection_parts(text: &str) -> impl Iterator<Item = (&str, bool)> {
    let mut tildes = tilde_openings(text);
    let mut rest = text;
    std::iter::from_fn(move || {
        if rest.is_empty() {
            return None;
        }
        let start = start_of(text, rest);
        // A previous code span may have consumed several candidate openings.
        while tildes.last().is_some_and(|&opening| opening < start) {
            tildes.pop();
        }
        let limit = tildes.last().copied().unwrap_or(text.len());
        let opening = text[start..limit].find('`').map_or(limit, |i| start + i);
        let Some(&marker) = text.as_bytes().get(opening) else {
            return Some((std::mem::take(&mut rest), ""));
        };
        let length = marker_run(&text[opening..], marker);
        let end = fenced_code_end(text, opening, marker, length)
            .unwrap_or_else(|| inline_code_end(text, opening + length, length));
        let plain = &text[start..opening];
        let code = &text[opening..end];
        rest = &text[end..];
        Some((plain, code))
    })
    .flat_map(|(plain, code)| {
        words(plain)
            .map(|word| (word, false))
            .chain((!code.is_empty()).then_some((code, true)))
    })
}

fn marker_run(text: &str, marker: u8) -> usize {
    text.bytes().take_while(|&b| b == marker).count()
}

fn tilde_openings(text: &str) -> Vec<usize> {
    let mut openings = Vec::new();
    if !text.contains("~~~") {
        return openings;
    }
    // Check for a possible closer in reverse so unmatched openers never rescan the suffix.
    let mut longest_close = 0;
    for line in text.rsplit(['\n', '\r']) {
        let fence = line.trim_matches(list_space);
        let length = marker_run(fence, b'~');
        if length >= 3 && length <= longest_close {
            openings.push(start_of(text, fence));
        }
        if length == fence.len() {
            longest_close = longest_close.max(length);
        }
    }
    openings
}

fn fenced_code_end(text: &str, opening: usize, marker: u8, length: usize) -> Option<usize> {
    if length < 3
        || !text[..opening]
            .chars()
            .rev()
            .take_while(|&c| !matches!(c, '\n' | '\r'))
            .all(list_space)
    {
        return None;
    }
    let after = opening + length;
    let mut lines = text[after..].split_inclusive(['\n', '\r']);
    let opening_line = lines.next().unwrap_or("");
    if marker == b'`' && opening_line.contains('`') {
        return None;
    }
    let mut offset = after + opening_line.len();
    for line in lines {
        let contents = line.trim_end_matches(['\n', '\r']);
        let fence = contents.trim_matches(list_space);
        if fence.len() >= length && marker_run(fence, marker) == fence.len() {
            return Some(offset + contents.len());
        }
        offset += line.len();
    }
    Some(text.len())
}

fn inline_code_end(text: &str, mut end: usize, length: usize) -> usize {
    while let Some(offset) = text[end..].find('`') {
        end += offset;
        let close_length = marker_run(&text[end..], b'`');
        end += close_length;
        if close_length == length {
            return end;
        }
    }
    text.len()
}

fn list_space(c: char) -> bool {
    is_inline_space(c) || c == '\t'
}

fn list_marker(text: &str, word: &str) -> bool {
    let start = start_of(text, word);
    matches!(word, "-" | "*" | "+")
        && text[start + word.len()..].starts_with(list_space)
        && text[..start]
            .chars()
            .rev()
            .find(|&c| !list_space(c))
            .is_none_or(is_hard_boundary)
}

fn standalone_number(word: &str) -> bool {
    after_number(word) == Some("")
}

fn after_number(text: &str) -> Option<&str> {
    // Match YYYY-MM-DD by shape alone, before stripping any sign or currency prefix.
    if let Some((date, rest)) = text.split_at_checked(10) {
        if date.bytes().enumerate().all(|(i, byte)| match i {
            4 | 7 => byte == b'-',
            _ => byte.is_ascii_digit(),
        }) {
            return Some(rest);
        }
    }
    let digits = text.strip_prefix(['+', '-', '$']).unwrap_or(text);
    fn after_digits(text: &str) -> Option<&str> {
        let rest = text.trim_start_matches(|c: char| c.is_ascii_digit());
        (rest.len() < text.len()).then_some(rest)
    }
    let mut rest = after_digits(digits)?;
    while let Some(next) = rest.strip_prefix(['.', ',', ':']).and_then(after_digits) {
        rest = next;
    }
    Some(rest.strip_prefix('%').unwrap_or(rest))
}

fn ambiguous_word(word: &str, layout: Layout, mapping: &Mapping) -> bool {
    if layout == Layout::Thai {
        return word.chars().nth(2).is_none()
            && convert(word, mapping, false).is_some_and(|english| ambiguous_english(&english));
    }
    ambiguous_english(word)
}

fn ambiguous_english(english: &str) -> bool {
    const AMBIGUOUS: &[&str] = &[
        "me", "ok", "a", "in", "to", "is", "on", "of", "at", "no", "so", "do", "go", "we", "it",
        "my", "lo", "mo",
    ];
    english == "I"
        || (english.len() <= 2 && AMBIGUOUS.contains(&english.to_ascii_lowercase().as_str()))
}

fn ambiguous_bridge(word: &str, layout: Layout, same_layout: bool, mapping: &Mapping) -> bool {
    (same_layout && ambiguous_word(word, layout, mapping))
        || (layout == Layout::English && neutral_thai(word, mapping))
}

fn neutral_thai(word: &str, english_map: &Mapping) -> bool {
    let mut chars = word.chars();
    let Some(first) = chars.next() else {
        return false;
    };
    chars.any(|c| c != first)
        && word.chars().all(is_neutral)
        && !standalone_number(word)
        && convert(word, english_map, false).is_some_and(|text| {
            text.chars()
                .any(|c| c.is_alphabetic() && script(c) == Some(Layout::Thai))
        })
}

fn hard_code_shape(word: &str) -> bool {
    let bytes = word.as_bytes();
    ["_", "::", "->", "://"]
        .iter()
        .any(|shape| word.contains(shape))
        || ["./", "../", "~/", "www.", "\\\\"]
            .iter()
            .any(|prefix| word.starts_with(prefix))
        || matches!(bytes, [drive, b':', b'\\', ..] if drive.is_ascii_alphabetic())
        || matches!(bytes, [b'$' | b'@', first, ..] if first.is_ascii_alphanumeric() || matches!(first, b'_' | b'-'))
        || word.matches('/').count() >= 2
        || (word.contains('/')
            && word.rsplit_once('.').is_some_and(|(_, suffix)| {
                !suffix.is_empty() && suffix.bytes().all(|c| c.is_ascii_alphanumeric())
            }))
}

fn secret(word: &str) -> bool {
    (word.len() >= 16 && word.bytes().all(|c| c.is_ascii_hexdigit()))
        || ["sk-", "ghp_", "gho_", "xpub", "bc1"]
            .iter()
            .any(|prefix| word.starts_with(prefix))
}

pub fn convert(text: &str, mapping: &Mapping, preserve_literals: bool) -> Option<String> {
    let mut layout = None;
    let mut previous = None;
    let mut literal_end = 0;
    let mut result = String::new();
    let mut converted_any = false;
    for (byte, c) in text.char_indices() {
        if let Some(current) = script(c) {
            if *layout.get_or_insert(current) != current {
                return None;
            }
        }
        if preserve_literals && byte >= literal_end {
            if let Some(suffix) = after_literal(&text[byte..], previous) {
                literal_end = text.len() - suffix.len();
            }
        }
        if let Some(target) = mapping.get(&c).filter(|_| byte >= literal_end) {
            result.push_str(target);
            converted_any = true;
        } else {
            result.push(c);
        }
        previous = Some(c);
    }
    converted_any.then_some(result)
}

fn after_literal(text: &str, previous: Option<char>) -> Option<&str> {
    if previous.is_none_or(is_hard_boundary) {
        let marker = text.trim_start_matches(list_space);
        if let Some(rest) = marker.strip_prefix(['-', '*', '+']) {
            if rest.starts_with(list_space) {
                return Some(rest);
            }
        }
    }
    if previous.is_none_or(is_word_boundary) {
        return after_number(text)
            .filter(|rest| rest.is_empty() || rest.starts_with(is_word_boundary));
    }
    None
}

pub fn append_run(
    existing: &str,
    current_layout: Option<Layout>,
    input: &str,
    layout: Layout,
) -> (String, Option<Layout>) {
    let mut current = current_layout.filter(|&previous| previous == layout);
    let mut text = if current.is_some() {
        existing.to_owned()
    } else {
        String::new()
    };
    for c in input.chars() {
        if is_inline_space(c) && !text.is_empty() && !text.ends_with(is_inline_space) {
            text.push(c);
        } else if c.is_whitespace() || is_hard_marker(c) || is_control(c) {
            text.clear();
            current = None;
        } else {
            if text.ends_with(is_inline_space) {
                text.clear();
            }
            text.push(c);
            current = Some(layout);
        }
    }
    (text, current)
}

// Foundation's controlCharacters includes format characters, not only Unicode Cc.
fn is_control(c: char) -> bool {
    c.is_control()
        || matches!(c as u32,
        0xad | 0x600..=0x605 | 0x61c | 0x6dd | 0x70f | 0x890..=0x891 | 0x8e2 | 0x180e |
        0x200b..=0x200f | 0x202a..=0x202e | 0x2060..=0x2064 | 0x2066..=0x206f | 0xfeff |
        0xfff9..=0xfffb | 0x110bd | 0x110cd | 0x13430..=0x1343f | 0x1bca0..=0x1bca3 |
        0x1d173..=0x1d17a | 0xe0001 | 0xe0020..=0xe007f)
}
