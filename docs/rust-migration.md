# Layout engine ของ Pim

Swift เรียก Rust ผ่าน [RustBridge](../Sources/TypingAssistantCore/RustBridge.swift) และ [C ABI](../Sources/CTypingAssistantRust/include/TypingAssistantRust.h).
ส่วนนี้เป็น engine ของคำสั่ง Manual ส่วน Auto และ Suggest มี engine ของตัวเองตามหัวข้อด้านล่าง.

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
Layout engine ของคำสั่ง Manual ไม่ใช้ third-party crate ส่วน engine ของ Auto และ Suggest ด้านล่างใช้ `regex`.
`scripts/build-rust.sh` สร้าง static library ใน `.build/rust/lib/` ก่อน SwiftPM link เข้า executable.
ผู้ใช้แอปสำเร็จรูปไม่ต้องติดตั้ง Rust เพิ่ม.
source identity รวม Cargo files และ Rust source เพื่อแสดง dirty build เมื่อ engine ต่างจาก commit.
เหตุผลและสถานะการเลือก hybrid architecture อยู่ใน [ADR 0010](adr/0010-rust-layout-engine-with-native-macos-adapters.md).

ใช้ `TA_REQUIRE_MODELS=1 sh scripts/test.sh` เพื่อตรวจโมเดลจริงและการเชื่อมต่อกับ Swift.

## Engine ของ Auto และ Suggest

Auto, Suggest และ Pim Keyboard ใช้ engine นี้หาข้อความที่พิมพ์ผิดภาษาแป้น.
ข้อมูลของ engine สร้างจากข้อความเปิดทั้งหมด และเผยแพร่ภายใต้ CC BY-SA 4.0 ตามที่ [DATA-NOTICE.txt](../rust/layout-engine/DATA-NOTICE.txt) ระบุ.

| ส่วน | ที่อยู่ |
| --- | --- |
| Engine | [rust/layout-engine](../rust/layout-engine/src/lib.rs) |
| ตัวตัดคำไทยของ ICU 79.1 | [rust/thaibreak](../rust/thaibreak/README.md) |
| `regex` กับ crate ที่มันใช้ | `rust/vendor` ซึ่ง `.cargo/config.toml` ชี้ไว้ จึง build ได้โดยไม่ต่อเครือข่าย |
| ข้อมูลและใบอนุญาต | `Resources/LayoutEngine/engine.bin` กับ `NOTICE.txt` |
| C ABI | [TypingAssistantLayoutEngine.h](../Sources/CTypingAssistantRust/include/TypingAssistantLayoutEngine.h) |
| Swift | [LayoutEngine](../Sources/TypingAssistantCore/LayoutEngine.swift) |
| ประวัติปุ่มที่พิมพ์ ในหน่วยความจำเท่านั้น | [KeyHistory](../Sources/TypingAssistantCore/KeyHistory.swift) |

ตำแหน่งทุกค่าที่ผ่าน C ABI และ Swift นับเป็น UTF-16 units.
ถ้า `engine.bin` หาย เสีย หรือเป็นของ engine รุ่นอื่น จะไม่มี engine ใหม่ และส่วนอื่นของ Pim ทำงานตามเดิม.

เมื่อเปลี่ยนรุ่น engine ให้เปลี่ยนห้าอย่างนี้พร้อมกัน:

1. source ใน `rust/layout-engine/src`
2. `GENERATION` ใน `rust/layout-engine/src/pack.rs` และใน `scripts/build-layout-engine-data.py` ซึ่งมีขนาดของ network ด้วย
3. `engine.bin` ที่สร้างด้วย `scripts/build-layout-engine-data.py`
4. คำตอบที่บันทึกจาก engine ต้นแบบใน `Tests/TypingAssistantCoreTests/Fixtures/layout-engine.tsv`
5. เครดิตใน `rust/layout-engine/DATA-NOTICE.txt` และ SHA-256 ของไฟล์ใหม่ใน `CLEARED` ของ `scripts/check-repo.py` ซึ่งกันไม่ให้ push ข้อมูลที่ยังไม่ได้ตรวจสิทธิ์
