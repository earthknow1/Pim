# แจ้งปัญหาความปลอดภัย

[English below](#reporting-a-security-problem)

ถ้าเจอช่องโหว่ใน Pim **อย่าเพิ่งเปิด issue** เพราะทุกคนจะเห็นก่อนที่จะแก้ได้

แจ้งทาง: **[รอใส่ช่องทางติดต่อ]**

เรื่องที่อยากรู้ที่สุด

- ข้อความ รหัสผ่าน ภาพหน้าจอ หรือเสียง หลุดไปอยู่ในไฟล์ บันทึก หรือออกจากเครื่อง
- Pim เก็บปุ่มที่กดในช่องที่ macOS บอกว่าเป็นช่องรหัสผ่าน
- แอปหรือเว็บอื่นใช้สิทธิ์ของ Pim ไปอ่านหรือพิมพ์แทนผู้ใช้ได้
- โมเดลที่ดาวน์โหลดถูกสลับเป็นไฟล์อื่น แต่ผ่านการตรวจ SHA-256 ของ Pim ได้

บอกรุ่นของ Pim รุ่นของ macOS และขั้นตอนที่ทำให้เกิด ใช้ข้อความสมมติ ไม่ต้องส่งข้อความหรือรหัสผ่านจริงมา

ตอนนี้แก้ให้เฉพาะโค้ดล่าสุดใน `main` และยังรับปากเวลาตอบกลับไม่ได้
Pim ไม่มีระบบแจ้งรุ่นใหม่ในแอป ถ้าอยากรู้เมื่อมีการแก้ ให้กด **Watch → Custom → Releases** บน GitHub

สิ่งที่ควรรู้: Pim ไม่ได้อยู่ใน App Sandbox ของ macOS

# Reporting a security problem

If you find a security hole in Pim, **please do not open an issue**. Everyone would see it before it can be fixed.

Report it to: **[contact to be added]**

What matters most:

- Text, passwords, screenshots or audio ending up in a file or a log, or leaving the Mac.
- Pim keeping keys typed in a field that macOS marks as a password field.
- Another app or website using Pim's permissions to read or type for the user.
- A downloaded model being swapped for another file and still passing Pim's SHA-256 check.

Include the Pim version, the macOS version and the steps that cause it. Use made-up text. Do not send real messages or passwords.

Only the latest code on `main` gets fixes at the moment, and there is no promised response time yet.
Pim does not tell you about new versions. To hear about fixes, choose **Watch → Custom → Releases** on GitHub.

Worth knowing: Pim does not run in the macOS App Sandbox.
