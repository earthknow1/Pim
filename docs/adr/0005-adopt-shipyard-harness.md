---
status: accepted
---

# ใช้ shipyard harness และให้ CLAUDE.md เป็น symlink ไป AGENTS.md

วันที่ 2026-12-09 โครงการย้ายข้อบังคับที่ตรวจได้เข้า CI และเลิกโหลด skill ของ repo ตาม [ผลทดลองชุดคำสั่ง](https://github.com/earthknow1/typing-assistant/blob/818c923de888b90358f4e2cad0383fa0646c91ce/docs/evals/context-2026-12/README.md).
CI ตรวจให้ `CLAUDE.md` ชี้ไป `AGENTS.md` ตามการตัดสินใจเดิม.

แก้คำสั่งที่ `AGENTS.md` เพื่อให้ Codex และ Claude Code อ่านกฎชุดเดียวกัน.
ตรวจด้วย `test -L CLAUDE.md && test "$(readlink CLAUDE.md)" = AGENTS.md`.
[คำศัพท์](../../GLOSSARY.md) ใช้ร่วมกับ `CONTEXT.md` ผ่าน symlink เช่นกัน.
ดู [แนวทาง UI](../../design-system/README.md) สำหรับแหล่งที่มาของส่วนประกอบและ tokens.
