---
status: accepted
---

# ใช้ Apple Foundation Models เป็นค่าเริ่มต้นของโหมด AI บนเครื่อง

ผู้ใช้ต้องการให้ AI mode ใช้งานได้ทันทีโดยใช้โมเดลในระบบของ macOS เป็นค่าเริ่มต้น ทั้งการแปลภาษา (`th <-> en`) และการเกลาข้อความ (`Rewrite`).
[ADR 0011](0011-translate-with-apple-on-device.md) แยกงานประมวลผล AI ออกจากการแก้ภาษาคีย์บอร์ดของ [ADR 0001](0001-separate-layout-and-ai-text-boundaries.md) และ [ADR 0002](0002-separate-ai-availability-from-layout-commands.md) ไว้แล้ว จึงต่อยอดขอบเขตเดิมโดยไม่ส่ง typing buffer เข้า AI.

บน macOS 26 ขึ้นไป แอปใช้ framework `FoundationModels` (`SystemLanguageModel.default`) แบบ weak link เพื่อให้ตัวแอปยังเปิดและใช้งานบน macOS 14 และ 15 ได้.
คลาส `AppleFoundationAI` ใช้ `@Generable` structured output, `GenerationOptions(samplingMode: .greedy, ...)` และครอบข้อความด้วยแท็ก `<input>...</input>` เพื่อกัน prompt injection และรักษาโครงสร้างคำสั่งให้เสถียร.
ตัวเราเตอร์ `AIService` ส่งคำสั่ง `.rewrite` ผ่าน Apple Foundation Models บนเครื่อง และรายงาน `.aiUnavailable` เมื่อระบบไม่รองรับหรือปิดโมเดล.

สำหรับคำสั่ง `.translation` แอปเรียก Apple Foundation Models ก่อนเมื่อพร้อมใช้งาน.
หาก `SystemLanguageModel` ไม่พร้อม, รันบน macOS 15, หรือปฏิเสธข้อความบางรูปแบบ ระบบจะ fallback ไปยัง `AppleTranslator` (`TranslationSession`) อัตโนมัติ ยกเว้นกรณี `CancellationError` หรือข้อความที่ระบุภาษาต้นทางไม่ได้ (`undeterminedLanguage`).
คำสั่ง AI ทั้งหมดส่งเฉพาะ Selection ที่ผู้ใช้เลือก ไม่รับ input เมื่ออยู่ในช่องรหัสผ่าน และไม่บันทึกต้นฉบับหรือผลลัพธ์ลงไฟล์, `UserDefaults` หรือ log.
