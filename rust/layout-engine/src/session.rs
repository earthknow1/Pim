use super::*;
use std::cell::OnceCell;
type Range = (usize, usize);
/// A longer field or token is not analyzed, the answer is then empty.
pub const LONGEST_FIELD: usize = 65536;
const LONGEST_TOKEN: usize = 4096;
/// Auto leaves a shorter run of keys alone when Return ends it.
const SHORTEST_AT_RETURN: usize = 4;
#[derive(Clone, Default, PartialEq, Debug)]
struct Context {
    app: Option<String>,
    field: Option<String>,
}
impl Context {
    fn new(app: Option<&str>, field: Option<&str>) -> Self {
        Self {
            app: app.map(str::to_owned),
            field: field.map(str::to_owned),
        }
    }
    fn app(&self) -> &str {
        self.app.as_deref().unwrap_or_default()
    }
    fn field(&self) -> &str {
        self.field.as_deref().unwrap_or_default()
    }
    fn same(&self, r: &Self) -> bool {
        self.app() == r.app() && self.field() == r.field()
    }
}
#[derive(Clone)]
struct Span {
    p: Pick,
    original: Vec<u16>,
    replacement: Vec<u16>,
    home: Range,
}
impl Span {
    fn correction(&self, auto: bool) -> Correction {
        let p = self.p;
        Correction {
            range: p.a..p.b,
            replacement: string(&self.replacement),
            from: named(p.l),
            confidence: p.conf,
            certain: auto || p.conf >= 0.995,
            reason: p.reason,
            home: self.home.0..self.home.1,
        }
    }
    fn same(&self, t: &[u16]) -> bool {
        t.get(self.p.a..self.p.b) == Some(&self.original)
    }
}
#[derive(Default)]
struct Carry {
    kept: Vec<Span>,
    was: Option<(Vec<u16>, Context)>,
}
impl Carry {
    fn apply(&mut self, r: &Request, mut spans: Vec<Span>, here: Range) -> (Vec<Span>, Range) {
        let t = &r.t;
        if let Some((a, ctx)) = &self.was {
            if *ctx != r.ctx {
                self.kept.clear()
            } else if a.len() != t.len() {
                let head = a.iter().zip(t).take_while(|(x, y)| x == y).count();
                let tail = a[head..]
                    .iter()
                    .rev()
                    .zip(t[head..].iter().rev())
                    .take_while(|(x, y)| x == y)
                    .count();
                let cut = a.len() - tail;
                let mv = |i: usize| {
                    if i >= cut && i > head {
                        i + t.len() - a.len()
                    } else {
                        i.min(t.len())
                    }
                };
                self.kept.retain_mut(|s| {
                    if s.p.b > head && s.p.a < cut {
                        return false;
                    }
                    s.p.a = mv(s.p.a);
                    s.p.b = mv(s.p.b);
                    s.home = (mv(s.home.0), mv(s.home.1));
                    true
                });
            }
        }
        let outside = |s: &Span| s.p.b <= here.0 || s.p.a >= here.1;
        self.kept
            .retain(|s| outside(s) || !s.same(t) && !spans.iter().any(|x| x.p.overlaps(&s.p)));
        let current = spans.len();
        for s in self.kept.iter().rev() {
            if outside(s)
                && s.same(t)
                && !r.pasted(s.p.a, s.p.b)
                && !spans.iter().any(|x| x.p.overlaps(&s.p))
            {
                spans.push(s.clone())
            }
        }
        self.kept.extend_from_slice(&spans[..current]);
        self.kept.drain(..self.kept.len().saturating_sub(200));
        self.was = Some((t.clone(), r.ctx.clone()));
        spans.sort_by_key(|s| s.p.a);
        let active = if current > 0 {
            here
        } else {
            spans
                .iter()
                .rev()
                .find(|s| s.p.b <= here.0)
                .or_else(|| spans.first())
                .map_or(here, |s| s.home)
        };
        (spans, active)
    }
}
struct Kept {
    id: String,
    original: Vec<u16>,
    app: Option<String>,
    chosen: Option<Vec<u16>>,
}
impl Kept {
    fn applies(&self, c: &Context) -> bool {
        self.app.as_deref().is_none_or(|a| a == c.app())
    }
}
struct Event {
    avoid: bool,
    tick: u64,
    ctx: Context,
    original: Vec<u16>,
    before: Vec<u16>,
    after: Vec<u16>,
}
#[derive(Default)]
struct Memory {
    tick: u64,
    serial: u64,
    rules: Vec<Kept>,
    history: Vec<Event>,
    accepted: bool,
}
fn find(t: &[u16], w: &[u16], start: usize) -> Option<usize> {
    t.get(start..)?
        .windows(w.len())
        .position(|x| x == w)
        .map(|i| i + start)
}
impl Memory {
    fn allowed(&self, r: &Request, a: usize, b: usize) -> bool {
        if self.history.is_empty() && self.rules.is_empty() {
            return true;
        }
        let t = &r.t;
        let raw = &t[a..b];
        let current = |h: &Event| self.tick - h.tick < 512 && h.ctx.same(&r.ctx);
        for h in &self.history {
            if h.avoid && current(h) {
                if let Some(i) = find(t, &h.original, (a + 1).saturating_sub(h.original.len())) {
                    if i < b
                        && t[..i].ends_with(&h.before)
                        && t[i + h.original.len()..].starts_with(&h.after)
                    {
                        return false;
                    }
                }
            }
        }
        let matches = |w: &[u16]| raw == w || b == r.caret && w.starts_with(raw);
        if self
            .rules
            .iter()
            .any(|x| x.chosen.is_none() && x.applies(&r.ctx) && matches(&x.original))
        {
            return false;
        }
        !self
            .history
            .iter()
            .rev()
            .find(|h| {
                current(h)
                    && matches(&h.original)
                    && t[..a].ends_with(&h.before)
                    && (t[b..].starts_with(&h.after) || b == t.len())
            })
            .is_some_and(|h| h.avoid)
    }
    fn append(&self, m: &Model, r: &Request, p: Pick, here: Range, spans: &mut Vec<Span>) {
        if !self.allowed(r, p.a, p.b) {
            return;
        }
        let raw = &r.t[p.a..p.b];
        for w in self
            .history
            .iter()
            .filter(|x| x.avoid)
            .map(|x| &x.original)
            .chain(
                self.rules
                    .iter()
                    .filter(|x| x.chosen.is_none())
                    .map(|x| &x.original),
            )
        {
            if w.len() >= raw.len() {
                continue;
            }
            let mut i = 0;
            while let Some(j) = find(raw, w, i) {
                if !self.allowed(r, p.a + j, p.a + j + w.len()) {
                    return;
                }
                i = j + 1
            }
        }
        spans.push(Span {
            p,
            original: raw.to_vec(),
            replacement: raw.iter().map(|&x| m.flip(x, p.l)).collect(),
            home: here,
        })
    }
    fn emit(
        &self,
        m: &Model,
        r: &Request,
        p: Pick,
        here: Range,
        (spans, next): (&mut Vec<Span>, &mut u8),
    ) {
        if !self.allowed(r, p.a, p.b) {
            return;
        }
        if !r.auto && p.l == E && p.b - p.a >= 12 {
            let replacement: Vec<_> = r.t[p.a..p.b].iter().map(|&c| m.flip(c, E)).collect();
            let mut a = 0;
            for (_, b) in breaker::split(&replacement) {
                if b < replacement.len() && (b - a < 5 || replacement.len() - b < 3) {
                    continue;
                }
                self.append(
                    m,
                    r,
                    Pick {
                        a: p.a + a,
                        b: p.a + b,
                        ..p
                    },
                    here,
                    spans,
                );
                a = b
            }
        } else {
            self.append(m, r, p, here, spans)
        }
        if r.auto && p.b == r.caret && r.source == p.l && spans.last().is_some_and(|s| s.p.b == p.b)
        {
            *next = other(p.l)
        }
    }
}
#[derive(Clone)]
struct Request {
    t: Vec<u16>,
    layouts: Vec<u8>,
    given: bool,
    source: u8,
    caret: usize,
    auto: bool,
    ctx: Context,
    confirmed: Option<Pick>,
    cut: Option<usize>,
    erased: Option<Vec<u16>>,
}
impl Request {
    fn pasted(&self, a: usize, b: usize) -> bool {
        self.given && self.layouts[a..b].contains(&b'?')
    }
    fn sentence(&self, m: &Model) -> Range {
        let t = &self.t;
        let mut start = 0;
        let mut i = 0;
        let br = |x| matches!(x, 10 | 13 | 0x85 | 0x2028 | 0x2029 | 0xfffc | 0xfeff);
        let native = |x| matches!(x, 46 | 33 | 63 | 0x2026 | 0x3002 | 0xff01 | 0xff1f);
        while i < t.len() {
            let a = i;
            let c = t[i];
            i += 1;
            if br(c) {
                while i < t.len() && br(t[i]) {
                    i += 1
                }
                if i <= self.caret {
                    start = i;
                    continue;
                }
                return (start, i);
            }
            if native(c) {
                while i < t.len() && native(t[i]) {
                    i += 1
                }
            } else if !(thai(c) || c == 43)
                || !matches!(m.flip(c, T), 46 | 33 | 63)
                || self.given && self.layouts[a] != T
            {
                continue;
            }
            if i == t.len() || !ws(t[i]) {
                continue;
            }
            let left = t[..a].iter().rposition(|&x| ws(x)).map_or(0, |p| p + 1);
            let token = &t[left..a];
            if !native(c) || !token.is_empty() && token.iter().copied().all(th) {
                let key = m.physical(token, T);
                if !letters(&key)
                    || !m.en.has(&key.to_ascii_lowercase())
                    || m.th.has(&key)
                    || m.delta(&key, true) >= 0.
                {
                    continue;
                }
            } else if t[a..i].iter().all(|x| matches!(x, 46 | 33 | 63))
                && (token.len() < 3 || !letters(&m.physical(token, E)))
            {
                continue;
            }
            if i < self.caret {
                start = i
            } else {
                return (start, i);
            }
        }
        (start, t.len())
    }
    fn mask(&self) -> Vec<bool> {
        let mut mask = vec![false; self.t.len()];
        if !self.t.iter().any(|x| matches!(x, 96 | 47)) {
            return mask;
        }
        let raw = string(&self.t);
        for regex in [
            re!(r"\x60{3}[\s\S]*?(?:\x60{3}|$)|(?:^|\s)\x60[^\x60\n]*(?:\x60|$)"),
            re!(
                r#"(?:^|[\s=])(?:"(?:\.\.?|~)?/[^"\n]*(?:"|$)|'(?:\.\.?|~)?/[^'\n]*(?:'|$)|(?:\.\.?|~)?/(?:\\.|[^\s"'\\])*(?:\\ |"[^"\n]*(?:"|$))(?:\\.|[^\s"'\\])*)"#
            ),
        ] {
            let (mut prev, mut a) = (0, 0);
            for hit in regex.find_iter(&raw) {
                a += raw[prev..hit.start()].encode_utf16().count();
                let b = a + hit.as_str().encode_utf16().count();
                mask[a..b].fill(true);
                a = b;
                prev = hit.end();
            }
        }
        mask
    }
}
#[derive(Default)]
struct State {
    /// `None` when nothing was offered. After an accepted suggestion the offers that are left stay here, also when none is.
    previous: Option<Vec<Span>>,
    last: Option<Request>,
    pending: Option<Vec<u16>>,
    recent: Option<Vec<u16>>,
    carry: Carry,
    paths: Paths,
    cache: Cache,
    regions: HashMap<(u8, bool, String), Vec<Strong>>,
    memo: HashMap<Memo, Vec<Pick>>,
    net: Net,
}
#[derive(Hash, Eq, PartialEq)]
struct Memo {
    auto: bool,
    l: u8,
    space: bool,
    closed: bool,
    manual: bool,
    own: bool,
    held: Vec<bool>,
    raw: Vec<u16>,
    amount: u64,
}
/// One typing session with its memory. It is not shared: whoever owns it asks one question at a time.
pub struct Engine {
    model: Model,
    label: String,
    mem: Memory,
    state: State,
}
impl Engine {
    /// `None` when the data is missing, damaged or made for another generation of this code.
    pub fn load(data: &[u8]) -> Option<Self> {
        let pack = Pack::read(data)?;
        let label = pack.label.to_owned();
        // The checksum already failed for damaged files. This covers a file that was built wrongly.
        let model = std::panic::catch_unwind(|| Model::load(pack)).ok()?;
        Some(Self {
            model,
            label,
            mem: Memory::default(),
            state: State::default(),
        })
    }
    pub fn ends_in_prefix(&self, correction: &Correction) -> bool {
        self.model
            .ends_in_prefix(&correction.replacement, other(layout(correction.from)))
    }

