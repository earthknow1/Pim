# Scripts

คำสั่ง build, test และ native smoke ที่ใช้ประจำอยู่ในหัวข้อ "Build และตรวจสอบ" ของ `docs/reference.md`.
รัน `sh scripts/test-local.sh` บนเครื่องทำงานเพื่อตรวจ Python, Rust, C ABI และบน Mac จะตรวจ UI rules กับ Swift formatting เพิ่มโดยไม่เปิดหน้าต่าง.
ใช้ GitHub Actions สำหรับ CI หรือรัน `sh scripts/test-cloud.sh` เมื่อมี Grok CLI ที่ล็อกอินและตั้งค่า macOS environment ให้ repo แล้ว.
ถ้า Grok ขอให้ยืนยันความเชื่อถือโฟลเดอร์ ให้ตรวจ checkout ก่อนใช้ `grok --trust` ในโฟลเดอร์นั้น.
เลือกโมเดลด้วย `PIM_GROK_MODEL` ได้ โดยค่าเริ่มต้นส่ง `--model default` ให้ Grok Cloud.
สคริปต์ส่งเฉพาะเมื่อ working tree สะอาดและ HEAD ตรงกับ branch บน origin จากนั้นรอรายงานของ agent ประมาณ 30 นาที.
ถ้าหยุดรอ งานบน cloud อาจยังรันอยู่ ให้ใช้ `sh scripts/test-cloud.sh --results bc-ID` เพื่ออ่านผลต่อ.
Grok ใช้ `PIM_TEST_SMALL_DISPLAY=1` เพื่อรันทุกชุดแม้พื้นที่จอสูงไม่ถึง 900 จุด ให้ตรวจ layout จอใหญ่จาก GitHub Actions แยกด้วย.
ผลจาก Grok เป็นรายงานของ agent ให้ตรวจจำนวนเทสต์และรายการที่ข้ามเทียบกับ CI.
บน Mac สำหรับเทสต์โดยเฉพาะ ใช้ `PIM_ISOLATED_MAC=1 sh scripts/test-isolated.sh` ซึ่งเปลี่ยนความละเอียดจอและภาษาคีย์บอร์ด แล้วรัน diagnostics และ native interactions เพิ่มจากชุดหลัก.
ชุดหลักใช้ `sh scripts/test.sh` โดยสคริปต์รันหน้าต่าง Settings ในโปรเซสแยกจาก Swift tests อื่นเพราะเมนู native อาจหยุด run loop ของเทสต์ async ถัดไป.
ชุดหลักพักเทสต์ tutorial และบทฝึกพิมพ์ตอนเปิดแอปครั้งแรกไว้จนกว่าจะออกแบบใหม่ แต่ยังตรวจเส้นทางเปิดแอป การขอสิทธิ์ การแปลงแป้นจริง และ Settings.
บน Mac สำหรับทดสอบ ให้ใช้ `sh scripts/test.sh --tutorial` เพื่อรันกลุ่มที่พักไว้.
ตรวจว่าจบทั้งสองรอบจากบรรทัดสรุปจำนวนเทสต์ รวมทั้งผลทดสอบ Rust และ C ABI.
ไฟล์นี้บันทึกโหมดของ `release.sh`, วิธี rollback, การตรวจ Translation และสิ่งที่อ่านจากคำสั่งแล้วไม่เห็น.

## release.sh

