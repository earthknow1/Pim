#![allow(
    clippy::disallowed_methods,
    reason = "the tests read the shipped models from disk"
)]
use typing_assistant_core::ffi;
use typing_assistant_core::layout::{
    append_run, convert, insertion_range, Candidate, ConversionSpan, DetectionOptions, Engine,
    Layout, Mapping, Reading, TextRange, Thresholds,
};
use typing_assistant_core::model::{shape, CharacterModel};

fn utf16_range(location: usize, length: usize) -> TextRange {
    TextRange { location, length }
}

fn maps() -> (Mapping, Mapping) {
    // Test fixture for physical Kedmanee keys; production always obtains mappings from Carbon.
    let english = "`1234567890-=qwertyuiop[]\\asdfghjkl;'zxcvbnm,./ ";
    let thai = "-ๅ/_ภถุึคตจขชๆไำพะัีรนยบลฃฟหกดเ้่าสวงผปแอิืทมใฝ ";
    assert_eq!(english.chars().count(), thai.chars().count());
    let pairs: Vec<_> = english.chars().zip(thai.chars()).collect();
    let mut forward: Mapping = pairs.iter().map(|&(a, b)| (a, b.to_string())).collect();
    let mut reverse: Mapping = pairs.iter().map(|&(a, b)| (b, a.to_string())).collect();
    for (a, b) in "~!@#$%^&*()_+QWERTYUIOP{}|ASDFGHJKL:\"ZXCVBNM<>?"
        .chars()
        .zip("%+๑๒๓๔ู฿๕๖๗๘๙๐\"ฎฑธํ๊ณฯญฐ,ฅฤฆฏโฌ็๋ษศซ.()ฉฮฺ์?ฒฬฦ".chars())
    {
        forward.insert(a, b.to_string());
        reverse.insert(b, a.to_string());
    }
    (forward, reverse)
}

fn u32s(bytes: &mut Vec<u8>, values: impl IntoIterator<Item = u32>) {
    for value in values {
        bytes.extend(value.to_le_bytes());
    }
}
fn floats(bytes: &mut Vec<u8>, values: impl IntoIterator<Item = f32>) {
    u32s(bytes, values.into_iter().map(f32::to_bits));
}

fn model(alphabet: &[char], probabilities: &[f32], uniform: f32, folds_case: bool) -> Vec<u8> {
    let mut bytes = b"TALM".to_vec();
    u32s(&mut bytes, [3, 1, alphabet.len() as u32, folds_case as u32]);
    floats(&mut bytes, [uniform]);
    u32s(&mut bytes, alphabet.iter().map(|&c| c as u32));
    u32s(&mut bytes, [1]);
    floats(&mut bytes, [-2.0]);
    u32s(&mut bytes, [0, alphabet.len() as u32 + 1]);
    u32s(&mut bytes, 0..=alphabet.len() as u32);
    floats(
        &mut bytes,
        std::iter::once(-0.5).chain(probabilities.iter().copied()),
    );
    u32s(&mut bytes, [0]);
    bytes
}

fn synthetic_models() -> (Vec<u8>, Vec<u8>) {
    let english: Vec<_> = ('!'..='~').filter(|c| !c.is_ascii_uppercase()).collect();
    let thai: Vec<_> = ('\u{e01}'..='\u{e5b}').collect();
    let english_probs: Vec<_> = english
        .iter()
        .map(|c| {
            if *c == 'd' {
                -20.0
            } else if "l;yf8[".contains(*c) {
                -3.0
            } else {
                -0.1
            }
        })
        .collect();
    let thai_probs: Vec<_> = thai
        .iter()
        .map(|c| {
            if "สวัสดีครับก".contains(*c) {
                -0.5
            } else {
                -10.0
            }
        })
        .collect();
    (
        model(&english, &english_probs, -20.0, true),
        model(&thai, &thai_probs, -20.0, false),
    )
}

const SYNTHETIC_WORDS: &str = "hello\nhelp\nworld\n";

fn synthetic_engine() -> Engine {
    let (english, thai) = synthetic_models();
    Engine::new(&english, &thai, SYNTHETIC_WORDS)
}

fn options() -> DetectionOptions {
    DetectionOptions {
        on_space: true,
        ..DetectionOptions::default()
    }
}

#[test]
fn physical_conversion_roundtrips_thai_marks() {
    let (english, thai) = maps();
    for (source, expected) in [
        ("l;ylfu", "สวัสดี"),
        ("py'.=h'ko0ib'w,jwfhg]p", "ยังใช้งานจริงไม่ได้เลย"),
    ] {
        assert_eq!(convert(source, &english, false).as_deref(), Some(expected));
        assert_eq!(convert(expected, &thai, false).as_deref(), Some(source));
    }
    assert_eq!(convert("้ำสสน", &thai, false).as_deref(), Some("hello"));
}

#[test]
fn mixed_language_selection_is_rejected() {
    let (english, thai) = maps();
    for text in ["helloครับ", "l;ylfu กขค", "สวัสดี hello"] {
        assert_eq!(convert(text, &english, false), None);
        assert_eq!(convert(text, &thai, false), None);
    }
}

#[test]
fn unmapped_unicode_and_embedded_nul_are_preserved() {
    let (english, _) = maps();
    assert_eq!(
        convert("👩🏽‍💻l;ylfu\0\n", &english, false).as_deref(),
        Some("👩🏽‍💻สวัสดี\0\n")
    );
    assert_eq!(convert("🙂", &english, false), None);
    assert_eq!(convert("", &english, false), None);
}

