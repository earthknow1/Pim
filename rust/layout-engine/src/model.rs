use super::*;
pub struct Forest {
    bias: f64,
    trees: Vec<Vec<i32>>,
}
impl Forest {
    fn load(data: &[u8]) -> Self {
        let bias = f64::from_le_bytes(data[..8].try_into().unwrap());
        let mut u = data[8..]
            .chunks_exact(2)
            .map(|c| i32::from(i16::from_le_bytes(c.try_into().unwrap())));
        let mut trees = Vec::new();
        // Never reserve memory for a number that only the file claims.
        for _ in 0..u.next().unwrap() {
            let n = usize::try_from(u.next().unwrap()).unwrap();
            let tree: Vec<i32> = u.by_ref().take(n).collect();
            assert!(tree.len() == n && ends(&tree), "malformed tree");
            trees.push(tree);
        }
        assert!(u.next().is_none(), "trailing tree data");
        Self { bias, trees }
    }
    pub fn classify(&self, f: &[u8]) -> f64 {
        let mut sum = self.bias;
        for t in &self.trees {
            let mut i = 0;
            while t[i] >= 0 {
                i = if f[t[i] as usize] <= t[i + 1] as u8 {
                    i + 3
                } else {
                    t[i + 2] as usize
                }
            }
            sum += t[i + 1] as f64 * 0.001;
        }
        sum
    }
}
/// Every walk through the tree reaches a leaf: both children lie behind their parent and inside it.
fn ends(tree: &[i32]) -> bool {
    let mut open = vec![0];
    let mut seen = 0;
    while let Some(i) = open.pop() {
        seen += 1;
        if i + 1 >= tree.len() || seen > tree.len() {
            return false;
        }
        if tree[i] >= 0 {
            let Some(&right) = tree.get(i + 2) else {
                return false;
            };
            if right < i as i32 + 3 {
                return false;
            }
            open.extend([i + 3, right as usize]);
        }
    }
    true
}
#[derive(Clone, Copy)]
struct Node {
    freq: i16,
    prefix: i16,
}
const NONE: Node = Node {
    freq: -8,
    prefix: -8,
};
pub struct Lex {
    latin: bool,
    single: [u8; 128],
    bi: Vec<u8>,
    tri: Vec<u8>,
    four: HashMap<usize, u8>,
    nodes: Vec<Node>,
    edges: Vec<(u32, u32)>,
    shift: u32,
}
impl Lex {
    fn read(data: &mut &[u8], latin: bool) -> Self {
        let mut m = Self {
            latin,
            single: [176; 128],
            bi: vec![0; 16384],
            tri: vec![0; 1 << 21],
            four: HashMap::new(),
            nodes: vec![NONE; 2],
            edges: vec![],
            shift: 0,
        };
        let mut i = 0;
        for n in 1..=4 {
            let mut id = 0;
            while data[i] != 0 {
                let mut v = 0;
                let mut shift = 0;
                loop {
                    let b = data[i];
                    i += 1;
                    v |= ((b & 127) as usize) << shift;
                    if b < 128 {
                        break;
                    }
                    shift += 7;
                }
                id += v - 1;
                let q = data[i];
                i += 1;
                match n {
                    1 => m.single[id] = q,
                    2 => m.bi[id] = q,
                    3 => m.tri[id] = q,
                    _ => {
                        m.four.insert(id, q);
                    }
                }
            }
            i += 1;
        }
        // Prefix-compressed entries are sorted. Each new byte creates one edge.
        let mut j = i;
        let mut size = 2;
        while data[j] != 255 {
            let n = data[j + 1] as usize;
            size += n;
            j += 3 + n
        }
        let slots = (size * 2).next_power_of_two();
        m.edges = vec![(0, 0); slots];
        m.shift = 32 - slots.ilog2();
        m.nodes.reserve(size);
        let mut path = vec![1];
        while data[i] != 255 {
            path.truncate(1 + data[i] as usize);
            let n = data[i + 1] as usize;
            i += 2;
            for &b in &data[i..i + n] {
                let key = path.last().unwrap() * 128 + b as u32;
                let idx = m.slot(key);
                let child = m.nodes.len() as u32;
                m.edges[idx] = (key, child);
                m.nodes.push(NONE);
                path.push(child)
            }
            i += n;
            let f = data[i] as i16;
            i += 1;
            m.nodes[*path.last().unwrap() as usize].freq = f;
            for &id in &path[1..path.len() - 1] {
                let x = &mut m.nodes[id as usize];
                x.prefix = x.prefix.max(f)
            }
        }
        *data = &data[i + 1..];
        m
    }
    fn slot(&self, key: u32) -> usize {
        let mut i = (key.wrapping_mul(0x9e3779b1) >> self.shift) as usize;
        while self.edges[i].0 != 0 && self.edges[i].0 != key {
            i = (i + 1) & (self.edges.len() - 1)
        }
        i
    }
    pub fn edge(&self, id: u32, b: u8) -> u32 {
        if id == 0 || b >= 128 {
            return 0;
        }
        self.edges[self.slot(id * 128 + b as u32)].1
    }
    fn find(&self, s: &str) -> u32 {
        let mut id = 1;
        for b in s.bytes() {
            id = self.edge(id, b);
            if id == 0 {
                break;
            }
        }
        id
    }
    pub fn freq(&self, id: u32) -> f64 {
        self.nodes[id as usize].freq as f64 / 8.
    }
    pub fn w(&self, s: &str) -> f64 {
        self.freq(self.find(s))
    }
    pub fn p(&self, s: &str) -> f64 {
        self.nodes[self.find(s) as usize].prefix as f64 / 8.
    }
    pub fn has(&self, s: &str) -> bool {
        self.w(s) >= 0.
    }
    pub fn pre(&self, s: &str) -> bool {
        self.p(s) >= 0.
    }
    pub fn cost(&self, h: usize) -> f64 {
        let mut v = self.four.get(&h).copied().unwrap_or_default();
        if v == 0 {
            v = self.tri[h & 2097151]
        }
        if v == 0 {
            v = self.bi[h & 16383]
        }
        if v == 0 {
            v = self.single[h & 127]
        }
        v as f64 / 16.
    }
    pub fn code(&self, b: u8) -> usize {
        if self.latin && b.is_ascii_digit() {
            16
        } else {
            b.wrapping_sub(32) as usize
        }
    }
    pub fn score(&self, k: &str, closed: bool) -> f64 {
        let mut h = 0;
        let mut s = 0.;
        for b in k.bytes() {
            let x = self.code(b);
            if x == 0 || x > 94 {
                return f64::NEG_INFINITY;
            }
            h = ((h & 2097151) << 7) | x;
            s += self.cost(h).min(8.);
        }
        if closed {
            s += self.cost((h & 2097151) << 7).min(7.)
        }
        -s
    }
}
pub struct Model {
    pub en: Lex,
    pub th: Lex,
    pub policy: Forest,
    pub delay: Forest,
    pub fusion: Forest,
    pub tables: Tables,
    pub net: Weights,
    map: [Vec<u16>; 2],
    pub reverse: [Vec<u16>; 2],
}
impl Model {
    /// Panics on contents that no intact file has; [`Engine::load`] turns that into "no engine".
    pub fn load(pack: Pack) -> Self {
        let tables = pack.tables;
        let mut data = pack.lexicons;
        let th = Lex::read(&mut data, false);
        let en = Lex::read(&mut data, true);
        assert!(data.is_empty());
        let mut map = [vec![0; 65536], vec![0; 65536]];
        let mut reverse = [vec![0; 65536], vec![0; 65536]];
        for l in 0..2 {
            for (&x, &y) in tables.keys[l].iter().zip(&tables.keys[1 - l]) {
                map[l][x as usize] = y
            }
            for (i, &x) in tables.network_keys[l].iter().enumerate().rev() {
                reverse[l][x as usize] = i as u16 + 1
            }
        }
        Model {
            en,
            th,
            map,
            reverse,
            net: Weights::load(pack.network),
            policy: Forest::load(pack.policy),
            delay: Forest::load(pack.delay),
            fusion: Forest::load(pack.fusion),
            tables,
        }
    }
}
impl Model {
    pub fn lex(&self, l: u8) -> &Lex {
        if l == E {
            &self.en
        } else {
            &self.th
        }
    }
    pub fn flip(&self, c: u16, l: u8) -> u16 {
        let a = self.map[side(l)][c as usize];
        if a != 0 {
            a
        } else {
            c
        }
    }
    pub fn maps(&self, c: u16, l: u8) -> bool {
        self.map[side(l)][c as usize] != 0
    }
    pub fn spelling(&self, s: &str) -> Vec<u16> {
        s.bytes().map(|b| self.flip(b as u16, E)).collect()
    }
    pub fn physical(&self, t: &[u16], l: u8) -> String {
        t.iter()
            .map(|&x| {
                let y = if l == T { self.flip(x, T) } else { x };
                if y < 128 {
                    y as u8 as char
                } else {
                    '\0'
                }
            })
            .collect()
    }
    pub fn english(&self, k: &str) -> f64 {
        self.en.w(k).max(self.en.w(&clean(k).to_ascii_lowercase()))
    }
    pub fn ends_in_prefix(&self, replacement: &str, target: u8) -> bool {
        let units = units(replacement);
        let keys = self.physical(&units, target);
        let lex = self.lex(target);
        if target == E {
            let english = keys.to_ascii_lowercase();
            return !lex.has(&english) && lex.pre(&english);
        }
        if lex.has(&keys) {
            return false;
        }
        if lex.pre(&keys) {
            return true;
        }
        // A Thai run may end in an unfinished word after several complete ones.
        breaker::split(&units).last().is_some_and(|&(start, end)| {
            let tail = &keys[start..end];
            start > 0 && !lex.has(tail) && lex.pre(tail)
        })
    }

    pub fn fit(&self, k: &str, l: u8) -> f64 {
        if k.is_empty() {
            0.
        } else if l == E {
            self.english(k)
        } else {
            self.th.w(k)
        }
    }
    pub fn delta(&self, k: &str, c: bool) -> f64 {
        self.th.score(k, c) - self.en.score(k, c)
    }
    pub fn standard(&self, k: &str) -> bool {
        self.tables.standard.iter().any(|x| **x == *k)
    }
    pub fn strong(&self, k: &str, anchor: bool) -> bool {
        if anchor && (k.len() < 2 || self.delta(k, true) < 2.) {
            return false;
        }
        let mut ok = vec![false; k.len() + 1];
        ok[0] = true;
        for i in 0..k.len() {
            if ok[i] {
                for j in i + 2..=k.len().min(i + if anchor { 16 } else { 20 }) {
                    let w = &k[i..j];
                    let f = self.th.w(w);
                    if if anchor {
                        f >= 4. && f > self.english(w) + 2.
                    } else {
                        f >= 3.
                    } {
                        ok[j] = true
                    }
                    if !self.th.pre(w) {
                        break;
                    }
                }
            }
        }
        ok[k.len()]
    }
}
