//! Random questions through the C interface, always the same ones. Two threads share one handle.
use std::{ptr, slice, str};
use typing_assistant_core::{ffi::View, layout_engine_ffi::*};

const DATA: &[u8] = include_bytes!(concat!(
    env!("CARGO_MANIFEST_DIR"),
    "/Sources/TypingAssistantCore/Resources/LayoutEngine/engine.bin"
));
const PIECES: [&str; 30] = [
    "l;ylfu",
    "สวัสดี",
    "hello",
    "้ฟอำ",
    "ohem",
    "น้ำ",
    " ",
    " ",
    " ",
    "🙂",
    "👩🏽‍💻",
    "e\u{301}",
    "\n",
    "\r\n",
    "\u{200b}",
    "\u{fffc}",
    "`",
    "```",
    "/",
    "\"",
    "\\",
    "250",
    "๒๕",
    "!?",
    ".",
    "\0",
    "日本",
    "ກຂ",
    "https://",
    "iv",
];

struct Shared(*mut LayoutEngine);
// SAFETY: the handle carries its own lock. That is what this test is about.
unsafe impl Sync for Shared {}

fn view(bytes: &[u8]) -> View {
    View {
        data: bytes.as_ptr(),
        length: bytes.len(),
    }
}

struct Random(u64);
impl Random {
    fn below(&mut self, limit: usize) -> usize {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 7;
        self.0 ^= self.0 << 17;
        (self.0 >> 11) as usize % limit
    }
}

#[test]
fn random_questions_never_harm_the_c_interface() {
    let data = DATA.to_vec();
    // SAFETY: the view borrows live memory.
    let engine = Shared(unsafe { ta_layout_engine_new(view(&data)) });
    assert!(!engine.0.is_null());
    drop(data);
    std::thread::scope(|scope| {
        for thread in 1..=2 {
            let engine = &engine;
            scope.spawn(move || ask(engine, Random(0x1e37_79b9_7f4a_7c15 * thread)));
        }
    });
    // SAFETY: both threads have ended, and nobody else has the handle.
    unsafe { ta_layout_engine_free(engine.0) };
}

fn ask(engine: &Shared, mut random: Random) {
    let mut text = String::new();
    let mut corrections = [0; 2];
    for round in 0..2500 {
        if text.len() > 400 || random.below(30) == 0 {
            text.clear();
        }
        match random.below(10) {
            0 => drop(text.pop()),
            1 => text.push(char::from_u32(random.below(0x11_0000) as u32).unwrap_or('ก')),
            2 | 3 => text.push(char::from(32 + random.below(95) as u8)),
            4 => text.push(char::from_u32(0xe01 + random.below(0x5b) as u32).unwrap()),
            _ => text.push_str(PIECES[random.below(PIECES.len())]),
        }
        let units = text.encode_utf16().count();
        let layouts: Vec<u8> = (0..units)
            .map(|_| [1, 1, 1, 2, 0][random.below(5)])
            .collect();
        let mut bytes = text.clone().into_bytes();
        let has_layouts = random.below(3) > 0;
        let mut question = LayoutQuestion {
            text: view(&bytes),
            layouts: view(if has_layouts { &layouts } else { &[] }),
            app: view(b"app"),
            field: view([b"note".as_slice(), b"secure"][random.below(2)]),
            caret: random.below(units + 1),
            has_caret: random.below(2) as u32,
            has_layouts: has_layouts.into(),
            mode: 1 + random.below(2) as u32,
            source_layout: 1 + random.below(2) as u32,
        };
        let refused = match random.below(24) {
            0 => {
                question.text = View {
                    data: ptr::null(),
                    length: 1 + random.below(99),
                };
                true
            }
            1 => {
                question.text.length = usize::MAX - random.below(99);
                true
            }
            2 => {
                (question.caret, question.has_caret) = (units + 1, 1);
                true
            }
            3 => {
                question.mode = 3;
                true
            }
            4 => {
                question.source_layout = 0;
                true
            }
            5 => {
                question.has_layouts ^= 1;
                units > 0
            }
            6 if !bytes.is_empty() => {
                let at = random.below(bytes.len());
                bytes[at] = 0xff;
                question.text = view(&bytes);
                true
            }
            7 => {
                question.app.length = 5000;
                true
            }
            _ => false,
        };
        for at_return in [false, true] {
            // SAFETY: every view that passes the length checks borrows live memory.
            let answer = unsafe {
                if at_return {
                    ta_layout_engine_at_return(engine.0, question)
                } else {
                    ta_layout_engine_analyze(engine.0, question)
                }
            };
            assert_eq!(answer.is_null(), refused, "{round}: {text:?}");
            if refused {
                continue;
            }
            // SAFETY: a live answer that this thread owns, with everything that it points to.
            unsafe {
                let result = &*answer;
                let mut end = 0;
                assert!(result.sentence_location + result.sentence_length <= units);
                assert!(result.active_location + result.active_length <= units);
                assert_eq!(
                    result.flags & 1,
                    u32::from(question.mode == 2 && !at_return)
                );
                for one in slice::from_raw_parts(result.corrections, result.count) {
                    assert!(one.location >= end && one.length > 0, "{round}: {text:?}");
                    end = one.location + one.length;
                    assert!(end <= units && one.sentence_location + one.sentence_length <= units);
                    let replacement =
                        slice::from_raw_parts(one.replacement.data, one.replacement.length);
                    let replacement = str::from_utf8(replacement).unwrap();
                    assert_eq!(replacement.encode_utf16().count(), one.length);
                    assert!((0. ..=1.).contains(&one.confidence));
                    corrections[usize::from(at_return)] += 1;
                }
                ta_layout_answer_free(answer);
            }
        }
    }
    // Most random texts end in too few letters for Return.
    assert!(
        corrections[0] > 100 && corrections[1] > 10,
        "{corrections:?}"
    );
}