#[test]
fn literal_preference_preserves_standalone_values_only() {
    let (english, _) = maps();
    assert_eq!(
        convert("l;ylfu 12 09:30 1,250.50", &english, true).as_deref(),
        Some("สวัสดี 12 09:30 1,250.50")
    );
    assert_ne!(
        convert("l;ylfu123", &english, true).as_deref(),
        Some("สวัสดี123")
    );
    assert_ne!(
        convert("l;ylfu 12", &english, false).as_deref(),
        Some("สวัสดี 12")
    );
    assert_ne!(convert("12.", &english, true).as_deref(), Some("12."));
}

#[test]
fn literal_preference_preserves_only_standalone_ascii_date_shapes() {
    let (english, _) = maps();
    let input = "l;ylfu 2026-12-26 8iy[";
    assert_eq!(
        convert(input, &english, true).as_deref(),
        Some("สวัสดี 2026-12-26 ครับ")
    );
    assert_eq!(
        convert(input, &english, false).as_deref(),
        Some("สวัสดี /จ/ุขๅ/ข/ุ ครับ")
    );
    assert_eq!(
        convert("2026-12-26\u{a0}l;ylfu\u{200b}0000-99-99", &english, true).as_deref(),
        Some("2026-12-26\u{a0}สวัสดี\u{200b}0000-99-99")
    );
    for token in [
        "12.",
        "57'",
        "2026/12/26",
        "080-123-4567",
        "+2026-12-26",
        "-2026-12-26",
        "$2026-12-26",
        "2026-12-26%",
        "x2026-12-26",
        "2026-12-26x",
        "2026-12-26.",
        "026-12-26",
        "2026-1-26",
        "2026-12-6",
        "2026-12-260",
        "2026-12-๒๖",
    ] {
        assert_eq!(
            convert(token, &english, true),
            convert(token, &english, false),
            "{token}"
        );
    }
}

#[test]
fn list_markers_and_unicode_whitespace_match_selection_contract() {
    let (english, _) = maps();
    for marker in ['\u{200b}', '\u{feff}'] {
        let input = format!("l;ylfu 12{marker}09:30{marker}- l;ylfu");
        let expected = format!("สวัสดี 12{marker}09:30{marker}- สวัสดี");
        assert_eq!(convert(&input, &english, true), Some(expected.clone()));
        assert_ne!(convert(&input, &english, false), Some(expected));
        let attached = format!("wmp12{marker}");
        assert_eq!(
            convert(&attached, &english, true),
            convert(&attached, &english, false)
        );
    }
    assert_eq!(
        convert("\u{a0}-\u{a0}l;ylfu\n+\u{a0}l;ylfu", &english, true).as_deref(),
        Some("\u{a0}-\u{a0}สวัสดี\n+\u{a0}สวัสดี")
    );
    assert_eq!(
        convert("  - l;ylfu\n\t* l;ylfu\r+ l;ylfu", &english, true).as_deref(),
        Some("  - สวัสดี\n\t* สวัสดี\r+ สวัสดี")
    );
    assert_eq!(
        convert("l;ylfu\u{a0}12\u{2003}09:30", &english, true).as_deref(),
        Some("สวัสดี\u{a0}12\u{2003}09:30")
    );
}

#[test]
fn selection_size_supported_by_the_host_is_not_truncated() {
    let (english, _) = maps();
    let text = "l".repeat(32768);
    assert_eq!(convert(&text, &english, false), Some("ส".repeat(32768)));
}

#[test]
fn insertion_range_counts_utf16_and_stops_at_script_changes() {
    for (input, location, length) in [
        ("🙂 l;ylfu ", 3, 7),
        ("helloสวัสดี", 5, 6),
        ("👩🏽‍💻l;ylfu", 7, 6),
        ("ก่อน\nl;ylfu", 5, 6),
    ] {
        assert_eq!(
            insertion_range(input, false),
            Some(utf16_range(location, length)),
            "{input:?}"
        );
    }
}

#[test]
fn insertion_range_rejects_truncated_words_and_non_text_boundaries() {
    for text in ["", "12:30 ", "🙂", "l;ylfu  ", "l;ylfu\t", "l;ylfu\n"] {
        assert_eq!(insertion_range(text, false), None, "{text:?}");
    }
    assert_eq!(insertion_range("l;ylfu", true), None);
    assert_eq!(
        insertion_range("partial l;ylfu", true),
        Some(utf16_range(8, 6))
    );
}

#[test]
fn typing_capture_keeps_one_space_and_resets_on_new_word() {
    let (text, layout) = append_run("", None, "l;ylfu ", Layout::English);
    assert_eq!((&*text, layout), ("l;ylfu ", Some(Layout::English)));
    assert_eq!(
        append_run(&text, layout, " ", Layout::English),
        ("".into(), None)
    );
    assert_eq!(
        append_run(&text, layout, "hello", Layout::English),
        ("hello".into(), Some(Layout::English))
    );
}

#[test]
fn typing_capture_resets_on_layout_change_and_controls() {
    for input in ["\n", "\t", "\0", "\u{200b}", "\u{202e}", "\u{feff}"] {
        assert_eq!(
            append_run("abc", Some(Layout::English), input, Layout::English),
            ("".into(), None)
        );
    }
    assert_eq!(
        append_run("abc", Some(Layout::English), "สวัสดี", Layout::Thai),
        ("สวัสดี".into(), Some(Layout::Thai))
    );
}

#[test]
fn talm_score_keeps_length_conditioning_case_folding_and_unknown_symbols() {
    let bytes = model(&['a', 'b'], &[-1.0, -2.0], -9.0, true);
    let parsed = CharacterModel::parse(&bytes).unwrap();
    assert_eq!(parsed.score(&['A', 'b']), -1.5);
    assert_eq!(parsed.score(&['a', 'x']), -8.5);
    let scores = parsed.scores(&['a', 'b'], true);
    assert_eq!(scores.letters, [-1.0, -2.0]);
    assert_eq!(scores.ends, [-0.5, -0.5, -0.5]);
}

