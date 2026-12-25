# Layout engine ของ Pim

Swift เรียก Rust ผ่าน [RustBridge](../Sources/TypingAssistantCore/RustBridge.swift) และ [C ABI](../Sources/CTypingAssistantRust/include/TypingAssistantRust.h).
ทั้ง Manual และ Auto ใช้ engine เดียวกัน.

## ขอบเขต implementation

| ส่วน | ส่วนที่รับผิดชอบ |
| --- | --- |
| Typing run และ Layout conversion | Rust รวมการ reset, mixed-language guard และ Selection literals |
| Word span กับ Auto | Rust รวม Thai tail cut, phrase walk, Space/prefix guards และ UTF-16 ranges |
| Character language model | Rust อ่าน TALM v3, Kneser-Ney backoff, length conditioning และ case priors |
| Physical-key mapping กับ input source | Carbon adapter ส่ง mapping จาก layouts ที่ติดตั้งให้ Rust |
| UI, Settings, Command session | SwiftUI/AppKit และ Swift |
| Replacement, Undo, Retype, Accessibility | Swift adapters พร้อม readback และ Text origin guards |
| Smart Fix | Swift ใช้ langslip ผ่าน JavaScriptCore และตรวจการแปลงกับผังแป้นจริง |
| Translate และ Rewrite | Apple บนเครื่องหรือโมเดลเสริมผ่าน llama.cpp |

Cargo workspace อยู่ที่ root.
Layout engine ปัจจุบันไม่ใช้ third-party crate ส่วน engine ใหม่ด้านล่างใช้ `regex`.
`scripts/build-rust.sh` สร้าง static library ใน `.build/rust/lib/` ก่อน SwiftPM link เข้า executable.
ผู้ใช้แอปสำเร็จรูปไม่ต้องติดตั้ง Rust เพิ่ม.
source identity รวม Cargo files และ Rust source เพื่อแสดง dirty build เมื่อ engine ต่างจาก commit.
เหตุผลและสถานะการเลือก hybrid architecture อยู่ใน [ADR 0010](adr/0010-rust-layout-engine-with-native-macos-adapters.md).

ใช้ `TA_REQUIRE_MODELS=1 sh scripts/test.sh` เพื่อตรวจโมเดลจริงและการเชื่อมต่อกับ Swift.

## Engine ใหม่ของ Auto และ Suggest (ทดลอง)

ยังไม่มีส่วนใดของแอปเรียกใช้ engine นี้ และเงื่อนไขของข้อมูลฝึกบางชุดยังไม่ได้ข้อสรุป.

| ส่วน | ที่อยู่ |
| --- | --- |
| Engine | [rust/layout-engine](../rust/layout-engine/src/lib.rs) |
| ตัวตัดคำไทยของ ICU 79.1 | [rust/thaibreak](../rust/thaibreak/README.md) |
| `regex` กับ crate ที่มันใช้ | `rust/vendor` ซึ่ง `.cargo/config.toml` ชี้ไว้ จึง build ได้โดยไม่ต่อเครือข่าย |
| ข้อมูลและใบอนุญาต | `Resources/LayoutEngine/engine.bin` กับ `NOTICE.txt` |
| C ABI | [TypingAssistantLayoutEngine.h](../Sources/CTypingAssistantRust/include/TypingAssistantLayoutEngine.h) |
| Swift | [LayoutEngine](../Sources/TypingAssistantCore/LayoutEngine.swift) |
| ประวัติปุ่มที่พิมพ์ ในหน่วยความจำเท่านั้น ยังปิดอยู่ | [KeyHistory](../Sources/TypingAssistantCore/KeyHistory.swift) |

ตำแหน่งทุกค่าที่ผ่าน C ABI และ Swift นับเป็น UTF-16 units.
ถ้า `engine.bin` หาย เสีย หรือเป็นของ engine รุ่นอื่น จะไม่มี engine ใหม่ และส่วนอื่นของ Pim ทำงานตามเดิม.

เมื่อเปลี่ยนรุ่น engine ให้เปลี่ยนสี่อย่างนี้พร้อมกัน:

1. source ใน `rust/layout-engine/src`
2. `GENERATION` ใน `rust/layout-engine/src/pack.rs` และใน `scripts/build-layout-engine-data.py` ซึ่งมีขนาดของ network ด้วย
3. `engine.bin` ที่สร้างด้วย `scripts/build-layout-engine-data.py`
4. คำตอบที่บันทึกจาก engine ต้นแบบใน `Tests/TypingAssistantCoreTests/Fixtures/layout-engine.tsv`
