import AppKit
import TypingAssistantCore

enum AppLanguage: String, CaseIterable {
  case system, thai, english

  var label: Localized {
    switch self {
    case .system: S.languageSystem
    case .thai: S.languageThai
    case .english: S.languageEnglish
    }
  }
}

/// Paired copy for the menu bar, Settings and notices.
struct Localized {
  let th: String
  let en: String
  init(_ th: String, _ en: String) {
    self.th = th
    self.en = en
  }
  @MainActor var s: String { Preferences.resolvedLanguage == .thai ? th : en }
  @MainActor func callAsFunction(_ arguments: CVarArg...) -> String {
    String(format: s, arguments: arguments)
  }
}

/// Shared strings. Copy used by a single view can live next to that view.
enum S {
  /// macOS 27.3 moved the permission to a page with another name and other steps. The Thai text
  /// keeps Apple’s English names until the Thai ones are known.
  @TaskLocal static var accessMoved = ControlAccess.canBePartial

  // Menu bar and status
  static let ready = Localized("พร้อมทำงาน", "Ready")
  static var needsAccessibility: Localized {
    accessMoved
      ? Localized(
        "เพิ่ม Pim ใน System & App Protection Override ที่การตั้งค่าระบบ เพื่อใช้ปุ่มลัดและแก้ข้อความ",
        "Add Pim to System & App Protection Override in System Settings to use shortcuts and edit text."
      )
      : Localized(
        "เปิดสิทธิ์การช่วยการเข้าถึงให้ Pim ในการตั้งค่าระบบ เพื่อใช้ปุ่มลัดและแก้ข้อความ",
        "Allow Accessibility for Pim in System Settings to use shortcuts and edit text.")
  }
  /// Only macOS 27.3 and later can give access to single apps, so this uses its button names.
  static let someAppsOnly = Localized(
    "Pim ยังไม่ได้รับอนุญาตให้ใช้กับทุกแอป ปุ่มลัดจึงใช้ไม่ได้ ในการตั้งค่าระบบ ถ้ามี Pim ในรายการ ให้ลบด้วยปุ่ม − แล้วเพิ่มใหม่ โดยเลือก Override System Protections",
    "Pim isn’t allowed for all apps, so shortcuts won’t work. In System Settings, remove Pim with − if it’s listed, then add it and choose Override System Protections."
  )
  @MainActor static func accessProblem(_ access: ControlAccess) -> String {
    access == .someApps ? someAppsOnly.s : needsAccessibility.s
  }
  static let pause = Localized("พัก Pim", "Pause Pim")
  static let resume = Localized("ใช้ Pim ต่อ", "Resume Pim")
  static var openPermissionMenu: Localized {
    accessMoved
      ? Localized(
        "เปิด System & App Protection Override…", "Open System & App Protection Override…")
      : Localized("เปิดการตั้งค่าการช่วยการเข้าถึง…", "Open Accessibility Settings…")
  }
  static let retry = Localized("ลองเริ่ม Pim อีกครั้ง", "Retry starting Pim")
  static let stopped = Localized(
    "Pim ยังรับปุ่มลัดไม่ได้ กด “ลองเริ่ม Pim อีกครั้ง” ในเมนู Pim",
    "Pim isn’t receiving shortcuts. Choose “Retry starting Pim” in the Pim menu.")
  static let disabledInApp = Localized(
    "ปิด Pim ในแอปนี้อยู่", "Pim is off in this app")
  static let disableIn = Localized("ปิด Pim ใน %@", "Turn off Pim in %@")
  static let enableIn = Localized("เปิด Pim ใน %@", "Turn on Pim in %@")
  static let paused = Localized("พัก Pim อยู่ · ไม่อ่านข้อความ", "Pim is paused and isn’t reading text")
  static let settingsMenu = Localized("การตั้งค่า…", "Settings…")
  static let copiedTextBusy = Localized(
    "คลิปบอร์ดกำลังใช้งานอยู่ ลองอีกครั้ง", "The clipboard is busy. Try again.")
  static let busyShortcut = Localized(
    "Pim ยังไม่ว่าง เลยไม่ได้แก้ข้อความ ลองกดอีกครั้ง", "Pim was busy. No edit was made. Try again.")
  static let windowChanged = Localized(
    "หน้าต่างเปลี่ยนไปก่อนที่ Pim จะอ่าน ลองอีกครั้ง",
    "The window changed before Pim could read it. Try again.")
  static let protectedCopy = Localized(
    "คลิปบอร์ดอาจมีรหัสผ่านหรือข้อมูลชั่วคราว ถ้าต้องการแทนที่ ให้กด Copy ในหน้าต่างผล",
    "The clipboard may hold a password or temporary item. To replace it, click Copy in the result."
  )
  static let quit = Localized("ออกจาก Pim", "Quit Pim")
  static let redoHint = Localized("✓ %@ · กด %@ เพื่อทำซ้ำ", "✓ %@ · %@ to redo")
  static let undoHint = Localized("✓ %@ · กด %@ เพื่อคืนข้อความ", "✓ %@ · %@ to undo")