#[test]
fn case_shapes_keep_ascii_letters_independent_of_punctuation() {
    for (text, expected) in [
        ("lower", 0),
        ("123", 0),
        ("Hello", 1),
        ("A", 1),
        ("SQL", 2),
        ("iPhone", 3),
        ("sNo", 3),
        ("1A-b", 1),
    ] {
        assert_eq!(shape(&text.chars().collect::<Vec<_>>()), expected);
    }
}

#[test]
fn model_score_applies_the_original_four_case_priors() {
    let original = model(&['a', 'b'], &[-1.0, -2.0], -9.0, true);
    let mut bytes = original[..40].to_vec();
    u32s(&mut bytes, [4]);
    floats(&mut bytes, [-1.0, -2.0, -3.0, -4.0]);
    bytes.extend_from_slice(&original[44..]);
    let parsed = CharacterModel::parse(&bytes).unwrap();
    for (text, expected) in [("ab", -2.5), ("Ab", -3.5), ("AB", -4.5), ("aB", -5.5)] {
        assert_eq!(parsed.score(&text.chars().collect::<Vec<_>>()), expected);
    }
}

#[test]
fn sparse_four_gram_backoffs_keep_float32_accumulation() {
    let mut bytes = b"TALM".to_vec();
    u32s(&mut bytes, [3, 4, 2, 1]);
    floats(&mut bytes, [-9.0]);
    u32s(&mut bytes, ['a' as u32, 'b' as u32, 1]);
    floats(&mut bytes, [-2.0]);
    u32s(&mut bytes, [0]);
    for (keys, probabilities, contexts, backoffs) in [
        (vec![0, 1, 2], vec![-0.5, -1.0, -2.0], vec![], vec![]),
        (vec![0x0102], vec![-0.25], vec![1, 2], vec![-0.125, -0.25]),
        (vec![0x010201], vec![-0.0625], vec![0x0102], vec![-0.01]),
        (
            vec![0x01020102],
            vec![-0.03125],
            vec![0x010201],
            vec![-0.005],
        ),
    ] {
        u32s(&mut bytes, [keys.len() as u32]);
        u32s(&mut bytes, keys);
        floats(&mut bytes, probabilities);
        u32s(&mut bytes, [contexts.len() as u32]);
        u32s(&mut bytes, contexts);
        floats(&mut bytes, backoffs);
    }
    let parsed = CharacterModel::parse(&bytes).unwrap();
    let scores = parsed.scores(&['a', 'b', 'a', 'b'], false);
    assert_eq!(scores.letters, [-1.0, -0.25, -0.0625, -0.03125]);
    assert_eq!(scores.ends[0], (-0.01f32 - 0.25 - 0.5) as f64);
}

#[test]
fn malformed_models_are_rejected_without_panicking() {
    let valid = model(&['a', 'b'], &[-1.0, -2.0], -9.0, true);
    for length in 0..valid.len() {
        assert!(CharacterModel::parse(&valid[..length]).is_none());
    }
    let mut trailing = valid.clone();
    trailing.push(0);
    assert!(CharacterModel::parse(&trailing).is_none());
    assert!(CharacterModel::parse(&model(&['a', 'a'], &[-1.0, -2.0], -9.0, true)).is_none());
    assert!(CharacterModel::parse(&model(&['a'], &[f32::NAN], -9.0, true)).is_none());
    assert!(CharacterModel::parse(b"version https://git-lfs.github.com/spec/v1\n").is_none());
    for offset in [8, 12, 32, 40] {
        let mut bytes = valid.clone();
        bytes[offset..offset + 4].copy_from_slice(&u32::MAX.to_le_bytes());
        assert!(CharacterModel::parse(&bytes).is_none());
    }
}

struct LayoutFixture {
    engine: Engine,
    english: Mapping,
    thai: Mapping,
}

impl LayoutFixture {
    fn new(engine: Engine) -> Self {
        let (english, thai) = maps();
        Self {
            engine,
            english,
            thai,
        }
    }

    fn detect(&self, input: &str) -> Option<Candidate> {
        self.detect_with(input, options())
    }

    fn detect_with(&self, input: &str, options: DetectionOptions) -> Option<Candidate> {
        self.engine
            .detect(input, &self.english, &self.thai, options)
    }

    fn span(&self, input: &str, truncated: bool, layout: Option<Layout>) -> Option<ConversionSpan> {
        self.engine.conversion_span(
            input,
            truncated,
            &self.english,
            &self.thai,
            Thresholds::default(),
            layout,
        )
    }

    fn repair(&self, input: &str) -> Option<(String, Option<Layout>)> {
        self.engine
            .repair_mixed(input, &self.english, &self.thai, Thresholds::default())
    }
}

#[test]
fn detection_waits_for_space_and_english_continuations() {
    let fixture = LayoutFixture::new(synthetic_engine());
    assert!(fixture.engine.available());
    for text in ["hel", "l;ylfu", "้ำสสน"] {
        assert!(fixture.detect(text).is_none());
    }
    let idle = DetectionOptions {
        on_space: false,
        ..options()
    };
    assert!(fixture.detect_with("hel", idle).is_none());
    assert_eq!(
        fixture.detect_with("l;ylfu", idle).unwrap().converted,
        "สวัสดี"
    );
    let suggest = DetectionOptions {
        suggest: true,
        on_space: false,
        ..options()
    };
    assert!(fixture.detect_with("l;ylfu", suggest).is_none());
}

