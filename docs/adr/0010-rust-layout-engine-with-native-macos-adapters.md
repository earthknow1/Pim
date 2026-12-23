---
status: accepted
---

# ย้าย Layout engine ไป Rust โดยคง native macOS adapters

เส้นทาง Ollama ที่กล่าวถึงด้านล่างเป็นสถานะขณะเสนอการย้าย Layout engine.
[ADR 0011](0011-translate-with-apple-on-device.md) เปลี่ยนคำสั่งแปลเป็น Apple Translation โดยคงขอบเขต Rust engine กับ macOS adapters ใน Swift.

คำขอของ Earth คือย้ายโปรเจกต์ Typing Assistant ไป Rust.
implementation ใน branch นี้เลือกย้ายส่วนประมวลผลข้อความของ Layout conversion ก่อน โดยให้ SwiftUI/AppKit, Carbon, Accessibility และ local AI lifecycle ใช้เส้นทางเดิม.
วันที่ 2026-10-30 Earth ยืนยันให้นำรุ่น Rust ที่ใช้อยู่ขึ้น `main` โดยคง SwiftUI/AppKit กับ macOS adapters และใช้ Apple Translation ตาม ADR 0011.
รายละเอียด Ollama ในบันทึกเดิมด้านล่างเป็นประวัติก่อนเปลี่ยนช่องทางแปล.

Rust รับ Typing run และข้อความที่อ่านมาแล้วพร้อม physical-key mappings จาก Carbon โดยไม่มี API อ่านแอปภายนอก เขียน clipboard บันทึกข้อความ หรือส่ง network.
Rust ดูแลการแปลง Selection, การคง literals, การเลือก Word span, character language-model scoring, การตัดหางภาษาไทย และการเดินย้อนช่วงที่ผิดแป้น.
โมเดลยังใช้ไฟล์ TALM version 3 และ dictionary เดิม พร้อม threshold Auto 3, Suggest 2 และ cut penalty 1.

C ABI ใช้ UTF-8 สำหรับข้อความ และ UTF-16 units สำหรับ range เพื่อให้ตรงกับ macOS Accessibility.
input buffers เป็นข้อมูลยืมระหว่างหนึ่ง call และผลข้อความมีเจ้าของเป็น Rust จน Swift copy แล้วเรียก `ta_bytes_free` ครั้งเดียว.
Engine handle เก็บเฉพาะโมเดลกับ dictionary ที่อ่านได้พร้อมกัน และถูกคืนเมื่อเจ้าของหมดอายุ.
Rust panic ถูกกั้นก่อนข้าม C ABI และข้อมูลหรือโมเดลที่อ่านไม่ได้ไม่ให้สิทธิ์ Auto/Suggest แก้ข้อความ.
Manual ยังคงแปลงตาม physical-key mapping ได้เมื่อไม่มีโมเดล.

Swift คง `TextAccess`, Text origin guards, Replacement readback, cancellation, Undo, per-app keyboard language, Retype และ Ollama child process.
Foundation ยังคงดูแล composed-character boundaries ในเส้นทาง keyboard replacement เพื่อใช้กติกา Unicode เดียวกับ macOS.
Swift bridge ส่ง whitespace และ control characters ตามการจำแนกของ Foundation เป็น separator ให้ Typing run เพื่อคงพฤติกรรมเมื่อ OS เพิ่ม Unicode format controls.
ADR 0001, 0002, 0006, 0007, 0008 และ 0009 ยังคงกำหนดขอบเขตข้อมูลและพฤติกรรมเดิม.

เพิ่ม Cargo build เข้า app/test scripts และเพิ่ม Rust inputs ใน source identity เพื่อไม่ให้ build จาก Rust ที่แก้แล้วแสดง hash สะอาดของ commit เก่า.
SwiftPM link static library จึงไม่มี Rust runtime หรือ shared library ที่ผู้ใช้ต้องติดตั้งเพิ่ม.
การย้าย Command session, local AI runtime และ UI ทั้งหมดเป็น Rust ยังอยู่นอก implementation ใน branch นี้.
