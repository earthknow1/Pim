# ตรวจความเสถียรของ Layout conversion

ทำให้อาการเกิดซ้ำและตรวจทั้งกรณีเดิมกับกรณีข้างเคียงตาม [ขั้นตอนทดสอบของ repo](../../AGENTS.md).
รายงานผล adapter แยกจากผลในแอปปลายทางจริง.

## เงื่อนไขที่ต้องผ่าน

- เปลี่ยนข้อความเฉพาะ range ที่ตรวจได้ในช่องเดิม และไม่เขียนซ้ำเมื่อคำสั่งก่อนหน้ายืนยันผลไม่ได้.
- Focus, selection, caret หรือเนื้อหาที่เปลี่ยนระหว่างเตรียมคำสั่งต้องทำให้ผลเก่าหมดอายุ.
- เมื่อผลเขียนยังไม่แน่ชัด ให้แจ้งตามจริง ไม่สร้าง Undo และไม่เปลี่ยนวิธีเขียนทั้งแอป.
- ห้ามแก้ช่องรหัสผ่าน และตรวจเงื่อนไข Retype ใน terminal ตาม [ADR 0017](../adr/0017-automatic-retype-and-app-settings.md) แยกจากการเขียนที่ตรวจผลได้.
- รักษาข้อความก่อนและหลังช่วงที่แก้ รวมสระและวรรณยุกต์ไทย, emoji, บรรทัดใหม่ และ caret ที่อยู่กลางบรรทัด.

## แยกสิ่งที่ทดสอบได้

| ช่อง | ทางที่ต้องพิสูจน์ | เกณฑ์ |
| --- | --- | --- |
| TextEdit | Manual, Auto, Selection, แก้ก่อน caret, Undo | อ่าน text และ selection กลับได้ตรง fixture |
| Chrome และ Codex | editable fixture กับ composer ทดสอบคนละรายการ | ไม่มีการแก้ช่องอื่นเมื่อสลับ focus และไม่ส่งข้อความ |
| ช่องข้อความบนเว็บและ editor แบบ custom | ลองแก้ตรงเมื่อยืนยัน range ได้ และตรวจ Selection Clipboard Fallback แยก | ไม่มีการเขียนผิดช่องเมื่อ AX ไม่ครบหรือ focus เปลี่ยน |
| Chat composer | ทดสอบแยกจาก editor ของแอปนั้น | ไม่แก้ไฟล์ด้านหลังและไม่ส่งข้อความโดยไม่ได้กดเอง |
| Terminal และ TUI | ทดสอบช่องที่อนุญาตให้วางข้อความด้วยมือ | ไม่เขียนไปยังบรรทัดคำสั่งที่ยืนยันไม่ได้ และไม่ส่ง Enter |

