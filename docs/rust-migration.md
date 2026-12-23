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

Cargo project อยู่ที่ root และไม่เพิ่ม third-party crate.
`scripts/build-rust.sh` สร้าง static library ใน `.build/rust/lib/` ก่อน SwiftPM link เข้า executable.
ผู้ใช้แอปสำเร็จรูปไม่ต้องติดตั้ง Rust เพิ่ม.
source identity รวม Cargo files และ Rust source เพื่อแสดง dirty build เมื่อ engine ต่างจาก commit.
เหตุผลและสถานะการเลือก hybrid architecture อยู่ใน [ADR 0010](adr/0010-rust-layout-engine-with-native-macos-adapters.md).

ใช้ `TA_REQUIRE_MODELS=1 sh scripts/test.sh` เพื่อตรวจโมเดลจริงและการเชื่อมต่อกับ Swift.
