---
name: Pim
description: Native macOS Liquid Glass floating AI surfaces modeled after Apple Writing Tools paired with calm Vorssaint grouped Settings.
colors:
  accent: "#007AFF"
  glass-tint-light: "rgba(255, 255, 255, 0.45)"
  notice-tint-light: "rgba(255, 255, 255, 0.68)"
  glass-tint-dark: "rgba(31, 31, 31, 0.45)"
  notice-tint-dark: "rgba(31, 31, 31, 0.68)"
  surface-pill-rest-light: "rgba(0, 0, 0, 0.075)"
  surface-pill-rest-dark: "rgba(255, 255, 255, 0.13)"
  surface-tile-rest-light: "rgba(0, 0, 0, 0.06)"
  surface-tile-rest-dark: "rgba(255, 255, 255, 0.10)"
  divider-hairline: "rgba(128, 128, 128, 0.10)"
  text-primary: "#1D1D1F"
  text-primary-dark: "#F5F5F7"
typography:
  settings-title:
    fontFamily: "-apple-system, BlinkMacSystemFont, SF Pro Display, sans-serif"
    fontSize: "17px"
    fontWeight: 600
    lineHeight: 1.2
  settings-section:
    fontFamily: "-apple-system, BlinkMacSystemFont, SF Pro Text, sans-serif"
    fontSize: "13px"
    fontWeight: 600
    lineHeight: 1.25
  popover-header:
    fontFamily: "-apple-system, BlinkMacSystemFont, SF Pro Text, sans-serif"
    fontSize: "14px"
    fontWeight: 600
    lineHeight: 1.28
  popover-body:
    fontFamily: "-apple-system, BlinkMacSystemFont, SF Pro Text, sans-serif"
    fontSize: "14px"
    fontWeight: 400
    lineHeight: 1.45
  popover-action:
    fontFamily: "-apple-system, BlinkMacSystemFont, SF Pro Text, sans-serif"
    fontSize: "13px"
    fontWeight: 500
    lineHeight: 1.2
  notice-pill:
    fontFamily: "-apple-system, BlinkMacSystemFont, SF Pro Text, sans-serif"
    fontSize: "13px"
    fontWeight: 500
    lineHeight: 1.25
  settings-detail:
    fontFamily: "-apple-system, BlinkMacSystemFont, SF Pro Text, sans-serif"
    fontSize: "12px"
    fontWeight: 400
    lineHeight: 1.35
  settings-body:
    fontFamily: "-apple-system, BlinkMacSystemFont, SF Pro Text, sans-serif"
    fontSize: "13px"
    fontWeight: 400
    lineHeight: 1.35
rounded:
  popover: "20px"
  settings-card: "16px"
  notice-multiline: "14px"
  command-tile: "12px"
  action-pill: "8.5px"
  icon-badge: "6px"
  capsule: "9999px"
spacing:
  xs: "6px"
  sm: "8px"
  md: "12px"
  lg: "16px"
  xl: "22px"
components:
  action-pill:
    backgroundColor: "{colors.surface-pill-rest-light}"
    textColor: "{colors.text-primary}"
    typography: "{typography.popover-action}"
    rounded: "{rounded.action-pill}"
    padding: "6px 14px"
  action-pill-hover:
    backgroundColor: "rgba(0, 0, 0, 0.125)"
    textColor: "{colors.text-primary}"
    rounded: "{rounded.action-pill}"
    padding: "6px 14px"
  command-tile:
    backgroundColor: "{colors.surface-tile-rest-light}"
    textColor: "{colors.text-primary}"
    typography: "{typography.popover-action}"
    rounded: "{rounded.command-tile}"
    padding: "10px 12px"
    height: "58px"
  command-tile-hover:
    backgroundColor: "rgba(0, 0, 0, 0.11)"
    textColor: "{colors.text-primary}"
    rounded: "{rounded.command-tile}"
    padding: "10px 12px"
    height: "58px"
  settings-card:
    backgroundColor: "rgba(245, 245, 247, 0.85)"
    rounded: "{rounded.settings-card}"
    padding: "16px"
  notice-pill:
    backgroundColor: "{colors.notice-tint-light}"
    textColor: "{colors.text-primary}"
    typography: "{typography.notice-pill}"
    rounded: "{rounded.capsule}"
    padding: "6px 12px"
