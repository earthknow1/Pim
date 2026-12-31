use super::*;
use std::cell::OnceCell;
#[derive(Clone, Copy)]
struct Link {
    a: usize,
    b: usize,
    f: f64,
    lex: f64,
}
#[derive(Clone, Copy)]
struct Island {
    a: usize,
    b: usize,
    left: bool,
    right: bool,
    score: f64,
}
struct Aligned {
    thai: Vec<u16>,
    fit: Arc<Fit>,
    th: Vec<f64>,
    en: Vec<f64>,
    tl: Vec<usize>,
    el: Vec<usize>,
    begin: Vec<f64>,
    end: Vec<f64>,
    links: Vec<Link>,
    islands: Vec<Island>,
    tf: f64,
    ef: f64,
    tp: f64,
    ep: f64,
    digit: bool,
    alpha: bool,
    delta: f64,
    slip: OnceLock<[f64; 2]>,
}
fn align(m: &Model, k: &str, closed: bool, paths: &mut Paths) -> Aligned {
    let n = k.len();
    let thai = m.spelling(k);
    let lower = k.to_ascii_lowercase();
    let mut d = Aligned {
        thai,
        fit: paths.get(m, k, closed),
        th: vec![0.; n],
        en: vec![0.; n],
        tl: vec![0; n],
        el: vec![0; n],
        begin: vec![0.; n + 1],
        end: vec![0.; n + 1],
        links: vec![],
        islands: vec![],
        tf: m.th.w(k),
        ef: m.english(k),
        tp: m.th.p(k),
        ep: m.en.p(&lower),
        digit: num(k),
        alpha: letters(k),
        delta: m.delta(k, closed),
        slip: OnceLock::new(),
    };
    for i in 0..n {
        if !valid(d.thai[i]) {
            continue;
        }
        let mut node = 1;
        for j in i + 1..=n.min(i + 16) {
            node = m.th.edge(node, k.as_bytes()[j - 1]);
            if node == 0 {
                break;
            }
            let f = m.th.freq(node);
            if f > 0. && j - i >= 2 {
                let v = 1. + 15f64.min(f) + 0.75 * (j - i) as f64;
                d.begin[i] = d.begin[i].max(v);
                d.end[j] = d.end[j].max(v);
                for x in i..j {
                    if v > d.th[x] {
                        d.th[x] = v;
                        d.tl[x] = j - i
                    }
                }
            }
        }
    }
    for i in 0..n {
        let mut node = 1;
        for j in i + 1..=n.min(i + 20) {
            let c = lower.as_bytes()[j - 1];
            if !c.is_ascii_alphabetic() {
                break;
            }
            node = m.en.edge(node, c);
            if node == 0 {
                break;
            }
            let f = m.en.freq(node);
            if f >= 0. && j - i >= 2 {
                let v = 1. + 15f64.min(f) + 0.9 * (j - i) as f64;
                for x in i..j {
                    if v > d.en[x] {
                        d.en[x] = f32v(v);
                        d.el[x] = j - i
                    }
                }
                d.links.push(Link {
                    a: i,
                    b: j,
                    f,
                    lex: v,
                })
            }
        }
    }
    if d.tf >= 3. || d.ef >= 0. && roman(k) || d.ep >= 0. {
        return d;
    }
    let mut candidates = vec![];
    let path = &d.fit.path;
    for &Link { a, b, f, lex } in &d.links {
        let len = b - a;
        if a == 0 && b == n
            || len < 3
            || a > 0 && d.end[a] == 0.
            || b < n && d.begin[b] == 0.
            || path
                .iter()
                .any(|p| p.en && p.a == a && p.b > b && m.english(&k[a..p.b]) >= 1.)
        {
            continue;
        }
        let raw = &k[a..b];
        let l = if a > 0 { d.end[a] } else { 9. };
        let r = if b < n { d.begin[b] } else { 9. };
        let left = a == 0 || m.strong(&k[..a], true);
        let right = b == n || m.strong(&k[b..], true);
        if !left && !right
            || !left
                && !path
                    .iter()
                    .any(|p| !p.en && p.b == a && p.b - p.a >= 3 && d.end[a] >= 8.)
            || !right
                && !path
                    .iter()
                    .any(|p| !p.en && p.a == b && p.b - p.a >= 3 && d.begin[b] >= 8.)
        {
            continue;
        }
        if !test!(raw, r"^[a-z]+$|^[A-Z][a-z]+$") || len < 5 && d.th[a] > lex + 4. && !left {
            continue;
        }
        if a > 0 && d.end[a + 1] >= d.begin[a] && d.end[a + 1] > l + 1. && f < 7. && len <= 3 {
            continue;
        }
        let diff = m.delta(raw, true);
        let bad = !valid(d.thai[a]) || test!(&string(&d.thai[a..b]), r"[เ-ไ][ะาำิ-ฺเ-ไ]|[ะาำิ-ฺ][าำิ-ฺ]");
        let score =
            (if left && right { 3. } else { 0. }) + 0.7 * f + 1.3 * len as f64 + 0.75 * (l + r)
                - 0.6 * diff
                + (if bad { 6. } else { 0. })
                - m.th.w(raw).max(0.);
        if score >= 16.
            && (f >= 2. || len >= 5)
            && (diff < -1. || len >= 4 && f >= 6.)
            && (a == 0 || left || d.fit.odds[a] < 0.)
            && (b == n || right || d.fit.odds[b - 1] < 0.)
        {
            candidates.push(Island {
                a,
                b,
                left,
                right,
                score,
            })
        }
    }
    candidates.sort_by(|x, y| y.score.total_cmp(&x.score));
    for w in candidates {
        if d.islands.iter().all(|p| w.b <= p.a || w.a >= p.b) {
            d.islands.push(w)
        }
    }
    d.islands.sort_by_key(|p| p.a);
    d
}
fn neighbors() -> &'static [Vec<u8>; 128] {
    static TABLE: OnceLock<[Vec<u8>; 128]> = OnceLock::new();
    TABLE.get_or_init(|| {
        let mut map = std::array::from_fn(|_| vec![]);
        for rows in [
            [
                "1234567890-=",
                "qwertyuiop[]\\",
                "asdfghjkl;'",
                "zxcvbnm,./",
            ],
            [
                "!@#$%^&*()_+",
                "QWERTYUIOP{}|",
                "ASDFGHJKL:\"",
                "ZXCVBNM<>?",
            ],
        ] {
            for (r, row) in rows.iter().enumerate() {
                for (i, c) in row.bytes().enumerate() {
                    for (dr, di) in [(0, -1), (0, 1), (-1, 0), (-1, 1), (1, -1), (1, 0)] {
                        if let Some(&x) = rows
                            .get(r.wrapping_add_signed(dr))
                            .and_then(|s| s.as_bytes().get(i.wrapping_add_signed(di)))
                        {
                            map[c as usize].push(x)
                        }
                    }
                }
            }
        }
        map
    })
}
fn slip_path(m: &Model, k: &str) -> [f64; 2] {
    let literal = m.th.score(k, true).max(m.en.score(k, true));
    let (mut th, mut en) = (f64::NEG_INFINITY, f64::NEG_INFINITY);
    let mut consider = |s: &str, rate: f64| {
        let t = m.th.w(s);
        let e = if roman(s) { m.english(s) } else { -1. };
        if t >= 0. {
            th = th.max(m.th.score(s, true) + 0.46 * t + rate.ln())
        }
        if e >= 0. {
            en = en.max(m.en.score(s, true) + 0.46 * e + rate.ln())
        }
    };
    let map = neighbors();
    let c = k.as_bytes();
    let mut s = String::with_capacity(k.len() + 1);
    for i in 0..=k.len() {
        let left = &k[..i];
        let right = &k[i..];
        for (key, v) in map.iter().enumerate() {
            if !v.is_empty() {
                s.clear();
                s.push_str(left);
                s.push(key as u8 as char);
                s.push_str(right);
                consider(&s, 0.008)
            }
        }
        if i == k.len() {
            break;
        }
        let tail = &right[1..];
        for &x in &map[c[i] as usize] {
            consider(
                &format!("{left}{}{tail}", x as char),
                0.0165 / map[x as usize].len() as f64,
            )
        }
        if i > 0 {
            let prev = c[i - 1];
            let near = &map[prev as usize];
            if c[i] == prev {
                consider(&format!("{left}{tail}"), 0.0034)
            } else {
                if near.contains(&c[i]) {
                    consider(&format!("{left}{tail}"), 0.0033 / near.len() as f64)
                }
                consider(
                    &format!("{}{}{}{tail}", &left[..i - 1], c[i] as char, prev as char),
                    0.00075,
                )
            }
        }
    }
    [
        (th - literal.max(en)).max(0.),
        (en - literal.max(th)).max(0.),
    ]
}
fn signal(m: &Model, d: &Aligned, q: Query, k: &str, start: usize, i: usize, nn: &[f64]) -> f64 {
    let pos = i + start;
    let sign = if q.layouts[pos] == E { 1. } else { -1. };
    let odds = &d.fit.odds;
    let n = k.len();
    let c = k.as_bytes()[i];
    let v = nn[pos];
    let local = sign * odds[i];
    let mix = 0.75 * v + 0.25 * local;
    let prev = pos.wrapping_sub(1);
    let pre = i.wrapping_sub(1);
    let features = feat![
        v,
        local,
        mix,
        sign,
        i == 0,
        i + 1 == n,
        n,
        i,
        n - i,
        start + n < q.t.len(),
        q.caret as isize - pos as isize,
        q.switched,
        q.caret == pos + 1,
        d.tf,
        d.ef,
        d.tp,
        d.ep,
        d.digit,
        d.alpha,
        d.delta * sign,
        d.delta * sign / n as f64,
        d.th[i],
        d.en[i],
        d.tl[i],
        d.el[i],
        d.begin[i],
        d.end[i + 1],
        d.end[i],
        d.begin[i + 1],
        !valid(d.thai[i]),
        mark(d.thai[i]),
        c.is_ascii_alphabetic(),
        c.is_ascii_uppercase(),
        c.is_ascii_digit(),
        b"123".contains(&c),
        c as i32 - 48,
        at(q.layouts, prev) == q.layouts[pos],
        at(q.layouts, pos + 1) == q.layouts[pos],
        at(q.t, prev) == 32,
        at(q.t, pos + 1) == 32,
        at(nn, prev),
        at(nn, pos + 1),
        at(nn, pos.wrapping_sub(2)),
        at(nn, pos + 2),
        sign * at(odds, pre),
        sign * at(odds, i + 1),
        at(&d.th, pre),
        at(&d.th, i + 1),
        at(&d.en, pre),
        at(&d.en, i + 1)
    ];
    f32v(0.6 * m.fusion.classify(&features) + 0.4 * mix)
}
#[derive(Default)]
pub struct Cache([HashMap<String, Arc<Aligned>>; 2]);
fn reading(s: &[f64]) -> (f64, f64, f64, bool) {
    let minimum = min(s);
    let mean = avg(s);
    let margin = 0.35 * minimum + 0.65 * mean;
    (minimum, mean, margin, minimum > 2. && margin > 4.65)
}
#[allow(clippy::too_many_arguments)]
pub fn resolve(
    m: &Model,
    q: Query,
    start: usize,
    end: usize,
    prior: Vec<Pick>,
    cache: &mut Cache,
    paths: &mut Paths,
    neural: impl FnOnce() -> Vec<f64>,
    scores: &OnceCell<Vec<f64>>,
) -> Vec<Pick> {
    let n = end - start;
    let closed = end < q.t.len() || q.switched && end == q.caret;
    let layouts = &q.layouts[start..end];
    let auto = q.auto;
    if layouts.contains(&b'?') || auto && end > q.caret || q.mask[start..end].contains(&true) {
        return prior;
    }
    let latin = !layouts.contains(&T);
    let thai = !layouts.contains(&E);
    let k = &q.keys(m, start, end);
    let c = k.as_bytes();
    if !c.iter().all(|x| (33..=126).contains(x)) {
        return prior;
    }
    if n == 1 && !matches!(q.t[start],0xe30..=0xe3a|0xe45|0xe47..=0xe4e)
        || prior.iter().any(|p| p.base == 4)
    {
        return prior;
    }
    let table = &mut cache.0[closed as usize];
    if !table.contains_key(k) {
        if table.len() >= 256 {
            table.clear()
        }
        table.insert(k.clone(), Arc::new(align(m, k, closed, paths)));
    }
    let d = &table[k];
    let odds = &d.fit.odds;
    let path = &d.fit.path;
    let mut old = vec![0; n];
    for p in &prior {
        old[p.a - start..p.b - start].fill(p.base.max(1))
    }
    let held: Vec<bool> = (start..end).map(|i| q.retained[i] || q.strong[i]).collect();
    let keep = held.contains(&true);
    if !auto && end + 16 < q.caret && (latin || thai) && !held.contains(&false) {
        return vec![Pick::resolved(
            start,
            end,
            layouts[0],
            0.997,
            "Retained complete word",
        )];
    }
    let nn = scores.get_or_init(neural);
    let score: Vec<_> = (0..n).map(|i| signal(m, d, q, k, start, i, nn)).collect();
    let across: Vec<_> = (0..n)
        .map(|i| if layouts[i] == E { score[i] } else { -score[i] })
        .collect();
    if thai && q.own {
        if let Some(p) = re!(r"[.!?,:;]{2,}$").find(k) {
            let i = p.start();
            if i > 0 && score[i - 1] < 0. && min(&score[i..]) > 2. {
                return vec![Pick::resolved(
                    start + i,
                    end,
                    T,
                    0.995,
                    "Punctuation after source switch",
                )];
            }
        }
    }
    let head = path[0];
    if thai
        && head.en
        && head.b < n
        && num(&k[..head.b])
        && d.begin[head.b] >= 6.
        && score[head.b] < 0.
        && reading(&score[..head.b]).3
    {
        return vec![Pick::resolved(
            start,
            start + head.b,
            T,
            0.995,
            "Amount before Thai word",
        )];
    }
    let choices = d
        .islands
        .iter()
        .filter(|p| {
            let (a, b) = (p.a, p.b);
            let len = b - a;
            let rest = format!("{}{}", &k[..a], &k[b..]);
            if (a > 0 && a < 3 || b < n && n - b < 3) && letters(&rest)
                || a == 0 && b < n && b".,:;!?".contains(&c[b]) && n - b <= 4
            {
                return false;
            }
            if rest.len() < 3
                || d.alpha && d.delta < 6.
                || c[a].is_ascii_uppercase() && len < 4
                || !valid(d.thai[0]) && a > 0
                || b < n && !valid(d.thai[b])
                || !(p.left && p.right || len >= 4)
            {
                return false;
            }
            let v = avg(&across[a..b]);
            if !layouts[a..b].contains(&T) {
                let supported = |i: usize, j: usize| {
                    i == j
                        || old[i..j].contains(&1)
                        || avg(&odds[i..j]) > (if a > 0 { 3.6 } else { 7. })
                        || avg(&across[i..j]) > (if a > 0 { 3.2 } else { 5. })
                };
                let uncertain = a > 0
                    && a <= 4
                    && test!(&k[..a], r"[a-zA-Z][0-9=\[\]][a-zA-Z]")
                    && min(&across[..a]) < 2.
                    && old[0] == 0;
                return !uncertain
                    && (v < 2. || v < 5. && p.left && p.right && len >= 4)
                    && supported(0, a)
                    && supported(b, n);
            }
            v < -5.2
                || q.own
                    && p.left
                    && p.right
                    && (len >= 4 && v < 1. || len >= 3 && v < -1.)
                    && path.iter().any(|x| x.en && x.a == a && x.b == b)
        })
        .collect::<Vec<_>>();
    let mut use_it = vec![false; n];
    let mut cert = vec![0.; n];
    let mut slip = 0.;
    let place = |use_it: &mut [bool], cert: &mut [f64], a: usize, b: usize, l: u8, prob: f64| {
        for i in a..b {
            use_it[i] = layouts[i] != l;
            cert[i] = f32v(prob)
        }
    };
    for i in 0..n {
        if old[i] > 0 || held[i] && (!thai || d.digit) {
            use_it[i] = true;
            cert[i] = f32v(0.99)
        }
    }
    let risk = |a: usize, b: usize, boost: f64| {
        (a..b)
            .filter(|&i| old[i] == 0)
            .map(|i| (-score[i] - boost).exp())
            .sum::<f64>()
    };
    let none = choices.is_empty();
    if let Some(last) = choices.last() {
        let mut cut = 0;
        for p in &choices {
            if p.left && (latin || !layouts[cut..p.a].contains(&E) || old[cut..p.a].contains(&1)) {
                place(&mut use_it, &mut cert, cut, p.a, T, 0.995)
            }
            place(&mut use_it, &mut cert, p.a, p.b, E, 0.995);
            cut = p.b
        }
        if last.right && (n - cut >= 3 || d.begin[cut] >= 12. && !letters(&k[cut..])) {
            place(&mut use_it, &mut cert, cut, n, T, 0.995)
        }
    } else if latin || thai {
        let (minimum, mean, margin, strong) = reading(&score);
        let (idiom, opposite) = if latin { (d.tf, d.ef) } else { (d.ef, d.tf) };
        let amount = thai && test!(k, r"^[(]?[0-9]+(?:[.,:][0-9]+)*[%)]?$");
        let whole = d.digit || d.tf >= 3. || d.ef >= 0. && roman(k) || path.len() == 1;
        let any = use_it.contains(&true);
        if closed
            && (4..=31).contains(&n)
            && margin > 0.
            && d.tf < 0.
            && d.ef < 0.
            && !d.digit
            && (auto || !test!(k, r"[.,:;!?]$"))
            && (if latin {
                d.ep < 0. && !code(k) && !c[0].is_ascii_uppercase()
            } else {
                d.tp < 0.
            })
            && (!strong || auto && risk(0, n, 0.) > 0.01)
        {
            slip = d.slip.get_or_init(|| slip_path(m, k))[thai as usize];
            if !auto && slip != 0. && risk(0, n, slip) > 0.01 {
                slip = 0.
            }
        }
        let evidence = closed && (strong || minimum + slip > 2. && margin + slip > 4.65);
        let extend = any
            && (minimum > 2.5 && mean > 5.
                || idiom >= 4. && idiom > opposite && minimum > -0.5
                || amount && minimum > 0.
                || closed && thai && d.ef >= 0. && mean > 3.);
        if evidence || whole && extend {
            place(
                &mut use_it,
                &mut cert,
                0,
                n,
                if latin { T } else { E },
                sigmoid((margin + slip).max(3.)),
            )
        }
        if !keep && !use_it.contains(&false) && margin < 0. {
            use_it.fill(false)
        }
        if thai
            && use_it.contains(&true)
            && use_it.contains(&false)
            && !d.digit
            && d.ef >= 2.
            && roman(k)
            && mean > 0.
        {
            use_it.fill(true)
        }
        if latin && use_it.contains(&true) && use_it.contains(&false) {
            for (a, b) in breaker::split(&d.thai) {
                let area = &mut use_it[a..b];
                if !area.contains(&true)
                    || !area.contains(&false)
                    || path.iter().any(|p| {
                        !p.en
                            && p.a > a
                            && p.a < b
                            && old[p.a] != 0
                            && score[p.a] > 3.
                            && d.begin[p.a] >= 6.
                    })
                {
                    continue;
                }
                let key = &k[a..b];
                let v = m.th.w(key);
                if v >= 4. && v > m.english(key) + 2. && min(&score[a..b]) > 1.5 {
                    area.fill(true)
                } else if !held[a..b].contains(&true) && !old[a..b].contains(&5) {
                    area.fill(false)
                }
            }
        }
    }
    if latin && use_it.contains(&true) && none {
        if b"[\"'".contains(&c[0]) && d.tf < 1. && d.begin[0] < 7. && d.begin[1] >= 6. {
            use_it[0] = false
        }
        if b"[\"'".contains(&c[0]) && k.ends_with(']') && !use_it[0] {
            use_it[n - 1] = false
        }
        if !closed && !prior.is_empty() && !keep && d.alpha && d.tf < 1. && min(&score) < 4. {
            use_it.fill(false)
        }
        if !closed
            && d.end[n] == 0.
            && !held[n - 1]
            && test!(k, r"[0-9:!#@A-Z]$")
            && !b"MXZ".contains(&c[n - 1])
            && d.end[n - 1] >= 5.
        {
            use_it[n - 1] = false
        }
        for digit in re!(r"[0-9]+(?:[.,:][0-9]+)*").find_iter(k) {
            let (a, b) = (digit.start(), digit.end());
            if a > 0
                && !held[a..b].contains(&true)
                && (d.end[a] >= 6. || !closed && b == n && d.end[b] == 0.)
                && (d.begin[b] >= 6. || !closed && b == n)
                && min(&score[a..b]) < (if b == n && d.end[b] == 0. { 7. } else { 3. })
                && !matches!(digit.as_str(), "6" | "7")
            {
                use_it[a..b].fill(false)
            }
        }
    }
    if latin && !closed && none && use_it.contains(&true) {
        for j in 2.max(n.saturating_sub(14))..n {
            if !use_it[j - 1] || held[j] || d.end[j] < 6. {
                continue;
            }
            let tail = &k[j..];
            if !(letters(tail) && m.en.pre(&tail.to_ascii_lowercase()) || digits(tail)) {
                continue;
            }
            let crossing = d.tl[j] > n - j && d.end[n] >= 6. && d.end[n] >= d.end[j] - 2.;
            if crossing
                || d.tf >= 4.
                || tail.len() > 1 && d.end[n] >= 10. && score[j] > 7. && m.english(tail) < 4.
                || d.end[n] >= 12.
                    && score[j] > 3.
                    && odds[j] > (if tail.len() > 1 { 7. } else { 10. })
            {
                continue;
            }
            if tail.len() == 1 && b"qMNXZ".contains(&c[j]) && score[j] > 2. {
                continue;
            }
            if score[j] < 9. || tail.len() == 1 && d.end[n] < 5. {
                use_it[j..].fill(false);
                break;
            }
        }
    }
    if thai && keep && !closed && none && use_it[n - 1] && !held[n - 1] {
        let mut p = n - 1;
        while p > 0 && use_it[p - 1] && !held[p - 1] {
            p -= 1
        }
        let prev = &k[..p];
        let tail = &k[p..];
        if (num(prev) && !digits(tail) || m.english(prev) >= 1. && d.ef < 1. && d.ep < 0.)
            && m.th.pre(tail)
        {
            use_it[p..].fill(false)
        }
    }
    if !closed
        && none
        && use_it.contains(&true)
        && use_it.contains(&false)
        && auto
        && !prior.iter().any(|p| p.base == 5)
    {
        if latin && prior.iter().any(|p| p.b == end) && !use_it[n - 1] {
            return vec![];
        }
        return prior;
    }
    if thai && keep && use_it[n - 1] && !held[n - 1] && !closed && n > 2 {
        let prefix = &k[..n - 1];
        if (num(prefix) || m.english(prefix) >= 2.)
            && b",:['".contains(&c[n - 1])
            && old[n - 1] == 0
            && score[n - 1] < 7.
        {
            use_it[n - 1] = false
        }
    }
    for &Run { a, b, en } in path {
        if en
            && a > 0
            && d.end[a] >= 7.
            && b - a >= 3
            && test!(&k[a..b], r"^[A-Z][a-z]+$")
            && !layouts[a..b].contains(&T)
            && across[b - 1] < -1.
        {
            use_it[a..b].fill(false)
        }
    }
    if !auto
        && latin
        && n >= 4
        && use_it[n - 1]
        && !held[n - 1]
        && !closed
        && c[n - 1].is_ascii_alphabetic()
        && d.end[n - 1] >= 9.
        && d.end[n] < 10f64.min(d.end[n - 1] - 2.)
        && !b"MNXZq".contains(&c[n - 1])
    {
        use_it[n - 1] = false
    }
    if none && !closed && !auto && latin && use_it.contains(&true) {
        for &Link { a, b, f, .. } in &d.links {
            if a >= 2
                && b - a >= 3
                && b + 4 >= n
                && d.end[a] >= 7.
                && !held[a]
                && held[a - 1]
                && f >= 3.
                && across[a] < 3.
                && m.delta(&k[a..b], true) < -3.
            {
                use_it[a..b].fill(false)
            }
        }
    }
    if !thai && !latin {
        let tail = layouts.iter().rposition(|&x| x == T).unwrap() + 1;
        if tail < n && letters(&k[tail..]) {
            let stop = if m.en.pre(&k[tail..].to_ascii_lowercase()) || m.english(&k[tail..]) >= 0. {
                Some(n)
            } else {
                d.links
                    .iter()
                    .rev()
                    .find(|p| p.a == tail && p.b - tail >= 4 && p.f >= 3.)
                    .map(|p| p.b)
            };
            if let Some(stop) = stop {
                if auto || !prior.iter().any(|p| p.bridge.is_some_and(|b| b.whole)) {
                    use_it[tail..stop].fill(false)
                }
            }
        }
    }
    if auto && closed {
        // Two languages in one finished word: change the stretch that the letters on both sides of
        // it disagree with, when nothing above has claimed it.
        let mut i = 0;
        while i < n {
            let l = layouts[i];
            let a = i;
            while i < n && !use_it[i] && !held[i] && layouts[i] == l && score[i] > 3. {
                i += 1
            }
            if a == i {
                i += 1;
                continue;
            }
            let whole = a == 0 && i == n;
            let lone = a > 0 && score[a - 1] >= 0. || i < n && score[i] >= 0.;
            let odds: f64 = score[a..i].iter().map(|s| (-s).exp()).sum();
            if i - a >= 2 && !whole && !lone && odds <= 0.01 {
                use_it[a..i].fill(true);
                cert[a..i].fill(f32v(0.99));
            }
        }
    }
    let mut out = vec![];
    let mut i = 0;
    while i < n {
        if !use_it[i] {
            i += 1;
            continue;
        }
        let a = i;
        let l = layouts[i];
        let mut conf = 1f64;
        while i < n && use_it[i] && layouts[i] == l {
            conf = conf.min(if cert[i] == 0. { 0.99 } else { cert[i] });
            i += 1
        }
        let boost = if a == 0 && i == n { slip } else { 0. };
        if auto && risk(a, i, boost) > 0.01 {
            continue;
        }
        out.push(Pick::resolved(
            start + a,
            start + i,
            l,
            conf,
            "Word evidence across keyboard layouts",
        ))
    }
    out
}