  /// A command whose shortcut is off has no key to offer.
  @MainActor static func confirmation(
    _ message: String, _ hint: Localized, _ shortcut: Shortcut
  ) -> String {
    shortcut == .unassigned ? "✓ " + message : hint(message, shortcut.title)
  }

  static let fieldEditable = Localized(
    "กดปุ่มลัดแล้ว Pim จะลองแก้ให้ แต่บอกล่วงหน้าไม่ได้ว่าจะถูก อ่านทวนทุกครั้ง",
    "Pim will try a fix here when you use the shortcut, but can’t promise it will be right. Check your text every time."
  )
  static let fieldNothingBefore = Localized(
    "Pim ไม่พบข้อความก่อนเคอร์เซอร์ ถ้าตรงนั้นมีข้อความอยู่แล้ว แปลว่า Pim แก้คำที่พิมพ์ในช่องนี้ไม่ได้",
    "Pim can’t find any text before the cursor. If there is some, Pim can’t fix typing in this field."
  )
  static let fieldUnconfirmed = Localized(
    "Pim ไม่รู้ว่าการแก้ครั้งก่อนในช่องนี้ถูกหรือไม่ อ่านทวนข้อความ รวมถึงบรรทัดบนกับบรรทัดล่าง ก่อนกดปุ่มลัดอีก",
    "Pim couldn’t tell whether the last fix in this field was right. Check your text, including the lines above and below, before using the shortcut again."
  )
  static let fieldNone = Localized(
    "ยังไม่พบช่องข้อความที่ Pim อ่านได้",
    "Pim can’t find a readable text field")
  static let fieldUnsupported = Localized(
    "Pim หาเคอร์เซอร์ตรงนี้ไม่เจอ จึงอาจแก้คำที่เพิ่งพิมพ์ไม่ได้ ลองเลือกเฉพาะคำที่ผิดก่อนกดปุ่มลัด",
    "Pim can’t find the cursor here, so it may not be able to fix what you just typed. Select only the wrong word before using the shortcut."
  )
  static let fieldSecure = Localized(
    "Pim ไม่อ่านข้อความในช่องรหัสผ่านหรือเมื่อเปิด Secure Input",
    "Pim doesn’t read password fields or text protected by Secure Input.")
  static let fieldSecureSince = Localized(
    "Pim ช่วยไม่ได้ตอนนี้ เพราะ Secure Input เปิดค้างมาตั้งแต่ตอนใช้ %@",
    "Pim can’t help right now. Secure Input has been on since you used %@.")