#[test]
fn detection_extends_phrases_and_preserves_utf16_offsets() {
    let fixture = LayoutFixture::new(synthetic_engine());
    let found = fixture.detect("🙂 hello l;ylfu 8iy[ ").unwrap();
    assert_eq!(found.range, utf16_range(9, 12));
    assert_eq!(found.converted, "สวัสดี ครับ ");
    assert_eq!(found.layout, Layout::English);
}

#[test]
fn detection_rejects_read_limit_double_spaces_and_mixed_script_tokens() {
    let fixture = LayoutFixture::new(synthetic_engine());
    for text in ["", "l;ylfu  ", "l;ylfu\t", "helloครับ "] {
        assert!(fixture.detect(text).is_none());
    }
    assert!(fixture
        .detect(&format!("{} l;ylfu ", "x".repeat(513)))
        .is_none());
    let found = fixture
        .detect_with(
            "l;ylfu l;ylfu ",
            DetectionOptions {
                truncated: true,
                ..options()
            },
        )
        .unwrap();
    assert_eq!(found.range.location, 7);
}

#[test]
fn thai_tail_cut_is_a_scalar_and_utf16_offset() {
    let fixture = LayoutFixture::new(synthetic_engine());
    assert_eq!(
        fixture
            .engine
            .reading("กกีหำพ", Layout::Thai, &fixture.thai, 3.0, 1.0),
        Reading::Tail(2)
    );
    let found = fixture.detect("กกีหำพ ").unwrap();
    assert_eq!(found.range, utf16_range(2, 5));
    assert_eq!(found.converted, "user ");
    assert_eq!(fixture.span("กกีหำพ", true, None).unwrap().range.location, 2);
}

#[test]
fn unavailable_resources_stop_detection_but_keep_manual_conversion() {
    let (english, thai) = synthetic_models();
    let (english, thai) = (english.as_slice(), thai.as_slice());
    let typed = "l;ylfu ";
    let ready = LayoutFixture::new(Engine::new(english, thai, "\n hello \r\n"));
    assert!(ready.engine.available() && ready.detect(typed).is_some());
    for (english, thai, words) in [
        (english, thai, ""),
        (english, thai, "\n"),
        (english, thai, " \t\r\n\u{2003}"),
        (&[], thai, "hello"),
        (english, &[], "hello"),
        (&english[..english.len() - 1], thai, "hello"),
        (english, &thai[..thai.len() - 1], "hello"),
        (&[], &[], ""),
    ] {
        let fixture = LayoutFixture::new(Engine::new(english, thai, words));
        assert!(!fixture.engine.available());
        assert!(fixture.detect(typed).is_none());
        assert_eq!(fixture.repair("l;ylfu กกีหำพ"), None);
        let span = fixture.span("l;ylfu l;ylfu", false, None).unwrap();
        assert_eq!(span.range, utf16_range(7, 6));
        assert!(!span.extended);
    }
}

fn view(data: &[u8]) -> ffi::View {
    ffi::View {
        data: data.as_ptr(),
        length: data.len(),
    }
}

fn ffi_options() -> ffi::Options {
    ffi::Options {
        suggest: 0,
        truncated: 0,
        on_space: 1,
        active_layout: 0,
        auto_margin: 3.0,
        suggest_margin: 2.0,
        cut_penalty: 1.0,
    }
}

fn ffi_keys(mapping: Mapping) -> Vec<ffi::KeyMapping> {
    mapping
        .into_iter()
        .map(|(source, value)| {
            let mut target = [0; 8];
            target[0] = value.parse::<char>().unwrap() as u32;
            ffi::KeyMapping {
                source: source as u32,
                target,
                length: 1,
            }
        })
        .collect()
}

enum LayoutQuery {
    Detect,
    RepairMixed,
}

impl LayoutQuery {
    fn run(self, input: &str, options: ffi::Options) -> Option<(TextRange, u32, String)> {
        let query = match self {
            Self::Detect => ffi::ta_detect,
            Self::RepairMixed => ffi::ta_repair_mixed,
        };
        let (english, thai) = synthetic_models();
        let (forward, reverse) = maps();
        let (forward, reverse) = (ffi_keys(forward), ffi_keys(reverse));
        // SAFETY: all views and initialized key arrays outlive the query. Copy the returned
        // bytes while live, then free the original buffer and handle once, even on failure.
        let (result, bytes) = unsafe {
            let engine = ffi::ta_engine_new(
                view(&english),
                view(&thai),
                view(SYNTHETIC_WORDS.as_bytes()),
            );
            let result = query(
                engine,
                view(input.as_bytes()),
                forward.as_ptr(),
                forward.len(),
                reverse.as_ptr(),
                reverse.len(),
                options,
            );
            let bytes = if result.text.data.is_null() {
                None
            } else {
                Some(std::slice::from_raw_parts(result.text.data, result.text.length).to_vec())
            };
            ffi::ta_bytes_free(result.text);
            ffi::ta_engine_free(engine);
            (result, bytes)
        };
        if result.flags == 0 {
            assert_eq!((bytes, result.text.length), (None, 0));
            return None;
        }
        assert_eq!(result.flags, 1);
        Some((
            utf16_range(result.location, result.length),
            result.layout,
            String::from_utf8(bytes.unwrap()).unwrap(),
        ))
    }
}

#[test]
fn ffi_detect_returns_utf16_range_and_respects_completion_options() {
    use LayoutQuery::Detect;
    let options = ffi_options();
    assert_eq!(
        Detect.run("🙂 hello l;ylfu 8iy[ ", options),
        Some((utf16_range(9, 12), 1, "สวัสดี ครับ ".into()))
    );
    assert_eq!(Detect.run("l;ylfu", options), None);
    let idle = ffi::Options {
        on_space: 0,
        ..options
    };
    assert_eq!(
        Detect.run("l;ylfu", idle),
        Some((utf16_range(0, 6), 1, "สวัสดี".into()))
    );
    assert_eq!(
        Detect.run("l;ylfu", ffi::Options { suggest: 1, ..idle }),
        None
    );
}

