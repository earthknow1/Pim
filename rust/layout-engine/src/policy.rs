use super::*;
pub fn digit_lift(m: &Model, left: &str, right: &str) -> f64 {
    let mut sum = 0.;
    for (s, side) in [(left, "before"), (right, "after")] {
        for i in (2..=12.min(s.len())).rev() {
            let v = count(
                if side == "before" {
                    &m.tables.before
                } else {
                    &m.tables.after
                },
                if side == "before" {
                    suffix(s, i)
                } else {
                    &s[..i]
                },
            );
            if v != 0. {
                sum += v;
                break;
            }
        }
    }
    sum
}
pub fn number_context(m: &Model, left: &str, right: &str) -> f64 {
    let before = re!(r"[ก-๎]{2,16}[ :=]*$")
        .find(left)
        .map_or("", |x| x.as_str().trim().trim_end_matches([':', '=']));
    let after = re!(r"^[ :=]*([ก-๎]{2,16})")
        .captures(right)
        .and_then(|c| c.get(1))
        .map_or("", |x| x.as_str());
    digit_lift(
        m,
        &m.physical(&units(before), T),
        &m.physical(&units(after), T),
    ) + if test!(left, r"[0-9][ .,:/()-]*$") || test!(right, r"^[ .,:/()-]*[0-9]") {
        2.
    } else {
        0.
    }
}
fn surroundings(m: &Model, s: &[u16], to: u8, right: bool) -> ([f64; 4], String) {
    let mut it = (0..s.len())
        .map(|i| s[if right { i } else { s.len() - 1 - i }])
        .skip_while(|&c| ws(c))
        .take(18)
        .peekable();
    let l = if it.peek().is_some_and(|&c| th(c)) {
        T
    } else {
        E
    };
    let mut word = it
        .take_while(|&c| {
            if l == T {
                th(c)
            } else {
                (33..=126).contains(&c)
            }
        })
        .collect::<Vec<_>>();
    if !right {
        word.reverse()
    }
    let k = m.physical(&word, l);
    if k.is_empty() {
        return ([0.; 4], k);
    }
    (
        [
            if l == to { 1. } else { -1. },
            m.fit(&k, to),
            m.fit(&k, other(to)),
            if to == T { 1. } else { -1. } * m.delta(&k, true),
        ],
        k,
    )
}
fn features(m: &Model, p: Pick, q: Query) -> Vec<u8> {
    let (a, b, l) = (p.a, p.b, p.l);
    let to = other(l);
    let sign = if to == T { 1. } else { -1. };
    let k = &m.physical(&q.t[a..b], l);
    let n = b - a;
    let c = k.as_bytes();
    let tail = b == q.caret;
    let open = b == q.t.len();
    let left = &q.t[a.saturating_sub(64)..a];
    let right = &q.t[b..q.t.len().min(b + 64)];
    let (ll, lk) = surroundings(m, left, to, false);
    let (rr, rk) = surroundings(m, right, to, true);
    let (prev, next) = (at(left, left.len().wrapping_sub(1)), at(right, 0));
    let (dest, src) = (m.fit(k, to), m.fit(k, l));
    let (intended, native) = (m.lex(to), m.lex(l));
    let lower = k.to_ascii_lowercase();
    let dp = intended.p(if to == E { &lower } else { k });
    let sp = native.p(if l == E { &lower } else { k });
    let d0 = intended.score(k, false) - native.score(k, false);
    let d1 = intended.score(k, true) - native.score(k, true);
    let keyform = m.spelling(k);
    let pair = |x: &str, y: &str| {
        (1. + count(&m.tables.pairs, &format!("{x} {y}").to_ascii_lowercase())).log2()
    };
    let (mut link, mut near, mut amount, mut cl, mut cr, mut cp, mut lead, mut trail, mut extend) =
        (0f64, 0f64, 0f64, 0f64, 0f64, 0f64, 0f64, 0f64, 0f64);
    for (s, is_left) in [(&lk, true), (&rk, false)] {
        for i in 1..=13.min(s.len()) {
            let w = if is_left { suffix(s, i) } else { &s[..i] };
            if (2..=12).contains(&i) {
                link = link.max(count(
                    &m.tables.strong,
                    &if is_left {
                        format!("{w} {k}")
                    } else {
                        format!("{k} {w}")
                    },
                ));
                near = near.max(count(&m.tables.adjacent, w));
                amount = amount.max(count(
                    if is_left {
                        &m.tables.before
                    } else {
                        &m.tables.after
                    },
                    w,
                ))
            }
            if n <= 12 && if is_left { prev != 32 } else { next != 32 } {
                let joined = if is_left {
                    format!("{w}{k}")
                } else {
                    format!("{k}{w}")
                };
                if is_left {
                    lead = lead.max(m.th.w(w));
                    cl = cl.max(m.th.w(&joined));
                    cp = cp.max(m.th.p(&joined))
                } else {
                    trail = trail.max(m.th.w(w));
                    cr = cr.max(m.th.w(&joined))
                }
                extend = extend.max(m.en.w(&joined.to_ascii_lowercase()))
            }
        }
    }
    let ls = string(left);
    let rs = string(right);
    let nl = m.physical(
        &units(
            re!(r"[ก-๎]{2,16} *$")
                .find(&ls)
                .map_or("", |x| x.as_str().trim()),
        ),
        T,
    );
    let nr = m.physical(
        &units(
            re!(r"^ *[ก-๎]{2,16}")
                .find(&rs)
                .map_or("", |x| x.as_str().trim()),
        ),
        T,
    );
    let ul = (2..=nl.len())
        .map(|j| count(&m.tables.before, suffix(&nl, j)))
        .fold(0., f64::max);
    let ur = (2..=nr.len())
        .map(|j| count(&m.tables.after, &nr[..j]))
        .fold(0., f64::max);
    let mapped = q.retained[a..b].iter().filter(|&&x| x).count();
    let h = p.bridge.unwrap_or_default();
    let stats = |s: &[u16]| {
        [
            s.iter().filter(|&&x| th(x)).count(),
            s.iter()
                .filter(|&&x| x < 128 && (x as u8).is_ascii_alphabetic())
                .count(),
            s.iter().filter(|&&x| (48..=57).contains(&x)).count(),
            s.iter().filter(|&&x| x == 32).count(),
        ]
    };
    let lsx = stats(left);
    let rsx = stats(right);
    let digit = c.iter().filter(|x| x.is_ascii_digit()).count();
    let alpha = c.iter().filter(|x| x.is_ascii_alphabetic()).count();
    let ismark = p.unit == "mark";
    let f = feat![
        sign,
        p.base,
        p.score,
        q.auto,
        q.own,
        q.continuing,
        n,
        a,
        b,
        tail,
        open,
        q.manual(b, l),
        q.given && a > 0 && q.layouts[a - 1] == l,
        prev == 32,
        next == 32,
        !left.is_empty(),
        !right.is_empty(),
        if q.switched && tail {
            2
        } else {
            (q.source == l) as i32
        },
        q.caret as isize - b as isize,
        mapped > 0,
        mapped == n,
        mapped,
        h.freq,
        h.size,
        h.before,
        h.after,
        h.delta,
        h.rival,
        h.whole,
        h.prefix,
        dest,
        src,
        dp,
        sp,
        d0,
        d1,
        d1 / n as f64,
        d0 / n as f64,
        dest - src,
        d1 + dest - src,
        intended.score(k, true) / n as f64,
        native.score(k, true) / n as f64,
        letters(k),
        c[0].is_ascii_uppercase(),
        c.iter().all(u8::is_ascii_uppercase),
        test!(k, r"^[a-zA-Z]+[.,?!]$"),
        num(k),
        digits(k),
        n > 1 && c.iter().all(|&x| x == c[0]),
        digit,
        alpha,
        n - digit - alpha,
        test!(k, r"[123]"),
        test!(k, r"^[.?!:,+=*#-]+$"),
        valid(keyform[0]),
        keyform.iter().copied().any(mark),
        (0xe40..=0xe44).contains(&keyform[0]),
        (0xe40..=0xe44).contains(&keyform[n - 1]),
        ll[0],
        ll[1],
        ll[2],
        ll[3],
        rr[0],
        rr[1],
        rr[2],
        rr[3],
        pair(&lk, k),
        pair(k, &rk),
        link,
        near,
        count(&m.tables.borrowed, &lower),
        number_context(m, &ls, &rs),
        amount,
        test!(&ls, r"[0-9][.,:\s-]*$"),
        test!(&rs, r"^[.,:\s-]*[0-9]"),
        lsx[0],
        lsx[1],
        lsx[2],
        lsx[3],
        rsx[0],
        rsx[1],
        rsx[2],
        rsx[3],
        test!(&format!("{ls}{rs}"), r"^[a-zA-Z0-9_]+:|[\\/@_=]"),
        c.iter().filter(|x| b"67".contains(x)).count(),
        c.iter().filter(|x| b"45".contains(x)).count(),
        b",.!?:".contains(&c[n - 1]),
        clean(k).len(),
        lk.len(),
        rk.len(),
        if n == 1 { c[0] } else { 0 },
        (33..=47).contains(&c[0]),
        c[0] as i32 - 48,
        c[n - 1] as i32 - 48,
        cl,
        cr,
        cp,
        lead,
        trail,
        extend,
        ul,
        ur,
        ismark,
        p.unit == "number",
        n == 1 && mark(keyform[0]),
        c.iter().all(|&x| x == b'5'),
        b"123".contains(&c[0]),
        b"67".contains(&c[0]),
        test!(k, r"^[0-9.,]+$"),
        test!(k, r"^[0-9]+[.,:][0-9]+$"),
        letters(&lk) && ll[0] == 1.,
        q.own && q.commit == a,
        if q.own {
            a as isize - q.commit as isize
        } else {
            0
        },
        q.recent > 0 && q.recent + 1 == a,
        m.th.w(&nl).max(0.),
        m.th.w(&nr).max(0.),
        ismark && c[0] == b'#',
        ismark && c[0] == b'!',
        ismark && c[0] == b':',
        th(prev),
        th(next),
        p.bridge.is_some() && h.freq > h.rival
    ];
    f.to_vec()
}
pub fn bridge(
    m: &Model,
    q: Query,
    left: usize,
    right: usize,
    a: usize,
    b: usize,
    l: u8,
) -> Option<Bridge> {
    let to = other(l);
    let dict = m.lex(to);
    let mut best = None;
    let mut top = f64::NEG_INFINITY;
    let keys = q.keys(m, left, right);
    let c = keys.as_bytes();
    let n = c.len();
    let same = |i: usize| (q.t[left + i] == c[i] as u16) == (to == E);
    for i in a.saturating_sub(16)..=a {
        if !(i..a).all(same) {
            continue;
        }
        for j in b..=n.min(i + 22) {
            if j > b && !same(j - 1) {
                break;
            }
            if i == a && j == b {
                continue;
            }
            let k = &keys[i..j];
            let w = if to == E {
                k.to_ascii_lowercase()
            } else {
                k.to_owned()
            };
            let freq = dict.w(&w);
            if freq < 0. {
                continue;
            }
            let before = a - i;
            let after = j - b;
            let side = m.fit(&k[..before], to).max(m.fit(suffix(k, after), to));
            let delta = dict.score(k, true) - m.lex(l).score(k, true);
            let rank = freq + 0.8 * k.len() as f64 + (delta / 4.).min(4.) - 0.35 * side;
            if rank > top {
                top = rank;
                best = Some(Bridge {
                    freq,
                    before,
                    after,
                    size: k.len(),
                    delta,
                    rival: side.max(m.fit(k, l)),
                    whole: i == 0 && j == n,
                    prefix: dict.p(&w),
                })
            }
        }
    }
    best
}
pub fn policy(m: &Model, p: Pick, q: Query) -> Option<f64> {
    if p.base == 4 {
        return Some(1.);
    }
    let (a, b, l) = (p.a, p.b, p.l);
    let f = features(m, p, q);
    let mut sum = m.policy.classify(&f);
    if p.base > 0 && b < q.caret && test!(&string(&q.t[b..q.caret]), r"^[0-9]+[.%]?$") {
        let before = Query {
            caret: b,
            t: &q.t[..b],
            layouts: &q.layouts[..b],
            ..q
        };
        sum = sum.max(m.policy.classify(&features(m, p, before)));
    }
    if p.base > 0
        && b == q.caret
        && b < q.t.len()
        && a > 0
        && q.given
        && q.layouts[a - 1] == other(l)
        && q.layouts[b] == other(l)
    {
        let sub = Query {
            caret: b - a,
            t: &q.t[a..b],
            layouts: &q.layouts[a..b],
            retained: &q.retained[a..b],
            ..q
        };
        sum = sum.max(m.policy.classify(&features(
            m,
            Pick {
                a: 0,
                b: b - a,
                ..p
            },
            sub,
        )))
    }
    if q.auto
        && !q.own
        && p.bridge.is_none()
        && b == q.caret
        && q.source == l
        && m.delay.classify(&f) < 0.
    {
        return None;
    }
    let (family, cost) = match p.base {
        3 => ("amount", 3),
        2 => ("phrase", 4),
        1.. => ("decoded", 3),
        _ => {
            if let Some(h) = p.bridge {
                let outer = h.after > 0 || b < q.t.len();
                (
                    if h.whole || outer { "mixed" } else { "inner" },
                    if outer { 5 } else { 1 },
                )
            } else if q.switched && b == q.caret {
                ("toggle", 5)
            } else if p.unit.is_empty() {
                ("alternate", 7)
            } else {
                (p.unit, 0)
            }
        }
    };
    let threshold = if p.base > 0 && q.retained[a..b].contains(&true) {
        -6.
    } else {
        m.tables.thresholds[family][cost as usize]
    };
    (sum >= threshold).then(|| sigmoid(sum))
}
