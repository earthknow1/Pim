use thaibreak::{word_break_list, word_breaks};

fn units(s: &str) -> Vec<u16> {
    s.encode_utf16().collect()
}

fn pieces(s: &str) -> String {
    let text = units(s);
    let mut start = 0;
    let mut out = Vec::new();
    word_breaks(&text, |end| {
        out.push(String::from_utf16(&text[start..end]).unwrap());
        start = end;
    });
    out.join("|")
}

#[test]
fn readable_cases() {
    for wanted in [
        "",
        "สวัสดี|ครับ",
        "ราคา100บาท",
        "ต่างๆ| |ใน|กรุงเทพฯ",
        "the| |word| |ไทย",
    ] {
        let text = wanted.replace('|', "");
        assert_eq!(pieces(&text), wanted);
    }
}

/// Boundaries written by Node 26.14.0 with ICU 79.1 (tools/gen-golden.mjs).
#[test]
fn golden() {
    let mut rows = 0;
    for line in include_str!("golden.txt").lines() {
        let mut parts = line.split(' ');
        let mut numbers = |radix| -> Vec<u32> {
            let list = parts.next().unwrap().split(',').filter(|n| !n.is_empty());
            list.map(|n| u32::from_str_radix(n, radix).unwrap())
                .collect()
        };
        let text: Vec<u16> = numbers(16).iter().map(|&n| n as u16).collect();
        let wanted: Vec<usize> = numbers(10).iter().map(|&n| n as usize).collect();
        let mut got = Vec::new();
        let info = word_breaks(&text, |end| got.push(end));
        if !info.other_dictionary {
            assert_eq!(got, wanted, "{line}");
        }
        // A missing dictionary only ever leaves boundaries out.
        assert!(got.iter().all(|end| wanted.contains(end)), "{line}");
        rows += 1;
    }
    assert!(rows > 1500);
}

/// Any units at all: boundaries ascend, end at the end, and never fall inside a surrogate pair.
#[test]
fn any_input() {
    let mut state = 1_u64;
    let mut random = move |n: u64| {
        state ^= state << 13;
        state ^= state >> 7;
        state ^= state << 17;
        state % n
    };
    for _ in 0..200_000 {
        let text: Vec<u16> = (0..random(24))
            .map(|_| match random(6) {
                0 => random(0x10000) as u16,
                1 => 0xd800 + random(0x800) as u16,
                2 => random(0x80) as u16,
                _ => 0x0e00 + random(0x80) as u16,
            })
            .collect();
        let breaks = word_break_list(&text);
        assert_eq!(breaks.last().copied().unwrap_or(0), text.len());
        assert!(breaks.windows(2).all(|w| w[0] < w[1]));
        for &end in breaks.iter().filter(|&&end| end < text.len()) {
            assert!(text[end - 1] & 0xfc00 != 0xd800 || text[end] & 0xfc00 != 0xdc00);
        }
    }
}

/// Time grows with the length, not with its square, on the worst runs we know of.
#[test]
fn long_runs() {
    let lao = "ລາວ";
    for piece in [
        "ก",
        "ๆ",
        "ฯ",
        "เ",
        "่",
        "กก",
        "มากก",
        "ตากลม",
        "a",
        "a.",
        "1,",
        "\u{301}",
        "a:\u{301}\u{301}",
        "😀",
        "👩\u{200d}",
        lao,
    ] {
        let text = units(&piece.repeat(200_000 / piece.encode_utf16().count()));
        assert_eq!(word_break_list(&text).last(), Some(&text.len()));
    }
}
