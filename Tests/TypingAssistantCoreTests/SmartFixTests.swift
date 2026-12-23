import AppKit
import Testing

@testable import TypingAssistant
@testable import TypingAssistantCore

@Test @MainActor func smartFixEditsOnlyWrongSpansAndTogglesOneVerifiedSelection() async {
  let source = "API l;ylfu 16:30"
  let field = TestField("ก่อน 🙂 \(source) หลัง")
  field.selectText(source)
  let commands = CommandController(field: field)
  let settings = Settings(smartFix: true)
  #expect(await commands.perform(.layout, settings: settings) == .replaced)
  #expect(field.view.string == "ก่อน 🙂 API สวัสดี 16:30 หลัง")
  #expect(field.keyboardID == KeyboardLayout.thai.rawValue)
  #expect(await commands.perform(.layout, settings: settings) == .undone)
  #expect(field.view.string == "ก่อน 🙂 API l;ylfu 16:30 หลัง")
  #expect(field.keyboardID == KeyboardLayout.english.rawValue)
  #expect(await commands.perform(.layout, settings: settings) == .replaced)
  #expect(field.view.string == "ก่อน 🙂 API สวัสดี 16:30 หลัง")
}

@Test(arguments: [false, true], [false, true])
@MainActor func smartFixRejectsAnIdenticalSelectionAfterAnEdit(
  waitingForModifiers: Bool, sameLength: Bool
) async {
  let source = "API l;ylfu 16:30"
  let (field, commands) = commandFixture("\(source) \(source)")
  let edited = sameLength ? "\(source) API l;ylfu 17:30" : source
  field.selectText(source)
  func removeFirstOccurrence() {
    field.view.string = edited
    field.selectText(source)
    if sameLength { commands.textDidChange(valueChanged: true) }
  }
  if waitingForModifiers {
    field.useKeyboardTransport()
    var held = true
    field.keyboardModifiers = {
      if held {
        held = false
        return .maskShift
      }
      removeFirstOccurrence()
      return []
    }
  } else {
    Task { @MainActor in removeFirstOccurrence() }
  }
  defer { field.keyboardModifiers = { [] } }
  let status = await commands.perform(.layout, settings: .init(smartFix: true))
  #expect(status == .stale)
  #expect(field.view.string == edited)
  #expect(!commands.hasUndo)
  #expect(field.keyboardID == KeyboardLayout.english.rawValue)
}

@Test @MainActor func smartFixRejectsASelectionMovedAwayAndBackDuringModifierWait() async {
  let source = "API l;ylfu 16:30"
  let input = "\(source) another"
  let (field, commands) = commandFixture(input)
  field.selectText(source)
  var posted = 0
  field.keyboardEvents = { _ in
    posted += 1
    return false
  }
  var held = true
  field.keyboardModifiers = {
    if held {
      held = false
      return .maskShift
    }
    field.selectText("another")
    commands.textDidChange()
    field.selectText(source)
    commands.textDidChange()
    return []
  }
  defer { field.keyboardModifiers = { [] } }
  #expect(await commands.perform(.layout, settings: .init(smartFix: true)) == .stale)
  #expect(posted == 0)
  #expect(field.view.string == input)
  #expect(!commands.hasUndo)
  #expect(field.keyboardID == KeyboardLayout.english.rawValue)
}