    /// The version of the data, which names the frozen engine it was taken from.
    pub fn label(&self) -> &str {
        &self.label
    }
    /// Forgets the text and the feedback, but not the rules.
    pub fn reset_session(&mut self) {
        self.mem.history.clear();
        self.mem.tick = 0;
        self.mem.accepted = false;
        self.state = State {
            net: std::mem::take(&mut self.state.net),
            ..State::default()
        };
    }
    pub fn rules(&self) -> Vec<Rule> {
        let rule = |kept: &Kept| Rule {
            id: kept.id.clone(),
            original: string(&kept.original),
            chosen: kept.chosen.as_deref().map(string),
            app: kept.app.clone(),
        };
        self.mem.rules.iter().map(rule).collect()
    }
    pub fn forget_rule(&mut self, id: &str) {
        self.mem.rules.retain(|r| r.id != id)
    }
    pub fn learn(&mut self, event: &Feedback) {
        let original = units(event.original);
        let ctx = Context::new(event.app, event.field);
        if event.kind != FeedbackKind::Accept {
            self.state.carry.kept.retain(|s| s.original != original)
        }
        if original.is_empty() {
            return;
        }
        let h = &mut self.mem;
        h.accepted = event.kind == FeedbackKind::Accept;
        if let FeedbackKind::Remember { everywhere } = event.kind {
            let app = (!everywhere).then(|| ctx.app().to_owned());
            h.rules.retain(|r| r.original != original || r.app != app);
            let chosen = units(event.chosen.unwrap_or_default());
            let chosen = (!chosen.is_empty() && chosen != original).then_some(chosen);
            h.serial += 1;
            h.rules.push(Kept {
                id: h.serial.to_string(),
                original,
                chosen,
                app,
            });
            return;
        }
        let avoid = match event.kind {
            FeedbackKind::Accept | FeedbackKind::Remember { .. } => false,
            FeedbackKind::ManualCorrect => event.chosen != event.replacement,
            FeedbackKind::Undo | FeedbackKind::ManualRevert | FeedbackKind::Dismiss => true,
        };
        let before = units(event.before);
        h.history.push(Event {
            ctx,
            original,
            tick: h.tick,
            avoid,
            before: before[before.len().saturating_sub(24)..].to_vec(),
            after: event.after.encode_utf16().take(24).collect(),
        });
        if h.history.len() > 64 {
            h.history.remove(0);
        }
    }
    pub fn analyze(&mut self, question: &Question) -> Answer {
        self.analyze_units(question, units(question.text))
    }
    /// What Auto would change if Return ended the last word now. The question itself leaves no trace
    /// in the memory, so a host can ask it after every key and use the answer or not.
    pub fn at_return(&mut self, question: &Question) -> Answer {
        let mut t = units(question.text);
        let n = t.len();
        let run = t.iter().rev().take_while(|&&c| !ws(c)).count();
        // A message that is sent cannot be taken back, and a short word says too little.
        if question.mode != Mode::Auto
            || question.caret.is_some_and(|caret| caret < n)
            || run < SHORTEST_AT_RETURN
            || n >= LONGEST_FIELD
            || run >= LONGEST_TOKEN
        {
            return Answer {
                corrections: Vec::new(),
                next: None,
                sentence: 0..n,
                active: None,
            };
        }
        t.push(32);
        let layouts = question
            .layouts
            .map(|l| [l, &[Some(question.source)]].concat());
        let closed = Question {
            layouts: layouts.as_deref(),
            caret: None,
            ..*question
        };
        let (tick, accepted) = (self.mem.tick, self.mem.accepted);
        let s = &mut self.state;
        let (last, pending, recent) = (s.last.clone(), s.pending.clone(), s.recent.clone());
        let (previous, carry) = (s.previous.take(), std::mem::take(&mut s.carry));
        let mut answer = self.analyze_units(&closed, t);
        // Nobody typed the space, so no range may reach it.
        answer.sentence = answer.sentence.start.min(n)..answer.sentence.end.min(n);
        for c in &mut answer.corrections {
            c.home.end = c.home.end.min(n);
        }
        (self.mem.tick, self.mem.accepted) = (tick, accepted);
        // The caches hold answers for whole keys, so they may keep what they learned here.
        self.state = State {
            previous,
            last,
            pending,
            recent,
            carry,
            ..std::mem::take(&mut self.state)
        };
        answer
    }
    /// `t` stands for the text of the question and may hold unpaired surrogates.
    fn analyze_units(&mut self, question: &Question, t: Vec<u16>) -> Answer {
        let m = &self.model;
        let n = t.len();
        let ctx = Context::new(question.app, question.field);
        let auto = question.mode == Mode::Auto;
        let source = layout(question.source);
        let caret = question.caret.map_or(n, |x| n.min(x));
        // Bound the working set on untrusted input. Never analyze a truncated
        // token or let an offer from a previous field escape this guard.
        if n > LONGEST_FIELD
            || t.split(|&c| ws(c) || matches!(c, 0x200b | 0xfffc))
                .any(|w| w.len() > LONGEST_TOKEN)
        {
            self.reset_session();
            return Answer {
                corrections: Vec::new(),
                next: None,
                sentence: 0..n,
                active: (!auto).then_some(0..n),
            };
        }
        let given = question.layouts.is_some();
        let mut layouts: Vec<u8> = question
            .layouts
            .unwrap_or_default()
            .iter()
            .map(|l| l.map_or(b'?', layout))
            .collect();
        layouts.resize(n, b'?');
        let physical: Vec<_> = t
            .iter()
            .enumerate()
            .map(|(i, &c)| {
                let l = if given {
                    layouts[i]
                } else if thai(c) {
                    T
                } else {
                    E
                };
                if matches!(l, E | T) && m.maps(c, l) {
                    l
                } else {
                    0
                }
            })
            .collect();
        if !given {
            for i in 0..n {
                if physical[i] != 0 {
                    layouts[i] = physical[i]
                }
            }
        }
        let mut r = Request {
            t,
            layouts,
            given,
            caret,
            source,
            ctx,
            auto,
            confirmed: None,
            cut: None,
            erased: None,
        };
        let here = r.sentence(m);
        let mask = r.mask();
        let s = &mut self.state;
        let h = &mut self.mem;
        h.tick += 1;
        let last = s.last.take();
        let prev = last.as_ref().filter(|v| v.ctx.same(&r.ctx));
        let toggle = prev.is_some_and(|v| {
            v.t == r.t
                && v.caret == caret
                && v.given == given
                && v.layouts == r.layouts
                && v.source != source
        });
        let switched = toggle
            && given
            && caret > 0
            && r.layouts[caret - 1] == other(source)
            && r.t[caret - 1] != 32
            && s.pending.as_ref() != Some(&r.t);
        let mut retained = vec![false; n];
        let mut strong = vec![false; n];
        let mut next = 0;
        let accept = std::mem::take(&mut h.accepted)
            && !auto
            && s.previous.is_some()
            && prev.is_some_and(|v| v.t.len() == n);
        if let Some(v) = prev.filter(|v| !auto && n >= v.t.len()) {
            let delta = n - v.t.len();
            if caret >= delta
                && v.t[..caret - delta] == r.t[..caret - delta]
                && v.t[caret - delta..] == r.t[caret..]
            {
                for span in s.previous.iter().flatten() {
                    let p = span.p;
                    for i in p.a..p.b {
                        let j = if i < caret - delta { i } else { i + delta };
                        if !given || v.given && r.layouts[j] == v.layouts[i] {
                            if p.reason == PHRASE {
                                strong[j] = true
                            } else {
                                retained[j] = true
                            }
                        }
                    }
                }
            }
        }
        let mut spans = vec![];
        if accept {
            spans = s
                .previous
                .iter()
                .flatten()
                .filter(|x| x.same(&r.t) && !r.pasted(x.p.a, x.p.b))
                .cloned()
                .collect();
            for p in &mut spans {
                p.home = here
            }
        } else {
            let own =
                auto && prev.is_some() && s.pending.as_ref().is_some_and(|v| r.t.starts_with(v));
            if !own {
                s.pending = None
            }
            let continuing = auto
                && prev.is_some()
                && s.recent.as_ref().is_some_and(|v| {
                    r.t.starts_with(v) && at(&r.t, v.len()) == 32 && caret > v.len()
                });
            if !continuing {
                s.recent = None
            }
            let q = Query {
                t: &r.t,
                layouts: &r.layouts,
                given,
                physical: &physical,
                mask: &mask,
                retained: &retained,
                strong: &strong,
                source,
                caret,
                auto,
                switched,
                own,
                continuing,
                commit: s.pending.as_ref().map_or(0, Vec::len),
                recent: s.recent.as_ref().map_or(0, Vec::len),
            };
            let (windows, selections) = s.select(m, h, &r, q, here);
            let scores = OnceCell::new();
            for (a, b) in windows {
                if !h.history.is_empty() && !h.allowed(&r, a, b) {
                    continue;
                }
                let mut inside = selections
                    .iter()
                    .copied()
                    .filter(|p| p.a >= a && p.b <= b)
                    .collect::<Vec<_>>();
                inside.sort_by(|x, y| {
                    y.base
                        .cmp(&x.base)
                        .then(y.conf.total_cmp(&x.conf))
                        .then((y.b - y.a).cmp(&(x.b - x.a)))
                });
                let prior = inside
                    .iter()
                    .enumerate()
                    .filter(|(i, p)| !inside[..*i].iter().any(|x| x.overlaps(p)))
                    .map(|(_, p)| *p)
                    .collect();
                let neural = || {
                    s.net.evidence(
                        &m.net,
                        m,
                        q,
                        test!(r.ctx.field(), r"(?i-u)password|passcode|secure"),
                    )
                };
                let pieces = resolve(
                    m,
                    q,
                    a,
                    b,
                    prior,
                    &mut s.cache,
                    &mut s.paths,
                    neural,
                    &scores,
                );
                if pieces.iter().all(|p| h.allowed(&r, p.a, p.b)) {
                    for p in pieces {
                        h.emit(m, &r, p, here, (&mut spans, &mut next))
                    }
                }
            }
            if let Some(last) = prev {
                retry(m, h, &mut r, last, here, &mask, (&mut spans, &mut next))
            }
            spans.sort_by_key(|x| x.p.a);
            let head = |b| {
                let mut t = r.t[..b].to_vec();
                for x in &spans {
                    if x.p.b <= b {
                        t[x.p.a..x.p.b].copy_from_slice(&x.replacement)
                    }
                }
                t
            };
            if auto && !spans.is_empty() {
                s.recent = Some(head(spans.last().unwrap().p.b))
            }
            if next != 0 {
                s.pending = Some(head(caret))
            }
        }
        let mut active = None;
        if auto {
            s.previous = None;
            s.carry = Carry::default()
        } else {
            s.previous = (accept || !spans.is_empty()).then(|| spans.clone());
            let (shown, current) = s.carry.apply(&r, spans, here);
            spans = shown;
            active = Some(current.0..current.1);
        }
        s.last = Some(r);
        Answer {
            corrections: spans.iter().map(|x| x.correction(auto)).collect(),
            next: (next != 0).then(|| named(next)),
            sentence: here.0..here.1,
            active,
        }
    }
}

