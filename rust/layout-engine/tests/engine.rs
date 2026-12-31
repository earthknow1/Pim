use layout_engine::{pack::GENERATION, *};
use std::ops::Range;

/// Both are part of the test, because nothing here may open a file.
static DATA: &[u8] = include_bytes!(concat!(
    env!("CARGO_MANIFEST_DIR"),
    "/../../Sources/TypingAssistantCore/Resources/LayoutEngine/engine.bin"
));
static RECORDED: &str = include_str!(concat!(
    env!("CARGO_MANIFEST_DIR"),
    "/../../Tests/TypingAssistantCoreTests/Fixtures/layout-engine.tsv"
));

fn engine() -> Engine {
    Engine::load(DATA).unwrap()
}

fn unescaped(text: &str) -> String {
    let mut out = String::new();
    let mut letters = text.chars();
    while let Some(letter) = letters.next() {
        out.push(match letter {
            '\\' => match letters.next().unwrap() {
                't' => '\t',
                'n' => '\n',
                'r' => '\r',
                other => other,
            },
            other => other,
        });
    }
    out
}

fn layout(name: &str) -> Option<Layout> {
    match name {
        "en" | "e" => Some(Layout::English),
        "th" | "t" => Some(Layout::Thai),
        "-" | "?" => None,
        _ => panic!("{name}"),
    }
}

fn range(text: &str) -> Option<Range<usize>> {
    let (start, end) = text.split_once("..")?;
    Some(start.parse().unwrap()..end.parse().unwrap())
}

/// The whole recorded set, in order, because every answer depends on the questions before it.
#[test]
fn answers_like_the_frozen_engine() {
    let mut engine = engine();
    let frozen = engine.label().split(['(', ')']).nth(1).unwrap();
    assert!(RECORDED.lines().next().unwrap().contains(frozen));
    let (mut asked, mut corrections) = (0, 0);
    for (index, line) in RECORDED.lines().enumerate() {
        let row = index + 1;
        if line.starts_with('#') {
            continue;
        }
        if line == "reset" {
            engine.reset_session();
            continue;
        }
        let fields: Vec<&str> = line.split('\t').collect();
        let text = unescaped(fields[6]);
        let layouts: Vec<Option<Layout>> = fields[5]
            .split("")
            .filter(|letter| !letter.is_empty())
            .map(layout)
            .collect();
        let name = |name| Some(name).filter(|name: &&str| !name.is_empty());
        let answer = engine.analyze(&Question {
            text: &text,
            layouts: (fields[5] != "-").then_some(&layouts),
            source: layout(fields[1]).unwrap(),
            caret: fields[2].parse().ok(),
            mode: match fields[0] {
                "auto" => Mode::Auto,
                "suggest" => Mode::Suggest,
                other => panic!("{other}"),
            },
            app: name(fields[3]),
            field: name(fields[4]),
        });
        assert_eq!(answer.next, layout(fields[7]), "row {row}");
        assert_eq!(Some(answer.sentence), range(fields[8]), "row {row}");
        assert_eq!(answer.active, range(fields[9]), "row {row}");
        assert_eq!(
            answer.corrections.len(),
            (fields.len() - 10) / 7,
            "row {row}"
        );
        for (actual, wanted) in answer.corrections.iter().zip(fields[10..].chunks(7)) {
            assert_eq!(Some(&actual.range), range(wanted[0]).as_ref(), "row {row}");
            assert_eq!(Some(actual.from), layout(wanted[1]), "row {row}");
            // Mathematics libraries may differ in the last bit between systems.
            let confidence: f64 = wanted[2].parse().unwrap();
            assert!((actual.confidence - confidence).abs() < 1e-9, "row {row}");
            assert_eq!(actual.certain, wanted[3] == "1", "row {row}");
            assert_eq!(Some(&actual.home), range(wanted[4]).as_ref(), "row {row}");
            assert_eq!(actual.reason, wanted[5], "row {row}");
            assert_eq!(actual.replacement, unescaped(wanted[6]), "row {row}");
            assert_eq!(
                actual.replacement.encode_utf16().count(),
                actual.range.len(),
                "row {row}"
            );
        }
        asked += 1;
        corrections += answer.corrections.len();
    }
    assert!(asked > 1000 && corrections > 1000);
}