---

# Design System: Pim

## Overview

**Creative North Star: "Liquid Glass Precision"**

ระบบออกแบบของ Pim ผสานสองพื้นผิวหลักให้ทำงานร่วมกันอย่างเป็นธรรมชาติบน macOS 26 ขึ้นไป ได้แก่ พื้นผิวลอยสไตล์ Apple Writing Tools ที่โปร่งแสงและไม่แย่ง focus กับหน้าต่าง Settings สไตล์ Vorssaint ที่สงบ เรียงลำดับชัด และอ่านง่ายทั้งภาษาไทยและอังกฤษ.
Earth เลือกแผงลอยจากภาพ Apple Writing Tools และใช้ Settings ของ `5981b6c` เป็นตัวอย่างการจัดกลุ่มในหน้า General ตาม [ภาพอ้างอิง](docs/design/general.png).
องค์ประกอบลอยทุกชิ้นถือเป็นส่วนต่อขยายของข้อความที่ผู้ใช้กำลังทำงานอยู่ จึงต้องคงความใสสว่างใน Light Mode ความชัดลึกใน Dark Mode และรองรับการตั้งค่า Reduce Transparency กับ Reduce Motion ของระบบ.

**Key Characteristics:**
- พื้นผิวลอยใช้ Apple Liquid Glass (`glassEffect` และ `NSGlassEffectView`) ที่มี tint ปรับตามธีมสว่างและมืดโดยไม่ใช้พื้นทึบสีเทาหม่น.
- กล่อง Popover และลูกศรชี้ Selection รวมเป็นรูปทรงต่อเนื่องเดียวด้วย `PopoverBubbleShape`.
- ป้ายข้อความบนปุ่มลอย เมนูคำสั่ง และหน้าต่างผล AI เป็นภาษาอังกฤษล้วน (`Translate`, `Rewrite`, `Replace`, `Copy`, `Translating…`, `Rewriting…`).
- หน้าต่าง Settings แบ่งเป็น 6 หมวด (`General`, `Voice`, `Translate & Rewrite`, `Local Models`, `Shortcuts`, `Permissions`) ที่มีระยะหายใจและการจัดเรียงตามแนวทาง Vorssaint.

## Pim identity