#[test]
fn ffi_repair_mixed_reports_only_a_unanimous_source_layout() {
    use LayoutQuery::RepairMixed;
    let options = ffi_options();
    assert_eq!(
        RepairMixed.run("l;ylfu กกีหำพ", options),
        Some((utf16_range(0, 0), 0, "สวัสดี กกuser".into()))
    );
    assert_eq!(
        RepairMixed.run("l;ylfu ครับ", options),
        Some((utf16_range(0, 0), 1, "สวัสดี ครับ".into()))
    );
    assert_eq!(
        RepairMixed.run("hello กกีหำพ", options),
        Some((utf16_range(0, 0), 2, "hello กกuser".into()))
    );
    assert_eq!(RepairMixed.run("l;ylfu 8iy[", options), None);
    let strict = ffi::Options {
        suggest_margin: 100.0,
        ..options
    };
    assert_eq!(RepairMixed.run("l;ylfu กกีหำพ", strict), None);
}

#[test]
fn unreadable_resources_stop_auto_but_not_manual_conversion() {
    let (english, thai) = synthetic_models();
    let too_long = ffi::View {
        data: english.as_ptr(),
        length: usize::MAX,
    };
    // One damaged byte in the word list, then a model view the ABI refuses.
    for (english, words) in [
        (view(&english), &b"hel\xfflo\n"[..]),
        (too_long, b"hello\n"),
    ] {
        // SAFETY: readable views, a live handle freed once; the ABI refuses the long view unread.
        unsafe {
            let engine = ffi::ta_engine_new(english, view(&thai), view(words));
            let available = ffi::ta_engine_available(engine);
            let none = std::ptr::null();
            let text = view(b"prefix l;ylfu");
            let span = ffi::ta_conversion_span(engine, text, none, 0, none, 0, ffi_options());
            ffi::ta_bytes_free(span.text);
            ffi::ta_engine_free(engine);
            assert_eq!(available, 0);
            assert_eq!((span.flags, span.location, span.length), (1, 7, 6));
        }
    }
}

#[test]
fn manual_span_extends_over_evidence_but_keeps_genuine_last_word() {
    let fixture = LayoutFixture::new(synthetic_engine());
    let span = fixture.span("l;ylfu hello", false, None).unwrap();
    assert_eq!(span.range, utf16_range(0, 12));
    assert!(span.extended);
    let span = fixture.span("hello world", false, None).unwrap();
    assert_eq!(span.range, utf16_range(6, 5));
    assert!(!span.extended);
}

fn shipped_engine() -> Engine {
    let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("Sources/TypingAssistantCore/Resources");
    let english_bytes = std::fs::read(root.join("layout-english.lm")).unwrap();
    let thai_bytes = std::fs::read(root.join("layout-thai.lm")).unwrap();
    let words = std::fs::read_to_string(root.join("en_words.txt")).unwrap();
    let engine = Engine::new(&english_bytes, &thai_bytes, &words);
    assert!(engine.available(), "the shipped models did not load");
    engine
}

#[test]
#[ignore = "reads the shipped models; test-rust.sh runs it"]
fn shipped_model_parity() {
    let fixture = LayoutFixture::new(shipped_engine());
    for (word, expected) in [
        ("ไม่ทำงานอีก", Reading::Genuine),
        ("ีหำพ", Reading::Whole),
        ("อีกีหำพ", Reading::Tail(3)),
        ("แนทยฟแะ", Reading::Whole),
        ("ผมชื่อจอห์น", Reading::Genuine),
    ] {
        assert_eq!(
            fixture
                .engine
                .reading(word, Layout::Thai, &fixture.thai, 3.0, 1.0),
            expected
        );
    }
    for row in include_str!("../../Tests/TypingAssistantCoreTests/Fixtures/layout-detection.tsv")
        .lines()
        .filter(|line| !line.is_empty() && !line.starts_with('#'))
    {
        let mut fields = row.splitn(3, '\t');
        let modes: &[bool] = match fields.next() {
            Some("auto") => &[false],
            Some("suggest") => &[true],
            Some("both") => &[false, true],
            _ => panic!("Unknown detection mode: {row}"),
        };
        let input = fields.next().expect("Missing detection input");
        let expected = fields.next().map(|text| format!("{text} "));
        let input = format!("{input} ");
        for &suggest in modes {
            let found = fixture.detect_with(
                &input,
                DetectionOptions {
                    suggest,
                    ..options()
                },
            );
            assert_eq!(
                found.map(|candidate| candidate.converted),
                expected,
                "{input:?}, suggest={suggest}"
            );
        }
    }
}

#[test]
fn manual_bridges_one_short_word_between_confirmed_anchors() {
    let fixture = LayoutFixture::new(synthetic_engine());
    for middle in [
        "me", "ok", "a", "I", "in", "to", "is", "on", "of", "at", "no", "so", "do", "go", "we",
        "it", "my", "lo", "mo", "]'", "=,", "1-2",
    ] {
        let input = format!("l;ylfu {middle}\u{a0}8iy[");
        let result = fixture.span(&input, false, None).unwrap();
        assert_eq!(result.range.location, 0, "{input}");
        assert!(result.extended, "{input}");
    }
    for middle in [
        "hello",
        "me ok",
        "12:30",
        "2026-12-26",
        "/goal",
        "$scrutinize",
        "@file",
        "helloครับ",
        "me  ",
        " me",
        "me\t",
    ] {
        let input = format!("l;ylfu {middle} 8iy[");
        let result = fixture.span(&input, false, None).unwrap();
        assert_eq!(
            result.range.location,
            input[..input.find("8iy[").unwrap()].encode_utf16().count(),
            "{input}"
        );
        assert!(!result.extended, "{input}");
    }
    assert_eq!(
        fixture
            .span("l;ylfu me hello", false, None)
            .unwrap()
            .range
            .location,
        10
    );
}

