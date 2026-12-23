---
status: accepted
---

# ใช้ Apple Translation สำหรับการแปลในเครื่อง

Earth ต้องการให้การแปลใช้งานได้โดยไม่ต้องติดตั้ง Ollama และเลือกถอด Create Prompt กับ Rewrite ออกจากแอปรุ่น Rust.
Translation ใช้ Apple Translation กับ Selection ที่ผู้ใช้สั่งเท่านั้น และคง Layout conversion แยกจากการแปลตามขอบเขตเดิมของ ADR 0001.
Apple ระบุว่า TranslationSession ประมวลผลข้อความบนเครื่อง แต่อาจเก็บข้อมูลการใช้ API และ performance รวมถึง app bundle ID กับคู่ภาษา โดยไม่รวมต้นฉบับหรือคำแปล.
ดู [TranslationSession](https://developer.apple.com/documentation/translation/translationsession).

แอปยังรองรับ macOS 14 ส่วน Translation ใช้ได้เมื่อ macOS และคู่ภาษารองรับ โดย framework เริ่มที่ macOS 15.
เมื่อชุดภาษายังไม่พร้อม ระบบขออนุญาตดาวน์โหลด และผู้ใช้สั่งแปลใหม่หลังเตรียมภาษา.
วิธีนี้ตัด System prompt สำหรับ Translation และความสามารถ Create Prompt กับ Rewrite ออกจากแอป แต่ไม่ลบ Ollama หรือโมเดลที่ผู้ใช้ติดตั้งไว้.
การเปิดใช้การแปลยังแยกจาก Layout conversion ตามหลักของ ADR 0002.

หมายเหตุเพิ่มเติมจาก [ADR 0013](0013-apple-foundation-models-default-for-ai-mode.md): ตั้งแต่ macOS 26 เป็นต้นไป AI Mode ใช้ Apple Foundation Models เป็นค่าเริ่มต้นสำหรับทั้ง Translate และ Rewrite โดยคง Apple Translation ไว้เป็น fallback อัตโนมัติสำหรับคำสั่งแปล.