fn retry(
    m: &Model,
    h: &Memory,
    r: &mut Request,
    last: &Request,
    here: Range,
    mask: &[bool],
    (spans, next): (&mut Vec<Span>, &mut u8),
) {
    let caret = r.caret;
    let source = r.source;
    if last.auto != r.auto
        || !r.given
        || !last.given
        || caret != r.t.len()
        || last.caret != last.t.len()
    {
        return;
    }
    let mut offer = |r: &mut Request, p: Pick| {
        if p.a < here.0 || mask[p.a..p.b].contains(&true) || !h.allowed(r, p.a, p.b) {
            return;
        }
        if !r.auto {
            r.confirmed = Some(p)
        }
        if !spans.iter().any(|s| s.p.overlaps(&p)) {
            h.emit(m, r, p, here, (spans, next))
        }
    };
    let feedback = h.history.last().is_some_and(|x| x.tick == h.tick - 1);
    if let Some(p) = last.confirmed {
        if !feedback
            && r.t.starts_with(&last.t[..p.b])
            && r.layouts.starts_with(&last.layouts[..p.b])
        {
            offer(r, p)
        }
    }
    if caret + 1 == last.caret {
        r.cut = Some(caret);
        if feedback
            || source != last.source
            || last
                .cut
                .is_some_and(|i| last.erased.is_none() || i != last.caret)
            || !last.t.starts_with(&r.t)
            || !last.layouts.starts_with(&r.layouts)
            || last.layouts[caret] != source
        {
            return;
        }
        r.erased = Some(last.erased.as_ref().unwrap_or(&last.t).clone());
        return;
    }
    let (Some(erased), Some(a)) = (&last.erased, last.cut) else {
        return;
    };
    if feedback
        || source != last.source
        || caret != last.caret + 1
        || !r.t.starts_with(&last.t)
        || !erased.starts_with(&r.t)
        || !r.layouts.starts_with(&last.layouts)
        || r.layouts[caret - 1] != source
    {
        return;
    }
    if caret < erased.len() {
        r.erased = Some(erased.clone());
        r.cut = Some(a);
        return;
    }
    let mut b = caret;
    while b > a && ws(r.t[b - 1]) {
        b -= 1
    }
    if b < a + 3 || a > 0 && !ws(r.t[a - 1]) && r.layouts[a - 1] == source {
        return;
    }
    let k = &m.physical(&r.t[a..b], source);
    let to = other(source);
    let low = k.to_ascii_lowercase();
    if if source == E {
        code(k) || m.standard(&low) || num(k)
    } else {
        !roman(k)
    } {
        return;
    }
    if m.fit(k, source) >= 0.
        || m.lex(source).pre(if source == E { &low } else { k })
        || m.fit(k, to) < 2.
        || m.lex(to).score(k, true) <= m.lex(source).score(k, true)
    {
        return;
    }
    offer(
        r,
        Pick::resolved(a, b, source, 0.99, "Same keys retyped after deletion"),
    )
}
struct Row {
    a: usize,
    b: usize,
    left: usize,
    right: usize,
    l: u8,
    k: String,
    closed: bool,
}
struct Word {
    a: usize,
    b: usize,
    k: String,
    closed: bool,
    tier: bool,
}
fn put(offers: &mut Vec<Pick>, p: Pick) {
    if let Some(x) = offers.iter_mut().find(|x| x.a == p.a && x.b == p.b) {
        *x = p
    } else {
        offers.push(p)
    }
}
impl State {
    fn select(
        &mut self,
        m: &Model,
        h: &Memory,
        r: &Request,
        q: Query,
        here: Range,
    ) -> (Vec<Range>, Vec<Pick>) {
        let (t, caret, auto, own) = (q.t, q.caret, q.auto, q.own);
        let mut offers: Vec<Pick> = vec![];
        let mut strong = vec![];
        let mut rows = vec![];
        let mut windows = vec![];
        let mut weak = vec![];
        let mut votes = vec![];
        let add = |p: Pick, offers: &mut Vec<Pick>, votes: &mut Vec<Pick>| {
            if p.a >= p.b
                || !h.allowed(r, p.a, p.b)
                || offers
                    .iter()
                    .any(|x| x.a == p.a && x.b == p.b && x.base >= p.base)
            {
                return;
            }
            put(offers, p);
            votes.push(p)
        };
        let sep = |c: u16| ws(c) || matches!(c, 0x200b | 0xfffc);
        let mut pos = here.0;
        while pos < here.1 {
            if sep(t[pos]) {
                pos += 1;
                continue;
            }
            let left = pos;
            while pos < here.1 && !sep(t[pos]) {
                pos += 1
            }
            let right = pos;
            if auto && (right + 24 < caret || left >= caret) {
                continue;
            }
            windows.push((left, right));
            let mut j = left;
            while j < right {
                let a = j;
                let l = q.physical[j];
                j += 1;
                if l == 0 {
                    continue;
                }
                while j < right && q.physical[j] == l {
                    j += 1
                }
                if j - a < 4 || auto && (j > caret || j + 24 < caret) {
                    continue;
                }
                let closed = j < t.len();
                let k = m.physical(&t[a..j], l);
                let id = (l, closed, k);
                if self.regions.len() >= 1024 {
                    self.regions.clear()
                }
                let regions = self
                    .regions
                    .entry(id)
                    .or_insert_with_key(|id| stretch(m, &mut self.paths, &id.2, l, closed));
                for p in regions {
                    if h.allowed(r, a + p.a, a + p.b) {
                        strong.push(Strong {
                            a: a + p.a,
                            b: a + p.b,
                            ..*p
                        })
                    }
                }
            }
            let token = &t[left..right];
            if !q.retained[left]
                && !token.iter().copied().any(thai)
                && token != [95]
                && code(&string(token))
            {
                continue;
            }
            let mut i = left;
            while i < right {
                let a = i;
                let l = q.layout(i);
                i += 1;
                if l == 0 {
                    continue;
                }
                while i < right && q.layout(i) == l && !(auto && i == caret) {
                    i += 1
                }
                let b = i;
                let n = b - a;
                let closed = b < t.len() || q.switched && b == caret;
                if auto
                    && (b > caret || b + 24 < caret || b == caret && b < right && q.layout(b) == l)
                {
                    continue;
                }
                let raw = &t[a..b];
                let k = &m.physical(raw, l);
                let mixed = left < a || b < right;
                if !mixed || !q.mask[left..right].contains(&true) {
                    rows.push(Row {
                        a,
                        b,
                        left,
                        right,
                        l,
                        k: k.clone(),
                        closed,
                    })
                }
                if l == E
                    && !q.retained[a]
                    && !closed
                    && n <= 4
                    && m.th.pre(k)
                    && !m.th.has(k)
                    && a > 0
                    && th(t[a - 1])
                {
                    continue;
                }
                if auto
                    && l == T
                    && own
                    && closed
                    && n >= 2
                    && th(raw[n - 2])
                    && raw[n - 1] == 43
                    && a < q.commit
                    && b > q.commit
                {
                    add(
                        Pick::new(b - 1, b, l, 1, 10., "Punctuation after Thai"),
                        &mut offers,
                        &mut votes,
                    );
                    continue;
                }
                if auto && l == T && n >= 3 {
                    if raw[0] == 0xe52
                        && valid(raw[1])
                        && raw[2..].iter().copied().all(th)
                        && m.delta(&k[1..], false) > 8.
                    {
                        add(
                            Pick::new(a, a + 1, l, 1, 12., "Thai tag"),
                            &mut offers,
                            &mut votes,
                        );
                        continue;
                    }
                    if own
                        && closed
                        && n >= 5
                        && raw[n - 1] == 0xe0b
                        && raw[..n - 1].iter().copied().all(th)
                        && m.th.w(&k[n - 3..n - 1]) >= 5.
                        && !m.th.has(&k[n - 3..])
                        && m.delta(&k[..n - 1], false) > 10.
                        && !m.th.has(k)
                    {
                        add(
                            Pick::new(b - 1, b, l, 1, 11., "Colon following Thai"),
                            &mut offers,
                            &mut votes,
                        );
                        continue;
                    }
                }
                let manual = q.switched && b == caret || closed && q.manual(b, l);
                let held = &q.retained[a..b];
                let space = a > 0 && t[a - 1] == 32;
                let amount = if l == T && k.bytes().any(|c| c.is_ascii_digit()) {
                    number_context(
                        m,
                        &string(&t[a.saturating_sub(24)..a]),
                        &string(&t[b..t.len().min(b + 24)]),
                    )
                } else {
                    0.
                };
                let id = Memo {
                    auto,
                    l,
                    space,
                    closed,
                    manual,
                    own,
                    held: if held.contains(&true) {
                        held.to_vec()
                    } else {
                        vec![]
                    },
                    raw: raw.to_vec(),
                    amount: amount.to_bits(),
                };
                if self.memo.len() > 1024 {
                    self.memo.clear()
                }
                let mut decisions = self
                    .memo
                    .entry(id)
                    .or_insert_with(|| {
                        Input {
                            k,
                            l,
                            held,
                            closed,
                            manual,
                            auto,
                            own,
                            space,
                            amount,
                        }
                        .decode(m, &mut self.paths)
                    })
                    .clone();
                if h.rules
                    .iter()
                    .rev()
                    .find(|x| x.original == raw && x.applies(&r.ctx))
                    .and_then(|x| x.chosen.as_ref())
                    .is_some_and(|w| w.iter().copied().eq(raw.iter().map(|&c| m.flip(c, l))))
                {
                    decisions = vec![Pick::new(0, n, l, 4, 100., "Remembered preference")]
                }
                if decisions.is_empty()
                    && q.continuing
                    && l == T
                    && n >= 2
                    && letters(k)
                    && m.english(k) >= 8.
                    && m.delta(k, true) < -6.
                    && !m.th.pre(k)
                    && !m.th.has(k)
                {
                    decisions.push(Pick::new(0, n, l, 1, 10., "Continuing an English phrase"))
                }
                if decisions.is_empty()
                    && l == T
                    && a > 0
                    && n >= 3
                    && !closed
                    && space
                    && test!(&string(&t[..a]), r"[a-zA-Z]+ [^ ]+ $")
                {
                    let strength =
                        m.delta(k, true) + 0.6 * (m.th.w(k).max(0.) - m.english(k).max(0.));
                    if m.english(k) >= 10.
                        && m.th.w(k) < 1.
                        && m.th.p(k) < 1.
                        && strength < -14.
                        && letters(k)
                    {
                        decisions.push(Pick::new(
                            0,
                            n,
                            l,
                            1,
                            -strength,
                            "Frequent English spelling in context",
                        ))
                    }
                }
                if decisions.is_empty()
                    && l == E
                    && k == "q"
                    && closed
                    && votes.iter().any(|p| p.l == E && p.b + 1 == a)
                {
                    decisions.push(Pick::new(
                        0,
                        1,
                        l,
                        1,
                        9.,
                        "Thai repetition after a correction",
                    ))
                }
                if decisions.is_empty() {
                    if l == T
                        && n <= 4
                        && !mixed
                        && test!(k, r"^(?:[AIai]|[A-Z][a-z]{1,3}|[a-z]{2,4})$")
                        && m.english(k) >= 8.
                        && (closed || !m.th.pre(k) || m.english(k) >= 11.)
                    {
                        weak.push(Word {
                            a,
                            b,
                            k: k.clone(),
                            closed,
                            tier: false,
                        })
                    }
                } else if decisions.iter().all(|p| h.allowed(r, a + p.a, a + p.b)) {
                    for p in decisions {
                        add(p.offset(a), &mut offers, &mut votes)
                    }
                }
            }
        }
        if !weak.is_empty() {
            weak.extend(votes.iter().filter(|p| p.l == T).map(|p| Word {
                a: p.a,
                b: p.b,
                k: m.physical(&t[p.a..p.b], T),
                closed: false,
                tier: true,
            }));
            weak.sort_by_key(|w| w.a);
            for (idx, w) in weak.iter().enumerate() {
                if !w.tier && neighbor(m, q, here.0, &weak, idx) {
                    add(
                        Pick::new(w.a, w.b, T, 2, 0., "Neighboring English spellings"),
                        &mut offers,
                        &mut votes,
                    )
                }
            }
        }
        for row in rows {
            fallback(m, q, r, h, row, &mut offers)
        }
        let mut selected = Vec::new();
        let mut occupied = vec![false; t.len()];
        for mut p in offers {
            let Some(prob) = policy(m, p, q) else {
                continue;
            };
            let (a, b) = (p.a, p.b);
            if p.base != 4 && p.l == E && p.bridge.is_none() {
                let k = &m.physical(&t[a..b], E);
                let n = b - a;
                if auto && b == caret && b == t.len() && n >= 2 {
                    let suffix = &k[n - 2..];
                    if letters(suffix)
                        && m.english(suffix) > 0.
                        && m.th.has(&k[..n - 2])
                        && !m.th.has(k)
                        && m.th.pre(suffix)
                        && !q.retained[b - 2]
                    {
                        continue;
                    }
                }
                let mut i = a;
                while i > 0
                    && i + 18 > a
                    && t[i - 1] < 128
                    && (t[i - 1] as u8).is_ascii_alphabetic()
                {
                    i -= 1
                }
                if a - i >= 3
                    && k.as_bytes()[0].is_ascii_alphabetic()
                    && n < 3
                    && !m.th.has(k)
                    && m.english(&string(&t[i..a + 1])) >= 3.
                    && m.english(&string(&t[i..a])) < 1.
                {
                    continue;
                }
                if i == a && k.as_bytes()[0].is_ascii_lowercase() && !m.th.has(k) {
                    if n > 4 && m.th.w(&k[1..4]) >= 7. && !m.th.pre(&k[..3]) && !m.th.has(&k[..2]) {
                        continue;
                    }
                    if !m.th.pre(k)
                        && !m.th.has(part(k, 0, 2))
                        && m.th.w(part(k, 1, 4)) >= 6.
                        && breaker::split(&m.spelling(k))[0].1 == 1
                    {
                        continue;
                    }
                }
            }
            p.conf = prob;
            selected.push(p);
            occupied[a..b].fill(true)
        }
        let mut committed = q.strong.to_vec();
        let mut certainty = vec![0.; t.len()];
        for p in strong {
            let (a, b) = (p.a, p.b);
            if occupied[a..b].iter().filter(|&&x| !x).count() < 7
                && !p.code
                && !q.strong[a..b].contains(&true)
            {
                continue;
            }
            if auto && b < caret && !ws(t[b]) && b + 3 > caret {
                continue;
            }
            committed[a..b].fill(true);
            certainty[a..b].fill(f32v(sigmoid(p.strength / 5.)));
            if p.code && p.l == T {
                let before = m.physical(&t[a.saturating_sub(12)..a], T);
                let typed = |i: usize, j: usize| {
                    at(q.physical, i) == T && (!q.given || q.layouts[i..j].iter().all(|&x| x == T))
                };
                if let Some(cap) = re!(r"(?:^| )([a-zA-Z]{2,9}) $").captures(&before) {
                    let left = &cap[1];
                    let i = a - left.len() - 1;
                    if typed(i, a - 1) && m.english(left) >= 6. && m.delta(left, true) < 0. {
                        committed[i..a - 1].fill(true)
                    }
                }
                let after = m.physical(&t[b..t.len().min(b + 16)], T);
                if let Some(cap) =
                    re!(r"(?i-u)^ ([=]|&&|[|][|]) (?:[a-z][\w.]*|$)").captures(&after)
                {
                    if at(q.physical, b + 1) == T {
                        let n = cap[1].len();
                        committed[b + 1..b + 1 + n].fill(true);
                        let rhs = after[n + 2..].split(' ').next().unwrap();
                        let i = b + n + 2;
                        if expr(rhs) && typed(i, i + rhs.len()) {
                            committed[i..i + rhs.len()].fill(true)
                        }
                    }
                }
            }
        }
        let mut i = here.0;
        while i < here.1 {
            if !committed[i] || occupied[i] || q.physical[i] == 0 {
                i += 1;
                continue;
            }
            let a = i;
            let l = q.physical[a];
            i += 1;
            while i < here.1 && committed[i] && !occupied[i] && q.physical[i] == l {
                i += 1
            }
            if h.allowed(r, a, i) {
                let mut p = Pick::new(a, i, l, 5, 0., PHRASE);
                p.conf = if certainty[a] == 0. {
                    0.995
                } else {
                    certainty[a]
                };
                selected.push(p)
            }
        }
        (windows, selected)
    }
}