ใช้ข้อความสมมติเท่านั้น และไม่ทดสอบบน draft หรือเอกสารของผู้ใช้.
ใช้ `scripts/native-smoke.swift` ตาม [ขั้นตอนตรวจ native](../reference.md#build-และตรวจสอบ) สำหรับแอปที่มี mode อยู่แล้ว.
Terminal และ chat composer ยังต้องมี fixture ของตัวเอง อย่าใช้ผล TextEdit แทน.
การติดตั้งหรือเปิด build ทดสอบต้องไม่ทำให้ Pim สอง instance ใช้ global event tap พร้อมกัน.

## วัดความหน่วงแยกจากความถูกต้อง

เทียบ baseline กับ candidate ด้วย build identity, app version, layout และ preferences เดียวกัน.
วัดขณะปิด Settings และแยกเวลาคีย์ถึงช่องพิมพ์, เวลา hotkey ถึงผลที่อ่านกลับได้ และเวลา debounce ของ Auto.
เก็บ p50 และ p95 แยก cold/warm พร้อมจำนวนคีย์ตก, เขียนผิดช่อง และ Undo ที่ล้ม.
เก็บเฉพาะผลรวมและเวลา ไม่เก็บข้อความจริงที่ผู้ใช้พิมพ์.

## ผลตรวจวันที่ 21 พฤศจิกายน 2026

ฐานเปรียบเทียบคือ build 103 จาก `3945048` และ candidate เป็น source ที่ยังไม่ได้ติดตั้ง.
ทำให้เคส readback ช้าและเคสที่ผลไม่ยืนยันแต่จำวิธีเขียนใหม่ล้มก่อนแก้ แล้วตรวจผ่านหลังแก้.
ผ่าน 17 เคสของ AX replacement และ 6 เคสของ Convert Copied Text รวมการแย่ง clipboard กับวิธี Standard.
ชุด Swift รวม 207 tests ยังไม่เขียว: 15 tests รายงาน 53 issues ซึ่งเป็นชื่อทดสอบและจำนวน issues เดียวกับเมื่อรัน 15 เคสนั้นบน baseline ในสภาพแวดล้อมเดียวกัน.
Rust core 21 tests และ parity ของโมเดลจริงผ่าน.
ยังไม่ได้รัน native smoke กับแอปที่ติดตั้งหรือวัด latency ก่อนและหลังในช่องพิมพ์จริง.

## วัดคีย์ถึงข้อความใน TextEdit

ใช้ `scripts/native-key-latency.swift --run-synthetic` เฉพาะช่วงที่ผู้ใช้อนุญาตและไม่พิมพ์บน Mac.
เตรียมไฟล์ `.scratch/native-key-latency.txt` แบบ plain text ที่มี `TA_LATENCY_FIXTURE:` เพียงอย่างเดียวโดยไม่มีบรรทัดใหม่ จากนั้นเปิดใน TextEdit, เลือก ABC และวาง caret ท้ายบรรทัด.
รันตัวทดสอบจาก process ที่มี Accessibility และ Event Posting อยู่แล้วโดยไม่เปลี่ยน focus ระหว่างเริ่ม; ตัวทดสอบจะหยุดก่อนส่งคีย์ถ้า window, path, เนื้อหา หรือ caret ไม่ตรง.
รัน baseline และ candidate ด้วย fixture ที่คืนเนื้อหาเดิมและโหมดเดียวกันทุกครั้ง.
ผลคือเวลาจาก synthetic key post ถึง AX readback ไม่ใช่เวลาจน pixel บนจอเปลี่ยนหรือความหน่วงของคีย์บอร์ดจริง.
ตัวทดสอบแยกคีย์แรกจาก p50/p95 ของ 29 คีย์ต่อมาและไม่บันทึกเนื้อหาของหน้าต่างจริง.

## ผลตรวจรอบติดตั้งบน Mac

- ชุด Swift หลังแยก Clipboard จำลองออกจาก AppKit และเพิ่ม fast path ของ Suggest รัน 211 tests ไม่พบ failure; มี opt-in checks 2 รายการที่ไม่ได้เปิด.
- Fixture คีย์ 7 ตัวใน Suggest ลดการอ่าน context แบบรอผลใน callback จาก 7 ครั้งเหลือ 1 ครั้ง; ยังไม่ใช่ผลวัดเวลาบนแอปจริง.
- TextEdit จริงผ่าน `layout` และ `selection` ทั้ง build ฐาน `3945048` กับ candidate `3945048-dirty.8f17799`; ตรวจทั้งข้อความก่อน caret, Selection และ Undo ตามโหมดที่รัน.
- ติดตั้ง candidate ที่ทดสอบและตรวจ signature ตรงกันหลังเจ้าของอนุญาต แล้วตรวจ Accessibility กับ event tap ผ่านโดยไม่เปลี่ยนสิทธิ์.
- ยืนยันไฟล์สำรองของ build เดิมด้วยการแตก archive และเทียบ bundle ก่อนติดตั้ง.
- Chrome รอบแรกหยุดก่อนส่งคีย์เนื่องจากชื่อหน้าต่างไม่ตรง fixture; ผลนี้ไม่นับเป็น product failure หรือ native pass.

## Codex Field indicator และ Layout conversion

สถานะ: ผู้ใช้พบทั้งไอคอนไม่เขียวและแปลงไม่ได้ในการพิมพ์จริงบนเครื่องของตน แต่ยังไม่ยืนยันสาเหตุในช่องเดิม.
ทดสอบด้วย signed build 103 (`3945048-dirty.8f17799`) ในโหมด Suggest และ Clipboard-free.
ใช้เฉพาะ composer ทดสอบที่ว่าง ไม่ส่งข้อความ ไม่อ่าน draft เดิม และไม่เปลี่ยน Settings.

| การตรวจ | สิ่งที่พบ | สิ่งที่ยังสรุปไม่ได้ |
| --- | --- | --- |
| Computer Use ส่ง Shift+Backspace ใน Codex | เลือก `wmp` ทั้งคำแล้วถูกลบ; วาง caret ท้ายคำแล้วเหลือ `wm` | ยังไม่ทราบว่าคีย์จำลองถึง global event tap พร้อม modifier หรือไม่ และไม่ได้ตรวจ Undo |
| Computer Use ใช้ Raise และคลิกช่องทดสอบ | ช่องว่าง `Do anything` มี focus ภายใน Codex แต่ macOS ไม่ได้รายงานว่า Codex เป็นแอปหน้าสุด | ไม่ใช่การสังเกตสถานะ Field indicator ใน Codex ขณะเป็นแอปหน้าสุด |
| Native Accessibility metadata แบบอ่านอย่างเดียว | ช่องทดสอบเป็น `AXTextArea`, enabled, มี `AXSelectedTextRange`; ทั้ง `AXSelectedText` และ `AXSelectedTextRange` ประกาศว่า settable และโฆษณา `AXStringForRange` กับ `AXReplaceRangeWithText` | การประกาศว่ารองรับไม่ใช่หลักฐานว่าเขียนสำเร็จ และไม่รับรอง composer อื่นหรือหน้าต่างที่ผู้ใช้พบอาการ |

ผลคีย์จำลองรอบนี้ยังแยกการดักปุ่มลัด การตรวจ AX และ Field indicator ไม่ได้.
มีประวัติว่า Computer Use ไม่ถึง event tap ใน TextEdit แม้ tap ทำงาน ดู [หลักฐานเดิม](../rust-migration.md).

เมื่อทำซ้ำอีกครั้ง ให้ยืนยัน foreground PID และช่องทดสอบว่างก่อน.
ถ้าคีย์จริงลบ ให้เทียบกับคีย์เดียวกันใน TextEdit และแยกการจับคีย์ออกจากการตรวจ AX.
ถ้าคีย์ถูกดักแต่ข้อความไม่เปลี่ยน ให้เก็บสถานะที่คำสั่งแจ้งและผลตรวจ capability/readback โดยไม่เก็บข้อความจริง.
ถ้าแปลงได้แต่จุดสถานะยังเทาหลังรอการตรวจซ้ำ ให้ไล่เฉพาะเส้นทาง Field indicator.