@Test(arguments: [
  ("df", "df"), ("df -h", "df -h"), ("df -h /", "df -h /"),
  ("ใช้ df -h ดูพื้นที่", "ใช้ df -h ดูพื้นที่"),
  ("ใช้ df -h /tmp", "ใช้ df -h /tmp"),
  ("df -h /tmp /opt l;ylfu", "df -h /tmp /opt สวัสดี"),
  ("ช่วย df Enter!", "ช่วย กด Enter!"),
  ("ช่วย df Enter. แล้วตอบกลับ", "ช่วย กด Enter. แล้วตอบกลับ"),
  ("เปิดไฟล์ด้วย vi", "เปิดไฟล์ด้วย vi"),
  ("ช่วย df Enter ให้หน่อย", "ช่วย กด Enter ให้หน่อย"),
  ("dfx6j,", "กดปุ่ม"),
  ("API l;ylfu 8%. 16:30 PO-742", "API สวัสดี 8%. 16:30 PO-742"),
  ("API (8%) l;ylfu", "API (8%) สวัสดี"),
  ("API (2.5%) l;ylfu", "API (2.5%) สวัสดี"),
  ("API (1,000.00) l;ylfu", "API (1,000.00) สวัสดี"),
  ("API (API l;ylfu 16:30) l;ylfu", "API (API สวัสดี 16:30) สวัสดี"),
  ("API /tmp/l;ylfu l;ylfu 16:30", "API /tmp/l;ylfu สวัสดี 16:30"),
  ("API l;ylfu! l;ylfu", "API สวัสดี! สวัสดี"),
  ("fu!", "fu!"),
  ("คลิกที่ ,6, ขวาบน", "คลิกที่ มุม ขวาบน"),
  ("ขอบคุณ ]6' ครับ", "ขอบคุณ ลุง ครับ"),
  ("ขอ /kd/y' ด้วย", "ขอ ฝากฝัง ด้วย"),
  ("ขอ /kd ด้วย", "ขอ ฝาก ด้วย"),
  ("ขอให้ /yo ดี", "ขอให้ ฝัน ดี"),
  ("คลิกที่ ,6, ขวาบน แล้วพิมพ์ l;ylfu", "คลิกที่ มุม ขวาบน แล้วพิมพ์ สวัสดี"),
  ("l;ylfu ขอ /kd/y' ด้วย", "สวัสดี ขอ ฝากฝัง ด้วย"),
  ("ขนาด 800x600 l;ylfu", "ขนาด 800x600 สวัสดี"),
  ("API /tmp l;ylfu", "API /tmp สวัสดี"),
  ("API **/tmp** l;ylfu", "API **/tmp** สวัสดี"),
  ("_/tmp_", "_/tmp_"),
  ("ขอ *./tmp* กับ /kd ด้วย", "ขอ *./tmp* กับ ฝาก ด้วย"),
  ("API __../tmp__ l;ylfu", "API __../tmp__ สวัสดี"),
  ("API (***~/tmp***) l;ylfu", "API (***~/tmp***) สวัสดี"),
  ("API ~~/tmp/l;ylfu~~ l;ylfu", "API ~~/tmp/l;ylfu~~ สวัสดี"),
  ("API **/tmp/ไทย/tmp** l;ylfu", "API **/tmp/ไทย/tmp** สวัสดี"),
  ("API：/tmp/ไทย/tmp l;ylfu", "API：/tmp/ไทย/tmp สวัสดี"),
  ("API：/tmp l;ylfu", "API：/tmp สวัสดี"),
  ("API—**/tmp** l;ylfu", "API—**/tmp** สวัสดี"),
  ("API（./tmp） l;ylfu", "API（./tmp） สวัสดี"),
  ("ขอ：/kd ด้วย", "ขอ：ฝาก ด้วย"),
  ("ขอ：/kd/y' ด้วย", "ขอ：ฝากฝัง ด้วย"),
  ("API ~/kd l;ylfu", "API ~/kd สวัสดี"),
  ("API /tmp/ไทย/tmp l;ylfu", "API /tmp/ไทย/tmp สวัสดี"),
  ("ขอ /tmp/ไทย/้ำสสน ด้วย", "ขอ /tmp/ไทย/้ำสสน ด้วย"),
  ("ขอ /home /usr /opt ด้วย", "ขอ /home /usr /opt ด้วย"),
  ("ขอ /kd/ไทย/tmp ด้วย", "ขอ /kd/ไทย/tmp ด้วย"),
  ("ขอ /kd/l;ylfu ด้วย", "ขอ /kd/l;ylfu ด้วย"),
  ("ขอ [v] ด้วย", "ขอ บอล ด้วย"),
  ("API [l;ylfu!] 16:30", "API [สวัสดี!] 16:30"),
  ("[fu!]", "[fu!]"),
  ("🙂 [l;ylfu!!!] dfx6j,", "🙂 [สวัสดี!!!] กดปุ่ม"),
  ("ดู {l;ylfu!} ด้วย", "ดู {สวัสดี!} ด้วย"),
  ("ข้อมูล [yofk] ใจ", "ข้อมูล บันดาล ใจ"),
  ("ทีม [ik:b] ชนะ", "ทีม บราซิล ชนะ"),
  ("ดูแล [ib[k] ผู้ป่วย", "ดูแล บริบาล ผู้ป่วย"),
  ("เมือง [kfk] ใต้ดิน", "เมือง บาดาล ใต้ดิน"),
  ("พัก [y'dtF] ริมทะเล", "พัก บังกะโล ริมทะเล"),
  ("ขอ [^] ด้วย", "ขอ บูล ด้วย"),
  ("ขอ [kl9b] ด้วย", "ขอ บาสติล ด้วย"),
  ("ขอ [688F] ด้วย", "ขอ บุคคโล ด้วย"),
  ("ขอ /^' ด้วย", "ขอ ฝูง ด้วย"),
  ("ขอ /ug-H, ด้วย", "ขอ ฝีเข็ม ด้วย"),
  ("ขอ /yd-, ด้วย", "ขอ ฝักขม ด้วย"),
  ("ขอ /yo.sPj ด้วย", "ขอ ฝันใหญ่ ด้วย"),
  ("ขอ /kd.lj ด้วย", "ขอ ฝากใส่ ด้วย"),
  ("API \"l;ylfu\" 16:30", "API \"สวัสดี\" 16:30"),
  ("API \"8%\" l;ylfu", "API \"8%\" สวัสดี"),
  ("API \"800x600\" l;ylfu", "API \"800x600\" สวัสดี"),
  ("\"fu\"", "\"fu\""),
  ("ล้าง ~/tmp l;ylfu", "ล้าง ~/tmp สวัสดี"),
  ("ดู ../tmp l;ylfu", "ดู ../tmp สวัสดี"),
  ("ดู ./tmp l;ylfu", "ดู ./tmp สวัสดี"),
  ("API /tmp! l;ylfu", "API /tmp! สวัสดี"),
  ("API 2x l;ylfu", "API 2x สวัสดี"),
  ("ขนาด 800x600px l;ylfu", "ขนาด 800x600px สวัสดี"),
  ("API [8] l;ylfu", "API [8] สวัสดี"),
  ("API (8) l;ylfu", "API (8) สวัสดี"),
  ("API (50%) l;ylfu", "API (50%) สวัสดี"),
  ("API [16:50] l;ylfu", "API [16:50] สวัสดี"),
  ("API [8%] l;ylfu", "API [8%] สวัสดี"),
  ("API [.5] l;ylfu", "API [.5] สวัสดี"),
  ("API .5 l;ylfu", "API .5 สวัสดี"),
  ("API .5% l;ylfu", "API .5% สวัสดี"),
  ("API 8o l;ylfu", "API คน สวัสดี"),
  ("8e l;ylfu", "คำ สวัสดี"),
  ("API 9k 9u 0o l;ylfu", "API ตา ตี จน สวัสดี"),
  ("8o", "8o"),
  ("API 0kd l;ylfu", "API จาก สวัสดี"),
  ("API 9km l;ylfu", "API 9km สวัสดี"),
  ("API 8kg l;ylfu", "API 8kg สวัสดี"),
  ("API 8 px, l;ylfu", "API 8 px, สวัสดี"),
  ("API .0 l;ylfu", "API .0 สวัสดี"),
  ("API [8×2] l;ylfu", "API [8×2] สวัสดี"),
  ("API [16×9] l;ylfu", "API [16×9] สวัสดี"),
  ("API [8 px] l;ylfu", "API [8 px] สวัสดี"),
  ("API (50 %) l;ylfu", "API (50 %) สวัสดี"),
  ("🙂 [16×9]  8o\n(50 %)  l;ylfu", "🙂 [16×9]  คน\n(50 %)  สวัสดี"),
  ("API [8 x 2 px] l;ylfu", "API [8 x 2 px] สวัสดี"),
  ("API [8px] l;ylfu", "API [8px] สวัสดี"),
  ("API 8 px l;ylfu", "API 8 px สวัสดี"),
  ("API 8 fu l;ylfu", "API 8 ดี สวัสดี"),
  ("รหัส 8 s]yd", "รหัส 8 หลัก"),
  ("รหัส 8 s]yd l;ylfu", "รหัส 8 หลัก สวัสดี"),
  ("บ้าน 8 s]y'", "บ้าน 8 หลัง"),
  ("API 8 x]k l;ylfu", "API 8 ปลา สวัสดี"),
  ("API 8 l'lyp l;ylfu", "API 8 สงสัย สวัสดี"),
  ("API 8 m]kp l;ylfu", "API 8 ทลาย สวัสดี"),
  ("API [8 s] l;ylfu", "API [8 s] สวัสดี"),
  ("API 8 s. l;ylfu", "API 8 s. สวัสดี"),
  ("API 8 px × 2 px l;ylfu", "API 8 px × 2 px สวัสดี"),
  ("API 8' l;ylfu", "API คง สวัสดี"),
  ("API [8px × 2px] l;ylfu", "API [8px × 2px] สวัสดี"),
  ("API [8×.5] l;ylfu", "API [8×.5] สวัสดี"),
  ("API [8 × 2 ] l;ylfu", "API [8 × 2 ] สวัสดี"),
  ("API [8×2]ไทย l;ylfu", "API [8×2]ไทย สวัสดี"),
  ("ขอ 8b; ด้วย", "ขอ คิว ด้วย"),
  ("API py'8' l;ylfu", "API ยังคง สวัสดี"),
  ("API [68]kdi l;ylfu", "API บุคลากร สวัสดี"),
  ("API 8iv[8]6, l;ylfu", "API ครอบคลุม สวัสดี"),
  ("API 0ib'.0 l;ylfu", "API จริงใจ สวัสดี"),
  ("API .0g]nvd l;ylfu", "API ใจเลือก สวัสดี"),
  ("API -pb[9kg,njv l;ylfu", "API ขยิบตาเมื่อ สวัสดี"),
  ("py'8'", "ยังคง"), ("[68]kdi", "บุคลากร"), (".0g]nvd", "ใจเลือก"),
  ("ohe:6x", "น้ำซุป"), ("-7'-y'", "ขึงขัง"), ("-7'g=nvd", "ขึงเชือก"), ("5,7'm7'", "ถมึงทึง"),
  ("API ohe:6x l;ylfu", "API น้ำซุป สวัสดี"),
  ("API -7'-y' l;ylfu", "API ขึงขัง สวัสดี"),
  ("API -7'g=nvd l;ylfu", "API ขึงเชือก สวัสดี"),
  ("API 5,7'm7' l;ylfu", "API ถมึงทึง สวัสดี"),
  ("API l,6s l;ylfu", "API สมุห สวัสดี"),
  ("API ,9b l;ylfu", "API มติ สวัสดี"),
  ("API [7' l;ylfu", "API บึง สวัสดี"),
  ("API ,'8] l;ylfu", "API มงคล สวัสดี"),
  ("ขอ ohe:6x ด้วย", "ขอ น้ำซุป ด้วย"),
  ("🙂 [8]px  ohe:6x  16:30", "🙂 [8]px  น้ำซุป  16:30"),
  ("API [8]kg l;ylfu", "API [8]kg สวัสดี"),
  ("API [8]px l;ylfu", "API [8]px สวัสดี"),
  ("API [8]m l;ylfu", "API [8]m สวัสดี"),
  ("API '8'px l;ylfu", "API '8'px สวัสดี"),
  ("API [8]kg", "API [8]kg"),
  ("API [8]b l;ylfu", "API [8]b สวัสดี"),
  ("API [8] px l;ylfu", "API [8] px สวัสดี"),
  ("API [8×2] px l;ylfu", "API [8×2] px สวัสดี"),
  ("API [ 8 × 2] px l;ylfu", "API [ 8 × 2] px สวัสดี"),
  ("API *8×2* px l;ylfu", "API *8×2* px สวัสดี"),
  ("API **[8×2]** px l;ylfu", "API **[8×2]** px สวัสดี"),
  ("API _(8 × 2)_ px l;ylfu", "API _(8 × 2)_ px สวัสดี"),
  ("API __8×2__ px, l;ylfu", "API __8×2__ px, สวัสดี"),
  ("API ~~[8×2]~~ px l;ylfu", "API ~~[8×2]~~ px สวัสดี"),
  ("รหัส **8** s]yd", "รหัส **8** หลัก"),
  ("API [8 × 2 ]px l;ylfu", "API [8 × 2 ]px สวัสดี"),
  ("ขนาด ( 8 x 2 ) px, l;ylfu", "ขนาด ( 8 x 2 ) px, สวัสดี"),
  ("[ 8 ] px", "[ 8 ] px"),
  ("API [\u{A0}8×2\u{A0}] px l;ylfu", "API [\u{A0}8×2\u{A0}] px สวัสดี"),
  ("รหัส [ 8 ] s]yd", "รหัส [ 8 ] หลัก"),
  ("API */tmp* **/tmp**, _/tmp_ l;ylfu", "API */tmp* **/tmp**, _/tmp_ สวัสดี"),
  ("API [8] x [2]px l;ylfu", "API [8] x [2]px สวัสดี"),
  ("API zoom:6x l;ylfu", "API zoom:6x สวัสดี"),
  ("API wait:6x l;ylfu", "API wait:6x สวัสดี"),
  ("API ซูม:8b l;ylfu", "API ซูม:8b สวัสดี"),
  ("API 8kg,9kg l;ylfu", "API 8kg,9kg สวัสดี"),
  ("ซูม:6x", "ซูม:6x"),
  ("API -7' l;ylfu", "API -7' สวัสดี"),
  ("API 5,7' l;ylfu", "API 5,7' สวัสดี"),
  ("API [688] l;ylfu", "API [688] สวัสดี"),
  ("API 8o(50%) l;ylfu", "API 8o(50%) สวัสดี"),
  ("API 8o,8km l;ylfu", "API 8o,8km สวัสดี"),
  ("API 9b; 8o l;ylfu", "API ติว คน สวัสดี"),
  ("API 0b; l;ylfu", "API จิว สวัสดี"),
  ("API 8b;ครับ l;ylfu", "API คิวครับ สวัสดี"),
  ("API 8B; l;ylfu", "API 8B; สวัสดี"),
  ("API 8.0b; l;ylfu", "API 8.0b; สวัสดี"),
  ("API 8 B; l;ylfu", "API 8 B; สวัสดี"),
  ("API 8kg; l;ylfu", "API 8kg; สวัสดี"),
  ("API 8s; l;ylfu", "API 8s; สวัสดี"),
  ("API 8b' l;ylfu", "API คิง สวัสดี"),
  ("API 9b;g9viN l;ylfu", "API ติวเตอร์ สวัสดี"),
  ("API 8;k, l;ylfu", "API ความ สวัสดี"),
  ("API (50%)— next l;ylfu", "API (50%)— next สวัสดี"),
  ("API (1,000.00)— l;ylfu", "API (1,000.00)— สวัสดี"),
  ("API [8px]— l;ylfu", "API [8px]— สวัสดี"),
  ("API 8km— l;ylfu", "API 8km— สวัสดี"),
  ("API [8×2]—[8×2] l;ylfu", "API [8×2]—[8×2] สวัสดี"),
  ("API [8×2][8×2] l;ylfu", "API [8×2][8×2] สวัสดี"),
  ("API [8×2](https://example.org) l;ylfu", "API [8×2](https://example.org) สวัสดี"),
  ("API A[8×2] l;ylfu", "API A[8×2] สวัสดี"),
  ("API (8×2)×3 l;ylfu", "API (8×2)×3 สวัสดี"),
  ("API (50 %)) l;ylfu", "API (50 %)) สวัสดี"),
  ("API [8×2](https://example.org)", "API [8×2](https://example.org)"),
  ("API **8km** l;ylfu", "API **8km** สวัสดี"),
  ("API [8 px]、 l;ylfu", "API [8 px]、 สวัสดี"),
  ("API 8o—[8×2]—0kd l;ylfu", "API คน—[8×2]—จาก สวัสดี"),
  ("API ./ l;ylfu", "API ./ สวัสดี"),
  ("API ../ l;ylfu", "API ../ สวัสดี"),
  ("API ~/ l;ylfu", "API ~/ สวัสดี"),
  (
    "The budget can increase by up to 8%. Anything higher requires a new approval.",
    "The budget can increase by up to 8%. Anything higher requires a new approval."
  ),
  ("🙂 l;ylfu  ้ำสสน  https://example.org/l;ylfu", "🙂 สวัสดี  hello  https://example.org/l;ylfu"),
  ("ส่ง ืนกำ ให้ด้วย", "ส่ง node ให้ด้วย"),
  ("hello l;ylfu \u{FFFC}", "hello l;ylfu \u{FFFC}"),
  ("ผมฝึก kung fu ทุกวัน", "ผมฝึก kung fu ทุกวัน"),
  ("git status l;ylfu", "git status สวัสดี"),
])
@MainActor func smartFixPreservesCommandsLiteralsAndExactSpacing(input: String, expected: String)
  async
{
  let (field, commands) = commandFixture(input)
  field.selectText(input)
  let status = await commands.perform(.layout, settings: .init(smartFix: true))
  #expect(field.view.string.utf16.elementsEqual(expected.utf16))
  if expected == input {
    #expect(status == .noSmartFix && !field.replacementStarted)
  } else {
    #expect(status == .replaced)
    #expect(await commands.undo() == .undone)
    #expect(field.view.string.utf16.elementsEqual(input.utf16))
  }
}