fn neighbor(m: &Model, q: Query, begin: usize, words: &[Word], i: usize) -> bool {
    let c = &words[i];
    let letter = c.k.len() == 1;
    if letter && (!c.closed || !test!(&c.k, r"^[AIai]$")) {
        return false;
    }
    let (mut left, mut right, mut frequent, mut short, mut unclear, mut singles) =
        (0, 0, 0, 0, 0, 0);
    let mut nearby = Vec::new();
    for d in [-1isize, 1] {
        for hop in 1..=4 {
            let j = i.wrapping_add_signed(d * hop);
            let Some(a) = words.get(j) else { break };
            let b = &words[j.wrapping_add_signed(-d)];
            let gap = a.b.min(b.b);
            if a.a.max(b.a) != gap + 1
                || q.t[gap] != 32
                || q.mask[gap]
                || q.given && q.layouts[gap] != T
            {
                break;
            }
            let e = &a.k;
            if e.len() == 1 && a.b == q.t.len() {
                break;
            }
            nearby.push(j);
            if a.tier || e.len() >= 2 && m.english(e) >= 10. && !m.th.has(e) && !m.th.pre(e) {
                if d > 0 {
                    right += 1
                } else {
                    left += 1
                }
            }
            if m.english(e) >= 9. {
                frequent += 1;
                if e.len() == 1 {
                    singles += 1
                } else if e.len() <= 3 {
                    short += 1
                }
                if e.len() >= 2 && !m.th.has(e) {
                    unclear += 1
                }
            }
        }
    }
    let related = nearby.iter().any(|&j| {
        let a = &words[j];
        if a.b + 1 != c.a && a.a != c.b + 1 {
            return false;
        }
        let e = &a.k;
        let pair = if a.a < c.a {
            format!("{} {}", e, c.k)
        } else {
            format!("{} {}", c.k, e)
        };
        let n = count(&m.tables.pairs, &pair.to_ascii_lowercase());
        if n == 0. || !a.tier && !a.closed && m.th.pre(e) && e.len() >= 3 && m.english(e) < 11. {
            return false;
        }
        if m.th.w(&c.k) >= 12. || m.th.w(e) >= 12. {
            return false;
        }
        if letter || e.len() == 1 {
            return n >= 350. && (c.a == begin || a.a == begin && e.len() == 1);
        }
        n >= 350. && (m.delta(&c.k, true) <= -2.5 || m.delta(e, true) <= -7.)
            || n >= 70. && m.th.w(&c.k) < 10. && m.th.w(e) < 4. && m.delta(&c.k, true) <= -3.5
    });
    if letter {
        let Some(w) = words.get(i + 1) else {
            return false;
        };
        if w.a != c.b + 1 || !nearby.contains(&(i + 1)) {
            return false;
        }
        if left == 0
            && c.a > begin
            && (!c.k.eq_ignore_ascii_case("i")
                || !test!(
                    &w.k,
                    r"(?i-u)^(?:am|was|were|can|could|will|would|have|had|do|did|might|shall|should)$"
                ))
        {
            return false;
        }
        right > 0
            || related
            || frequent >= 2 && (!q.auto || left > 0 || unclear > 0)
            || m.english(&w.k) >= 9. && !m.th.pre(&w.k) && !m.th.has(&w.k)
    } else {
        let disputed = m.th.w(&c.k) >= 4.;
        let seq = left >= 2
            && nearby
                .iter()
                .any(|&j| words[j].tier && words[j].b + 1 == c.a)
            && m.english(&c.k) >= 13.
            && m.delta(&c.k, true) < -2.;
        let phrase = frequent >= 2
            && m.english(&c.k) >= 9.
            && (unclear > 0 || !disputed)
            && (short >= 2 || singles > 0 || left > 0 && right > 0);
        if !c.closed && m.th.pre(&c.k) && !seq && !related && (q.auto || !phrase) {
            return false;
        }
        if disputed && !seq && !related && (!phrase || q.auto) {
            return false;
        }
        let leading =
            i > 0 && nearby.contains(&(i - 1)) && !words[i - 1].tier && words[i - 1].k.len() == 1;
        if left == 0
            && right == 0
            && !phrase
            && !related
            && !(leading && !disputed && !m.th.pre(&c.k))
        {
            return false;
        }
        !(q.auto && left == 0 && right == 0 && !leading && unclear == 0 && !related)
    }
}
fn fallback(m: &Model, q: Query, r: &Request, h: &Memory, row: Row, offers: &mut Vec<Pick>) {
    let Row {
        a,
        b,
        left,
        right,
        l,
        ref k,
        closed,
    } = row;
    let en = l == T;
    let n = b - a;
    let mixed = a > left || b < right;
    let raw = &q.t[a..b];
    if en {
        if test!(k, r"^[$(]?[+-]?[0-9][.,:/0-9-]*[%)]?[.,;]?$") && q.retained[a..b].contains(&true)
        {
            offers.retain(|p| !(a <= p.a && p.b <= b));
            offers.push(Pick::new(a, b, l, 3, 0., "Continue the highlighted amount"))
        }
        let mut alternative = |x: usize, y: usize, unit: &'static str| {
            if !h.allowed(r, x, y) || offers.iter().any(|p| p.a == x && p.b == y) {
                return;
            }
            if unit == "mark" && (!q.own || &k[x - a..y - a] != "#")
                || unit == "number" && y - x < 2
            {
                return;
            }
            let mut p = Pick::new(x, y, l, 0, 0., "Layout of a number or sign");
            p.unit = unit;
            offers.push(p)
        };
        if let Some(trail) = re!(r"(?:[!?]+|[:#]|[0-9]+(?:[.:,][0-9]+)*%?)$").find(k) {
            let i = trail.start();
            if i > 0 && !m.th.has(k) && !m.th.has(&k[i - 1..]) {
                alternative(
                    a + i,
                    b,
                    if num(trail.as_str()) {
                        "number"
                    } else {
                        "mark"
                    },
                )
            }
        }
        if k.starts_with('#') && n > 1 {
            alternative(a, a + 1, "mark")
        }
        if k.ends_with('!') && !m.th.has(k) {
            alternative(a + k.trim_end_matches('!').len(), b, "mark")
        }
    }
    let existing = offers.iter().position(|p| p.a == a && p.b == b);
    if !en
        && q.t[..a]
            .iter()
            .rev()
            .find(|&&x| !ws(x))
            .is_some_and(|x| (48..=57).contains(x))
    {
        let form = k.trim_end_matches(['X', '.', ',', ':', ';', 'q', '!']);
        let support = count(&m.tables.after, form);
        if support >= 5.
            && m.th.w(form) >= 6.
            && m.delta(form, true) > 3.
            && existing.is_none_or(|i| k != form && offers[i].base != 4)
        {
            put(
                offers,
                Pick::new(a, b, l, 1, 10. + support, "Unit following a quantity"),
            );
            return;
        }
    }
    let bridge = if mixed && n <= 16 && !r.pasted(left, right) {
        bridge(m, q, left, right, a - left, b - left, l)
    } else {
        None
    };
    if let Some(i) = existing {
        offers[i].bridge = bridge;
        return;
    }
    let native = m.fit(k, l);
    let word = m.fit(k, other(l));
    let digit = num(k);
    if let Some(x) = bridge {
        if !closed && n == 1 && x.rival >= x.freq && x.after == 0 {
            return;
        }
        if (x.before == 0 || x.after == 0)
            && (n == 1 && test!(&string(raw), r"^[=+*#_\[\]/\\]$")
                || x.whole && x.rival >= x.freq && native >= 0.)
        {
            return;
        }
    } else {
        if n == 1 || en && digit && (test!(k, r"^5{2,}$") || k == "2" && !q.own) {
            return;
        }
        if (code(k) || test!(k, r"[<>@\[\]/\\#=]")) && !(en && digit) {
            return;
        }
        if q.switched
            && b == q.caret
            && !digit
            && (!letters(k) || native >= 0. && native - word > -4. || word < 0.)
        {
            return;
        }
        if !en && !q.switched && !closed && !mixed && n <= 3 && letters(k) {
            return;
        }
        if en && n <= 3 && (native >= 4. || m.th.p(k) >= 6.) && !digit {
            return;
        }
        if en && raw.iter().copied().any(th) && !digit && !test!(k, r"^[a-zA-Z]+[?!.,]?$") {
            return;
        }
        let strength = (if en { -1. } else { 1. }) * m.delta(k, closed)
            + 0.6 * (word.max(0.) - native.max(0.));
        if word < 0.
            && !(en && digit)
            && !(n >= 3 && strength > 3.)
            && !(q.switched && b == q.caret && n >= 2 && strength > 0.)
        {
            return;
        }
        if native >= word && strength <= 0. && !digit {
            return;
        }
        if !en && (m.standard(&clean(k).to_ascii_lowercase()) || digit) {
            return;
        }
    }
    let mut p = Pick::new(
        a,
        b,
        l,
        0,
        0.,
        if bridge.is_some() {
            "Word spans a layout change"
        } else {
            "Spelling in context"
        },
    );
    p.bridge = bridge;
    if en && digit {
        p.unit = "number"
    }
    offers.push(p)
}