#[test]
fn rich_editor_markers_are_hard_boundaries_and_nbsp_is_kept() {
    let fixture = LayoutFixture::new(synthetic_engine());
    for marker in ['\u{200b}', '\u{fffc}', '\u{feff}'] {
        let input = format!("l;ylfu {marker}8iy[\u{a0}");
        let found = fixture.detect(&input).unwrap();
        assert_eq!(found.range.location, 8);
        assert_eq!(found.converted, "ครับ\u{a0}");
        assert_eq!(insertion_range(&input, false).unwrap(), found.range);
        assert_eq!(
            append_run(
                "l;ylfu",
                Some(Layout::English),
                &marker.to_string(),
                Layout::English
            ),
            (String::new(), None)
        );
    }
    for ending in ["  ", " \u{a0}", "\u{a0} ", "\u{a0}\u{a0}"] {
        let input = format!("l;ylfu{ending}");
        assert!(insertion_range(&input, false).is_none());
        assert!(fixture.detect(&input).is_none());
    }
}

#[test]
fn automatic_detection_stops_at_code_and_secret_tokens() {
    let fixture = LayoutFixture::new(synthetic_engine());
    for token in [
        "/usr/l;ylfu",
        "$l;ylfu",
        "@l;ylfu",
        "l;ylfu_8iy[",
        "l;ylfu::8iy[",
        "l;ylfu->8iy[",
        "l;ylfu://8iy[",
        "l;yl_Fu",
        "L_YLFU",
        "0123456789abcdef",
        "sk-l;ylfu",
        "ghp_l;ylfu",
        "gho_l;ylfu",
        "xpubl;ylfu",
        "bc1l;ylfu",
    ] {
        let input = format!("{token} ");
        assert!(fixture.detect(&input).is_none(), "{token}");
        let input = format!("{token} l;ylfu ");
        assert_eq!(
            fixture.detect(&input).unwrap().converted,
            "สวัสดี ",
            "{token}"
        );
    }
}

#[test]
fn manual_neutral_span_uses_active_layout_and_respects_literals() {
    let fixture = LayoutFixture::new(synthetic_engine());
    let span = |input, truncated, active| fixture.span(input, truncated, active);
    assert_eq!(
        span("🙂 /-\u{a0}", true, Some(Layout::Thai)).unwrap().range,
        utf16_range(3, 3)
    );
    let extended = span("l;ylfu .", false, Some(Layout::English)).unwrap();
    assert_eq!(extended.range.location, 0);
    assert!(extended.extended);
    assert!(span("/-", false, None).is_none());
    assert!(span("/-", true, Some(Layout::Thai)).is_none());
    for literal in [
        "123",
        "12:30",
        "2026-12-26",
        "l;ylfu 2026-12-26 ",
        "- ",
        "* ",
        "+ ",
    ] {
        assert!(
            span(literal, false, Some(Layout::English)).is_none(),
            "{literal}"
        );
    }
}

#[test]
fn manual_mid_line_neutral_markers_convert_but_line_start_lists_stay() {
    let fixture = LayoutFixture::new(synthetic_engine());
    for marker in ["- ", "+ ", "* "] {
        let input = format!("l;ylfu {marker}");
        let span = fixture.span(&input, false, Some(Layout::English)).unwrap();
        assert_eq!(
            span.range,
            utf16_range(0, input.encode_utf16().count()),
            "{input:?}"
        );
        assert!(span.extended, "{input:?}");
        let single = format!("hello {marker}");
        let span = fixture.span(&single, false, Some(Layout::English)).unwrap();
        assert_eq!(span.range, utf16_range(6, 2), "{single:?}");
        assert!(!span.extended, "{single:?}");
        assert!(
            fixture.span(marker, false, Some(Layout::English)).is_none(),
            "{marker:?}"
        );
    }
    for marker in ["- ", "+ ", "* "] {
        let input = format!("{marker}l;ylfu");
        let span = fixture.span(&input, false, Some(Layout::English)).unwrap();
        assert_eq!(span.range, utf16_range(2, 6), "{input:?}");
        assert!(!span.extended, "{input:?}");
    }
    let nested = fixture
        .span("hello\n- l;ylfu", false, Some(Layout::English))
        .unwrap();
    assert_eq!(nested.range, utf16_range(8, 6));
    assert!(!nested.extended);
    let (english, _) = maps();
    assert_eq!(convert("+ ", &english, true).as_deref(), Some("+ "));
    assert_eq!(convert("+ ", &english, false).as_deref(), Some("๙ "));
}

#[test]
fn kedmanee_fixture_matches_installed_dash_and_underscore_keys() {
    let (english, thai) = maps();
    assert_eq!(convert("`3-", &english, false).as_deref(), Some("-_ข"));
    assert_eq!(convert("-_ข", &thai, false).as_deref(), Some("`3-"));
}