| คำสั่ง | ผล |
| --- | --- |
| `sh scripts/release.sh --bump patch` | เพิ่มเลขรุ่นจาก HEAD ก่อน commit ใช้ `minor` หรือ `major` แทน `patch` ตามลักษณะงาน |
| `sh scripts/release.sh` | สร้างแพ็กเกจ ตรวจลายเซ็น สำรองแอปเดิมชั่วคราว ติดตั้ง เปิดแอป และเก็บ ZIP ไว้เมื่อย้ายจากชื่อเดิม |
| `--allow-worktree` | อนุญาตให้ติดตั้งหรือใช้ `--quit` นอก checkout หลักบน `main` เมื่อ Earth สั่งให้ทดลองโดยตรง |
| `sh scripts/release.sh --allow-downgrade` | ติดตั้งแม้ build ที่ติดตั้งอยู่ใหม่กว่า หรือ commit ที่ติดตั้งอยู่ไม่ใช่ ancestor ของ `HEAD` |
| `--dry-run` | แสดง version, build, source identity, branch, แอปที่ติดตั้ง, process ที่รัน และ bundle ที่ลงทะเบียนไว้ โดยไม่ build หรือเปลี่ยนไฟล์ |
| `--no-install` | build และ package เท่านั้น |
| `--quit` | ส่ง SIGTERM ให้ `TypingAssistant` ทุก process และรอให้ปิดเองโดยไม่ใช้ `kill -9` |
| `--verify` | ตรวจเลขรุ่น build และ commit ของ `/Applications/Pim.app` กับ `HEAD` รวมทั้ง process และ lifecycle log |
| `--requirement <app>` | แสดงเฉพาะบรรทัด `designated =>` และคืนค่า non-zero เมื่อไม่มี |
| `--publish` | ตรวจเงื่อนไขและแสดงคำสั่ง `gh release create` โดยไม่เขียนอะไรออกเครือข่าย ใช้ไฟล์ `Pim-<version>-<build>.dmg` และ `.sha256` ใน `dist/` |
| `--publish --confirm-publish` | สร้าง prerelease บน GitHub เมื่อเงื่อนไขผ่านทั้งหมด โดยไม่ push |

ใน feature branch, linked worktree หรือ detached HEAD ให้ทดสอบและ commit โดยไม่เพิ่มเลขรุ่น.
ใช้ `sh scripts/build-app.sh` เพื่อตรวจ build หรือ `sh scripts/release.sh --no-install` เพื่อตรวจแพ็กเกจโดยไม่รบกวนแอปที่ใช้อยู่.
การติดตั้งและ `--quit` ทำได้ตามปกติเฉพาะใน checkout หลักบน `main`.
การใช้ `--allow-worktree` ยังต้องผ่านการตรวจเลขรุ่นและประวัติ commit ตามเดิม.
หากจะทดลอง commit ที่ไม่ได้เพิ่มเลขรุ่น ต้องขออนุมัติ Earth แยกต่างหากก่อนใช้ `--allow-downgrade` ร่วมด้วย รวมถึงขออนุมัติอีกครั้งหากต้องใช้ตอนกลับมาใช้รุ่นหลัก.

เมื่อ Earth อนุมัติให้รวมงาน ให้ใช้ squash เป็นค่าเริ่มต้น.
บน `main` ใน checkout หลัก ให้เพิ่ม `CFBundleShortVersionString` ใน `Resources/Info.plist` ครั้งเดียวใน commit ที่เปลี่ยนตัวแอป แล้วติดตั้งและตรวจผล.
งานที่เปลี่ยนเฉพาะเอกสาร เทสต์ หรือเครื่องมือโดยไม่กระทบตัวแอป ให้ข้ามการเพิ่มเลขรุ่นและติดตั้ง.
ใช้ `patch` สำหรับแก้บั๊กและบำรุงรักษา ใช้ `minor` เมื่อเพิ่มฟีเจอร์ที่ยังรองรับการใช้งานเดิม และใช้ `major` เมื่อมีการเปลี่ยนที่ไม่รองรับของเดิม.
คำสั่ง `--bump` คำนวณจาก HEAD จึงรันซ้ำก่อน commit ได้โดยไม่เพิ่มเลขสองครั้ง และไม่ stage ไฟล์ให้เอง.
หลัง commit ที่เปลี่ยนตัวแอปบน `main` ใน checkout หลัก ให้รัน `sh scripts/release.sh` แล้วตรวจด้วย `sh scripts/release.sh --verify`.
การติดตั้งปกติจะตรวจเลขรุ่นก่อนสร้างแพ็กเกจและปิดแอปเดิม ส่วนการติดตั้งซ้ำจาก commit เดิมใช้เลขเดิม.
เลข build ยังคำนวณจากจำนวน commit และการติดตั้ง local ไม่สร้าง tag หรือเผยแพร่.

