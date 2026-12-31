//! Auto and Suggest: finds text typed in the wrong keyboard layout, key by key and with a memory.
//! A port of the frozen JavaScript engine 11. All positions count UTF-16 units.
//!
//! [`Engine`] is everything that a host needs. The data comes from the host too, see [`pack`].
#![forbid(unsafe_code)]
use std::{
    collections::HashMap,
    sync::{Arc, OnceLock},
};

macro_rules! re {
    ($r:literal) => {{
        static RX: std::sync::LazyLock<regex::Regex> =
            std::sync::LazyLock::new(|| regex::Regex::new($r).unwrap());
        &*RX
    }};
}
macro_rules! test {
    ($s:expr, $r:literal) => {
        re!($r).is_match($s)
    };
}
macro_rules! feat { ($($x:expr),* $(,)?) => { [$(quant(Feature::value($x))),*] } }
fn quant(v: f64) -> u8 {
    if v.is_nan() {
        96
    } else {
        ((v * 2. + 0.5).floor() + 96.) as u8
    }
}
fn sigmoid(x: f64) -> f64 {
    1. / (1. + (-x).exp())
}
fn f32v(x: f64) -> f64 {
    x as f32 as f64
}
fn avg(a: &[f64]) -> f64 {
    a.iter().sum::<f64>() / a.len() as f64
}
fn min(a: &[f64]) -> f64 {
    a.iter().copied().fold(f64::INFINITY, f64::min)
}
fn letters(s: &str) -> bool {
    !s.is_empty() && s.bytes().all(|b| b.is_ascii_alphabetic())
}
fn digits(s: &str) -> bool {
    !s.is_empty() && s.bytes().all(|b| b.is_ascii_digit())
}
fn num(s: &str) -> bool {
    test!(s, r"^[+-]?[0-9]+(?:[.,:/-][0-9]+)*%?$")
}
fn roman(s: &str) -> bool {
    test!(s, r#"^["(]*[a-zA-Z]+(?:['-][a-zA-Z]+)*[.!?,;:)]*$"#)
}
fn initial(s: &str) -> bool {
    test!(
        s,
        r"(?-u:^(?:https?:|www\.|[$@#][\w-]|--|~?/\w+/|\.\.?/|[A-Za-z]:\\)|[_@\\\x60]|::|=>|==|->|&&|\|\||://)"
    )
}
fn code(s: &str) -> bool {
    initial(s)
        || test!(
            s,
            r#"(?-u:^(?:[A-Za-z0-9-]+[.][a-z]{2,6}|\w+/[A-Za-z][\w./-]*|\w+\[\d+\]?|-[a-z]|[(][a-z]+[)]|[a-z]\d[a-z]{1,3}|[a-z]{1,6}\d|[A-Z0-9]+[.!?]?|['"]?\w*\[\w+\]['"]?)$|\|)"#
        )
}
fn expr(s: &str) -> bool {
    test!(
        s,
        r#"(?i-u)^[("']?[a-z_][\w.]*((?:::|==|&&|\|\|)[a-z_][\w.]*)+(?:<[\w,]+>)?["']?[;)]?$"#
    )
}
fn structured(s: &str) -> bool {
    test!(
        s,
        r"(?i-u)^(?:https?://|[\w.+'-]+@[\w-]+\.|(?:[.~-]*/|[a-z]:\\)\w|--[a-z]{2,}|\w+(?:/[a-z]+|\[\w+\]|_\w+))"
    )
}
fn clean(s: &str) -> &str {
    s.trim_start_matches(['"', '\'', '(', '['])
        .trim_end_matches(['.', ',', ';', ':', '!', '?', '…', '\'', '"', ']', ')'])
}
fn th(c: u16) -> bool {
    (0xe01..=0xe4e).contains(&c)
}
fn thai(c: u16) -> bool {
    (0xe01..=0xe5b).contains(&c)
}
fn valid(c: u16) -> bool {
    matches!(c,0xe01..=0xe2e|0xe40..=0xe44)
}
fn mark(c: u16) -> bool {
    matches!(c,0xe30|0xe32..=0xe3a|0xe48..=0xe4e)
}
fn ws(c: u16) -> bool {
    matches!(c,9..=13|32|160|0x1680|0x2000..=0x200a|0x2028|0x2029|0x202f|0x205f|0x3000|0xfeff)
}
fn units(s: &str) -> Vec<u16> {
    s.encode_utf16().collect()
}
fn string(t: &[u16]) -> String {
    String::from_utf16_lossy(t)
}
fn at<T: Default + Copy>(x: &[T], i: usize) -> T {
    x.get(i).copied().unwrap_or_default()
}
fn count(map: &Counts, key: &str) -> f64 {
    map.get(key).copied().unwrap_or(0.)
}
const E: u8 = b'e';
const T: u8 = b't';
fn other(l: u8) -> u8 {
    if l == E {
        T
    } else {
        E
    }
}
fn named(l: u8) -> Layout {
    if l == E {
        Layout::English
    } else {
        Layout::Thai
    }
}
fn side(l: u8) -> usize {
    usize::from(l == T)
}
fn layout(l: Layout) -> u8 {
    match l {
        Layout::English => E,
        Layout::Thai => T,
    }
}
fn suffix(s: &str, n: usize) -> &str {
    &s[s.len().saturating_sub(n)..]
}
fn part(s: &str, i: usize, j: usize) -> &str {
    &s[i.min(s.len())..j.min(s.len())]
}

mod api;
mod breaker;
mod lattice;
mod model;
mod net;
pub mod pack;
pub use api::{Answer, Correction, Feedback, FeedbackKind, Layout, Mode, Question, Rule};
use lattice::*;
use model::*;
use net::*;
use pack::*;

trait Feature {
    fn value(self) -> f64;
}
macro_rules! values {($($t:ty),*)=>{$(impl Feature for $t{fn value(self)->f64{self as f64}})*}}
values!(usize, u8, i32, isize, f64);
impl Feature for bool {
    fn value(self) -> f64 {
        self as u8 as f64
    }
}
const PHRASE: &str = "Consistent language over several keys";
#[derive(Clone, Copy, Default, Debug)]
struct Bridge {
    freq: f64,
    delta: f64,
    rival: f64,
    prefix: f64,
    before: usize,
    after: usize,
    size: usize,
    whole: bool,
}
#[derive(Clone, Copy, Default, Debug)]
struct Pick {
    a: usize,
    b: usize,
    l: u8,
    base: u8,
    score: f64,
    conf: f64,
    reason: &'static str,
    unit: &'static str,
    bridge: Option<Bridge>,
}
impl Pick {
    fn new(a: usize, b: usize, l: u8, base: u8, score: f64, reason: &'static str) -> Self {
        Self {
            a,
            b,
            l,
            base,
            score,
            reason,
            ..Self::default()
        }
    }
    fn resolved(a: usize, b: usize, l: u8, conf: f64, reason: &'static str) -> Self {
        Self {
            a,
            b,
            l,
            conf,
            reason,
            ..Self::default()
        }
    }
    fn offset(mut self, n: usize) -> Self {
        self.a += n;
        self.b += n;
        self
    }
    fn overlaps(&self, p: &Self) -> bool {
        self.a < p.b && p.a < self.b
    }
}
#[derive(Clone, Copy)]
struct Query<'a> {
    t: &'a [u16],
    layouts: &'a [u8],
    given: bool,
    physical: &'a [u8],
    mask: &'a [bool],
    retained: &'a [bool],
    strong: &'a [bool],
    source: u8,
    caret: usize,
    auto: bool,
    switched: bool,
    own: bool,
    continuing: bool,
    commit: usize,
    recent: usize,
}
impl Query<'_> {
    fn layout(&self, i: usize) -> u8 {
        if at(self.mask, i) {
            0
        } else {
            at(self.physical, i)
        }
    }
    fn manual(&self, b: usize, l: u8) -> bool {
        self.switched && b == self.caret
            || self.given
                && (at(self.layouts, b) == other(l)
                    || at(self.t, b) == 32 && at(self.layouts, b + 1) == other(l))
    }
    fn keys(&self, m: &Model, a: usize, b: usize) -> String {
        (a..b)
            .map(|i| {
                let x = if self.layouts[i] == T {
                    m.flip(self.t[i], T)
                } else {
                    self.t[i]
                };
                if x < 128 {
                    x as u8 as char
                } else {
                    '\0'
                }
            })
            .collect()
    }
}
mod decode;
mod policy;
mod resolve;
mod session;
mod stretch;
use decode::*;
use policy::*;
use resolve::*;
pub use session::{Engine, LONGEST_FIELD};
use stretch::*;
/// The shipped data, for the unit tests of the modules.
#[cfg(test)]
fn model() -> &'static Model {
    static MODEL: std::sync::LazyLock<Model> = std::sync::LazyLock::new(|| {
        let data = include_bytes!(concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../../Sources/TypingAssistantCore/Resources/LayoutEngine/engine.bin"
        ));
        Model::load(Pack::read(data).unwrap())
    });
    &MODEL
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn incomplete_words_in_live_previews() {
        let m = model();
        for word in ["สวั", "สวัส", "สวัสด", "สวัสดีครั"]
        {
            assert!(m.ends_in_prefix(word, T), "{word}");
        }
        for word in ["สวัสดี", "สวัสดีครับ", "สวัสดีจ้า", "วันนี้ไปไหน"]
        {
            assert!(!m.ends_in_prefix(word, T), "{word}");
        }
        assert!(!m.ends_in_prefix("meeting", E));
    }

    #[test]
    fn smoke() {
        let m = model();
        assert!(m.en.has("hello"));
        assert_eq!(m.english("Hello!"), m.en.w("hello").max(m.en.w("Hello!")));
        assert!(m.th.has(&m.physical(&units("สวัสดี"), T)));
        let t = units("ประเทศไทย");
        assert_eq!(breaker::split(&t).last().unwrap().1, t.len());
        assert!(code("http://x") && code("x[y]") && structured("--help") && expr("a::b"));
        let mut paths = Paths::default();
        for k in [
            "hello",
            "ABC",
            "4",
            "a#23",
            "9r24",
            "hello99Ggg",
            "a_____hhh",
            "ab+cd",
            "'defabc",
            "Hello+a",
        ] {
            for l in [E, T] {
                let h = vec![true; k.len()];
                Input {
                    k,
                    l,
                    manual: false,
                    held: &h,
                    closed: false,
                    space: false,
                    auto: false,
                    own: false,
                    amount: 0.,
                }
                .decode(m, &mut paths);
                stretch(m, &mut paths, k, l, true);
            }
        }
    }
}

#[cfg(test)]
mod regressions {
    use super::*;

    #[test]
    fn fusion_mark_class_skips_mai_han_akat() {
        assert!(mark('ะ' as u16));
        assert!(!mark('ั' as u16));
        assert!(mark('า' as u16));
    }

    #[test]
    fn open_number_guard_checks_the_preceding_stem() {
        let m = model();
        let mut k = m.physical(&units("มาตรา"), T);
        let stem = k.len();
        k.push_str("343");
        let held = vec![false; k.len()];
        let decisions = Input {
            k: &k,
            l: T,
            manual: false,
            held: &held,
            closed: false,
            space: true,
            auto: true,
            own: true,
            amount: 0.,
        }
        .decode(m, &mut Paths::default());
        assert!(decisions
            .iter()
            .any(|p| p.a == stem && p.b == k.len() && p.reason == "Number between Thai words"));
    }
}
