//! Reader and scorer for the existing TALM v3 modified Kneser-Ney resources.
use std::collections::HashMap;

#[derive(Debug)]
pub struct CharacterModel {
    uniform: f32,
    ids: HashMap<char, u8>,
    folds_case: bool,
    unknown: u8,
    lengths: Vec<f32>,
    shapes: Vec<f32>,
    tables: Vec<Table>,
}

#[derive(Debug)]
struct Table {
    probabilities: Lookup,
    backoffs: Lookup,
}

#[derive(Debug)]
struct Lookup {
    keys: Vec<u32>,
    values: Vec<f32>,
}

impl Lookup {
    fn get(&self, key: u32) -> Option<f32> {
        let index = self.keys.binary_search(&key).ok()?;
        Some(self.values[index])
    }
}

pub struct Scores {
    pub letters: Vec<f64>,
    pub ends: Vec<f64>,
}

struct Reader<'a> {
    bytes: &'a [u8],
    offset: usize,
}

impl Reader<'_> {
    fn u32(&mut self) -> Option<u32> {
        let end = self.offset.checked_add(4)?;
        let value = u32::from_le_bytes(self.bytes.get(self.offset..end)?.try_into().ok()?);
        self.offset = end;
        Some(value)
    }

    fn integers(&mut self, count: usize) -> Option<Vec<u32>> {
        // Check against remaining bytes before allocating, including attacker-controlled counts.
        if count > self.bytes.len().saturating_sub(self.offset) / 4 {
            return None;
        }
        (0..count).map(|_| self.u32()).collect()
    }

    fn floats(&mut self, count: usize) -> Option<Vec<f32>> {
        let values: Vec<_> = self
            .integers(count)?
            .into_iter()
            .map(f32::from_bits)
            .collect();
        values.iter().all(|x| x.is_finite()).then_some(values)
    }

    fn lookup(&mut self) -> Option<Lookup> {
        let count = self.u32()? as usize;
        let keys = self.integers(count)?;
        if !keys.windows(2).all(|pair| pair[0] < pair[1]) {
            return None;
        }
        Some(Lookup {
            keys,
            values: self.floats(count)?,
        })
    }
}

impl CharacterModel {
    pub fn parse(data: &[u8]) -> Option<Self> {
        if data.get(..4)? != b"TALM" {
            return None;
        }
        let mut r = Reader {
            bytes: data,
            offset: 4,
        };
        let version = r.u32()?;
        let order = r.u32()? as usize;
        let alphabet_count = r.u32()? as usize;
        let folds_case = r.u32()?;
        if version != 3 || !(1..=4).contains(&order) || alphabet_count >= 254 || folds_case > 1 {
            return None;
        }
        let uniform = r.floats(1)?[0];
        let mut ids = HashMap::new();
        for (index, scalar) in r.integers(alphabet_count)?.into_iter().enumerate() {
            if ids
                .insert(char::from_u32(scalar)?, (index + 1) as u8)
                .is_some()
            {
                return None;
            }
        }
        let length_count = r.u32()? as usize;
        if length_count == 0 {
            return None;
        }
        let lengths = r.floats(length_count)?;
        let shape_count = r.u32()? as usize;
        if shape_count != 0 && shape_count != 4 {
            return None;
        }
        let shapes = r.floats(shape_count)?;
        let mut tables = Vec::with_capacity(order);
        for _ in 0..order {
            tables.push(Table {
                probabilities: r.lookup()?,
                backoffs: r.lookup()?,
            });
        }
        if r.offset != data.len() {
            return None;
        }
        Some(Self {
            uniform,
            ids,
            folds_case: folds_case == 1,
            unknown: (alphabet_count + 1) as u8,
            lengths,
            shapes,
            tables,
        })
    }

    pub fn scores(&self, word: &[char], every_end: bool) -> Scores {
        let mut result = Scores {
            letters: Vec::with_capacity(word.len()),
            ends: Vec::with_capacity(if every_end { word.len() + 1 } else { 1 }),
        };
        let mut history = 0;
        let history_mask = mask(self.tables.len() - 1);
        for &scalar in word {
            if every_end {
                result.ends.push(self.probability(0, history) as f64);
            }
            let folded = if self.folds_case {
                scalar.to_ascii_lowercase()
            } else {
                scalar
            };
            let symbol = self.ids.get(&folded).copied().unwrap_or(self.unknown);
            result
                .letters
                .push(self.probability(symbol, history) as f64);
            history = ((history << 8) | symbol as u32) & history_mask;
        }
        result.ends.push(self.probability(0, history) as f64);
        result
    }

    pub fn score(&self, word: &[char]) -> f64 {
        let result = self.scores(word, false);
        result.letters.iter().sum::<f64>() + result.ends[0] - self.length_probability(word.len())
            + self.shape_probability(word)
    }

    pub fn length_probability(&self, count: usize) -> f64 {
        self.lengths[count.min(self.lengths.len()).saturating_sub(1)] as f64
    }

    fn shape_probability(&self, word: &[char]) -> f64 {
        if self.shapes.is_empty() {
            0.0
        } else {
            self.shapes[shape(word)] as f64
        }
    }

    fn probability(&self, symbol: u8, history: u32) -> f32 {
        // Keep Float32 addition order identical to Swift before widening to Float64.
        let mut backoff = 0.0f32;
        for (index, table) in self.tables.iter().enumerate().rev() {
            let context = history & mask(index);
            let key = (context << 8) | symbol as u32;
            if let Some(probability) = table.probabilities.get(key) {
                return backoff + probability;
            }
            if let Some(fallback) = table.backoffs.get(context) {
                backoff += fallback;
            }
        }
        backoff + self.uniform
    }
}

fn mask(symbols: usize) -> u32 {
    ((1u64 << (8 * symbols)) - 1) as u32
}

pub fn shape(word: &[char]) -> usize {
    let mut letters = 0;
    let mut capitals = 0;
    let mut first_is_capital = false;
    for &c in word {
        if !c.is_ascii_alphabetic() {
            continue;
        }
        if letters == 0 {
            first_is_capital = c.is_ascii_uppercase();
        }
        letters += 1;
        capitals += usize::from(c.is_ascii_uppercase());
    }
    if capitals == 0 {
        0
    } else if capitals == 1 && first_is_capital {
        1
    } else if capitals == letters {
        2
    } else {
        3
    }
}
