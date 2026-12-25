import Foundation

/// A made-up sentence with one word that was typed on the wrong layout.
struct Sample {
  let front: String
  let wrong: String
  let right: String
  let behind: String

  var typed: String { front + wrong + behind }
  var place: NSRange { NSRange(location: front.utf16.count, length: wrong.utf16.count) }
  /// Worked out here and not taken from the writer.
  var wanted: String { front + right + behind }

  /// English words with the Thai layout on, in Thai sentences.
  static let english = [
    ("รือนรแำ", "invoice"),
    ("พำยนพะ", "report"),
    ("แสรำืะ", "client"),
    ("เนนเสำ", "google"),
    ("นดดรแำ", "office"),
    ("นพกำพ", "order"),
    ("ดนพท", "form"),
    ("สรหะ", "list"),
    ("ทฟรส", "mail"),
    ("แนืะพฟแะ", "contract"),
    ("ยพน่ำแะ", "project"),
    ("ดรสำ", "file"),
    ("ทำำะรืเ", "meeting"),
    ("ย้นะน", "photo"),
    ("พำอรำไ", "review"),
    ("หำพอำพ", "server"),
    ("ฟแแนีืะ", "account"),
    ("ยฟหหไนพก", "password"),
    ("กำฟกสรืำ", "deadline"),
    ("หแพำำื", "screen"),
  ]
  /// Thai words with the U.S. layout on, in English sentences.
  static let thai = [
    ("l;ylfu", "สวัสดี"),
    ("wmp", "ไทย"),
    ("-v[86I", "ขอบคุณ"),
    ("ik8k", "ราคา"),
    ("xit=6,", "ประชุม"),
    ("ri6j'ouh", "พรุ่งนี้"),
    ("gvdlki", "เอกสาร"),
    ("'ko", "งาน"),
    ("F8i'dki", "โครงการ"),
    ("ikp'ko", "รายงาน"),
    ("[ibKym", "บริษัท"),
    (";yoouh", "วันนี้"),
    ("dkca", "กาแฟ"),
    ("]^d8hk", "ลูกค้า"),
    ("lyPPk", "สัญญา"),
    ("desof", "กำหนด"),
    ("9i;0", "ตรวจ"),
    ("gfnvo", "เดือน"),
    ("cdhw-", "แก้ไข"),
    ("vkski", "อาหาร"),
  ]

  /// Pairs of different length. A word on the wrong layout keeps its length, so only these show
  /// whether the caret stays with its letters.
  static let other = [
    ("adress", "address"),
    ("tommorow", "tomorrow"),
    ("สวัดี", "สวัสดี"),
    ("กาแฟฟฟ", "กาแฟ"),
    ("pls", "please"),
    ("untill", "until"),
    ("เอกสา", "เอกสาร"),
    ("accomodate", "accommodate"),
    ("ประชุมม", "ประชุม"),
    ("thx", "thanks"),
  ]

  /// Words that begin with a mark on the Thai layout.
  static let marked = [
    ("้ฟอำ", "have"),
    ("้ำพ", "her"),
    ("ืำไ", "new"),
    ("ันี", "you"),
    ("ีย", "up"),
    ("ิั", "by"),
    ("่ีหะ", "just"),
    ("้ำ", "he"),
    ("ำทฟรส", "email"),
    ("ืำปะ", "next"),
  ]

  /// Long English sentences, because macOS corrects those. It leaves these wrong words alone.
  init(helped number: Int) {
    (wrong, right) = Self.thai[(number + number / 20) % 20]
    front =
      ["we said ", "so before that we wrote ", "then we sent them ", "they all know that "][
        (number / 20 + number) % 4]
    behind = " and then we went home and had fish"
  }

  /// Runs through all 60 words, with 5 and with 35 letters behind them. A second round of 50 has
  /// the words with a mark instead of those with another length.
  init(_ number: Int, behind end: String? = nil) {
    let index = (number / 5 * 2 + number % 5 / 2) % 20
    let turn = index + number / 50
    let isThai = number % 5 == 0 || number % 5 == 2
    switch number % 5 {
    case 0, 2: (wrong, right) = Self.english[index]
    case 1, 3: (wrong, right) = Self.thai[index]
    default: (wrong, right) = (number / 50 % 2 == 0 ? Self.other : Self.marked)[number / 5 % 10]
    }
    front =
      isThai
      ? ["อย่าลืมส่ง ", "กำหนด 😀 ", "", "ก่อนอื่นช่วยกันดูเรื่อง "][turn % 4]
      : ["i said ", "ok 😀 ", "", "so before that we wrote "][turn % 4]
    behind =
      end
      ?? (isThai
        ? [" นะคะ", " ให้ลูกค้าก่อนวันศุกร์นี้ด้วยนะครับ"][(turn / 4 + turn) % 2]
        : [" okay", " and then we went home and had fish"][(turn / 4 + turn) % 2])
  }
}
