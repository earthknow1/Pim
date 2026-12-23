---
status: accepted
---

# แยกข้อมูลของ Layout conversion ออกจาก AI command

[ADR 0015](0015-quick-actions-explicit-input.md) ขยายขอบเขต AI ให้รับข้อความที่ผู้ใช้ป้อนใน Quick Actions โดยยังแยกจาก Typing run.

การเลือก Selected model และคำสั่ง AI ที่กล่าวถึงด้านล่างเป็นประวัติของการตัดสินใจเดิม.
[ADR 0011](0011-translate-with-apple-on-device.md) เปลี่ยนเส้นทางแปลเป็น Apple Translation โดยคงขอบเขต Selection และ Typing run ของ ADR นี้.

ผู้ใช้อนุญาตให้จำ Typing run ล่าสุดชั่วคราวเพื่อทำ Layout conversion ตามโหมด Manual, Auto หรือ Suggest และให้แปลง Selection ได้ แต่กำหนดให้ AI command รับเฉพาะ Selection เมื่อผู้ใช้สั่ง.
Layout conversion จึงเป็นการจับคู่ตำแหน่งปุ่มที่ทำงานแยกจากโมเดล ส่วน Language correction, Rewrite และ Translation ใช้ Selected model เดียวที่เปลี่ยนผ่าน Settings ได้.
การแยกขอบเขตนี้รักษาความสะดวกในการกู้ข้อความย้อนหลังโดยไม่ส่งประวัติการพิมพ์เข้า AI และทำให้การวิจัยหรือเปลี่ยนโมเดลไม่เป็นเงื่อนไขหยุดงานหลัก.

การเพิ่ม Auto และ compatibility เมื่อ 2026-09-11 ไม่เปลี่ยนขอบเขตข้อมูลที่อนุญาตให้ส่งเข้า AI.
วิธีอ่านข้อความและข้อจำกัดของการแทนข้อความแต่ละโหมดอยู่ใน [spec](../../.scratch/typing-assistant/spec.md).
การเปิดปิด AI แยกจากคำสั่งภาษาคีย์บอร์ดตาม [ADR 0002](0002-separate-ai-availability-from-layout-commands.md) โดยไม่เปลี่ยนขอบเขตข้อมูลของ ADR นี้.

## คำสั่งแปลงข้อความที่ผู้ใช้คัดลอก (เลิกใช้แล้ว)

ส่วนนี้บันทึกพฤติกรรมก่อนถอดเมนู Convert Copied Text ออกจาก Pim.

Convert Copied Text เป็น Layout conversion แบบผู้ใช้เรียกเอง ไม่ใช่ AI และไม่ใช้ข้อมูล Typing run.
แอปอ่าน clipboard เฉพาะเมื่อผู้ใช้เลือกทิศทางจากเมนู และเขียนผลเป็น plain text เฉพาะรายการ plain text ที่รองรับและ clipboard ยังเป็นชุดเดิมตาม changeCount.
แอปไม่จับ Copy หรือ Paste ไม่ส่งข้อความเข้าช่องพิมพ์แทนผู้ใช้ และไม่เก็บต้นฉบับหรือผล.
