use super::*;
pub struct Input<'a> {
    pub k: &'a str,
    pub l: u8,
    pub held: &'a [bool],
    pub closed: bool,
    pub manual: bool,
    pub auto: bool,
    pub own: bool,
    pub space: bool,
    pub amount: f64,
}
impl Input<'_> {
    pub fn decode(&self, m: &Model, paths: &mut Paths) -> Vec<Pick> {
        let mut fit = None;
        let out = self.propose(m, paths, &mut fit);
        self.reconcile(m, out, fit.as_deref())
    }
    fn number(&self, k: &str, closed: bool, context: f64, whole: bool) -> bool {
        if !closed || k.len() != 1 || k == "2" {
            return false;
        }
        if k == "3" {
            return context >= 3. || self.own && context >= 2.;
        }
        whole && (context >= 4. || self.own && k == "1")
    }
    fn propose(&self, m: &Model, paths: &mut Paths, fit: &mut Option<Arc<Fit>>) -> Vec<Pick> {
        let Self {
            k,
            l,
            held,
            closed,
            manual,
            auto,
            own,
            amount,
            ..
        } = *self;
        let n = k.len();
        let c = k.as_bytes();
        let latin = l == E;
        let sign = if latin { 1. } else { -1. };
        let mut out = Vec::new();
        let add = |out: &mut Vec<Pick>, a, b, x: f64, r| {
            if b > a {
                out.push(Pick::new(a, b, l, 1, 9f64.max(x), r))
            }
        };
        let lower = k.to_ascii_lowercase();
        let en = m.english(k);
        let th = m.th.w(k);
        let active = held.contains(&true);
        if latin
            && !active
            && (code(k)
                || m.standard(&clean(k).to_ascii_lowercase())
                || test!(k, r"^[-.][a-zA-Z]+$") && th < 7.
                || num(k)
                || en >= 0. && roman(k)
                || !closed && m.en.pre(&lower))
        {
            return out;
        }
        if !latin && (num(k) || own && test!(k, r"^[0-9]{2,}[.]$")) {
            let margin = -m.delta(k, true);
            if own
                && test!(k, r"^[0-9]{4,}(?:[.:,][0-9]+)?$")
                && test!(k, r"[123]")
                && !test!(k, r"^2+$")
                && !m.th.has(k)
                && !m.th.pre(k)
                && margin > 8.
            {
                add(&mut out, 0, n, 12., "Number after a layout change");
                return out;
            }
            if self.number(k, closed, amount, true) {
                add(&mut out, 0, n, margin + amount, "Arabic number in context")
            }
            return out;
        }
        if n < 2 {
            return out;
        }
        if latin
            && th >= 14.
            && en < 0.
            && n == 3
            && !m.en.pre(&lower)
            && !num(k)
            && m.delta(k, true) > 8.
        {
            add(&mut out, 0, n, 13., "Frequent Thai spelling");
            return out;
        }
        if !latin
            && n == 3
            && !manual
            && en < 10.
            && test!(&string(&m.spelling(k)), r"^[เแโใไ][ก-ฮ][ก-ฮ]$")
        {
            return out;
        }
        if !latin && !active && (th >= 4. || !closed && m.th.pre(k)) {
            return out;
        }
        if !latin && !closed && n == 3 && !m.en.has(k) && m.th.p(&k[..2]) >= 6. {
            return out;
        }
        if latin && n < 4 && letters(k) && (!closed && !manual || en >= 0. || th < 11.) {
            return out;
        }
        if !latin && !test!(k, r"[a-zA-Z]{3,}|[0-9]{2,}") && n >= 3 && !active {
            return out;
        }
        let f = paths.get(m, k, closed);
        let odds = &f.odds;
        let path = &f.path;
        if latin
            && !active
            && n >= 5
            && letters(k)
            && !m.strong(k, false)
            && !path
                .iter()
                .any(|p| p.en && p.b - p.a >= 4 && m.english(&k[p.a..p.b]) >= 3.)
        {
            return out;
        }
        let spelling = m.spelling(k);
        let full = if latin {
            breaker::split(&spelling)
        } else {
            vec![]
        };
        let freq = |s: &str| m.th.w(s).max(0.);
        for (z, &Run { a, b, en: eng }) in path.iter().enumerate() {
            if eng == latin {
                continue;
            }
            let key = &k[a..b];
            let len = b - a;
            let isolated = a == 0 && b == n;
            let terminal = closed || b < n;
            let low = odds[a..b].iter().map(|x| x * sign).fold(99., f64::min);
            let mean = avg(&odds[a..b]) * sign;
            if !latin && num(key) {
                let lift = digit_lift(m, &k[..a], &k[b..]) + amount;
                if b < n && (b + 2 > n || m.th.p(&k[b - 1..b + 1]) >= 5.) {
                    continue;
                }
                if b < n
                    && len >= 3
                    && (m.th.w(&k[b - 2..b + 1]) >= 5. || m.th.w(&k[b - 1..b + 1]) >= 7.)
                {
                    continue;
                }
                if a > 0
                    && !closed
                    && test!(&k[..a], r"[a-zA-Z]{2,}$")
                    && m.th.w(&k[..a]) < 4.
                    && len < 4
                {
                    continue;
                }
                if a > 0 && b".:%+-".contains(&c[a - 1]) || b < n && b".:%+-".contains(&c[b]) {
                    continue;
                }
                if own && b == n && a >= 4 && test!(key, r"^(?:5{2,}|[123][0-9]{2,})$") && low > 5.
                    || self.number(key, terminal, lift, false)
                {
                    add(&mut out, a, b, low + lift, "Number between Thai words")
                }
                continue;
            }
            if len < 2 {
                continue;
            }
            let mut threshold = if auto { 10. } else { 9. };
            if terminal {
                threshold -= 2.
            }
            if manual {
                threshold -= 2.
            }
            if !latin {
                let v = m.english(key);
                if !test!(key, r"^[A-Za-z][A-Za-z'.,!?:()-]*$")
                    || m.th.w(key) >= 4.
                    || !terminal && m.th.pre(key)
                {
                    continue;
                }
                if len == 2 && (!terminal || v < 9. || auto && m.th.p(key) >= 3.) {
                    continue;
                }
                if v < 0. && !m.en.pre(&key.to_ascii_lowercase()) && (len < 6 || !isolated) {
                    continue;
                }
                if !isolated
                    && (len < 4
                        || v < 2.
                        || mean < 7.
                        || !m.strong(&k[..a], false)
                        || !m.strong(&k[b..], false))
                {
                    continue;
                }
                if !isolated && low >= 0.8 && mean > 9. {
                    threshold = 0.8
                }
                if isolated && v >= 6. && len >= 4 && (terminal || mean > 9.) {
                    threshold -= 2.
                }
                if !terminal && v < 1. && (!m.en.pre(&key.to_ascii_lowercase()) || len < 5) {
                    continue;
                }
                if !terminal && test!(key, r"[.,!?]$") {
                    continue;
                }
                let rival = m.th.w(&key[..2]) >= 6. || m.th.p(key) >= 3.;
                if !terminal
                    && len <= 4
                    && v < (if rival {
                        9.
                    } else if held[a] {
                        0.
                    } else {
                        8.
                    })
                {
                    continue;
                }
                if len == 3
                    && !terminal
                    && (v < 10. || low < 10. || rival && m.delta(key, false) > -8.)
                {
                    continue;
                }
                if !isolated && letters(k) && en >= 0. {
                    continue;
                }
                if isolated && en >= 7. && mean > 10. && len >= 4 && low >= 5. {
                    threshold = 5.
                }
                if isolated && len >= 4 && v >= 6. && mean > 9. && low > 5. {
                    threshold = 5.
                }
                if held[a] && held[b - 1] {
                    threshold = 2.
                }
                if v >= 2. && mean >= 8. && (isolated || b == n && a >= 3) && len >= 5 {
                    threshold = 1.
                }
                if low >= threshold || low >= threshold - 3. && mean >= threshold + 4. {
                    add(&mut out, a, b, low, "English key sequence")
                }
                continue;
            }
            if num(key)
                || test!(key, r"[!#@%&<>~]")
                || test!(key, r"[:=]$") && freq(key) < 5.
                || m.standard(&clean(key).to_ascii_lowercase())
                || initial(key)
            {
                continue;
            }
            if !isolated {
                if [path.get(z.wrapping_sub(1)), path.get(z + 1)]
                    .into_iter()
                    .flatten()
                    .any(|p| {
                        let w = &k[p.a..p.b];
                        if num(w) {
                            return w.len() < 2 && (w == "2" || test!(w, r"[4567890]"));
                        }
                        if m.english(w) >= 3. && w.len() >= 4 {
                            return false;
                        }
                        !test!(w, r"^[#!@%*<>:]+$")
                    })
                {
                    continue;
                }
                if len < 3
                    || mean < (if freq(key) >= 10. { 5. } else { 9. })
                    || !m.strong(key, false)
                    || low < 4.
                {
                    continue;
                }
            }
            if letters(key)
                && (m.english(key) >= 0.
                    || !terminal && m.en.pre(&key.to_ascii_lowercase())
                    || len < 4 && !terminal && isolated
                    || len <= 5 && freq(key) < 10. && (isolated || !m.strong(key, false)))
            {
                continue;
            }
            if len == 2 && (!terminal || freq(key) < 12.) {
                continue;
            }
            if !isolated && freq(key) >= 10. && low > 5. {
                threshold = 5.
            }
            if len >= 4 && m.strong(key, false) {
                threshold -= 5.
            }
            if terminal && len >= 4 && low >= 5. && mean >= 10. && !test!(key, r"[123]") {
                threshold -= 2.
            }
            if mean < 5f64.max(threshold - 2.) {
                continue;
            }
            let pieces = if isolated {
                Vec::new()
            } else {
                breaker::split(&spelling[a..b])
            };
            let mut start = None;
            let mut last = 0;
            let mut score = 99f64;
            for &(u, v) in if isolated { &full } else { &pieces } {
                let (i, j) = (a + u, a + v);
                let word = &k[i..j];
                let val = freq(word);
                let minimum = min(&odds[i..j]);
                let required = if held[j - 1] {
                    0.
                } else {
                    threshold - if val >= 9. { 2. } else { 0. } - if mean >= 13. { 2. } else { 0. }
                };
                let near = !terminal && j == n;
                let prev = j >= 2 && held[j - 2];
                if near
                    && c[j - 1].is_ascii_alphanumeric()
                    && !held[j - 1]
                    && prev
                    && freq(&k[i..j - 1]) >= 5.
                    && val < 5.
                    || !held[j - 1]
                        && near
                        && i > a
                        && c[i].is_ascii_alphanumeric()
                        && (j - i == 1
                            || m.en.p(&word.to_ascii_lowercase()) >= 7. && val < 9.
                            || num(word))
                    || near
                        && prev
                        && c[j - 1].is_ascii_alphabetic()
                        && val == 0.
                        && !b"qMZX".contains(&c[j - 1])
                        && odds[j - 1] < 9.
                    || minimum < required
                    || j - i == 1 && !held[i] && near && c[i].is_ascii_alphanumeric()
                    || num(word) && val == 0.
                    || near && letters(word) && m.en.p(&word.to_ascii_lowercase()) >= 6. && val < 7.
                {
                    if let Some(x) = start.take() {
                        if last >= x + 2 {
                            add(&mut out, x, last, score, "Thai words in context")
                        }
                    }
                    score = 99.;
                    continue;
                }
                start.get_or_insert(i);
                last = j;
                score = score.min(minimum)
            }
            if let Some(x) = start {
                if last >= x + 2 {
                    add(&mut out, x, last, score, "Thai words in context")
                }
            }
        }
        if latin && !out.is_empty() {
            if out.iter().any(|p| {
                p.a > 0
                    && !full.iter().any(|x| x.0 == p.a)
                    && odds[p.a - 1] < 0.
                    && odds[p.a - 1] > -6.
                    || p.b < n
                        && !full.iter().any(|x| x.0 == p.b)
                        && odds[p.b] < 0.
                        && odds[p.b] > -6.
            }) {
                out.clear()
            }
            if auto && out.first().is_some_and(|p| p.a > 0) && !path[0].en {
                return vec![];
            }
        }
        if auto
            && out.last().is_some_and(|p| p.b < n)
            && !closed
            && !path.last().is_some_and(|p| p.en && num(&k[p.a..]))
        {
            return vec![];
        }
        *fit = Some(f);
        out
    }
    fn reconcile(&self, m: &Model, out: Vec<Pick>, fit: Option<&Fit>) -> Vec<Pick> {
        let Self {
            k,
            l,
            held,
            closed,
            auto,
            space,
            ..
        } = *self;
        if out.is_empty() && !held.contains(&true) {
            return out;
        }
        let n = k.len();
        let c = k.as_bytes();
        let mut active = vec![false; n];
        let mut locked = vec![false; n];
        let lower = k.to_ascii_lowercase();
        for p in &out {
            active[p.a..p.b].fill(true)
        }
        for j in 0..n {
            if held[j] && fit.is_none_or(|f| f.odds[j] * if l == E { 1. } else { -1. } > -8.) {
                active[j] = true
            }
        }
        let pieces = |active: &[bool]| {
            let mut spans = vec![];
            let mut i = 0;
            while i < n {
                if !active[i] {
                    i += 1;
                    continue;
                }
                let a = i;
                while i < n && active[i] {
                    i += 1
                }
                let s = out.iter().find(|s| s.a <= a && s.b >= i);
                spans.push(Pick::new(
                    a,
                    i,
                    l,
                    1,
                    s.map_or(9., |p| p.score),
                    s.map_or("Continuing an earlier word", |p| p.reason),
                ))
            }
            spans
        };
        if l == T {
            if !auto && held[0] && c[0].is_ascii_alphabetic() {
                let p = held.iter().take_while(|&&x| x).count();
                let rest = &k[p..];
                let word = m.english(k) >= 0. || m.en.pre(&lower);
                let punct = test!(rest, r#"^[.,!?:;'"-]+$"#);
                let slip = test!(k, r#"^[a-zA-Z0-9.,'?!;:"-]+$"#) && m.delta(k, false) < -7.;
                let conflict =
                    test!(&k[p - 1..], r"[a-z][A-Z]") || rest.len() >= 2 && m.th.w(rest) >= 5.;
                if p >= 2 && !rest.is_empty() {
                    if word && !conflict
                        || punct && (closed || !m.th.pre(rest) || test!(rest, r#"[!?'":;]"#))
                        || slip
                            && !conflict
                            && (closed
                                || rest.len() >= 2
                                    && fit.is_some_and(|f| f.odds[p..].iter().all(|&x| x < 0.)))
                    {
                        active.fill(true)
                    } else if !closed && !word && rest.len() <= 3 {
                        active[p..].fill(false)
                    }
                    if rest.len() == 1
                        && !closed
                        && letters(rest)
                        && m.english(k) < 1.
                        && m.english(&k[..p]) >= 1.
                    {
                        active[p] = false
                    }
                    if (closed || test!(k, r"[;!:?.,]$"))
                        && (m.delta(k, false) < -8. || punct)
                        && !test!(&k[p - 1..], r"^[a-z][A-Z]")
                        && rest.len() <= 3
                        && !m.th.has(rest)
                        && test!(k, r#"^[A-Za-z0-9!,.?:;'"-]+$"#)
                    {
                        active.fill(true)
                    }
                }
            }
            if let Some(f) = fit {
                if held[0]
                    && test!(k, r"^[a-zA-Z][a-zA-Z0-9';:!?,.-]+$")
                    && (closed || test!(k, r"[.,;:!?]$"))
                    && f.odds.iter().all(|&x| x < 1.)
                    && m.delta(k, false) < -6.
                {
                    active.fill(true)
                }
                for p in &f.path {
                    if !p.en && p.b - p.a >= 3 && f.odds[p.a] > 2. {
                        active[p.a..p.b].fill(false)
                    }
                }
            }
            if !auto && !closed && n >= 5 && c[n - 1].is_ascii_alphabetic() {
                let mut a = n - 1;
                while a > 0 && active[a - 1] && !held[a - 1] {
                    a -= 1
                }
                if a >= 3
                    && m.en.has(&lower[..a])
                    && !m.en.has(&lower)
                    && m.th.p(&k[a..]) >= 6.
                    && !m.en.pre(&lower)
                {
                    active[a..].fill(false)
                }
            }
            if !closed && held[0] && c[0].is_ascii_uppercase() {
                for p in (3.max(n.saturating_sub(4))..n).rev() {
                    if held[p] || !held[p - 1] || m.english(&k[..p]) < 2. {
                        continue;
                    }
                    if m.th.p(&k[p..]) >= 5. && !m.en.pre(&lower) && m.english(k) < 2. {
                        active[p..].fill(false)
                    }
                }
            }
            if !auto && !closed && test!(k, r"^[A-Z][a-z]") {
                for i in 3..n {
                    if !active[i - 1] || held[i] || !letters(&k[i..]) || m.english(&k[..i]) < 3. {
                        continue;
                    }
                    if m.th.w(&k[i..]) >= 9. && m.th.p(&k[i..]) >= 9. && m.en.w(&lower) < 7. {
                        active[i..].fill(false)
                    }
                }
            }
            if !auto && !closed && held.contains(&true) {
                if test!(k, r"[.,:']$")
                    && !held[n - 1]
                    && (!space || k.ends_with(':') || k.ends_with(',') && m.th.pre(suffix(k, 1)))
                    && (n >= 5 || k.ends_with(','))
                {
                    active[n - 1] = false
                }
                if let Some(x) = re!(r"[,:]?[0-9]+$").find(k) {
                    let i = x.start();
                    if i >= 3 && !held[i] && c[i - 1].is_ascii_alphabetic() {
                        active[i..].fill(false)
                    }
                }
                if c[0].is_ascii_uppercase()
                    && n >= 6
                    && !held[n - 1]
                    && !held[n - 2]
                    && m.english(k) < 3.
                    && !m.en.pre(&lower)
                {
                    for p in (3.max(n - 5)..=n - 2).rev() {
                        if held[p - 1] && !held[p] && m.th.pre(&k[p..]) && !m.en.pre(&k[..p + 1]) {
                            active[p..].fill(false)
                        }
                    }
                }
            }
            if !auto && !closed && held[0] && c[0].is_ascii_uppercase() && n >= 6 {
                for p in (4.max(n - 4)..n).rev() {
                    if !held[p - 1] || held[p] || !m.th.pre(&k[p..]) {
                        continue;
                    }
                    if m.en.has(&lower[..p])
                        && !m.en.pre(&lower)
                        && m.en.w(&lower) < 6.
                        && (m.th.p(&k[p..]) >= 7. || m.th.w(part(k, p, p + 2)) >= 5.)
                    {
                        active[p..].fill(false)
                    }
                }
            }
            return pieces(&active);
        }
        let Some(f) = fit else {
            if held[0] && test!(k, r"^[^\x60]+\x60$") && held[n - 2] {
                active[n - 1] = true
            }
            return pieces(&active);
        };
        let odds = &f.odds;
        for &Run { a, b, en } in &f.path {
            if !en {
                continue;
            }
            let w = &k[a..b];
            if w.len() >= 4 && letters(w) && m.english(w) >= 3. {
                active[a..b].fill(false)
            }
            if w.len() >= 3 && (m.english(w) >= 0. || m.delta(w, false) < -7.)
                || num(w) && w != "2"
                || test!(w, r"[#!@%&~]")
            {
                locked[a..b].fill(true)
            }
        }
        for i in 0..n {
            if b"!#@%&~".contains(&c[i]) || c[i] == b':' && i + 1 == n {
                locked[i] = true
            }
            if locked[i] && (!held[i] || odds[i] < -5.) {
                active[i] = false
            }
            if active[i] {
                locked[i] = false
            }
        }
        let t = m.spelling(k);
        if !held[0]
            && b"'=[".contains(&c[0])
            && !m.th.has(k)
            && !m.th.pre(k)
            && breaker::split(&t)[0].1 == 1
        {
            return vec![];
        }
        if !held[0] && n >= 3 && c[0].is_ascii_lowercase() {
            for p in 1..=2 {
                let prefix = &k[..p];
                let after = &k[p..];
                if m.th.w(after) >= 6.
                    && !(m.th.w(prefix) >= 5. && p > 1)
                    && m.th.w(k) < 3.
                    && !m.th.pre(k)
                    && prefix.bytes().all(|b| b.is_ascii_lowercase())
                    && !prefix.contains('q')
                    && (!m.th.pre(&k[..p + 1]) || !c[p].is_ascii_alphabetic())
                {
                    return vec![];
                }
            }
        }
        if !held[0] && c[0].is_ascii_alphabetic() && !m.th.has(k) && !m.th.pre(k) {
            let j = breaker::split(&t)[0].1;
            if j <= 2 && m.th.w(&k[..j]) < 4. && m.th.w(&k[j..]) >= 4. && letters(&k[..j]) {
                return vec![];
            }
        }
        for hit in re!(r"[A-Z]{2,}|[A-Z][a-z]{2,}|[0-9]+(?:[.,:][0-9]+)*").find_iter(k) {
            let (a, b, s) = (hit.start(), hit.end(), hit.as_str());
            let digit = c[a].is_ascii_digit();
            if !digit && s.len() > 2 && m.english(s) < 1. && !test!(s, r"^[A-Z]+$") {
                continue;
            }
            if digit && b - a >= 2 && test!(s, r"^5+$") && !held[a] {
                active[a..b].fill(false);
                locked[a..b].fill(true);
                continue;
            }
            if digit && b - a >= 2 && b < n && active[b] && b"04589".contains(&c[b - 1]) {
                for j in b + 1..=n.min(b + 10) {
                    if m.th.w(&k[b - 1..j]) >= 8. && m.th.w(&k[b..j]) < 6. && !digits(&k[b - 1..j])
                    {
                        locked[b - 1] = false;
                        active[b - 1] = true;
                        break;
                    }
                }
                if active[b - 1] {
                    continue;
                }
            }
            if digit && (b"67".contains(&c[a]) && a > 0 || m.th.p(k) >= 4. || m.th.w(k) >= 4.) {
                continue;
            }
            let through = (a.saturating_sub(10)..=a)
                .any(|x| (b..=n.min(b + 10)).any(|y| (x != a || y != b) && m.th.w(&k[x..y]) >= 5.));
            if through && !test!(s, r"[123]") {
                continue;
            }
            if digit && !through && !held[a] && s.len() == 1 && b"2459".contains(&c[a]) {
                if let Some((i, j)) = breaker::split(&t)
                    .into_iter()
                    .find(|&(i, j)| i <= a && j > a)
                {
                    if (j - i == 1 || i == a && m.th.w(&k[a..j]) < 3.)
                        && (b == n || a == 0 || odds[a] < 5. || m.th.w(part(k, b, b + 2)) >= 6.)
                    {
                        if auto && !closed {
                            return vec![];
                        }
                        active[a] = false;
                        locked[a] = true;
                        continue;
                    }
                }
            }
            if digit && !test!(s, r"[123]") && (s.len() <= 2 || odds[a] > 0.) {
                continue;
            }
            if !digit && (a == 0 || odds[a..b].iter().all(|&x| x > 13.)) {
                continue;
            }
            if (a == 0 || b == n || min(&odds[a..b]) < 5. || digit && s.len() > 1)
                && !held[a..b].contains(&true)
            {
                locked[a..b].fill(true);
                active[a..b].fill(false)
            }
        }
        let mut i = 0;
        while i < n {
            if locked[i] {
                i += 1;
                continue;
            }
            let a = i;
            while i < n && !locked[i] {
                i += 1
            }
            let b = i;
            if !active[a..b].contains(&true) {
                continue;
            }
            if active[a..b].contains(&false) {
                let terminal = closed || b < n;
                let coherent = odds[a..b].iter().sum::<f64>() > 6. * (b - a) as f64;
                let mut stop = b;
                if !terminal {
                    for j in a.max(b.saturating_sub(8))..b {
                        if j == a || !held[j - 1] || held[j] {
                            continue;
                        }
                        let tail = &k[j..b];
                        let head = &k[a.max(j.saturating_sub(8))..j];
                        let plausible = letters(tail)
                            && (tail.len() == 1
                                || m.en.pre(&tail.to_ascii_lowercase())
                                || m.english(tail) >= 0.);
                        let done = (2..=head.len()).any(|z| {
                            m.th.w(suffix(head, z)) >= 6.
                                && (m.th.w(&k[j - z..b]) >= 4. || m.th.p(&k[j - z..b]) >= 8.)
                        });
                        if (plausible || c[j].is_ascii_digit())
                            && !done
                            && !test!(tail, r"^[qMZX]$")
                            && !m.th.has(tail)
                        {
                            stop = j;
                            active[j..b].fill(false);
                            break;
                        }
                    }
                }
                if coherent {
                    for j in a..stop {
                        if odds[j] > 1.5 && !b"13".contains(&c[j])
                            || j > a && b"MZXq\"\x60".contains(&c[j]) && active[j - 1]
                            || odds[j] > -2. && (terminal || j + 1 < stop) && b"67".contains(&c[j])
                        {
                            active[j] = true
                        }
                    }
                }
                for (x, y) in breaker::split(&t[a..stop]) {
                    let (begin, end) = (a + x, a + y);
                    let area = &mut active[begin..end];
                    if !area.contains(&true) || !area.contains(&false) {
                        continue;
                    }
                    if (m.th.w(&k[begin..end]) >= 3. || coherent)
                        && min(&odds[begin..end]) > -3.
                        && !test!(&k[begin..end], r"[13]")
                    {
                        area.fill(true)
                    } else if !held[begin..end].contains(&true) {
                        area.fill(false)
                    }
                }
                for j in a + 1..b {
                    if active[j - 1] && b"MZXq\"\x60".contains(&c[j]) && (terminal || odds[j] > 0.)
                    {
                        active[j] = true
                    }
                }
            }
            if auto && active[a..b].contains(&true) && active[a..b].contains(&false) {
                active[a..b].fill(false)
            }
        }
        pieces(&active)
    }
}