#[test]
fn damaged_missing_or_foreign_data_gives_no_engine() {
    assert!(Engine::load(&[]).is_none());
    assert!(Engine::load(b"PIML").is_none());
    assert!(Engine::load(&DATA[..DATA.len() - 1]).is_none());
    let mut damaged = DATA.to_vec();
    for at in [0, 5, 9, 15, 24, 5000, 600_000, DATA.len() - 1] {
        damaged[at] ^= 0x10;
        assert!(Engine::load(&damaged).is_none(), "byte {at}");
        damaged[at] ^= 0x10;
    }
    damaged.push(0);
    assert!(Engine::load(&damaged).is_none());
}

/// Right checksum, wrong contents: a file that was built wrongly, or for another generation.
/// Whatever the engine makes of it, it has to come back.
#[test]
fn wrongly_built_data_ends_without_harm() {
    let rebuilt = |change: &dyn Fn(&mut Vec<u8>)| {
        let mut data = DATA.to_vec();
        change(&mut data);
        let sum = data[20..]
            .iter()
            .fold(0xcbf2_9ce4_8422_2325u64, |hash, &byte| {
                (hash ^ u64::from(byte)).wrapping_mul(0x0100_0000_01b3)
            });
        data[12..20].copy_from_slice(&sum.to_le_bytes());
        data
    };
    assert!(Engine::load(&rebuilt(&|_| {})).is_some());
    assert!(Engine::load(&rebuilt(&|data| data[8] = GENERATION as u8 + 1)).is_none());
    // Where the contents of each section start.
    let mut starts = vec![];
    let mut at = 20;
    while at < DATA.len() {
        starts.push(at + 4);
        at += 4 + u32::from_le_bytes(DATA[at..at + 4].try_into().unwrap()) as usize;
    }
    assert_eq!(starts.len(), 7);
    for &start in &starts {
        let short = rebuilt(&|data| {
            data.truncate(start + 40);
            data[start - 4..start].copy_from_slice(&40u32.to_le_bytes());
        });
        assert!(Engine::load(&short).is_none());
        for (offset, value) in [
            (0, 0xff),
            (8, 0xff),
            (11, 0x7f),
            (12, 0xff),
            (16, 0xff),
            (24, 0),
        ] {
            // It may still load. Then a question must end too, if only in a panic, which the C
            // interface turns into "no answer".
            if let Some(mut engine) = Engine::load(&rebuilt(&|data| data[start + offset] = value)) {
                let ask = || engine.analyze(&question("l;ylfu iv hello 250"));
                let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(ask));
            }
        }
    }
}

#[test]
fn a_session_can_move_to_another_thread() {
    let mut engine = engine();
    let text = "l;ylfu";
    let found = std::thread::spawn(move || engine.analyze(&question(text)).corrections.len());
    assert_eq!(found.join().unwrap(), 1);
}

fn question(text: &str) -> Question<'_> {
    Question {
        text,
        layouts: None,
        source: Layout::English,
        caret: None,
        mode: Mode::Suggest,
        app: None,
        field: None,
    }
}

#[test]
fn too_long_a_field_or_word_is_left_alone() {
    let mut engine = engine();
    for text in ["l;ylfu ".repeat(10_000), "l".repeat(5_000)] {
        let answer = engine.analyze(&question(&text));
        assert!(answer.corrections.is_empty());
        assert_eq!(answer.active, Some(0..text.len()));
    }
}

/// The C interface does not offer feedback yet, so nothing else holds this part in place.
#[test]
fn feedback_is_kept_apart_from_lasting_rules() {
    let mut engine = engine();
    let ask = |engine: &mut Engine, app| {
        let question = Question {
            mode: Mode::Auto,
            app: Some(app),
            ..question("l;ylfu")
        };
        engine.analyze(&question).corrections.len()
    };
    let feedback = |kind| Feedback {
        kind,
        original: "l;ylfu",
        replacement: Some("สวัสดี"),
        chosen: Some("l;ylfu"),
        before: "",
        after: "",
        app: Some("a"),
        field: None,
    };
    assert_eq!(ask(&mut engine, "a"), 1);
    engine.learn(&feedback(FeedbackKind::Undo));
    assert_eq!(ask(&mut engine, "a"), 0);
    assert_eq!(ask(&mut engine, "b"), 1);
    engine.reset_session();
    assert_eq!(ask(&mut engine, "a"), 1);
    engine.learn(&feedback(FeedbackKind::Remember { everywhere: false }));
    engine.reset_session();
    assert_eq!(ask(&mut engine, "a"), 0);
    assert_eq!(ask(&mut engine, "b"), 1);
    let rules = engine.rules();
    assert_eq!((rules.len(), rules[0].app.as_deref()), (1, Some("a")));
    engine.forget_rule(&rules[0].id);
    assert_eq!(ask(&mut engine, "a"), 1);
}

