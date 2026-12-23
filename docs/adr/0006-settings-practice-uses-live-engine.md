---
status: retired
---

# ให้ช่องลองพิมพ์ใน Settings ใช้ engine จริง

Earth ต้องการลองคำสั่งกับ engine จริงภายใน Settings ของ Typing Assistant โดยไม่ต้องเปิดแอปอื่น.
การให้แอปทำงานกับหน้าต่างของตัวเองต้องไม่แปลงช่องอื่นของแอปโดยไม่ตั้งใจ ต้องคงขอบเขตข้อมูลตาม [ADR 0001](0001-separate-layout-and-ai-text-boundaries.md) และต้องใช้ได้กับ Earth ที่ตั้งวิธีมาตรฐาน (Compatibility) เป็นวิธีเขียนผลหลัก.
Spike วันที่ 2026-09-15 ยืนยันว่า Accessibility กับหน้าต่างของตัวเองทำงานได้ทั้งบน main thread และใน event tap ตามหัวข้อ "ผลตรวจความเป็นไปได้ของช่องลองพิมพ์" ใน [spec](../../.scratch/typing-assistant/spec.md).

จึงให้ช่องลองพิมพ์ใน Settings ของ Typing Assistant เป็น Text origin ของ engine จริง โดยตัดสินเมื่อ 2026-09-15.
เมื่อ Typing Assistant อยู่หน้า คำสั่งที่ทำกับช่องและ Typing capture ทำงานเฉพาะเมื่อช่องลองพิมพ์เป็น first responder ที่แก้ไขได้ของ Settings window ที่เป็น key window.
ในกรณีอื่นปุ่มลัดเหล่านั้นผ่านไปเป็นคีย์ปกติ และไม่แปลงช่องอื่นของแอปเอง.
gate นี้อยู่ใน `AppDelegate` และใช้ Accessibility transport เดิมผ่าน `AccessibilityText` กับ `CommandController` ตัวเดียวกับที่ใช้กับแอปอื่น.
หน้าต่างของแอปเองไม่ใช้วิธีมาตรฐาน โดยใช้วิธี `keyboard` ("พิมพ์แทนทีละอักขระ (ทดลอง)") เมื่อผู้ใช้เลือกวิธีนั้นเป็นวิธีหลัก และใช้ Clipboard-free replacement ในกรณีอื่น.
การเลือกวิธีนี้ไม่บันทึกเป็น Per-app write method ตาม [ADR 0004](0004-default-to-clipboard-free-replacement.md) เพราะไม่ได้มาจากคำตอบของผู้ใช้.
การ์ดของช่องลองพิมพ์บอกชื่อวิธีที่ใช้จริง และเมื่อต่างจากวิธีหลักจะบอกความต่างนั้นพร้อมแนะนำให้ลองวิธีมาตรฐานใน TextEdit.

ทางนี้ใช้โค้ดตรวจ แปลง Undo และ AI ชุดเดียวกับแอปอื่น พร้อม readback และตำแหน่ง Notice แบบเดียวกัน โดยไม่ต้องเพิ่มการรอแบบ asynchronous ใน `CompatibilityController`.
วิธีมาตรฐานเลือก Selection ในหน้าต่างของตัวเองไม่ได้ เพราะคีย์ที่ส่งถึงตัวเองค้างในคิวระหว่างที่ `CompatibilityController` รอบน main thread และเส้นทาง Selection ของวิธีมาตรฐานยังไม่น่าเชื่อถือระหว่างที่บั๊ก ⌘C ยังไม่ได้แก้.
การใช้วิธีอื่นแทนโดยบอกชื่อไว้จึงให้ Earth ลองคำสั่งจริงได้.
`CommandController` ตัวเดียวรักษาความหมายของ Undo ใน glossary เพราะ Replacement ล่าสุดมีบันทึกเดียว.

ทางเลือกที่ไม่ใช้คือ `RoutingTextAccess` ที่สลับระหว่าง Accessibility กับ `PracticeTextAccess` ในแอปภายใต้ `CommandController` ตัวเดียว.
Spike check 6 พิสูจน์ว่าทางนี้ใช้ได้ แต่ไม่เลือกเพราะ check 1 ถึง 4 ผ่าน และทางนี้ต้อง route ทุกจุดที่ใช้ field กับ callback เพิ่ม ขณะที่ readback และตำแหน่ง Notice จะมาจาก AppKit แทน Accessibility.
Helper process ทำให้ช่องเป็นแอปอื่นจริง แต่ไม่อยู่ใน Settings และต้องมี bundle ที่ sign แยกอีกตัว.
Sandbox ที่ใช้เฉพาะ Core ให้ผลแน่นอน แต่ Earth ปฏิเสธ.
`CommandController` ตัวที่สองแยกบันทึก Undo ของ Replacement ล่าสุด.
การลองวิธีมาตรฐานใน Settings ด้วย Compatibility แบบ asynchronous ต้องเพิ่มการรอใน `CompatibilityController` และการลองเฉพาะ Selection ติดบั๊ก ⌘C.
การแสดง banner เฉพาะผู้ใช้วิธีมาตรฐานไม่ให้สิ่งที่ลองได้จริง.

ผลที่ตามมาคือช่อง Rewrite default และช่องค้นหาใน sidebar ไม่เป็นเป้าหมายของการแปลงอีก และรับปุ่มลัดเป็นคีย์ปกติ.
ผู้ใช้วิธีมาตรฐานลองความหมายของการแปลงใน Settings และลอง transport ของวิธีมาตรฐานในแอปอื่น.
การแก้ `AppDelegate`, `InputMonitor`, `AccessibilityText` และ `CompatibilityController` ในอนาคตต้องคงกฎของหน้าต่างตัวเองนี้.
Accessibility permission ใน `CONTEXT.md` ครอบคลุมช่องลองพิมพ์ด้วย.
เมื่อแก้บั๊ก ⌘C ที่ทำให้ focus เปลี่ยนแล้ว ให้พิจารณาการลอง Selection ด้วยวิธีมาตรฐานใน Settings อีกครั้ง.

[ADR 0007](0007-isolate-practice-detection-mode.md) แยกโหมดตรวจการพิมพ์ของ Practice field ออกจากโหมด global โดยคง engine, Undo record และ Accessibility transport ตามการตัดสินนี้.