การติดตั้งและ `--verify` พิมพ์ `installed` เมื่อมี process เดียวที่รันจาก `/Applications`, เลขรุ่น build และ commit ของแอปตรงกับที่คาด และ lifecycle log ล่าสุดของ process นั้นมี `accessibilityTrusted=true eventTap=true`.
กรณีอื่นพิมพ์ `failed` พร้อมเหตุผลและคืนค่า 1.
แอปเขียน lifecycle log เมื่อเริ่มรับปุ่มลัดและเมื่อเปิด Settings.
ถ้า `--verify` ไม่พบ log ใน 15 นาทีล่าสุด ให้เปิด Settings แล้วตรวจอีกครั้ง.
การตรวจสิทธิ์ซ้ำจะอ่านสถานะเท่านั้น ไม่เริ่มระบบรับปุ่มลัดหรือปลดพัก.
เมื่อการติดตั้งล้มหรือถูกขัดจังหวะหลังปิดแอปเดิม script พิมพ์คำสั่งเปิดแอปเดิมอีกครั้ง หรือคำสั่ง rollback เมื่อย้ายแอปเดิมไป Trash แล้ว.
เลข build นับ commit ของ `HEAD` จึงเทียบลำดับได้เฉพาะ build บนประวัติเดียวกัน หาก commit ที่ติดตั้งอยู่ไม่ใช่ ancestor ของ HEAD ให้คงแอปเดิมไว้จนกว่า Earth จะอนุมัติให้ใช้ `--allow-downgrade`.
เมื่อ designated requirement ของ build ใหม่ต่างจากแอปที่ติดตั้งอยู่ script หยุดก่อนปิดแอปและพิมพ์ขั้นตอนเปลี่ยน certificate ด้วยมือ เพราะ macOS ผูกสิทธิ์ Accessibility กับ requirement นั้น.

หากพบ `/Applications/Typing Assistant.app` สคริปต์จะตรวจลายเซ็นและ build ของแอปเดิมก่อนย้ายเป็น `/Applications/Pim.app`.
หากพบทั้งสองชื่อหรือมีแอปอื่นใช้ชื่อเดียวกัน สคริปต์จะหยุดก่อนปิดแอป.
ยังใช้ bundle ID `dev.earthknow.TypingAssistant`, executable `TypingAssistant` และที่เก็บข้อมูลเดิม.

เมื่อติดตั้งทับรุ่นเดิม สคริปต์จะสร้าง `<ชื่อเดิม>-<version>-<build>-<commit>-<timestamp>-<id>.zip` ใน `~/Library/Application Support/TypingAssistant/Backups/` และตรวจว่าแตกไฟล์กลับได้ตรงกับแอปเดิม.
เมื่อเปลี่ยนชื่อจาก Typing Assistant สคริปต์จะเก็บ ZIP ที่ตรวจแล้วไว้แม้ติดตั้งสำเร็จ และพิมพ์พาธหลัง `migration backup retained`.
เมื่ออัปเกรดจาก Pim เป็น Pim จะลบเฉพาะ ZIP ที่สร้างในรอบนี้หลังตรวจแอปผ่าน.
ถ้าติดตั้งไม่สำเร็จหลังย้ายแอปเดิม สคริปต์จะเก็บ ZIP ไว้และพิมพ์คำสั่งย้อนกลับ.
การติดตั้งครั้งถัดไปและการเรียก `--verify` แยกจะไม่ลบไฟล์ของรอบที่ล้มเหลว.
เมื่อต้องการย้อนกลับไปใช้ชื่อเดิม ให้ใช้พาธของ ZIP ที่สคริปต์ระบุแทน `<archive>.zip`.
ถ้า ZIP เก็บ Pim อยู่ ให้เปิด `/Applications/Pim.app` ในคำสั่งสุดท้ายแทน.

```sh
sh scripts/release.sh --quit
/usr/bin/trash "/Applications/Pim.app"
ditto -x -k "<archive>.zip" /Applications
open "/Applications/Typing Assistant.app"
```

## ข้อควรรู้ของแต่ละ script

