//! Stable C ABI. Inputs are borrowed only for the call; returned text is owned by Rust.
use crate::layout::{self, DetectionOptions, Engine, Layout, Mapping, TextRange, Thresholds};
use std::{
    cell::RefCell,
    panic::{catch_unwind, AssertUnwindSafe},
    ptr,
    rc::Rc,
    slice, str,
};

#[repr(C)]
#[derive(Clone, Copy)]
pub struct View {
    pub data: *const u8,
    pub length: usize,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct OwnedBytes {
    pub data: *mut u8,
    pub length: usize,
}

impl Default for OwnedBytes {
    fn default() -> Self {
        Self {
            data: ptr::null_mut(),
            length: 0,
        }
    }
}

#[repr(C)]
#[derive(Clone, Copy, PartialEq)]
pub struct KeyMapping {
    pub source: u32,
    pub target: [u32; 8],
    pub length: u32,
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct Result {
    pub text: OwnedBytes,
    pub location: usize,
    pub length: usize,
    pub layout: u32,
    /// Bit 0 = valid result, bit 1 = extended manual span.
    pub flags: u32,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct Options {
    pub suggest: u32,
    pub truncated: u32,
    pub on_space: u32,
    pub active_layout: u32,
    pub auto_margin: f64,
    pub suggest_margin: f64,
    pub cut_penalty: f64,
}

impl Options {
    fn thresholds(self) -> Thresholds {
        Thresholds {
            auto: self.auto_margin,
            suggest: self.suggest_margin,
            cut_penalty: self.cut_penalty,
        }
    }
    fn valid(self) -> bool {
        self.auto_margin.is_finite()
            && self.suggest_margin.is_finite()
            && self.cut_penalty.is_finite()
    }
}

pub(crate) fn guarded<T: Default>(f: impl FnOnce() -> T) -> T {
    // A Rust panic must never unwind through a Swift or C frame.
    catch_unwind(AssertUnwindSafe(f)).unwrap_or_default()
}

// Safety: the host must supply readable, initialized memory for every nonempty input view.
pub(crate) unsafe fn bytes<'a>(view: View) -> Option<&'a [u8]> {
    if view.length == 0 {
        return Some(&[]);
    }
    if view.data.is_null() || view.length > 256 * 1024 * 1024 {
        return None;
    }
    // SAFETY: guaranteed by the calling ABI contract after checking null and bounded size.
    Some(unsafe { slice::from_raw_parts(view.data, view.length) })
}

pub(crate) unsafe fn text<'a>(view: View) -> Option<&'a str> {
    // SAFETY: the caller supplies the same readable view contract as bytes.
    str::from_utf8(unsafe { bytes(view)? }).ok()
}

struct CachedMapping {
    records: Box<[KeyMapping]>,
    mapping: Rc<Mapping>,
}

thread_local! {
    // Keep the two most recent keyboard directions. Only layout records are retained.
    static MAPPINGS: RefCell<Vec<CachedMapping>> = const { RefCell::new(Vec::new()) };
}

unsafe fn mapping(data: *const KeyMapping, count: usize) -> Option<Rc<Mapping>> {
    if count == 0 {
        return Some(Rc::default());
    }
    if data.is_null() || count > 1024 {
        return None;
    }
    // SAFETY: host guarantees `count` aligned, initialized KeyMapping records.
    let records = unsafe { slice::from_raw_parts(data, count) };
    MAPPINGS
        .try_with(|cache| {
            let mut cache = cache.borrow_mut();
            // The host may reuse an address for a different layout between calls.
            if let Some(i) = cache
                .iter()
                .position(|entry| entry.records.as_ref() == records)
            {
                cache.swap(0, i);
                return Some(Rc::clone(&cache[0].mapping));
            }
            let mapping = build_mapping(records)?;
            cache.truncate(1);
            cache.insert(
                0,
                CachedMapping {
                    records: records.into(),
                    mapping: Rc::clone(&mapping),
                },
            );
            Some(mapping)
        })
        // Thread-local storage may already be gone during thread teardown.
        .unwrap_or_else(|_| build_mapping(records))
}

fn build_mapping(records: &[KeyMapping]) -> Option<Rc<Mapping>> {
    let mut result = Mapping::with_capacity(records.len());
    for record in records {
        if record.length == 0 || record.length > 8 {
            return None;
        }
        let value: Option<String> = record.target[..record.length as usize]
            .iter()
            .map(|&c| char::from_u32(c))
            .collect();
        result.insert(char::from_u32(record.source)?, value?);
    }
    Some(Rc::new(result))
}

fn owned(text: String) -> OwnedBytes {
    if text.is_empty() {
        return OwnedBytes::default();
    }
    let bytes = text.into_bytes().into_boxed_slice();
    let length = bytes.len();
    OwnedBytes {
        data: Box::into_raw(bytes) as *mut u8,
        length,
    }
}

impl Result {
    fn range(range: TextRange, extended: bool) -> Self {
        Self {
            location: range.location,
            length: range.length,
            flags: 1 | (u32::from(extended) << 1),
            ..Self::default()
        }
    }

    fn text(text: String, layout: Option<Layout>) -> Self {
        Self {
            text: owned(text),
            layout: layout.map_or(0, |layout| layout as u32),
            flags: 1,
            ..Self::default()
        }
    }
}

/// # Safety
/// Views must reference readable memory for their lengths for the duration of this call.
#[no_mangle]
pub unsafe extern "C" fn ta_engine_new(english: View, thai: View, words: View) -> *mut Engine {
    guarded(|| {
        // SAFETY: each borrowed input obeys the ABI view contract.
        let engine = match unsafe { (bytes(english), bytes(thai), text(words)) } {
            (Some(english), Some(thai), Some(words)) => Engine::new(english, thai, words),
            // Unreadable data stops Auto and Suggest. Manual conversion needs no data.
            _ => Engine::new(&[], &[], ""),
        };
        Some(Box::into_raw(Box::new(engine)))
    })
    .unwrap_or(ptr::null_mut())
}

/// # Safety
/// `engine` is null or an unfreed handle from ta_engine_new, with no concurrent users.
#[no_mangle]
pub unsafe extern "C" fn ta_engine_free(engine: *mut Engine) {
    guarded(|| {
        if !engine.is_null() {
            // SAFETY: ownership returns exactly once from the host.
            drop(unsafe { Box::from_raw(engine) });
        }
    });
}

/// # Safety
/// `engine` is null or a live handle from ta_engine_new.
#[no_mangle]
pub unsafe extern "C" fn ta_engine_available(engine: *const Engine) -> u32 {
    // SAFETY: a nonnull handle is live and immutable for this call.
    guarded(|| unsafe { engine.as_ref() }.map_or(0, |engine| u32::from(engine.available())))
}

/// # Safety
/// `bytes` must be an unfreed value returned by this library; free each value exactly once.
#[no_mangle]
pub unsafe extern "C" fn ta_bytes_free(bytes: OwnedBytes) {
    guarded(|| {
        if !bytes.data.is_null() {
            // SAFETY: reconstruct precisely the boxed slice allocated by owned().
            drop(unsafe { Box::from_raw(ptr::slice_from_raw_parts_mut(bytes.data, bytes.length)) });
        }
    });
}

/// # Safety
/// Text and the array of mappings must remain readable and initialized for this call.
#[no_mangle]
pub unsafe extern "C" fn ta_convert(
    input: View,
    entries: *const KeyMapping,
    count: usize,
    preserve_literals: u32,
) -> Result {
    guarded(|| {
        // SAFETY: all inputs obey the view/record ABI contract.
        let (text, mapping) = unsafe { (text(input)?, mapping(entries, count)?) };
        layout::convert(text, &mapping, preserve_literals != 0)
            .map(|converted| Result::text(converted, None))
    })
    .unwrap_or_default()
}

/// # Safety
/// Both text views must remain readable for their lengths for this call.
#[no_mangle]
pub unsafe extern "C" fn ta_run_append(
    existing: View,
    current_layout: u32,
    input: View,
    layout_id: u32,
) -> Result {
    guarded(|| {
        // SAFETY: both views obey the ABI contract.
        let (existing, input) = unsafe { (text(existing)?, text(input)?) };
        let (text, current) = layout::append_run(
            existing,
            Layout::from_id(current_layout),
            input,
            Layout::from_id(layout_id)?,
        );
        Some(Result::text(text, current))
    })
    .unwrap_or_default()
}

/// # Safety
/// The input must remain readable for its length for this call.
#[no_mangle]
pub unsafe extern "C" fn ta_insertion_range(input: View, truncated: u32) -> Result {
    guarded(|| {
        // SAFETY: the input obeys the ABI view contract.
        unsafe { text(input) }
            .and_then(|text| layout::insertion_range(text, truncated != 0))
            .map(|range| Result::range(range, false))
    })
    .unwrap_or_default()
}

// These queries share the argument list declared in TypingAssistantRust.h. Validate it
// in one place so every query uses the same bounds checks and panic boundary.
macro_rules! layout_query {
    ($name:ident, |$engine:ident, $text:ident, $english:ident, $thai:ident, $options:ident| $body:block) => {
        /// # Safety
        /// The handle is live or null, views are readable, and arrays contain their declared number
        /// of initialized and aligned mapping records for the duration of the call.
        #[no_mangle]
        pub unsafe extern "C" fn $name(
            engine: *const Engine,
            input: View,
            english: *const KeyMapping,
            english_count: usize,
            thai: *const KeyMapping,
            thai_count: usize,
            $options: Options,
        ) -> Result {
            guarded(|| {
                if !$options.valid() {
                    return None;
                }
                // SAFETY: the caller guarantees the handle, view and record requirements above.
                let ($engine, $text, $english, $thai) = unsafe {
                    (
                        engine.as_ref()?,
                        text(input)?,
                        mapping(english, english_count)?,
                        mapping(thai, thai_count)?,
                    )
                };
                $body
            })
            .unwrap_or_default()
        }
    };
}

layout_query!(ta_detect, |engine, source, english, thai, options| {
    engine
        .detect(
            source,
            &english,
            &thai,
            DetectionOptions {
                suggest: options.suggest != 0,
                truncated: options.truncated != 0,
                on_space: options.on_space != 0,
                thresholds: options.thresholds(),
            },
        )
        .map(|candidate| Result {
            text: owned(candidate.converted),
            location: candidate.range.location,
            length: candidate.range.length,
            layout: candidate.layout as u32,
            flags: 1,
        })
});

layout_query!(
    ta_conversion_span,
    |engine, source, english, thai, options| {
        engine
            .conversion_span(
                source,
                options.truncated != 0,
                &english,
                &thai,
                options.thresholds(),
                Layout::from_id(options.active_layout),
            )
            .map(|span| Result::range(span.range, span.extended))
    }
);

layout_query!(ta_repair_mixed, |engine, source, english, thai, options| {
    engine
        .repair_mixed(source, &english, &thai, options.thresholds())
        .map(|(converted, source_layout)| Result::text(converted, source_layout))
});