#[test]
fn mixed_selection_repairs_only_evidenced_tokens_and_keeps_protected_text() {
    let fixture = LayoutFixture::new(synthetic_engine());
    assert_eq!(
        fixture.repair("hello\t l;ylfu\u{a0}me 8iy[\u{fffc}]' ครับ\u{200b}\u{feff}"),
        Some((
            "hello\t สวัสดี\u{a0}ทำ ครับ\u{fffc}]' ครับ\u{200b}\u{feff}".into(),
            Some(Layout::English)
        ))
    );
    assert_eq!(
        fixture.repair("l;ylfu กกีหำพ"),
        Some(("สวัสดี กกuser".into(), None))
    );
    let protected = "- https://l;ylfu http://l;ylfu www.l;ylfu foo/l;ylfu.rs ./l;ylfu /usr/l;ylfu $l;ylfu @l;ylfu l;yl_Fu l;ylfu_8iy[ L_YLFU l;ylfu::8iy[ l;ylfu->8iy[ `l;ylfu\n 8iy[` 12:30 123\n* \n\t+ \n";
    let source = format!("{protected}l;ylfu ครับ");
    assert_eq!(
        fixture.repair(&source),
        Some((format!("{protected}สวัสดี ครับ"), Some(Layout::English)))
    );
    assert_eq!(fixture.repair("helloครับ"), None);
    assert_eq!(fixture.repair("l;ylfu 8iy["), None);
}

#[test]
#[ignore = "reads the shipped models; test-rust.sh runs it"]
fn shipped_model_parity_shift_and_slash_words() {
    let fixture = LayoutFixture::new(shipped_engine());
    for (word, expected) in [
        ("gxHo", "เป็น"),
        ("dH", "ก็"),
        ("gsHo", "เห็น"),
        ("gdH[", "เก็บ"),
        ("gfHd", "เด็ก"),
        ("giH;", "เร็ว"),
        ("gliH0", "เสร็จ"),
        ("xyPsk", "ปัญหา"),
        ("le8yP", "สำคัญ"),
        ("[ibKym", "บริษัท"),
        ("xitgmL", "ประเทศ"),
        ("vk0kipN", "อาจารย์"),
        ("-vFmK", "ขอโทษ"),
        ("/o", "ฝน"),
        ("/yo", "ฝัน"),
        ("/kd", "ฝาก"),
        ("c/o", "แฝน"),
        ("cao", "แฟน"),
    ] {
        let automatic = fixture.detect(&format!("{word} "));
        assert_eq!(
            automatic.map(|c| c.converted),
            Some(format!("{expected} ")),
            "{word}"
        );
        assert_eq!(
            fixture.repair(&format!("{word} ครับ")),
            Some((format!("{expected} ครับ"), Some(Layout::English))),
            "{word}"
        );
    }
    assert_eq!(fixture.repair("ดูไฟล์ C:\\l;ylfu ครับ"), None);
    let input = "w,j gxHo wi ";
    assert_eq!(fixture.detect(input).unwrap().converted, "ไม่ เป็น ไร ");
    assert_eq!(fixture.span(input, false, None).unwrap().range.location, 0);
    for protected in [
        "/goal",
        "/plan",
        "/compact",
        "/grill-me",
        "/help",
        "/review",
        "/ls",
        "$scrutinize",
        "$implement",
        "@file",
        "src/main.rs",
        "foo/bar",
        "/usr/bin",
        "camelCase",
        "getUserId",
        "API",
        "JSON",
        "itme",
    ] {
        assert!(
            fixture.detect(&format!("{protected} ")).is_none(),
            "{protected}"
        );
        assert!(
            fixture.repair(&format!("{protected} ครับ")).is_none(),
            "{protected}"
        );
    }
    assert_eq!(fixture.repair("say itme ครับ"), None);
    assert_eq!(
        fixture.repair("say dyo ครับ"),
        Some(("say กัน ครับ".into(), Some(Layout::English)))
    );
}

#[test]
fn mixed_repair_requires_two_inline_witnesses_and_protects_code_and_literals() {
    let fixture = LayoutFixture::new(synthetic_engine());
    for input in [
        "สวัสดี - hello",
        "สวัสดี / hello",
        "สวัสดี = hello",
        "สวัสดี ? hello",
        "hello ครับ ?",
        "hello ครับ -12.50",
        "สวัสดี ... hello",
        "สวัสดี\n---\nhello",
        "``l;ylfu`` ครับ",
        "```l;ylfu``` ครับ",
        "ครับ ``l;ylfu",
        "``l;ylfu``` 8iy[ ครับ",
        "\\\\server\\l;ylfu ครับ",
    ] {
        assert_eq!(fixture.repair(input), None, "{input}");
    }
    for separator in ["\n", "\t", "  "] {
        let input = format!("l;ylfu{separator}me{separator}8iy[ ครับ");
        let expected = format!("สวัสดี{separator}me{separator}ครับ ครับ");
        assert_eq!(
            fixture.repair(&input),
            Some((expected, Some(Layout::English)))
        );
    }
    for (token, expected) in [
        ("/", "/"),
        ("-", "-"),
        ("...", "..."),
        ("---", "---"),
        ("--", "--"),
        ("///", "///"),
        ("?", "?"),
        ("57'", "ถึง"),
        ("12.", "ๅ/ใ"),
        ("2026-12-26", "2026-12-26"),
        ("2026/12/26", "2026/12/26"),
        ("-12.50", "-12.50"),
        ("+42", "+42"),
        ("12%", "12%"),
        ("%", "%"),
        ("$100", "$100"),
    ] {
        let input = format!("l;ylfu {token} 8iy[ ครับ");
        let output = format!("สวัสดี {expected} ครับ ครับ");
        assert_eq!(
            fixture.repair(&input),
            Some((output, Some(Layout::English)))
        );
    }
}

