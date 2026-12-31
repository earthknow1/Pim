use super::*;
const NEG: f64 = f64::NEG_INFINITY;
fn plus(a: f64, b: f64) -> f64 {
    if a == NEG {
        return b;
    }
    let d = (a - b).abs();
    if d > 16. {
        a.max(b)
    } else {
        a.max(b) + (-d).exp().ln_1p()
    }
}
#[derive(Clone, Copy, Debug)]
pub struct Run {
    pub a: usize,
    pub b: usize,
    pub en: bool,
}
pub struct Fit {
    pub odds: Vec<f64>,
    pub path: Vec<Run>,
}
#[derive(Default)]
pub struct Paths([HashMap<String, Arc<Fit>>; 2]);
impl Paths {
    pub fn get(&mut self, m: &Model, k: &str, closed: bool) -> Arc<Fit> {
        let cache = &mut self.0[closed as usize];
        if let Some(v) = cache.get(k) {
            return v.clone();
        }
        let fit = Arc::new(lattice(m, k, closed));
        if cache.len() >= 256 {
            cache.clear()
        }
        cache.insert(k.to_owned(), fit.clone());
        fit
    }
}
fn lattice(m: &Model, k: &str, closed: bool) -> Fit {
    const H: usize = 8;
    let n = k.len();
    let size = 2 * n + 2;
    let mut edge = vec![[0.; H]; size];
    let mut start = vec![0.; size];
    let mut stop = vec![0.; size];
    let mut first = vec![0.; size];
    for (l, lm) in [&m.th, &m.en].into_iter().enumerate() {
        let mut value = vec![0.; n + 1];
        let mut h = 0;
        for (i, b) in k.bytes().enumerate() {
            h = ((h & 2097151) << 7) | lm.code(b);
            value[i + 1] = value[i] - lm.cost(h).min(8.);
            stop[2 * i + 2 + l] = value[i + 1]
                - if i + 1 < n || closed {
                    lm.cost((h & 2097151) << 7).min(7.)
                } else {
                    0.
                };
        }
        for a in 0..n {
            let change = if a == 0 { 0. } else { 4.7 };
            let (mut sum, mut hist, mut alpha, mut digit, mut node, mut folded) =
                (0., 0, true, true, 1, 1);
            let idx = 2 * a + l;
            // The first row spans the full token. Only later rows index edge.
            #[allow(clippy::needless_range_loop)]
            for len in 1..=if a == 0 { n } else { (H - 1).min(n - a) } {
                let b = a + len;
                let c = k.as_bytes()[b - 1];
                let j = 2 * b + l;
                if len <= 3 {
                    hist = (hist << 7) | lm.code(c);
                    sum -= lm.cost(hist).min(8.);
                    if len == 3 {
                        start[idx] = sum - value[b] - change
                    }
                }
                let mut weight = if len >= 3 {
                    start[idx] + stop[j]
                } else {
                    sum - change
                        - if b < n || closed {
                            lm.cost((hist & 2097151) << 7).min(7.)
                        } else {
                            0.
                        }
                };
                if len <= 24 {
                    alpha &= c.is_ascii_alphabetic();
                    digit &= c.is_ascii_digit();
                    node = lm.edge(node, c);
                    folded = if l == 1 && alpha {
                        lm.edge(folded, c.to_ascii_lowercase())
                    } else {
                        0
                    };
                    let freq = lm.freq(node).max(lm.freq(folded)).max(0.);
                    if a == 0 && b == n {
                        weight += 0.46 * freq;
                        if !closed {
                            weight += 0.24 * lm.p(k).max(0.)
                        }
                    } else if l == 0 {
                        if len >= 2 {
                            weight += (freq * 0.18).min(2.)
                        }
                    } else if alpha && len >= 3 {
                        weight += (freq * 0.45).min(4.)
                    } else if digit {
                        weight += if len >= 2 { 3. } else { 1. }
                    } else if len == 1 {
                        weight -= 2.
                    }
                }
                if a > 0 {
                    edge[idx][len] = weight
                } else {
                    first[j] = weight
                }
            }
        }
    }
    // Integrate older starts together beyond the explicit word horizon.
    let mut f = vec![0.; size];
    let mut g = vec![0.; size];
    let mut v = vec![0.; size];
    let mut prev = vec![0; size];
    let mut sums = [NEG; 2];
    let mut best = sums;
    let mut old = [0; 2];
    for b in 1..=n {
        for l in 0..2 {
            let j = 2 * b + l;
            let (mut z, mut top, mut which) = (first[j], first[j], 0);
            if b > H {
                let a = b - H;
                let prior = 2 * a + 1 - l;
                let offset = start[2 * a + l];
                sums[l] = plus(sums[l], f[prior] + offset);
                if v[prior] + offset > best[l] {
                    best[l] = v[prior] + offset;
                    old[l] = a
                }
                z = plus(z, sums[l] + stop[j]);
                if best[l] + stop[j] > top {
                    top = best[l] + stop[j];
                    which = old[l]
                }
            }
            for a in b.saturating_sub(H - 1).max(1)..b {
                let before = 2 * a + 1 - l;
                let w = edge[2 * a + l][b - a];
                z = plus(z, f[before] + w);
                if v[before] + w > top {
                    top = v[before] + w;
                    which = a
                }
            }
            f[j] = z;
            v[j] = top;
            prev[j] = which;
        }
    }
    let z = plus(f[2 * n], f[2 * n + 1]);
    let mut odds = vec![0.; n];
    sums.fill(NEG);
    for a in (1..n).rev() {
        for l in 0..2 {
            let i = 2 * a + l;
            let mut w = NEG;
            if a + H <= n {
                let j = i + 2 * H;
                sums[l] = plus(sums[l], stop[j] + g[j]);
                w = start[i] + sums[l]
            }
            for d in 1..=(H - 1).min(n - a) {
                w = plus(w, edge[i][d] + g[i + 2 * d])
            }
            g[2 * a + 1 - l] = w;
        }
    }
    let mut p = (f[2 * n] - z).exp();
    for a in (0..n).rev() {
        odds[a] = (p.max(1e-10) / (1. - p).max(1e-10)).ln();
        p += (f[2 * a] + g[2 * a] - z).exp() - (f[2 * a + 1] + g[2 * a + 1] - z).exp();
    }
    let mut path = Vec::new();
    let mut b = n;
    let mut l = usize::from(v[2 * n] <= v[2 * n + 1]);
    while b > 0 {
        let a = prev[2 * b + l];
        path.push(Run { a, b, en: l == 1 });
        b = a;
        l = 1 - l
    }
    path.reverse();
    Fit { odds, path }
}
