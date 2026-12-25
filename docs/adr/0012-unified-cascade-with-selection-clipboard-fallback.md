---
status: accepted
amended_by: 0017
supersedes: 0008
---

# รวมเส้นทางแทนข้อความเป็น Unified Cascade พร้อม Selection Clipboard Fallback

> ดูกฎปัจจุบันเรื่องการใช้ Backspace และการตั้งค่ารายแอปใน [ADR 0017](0017-automatic-retype-and-app-settings.md).
> การกดปุ่มแก้ภาษาซ้ำเพื่อ Undo และ Redo ใช้ได้เฉพาะผลที่ตรวจสอบได้ตาม [ADR 0016](0016-repeat-verified-layout-corrections.md).

ผู้ใช้กดคำสั่งแก้ภาษาคีย์บอร์ดหรือ AI แล้วใช้งานไม่ได้ในบางแอป เช่น Codex, Electron, WebView หรือ terminal ที่มี Accessibility แบบจำกัด.
ปัญหาหลักเกิดจากสี่สาเหตุร่วมกัน ได้แก่ การตั้งค่า `replacementMethod` เดิมที่ล็อกเส้นทางเดียวโดยไม่ fallback, ข้อจำกัด `AXRole` บน element แบบ web area กับ group, การตรวจ readback หรือ event tap บน main thread ที่สะดุดเมื่อแอปปลายทางช้า, และการปล่อยให้ผู้ใช้ต้องตั้งค่ารายแอปเอง.

แอปจึงเลิกตัวเลือก write method แบบ 4 ทางและตารางบันทึกวิธีรายแอป แล้วใช้ Unified Replacement Cascade อัตโนมัติสี่ชั้นแทน.
ชั้นที่ 1 ลองอ่านและเขียนผ่าน Accessibility (`AXValue`, `AXSelectedText`, `kAXSelectedTextRangeAttribute`) เมื่อ channel ยืนยันตัวตนของช่องได้ โดยยอมรับ `AXWebArea` และ `AXGroup` ที่มี selection range จริง และให้ Keyboard typing fallback ทำงานทันทีเมื่อ AX setter ปฏิเสธก่อนเริ่มเขียน.
ชั้นที่ 2 ใช้ Compatibility controller อ่านและแทนข้อความด้วยเหตุการณ์คีย์บอร์ดเมื่อช่องเปิดเผย range แต่เขียนตรงไม่ได้.
ชั้นที่ 3 ใช้ Selection Clipboard Fallback (`⌘C`, แปลงข้อความ, `⌘V`) เมื่อช่องไม่เปิดเผยหรืออ่านช่วงข้อความผ่าน AX ไม่ได้ ยกเว้นช่องรหัสผ่านและ `IsSecureEventInputEnabled()` เพื่อไม่ให้ข้อมูลลับออกสู่ pasteboard.
ชั้นที่ 4 เมื่อผู้ใช้กดปุ่มแก้ภาษาใน Manual หรือ Auto แล้วคลิปบอร์ดไม่เปลี่ยน ให้ตรวจเป้าหมายและช่วงที่เพิ่งพิมพ์อีกครั้งก่อนส่ง Backspace ตาม [ADR 0017](0017-automatic-retype-and-app-settings.md).
กฎนี้แทนการเปิด Retype รายแอปใน [ADR 0009](0009-retype-the-typing-run-without-readback.md).

เพื่อป้องกันข้อมูลสูญหายและความหน่วงในการพิมพ์ แอปบังคับกติกาต่อไปนี้.
Selection Clipboard Fallback ต้อง snapshot pasteboard type (UTI) ทุกชนิดที่อ่านได้ทันทีก่อนคัดลอกและก่อนวาง แล้วคืนค่าเดิมทุกครั้งเมื่อ `changeCount` ยังตรงกับรายการของแอปเอง.
งานคัดลอกและวางไม่รอ `Thread.sleep` บน `@MainActor` และใช้ `Task.detached` รอช่วงสั้นเพื่อให้คืนค่า pasteboard ได้แม้ผู้ใช้ยกเลิกคำสั่งกลางคัน.
ห้ามส่ง `⌘C` เมื่อคำสั่ง `.layout` รายงาน `.nothingToConvert` และเมื่อพบ `.unverified` หลังเริ่มเขียนแล้วเพื่อไม่ให้ข้อความซ้อนสองชุด.

event tap ของ `InputMonitor` ย้ายไปรันบน background `Thread` ระดับ `.userInteractive` แยกจาก main run loop โดยอ่านเฉพาะ state snapshot ที่ล็อกด้วย `OSAllocatedUnfairLock` และไม่เรียก AX IPC หรือ AppKit ใน callback.
การตั้งค่า Caps Lock no-delay (`hidutil`) เปลี่ยนค่าเริ่มต้นเป็นเปิดไว้ ทำงานแบบ asynchronous และสมัครฟังการตื่นจาก sleep กับการต่อคีย์บอร์ด HID เพื่อบังคับใช้ค่าใหม่อัตโนมัติ.

## เพิ่มเติม 2026-12-25: ไม่แก้ผิดที่

- `KeyboardFocus` ถามระบบว่าแอปไหนรับคีย์บอร์ดอยู่ ทุกครั้งที่เลือกช่องและอีกครั้งก่อนเขียน เพราะ macOS ยังบอกชื่อแอปข้างหลังเมื่อ Spotlight เปิดอยู่ ถ้าไม่มีคำตอบ ตอบช้า หรือเป็น process ลูกของแอปหน้า ให้ถือว่าแอปหน้ารับคีย์บอร์ดตามเดิม แต่ถ้าเคยได้คำตอบว่า Spotlight รับคีย์บอร์ดอยู่ ให้ถือตามนั้นจนกว่าจะได้คำตอบใหม่
- การพิมพ์ทำให้ Selection หายไป จึงไม่ส่ง `⌘C` ถ้าสิ่งล่าสุดที่ผู้ใช้ทำคือพิมพ์ ยกเว้นช่องที่ชั้นที่ 4 ใช้ได้ ซึ่งยังคัดลอกเพื่อดูว่ามี Selection ไหม แต่วางเฉพาะใน terminal และยกเว้นช่องที่รายงานเองว่ามี Selection อยู่ เช่นคำที่ระบบเติมคำเลือกไว้
- ข้อความที่คัดลอกมาอาจเป็นทั้งบรรทัดที่ editor คัดลอกเองเมื่อไม่มี Selection จึงไม่วางเมื่อ Zed หรือ editor ของ VS Code บอกไว้ในคลิปบอร์ด หรือเมื่อได้หนึ่งบรรทัดพร้อมตัวขึ้นบรรทัดใหม่โดยช่องไม่ได้รายงาน Selection
- ใน terminal ที่อ่านเคอร์เซอร์ได้ ไม่แก้คำไทยที่มีสระบนล่างหรือวรรณยุกต์ ตามข้อจำกัดเดียวกับ [ADR 0009](0009-retype-the-typing-run-without-readback.md) และไม่แปลง prompt เปล่า โดยดูจากช่องว่างหรือเครื่องหมาย `%` `$` `#` `>` `❯` ท้ายบรรทัดเมื่อยังไม่ได้พิมพ์อะไร
- ข้อจำกัดที่รู้: หลังคลิก กด Backspace หรือสลับแอป CodeMirror ใน Firefox ยังทำให้ Pim วางทั้งบรรทัดได้ เพราะไม่มีอะไรบอกว่าสิ่งที่คัดลอกมาไม่ใช่ Selection