  // Command results
  static let replaced = Localized("แทนที่แล้ว", "Replaced")
  static let undone = Localized("คืนข้อความเดิมแล้ว", "Restored")
  static let fieldNotReady = Localized(
    "Pim ยังอ่านช่องพิมพ์ไม่ได้ ถ้าเพิ่งเปิดแอป ให้รอสักครู่แล้วลองอีกครั้ง",
    "Pim couldn’t read the field. If you just opened the app, wait a moment and try again.")
  static let unavailable = Localized(
    "ใช้คำสั่งนี้กับข้อความหรือช่องนี้ไม่ได้ ถ้าเลือกไว้ยาวมาก ลองเลือกให้สั้นลง",
    "Pim can’t use this command on this text or field. If you selected a lot, try a shorter part.")
  static let noSelection = Localized(
    "เลือกข้อความก่อนใช้คำสั่งนี้", "Select text before using this command.")
  static let nothingToConvert = Localized(
    "ไม่มีข้อความก่อนเคอร์เซอร์ ลองเลือกข้อความแล้วกดปุ่มลัดอีกครั้ง",
    "There’s no text before the cursor. Select text and try the shortcut again.")
  static let unconvertibleSelection = Localized(
    "แก้ข้อความส่วนนี้ไม่ได้ ลองเลือกเฉพาะคำที่พิมพ์ผิดแป้น",
    "Pim couldn’t convert this selection. Select just the mistyped words and try again.")
  static let noInsertionPoint = Localized(
    "Pim หาตำแหน่งเคอร์เซอร์ไม่ได้ ลองเลือกข้อความแล้วกดปุ่มลัดอีกครั้ง",
    "Pim can’t locate the cursor. Select the text and try the shortcut again.")
  static let keyboardElsewhere = Localized(
    "Pim ยังไม่ได้แก้อะไร เพราะอีกหน้าต่างกำลังรับการพิมพ์อยู่ คลิกช่องข้อความแล้วลองอีกครั้ง",
    "Pim didn’t change anything because another window has the keyboard. Click in your text and try again."
  )
  static let terminalMarks = Localized(
    "Pim แก้คำไทยที่มีสระหรือวรรณยุกต์บนล่างในเทอร์มินัลไม่ได้ ลบคำนั้นแล้วพิมพ์ใหม่",
    "Pim can’t safely fix Thai words with vowel or tone marks in a terminal. Delete the word and type it again."
  )
  static let lineBelow = Localized(
    "แก้ท้ายบรรทัดไม่ได้ เพราะมีบรรทัดอยู่ข้างล่าง", "Can’t edit a line end with a line below it.")
  static let lineUnclear = Localized(
    "ไม่รู้ว่าบรรทัดนี้จบตรงไหน จึงไม่ได้แก้", "Can’t find where this line ends. No change.")
  static let singleLineOnly = Localized(
    "ช่องนี้แก้ได้ทีละบรรทัด", "Only one line at a time in this field.")
  static let caretElsewhere = Localized(
    "วางเคอร์เซอร์ต่อท้ายคำนั้น แล้วลองใหม่", "Put the cursor right after the word.")
  static let objectInTheWay = Localized(
    "มีรูปหรือชื่อที่แท็กไว้คั่นอยู่ จึงไม่ได้แก้", "A picture or mention is in the way.")
  static let noFieldAnswer = Localized(
    "แอปนี้ตอบช้าเกินไป ลองอีกครั้ง", "The app was too slow. Try again.")
  static let selectionLeft = Localized(
    "คำอาจยังถูกเลือกอยู่ กด → ก่อนพิมพ์ต่อ", "The word may be selected. Press → first.")
  static let noUndo = Localized("ไม่มีข้อความให้คืน", "Nothing to undo")
  static let undoTextChanged = Localized(
    "คืนข้อความเดิมไม่ได้ เพราะข้อความที่ Pim แก้ไว้เปลี่ยนไปแล้ว",
    "Pim can’t undo this change because the replacement has been edited.")
  static let cancelled = Localized("ยกเลิกแล้ว", "Cancelled")
  static let undeterminedLanguage = Localized(
    "Pim ยังระบุภาษาไม่ได้ ลองเลือกข้อความให้ยาวขึ้น",
    "Pim couldn’t identify the language. Try selecting more text.")
  static let quickActionsDraftOpen = Localized(
    "คำสั่งด่วน (Quick Actions) ยังมีข้อความที่พิมพ์ค้างอยู่ คัดลอกข้อความนั้นถ้าอยากเก็บ ปิดหน้าต่างคำสั่งด่วน แล้วลองอีกครั้ง",
    "Quick Actions still holds your unfinished text. Copy it if you need it, then close Quick Actions and try again."
  )
  static let translationUnsupported = Localized(
    "แปลระหว่างสองภาษานี้ไม่ได้ ถ้าเป็นไทยกับอังกฤษ ลองเปลี่ยนโมเดลที่การตั้งค่า Pim › แปลและเรียบเรียงใหม่",
    "Pim can’t translate between these languages. For Thai and English, try another model in Pim Settings › Translate & Rewrite."
  )
  static let preparingLanguages = Localized(
    "ต้องดาวน์โหลดชุดภาษาก่อน ถ้า macOS ถาม ให้กดอนุญาต แล้วแปลอีกครั้งเมื่อเสร็จ",
    "Language files need to download first. If macOS asks, allow it, then translate again when it finishes."
  )
  static let prepareTranslationTitle = Localized(
    "ดาวน์โหลดชุดภาษาสำหรับแปล", "Download translation languages")
  static let prepareTranslationDetail = Localized(
    "อนุญาตให้ macOS ดาวน์โหลดชุดภาษา แล้วลองแปลอีกครั้ง",
    "Allow macOS to download the language files, then try translating again.")
  static let aiUnavailable = Localized(
    "Apple Intelligence ยังไม่พร้อมบน Mac เครื่องนี้ ลองเลือกโมเดลอื่นที่การตั้งค่า Pim › แปลและเรียบเรียงใหม่",
    "Apple Intelligence isn’t available on this Mac. Try another model in Pim Settings › Translate & Rewrite."
  )
  static let stale = Localized(
    "ยกเลิกแล้ว เพราะข้อความหรือตำแหน่งเปลี่ยนไป ลองเลือกข้อความอีกครั้ง",
    "The text or selection changed. Select the text again to retry.")
  static let failed = Localized(
    "ทำคำสั่งนี้ไม่สำเร็จ ข้อความยังเหมือนเดิม ลองอีกครั้ง",
    "The command failed. Your text wasn’t changed. Try again.")
  static let unverified = Localized(
    "Pim ไม่แน่ใจว่าแก้ข้อความสำเร็จหรือไม่ ตรวจข้อความก่อนลองใหม่ ครั้งนี้ใช้ “คืนข้อความเดิม” ไม่ได้",
    "Pim couldn’t verify the edit. Check the text before retrying. Pim can’t undo this change.")