#[test]
fn mixed_repair_protects_complete_fenced_blocks_and_inline_code_spans() {
    let fixture = LayoutFixture::new(synthetic_engine());
    for code in [
        "```js\nconsole.log(\"```\");\nl;ylfu\n```\n",
        "\t\u{a0}```\r\nl;ylfu\r\n\t```` \r\n",
        "\t\u{a0}```rs\rl;ylfu\r\t````` \t\r",
        "``a ` b l;ylfu`` ",
        "```l;ylfu``` ",
        "inline ```l;ylfu\n````\nl;ylfu``` ",
        "inline 🙂 ```l;ylfu\r\n````\r\nl;ylfu``` ",
    ] {
        let input = format!("{code}l;ylfu ครับ");
        let expected = format!("{code}สวัสดี ครับ");
        assert_eq!(
            fixture.repair(&input),
            Some((expected, Some(Layout::English)))
        );
    }
    assert_eq!(
        fixture.repair("```js\nl;ylfu\n``` invalid\nl;ylfu ครับ"),
        None
    );
}

#[test]
fn mixed_repair_protects_only_complete_tilde_fences() {
    let fixture = LayoutFixture::new(synthetic_engine());
    for code in [
        "~~~js\nl;ylfu\n~~~\n",
        "\t\u{a0}~~~~js\r\n`\r\n~~~\r\n~~~~ invalid\r\nl;ylfu\r\n\t~~~~~ \r\n",
        "~~~\r```\rl;ylfu\r~~~\r",
        "```\n~~~\n```\n~~~\nl;ylfu\n~~~\n",
    ] {
        assert_eq!(
            fixture.repair(&format!("{code}l;ylfu ครับ")),
            Some((format!("{code}สวัสดี ครับ"), Some(Layout::English))),
            "{code:?}"
        );
    }
    assert_eq!(
        fixture.repair("~~~~js\nl;ylfu ครับ\n~~~\nl;ylfu\n~~~"),
        Some((
            "~~~~js\nสวัสดี ครับ\n~~~\nl;ylfu\n~~~".into(),
            Some(Layout::English)
        ))
    );
    for (before, after) in [
        ("~~~js", ""),
        ("~~~~js", "~~~"),
        ("~~~js", "~~~ invalid"),
        ("~~~js", "word~~~"),
        ("~~js", "~~~"),
        ("inline ~~~js", "~~~"),
        ("l;ylfu~~~js", "~~~"),
        ("~~ ~ ~~~", "~~~"),
    ] {
        assert_eq!(
            fixture.repair(&format!("{before}\nl;ylfu\n{after}\nl;ylfu ครับ")),
            Some((
                format!("{before}\nสวัสดี\n{after}\nสวัสดี ครับ"),
                Some(Layout::English)
            )),
            "{before:?} {after:?}"
        );
    }
}

#[test]
fn generated_text_keeps_the_promises_swift_relies_on() {
    const PARTS: &[&str] = &[
        "l;ylfu",
        "8iy[",
        "hello",
        "me",
        "]'",
        "สวัสดี",
        "ครับ",
        "กกีหำพ",
        "้ำสสน",
        "12:30",
        "-12.5%",
        "-",
        "/",
        "`",
        "```\n",
        "://",
        " ",
        " ",
        " ",
        "\u{a0}",
        "\t",
        "\n",
        "\u{200b}",
        "\u{fffc}",
        "🙂",
        "e\u{301}",
        "\0",
    ];
    let fixture = LayoutFixture::new(synthetic_engine());
    // A fixed xorshift sequence, so every failure repeats.
    let mut state = 0x9e37_79b9_7f4a_7c15_u64;
    let mut random = |bound: usize| {
        state ^= state << 13;
        state ^= state >> 7;
        state ^= state << 17;
        (state >> 33) as usize % bound
    };
    let mut seen = [0; 4];
    for _ in 0..20_000 {
        let text: String = (0..random(12))
            .map(|_| PARTS[random(PARTS.len())])
            .collect();
        let units: Vec<u16> = text.encode_utf16().collect();
        // Swift slices the original by this range, where a bad range stops the app.
        let source = |range: TextRange| {
            assert_eq!(range.location + range.length, units.len(), "{text:?}");
            String::from_utf16(&units[range.location..]).expect("range splits a character")
        };
        let truncated = random(2) == 1;
        let active = Layout::from_id(random(3) as u32);
        if let Some(range) = insertion_range(&text, truncated) {
            source(range);
            seen[0] += 1;
        }
        if let Some(found) = fixture.detect(&text) {
            let mapping = [&fixture.english, &fixture.thai][found.layout as usize - 1];
            let expected = convert(&source(found.range), mapping, false);
            assert_eq!(expected, Some(found.converted), "{text:?}");
            seen[1] += 1;
        }
        if let Some(span) = fixture.span(&text, truncated, active) {
            let source = source(span.range);
            let changes = [&fixture.english, &fixture.thai]
                .map(|mapping| convert(&source, mapping, false).is_some_and(|new| new != source));
            assert!(changes.contains(&true), "{text:?}");
            seen[2] += 1;
        }
        if let Some((repaired, _)) = fixture.repair(&text) {
            assert_eq!(
                text.split_whitespace().count(),
                repaired.split_whitespace().count()
            );
            for (old, new) in text.split_whitespace().zip(repaired.split_whitespace()) {
                assert!(old == new || !matches!(old, "12:30" | "-12.5%"), "{text:?}");
            }
            seen[3] += 1;
        }
        // Keystrokes arrive in any grouping.
        let layout = Layout::English;
        let whole = append_run("", None, &text, layout);
        let single = text
            .chars()
            .fold((String::new(), None), |(run, current), c| {
                append_run(&run, current, &c.to_string(), layout)
            });
        assert_eq!(single, whole, "{text:?}");
    }
    assert!(seen.iter().all(|&count| count > 100), "{seen:?}");
}