/// The first question after an accepted suggestion only repeats the offers that are left, also when none is left.
#[test]
fn nothing_new_is_offered_right_after_the_last_accepted_suggestion() {
    let mut engine = engine();
    let accept = Feedback {
        kind: FeedbackKind::Accept,
        original: "l;ylfu",
        replacement: Some("สวัสดี"),
        chosen: None,
        before: "",
        after: "",
        app: None,
        field: None,
    };
    let offers = |engine: &mut Engine, text| engine.analyze(&question(text)).corrections.len();
    assert_eq!(offers(&mut engine, "l;ylfu"), 1);
    engine.learn(&accept);
    assert_eq!(offers(&mut engine, "สวัสดี"), 0);
    engine.learn(&accept);
    assert_eq!(offers(&mut engine, "l;ylfu"), 0);
    assert_eq!(offers(&mut engine, "l;ylfu"), 1);
}

fn typed(text: &str, layout: Layout) -> (Vec<Option<Layout>>, Vec<usize>) {
    let ends = text
        .char_indices()
        .map(|(at, c)| at + c.len_utf8())
        .collect();
    (vec![Some(layout); text.encode_utf16().count()], ends)
}

fn asks<'a>(
    text: &'a str,
    layouts: &'a [Option<Layout>],
    source: Layout,
    mode: Mode,
) -> Question<'a> {
    Question {
        text,
        layouts: Some(&layouts[..text.encode_utf16().count()]),
        source,
        caret: None,
        mode,
        app: Some("app"),
        field: Some("field"),
    }
}

/// "meet" on the Thai keyboard could still become another word. Return says that it does not.
#[test]
fn return_ends_the_last_word() {
    let mut engine = engine();
    let text = "ทำำะ";
    let (layouts, ends) = typed(text, Layout::Thai);
    for &end in &ends {
        let answer = engine.analyze(&asks(&text[..end], &layouts, Layout::Thai, Mode::Auto));
        assert!(answer.corrections.is_empty());
    }
    let question = asks(text, &layouts, Layout::Thai, Mode::Auto);
    let answer = engine.at_return(&question);
    assert_eq!(answer.corrections.len(), 1);
    assert_eq!(answer.corrections[0].replacement, "meet");
    assert_eq!(answer.corrections[0].range, 0..4);
    assert!(answer.corrections[0].certain);
    assert!(answer.sentence.end <= 4 && answer.corrections[0].home.end <= 4);

    // Three keys say too little, Suggest waits for a click, and a caret inside the text ends nothing.
    let short = &text[..ends[2]];
    let quiet = [
        asks(short, &layouts, Layout::Thai, Mode::Auto),
        asks(text, &layouts, Layout::Thai, Mode::Suggest),
        Question {
            caret: Some(2),
            ..question
        },
    ];
    for question in quiet {
        assert!(engine.at_return(&question).corrections.is_empty());
    }
}

/// The host asks about Return after every key, and mostly another key comes instead.
#[test]
fn the_question_at_return_leaves_no_trace() {
    let (mut asked, mut plain) = (engine(), engine());
    let mut answers = 0;
    for (text, layout) in [
        ("l;ylfu8iy[ ;yoouh", Layout::English),
        ("ทำำะรืเ ะนกฟั fine", Layout::Thai),
        ("please send l;ylfu now", Layout::English),
    ] {
        let (layouts, ends) = typed(text, layout);
        for &end in &ends {
            for mode in [Mode::Auto, Mode::Suggest] {
                let question = asks(&text[..end], &layouts, layout, mode);
                answers += asked.at_return(&question).corrections.len();
                assert_eq!(asked.analyze(&question), plain.analyze(&question), "{text}");
                answers += asked.at_return(&question).corrections.len();
            }
        }
    }
    assert!(answers > 10, "{answers}");
}

/// An English word typed on the Thai keyboard between two Thai words, all in one run.
#[test]
fn auto_corrects_a_stretch_between_two_words_that_are_right() {
    let mut engine = engine();
    let text = "เราทำำะรืเประกาศ ";
    let (layouts, ends) = typed(text, Layout::Thai);
    let mut last = None;
    for &end in &ends {
        last = Some(engine.analyze(&asks(&text[..end], &layouts, Layout::Thai, Mode::Auto)));
    }
    let corrections = last.unwrap().corrections;
    assert_eq!(corrections.len(), 1);
    assert_eq!(corrections[0].range, 3..10);
    assert_eq!(corrections[0].replacement, "meeting");
}
