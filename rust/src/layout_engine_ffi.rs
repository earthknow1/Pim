//! C ABI of the Auto and Suggest engine, declared in `TypingAssistantLayoutEngine.h`.
//! Same rules as in [`crate::ffi`]: inputs are borrowed for the call, results are owned by Rust.
//! Every handle carries its own lock, so two calls at once wait for each other.
use crate::ffi::{bytes, guarded, text, View};
use layout_engine::{Answer, Engine, Layout, Mode, Question};
use std::{
    panic::{catch_unwind, AssertUnwindSafe},
    ptr,
    sync::{Mutex, PoisonError},
};

/// UTF-8 bytes. The engine itself answers with nothing for more than 65,536 UTF-16 units.
const LONGEST_TEXT: usize = 4 * 1024 * 1024;
const LONGEST_NAME: usize = 4096;

pub struct LayoutEngine {
    engine: Mutex<Engine>,
    version: String,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct LayoutQuestion {
    pub text: View,
    pub layouts: View,
    pub app: View,
    pub field: View,
    pub caret: usize,
    pub has_caret: u32,
    pub has_layouts: u32,
    pub mode: u32,
    pub source_layout: u32,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct LayoutCorrection {
    pub location: usize,
    pub length: usize,
    pub sentence_location: usize,
    pub sentence_length: usize,
    pub replacement: View,
    pub reason: View,
    pub confidence: f64,
    pub from_layout: u32,
    pub certain: u32,
}

#[repr(C)]
pub struct LayoutAnswer {
    pub corrections: *const LayoutCorrection,
    pub count: usize,
    pub sentence_location: usize,
    pub sentence_length: usize,
    pub active_location: usize,
    pub active_length: usize,
    pub next_layout: u32,
    /// Bit 0 = active range, bit 1 = unfinished final word at the caret.
    pub flags: u32,
}

/// The public part comes first, so a pointer to it is a pointer to the whole.
/// It points into the two vectors, which nobody changes until all of it is freed.
#[repr(C)]
struct Storage {
    public: LayoutAnswer,
    corrections: Vec<LayoutCorrection>,
    replacements: Vec<String>,
}

fn view(text: &str) -> View {
    View {
        data: text.as_ptr(),
        length: text.len(),
    }
}

fn id(layout: Layout) -> u32 {
    match layout {
        Layout::English => 1,
        Layout::Thai => 2,
    }
}

fn layout(id: u32) -> Option<Layout> {
    match id {
        1 => Some(Layout::English),
        2 => Some(Layout::Thai),
        _ => None,
    }
}

fn owned(answer: Answer, unfinished: bool) -> *mut LayoutAnswer {
    let corrections: Vec<LayoutCorrection> = answer
        .corrections
        .iter()
        .map(|correction| LayoutCorrection {
            location: correction.range.start,
            length: correction.range.len(),
            sentence_location: correction.home.start,
            sentence_length: correction.home.len(),
            replacement: view(&correction.replacement),
            reason: view(correction.reason),
            confidence: correction.confidence,
            from_layout: id(correction.from),
            certain: u32::from(correction.certain),
        })
        .collect();
    Box::into_raw(Box::new(Storage {
        public: LayoutAnswer {
            corrections: corrections.as_ptr(),
            count: corrections.len(),
            sentence_location: answer.sentence.start,
            sentence_length: answer.sentence.len(),
            active_location: answer.active.as_ref().map_or(0, |range| range.start),
            active_length: answer.active.as_ref().map_or(0, |range| range.len()),
            next_layout: answer.next.map_or(0, id),
            flags: u32::from(answer.active.is_some()) | (u32::from(unfinished) << 1),
        },
        corrections,
        replacements: answer
            .corrections
            .into_iter()
            .map(|correction| correction.replacement)
            .collect(),
    }))
    .cast()
}

/// # Safety
/// `data` must be readable for its length for the duration of this call.
#[no_mangle]
pub unsafe extern "C" fn ta_layout_engine_new(data: View) -> *mut LayoutEngine {
    guarded(|| {
        // SAFETY: the borrowed input obeys the ABI view contract.
        let engine = Engine::load(unsafe { bytes(data)? })?;
        Some(Box::into_raw(Box::new(LayoutEngine {
            version: engine.label().to_owned(),
            engine: Mutex::new(engine),
        })))
    })
    .unwrap_or(ptr::null_mut())
}

/// # Safety
/// `engine` is null or an unfreed handle from ta_layout_engine_new that no other call uses.
#[no_mangle]
pub unsafe extern "C" fn ta_layout_engine_free(engine: *mut LayoutEngine) {
    guarded(|| {
        if !engine.is_null() {
            // SAFETY: ownership returns exactly once from the host.
            drop(unsafe { Box::from_raw(engine) });
        }
    });
}

/// # Safety
/// `engine` is null or a live handle from ta_layout_engine_new. The view lives as long as it does.
#[no_mangle]
pub unsafe extern "C" fn ta_layout_engine_version(engine: *const LayoutEngine) -> View {
    // SAFETY: a nonnull handle is live, and its version never changes.
    unsafe { engine.as_ref() }.map_or(
        View {
            data: ptr::null(),
            length: 0,
        },
        |engine| view(&engine.version),
    )
}

/// # Safety
/// `engine` is null or a live handle from ta_layout_engine_new.
#[no_mangle]
pub unsafe extern "C" fn ta_layout_engine_reset(engine: *const LayoutEngine) {
    guarded(|| {
        // SAFETY: a nonnull handle is live, and its lock keeps other calls out.
        if let Some(engine) = unsafe { engine.as_ref() } {
            let mut engine = engine.engine.lock().unwrap_or_else(PoisonError::into_inner);
            engine.reset_session();
        }
    });
}

/// # Safety
/// `engine` is null or a live handle, and all views of the question are readable for this call.
#[no_mangle]
pub unsafe extern "C" fn ta_layout_engine_analyze(
    engine: *const LayoutEngine,
    question: LayoutQuestion,
) -> *mut LayoutAnswer {
    // SAFETY: the caller gives the same promises.
    unsafe { ask(engine, question, Engine::analyze) }
}

/// What Auto would change if Return ended the last word now. Later answers do not depend on it.
///
/// # Safety
/// `engine` is null or a live handle, and all views of the question are readable for this call.
#[no_mangle]
pub unsafe extern "C" fn ta_layout_engine_at_return(
    engine: *const LayoutEngine,
    question: LayoutQuestion,
) -> *mut LayoutAnswer {
    // SAFETY: the caller gives the same promises.
    unsafe { ask(engine, question, Engine::at_return) }
}

/// # Safety
/// `engine` is null or a live handle, and all views of the question are readable for this call.
unsafe fn ask(
    engine: *const LayoutEngine,
    question: LayoutQuestion,
    answer: impl Fn(&mut Engine, &Question) -> Answer,
) -> *mut LayoutAnswer {
    guarded(|| {
        // SAFETY: a nonnull handle is live, and its lock keeps other calls out.
        let handle = unsafe { engine.as_ref()? };
        if question.text.length > LONGEST_TEXT
            || question.layouts.length > LONGEST_TEXT
            || question.app.length > LONGEST_NAME
            || question.field.length > LONGEST_NAME
        {
            return None;
        }
        // SAFETY: every view obeys the ABI contract, its size was checked above.
        let (source, layouts, app, field) = unsafe {
            (
                text(question.text)?,
                bytes(question.layouts)?,
                text(question.app)?,
                text(question.field)?,
            )
        };
        let units = source.encode_utf16().count();
        let layouts: Vec<Option<Layout>> = layouts
            .iter()
            .map(|&byte| match byte {
                0 => Some(None),
                byte => layout(byte.into()).map(Some),
            })
            .collect::<Option<_>>()?;
        let has_layouts = question.has_layouts != 0;
        let caret = (question.has_caret != 0).then_some(question.caret);
        // A length that does not fit means that the caller counted in another unit.
        if layouts.len() != if has_layouts { units } else { 0 }
            || caret.is_some_and(|at| at > units)
        {
            return None;
        }
        let question = Question {
            text: source,
            layouts: has_layouts.then_some(&layouts),
            source: layout(question.source_layout)?,
            caret,
            mode: match question.mode {
                1 => Mode::Auto,
                2 => Mode::Suggest,
                _ => return None,
            },
            app: (!app.is_empty()).then_some(app),
            field: (!field.is_empty()).then_some(field),
        };
        let mut engine = handle.engine.lock().unwrap_or_else(PoisonError::into_inner);
        match catch_unwind(AssertUnwindSafe(|| answer(&mut engine, &question))) {
            Ok(answer) => {
                let unfinished = answer.corrections.last().is_some_and(|last| {
                    last.range.end == caret.unwrap_or(units) && engine.ends_in_prefix(last)
                });
                Some(owned(answer, unfinished))
            }
            Err(_) => {
                // The panic may have left half a history behind.
                engine.reset_session();
                None
            }
        }
    })
    .unwrap_or(ptr::null_mut())
}

/// # Safety
/// `answer` is null or an unfreed result of ta_layout_engine_analyze; free each one exactly once.
#[no_mangle]
pub unsafe extern "C" fn ta_layout_answer_free(answer: *mut LayoutAnswer) {
    guarded(|| {
        if !answer.is_null() {
            // SAFETY: owned() made this pointer from a Box of Storage, whose first field it names.
            drop(unsafe { Box::from_raw(answer.cast::<Storage>()) });
        }
    });
}