  // Settings sections and groups
  static let general = Localized("ทั่วไป", "General")
  static let permissionsPane = Localized("สิทธิ์การเข้าถึง", "Permissions")
  static let aiPane = Localized("แปลและเรียบเรียงใหม่", "Translate & Rewrite")
  static let voicePane = Localized("พิมพ์ด้วยเสียง", "Voice")
  static let captureTextPane = Localized("คัดลอกจากจอ", "Capture Text")
  static let shortcuts = Localized("ปุ่มลัด", "Shortcuts")
  static let sectionsLabel = Localized("หมวดการตั้งค่า", "Settings sections")
  static let search = Localized("ค้นหาการตั้งค่า", "Search settings")
  static let searchNoResults = Localized(
    "ไม่พบการตั้งค่า ลองใช้คำค้นอื่น", "No settings found. Try a different search.")
  static let back = Localized("ย้อนกลับ", "Back")
  static let forward = Localized("ไปข้างหน้า", "Forward")
  static let navigation = Localized("ย้อนกลับและไปข้างหน้า", "Back and forward")
  static let openShortcuts = Localized("ตั้งค่าปุ่มลัด…", "Edit shortcuts…")
  static let copyVersion = Localized("คัดลอกเวอร์ชันและเลขบิลด์ของ Pim", "Copy Pim version and build")

  static let essentialsGroup = Localized("การพิมพ์", "Typing")
  static let capsLock = Localized("ลดเวลาหน่วงของ Caps Lock", "Reduce Caps Lock delay")
  static let capsLockDetail = Localized(
    "ถ้าตั้งค่าอื่นขณะเปิด Pim ค่านั้นจะอยู่ต่อ เมื่ออัปเกรดโดยเปิดตัวเลือกนี้ไว้ ถ้าไม่มีบันทึกเดิม ค่า 0 ที่ตั้งเองอาจกลับเป็นค่าปกติ ถ้า Pim ปิดกะทันหันหรือคืนค่าไม่ทัน 2 วินาที ให้เปิดแล้วออกอีกครั้ง หรือรีสตาร์ท Mac การสลับภาษาด้วย Caps Lock อาจยังช้าเหมือนเดิม",
    "Pim keeps a different delay you set while it runs. If you upgrade with this on and Pim has no saved value, a delay of 0 you set yourself may revert to normal. After a crash or a wait of over two seconds at quit, open and quit Pim again or restart your Mac. Switching languages with Caps Lock may still be slow."
  )
  static let capsLockSummary = Localized(
    "Caps Lock จะไวขึ้นในทุกแอปขณะเปิด Pim โดยปกติจะคืนค่าเดิมเมื่อออก",
    "Makes Caps Lock faster in every app while Pim is open. Pim normally restores the delay when you quit."
  )
  static let capsLockFailed = Localized(
    "ตั้งค่า Caps Lock ไม่สำเร็จ ลองอีกครั้ง", "Couldn’t change the Caps Lock setting. Try again.")

