//! The engine's data file: everything that was trained or counted, in one file with its version.
//! `scripts/build-layout-engine-data.py` writes it. Integers are little-endian.
//!
//! `PIML`, format, generation (u32 each), FNV-1a of all that follows (u64),
//! then seven sections, each a u32 length and its bytes:
//! label, tables, lexicons, network, policy, delay, fusion.
use super::*;

/// The code in this crate belongs to exactly this generation of the data.
/// To move to another engine, replace the sources, the data file and this number together.
pub const GENERATION: u32 = 11;
const FORMAT: u32 = 3;
const HEADER: usize = 20;

pub type Counts = HashMap<Box<str>, f64>;

pub struct Pack<'a> {
    pub label: &'a str,
    pub tables: Tables,
    pub lexicons: &'a [u8],
    pub network: &'a [u8],
    pub policy: &'a [u8],
    pub delay: &'a [u8],
    pub fusion: &'a [u8],
}

/// Word counts, thresholds and key tables, all keyed by the text that the engine looks up.
#[derive(Default)]
pub struct Tables {
    pub before: Counts,
    pub after: Counts,
    pub pairs: Counts,
    pub strong: Counts,
    pub adjacent: Counts,
    pub borrowed: Counts,
    pub thresholds: HashMap<Box<str>, [f64; 9]>,
    pub standard: Vec<Box<str>>,
    /// English and Thai characters of the same keys, position by position.
    pub keys: [Vec<u16>; 2],
    /// The same for the network's input alphabet.
    pub network_keys: [Vec<u16>; 2],
}

/// Detects any single damaged byte and practically every other accident. It is no protection
/// against somebody who edits the file on purpose, the app's code signature is.
fn checksum(bytes: &[u8]) -> u64 {
    bytes.iter().fold(0xcbf2_9ce4_8422_2325, |hash, &byte| {
        (hash ^ u64::from(byte)).wrapping_mul(0x0100_0000_01b3)
    })
}

fn number(data: &[u8], at: usize) -> Option<u32> {
    let bytes = data.get(at..at.checked_add(4)?)?;
    Some(u32::from_le_bytes(bytes.try_into().ok()?))
}

impl<'a> Pack<'a> {
    pub fn read(data: &'a [u8]) -> Option<Self> {
        if data.get(..4)? != b"PIML"
            || number(data, 4)? != FORMAT
            || number(data, 8)? != GENERATION
            || u64::from_le_bytes(data.get(12..HEADER)?.try_into().ok()?)
                != checksum(data.get(HEADER..)?)
        {
            return None;
        }
        let mut rest = &data[HEADER..];
        let mut section = || {
            let size = number(rest, 0)? as usize;
            let bytes = rest.get(4..size.checked_add(4)?)?;
            rest = &rest[size + 4..];
            Some(bytes)
        };
        let pack = Self {
            label: std::str::from_utf8(section()?).ok()?,
            tables: Tables::read(std::str::from_utf8(section()?).ok()?)?,
            lexicons: section()?,
            network: section()?,
            policy: section()?,
            delay: section()?,
            fusion: section()?,
        };
        rest.is_empty().then_some(pack)
    }
}

impl Tables {
    /// Each table is a line `name<TAB>rows` followed by that many rows.
    fn read(text: &str) -> Option<Self> {
        let mut tables = Self::default();
        let mut lines = text.split_terminator('\n');
        while let Some(head) = lines.next() {
            let (name, rows) = head.split_once('\t')?;
            let mut rows = (0..rows.parse::<usize>().ok()?).map(|_| lines.next());
            match name {
                "before" => tables.before = counts(rows)?,
                "after" => tables.after = counts(rows)?,
                "pairs" => tables.pairs = counts(rows)?,
                "strong" => tables.strong = counts(rows)?,
                "adjacent" => tables.adjacent = counts(rows)?,
                "borrowed" => tables.borrowed = counts(rows)?,
                "standard" => {
                    tables.standard = rows.map(|row| row.map(Box::from)).collect::<Option<_>>()?
                }
                "keys" => tables.keys = [units(rows.next()??), units(rows.next()??)],
                "network_keys" => {
                    tables.network_keys = [units(rows.next()??), units(rows.next()??)]
                }
                "thresholds" => {
                    for row in rows {
                        let (family, values) = row?.split_once('\t')?;
                        let values: Vec<f64> = values
                            .split(' ')
                            .map(|value| value.parse().ok())
                            .collect::<Option<_>>()?;
                        tables
                            .thresholds
                            .insert(family.into(), values.try_into().ok()?);
                    }
                }
                _ => return None,
            }
        }
        let [en, th] = &tables.keys;
        let [net_en, net_th] = &tables.network_keys;
        (en.len() == th.len() && net_en.len() == net_th.len() && !en.is_empty()).then_some(tables)
    }
}

/// The keys stand in order. A row starts with one letter for the number of bytes that its key shares
/// with the key before it, `0` for none, and goes on with the rest of the key.
fn counts<'a>(rows: impl Iterator<Item = Option<&'a str>>) -> Option<Counts> {
    let mut before = String::new();
    rows.map(|row| {
        let (key, value) = row?.split_once('\t')?;
        let shared = usize::from(key.bytes().next()?.checked_sub(b'0')?);
        let key = format!("{}{}", before.get(..shared)?, key.get(1..)?);
        before.clone_from(&key);
        Some((key.into(), value.parse().ok()?))
    })
    .collect()
}
