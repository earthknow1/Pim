# แจ้งปัญหาความปลอดภัย

[English below](#reporting-a-security-problem)

ถ้าเจอช่องโหว่ใน Pim **อย่าเพิ่งเปิด issue** เพราะทุกคนจะเห็นก่อนที่จะแก้ได้

แจ้งทาง[แบบฟอร์มส่วนตัวของ GitHub](https://github.com/earthknow1/Pim/security/advisories/new) ต้องมีบัญชี GitHub เรื่องที่ส่งจะเห็นแค่คุณกับผู้ดูแล Pim จนกว่าจะเปิดเผย

เรื่องที่อยากรู้ที่สุด

- ข้อความ รหัสผ่าน ภาพหน้าจอ หรือเสียง หลุดไปอยู่ในไฟล์ บันทึก หรือออกจากเครื่อง
- Pim เก็บปุ่มที่กดในช่องที่ macOS บอกว่าเป็นช่องรหัสผ่าน
- แอปหรือเว็บอื่นใช้สิทธิ์ของ Pim ไปอ่านหรือพิมพ์แทนผู้ใช้ได้
- โมเดลที่ดาวน์โหลดถูกสลับเป็นไฟล์อื่น แต่ผ่านการตรวจ SHA-256 ของ Pim ได้

บอกรุ่นของ Pim รุ่นของ macOS และขั้นตอนที่ทำให้เกิด ใช้ข้อความสมมติ ไม่ต้องส่งข้อความหรือรหัสผ่านจริงมา

ตอนนี้แก้ให้เฉพาะโค้ดล่าสุดใน `main` และยังรับปากเวลาตอบกลับไม่ได้

หน้า Releases ยังไม่มีไฟล์ ถ้าสร้างแอปเอง ต้องดึงโค้ดล่าสุดแล้วสร้างใหม่จึงจะได้ตัวที่แก้แล้ว
เมื่อมีไฟล์ให้ดาวน์โหลด Pim ก็ยังไม่แจ้งรุ่นใหม่ในแอป ให้กด **Watch → Custom → Releases** บน GitHub เพื่อรับแจ้ง

สิ่งที่ควรรู้:

- **App Sandbox** ซึ่งจำกัดว่าแอปแตะไฟล์อะไรได้บ้าง Pim ไม่ได้ใช้ macOS จึงไม่ได้กันให้ Pim แตะได้แค่ไฟล์ของตัวเอง

# Reporting a security problem

If you find a security hole in Pim, **please do not open an issue**. Everyone would see it before it can be fixed.

Report it through [GitHub's private form](https://github.com/earthknow1/Pim/security/advisories/new). You need a GitHub account. Only you and the maintainer of Pim can see the report until it is published.

What matters most:

- Text, passwords, screenshots or audio ending up in a file or a log, or leaving the Mac.
- Pim keeping keys typed in a field that macOS marks as a password field.
- Another app or website using Pim's permissions to read or type for the user.
- A downloaded model being swapped for another file and still passing Pim's SHA-256 check.

Include the Pim version, the macOS version and the steps that cause it. Use made-up text. Do not send real messages or passwords.

Only the latest code on `main` gets fixes at the moment, and there is no promised response time yet.

There is nothing in Releases yet. If you built Pim yourself, pull the latest code and build again to get a fix.
Once there are downloads, Pim will still not tell you about new versions. Choose **Watch → Custom → Releases** on GitHub to hear about them.

Worth knowing:

- **App Sandbox** limits which files an app can touch. Pim does not use it, so macOS does not keep it to its own files.
