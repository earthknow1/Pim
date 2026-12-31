use super::*;
#[derive(Clone, Copy)]
pub struct Strong {
    pub a: usize,
    pub b: usize,
    pub l: u8,
    pub code: bool,
    pub strength: f64,
}
pub fn stretch(m: &Model, paths: &mut Paths, k: &str, l: u8, closed: bool) -> Vec<Strong> {
    let n = k.len();
    let mut found = vec![];
    let d = m.delta(k, closed);
    if l == T {
        let compound = expr(k) || test!(k, r"(?i-u)^[a-z]+\[\w+\]$");
        let support = if compound {
            33.
        } else if n >= 6 && structured(k) {
            18.
        } else {
            0.
        };
        let strength = (-d).max(-m.delta(k, true)) + support + (2. * m.english(k).max(0.)).min(14.);
        let cap = if test!(k, r"[a-z][A-Z]{2,}") { 14. } else { 0. };
        let lex = if k.find('[').is_some_and(|i| i > 0 && m.th.w(&k[..=i]) >= 5.) {
            22.
        } else {
            0.
        };
        let mut b = n;
        if let Some(c) = re!(r"(?i-u)^[\w.+-]+@[\w.-]+[.]([a-z]+)").captures(k) {
            let s = c.get(1).unwrap();
            b = s.end();
            for j in 2..=s.len() {
                if m.english(&s.as_str()[..j]) >= 3. {
                    b = s.start() + j
                }
            }
        }
        if strength - cap - lex >= (if support > 0. { 33. } else { 42. })
            && (support > 0. || m.english(k) >= 1.)
        {
            found.push(Strong {
                a: 0,
                b,
                l,
                strength,
                code: support > 0.,
            })
        }
        return found;
    }
    if n < 7 || d < 9. && n < 14 {
        return found;
    }
    let fit = paths.get(m, k, closed);
    let odds = &fit.odds;
    for &Run { a, b, en } in &fit.path {
        if en || b - a < 7 {
            continue;
        }
        let key = &k[a..b];
        let len = b - a;
        let c = key.as_bytes();
        let (mut hit, mut words, mut quality, mut edge, mut first) = (0, 0usize, 0., 0, len);
        for (i, j) in breaker::split(&m.spelling(key)) {
            let s = &key[i..j];
            let f = m.th.w(s);
            if f > 2. && s.len() >= 2 {
                words += 1;
                hit += s.len();
                quality += (s.len() as f64 * 1.5).min(f * 0.55);
                first = first.min(i);
                if j < len || s.len() >= 3 || m.english(s) < 2. || f >= 10. {
                    edge = j
                }
            }
        }
        let cost = if expr(key) {
            28.
        } else if code(key) || structured(key) {
            10.
        } else if letters(key) {
            6.
        } else {
            0.
        };
        let strength = m.delta(key, b < n || closed) + quality - 1.25 * (len - hit) as f64 - cost
            + 8.min(2 * words.saturating_sub(1)) as f64;
        if strength < 32. || hit < 7 {
            continue;
        }
        let mut start = a;
        let mut stop = b;
        let lead = &key[..first];
        let pred = fit.path.iter().find(|p| p.b == a);
        if first > 0
            && (pred.is_some_and(|p| {
                p.b - p.a >= 3 && m.en.has(&k[p.a..a + first].to_ascii_lowercase())
            }) || !test!(lead, r"^[\x60WZ]+$")
                && (test!(lead, r#"^[#<*>~'"\[2]"#)
                    || letters(lead)
                        && c[0] != c[1]
                        && (first >= 2 && m.english(lead) >= 2.
                            || m.english(&key[..first + 1]) >= 3.)))
        {
            start += first
        }
        if a == 1
            && k.as_bytes()[0].is_ascii_alphabetic()
            && !c[0].is_ascii_alphabetic()
            && odds[0] > -2.
        {
            start = 0
        }
        if edge < len && !test!(&key[edge..], r#"^[qMNZX"\x60]+$"#) {
            stop = a + edge
        }
        let mut native = vec![false; len];
        if let Some(s) = re!(r"^[A-Z]{2,}").find(key) {
            if !m.th.has(part(key, 0, s.len() + 1)) {
                native[..s.len()].fill(true)
            }
        }
        if let Some(p) = pred {
            let name = &k[p.a..a];
            if test!(name, r"^[A-Z][a-z]{2,}$")
                && m.en.pre(&name.to_ascii_lowercase())
                && m.english(name) < 0.
            {
                native[..2.max(first)].fill(true)
            }
        }
        if b"(\"'".contains(&c[0])
            && (a > 0 && k.as_bytes()[a - 1].is_ascii_alphabetic()
                || !m.th.has(&key[..3]) && !m.th.has(&key[..2]))
        {
            native[0] = true
        }
        if a > 0
            && k.as_bytes()[a - 1].is_ascii_digit()
            && test!(key, r"^[a-zA-Z]{2}[^a-zA-Z]")
            && !m.th.has(&key[..2])
        {
            native[..2].fill(true)
        }
        if first == 1
            && c[0] != c[1]
            && test!(key, r"^[a-z]{2}")
            && m.english(&key[..2]) >= 3.
            && !m.th.pre(&key[..3])
        {
            native[..2].fill(true)
        }
        if let Some(title) = re!(r"^[A-Z][a-z]{2,}").find(key) {
            if !m.th.has(&key[..4]) && !m.th.has(&key[..3]) {
                for j in (3..=title.len()).rev() {
                    if m.english(&key[..j]) >= 0. {
                        native[..j].fill(true);
                        break;
                    }
                }
            }
        }
        if let Some(s) = re!(r"^[a-zA-Z]{5,}").find(key) {
            if !m.th.has(s.as_str()) {
                for i in 2..=8.min(s.len() - 3) {
                    if m.th.w(&key[..i]) >= 6. && m.english(&key[i..s.len()]) >= 3. {
                        native[i..s.len()].fill(true)
                    }
                }
            }
        }
        for word in re!(r"[a-zA-Z]{3,}").find_iter(key) {
            let low = word.as_str().to_ascii_lowercase();
            for i in 0..=low.len() - 3 {
                let u = word.start() + i;
                if m.th.w(suffix(&key[..u], 3)) < 6. && m.th.w(suffix(&key[..u], 2)) < 7. {
                    continue;
                }
                for j in i + 3..=low.len().min(i + 15) {
                    let name = &low[i..j];
                    if count(&m.tables.borrowed, name) >= 4. && m.en.w(name) >= 3. {
                        native[u..word.start() + j].fill(true)
                    }
                }
            }
        }
        for s in re!(r"[123!#@%&*~<>]|[0-9]{2,}|[0-9]").find_iter(key) {
            let i = s.start();
            let j = s.end();
            if j == len && s.len() == 1 && c[i].is_ascii_digit() && !b"123".contains(&c[i]) {
                continue;
            }
            let mut support = 0f64;
            for x in i.saturating_sub(8)..=i {
                for y in j..=len.min(j + 8) {
                    if x != i || y != j {
                        support = support.max(m.th.w(&key[x..y]))
                    }
                }
            }
            let unusual = test!(s.as_str(), r"[123!#@%&*~]");
            let left = m.th.w(&key[i.saturating_sub(2)..i]);
            let right = m.th.w(part(key, j, j + 2)).max(m.th.w(part(key, j, j + 3)));
            let amount = s.len() == 1 && left >= 7. && right >= 7.;
            let special = matches!(s.as_str(), "6" | "7");
            if special && left >= 8. && right >= 8. {
                native[i] = true
            }
            let weak =
                !unusual && !amount && (odds[a + i] > 6. || m.th.p(part(key, i, i + 2)) >= 4.);
            if !weak && support < (if unusual { 12. } else { 5. })
                || amount && support < 7.
                || special && support == 0. && !m.th.pre(&key[i.saturating_sub(2)..i + 1])
            {
                native[i..j].fill(true);
                if test!(s.as_str(), r"^[123]$")
                    && test!(&key[j..], r"^[a-zA-Z]{2}[^a-zA-Z]")
                    && !m.th.has(part(key, j, j + 2))
                {
                    native[j..j + 2].fill(true)
                }
            }
        }
        let mut i = start;
        while i < stop {
            if i >= a && native[i - a] {
                i += 1;
                continue;
            }
            let at = i;
            while i < stop && (i < a || !native[i - a]) {
                i += 1
            }
            if i - at < 7 || odds[at] < (if at == 0 { -2. } else { 2. }) || odds[i - 1] < 2. {
                continue;
            }
            if i == n
                && !closed
                && letters(&k[i - 2..])
                && m.th.w(&k[i - 4..i - 2]) >= 6.
                && m.english(&k[i - 2..]) >= 0.
                && m.th.w(&k[i - 2..]) < 10.
            {
                continue;
            }
            if at == 1 && letters(&k[..2]) && m.english(&k[..2]) >= 3. {
                continue;
            }
            found.push(Strong {
                a: at,
                b: i,
                l,
                strength,
                code: false,
            })
        }
    }
    found
}