ใช้ [Wink 36B Cherry](Resources/Pim.svg) จากต้นแบบที่อนุมัติ.
[ไอคอนแอป](Resources/Pim.svg) ใช้พื้น Cherry `#9B1647` กับตัว P สี Blush `#FFE3EB` ขนาด 108% เอียงซ้าย 5° และยกขึ้น 1.76 หน่วยบนกริด 128.
[เมนูบาร์](Sources/TypingAssistant/MenuBarIcon.swift) ใช้ `pim-wink-small` บนพื้นที่ 26 × 18 pt และจุดรัศมี 3.25 pt ที่ (22, 9).
ช่องรหัสผ่านและ Secure Input ใช้แม่กุญแจสีแดงแทนจุด เพื่อให้ต่างจากช่องที่แก้ได้แม้แยกสีไม่ออก.
เมื่อเปิด Differentiate Without Color ให้จุดเทาเป็นวงกลมโปร่งและจุดแดงเป็นกากบาท ส่วนจุดเขียวคงเดิม.
บรรทัดแรกของเมนู P บอกสถานะปัจจุบันเป็นข้อความ ตามด้วยปัญหาล่าสุดถ้ามี.
ใช้ตาคู่เมื่อปิด Pim เฉพาะแอปหรือระบบเริ่มไม่ได้ และเปลี่ยนจุดเป็นขีดคู่พร้อมตาคู่เมื่อพักทุกแอป.
เมื่อคัดลอกข้อความจากหน้าจอสำเร็จ ให้ตัว P แสดงเครื่องหมายถูกสีเขียวกับข้อความสั้นตามภาษาของแอป แล้วคืนจุดสถานะเดิม.
แสดงเฉพาะสถานะในเมนูบาร์โดยไม่เปิดกล่องลอยหรือเผยข้อความที่คัดลอก.
[ภาพใน README](docs/design/pim.png) ใช้ตัวอักษร [`type-wink`](https://github.com/earthknow1/typing-assistant/blob/818c923de888b90358f4e2cad0383fa0646c91ce/docs/design/icon-concepts.html#identity) บนพื้น Oat `#F5F1E7` พร้อมข้อความสี Charcoal `#242226` และ Cherry.
[โลโก้คำว่า Pim](Sources/TypingAssistant/Settings/PimWordmark.swift) ใช้เส้นจาก `type-wink` สี Cherry ในโหมดสว่างและ Blush ในโหมดมืด.
วางโลโก้กว้าง 65 pt แทนชื่อแอปในหัวข้อคู่มือตั้งค่าสิทธิ์ใต้ไอคอน System Settings และให้อ่านออกเสียงเป็นหัวข้อเดียว.
ท้าย sidebar ใช้โลโก้กว้าง 43 pt เว้น 6 pt ก่อนเลขเวอร์ชัน โดยคลิกที่โลโก้หรือเลขเวอร์ชันเพื่อคัดลอกเวอร์ชันกับเลขบิลด์ได้.
จัดฐานเลขเวอร์ชันให้ตรงกับฐานตัว i และ m ในโลโก้ โดยปล่อยให้หางตัว P ยื่นต่ำลงมา.
หัวข้อกลุ่มสิทธิ์ใช้ชื่อ “สิทธิ์ของ macOS” ส่วนแถบลากแอปใช้ไอคอนแอปคู่กับชื่อ Pim ที่พิมพ์ด้วยฟอนต์ระบบ.
ตัวอักษรในแอปใช้ฟอนต์ระบบ SF Pro และฟอนต์ไทยของ macOS.

## Colors

ชุดสีเน้นความเรียบแบบ Restrained โดยให้วัสดุ Liquid Glass และพื้นหลังมาตรฐานของระบบรับน้ำหนักส่วนใหญ่ แล้วใช้สีแบรนด์เฉพาะจุดใน Settings.

### Primary
- **System Accent** (`#007AFF` / `accent`): ใช้เป็นสีไอคอนภายในช่องสี่เหลี่ยมมุมมน (`26×26 px`) พร้อมพื้นโปร่ง `10%` ใน Settings.
- ใช้ Cherry กับรายการที่เลือกใน sidebar และ `#C32E64` กับสวิตช์ที่เปิดอยู่ตามที่ native control รองรับ.

### Neutral
- **Adaptive Light Glass Tint** (`glass-tint-light`): ใช้ `.regular` กับส่วนที่มีข้อความเพื่อไม่ให้อักษรของเอกสารด้านหลังรบกวนการอ่าน.
  ใช้ `.clear` เฉพาะปุ่มลอยแบบไอคอนและข้อความสถานะชั่วคราว.
- **Adaptive Dark Glass Tint** (`glass-tint-dark`, `notice-tint-dark`): เพิ่มน้ำหนักความเข้มโปร่งแสงใน Dark Mode เพื่อรักษา contrast ของตัวอักษรขาวแม้วางซ้อนเหนือหน้าต่างแอปที่สว่าง.
- **Soft Control Fills** (`surface-pill-rest-light`, `surface-pill-rest-dark`, `surface-tile-rest-light`, `surface-tile-rest-dark`): ใช้เป็นพื้นปุ่มและการ์ดคำสั่งแบบนุ่มนวลที่ตอบสนองต่อ hover และ press โดยไม่ใช้ขอบทึบ.
- **Inset Hairline** (`divider-hairline`): ใช้คั่นระหว่างหัวข้อ เนื้อหา และแถบปุ่มในหน้าต่างผล รวมถึงระหว่างแถวใน card ของ Settings.

### Named Rules
**The True Liquid Glass Rule.** พื้นผิวลอยทุกชิ้น (Selection badge, Command popover, `AIResultWindow`, Notice pill) และ navigation/search chrome ของ Settings บน macOS 26+ ต้องใช้วัสดุ Liquid Glass ที่ปรับ tint ตาม Light และ Dark พร้อม fallback เป็น `NSVisualEffectView` บนระบบรุ่นก่อนและพื้นทึบ contrast สูงเมื่อเปิด Reduce Transparency.

## Typography

ใช้ชุดฟอนต์ระบบ SF Pro ทั้งแอปเพื่อความกลมกลืนกับ macOS และอ่านอักษรไทยกับอังกฤษได้คมชัดในขนาดกะทัดรัด.

**Display / Heading Font:** `-apple-system` (SF Pro Display / SF Pro Text)
**Body Font:** `-apple-system` (SF Pro Text)
**Character:** เน้นความชัดเจนและสัดส่วนกะทัดรัดสำหรับงานควบคุม (Operate mode) โดยให้ระยะบรรทัดของคำตอบ AI อ่านต่อเนื่องได้สบายตา.

### Hierarchy

ค่าอ้างอิงในส่วนหัวใช้แสดงตัวอย่าง ส่วนโค้ด macOS ใช้ [SettingsStyle](Sources/TypingAssistant/SettingsWindow.swift) เป็นแหล่งกำหนดบทบาทฟอนต์ ขนาด และระยะ.
ดู [ตัวอย่างการใช้งาน](design-system/components/README.md) สำหรับพฤติกรรมของแต่ละส่วน.
- **Settings Page Title** หัวข้อหน้าปัจจุบันใน Settings.
- **Settings Card Title** หัวข้อใน card อ่านได้เต็มบรรทัดที่ความกว้างเริ่มต้น.
- **Popover Header** ชื่อคำสั่งภาษาอังกฤษด้านบนหน้าต่างผล AI.
- **Popover Body** คำตอบที่เลือกคัดลอกและเลื่อนอ่านได้.
- **Action & Notice Label** ชื่อปุ่ม การ์ดคำสั่ง และข้อความสั้นใน Notice pill.
- **Settings Detail** คำอธิบายใต้ชื่อแถว ใช้สีข้อความรองของระบบ.

## Layout

- **Floating Selection Badge**: วงกลมแสดงหลังปล่อยเมาส์จากการลากเลือกข้อความ เมื่อ Accessibility ยืนยัน Selection ใกล้จุดลากเท่านั้น. วางใต้ขอบซ้ายของ Selection และพลิกขึ้นด้านบนเมื่อชิดขอบล่างของจอ.
- **Command Popover & AI Result Placement**: ในโหมด `Near the selection` ให้ลองวางทางซ้ายของ Selection ก่อน ตามด้วยขวา ล่าง และบน.
  รักษาตำแหน่งเริ่มงานจนกว่าผู้ใช้จะลากหัวหน้าต่างเอง จากนั้นยึดมุมซ้ายบนของกล่องในจอที่ย้ายไปและซ่อนลูกศรจนปิด.
- **AI Result Window Dimensions**: เริ่มคำสั่งใหม่และเปิดใหม่ที่ขนาดมาตรฐาน โดยจำกัดความกว้างและความสูงตามพื้นที่จอและให้เลื่อนอ่านเนื้อหาที่ยาวได้; ปุ่มขยายในแถบชื่อสลับไปขนาดขยายที่กว้างและสูงขึ้นสำหรับการอ่าน และขนาดที่เลือกไว้คงอยู่ภายในคำสั่งเดิม.
- **Settings Window**: sidebar โปร่งแสงอยู่คู่กับพื้นที่เนื้อหา แยกเป็น 6 หมวดคือ `General` (3 กลุ่ม), `Voice` (2 กลุ่ม), `Translate & Rewrite` (4 กลุ่ม), `Local Models`, `Shortcuts` (4 กลุ่ม) และ `Permissions` (1 กลุ่ม).

## Elevation & Depth

ให้ macOS วาดเงาของหน้าต่างลอยตามขอบโปร่งใสของเนื้อหาและลูกศร.
ใช้รูปทรงเดียวกันตัดพื้นหลังของวัสดุเพื่อไม่ให้เกิดเงาสี่เหลี่ยม.
กรอบหน้าต่างมีขนาดพอดีกับกล่อง จึงคลิกเอกสารในบริเวณเงาได้.
Settings แยกชั้นความลึกด้วย `.sidebar` behind-window vibrancy ด้านซ้าย และ card มุมมนบนพื้นหน้าต่างด้านขวาพร้อมเส้นขอบบาง.

### Named Rules
**The Unified Popover Silhouette Rule.** ห้ามวาดปลายลูกศรชี้ Selection เป็น `NSView` สีทึบแยกอยู่นอกกล่องแก้ว ตัวกล่องและปลายลูกศรโค้งต้องมาจาก `PopoverBubbleShape` ชิ้นเดียวที่รับ Liquid Glass และเงาไปพร้อมกันทั้งรูปทรง.

## Shapes

- **Popover Bubble**: สี่เหลี่ยมมุมโค้งต่อเนื่อง (`PopoverBubbleShape`) ที่ผสานปลายลูกศรโค้งเข้ากับขอบด้านใดด้านหนึ่งอย่างกลมกลืน.
- **Settings Card**: กล่องรวมแถวที่เว้นระยะระหว่างกลุ่มและคั่นแถวด้วยเส้นที่ร่นจากขอบซ้าย.
- **Notice Pill** เป็น capsule เมื่อมีบรรทัดเดียวและเป็นกล่องมุมมนเมื่อมีหลายบรรทัด.
- **Command Tile & Action Pill**: การ์ดคำสั่งมุมมนและปุ่มผลลัพธ์ทรงเม็ดยา.

## Components

### Floating Selection Badge & Command Popover
- ปุ่มลอยวงกลม Liquid Glass ใช้ตัว P ขยิบตาแบบเดียวกับเมนูบาร์โดยไม่มีจุดสถานะ.
  ใช้สี Cherry บนพื้นสว่างและ Blush บนพื้นมืด ขยายเล็กน้อยเมื่อเลื่อนเมาส์มาชี้ ยกเว้นเมื่อเปิด Reduce Motion.
- **Command Popover**: กล่องบรรจุปุ่มการ์ดคู่ `Rewrite` และ `Translate` แสดงไอคอนเหนือป้ายชื่อภาษาอังกฤษ.

### Quick Actions

- Quick Actions บน Selection ใช้กล่อง Liquid Glass กว้าง 388 pt มีปุ่ม Rewrite ด้านซ้ายและ Translate ด้านขวา.
- กรอบสีเน้นและสัญลักษณ์ Return ระบุคำสั่งที่เลือกอยู่ โดยใช้ลูกศรสลับคำสั่งได้โดยไม่ย้ายโฟกัสจากต้นทาง.
- เมื่อพิมพ์หรือวาง ให้ใช้กล่องกว้าง 388 pt พร้อมช่องรับข้อความที่แก้ได้ และแสดงรูปเหนือช่องนั้นเมื่ออ่านจากภาพ.
- แสดง Tone ใต้ Rewrite และ To ใต้ Translate โดย To แสดง Thai หรือ English ตามภาษาที่จะใช้แปล.
- ตัวเลือก Rewrite after translating อยู่ใต้ Tone และ To เมื่อเปิดแล้วปุ่มขวาเปลี่ยนเป็น Translate + Rewrite.
- เมื่อสั่งแปลจากหน้าจอ ให้ลากเลือกพื้นที่บนจอเดียวและเปิดผลใน Quick Actions โดยกด Edit Input เพื่อเทียบกับภาพได้.
- เมื่อสั่งคัดลอกข้อความจากหน้าจอ ให้แสดงกากบาทก่อนเริ่มลาก แล้วหรี่เฉพาะพื้นที่นอกกรอบสีน้ำเงินมุมมนที่มีขอบขาวด้านใน.
  [ป้ายขนาดพิกเซล](Sources/TypingAssistant/RegionOverlay.swift) อยู่กลางกรอบด้านล่างและย้ายขึ้นด้านบนเมื่อพื้นที่ไม่พอ.
- Translate Again ในเมนู … เปิดรายการโมเดลสำหรับการแปลซ้ำเฉพาะครั้ง.
- ลากเฉพาะหัวหน้าต่างและที่ว่างข้างชื่อ ปุ่มและช่องพิมพ์ยังคลิกหรือลากเลือกข้อความได้.
- กด Edit Input แล้วกลับไปพิมพ์ที่ตำแหน่งล่าสุดได้ทันที.
- หลังอ่านรูปเสร็จ แสดง Copy Text ในส่วนหัวของช่องแก้ไข.
- ให้ปุ่มวางข้อความหรือรูปอยู่ในแถบชื่อเสมอขณะแก้ไข เพื่อให้กดได้จากตำแหน่งเดิมทั้งก่อนและหลังพิมพ์.
- หน้าผลของข้อความที่ป้อนใน Quick Actions มี Copy และ Edit Input พร้อมปุ่มเปรียบเทียบตามที่ตั้งไว้ โดยไม่มี Replace.

### AI Result Window

- เมื่อแสดงผลเป็นช่วง ให้ใช้พื้นที่อ่านคงที่หลังได้รับข้อความชุดแรกและแสดงความคืบหน้าไว้ใต้ข้อความ.
  ทั้ง Quick Actions และหน้าต่างผลต้องเลื่อนตามเฉพาะเมื่อผู้ใช้อยู่ท้ายข้อความ และซ่อนปุ่มใช้ผลจนตรวจครบ.

- คำนวณส่วนที่เปลี่ยนของข้อความยาวโดยไม่ขวางการใช้หน้าต่าง เก็บผลเฉพาะคำตอบที่ยังเปิดอยู่และยกเลิกเมื่อปิดหรือเปลี่ยนคำตอบ.

- หน้าต่างผลเริ่มคำสั่งใหม่และเปิดใหม่ที่ขนาดมาตรฐาน ส่วน Quick Actions รีเซ็ตเป็นขนาดมาตรฐานเมื่อเริ่มอ่านหรือสร้างผล และทั้งคู่ไม่รับการลากขอบหรือมุมเพื่อปรับขนาด ส่วนหัวใช้ลากตำแหน่ง มีปุ่มขยายหรือย่อในแถบชื่อข้าง Close และปุ่มมีพื้นที่กดแยกจากขอบ.
- หน้าต่างผลและ Quick Actions ใช้ส่วนแสดงคำตอบชุดเดียวกัน ทั้งแถบชื่อ เส้นคั่น ระยะ และแถบปุ่มล่าง.
- เมนู … ในแถบชื่อรวมคำสั่งรองไว้ที่เดียว ได้แก่ Rewrite, Tone, Translate Again และ Edit Input โดยแสดงเฉพาะรายการที่ใช้ได้.
- แถบปุ่มล่างมี Replace กับ Copy สำหรับข้อความที่เลือก และ Copy กับ Edit Input ใน Quick Actions เพราะการแก้ข้อความที่อ่านจากภาพเป็นงานหลักของหน้าต่างนั้น.
- แสดง Back พร้อมลูกศรย้อนกลับที่ตำแหน่งเดียวกันเมื่อเรียบเรียงคำแปลแล้ว.
- ปุ่ม Show Original หรือ Show Changes อยู่ขวาสุดของแถบคำสั่งล่าง และสลับเนื้อหาในหน้าต่างเดิม.
- เมื่อกด Show Changes ให้เลื่อนไปยังจุดแรกที่แก้ไข ถ้าข้อความเหมือนเดิมให้แสดง No changes แทนปุ่ม และซ่อนทั้งคู่เมื่อปิดการเปรียบเทียบ.
- แสดงปุ่มลัดด้วยตัวบางหลังชื่อปุ่มที่ปุ่มลัดนั้นจะกดให้ และซ่อนเมื่อ Pim ไม่แน่ใจหรือที่ไม่พอ โดยให้ปุ่มเปรียบเทียบอยู่ครบก่อน.
- เมื่อคำสั่งล้มเหลว ใช้หัวข้อ Couldn’t translate หรือ Couldn’t rewrite ตามด้วยสาเหตุ ปุ่ม Try Again และ Edit Input เหมือนกันทั้งสองหน้าต่าง.
- แสดงต้นฉบับและคำแปลในพื้นที่เลื่อนเดียวกัน ส่วน Rewrite ใช้เส้นขีดฆ่ากับพื้นแดงอ่อนสำหรับข้อความที่ลบ และเส้นใต้กับพื้นเขียวอ่อนสำหรับข้อความที่เพิ่ม.
- **Persistent Panel**: ใช้หน้าต่างเดิมตลอดช่วงโหลดจนถึงคำตอบและรักษา focus ที่แอปต้นทาง.
  หน้าต่างผลและเมนูคำสั่งรับคีย์บอร์ดเมื่อผู้ใช้กด ⌃F6, Tab ในเมนูคำสั่ง หรือคลิกเท่านั้น และต้องคืนให้แอปต้นทางก่อน Replace, Try Again หรือปิด.
- **3-Zone Layout**: วางชื่อคำสั่งไว้ด้านบน ตามด้วยสถานะโหลดหรือคำตอบที่เลื่อนอ่านได้ วางปุ่ม `Close` ที่มุมขวาบนโดยไม่แตะคลิปบอร์ด และวาง `Copy` กับ `Replace` เมื่อเขียนกลับได้ไว้ชิดซ้ายด้านล่าง. เมื่อเมาส์อยู่เหนือหน้าต่างผล ต้องไม่เลื่อนแอปด้านหลังแม้ผลสั้นหรือยังโหลดอยู่ หรือ gesture เริ่มด้านนอก; เมื่อหน้าต่างรับ gesture แล้วให้เก็บแรงเฉื่อยต่อจนจบ และไม่เปลี่ยน focus.
- **The Writing Tools Restraint Rule.** หน้าต่างผล AI ใช้โครง 3 ส่วนที่มี hairline inset divider และ soft pill buttons เท่านั้น ห้ามใส่เส้นคั่นยาวชนขอบหรือปุ่ม bordered bezel แบบหนา.

### Status Notice Pill
- ทรง capsule/pill แบบ Liquid Glass ที่ตัดบรรทัดภาษาไทยได้โดยไม่ตัดท้ายข้อความ error.
- รับคลิกทะลุและไม่แย่ง focus.
- แสดงนานตามความยาวข้อความ โดยข้อความแจ้งปัญหาอยู่ 4 ถึง 10 วินาที และผลสำเร็จอยู่ 2 ถึง 6 วินาที.
  เมื่อผู้ใช้พิมพ์ต่อ ให้หายไปหลังแสดงครบ 2 วินาที และให้ข้อความใหม่แทนข้อความเดิมทันที.
- เก็บปัญหาล่าสุดไว้ใต้บรรทัดสถานะของเมนู P พร้อมเวลา โดยอยู่ในหน่วยความจำเท่านั้น และส่งทุกข้อความให้ VoiceOver.
  ให้เฉพาะข้อความแจ้งปัญหาขัดจังหวะเสียงที่กำลังอ่าน และส่งสัญลักษณ์ปุ่มลัดเป็นคำ.
  VoiceOver ทิ้งประกาศของ Pim เมื่อ cursor ของ VoiceOver อยู่ในแอปอื่น จึงอย่านับว่าส่งแล้วคือผู้ใช้ได้ยิน.
  เมื่อไม่มีหน้าต่างของ Pim ให้ VoiceOver อ่าน เช่นหลัง ⇧⌫ ให้ Pim พูดเองด้วยเสียงของ VoiceOver เฉพาะเมื่อเปิด VoiceOver.
  พูดเฉพาะข้อความสั้นของ Pim เอง ไม่พูดข้อความของผู้ใช้ รอให้หยุดพิมพ์และให้ VoiceOver อ่านจบก่อน และหยุดเมื่อกดปุ่ม.
- เมื่อเปิด Reduce Motion ให้แสดงและซ่อนทันที.
- ผู้ใช้ซ่อนสถานะทั่วไปได้จาก Settings โดยสวิตช์รวมกับสวิตช์ของคำสั่งแก้แป้นและ Undo อยู่ในหน้า General ส่วน Translate กับ Rewrite อยู่ในหน้าของตัวเอง.

### Settings Window

- Voice แยกการเลือกตัวถอดเสียงและไมโครโฟนออกจาก AI Mode และแสดงปุ่มลัดที่ใช้อยู่พร้อมทางไปแก้ที่ Shortcuts.
- Translate & Rewrite เริ่มด้วยสวิตช์ AI Mode และเมนูแบบเลื่อนลงชิดขวาที่แสดงโหมดปัจจุบันและให้เลือกได้สามโหมด ตามด้วยสรุป **แปลภาษา** และ **เรียบเรียงใหม่** ที่วางชื่อโมเดลชิดขวา.
  แยกคำสั้นและข้อความยาวเฉพาะงานแปลที่ใช้คนละโมเดล และแสดงทางดาวน์โหลดครั้งเดียวเมื่อยังไม่มี ChindaMT 4B ในโหมด “ให้ Pim เลือก”.
  โหมดกำหนดเองแสดงตัวเลือกโมเดลหลักของแต่ละงานและเปิดหน้าเลือกแยกตามภาษาได้.
- Local Models รับทางเข้าจาก Voice และ Translate & Rewrite.
  ใช้การ์ดบริการ Apple แยกจากรายการติดตั้งและรายการดาวน์โหลดหรือนำเข้า และแสดงสถานะการเลือกหรือรอคืนพื้นที่ที่แถวของแต่ละโมเดล.

- General เริ่มด้วยการแก้คำผิดแป้นซึ่งเป็นงานหลัก ตามด้วยปุ่มลัดและ Caps Lock และคงไว้สามการ์ด.
- General แสดงคำสั่งจัดการแอป คำยกเว้น และสถิติเป็นแถวเดียวต่อรายการ โดยเปิดรายละเอียดใน sheet เพื่อจำกัดความสูงของหน้าตั้งค่าหลัก.
- รายชื่อแอปใช้คอลัมน์ Pim โหมด และคีย์บอร์ด พร้อมช่องค้นหาและรายการเลื่อนได้.
- หน้า Permissions มีปุ่มเปิดคู่มือตั้งค่าครั้งแรก โดยแยกการช่วยการเข้าถึงกับการบันทึกหน้าจอเป็นสองการ์ด.
- แสดงสิทธิ์แต่ละรายการในแถวเดียว มีทั้งข้อความและไอคอนบอกสถานะ แยกการอนุญาตออกจากการพักและการเริ่มรับปุ่มลัด.
- ใช้แถวร่วมจาก [SettingsView](Sources/TypingAssistant/Settings/SettingsView.swift) และรูปแบบจาก [SettingsStyle](Sources/TypingAssistant/SettingsWindow.swift).
- [ตัวตรวจ UI](scripts/check-ui.swift) ตรวจการใช้ค่ากลางและข้อความสองภาษา ส่วน [SettingsLayoutTests](Tests/TypingAssistantCoreTests/SettingsLayoutTests.swift) ตรวจกรอบจริงและลำดับการใช้งาน.
- ใช้พื้นที่เต็มแถวสำหรับคำอธิบายและให้ขึ้นบรรทัดใหม่ได้เมื่อหน้าต่างแคบ.

## Do's and Don'ts

- ตรวจภาพของพื้นผิวลอยใน Light, Dark, Reduce Transparency และ Reduce Motion.
- วางลิงก์ license ใต้ข้อมูลโมเดลด้านซ้าย ให้ปุ่ม `Download` และ `Move to Trash` อยู่ชิดขวาในแถวของโมเดล.