  static let autoFix = Localized("แก้ผิดแป้นอัตโนมัติ", "Auto-fix wrong keyboard layout")
  static let autoFixDetail = Localized(
    "Pim ตรวจคำบน Mac แม้ปิด AI ดูหรือล้างคำที่แก้ล่าสุดได้ในหน้าทดลอง ประวัติจะหายไปเมื่อออกจาก Pim",
    "Pim checks words on this Mac, even with AI off. Review or clear recent corrections in Labs. The history clears when you quit Pim."
  )

  static let spelling = Localized("ตรวจคำสะกด", "Check spelling")
  static let spellingDetail = Localized(
    "แนะนำคำที่สะกดผิดขณะพิมพ์ เลือกเปิดภาษาไทย ภาษาอังกฤษ หรือทั้งสองภาษา",
    "Suggest spelling corrections as you type. Turn on Thai, English, or both."
  )

  static let aiEnabled = Localized("เปิดใช้คำสั่ง AI", "Enable AI commands")
  static let aiPurpose = Localized(
    "แปลและเรียบเรียงข้อความบน Mac รวมถึงแปลข้อความในภาพ",
    "Translate and rewrite text on this Mac, including text in images."
  )
  static let captureTextEnabled = Localized("เปิดใช้การคัดลอกจากจอ", "Enable Capture Text")
  static let captureTextPurpose = Localized(
    "ลากครอบพื้นที่บนจอเพื่อคัดลอกข้อความในนั้น ไม่ต้องเปิดคำสั่ง AI",
    "Drag over an area of the screen to copy its text. AI commands can stay off."
  )
  static let aiEnabledSummary = Localized(
    "เลือกข้อความ หรือเปิดคำสั่งด่วนเพื่อพิมพ์ วางข้อความ หรือวางรูป",
    "Use selected text or open Quick Actions to type, paste text, or paste an image."
  )
  static let aiEnabledDetail = Localized(
    "ถ้าเลือกโมเดลของ Apple แล้วใช้ Apple Intelligence ไม่ได้ Pim จะลองแปลด้วย Apple Translation",
    "If Apple Intelligence is unavailable, Pim tries Apple Translation when an Apple model is selected."
  )

  static let perAppKeyboardGroup = Localized("การตั้งค่าแยกตามแอป", "App-specific settings")
  static let perAppKeyboardDetail = Localized(
    "ถ้าปิด Pim ในแอปไหน Pim จะไม่แก้คำ ไม่รับปุ่มลัด และไม่ใช้ AI ในแอปนั้น แต่ยังสลับภาษาคีย์บอร์ดตามที่ตั้งไว้",
    "When Pim is off in an app, it won’t fix typing, take shortcuts or use AI there. It still switches to the keyboard language you set."
  )
  static let perAppKeyboardRow = Localized(
    "ภาษาคีย์บอร์ดเมื่อเปิดใช้แอป", "Keyboard language when switching to this app")
  static let perAppKeyboardSummary = Localized(
    "“ค่าเริ่มต้น” แก้คำตามที่ตั้งในหน้าทั่วไป และไม่สลับภาษาคีย์บอร์ด “ที่ใช้ล่าสุด” กลับไปใช้ภาษาคีย์บอร์ดครั้งก่อนของแอปนั้น",
    "“Default” follows General and leaves the keyboard language alone. “Last used” switches back to the language you last used in that app."
  )
  static let statistics = Localized("สถิติการใช้งาน", "Usage statistics")
  static let exceptions = Localized("คำยกเว้น", "Word exceptions")
  static let done = Localized("เสร็จสิ้น", "Done")
  static let cancel = Localized("ยกเลิก", "Cancel")
  static let perAppAssistant = Localized("เปิดใช้ Pim", "Enable Pim")
  static let keyboardDefault = Localized("ค่าเริ่มต้น", "Default")
  static let perAppKeyboardEmpty = Localized("ยังไม่มีแอป", "No apps yet")
  static let perAppKeyboardAdd = Localized("เพิ่มแอป…", "Add App…")
  static let remove = Localized("ลบ", "Remove")

