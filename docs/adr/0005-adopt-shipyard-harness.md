---
status: accepted
---

# ใช้ shipyard harness และเก็บกฎของ agent ไว้ใน AGENTS.md ไฟล์เดียว

วันที่ 2026-12-09 โครงการย้ายข้อบังคับที่ตรวจได้เข้า CI และเลิกโหลด skill ของ repo ตามผลทดลองชุดคำสั่ง.
ตอนนั้นให้ `CLAUDE.md` เป็น symlink ไป `AGENTS.md`. รีโปสาธารณะนี้มีเฉพาะ `AGENTS.md` ตั้งแต่นำโค้ดเข้ามาเมื่อ 2026-12-23 จึงไม่มี `CLAUDE.md`.

แก้คำสั่งที่ `AGENTS.md` เพื่อให้ Codex และ Claude Code อ่านกฎชุดเดียวกัน.
[คำศัพท์](../../GLOSSARY.md) ใช้ร่วมกับ `CONTEXT.md` ผ่าน symlink.