@Test @MainActor func smartFixReplaysTheReviewCorpusWithOneUndoPerChange() async throws {
  struct Example: Decodable {
    var id: String
    var policy: String
    var source: String
    var expected: String
  }
  let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("docs/evals/smart-fix-2026-12/observations.jsonl")
  let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
  try #require(lines.count == 220)
  var correct: [String: Int] = [:]
  var missed: [String] = []
  var changed = 0
  let clock = ContinuousClock()
  var elapsed: [Duration] = []
  for line in lines {
    let example = try JSONDecoder().decode(Example.self, from: Data(line.utf8))
    let (field, commands) = commandFixture(example.source)
    field.selectText(example.source)
    let start = clock.now
    let status = await commands.perform(.layout, settings: .init(smartFix: true))
    elapsed.append(start.duration(to: clock.now))
    let after = field.view.string
    if example.policy == "KEEP" || example.policy == "UNSURE" {
      #expect(after.utf16.elementsEqual(example.source.utf16), "Unexpected edit in \(example.id)")
    }
    let group = example.id.split(separator: "-").first
    let key = group == "writer" || group == "reader" ? example.policy : String(group ?? "")
    if after.utf16.elementsEqual(example.expected.utf16) {
      correct[key, default: 0] += 1
    } else {
      missed.append(example.id)
    }
    if after != example.source {
      changed += 1
      #expect(status == .replaced)
      #expect(await commands.undo() == .undone)
      #expect(field.view.string.utf16.elementsEqual(example.source.utf16), "Undo \(example.id)")
    } else {
      #expect(status == .noSmartFix && !field.replacementStarted)
    }
  }
  print(
    "Smart Fix synthetic replay", correct.sorted { $0.key < $1.key }, "undos", changed, "missed",
    missed)
  let sorted = elapsed.dropFirst().sorted()
  print(
    "Smart Fix in an isolated text view, first", elapsed[0], "median", sorted[sorted.count / 2],
    "p95", sorted[sorted.count * 95 / 100])
  #expect(missed.count <= 10)
  #expect(correct["FLIP", default: 0] >= 20)
  #expect(correct["long", default: 0] >= 40)
}
