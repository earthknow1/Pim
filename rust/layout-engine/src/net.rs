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
/// Sixteen outputs for `ROWS` places side by side, which share every weight they load.
/// `taps` are the starts of the three input rows of the first place.
#[inline]
fn convolve<const ROWS: usize>(
    x: &[f32],
    taps: [usize; 3],
    weights: &[f32],
    bias: [f32; 16],
    width: usize,
) -> [[f32; 16]; ROWS] {
    let mut sums = [bias; ROWS];
    for (start, weights) in taps.into_iter().zip(weights.chunks_exact(16 * width)) {
        let x = &x[start..start + ROWS * width];
        for (k, tap) in weights.chunks_exact(16).enumerate() {
            let tap: &[f32; 16] = tap.try_into().unwrap();
            for (r, sum) in sums.iter_mut().enumerate() {
                let f = x[r * width + k];
                for j in 0..16 {
                    sum[j] += tap[j] * f
                }
            }
        }
    }
    sums
}
#[inline]
fn activate(sums: &[f32; 16], x: &[f32], y: &mut [f32], scale: f64) {
    let (x, y): (&[f32; 16], &mut [f32; 16]) = (x.try_into().unwrap(), y.try_into().unwrap());
    for j in 0..16 {
        let t = f64::from(sums[j]);
        y[j] = (f64::from(x[j]) + scale * t / (1. + exp(-t))) as f32
    }
}
/// `f64::exp` without a branch or a call, so that the compiler can take several values at once.
/// The error is below 4e-16 of the value.
#[inline]
fn exp(x: f64) -> f64 {
    // Adding this number rounds to a whole one and leaves it in the lowest bits.
    const ROUND: f64 = 6_755_399_441_055_744.;
    let x = x.clamp(-700., 700.);
    let shifted = x * std::f64::consts::LOG2_E + ROUND;
    let k = shifted - ROUND;
    let r = (x - k * 6.931_471_803_691_238e-1) - k * 1.908_214_929_270_587_7e-10;
    let mut sum = 1. / 6_227_020_800.;
    for divisor in [
        1. / 479_001_600.,
        1. / 39_916_800.,
        1. / 3_628_800.,
        1. / 362_880.,
        1. / 40_320.,
        1. / 5_040.,
        1. / 720.,
        1. / 120.,
        1. / 24.,
        1. / 6.,
        0.5,
        1.,
        1.,
    ] {
        sum = sum * r + divisor
    }
    sum * f64::from_bits(shifted.to_bits().wrapping_add(1023) << 52)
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
            let scale = if w.layers.len() > 6 { 0.65 } else { 1. };
            for (v, weights) in layer.w.chunks_exact(48 * width).enumerate() {
                let v = v * 16;
                let bias = layer.b[v..v + 16].try_into().unwrap();
                let mut i = start;
                while i < n {
                    let row = (i + 16) * width;
                    let taps = [row - jump, row, row + jump];
                    if n - i >= 4 {
                        let sums = convolve::<4>(x, taps, weights, bias, width);
                        for (r, sums) in sums.iter().enumerate() {
                            let at = row + r * width + v;
                            activate(sums, &x[at..at + 16], &mut y[at..at + 16], scale)
                        }
                        i += 4
                    } else {
                        let [sums] = convolve::<1>(x, taps, weights, bias, width);
                        let at = row + v;
                        activate(&sums, &x[at..at + 16], &mut y[at..at + 16], scale);
                        i += 1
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