  static let systemGroup = Localized("ระบบ", "System")
  static let statusMessages = Localized("ข้อความสถานะ", "Status messages")
  static let macOSAccessGroup = Localized("สิทธิ์ของ macOS", "macOS access")
  static let openPermissionSetup = Localized(
    "เปิดคู่มือตั้งค่าสิทธิ์…", "Open Permission Setup…")
  static let languageGroup = Localized("ภาษาของแอป", "App language")
  static let languageSystem = Localized("ตาม macOS", "Follow macOS")
  static let languageThai = Localized("ไทย", "Thai")
  static let languageEnglish = Localized("อังกฤษ", "English")
  static let languageDetail = Localized(
    "ปุ่มและข้อความในหน้าต่างแปล เรียบเรียงใหม่ และคำสั่งด่วนเป็นภาษาอังกฤษเสมอ",
    "Buttons and messages in the Translate, Rewrite and Quick Actions windows stay in English."
  )
  static let loginItem = Localized("เปิด Pim เมื่อเข้าสู่ระบบ", "Open Pim at login")
  static let loginItemDetail = Localized(
    "เปิด Pim เมื่อคุณเข้าสู่ระบบ macOS", "Open Pim when you log in to macOS")
  static let loginApproval = Localized(
    "อนุญาตให้เปิด Pim ได้ที่การตั้งค่าระบบ → ทั่วไป → รายการเข้าสู่ระบบ",
    "Allow Pim in System Settings → General → Login Items.")
  static let loginFailed = Localized(
    "ตั้งค่าให้เปิด Pim เมื่อเข้าสู่ระบบไม่ได้ ตรวจว่า Pim อยู่ใน Applications แล้วลองอีกครั้ง",
    "Couldn’t set up Open at Login. Check that Pim is in Applications and try again.")
  static var permissionGroup: Localized {
    accessMoved
      ? Localized("System & App Protection Override", "System & App Protection Override")
      : Localized("การช่วยการเข้าถึง", "Accessibility")
  }
  static var permissionDetail: Localized {
    accessMoved
      ? Localized(
        "ให้ Pim ควบคุม Mac ได้ทั้งเครื่อง เห็นทุกปุ่มที่กดและข้อมูลในทุกแอป Pim ต้องใช้เพื่อรับปุ่มลัดและแก้ข้อความตรงที่คุณพิมพ์",
        "Lets Pim control your whole Mac and see every key you press and the data in every app. Pim needs this to catch its shortcuts and fix text where you type."
      )
      : Localized(
        "ใช้ปุ่มลัด อ่านและแก้ข้อความในแอปอื่น",
        "Use shortcuts and read and edit text in other apps.")
  }
  static let addPim = Localized(
    "กด + เลือก Pim แล้วกด Override System Protections",
    "Click +, choose Pim, then click Override System Protections.")
  static let addPimAgain = Localized(
    "ถ้ามี Pim ในรายการ ให้ลบด้วยปุ่ม − แล้วเพิ่มใหม่ โดยเลือก Override System Protections",
    "Remove Pim with − if it’s listed, then add it and choose Override System Protections.")
  static let screenPermission = Localized("การบันทึกหน้าจอ", "Screen Recording")
  static let screenPermissionDetail = Localized(
    "แปลหรือคัดลอกข้อความเฉพาะบริเวณที่ลากเลือกบน Mac โดยไม่บันทึกภาพ",
    "Translate or copy text from the selected area on this Mac without saving the image.")
  static let screenPermissionTranslate = Localized(
    "แปลข้อความเฉพาะบริเวณที่ลากเลือกบน Mac โดยไม่บันทึกภาพ",
    "Translate text from the selected area on this Mac without saving the image.")
  static let screenPermissionCopy = Localized(
    "คัดลอกข้อความเฉพาะบริเวณที่ลากเลือกบน Mac โดยไม่บันทึกภาพ",
    "Copy text from the selected area on this Mac without saving the image.")
  static let requestScreenPermission = Localized("ขอสิทธิ์…", "Request Access…")
  static let openPermission = Localized("เปิดการตั้งค่าระบบ…", "Open System Settings…")
  static let recheckPermission = Localized("ตรวจอีกครั้ง", "Check again")
  static let permissionGranted = Localized("อนุญาตแล้ว", "Granted")
  static let permissionMissing = Localized(
    "ยังไม่ได้อนุญาต", "Not granted")
  static let permissionSomeApps = Localized("ไม่ครบทุกแอป", "Not all apps")

