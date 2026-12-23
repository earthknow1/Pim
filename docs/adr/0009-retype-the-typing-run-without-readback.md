---
status: superseded by 0017
---

# พิมพ์ Typing run ใหม่ในแอปที่ไม่เปิดเผยตำแหน่งพิมพ์ โดยไม่ตรวจผล

> ดูกฎปัจจุบันเรื่องการใช้ Backspace และการตั้งค่ารายแอปใน [ADR 0017](0017-automatic-retype-and-app-settings.md).
> การกดปุ่มแก้ภาษาซ้ำเพื่อ Undo และ Redo ใช้ได้เฉพาะผลที่ตรวจสอบได้ตาม [ADR 0016](0016-repeat-verified-layout-corrections.md).

terminal เช่น WezTerm เปิดเผย focus เป็น `AXWindow` ที่ไม่มี `AXSelectedTextRange` แอปจึงอ่านตำแหน่งพิมพ์ Selection และช่วงต้นทางไม่ได้.
ทุกวิธีเขียนผลตาม [ADR 0008](0008-let-the-app-choose-the-write-method.md) ต้องอ่านอย่างน้อยหนึ่งอย่างในนั้น คำสั่งจึงจบที่สถานะ `noInsertionPoint` เสมอ.
[spec กู้การใช้งานจริง](../../.scratch/real-use-recovery/spec.md) เคยตัดเส้นทางที่ตรวจผลไม่ได้ออกจากขอบเขต และให้ Per-app keyboard language กันไว้ก่อน.
Earth พิมพ์ใน terminal เป็นหลักและสลับเป็น Thai เองระหว่างทาง การกันไว้ก่อนจึงไม่พอ และเมื่อ 2026-09-20 Earth เลือกให้แก้ย้อนหลังได้โดยรับข้อจำกัดด้านล่าง.

จึงเพิ่ม Retype ใน `RetypeController`.
Retype ลบ Typing run ด้วย Backspace ตามจำนวนอักขระ แล้วพิมพ์ผลที่แปลงแล้วด้วย key event ที่มี `KeyboardReplacement.eventMarker` และเลือกภาษาคีย์บอร์ดตรงข้าม.
spike เมื่อ 2026-09-20 ยืนยันว่า WezTerm รับ key event ทั้งสองแบบ.

Retype ตรวจผลไม่ได้ จึงขัดกับหลัก `replacementReadback` ที่ `TextAccess.replace` ใช้ และถูกจำกัดด้วยเงื่อนไขต่อไปนี้แทนการตรวจผล.

- ทำงานเฉพาะแอปที่ผู้ใช้เปิด "แก้ด้วย Backspace" ในแถวของแอปนั้นใต้ภาษาคีย์บอร์ดต่อแอป และค่าเริ่มต้นคือปิด เพราะในแอปที่ไม่ใช่ช่องข้อความ Backspace อาจลบรายการหรือย้อนหน้า.
- ทำงานเฉพาะเมื่อช่องได้สถานะ `noInsertionPoint` ช่องที่อ่านได้ในแอปเดียวกันยังใช้วิธีเขียนผลเดิม และ Suggest เสนอผลของ Retype เฉพาะในช่องแบบนี้.
- Undo และ AI command ในช่องแบบนี้ยังได้สถานะ `noInsertionPoint` ตามเดิม.
- ทำงานเมื่อผู้ใช้กดปุ่มหลักหรือรับคำแนะนำของ Suggest เท่านั้น ไม่ว่าอยู่โหมด Auto หรือ Suggest ส่วนการแก้เองของ Auto ไม่ใช้ Retype เพราะการลบที่ผู้ใช้ไม่ได้สั่งและตรวจไม่ได้ทำให้เสียข้อความโดยไม่รู้ตัว.
- ใช้เฉพาะ Typing run ที่จับได้ต่อเนื่องในแอปหน้าสุดเดิม ปุ่มลบ ปุ่มลูกศร Return การคลิก และการสลับแอปล้าง run ตามกติกาเดิมของ Typing capture และ run ถูกล้างทันทีที่ Retype เริ่มส่งปุ่ม.
- ใช้เฉพาะต้นทางที่ทุกอักขระเป็น Unicode scalar เดียว เพราะ terminal แต่ละตัวลบสระและวรรณยุกต์ไทยด้วย Backspace ไม่เท่ากัน ต้นทางภาษาไทยที่มีสระบนล่างหรือวรรณยุกต์จึงได้สถานะ `noInsertionPoint` ตามเดิม.
- รอให้ modifier ของปุ่มลัดถูกปล่อยก่อนส่ง Backspace และเลิกถ้า run เปลี่ยนระหว่างรอ.
- ไม่สร้าง Undo record และ Notice หลังแก้ไม่เสนอ Undo เพราะผลภาษาไทยลบด้วยการนับไม่ได้.
- Typing capture ทำงานเฉพาะโหมด Auto กับ Suggest ตามเดิม ใน Manual จึงไม่มี run ให้ Retype และปุ่มหลักได้สถานะ "ไม่มีอะไรให้แปลง".

หมายเหตุเพิ่มเติมจาก [ADR 0012](0012-unified-cascade-with-selection-clipboard-fallback.md): ตั้งแต่ Unified Cascade เป็นต้นไป ระบบถอดโหมด Suggest และขยายให้ Typing capture ทำงานในแอป terminal ที่เปิดใช้ Retype แม้ขณะอยู่โหมด Manual โดยทำงานเป็น Tier 4 เมื่อไม่มี Selection สำหรับ Selection Clipboard Fallback.

ผลที่ตามมาคือถ้า shell หรือโปรแกรมใน terminal แทรกหรือเติมข้อความเองหลังผู้ใช้พิมพ์ Backspace จะลบผิดตำแหน่งได้ และแอปไม่รู้.
ผู้ใช้รับความเสี่ยงนี้ต่อแอปด้วยการเปิดตัวเลือกเอง.