| Script | ใช้เมื่อ | ข้อควรรู้ |
| --- | --- | --- |
| `check-ui.sh` | ตรวจ Swift ด้วย SwiftSyntax จาก Xcode | ตรวจคู่ข้อความและตัวแปรใน Localized รวมถึงขนาด ระยะ และฟอนต์ของ Settings พร้อมกรณีตัวอย่างที่ต้องถูกปฏิเสธ. |
| `test.sh` | รัน Swift Testing | ส่ง `--no-parallel` ทุกครั้งเพราะ test ใช้ AppKit state ร่วมกัน และเพิ่ม path ของ Testing framework เมื่อเครื่องมีเฉพาะ Command Line Tools. |
| `source-identity.sh` | พิมพ์ค่าที่ build ฝังใน `TACommitHash` | ต่อท้าย `-dirty.<fingerprint>` เมื่อ ไฟล์ SwiftPM, Cargo, `rust`, native runtime, `Sources`, `Resources` หรือ `scripts` ต่างจาก `HEAD` รวมถึงไฟล์ untracked และไฟล์ที่ ignore เพราะ SwiftPM compile ทุกไฟล์ในโฟลเดอร์ target โดยไม่ดูสถานะ git แต่ไม่นับ `.DS_Store`. |
| `build-app.sh` | สร้าง `dist/Pim.app` | ตั้ง `CFBundleVersion` เป็นจำนวน commit ของ `HEAD` ถ้าต้องลองหลายชุดจาก commit เดียวกันให้ตั้ง `PIM_TRIAL=1`, `2` และต่อไป จะได้เลขอย่าง `371.2` โดยไม่ต้องเพิ่ม commit เปล่า, หยุดเมื่อไม่มี certificate เว้นแต่ตั้ง `ALLOW_ADHOC_SIGNING=1` และหยุดเมื่อ resource เป็น Git LFS pointer. ลงลายเซ็นแอปและตัวรันทุกตัวด้วย hardened runtime และหยุดเมื่อตัวรันใดไม่มี hardened runtime หรือมาจากทีมอื่น เพราะ Pim จะไม่เปิดตัวรันนั้น แอปที่แพ็กแล้วจึงต่อ debugger ไม่ได้ ให้ใช้ `swift build` เมื่อต้อง debug อย่าลงลายเซ็นซ้ำด้วย `codesign --force --deep` เพราะจะล้างชื่อและ hardened runtime ของตัวรัน. |
| `assemble-keyboard.sh` | รวมไฟล์ Pim Keyboard ที่คอมไพล์แล้วและลงนาม | ทั้งสองคำสั่ง build ใช้ร่วมกัน โดย `build-app.sh` จะเก็บแป้นไว้ที่ `Contents/Helpers/Pim Keyboard.app` ให้ผู้ใช้เลือกติดตั้งจากหน้าทดลอง |
| `build-keyboard.sh` | สร้าง `dist/Pim Keyboard.app` แยกสำหรับตรวจแป้นพิมพ์ | ใช้รุ่นและรหัส commit เดียวกับแอปหลัก |
| `install-keyboard.sh` | ติดตั้งแป้นที่ลงนามแล้วในบัญชีปัจจุบัน | เก็บสำเนาเดิมไว้และยังไม่เลือกแป้น |
| `keyboard-source.swift` | ตรวจแป้นด้วย `swift scripts/keyboard-source.swift status` | ใช้คำสั่ง `register`, `enable`, `select`, `restore` หรือ `disable` เพื่อทดสอบแยกขั้นตอนในระบบที่ได้รับอนุญาต |
| `package-app.sh` | สร้าง DMG | เรียก `build-app.sh` ก่อนทุกครั้ง และเขียนไฟล์ `.sha256` ที่ตรวจได้ด้วย `shasum -a 256 -c` จากในโฟลเดอร์ `dist`. |
| `generate-icon.swift` | สร้าง iconset จาก [Pim.svg](../Resources/Pim.svg) | `build-app.sh` เรียกให้เอง. |
| `build-langslip.sh` | สร้างทรัพยากรออฟไลน์ของ Smart Fix พร้อม LICENSE และ NOTICE จากซอร์ส GitHub ที่ตรึง revision กับ SHA-256 | ใช้ Bun 1.3.11 เฉพาะเมื่อต้องสร้างทรัพยากรใหม่ โดยไม่ติดตั้งแพ็กเกจชื่อเดียวกันจาก npm. |
| `build-voice.sh` | สร้างตัวรัน Lomasub และแนบไลบรารี MLX พร้อมใบอนุญาตในแอปบน Apple silicon | เรียกจาก `build-app.sh` และตรวจ SHA-256 ของแพ็กเกจ MLX ก่อนใช้งาน โดยไม่รวมไฟล์โมเดลในแอป. ถ้าลายเซ็นไม่มีทีม เช่น build แบบ ad hoc ตัวรันจะได้ [entitlement ยกเว้น library validation](../native/voice/adhoc.entitlements) เพื่อโหลด MLX ได้. |
| [Pim Voice Lab](voice-lab/README.md) | อัดเสียงทีละบทและวัดคุณภาพ Voice บน Mac | เปิด `voice-lab/Record.command` สำหรับบทสั้น หรือ `voice-lab/Record Long.command` สำหรับบทความยาวสองคน ใช้ `voice-lab/voice.py` เพื่อตรวจผลผ่าน Lomasub และช่องข้อความจริง |
| `test-lomasub.py` | ตรวจผลถอดเสียงสังเคราะห์ไทยปนอังกฤษและตัวเลขผ่านตัวรันที่แพ็กแล้ว | ส่งพาธ `PimLomasub` และโฟลเดอร์ชุดประเมินที่มี `hf` กับ `trim1.wav` ตามลำดับ ดู[วิธีตรวจ Voice](../docs/reference.md#ตรวจ-voice). |
| `build-layout-model.swift` | สร้าง `layout-thai.lm` และ `layout-english.lm` ใหม่จาก corpus นอก repo | ไฟล์ `.lm` เก็บใน Git LFS จึงต้อง `git lfs pull` ก่อน build และ corpus เดิมให้ไฟล์เดิมทุก byte ตามวิธีใช้ที่หัวไฟล์. |
| `build-layout-engine-data.py` | รวมข้อมูลของ engine ใหม่เป็น `engine.bin` พร้อม `NOTICE.txt` | ส่งพาธโฟลเดอร์ `data/` ที่ port แยกออกจาก engine ต้นแบบ ข้อมูลเดิมให้ไฟล์เดิมทุก byte. |
| `native-smoke.swift` | ทดสอบ event tap, Accessibility และการสลับภาษาคีย์บอร์ดกับ TextEdit จริง | หา notice panel จาก process แรกที่มี bundle identifier `dev.earthknow.TypingAssistant` จึงต้องเปิดแอปไว้ instance เดียว. |
| `usage-count.swift` | พิมพ์ตาราง Usage count หรือล้างด้วย `--reset` | อ่านและล้างเฉพาะคีย์ `usageCounts` กับ `usageCountsSince` ของ `dev.earthknow.TypingAssistant` โดยไม่แตะค่าอื่น และตัวนับเก็บเฉพาะจำนวนครั้ง. |
| `capture-settings.swift` | ถ่ายหน้าต่าง Settings ที่ติดตั้งไว้เป็น PNG หนึ่ง pane | ต้องให้สิทธิ์ Screen Recording และ Accessibility กับ terminal เอง (script ไม่ขอสิทธิ์แทน), ต้องเปิดแอปไว้ instance เดียว, และตั้ง `EVID` ชี้โฟลเดอร์ evidence ที่มี `renders/sizes.txt` เว้นแต่ใช้ `--size keep`. |

## ตรวจ Translation

เปิดใช้งานชุดทดสอบเพิ่มเติมเฉพาะเมื่อมีรุ่นที่ติดตั้งไว้และตัวรันที่ build จากซอร์สเดียวกัน.
ตั้ง `TA_LOCAL_MODEL_HELPER` เป็นพาธเต็มของ `Contents/Helpers/TypingAssistantModel` และ `TA_LOCAL_MODEL_DIRECTORY` เป็นโฟลเดอร์โมเดล.
ใช้ `TA_AI_OPTIONS_SMOKE=1` กับ `directedTranslationsAndRewriteStylesUseInstalledModels` เพื่อตรวจโมเดลเสริม และ `TA_MULTILINGUAL_APPLE_SMOKE=1` กับ `appleUsesTheRequestedTargetAndToneOnDevice` เมื่อมีชุดภาษาไทย อังกฤษ และญี่ปุ่นบนเครื่อง.
รัน `nativePickersKeepTheSelectionAndUseTheChosenOptions` แยกด้วย `TA_QUICK_NATIVE=1` เพื่อทดสอบเมนูจริงที่ต้องใช้ WindowServer.

### Quick Actions

การทดสอบปกติใช้คลิปบอร์ดแยกและเหตุการณ์คีย์จำลอง โดยไม่เปิด event tap.
ทดสอบหน้าต่างจริงเพิ่มเติมเมื่อจอปลดล็อกด้วย `TA_QUICK_NATIVE=1 sh scripts/test.sh --filter quickInputPanel`.
ตั้ง `TA_QUICK_THEME=dark` และ `TA_SETTINGS_RENDER_DIR` เป็นโฟลเดอร์ที่สร้างไว้แล้วเพื่อเก็บภาพหน้าต่างทดสอบ.
ตั้ง `TA_QUICK_OCR=1` เพื่อให้ Vision อ่านภาพตัวอย่าง 7 ภาษาบน Mac ที่รองรับ.
ใช้ `TA_QUICK_NATIVE=1` และ `TA_SETTINGS_RENDER_DIR` กับ `quickPanelPreservesDrag` เพื่อตรวจขอบเงา การรับคลิก และการคืนโฟกัสหลังแก้ข้อความ.
ตั้ง `TA_QUICK_MODELS=1` พร้อม `TA_LOCAL_MODEL_DIRECTORY` และ `TA_LOCAL_MODEL_HELPER` เพื่อแปลและเกลาทั้งสองภาษาด้วยโมเดลแนะนำที่ติดตั้งไว้แล้ว.

### ตรวจการแปลจากหน้าจอและการเกลา

ใช้ตัวรันที่ build จากซอร์สเดียวกันกับแอปที่ทดสอบ.

```sh
export TA_LOCAL_MODEL_DIRECTORY="$HOME/Library/Application Support/dev.earthknow.TypingAssistant/Models"
export TA_LOCAL_MODEL_HELPER="/Applications/Pim.app/Contents/Helpers/TypingAssistantModel"
TA_OCR_HELPER="$(dirname "$TA_LOCAL_MODEL_HELPER")/PimOCR" \
  sh scripts/test.sh --filter ocrRecoveryRunsTheRealWorker
TA_SCREENSHOT_NATIVE=1 sh scripts/test.sh --filter screenshotNativeRegion
TA_LOCAL_WORKFLOW_SMOKE=1 sh scripts/test.sh --filter localTranslationWorkflowWith
```

ชุดแปลจากจอใช้หน้าต่างข้อความสังเคราะห์ ต้องปลดล็อกจอและให้สิทธิ์บันทึกหน้าจอกับโปรแกรมที่รันทดสอบก่อน.
ทดสอบการกู้ OCR ด้วย `PimOCR` จาก build เดียวกัน จากนั้นตรวจการแปลจากหน้าจอสามรอบในโปรเซสเดียวตาม[วิธีตรวจซ้ำ](../docs/verification/screenshot-translation.md).
การตรวจจากหน้าจอใช้ Apple Translation แบบ lowLatency เมื่อพร้อม และต้องติดตั้ง ChindaMT 4B GGUF สำหรับการแปลหลายย่อหน้าที่มีตัวเลข รายการ และโดเมน.
ชุดสุดท้ายใช้ ChindaMT 4B GGUF สำหรับแปลและ Gemma 4 E2B ANE สำหรับเกลา.
การเริ่ม Core ML ครั้งแรกอาจใช้เวลาหลายนาที ให้รันทีละชุด.

### ตรวจผลก่อนเพิ่มโมเดลข้อความ

ก่อนเปิดให้เลือกโมเดลใหม่หรือเปลี่ยนน้ำหนัก ให้รัน [benchmark และตรวจคำตอบ](../docs/reference.md#การให้คะแนนและการตัดสินใจเลือกโมเดล) เทียบกับรุ่นที่ใช้อยู่ในงานเดียวกัน.
เก็บผลจากโจทย์สังเคราะห์ที่ใช้ตัดสินเป็น JSON ใน `docs/evals/model-benchmarks/<model-id>.json` โดยใช้รหัสเดียวกับในแอป.
เมื่อปรับรุ่นเดิมให้เทียบกับน้ำหนักก่อนหน้า ถ้าเพิ่มรหัสใหม่ให้เทียบกับ ChindaMT 4B GGUF ที่ใช้ในโหมดแนะนำ.
หากโหมดแนะนำเปลี่ยน ให้เปลี่ยนตัวเทียบในสคริปต์พร้อมกับการปรับเส้นทางที่เกี่ยวข้อง.

- `incumbent` และ `candidate` ระบุ `id`, `revision` ของ GGUF หรือ `null` สำหรับแพ็กนำเข้า, `bytes` และ `sha256` ให้ตรงกับไฟล์ที่ทดสอบ.
- `task` เป็น `translation` หรือ `rewrite` พร้อม `criteria`, `build`, `mode` และ `method` ที่ระบุวิธีรันและให้คะแนนแบบปิดชื่อโมเดล.
- `cases` เป็นรายการโจทย์ที่มี `id` ไม่ซ้ำ พร้อม `source`, `instruction` และ `check` ชุดเดียวกันสำหรับทั้งสองรุ่น.
  แต่ละข้อมีผล `incumbent` และ `candidate` อย่างละหนึ่งชุด.
- ผลที่ตอบได้เก็บ `output` และ `score` โดยให้ 2 เมื่อพร้อมส่ง 1 เมื่อต้องเกลา และ 0 เมื่อความหมายผิดสำคัญ.
  หากคะแนนต่ำกว่า 2 ให้เขียนเหตุผลใน `note`.
  หากตอบไม่ได้ให้เก็บ `failure` กับคะแนน 0 เพื่อให้ข้อดังกล่าวอยู่ในตัวหารและนับแยกจากคำตอบผิดความหมาย.
  ระบุเวลาใน `ms` ได้.

รันจากโฟลเดอร์โครงการโดยมีประวัติ Git ครบ.
CI รันทั้งสองคำสั่ง และขั้นสร้างแพ็กเกจจะตรวจผลที่บันทึกไว้อีกครั้งโดยไม่ดาวน์โหลดหรือเรียกโมเดล.

```sh
python3 scripts/test-check-model-benchmarks.py
python3 scripts/check-model-benchmarks.py
```

ตัวตรวจนับจำนวนคำตอบพร้อมส่งและข้อผิดพลาดสำคัญจากแต่ละคู่.
ผู้ตรวจยังต้องทวนว่าใช้โมเดลจริงตามที่ระบุ เก็บครบทุกข้อ และให้คะแนนตามเกณฑ์เดียวกัน.
ยกเว้นเฉพาะไฟล์เดิมของ ChindaMT 4B GGUF และ Gemma 4 E2B IT ANE ที่รหัส รุ่น และแฮชตรงกับฐานเดิม.

### Selection

ก่อน native smoke ให้ปลดล็อกจอ เปิด Pim เพียง instance เดียว เปิดใช้การแปล และตรวจว่าชุดภาษาไทยกับอังกฤษของ Apple ติดตั้งแล้ว.
เปิดเอกสารสมมติใน TextEdit และตรวจปุ่มลัดกับการตั้งค่า Translate ก่อนรัน.
หาก precondition ไม่ตรง ให้บันทึกว่าไม่ได้ทดสอบแทนการสรุปว่าผ่าน.

```sh
rtk proxy touch .scratch/native-smoke.txt
rtk proxy open -a TextEdit .scratch/native-smoke.txt
rtk proxy swift scripts/native-smoke.swift translation
```

โหมดนี้ตรวจการแทน Selection ไทยและอังกฤษ พร้อมขอบเขตข้อความ Unicode และ Undo.
ผลผ่านไม่รับรองความถูกต้องทางความหมายของคำแปล.
คืน preferences และ input source ที่เปลี่ยนเพื่อทดสอบเมื่อจบ รวมถึงเมื่อ script หยุดกลางคัน.
บันทึก source identity, วิธีเขียนผล, preconditions และผลแต่ละรอบแยกจากผลของ build เดิม.
