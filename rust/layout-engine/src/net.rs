use super::*;
// The SIMD Wasm kernel accumulates in f32 without FMA. The residual and
// final projection use JS numbers, with f32 rounding only on array writes.
pub struct Weights {
    width: usize,
    embed: Vec<f32>,
    layers: Vec<Layer>,
    output: Vec<f32>,
    bias: f64,
}
struct Layer {
    d: usize,
    w: Vec<f32>,
    b: Vec<f32>,
}
fn floats(buf: &mut &[u8], n: usize) -> Vec<f32> {
    let (a, b) = buf.split_at(n * 4);
    *buf = b;
    a.chunks_exact(4)
        .map(|c| f32::from_le_bytes(c.try_into().unwrap()))
        .collect()
}
fn matrix(buf: &mut &[u8], rows: usize, cols: usize, block: usize) -> Vec<f32> {
    let scales = floats(buf, rows);
    let mut w = vec![0.; rows * cols];
    for r in 0..rows {
        for c in 0..cols {
            w[(r / block * cols + c) * block + r % block] =
                scales[r] * buf[r * cols + c] as i8 as f32
        }
    }
    *buf = &buf[rows * cols..];
    w
}
impl Weights {
    /// One byte for the width, one for the number of layers, then their steps and the weights.
    pub fn load(bytes: &[u8]) -> Self {
        let (&width, bytes) = bytes.split_first().unwrap();
        let width = usize::from(width);
        assert!(
            width > 0 && width % 16 == 0,
            "the kernel works on 16 values at once"
        );
        let n = bytes[0] as usize;
        let mut buf = &bytes[n + 1..];
        let embed = matrix(&mut buf, 385, width, 1);
        // The input has 16 empty places on both sides, no layer may reach further.
        assert!(bytes[1..=n].iter().all(|&d| d <= 16));
        let layers = bytes[1..=n]
            .iter()
            .map(|&d| Layer {
                d: d as usize,
                w: matrix(&mut buf, width, width * 3, 16),
                b: floats(&mut buf, width),
            })
            .collect();
        let output = matrix(&mut buf, 1, width, 1);
        let bias = floats(&mut buf, 1)[0] as f64;
        assert!(buf.is_empty());
        Self {
            width,
            embed,
            layers,
            output,
            bias,
        }
    }
}
#[derive(Default)]
pub struct Net {
    inputs: Vec<u16>,
    z: Vec<Vec<f32>>,
    scores: Vec<f32>,
}
impl Net {
    pub fn infer<'a>(&'a mut self, w: &Weights, ids: &[u16]) -> &'a [f32] {
        let width = w.width;
        let n = ids.len();
        if self.z.is_empty() {
            self.z = vec![vec![0.; 160 * width]; w.layers.len() + 1];
            self.scores = vec![0.; 128]
        }
        let mut start = self
            .inputs
            .iter()
            .zip(ids)
            .take_while(|(a, b)| a == b)
            .count();
        if start == n && self.inputs.len() == n {
            return &self.scores[..n];
        }
        if n < self.inputs.len() {
            for z in &mut self.z {
                z[(n + 16) * width..(self.inputs.len() + 16) * width].fill(0.)
            }
        }
        self.inputs.clear();
        self.inputs.extend_from_slice(ids);
        for (i, id) in ids.iter().enumerate().skip(start) {
            let a = (i + 16) * width;
            let k = *id as usize * width;
            self.z[0][a..a + width].copy_from_slice(&w.embed[k..k + width]);
        }
        for (l, layer) in w.layers.iter().enumerate() {
            start = start.saturating_sub(layer.d);
            let (xs, ys) = self.z.split_at_mut(l + 1);
            let x = &xs[l];
            let y = &mut ys[0];
            let jump = layer.d * width;
            for i in start..n {
                let row = (i + 16) * width;
                for (v, weights) in layer.w.chunks_exact(48 * width).enumerate() {
                    let mut a: [f32; 16] = layer.b[v * 16..v * 16 + 16].try_into().unwrap();
                    let mut taps = weights.chunks_exact(16);
                    for u in [row - jump, row, row + jump] {
                        for (&f, tap) in x[u..u + width].iter().zip(taps.by_ref()) {
                            for j in 0..16 {
                                a[j] += tap[j] * f
                            }
                        }
                    }
                    for (j, value) in a.into_iter().enumerate() {
                        let k = row + 16 * v + j;
                        let t = value as f64;
                        let scale = if width == 32 { 1. } else { 0.65 };
                        y[k] = (x[k] as f64 + scale * t / (1. + (-t).exp())) as f32
                    }
                }
            }
        }
        let last = self.z.last().unwrap();
        for (i, out) in self.scores.iter_mut().enumerate().take(n).skip(start) {
            let mut v = w.bias;
            for (k, a) in w.output.iter().enumerate() {
                v += *a as f64 * last[(i + 16) * width + k] as f64
            }
            *out = v as f32;
        }
        &self.scores[..n]
    }
    pub fn evidence(&mut self, w: &Weights, m: &Model, q: Query, secure: bool) -> Vec<f64> {
        let Query {
            t: text,
            layouts,
            source,
            caret,
            ..
        } = q;
        let mut out = vec![0.; text.len()];
        if secure {
            return out;
        }
        let line = text[..caret]
            .iter()
            .rposition(|&c| c == 10)
            .map_or(0, |i| i + 1);
        let end = text[caret..]
            .iter()
            .position(|&c| c == 10)
            .map_or(text.len(), |i| i + caret);
        let lo = if caret == end {
            line + (end - line).saturating_sub(128).div_ceil(16) * 16
        } else {
            line.max(end.saturating_sub(128).min(caret.saturating_sub(96)))
        };
        let n = 128.min(end - lo);
        if n == 0 {
            return out;
        }
        let mut ids = [0u16; 128];
        let mut signs = [0.; 128];
        for i in 0..n {
            let c = text[lo + i] as usize;
            let l = at(layouts, lo + i);
            let obs = match l {
                T => 1,
                E => 0,
                _ => usize::from(m.reverse[1][c] != 0 && (m.reverse[0][c] == 0 || source == T)),
            };
            let key = m.reverse[obs][c];
            ids[i] = if key == 0 { 95 } else { key } + 96 * obs as u16;
            if l != b'?' && key != 0 {
                signs[i] = if obs == 1 { -1. } else { 1. }
            }
        }
        for (i, &v) in self.infer(w, &ids[..n]).iter().enumerate() {
            if signs[i] != 0. {
                let p = sigmoid(v as f64 * signs[i]);
                out[lo + i] = f32v((p.max(1e-7) / (1. - p).max(1e-7)).ln())
            }
        }
        out
    }
}