  // Shortcuts page
  static let shortcutInstruction = Localized(
    "คลิกปุ่มลัดแล้วกดชุดใหม่ หรือกด “ปิดปุ่มลัด” กด Esc เพื่อยกเลิก",
    "Click a shortcut, then press new keys or Turn Off. Esc cancels.")
  static let layoutGroup = Localized("แก้และคืนข้อความ", "Corrections & undo")
  static let aiShortcutsGroup = Localized("AI และการจับภาพหน้าจอ", "AI & screen capture")
  static let shortcutFor = Localized("ปุ่มลัด %@", "Shortcut for %@")
  static let shortcutDefaults = Localized("ปุ่มลัดเริ่มต้น", "Default shortcuts")
  static let shortcutOff = Localized("ปิดอยู่", "Off")
  static let turnOffShortcut = Localized("ปิดปุ่มลัด", "Turn Off")
  static let resetShortcuts = Localized("คืนค่าปุ่มลัดทั้งหมด…", "Reset all shortcuts…")
  static let resetShortcutsDetail = Localized(
    "ใช้ปุ่มลัดเริ่มต้นของ Pim กับทุกคำสั่ง รวมถึงพิมพ์ด้วยเสียง",
    "Restore the default shortcuts for every command, including Voice.")
  static let shortcutTaken = Localized(
    "“%@” ใช้ปุ่มลัดนี้อยู่แล้ว เลือกปุ่มอื่นหรือปิดปุ่มลัดของคำสั่งนั้นก่อน",
    "“%@” already uses this shortcut. Choose another one or turn that one off first.")
  static let shortcutKept = Localized(
    "“%@” ปิดอยู่ แต่ยังเก็บปุ่มลัดนี้ไว้ เลือกปุ่มอื่น หรือเปิดฟีเจอร์นั้นเพื่อเปลี่ยนปุ่ม",
    "“%@” is off but keeps this shortcut. Choose another one, or turn that feature on to change it."
  )
  static let recording = Localized("กดชุดปุ่มใหม่…", "Press new keys…")
  static let shortcutRejected = Localized("ใช้ชุดปุ่มนี้ไม่ได้", "Unavailable shortcut")
  static let shortcutRejectedHelp = Localized(
    "เลือกชุดปุ่มที่ยังไม่มีคำสั่งอื่นใช้ และกด Control, Option, Shift หรือ Command ร่วมด้วยอย่างน้อยหนึ่งปุ่ม",
    "Choose an unused shortcut with Control, Option, Shift, or Command.")
}

