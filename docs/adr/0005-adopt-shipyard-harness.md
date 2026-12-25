---
status: accepted
---

# ใช้ shipyard harness และให้ CLAUDE.md เป็น symlink ไป AGENTS.md

วันที่ 2026-12-09 โครงการย้ายข้อบังคับที่ตรวจได้เข้า CI และเลิกโหลด skill ของ repo ตามผลทดลองชุดคำสั่ง.
รีโปนี้มีเฉพาะ `AGENTS.md` ตั้งแต่นำโค้ดเข้ามาเมื่อ 2026-12-23 จึงไม่มี `CLAUDE.md` และ CI ไม่ได้ตรวจเรื่องนี้.

แก้คำสั่งที่ `AGENTS.md` เพื่อให้ Codex และ Claude Code อ่านกฎชุดเดียวกัน.
[คำศัพท์](../../GLOSSARY.md) ใช้ร่วมกับ `CONTEXT.md` ผ่าน symlink เช่นกัน.
