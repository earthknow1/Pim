//! What goes into the engine and what comes out. Every position counts UTF-16 units.
use std::ops::Range;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Layout {
    English,
    Thai,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Mode {
    Auto,
    Suggest,
}

#[derive(Clone, Copy, Debug)]
pub struct Question<'a> {
    pub text: &'a str,
    /// The layout that each UTF-16 unit was typed in, `None` for units that were not typed.
    /// Without the whole list the engine judges by the script of each letter.
    pub layouts: Option<&'a [Option<Layout>]>,
    /// The layout that is active now.
    pub source: Layout,
    /// `None` is the end of the text.
    pub caret: Option<usize>,
    pub mode: Mode,
    /// Names that tell apps and fields apart. A change starts a new history by itself.
    /// In a field named `password`, `passcode` or `secure` the network does not take part.
    pub app: Option<&'a str>,
    pub field: Option<&'a str>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Correction {
    pub range: Range<usize>,
    /// Has exactly as many UTF-16 units as `range`.
    pub replacement: String,
    /// The layout that the keys were typed in. The replacement is in the other one.
    pub from: Layout,
    /// 0 to 1.
    pub confidence: f64,
    pub certain: bool,
    /// For logs and tests, not for display.
    pub reason: &'static str,
    /// The sentence in which the engine found it.
    pub home: Range<usize>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Answer {
    /// In ascending order, never overlapping.
    pub corrections: Vec<Correction>,
    /// The layout to switch to after the corrections, Auto only.
    pub next: Option<Layout>,
    /// The sentence at the caret.
    pub sentence: Range<usize>,
    /// The sentence whose corrections are current, Suggest only.
    pub active: Option<Range<usize>>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum FeedbackKind {
    Accept,
    ManualCorrect,
    Undo,
    ManualRevert,
    Dismiss,
    /// Makes a lasting rule, for this app or for all.
    Remember {
        everywhere: bool,
    },
}

/// What the person did with a correction. The C interface does not offer this yet.
#[derive(Clone, Copy, Debug)]
pub struct Feedback<'a> {
    pub kind: FeedbackKind,
    pub original: &'a str,
    pub replacement: Option<&'a str>,
    pub chosen: Option<&'a str>,
    pub before: &'a str,
    pub after: &'a str,
    pub app: Option<&'a str>,
    pub field: Option<&'a str>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Rule {
    pub id: String,
    pub original: String,
    /// `None` means: leave the original alone.
    pub chosen: Option<String>,
    /// `None` means everywhere.
    pub app: Option<String>,
}