extension CommandStatus {
  @MainActor var message: String {
    switch self {
    case .resultReady: Localized("ผลลัพธ์พร้อมแล้ว", "Result ready").s
    case .modelUnavailable:
      Localized(
        "โมเดล AI ที่เลือกยังใช้ไม่ได้ ตรวจที่การตั้งค่า Pim › แปลและเรียบเรียงใหม่",
        "The selected AI model isn’t available. Check Pim Settings › Translate & Rewrite."
      ).s
    case .modelFailed:
      Localized(
        "โมเดล AI ทำข้อความนี้ไม่สำเร็จ ลองใช้ข้อความสั้นลง หรือเปลี่ยนโมเดลที่การตั้งค่า Pim › แปลและเรียบเรียงใหม่",
        "The AI model’s result wasn’t usable. Try a shorter text, or another model in Pim Settings › Translate & Rewrite."
      ).s
    case .modelInputTooLong:
      Localized(
        "ข้อความยาวเกินไปสำหรับโมเดลนี้ ลองเลือกข้อความสั้นลง",
        "This selection is too long for the model. Select a shorter passage."
      ).s
    case .replaced: S.replaced.s
    case .undone: S.undone.s
    case .unavailable: S.unavailable.s
    case .noSelection: S.noSelection.s
    case .nothingToConvert: S.nothingToConvert.s
    case .noSmartFix:
      Localized("ไม่พบคำที่น่าจะพิมพ์ผิดแป้น", "No obvious keyboard layout mistakes found").s
    case .unconvertibleSelection: S.unconvertibleSelection.s
    case .noUndo: S.noUndo.s
    case .undoTextChanged: S.undoTextChanged.s
    case .noInsertionPoint: S.noInsertionPoint.s
    case .keyboardElsewhere: S.keyboardElsewhere.s
    case .terminalMarks: S.terminalMarks.s
    case .lineBelow: S.lineBelow.s
    case .lineUnclear: S.lineUnclear.s
    case .singleLineOnly: S.singleLineOnly.s
    case .caretElsewhere: S.caretElsewhere.s
    case .objectInTheWay: S.objectInTheWay.s
    case .noFieldAnswer: S.noFieldAnswer.s
    case .selectionLeft: S.selectionLeft.s
    case .stale: S.stale.s
    case .cancelled: S.cancelled.s
    case .failed: S.failed.s
    case .undeterminedLanguage: S.undeterminedLanguage.s
    case .translationUnsupported: S.translationUnsupported.s
    case .alreadyInTargetLanguage:
      Localized(
        "ข้อความเป็นภาษาที่เลือกอยู่แล้ว ลองเลือกอีกภาษา",
        "The text is already in that language. Choose the other language."
      ).s
    case .translationMismatch:
      Localized(
        "ยังใช้ผลนี้ไม่ได้ เพราะบางอย่างไม่ตรงกับต้นฉบับ เช่น ตัวเลข ลิงก์ หรือคำในคลังศัพท์ ลองทำทีละย่อหน้า",
        "Pim didn’t use this result. A number, link or glossary term doesn’t match the original. Try one paragraph at a time."
      ).s
    case .preparingLanguages: S.preparingLanguages.s
    case .aiUnavailable: S.aiUnavailable.s
    case .unverified: S.unverified.s
    case .clipboardProtected:
      Localized(
        "ยังไม่ได้แก้อะไร เพราะตรงนี้ต้องใช้คลิปบอร์ด แต่ที่คัดลอกไว้อาจเป็นรหัสผ่าน คัดลอกอย่างอื่นแล้วลองอีกครั้ง",
        "Nothing was changed. Pim needs the clipboard here, and what you copied may be a password. Copy something else and try again."
      ).s
    }
  }
}

/// Floating panels stay English in every App language, so both take their copy from here.
extension CommandStatus {
  func panelMessage(for action: ShortcutAction, fromImage: Bool = false) -> String {
    switch self {
    case .undeterminedLanguage:
      switch action {
      case .translation: "Choose a language in the To menu or add more text."
      case .check: "Check reads English. Select at least two English words."
      default: "Add more text so Pim can identify the language."
      }
    case .modelInputTooLong:
      "This text is too long for the model. Try a shorter passage."
    case .modelUnavailable, .aiUnavailable:
      "The AI model isn’t available. Check Pim Settings › Translate & Rewrite."
    case .preparingLanguages:
      "Language files need to download first. If macOS asks, allow it, then try again."
    case .translationUnsupported:
      "This model can’t translate between these two languages. Choose another model in Pim Settings › Translate & Rewrite."
    case .alreadyInTargetLanguage:
      "This text is already in the selected language. Choose the other language under To."
    case .translationMismatch:
      fromImage
        ? "Pim didn’t use this result. Numbers, links, codes or glossary terms don’t match the text read from the image. Check that text, then try again."
        : "Pim didn’t use this result. Numbers, links, codes or glossary terms don’t match the original. Try one paragraph at a time."
    case .modelFailed, .failed:
      "The model couldn’t produce a usable result. Try a shorter passage or a different model."
    default: "Couldn’t process this text. Edit it or try again."
    }
  }
}

enum AppVersion {
  static var display: String { display(info: Bundle.main.infoDictionary ?? [:]) }

  static func display(info: [String: Any]) -> String {
    guard let version = info["CFBundleShortVersionString"] as? String, !version.isEmpty else {
      return "dev"
    }
    return version
  }

  @MainActor static func copy(
    info: [String: Any] = Bundle.main.infoDictionary ?? [:], to pasteboard: NSPasteboard = .general
  ) {
    let release = "Pim \(display(info: info))"
    let build = (info["CFBundleVersion"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    let text = build.map { "\(release) (Build \($0))" } ?? release
    pasteboard.clearContents()
    pasteboard.setString(text, forType: .string)
  }
}
