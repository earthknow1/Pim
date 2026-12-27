import AppKit
import Testing

@testable import TypingAssistantCore

@Test func plainExceptionsMatchOnlyWholeWords() {
  let words: Set<String> = ["a0", "z9"]
  for saved in [words, words.union([""]), words.union(["A0"]), ["a0", "\tz9\n"]] {
    let exceptions = LayoutExceptions(words: saved)
    #expect(exceptions.words == words)
    #expect(exceptions.protectedRanges(in: "(A0) z9x") == IndexSet(integersIn: 0..<4))
    #expect(exceptions.protectedRanges(in: "Z9") == IndexSet(integersIn: 0..<2))
  }
}

@Test(arguments: ["8iy[", "wmp🙂8iy", "wmp\u{200B}8iy", "e\u{301}"])
func oneSpecialSpellingAmongPlainExceptions(word: String) {
  let exceptions = LayoutExceptions(words: LayoutExceptions.standard.union([word]))
  let token = "(\(word))"
  #expect(exceptions.protectedRanges(in: token) == IndexSet(integersIn: 0..<token.utf16.count))
}

@Test @MainActor func autoLoadsExceptionsOnlyForACandidate() {
  let (field, commands) = commandFixture("l;ylf")
  var loads = 0
  func exceptions() -> LayoutExceptions {
    loads += 1
    return LayoutExceptions(words: ["l;ylfu"])
  }

  commands.typed("u", layout: .english)
  field.insert("u")
  #expect(commands.detect(.auto, exceptions: exceptions()) == nil)
  #expect(loads == 0)

  commands.typed(" ", layout: .english)
  field.insert(" ")
  #expect(commands.detect(.auto)?.converted == "สวัสดี ")
  #expect(commands.detect(.auto, exceptions: exceptions()) == nil)
  #expect(loads == 1)
  #expect(!commands.hasCandidate)
}

@Test(arguments: [
  ("dfx6j,!", "DFX6J,"),
  (#"df -h "/tmp/path l;ylfu""#, "df"),
])
@MainActor func exceptionsKeepPunctuatedWordsAndQuotedPathsIntact(input: String, word: String)
  async
{
  let exceptions = LayoutExceptions(words: [word])
  let (field, commands) = commandFixture(input)
  field.selectText(input)
  let settings = Settings(smartFix: true, exceptions: exceptions)
  #expect(await commands.perform(.layout, settings: settings) == .noSmartFix)
  #expect(field.view.string == input && !field.replacementStarted)

  let (editor, auto) = commandFixture("")
  for key in input + " " {
    auto.typed(String(key), layout: .english)
    editor.insert(String(key))
  }
  #expect(auto.detect(.auto, exceptions: .init(words: [])) != nil)
  #expect(auto.detect(.auto, exceptions: exceptions) == nil)
}

@Test @MainActor func exceptionsStopAtWordAndArgumentBoundaries() async {
  let exceptions = LayoutExceptions(words: ["df", "8iy["])
  let input = "🙂 (8iy[) df -h '/tmp/path l;ylfu' /opt l;ylfu\ndfx6j,"
  let result = await LayoutDetection.smartConversion(input, exceptions: exceptions)
  #expect(result?.text == "🙂 (8iy[) df -h '/tmp/path l;ylfu' /opt สวัสดี\nกดปุ่ม")
}

@Test(arguments: ["\"", "'"], ["\n", "\r\n", "\u{85}", "\u{2028}", "\u{2029}"])
@MainActor func unfinishedCommandPathEndsAtNewline(quote: String, newline: String) async {
  let prefix = "df -h \(quote)/tmp/path l;ylfu\(newline)"
  let result = await LayoutDetection.smartConversion(prefix + "ช่วย df Enter ให้หน่อย")
  #expect(result?.text == prefix + "ช่วย กด Enter ให้หน่อย")
}

@Test @MainActor func punctuationOnlyExceptionSurvivesOuterPunctuation() async {
  let input = "[], l;ylfu"
  let saved = await LayoutDetection.smartConversion(input, exceptions: .init(words: ["[]"]))
  #expect(saved?.text == "[], สวัสดี")
  let removed = await LayoutDetection.smartConversion(input, exceptions: .init(words: []))
  #expect(removed?.text == "บลม สวัสดี")
}

@MainActor private func autoCandidate(
  _ text: String, exceptions: LayoutExceptions = .init(), layout: KeyboardLayout = .english
) -> LayoutCandidate? {
  let (field, commands) = commandFixture("")
  for key in text {
    commands.typed(String(key), layout: layout)
    field.insert(String(key))
  }
  return commands.detect(.auto, exceptions: exceptions)
}

@Test(arguments: [
  ("df l;ylfu ", LayoutExceptions(), NSRange(location: 3, length: 7), "สวัสดี "),
  ("df -h l;ylfu ", LayoutExceptions(), NSRange(location: 6, length: 7), "สวัสดี "),
  ("wmp l;ylfu ", LayoutExceptions(words: ["wmp"]), NSRange(location: 4, length: 7), "สวัสดี "),
  (
    #"df -h "/tmp/path l;ylfu" l;ylfu "#, LayoutExceptions(), NSRange(location: 25, length: 7),
    "สวัสดี "
  ),
  ("df l;ylfu 8iy[ ", LayoutExceptions(), NSRange(location: 3, length: 12), "สวัสดี ครับ "),
])
@MainActor func autoConvertsEligibleSuffixAfterProtectedRanges(
  input: String, exceptions: LayoutExceptions, range: NSRange, converted: String
) {
  let found = autoCandidate(input, exceptions: exceptions)
  #expect(found?.range == range)
  #expect(found?.converted == converted)
}

@Test @MainActor func autoAcceptsEligibleSuffixWithoutTouchingProtectedCommand() async {
  let (field, commands) = commandFixture("")
  for key in "df l;ylfu " {
    commands.typed(String(key), layout: .english)
    field.insert(String(key))
  }
  #expect(commands.detect(.auto)?.range == NSRange(location: 3, length: 7))
  #expect(await commands.acceptDetection() == .replaced)
  #expect(field.view.string == "df สวัสดี ")
}

@Test @MainActor func autoKeepsProtectedTrailingWordsIntact() {
  #expect(autoCandidate(#"df -h "/tmp/path l;ylfu" "#) == nil)
  #expect(autoCandidate("wmp ", exceptions: .init(words: ["wmp"])) == nil)
}

@Test(arguments: [
  (";[],' l;ylfu", LayoutExceptions(words: ["[]"]), "วบลมง สวัสดี"),
  ("[], l;ylfu", LayoutExceptions(words: [","]), "บลม สวัสดี"),
  ("[], l;ylfu", LayoutExceptions(words: ["["]), "บลม สวัสดี"),
  (";8iy[ l;ylfu", LayoutExceptions(words: ["8iy["]), "วครับ สวัสดี"),
  ("-8iy[ l;ylfu", LayoutExceptions(words: ["8iy["]), "ขครับ สวัสดี"),
  (";[],' l;ylfu", LayoutExceptions(words: [" "]), "วบลมง สวัสดี"),
  (";[],' l;ylfu", LayoutExceptions(words: [" ", "[]"]), "วบลมง สวัสดี"),
  ("[]- l;ylfu", LayoutExceptions(words: ["-"]), "บลข สวัสดี"),
])
@MainActor func punctuatedExceptionsOnlyMatchWholeTokens(
  input: String, exceptions: LayoutExceptions, expected: String
) async {
  let result = await LayoutDetection.smartConversion(input, exceptions: exceptions)
  #expect(result?.text == expected)
}

@Test(arguments: [
  ("8iy[", LayoutExceptions(words: ["8iy["]), "8iy["),
  ("8iy[!", LayoutExceptions(words: ["8iy["]), "8iy[!"),
  ("(8iy[)", LayoutExceptions(words: ["8iy["]), "(8iy[)"),
  ("8iy[.", LayoutExceptions(words: ["8iy["]), "8iy[."),
  ("8iy[,", LayoutExceptions(words: ["8iy["]), "8iy[,"),
  ("dfx6j,!", LayoutExceptions(words: ["dfx6j,"]), "dfx6j,!"),
  ("(dfx6j,)", LayoutExceptions(words: ["dfx6j,"]), "(dfx6j,)"),
  ("“8iy[.” l;ylfu", LayoutExceptions(words: ["8iy["]), "“8iy[.” สวัสดี"),
  ("(“8iy[!”). l;ylfu", LayoutExceptions(words: ["8iy["]), "(“8iy[!”). สวัสดี"),
  ("“dfx6j,”", LayoutExceptions(words: ["dfx6j,"]), "“dfx6j,”"),
  (" [], l;ylfu", LayoutExceptions(words: ["[]"]), " [], สวัสดี"),
  ("(,) l;ylfu", LayoutExceptions(words: [","]), "(,) สวัสดี"),
  ("\",\" l;ylfu", LayoutExceptions(words: [","]), "\",\" สวัสดี"),
])
@MainActor func punctuatedExceptionsKeepLiteralOuterPunctuation(
  input: String, exceptions: LayoutExceptions, expected: String
) async {
  let result = await LayoutDetection.smartConversion(input, exceptions: exceptions)
  #expect((result?.text ?? input) == expected)
}

@Test(arguments: [
  ("ก\u{0E38}\u{0E48}", "ก\u{0E48}\u{0E38}"),
  ("\u{0E38}\u{0E48}", "\u{0E48}\u{0E38}"),
  ("café", "cafe\u{301}"),
])
@MainActor func wrappedExceptionsKeepTheTypedCanonicalSpelling(first: String, second: String) async
{
  for (saved, typed) in [(first, second), (second, first)] {
    let exceptions = LayoutExceptions(words: [saved + "l;ylfu!"])
    let prefix = "🙂 l;ylfu "
    let token = "(\(typed)l;ylfu!)"
    let input = prefix + token + " l;ylfu"
    let protection = exceptions.protection(in: input)
    let start = prefix.utf16.count
    let end = start + token.utf16.count
    #expect(protection.ranges == IndexSet(integersIn: start..<end))
    #expect(protection.punctuation == IndexSet([start, end - 1]))
    let result = await LayoutDetection.smartConversion(input, exceptions: exceptions)
    let expected = "🙂 สวัสดี " + token + " สวัสดี"
    #expect(result?.text.utf16.elementsEqual(expected.utf16) == true)
  }
}

@Test(arguments: [
  ("café!", "(cafe\u{301}?)"),
  ("café!", "(cafe\u{301}!}"),
  ("café!", "(xcafe\u{301}!)"),
  ("café!", "(cafe!)"),
  ("\u{0E38}\u{0E48}!", "(\u{0E48}\u{0E38}!}"),
  ("ก\u{0E48}\u{0E49}!", "(ก\u{0E49}\u{0E48}!)"),
  ("file!", "(\u{FB01}le!)"),
])
func wrappedExceptionsRejectDifferentSpellingsAndWrappers(saved: String, token: String) {
  #expect(LayoutExceptions(words: [saved]).protectedRanges(in: token).isEmpty)
}

@Test(arguments: [
  (#"df -h "./path l;ylfu""#, "df -h \"./path l;ylfu\" สวัสดี"),
  (#"df -h "../path l;ylfu""#, "df -h \"../path l;ylfu\" สวัสดี"),
  (#"df -h "~/path l;ylfu""#, "df -h \"~/path l;ylfu\" สวัสดี"),
  ("df -h './path l;ylfu'", "df -h './path l;ylfu' สวัสดี"),
  ("df -h '../path l;ylfu'", "df -h '../path l;ylfu' สวัสดี"),
  ("df -h '~/path l;ylfu'", "df -h '~/path l;ylfu' สวัสดี"),
])
@MainActor func quotedRelativeAndHomePathsStayProtected(path: String, expected: String) async {
  let input = path + " l;ylfu"
  let result = await LayoutDetection.smartConversion(input)
  #expect(result?.text == expected)
  let auto = autoCandidate(path + " l;ylfu ")
  #expect(auto?.range == NSRange(location: path.utf16.count + 1, length: 7))
  #expect(auto?.converted == "สวัสดี ")
  #expect(autoCandidate(path + " ") == nil)
}

@Test @MainActor func nonBreakingSpaceSeparatesDfKeyPress() async {
  let input = "ช่วย df\u{00A0}Enter ให้หน่อย"
  let result = await LayoutDetection.smartConversion(input)
  #expect(result?.text == "ช่วย กด\u{00A0}Enter ให้หน่อย")
}

@Test(arguments: [#"df -h "/yo 1"/kd"#, "df -h '/yo 1'/kd"])
@MainActor func exceptionsProtectTheEntireQuotedArgument(path: String) async {
  #expect(autoCandidate(path + " ") == nil)
  let candidate = autoCandidate(path + " l;ylfu ")
  #expect(candidate?.source == "l;ylfu ")
  #expect(candidate?.converted == "สวัสดี ")
  let smart = await LayoutDetection.smartConversion(path + " l;ylfu")
  #expect(smart?.text == path + " สวัสดี")
}

@Test(arguments: ["\u{200B}", "\u{FFFC}", "\u{FEFF}"])
@MainActor func exceptionsRespectEditorBoundaries(marker: String) async {
  let input = "ก่อน" + marker + "wmp"
  let saved = LayoutExceptions(words: ["wmp"])
  #expect(autoCandidate(input + " ", exceptions: saved) == nil)
  let result = await LayoutDetection.smartConversion(input + " l;ylfu", exceptions: saved)
  if marker == "\u{FFFC}" {
    #expect(result == nil)
  } else {
    #expect(result?.text == input + " สวัสดี")
  }
}

@Test(arguments: ["\u{200B}", "\u{FEFF}", "\u{FFFC}"])
@MainActor func quotedPathsAndKeyNamesStopAtEditorBoundaries(marker: String) async {
  for start in ["df -h \"/tmp/test", "df -h '/tmp/test", "df -h \"/tmp/test\\"] {
    let prefix = start + marker
    #expect(autoCandidate(prefix + "8iy[ ")?.converted == "ครับ ")
    if marker != "\u{FFFC}" {
      let smart = await LayoutDetection.smartConversion(prefix + "8iy[ ")
      #expect(smart?.text == prefix + "ครับ ")
    }
  }
  if marker != "\u{FFFC}" {
    let result = await LayoutDetection.smartConversion("ช่วย df Enter" + marker + " ให้หน่อย")
    #expect(result?.text == "ช่วย กด Enter" + marker + " ให้หน่อย")
  }
}

@Test(arguments: [
  "wmp🙂", "🙌🏽wmp", "👩‍💻wmp🙂", "wmp🇹🇭", "wmp❤", "wmp☺", "©wmp", "wmp™",
])
@MainActor func exceptionsKeepWholeWordsBesideEmoji(word: String) async {
  let result = await LayoutDetection.smartConversion(
    word + " l;ylfu", exceptions: .init(words: ["WMP"]))
  #expect(result?.text == word + " สวัสดี")
}

@Test(arguments: [#"df -h --file="/tmp/path l;ylfu""#, #"df -h "/tmp/a""b l;ylfu""#])
@MainActor func commandPathsKeepQuotedArgumentsIntact(path: String) async {
  let answer = await LayoutDetection.smartConversion(path + " l;ylfu")
  #expect(answer?.text == path + " สวัสดี")
  #expect(autoCandidate(path + " ") == nil)
  #expect(autoCandidate(path + " l;ylfu ")?.source == "l;ylfu ")
}

@Test @MainActor func autoStopsAtAProtectedLastWordJustAsItStopsAtAnEnglishWord() async {
  let rules = LayoutExceptions(words: ["WMP", "df"])
  for ending in ["hello", "df", "wmp"] {
    let text = "l;ylfu " + ending + " "
    #expect(autoCandidate(text, exceptions: rules) == nil)
    let next = autoCandidate(text + "8iy[ ", exceptions: rules)
    #expect(next?.source == "8iy[ ")
    let selected = await LayoutDetection.smartConversion(text, exceptions: rules)
    #expect(selected?.text == "สวัสดี " + ending + " ")
  }
}

@Test(arguments: ["", "📌", "🙂"])
@MainActor func exceptionsRespectWordContext(prefix: String) async {
  let command = prefix + "df -h /tmp"
  let quoted = prefix + #"df -h "/tmp/🙂 l;ylfu""#
  let key = "ช่วย " + prefix
  let cases = [
    (command + " l;ylfu", command + " สวัสดี", LayoutExceptions()),
    (quoted + " l;ylfu", quoted + " สวัสดี", LayoutExceptions()),
    (key + "df Enter ให้หน่อย", key + "กด Enter ให้หน่อย", LayoutExceptions()),
    ("ขออีก " + prefix + "iv[ นะ", "ขออีก " + prefix + "รอบ นะ", LayoutExceptions()),
    (prefix + "8iy[ l;ylfu", prefix + "ครับ สวัสดี", LayoutExceptions(words: ["8iy"])),
    (prefix + "(iv) l;ylfu", prefix + "(iv) สวัสดี", LayoutExceptions()),
    (prefix + "iv, l;ylfu", prefix + "iv, สวัสดี", LayoutExceptions()),
    (prefix + "mv' l;ylfu", prefix + "mv' สวัสดี", LayoutExceptions()),
    (prefix + "(8iy[) l;ylfu", prefix + "(8iy[) สวัสดี", LayoutExceptions(words: ["8iy["])),
  ]
  for (input, expected, exceptions) in cases {
    let (field, commands) = commandFixture(input)
    field.selectText(input)
    let settings = Settings(smartFix: true, exceptions: exceptions)
    #expect(await commands.perform(.layout, settings: settings) == .replaced)
    #expect(field.view.string == expected)
  }

  let path = prefix + "df /yo "
  let removed = LayoutExceptions(words: LayoutExceptions.standard.subtracting(["df"]))
  #expect(autoCandidate(path, exceptions: removed) != nil)
  #expect(autoCandidate(path) == nil)
  #expect(autoCandidate(path + "l;ylfu ")?.source == "l;ylfu ")
  #expect(autoCandidate(quoted + " ") == nil)
  #expect(autoCandidate(quoted + " l;ylfu ")?.source == "l;ylfu ")
}

@Test @MainActor func onlyTheLastWordCanProtectFollowingArguments() {
  #expect(autoCandidate("df🙂wmp /yo ")?.source == "/yo ")
  for marker in ["\u{200B}", "\u{FEFF}", "\u{FFFC}"] {
    #expect(autoCandidate("🙂df" + marker + "/yo ")?.source == "/yo ")
  }
}

@Test(arguments: ["(df -h /tmp)", "“df -h /tmp”", "'df -h /tmp'"])
@MainActor func exceptionsKeepCommandsInsideOuterPunctuation(command: String) async {
  let result = await LayoutDetection.smartConversion(command + " l;ylfu")
  #expect(result?.text == command + " สวัสดี")
}

@Test @MainActor func autoUsesTheWholeKeyboardWordForExceptions() {
  #expect(autoCandidate("iv[ ")?.converted == "รอบ ")
  #expect(autoCandidate("8iy[ ", exceptions: .init(words: ["8iy"]))?.converted == "ครับ ")
  #expect(autoCandidate("8iy[ ", exceptions: .init(words: ["8iy["])) == nil)
}

@Test(arguments: [
  "**df**", "*df*", "_df_", "__df__", "(**df**)", "**wmp**", "_WMP_", "df—", "df–",
  "df，", "df。", "—wmp—", "wmp！", "-df", "/df", "\\df", "df-", "df/", "df%", "&df", "#wmp", "@wmp",
])
@MainActor func emphasisAndPunctuationPreserveExceptionWords(token: String) async {
  let exceptions = LayoutExceptions(words: ["df", "WMP"])
  let result = await LayoutDetection.smartConversion(token + " l;ylfu", exceptions: exceptions)
  #expect(result?.text == token + " สวัสดี")
  #expect(autoCandidate(token + " ", exceptions: exceptions) == nil)
}

@Test @MainActor func exceptionFlagsPreserveTheNextPath() async {
  let command = "curl -df /tmp"
  let result = await LayoutDetection.smartConversion(command + " l;ylfu")
  #expect(result?.text == command + " สวัสดี")
}

@Test(arguments: ["", "📌"], ["🙂", "☺", "❤", "©", "。"])
@MainActor func emojiEndsRecognizedKeyNames(prefix: String, suffix: String) async {
  let input = "ช่วย " + prefix + "df Enter" + suffix + " ให้หน่อย"
  let result = await LayoutDetection.smartConversion(input)
  #expect(result?.text == "ช่วย " + prefix + "กด Enter" + suffix + " ให้หน่อย")
  let literal = prefix + "df Entered" + suffix + " l;ylfu"
  let kept = await LayoutDetection.smartConversion(literal)
  #expect(kept?.text == prefix + "df Entered" + suffix + " สวัสดี")
}

@Test(arguments: ["。", "、", "，", "！", "？", "：", "؛", "—"])
@MainActor func unicodePunctuationAfterSavedKeySequence(mark: String) async {
  let saved = LayoutExceptions(words: ["8iy["])
  let token = "8iy[" + mark
  let result = await LayoutDetection.smartConversion(token + " l;ylfu", exceptions: saved)
  #expect(result?.text == token + " สวัสดี")
}

@Test(arguments: ["\u{200B}", "\u{FEFF}"]) @MainActor
func explicitExceptionsKeepAnInternalEditorBoundary(marker: String) async {
  let word = "wmp" + marker + "8iy["
  let saved = LayoutExceptions(words: [word])
  let input = word + " l;ylfu"
  let result = await LayoutDetection.smartConversion(input, exceptions: saved)
  #expect(result?.text == word + " สวัสดี")
  #expect(await LayoutDetection.smartConversion(word, exceptions: saved) == nil)
  #expect(autoCandidate(word + " ", exceptions: saved) == nil)
  let removed = await LayoutDetection.smartConversion(input, exceptions: .init(words: []))
  #expect(removed?.text == "ไทย" + marker + "ครับ สวัสดี")
  #expect(autoCandidate(word + " ", exceptions: .init(words: []))?.converted == "ครับ ")
  #expect(autoCandidate(word + " /yo ", exceptions: saved)?.source == "/yo ")
}

@MainActor private func checkSmartSelection(
  _ input: String, _ expected: String, exceptions: LayoutExceptions = .init()
) async {
  let (field, commands) = commandFixture(input)
  field.selectText(input)
  let settings = Settings(smartFix: true, exceptions: exceptions)
  let status = await commands.perform(.layout, settings: settings)
  #expect(
    field.view.string.utf16.elementsEqual(expected.utf16), "\(input) became \(field.view.string)")
  if input == expected {
    #expect(status == .noSmartFix && !field.replacementStarted)
  } else {
    #expect(status == .replaced)
    #expect(await commands.undo() == .undone)
    #expect(field.view.string.utf16.elementsEqual(input.utf16))
  }
}

@Test(arguments: ["Enter.txt", "Enter/Docs", "ENTER_KEY", "Esc.log", "Tab/Docs"])
@MainActor func keyNameRequiresACompleteWord(operand: String) async {
  for space in [" ", "\u{00A0}"] {
    let command = "df" + space + operand
    await checkSmartSelection(command, command)
    await checkSmartSelection(command + " l;ylfu", command + " สวัสดี")
  }
}

@Test func repeatedKeyNamesUseEachDfStartAndBoundary() {
  let prefix = "👩‍💻 df Entered "
  let wrapped = "(DF\t\u{2009}eSc)! 📌df ปุ่ม🙂 "
  let input = prefix + wrapped + "df Enter\u{301} df\u{3000}TAB"
  let protection = LayoutExceptions().protection(in: input)
  let first = "👩‍💻 ".utf16.count
  let second = (prefix + wrapped).utf16.count
  var commands = IndexSet(integersIn: first..<(first + 2))
  commands.insert(integersIn: second..<(second + 2))
  #expect(protection.ranges == commands)
  #expect(protection.punctuation == IndexSet(integer: prefix.utf16.count))
}

@Test(arguments: [
  #"df -h /tmp/"My l;ylfu Docs""#, #"df -h /tmp/'My l;ylfu Docs'"#,
  #"df -h /tmp/My\ l;ylfu"#, #"df --file=./my/"🙂 l;ylfu"/Docs"#,
  #"df -h "/tmp/My l;ylfu Docs""#,
])
@MainActor func pathProtectionIncludesJoinedComponents(path: String) async {
  await checkSmartSelection(path, path)
  await checkSmartSelection(path + " 8iy[", path + " ครับ")
  #expect(autoCandidate(path + " ") == nil)
  let next = autoCandidate(path + " 8iy[ ")
  #expect(next?.converted == "ครับ ")
  #expect(next?.range == NSRange(location: path.utf16.count + 1, length: 5))
}

@Test(arguments: ["\u{200B}", "\u{FEFF}"])
@MainActor func savedSpellingSurvivesAdjacentBoundaries(marker: String) async {
  let word = "wmp" + marker + "8iy["
  let saved = LayoutExceptions(words: [word])
  let removed = LayoutExceptions(words: [])
  for (prefix, suffix) in [("🙂", ""), ("", "👩‍💻"), ("ก่อน" + marker, ""), ("", marker + "หลัง")] {
    let input = prefix + word + suffix
    await checkSmartSelection(input, input, exceptions: saved)
    await checkSmartSelection(input + " l;ylfu", input + " สวัสดี", exceptions: saved)
    await checkSmartSelection(
      input + " l;ylfu", prefix + "ไทย" + marker + "ครับ" + suffix + " สวัสดี", exceptions: removed)
    #expect(autoCandidate(input + " ", exceptions: saved) == nil)
    if suffix.isEmpty {
      #expect(autoCandidate(input + " ", exceptions: removed)?.converted == "ครับ ")
    }
    let next = autoCandidate(input + " l;ylfu ", exceptions: saved)
    #expect(next?.range == NSRange(location: input.utf16.count + 1, length: 7))
    #expect(next?.converted == "สวัสดี ")
  }
}

@Test(arguments: ["。", "，", "—"])
@MainActor func displayPunctuationSeparatesExceptionWords(mark: String) async {
  let input = "wmp" + mark + "8iy[ l;ylfu"
  await checkSmartSelection(input, "wmp" + mark + "ครับ สวัสดี", exceptions: .init(words: ["wmp"]))
  let saved = LayoutExceptions(words: ["8iy["])
  await checkSmartSelection(input, "ไทย" + mark + "8iy[ สวัสดี", exceptions: saved)
  let wrapped = mark + "8iy[" + mark
  await checkSmartSelection(wrapped + " l;ylfu", wrapped + " สวัสดี", exceptions: saved)
}

@Test(arguments: [("“", "”"), ("（", "）"), ("「", "」"), ("«", "»")])
@MainActor func displayWrappersLeaveTheAdjacentWordEditable(open: String, close: String) async {
  let command = open + "df" + close
  await checkSmartSelection(command + "l;ylfu", command + "สวัสดี")
  let word = open + "wmp" + close
  await checkSmartSelection(
    word + "l;ylfu", word + "สวัสดี", exceptions: .init(words: ["wmp"]))
}

@Test(arguments: ["🙂", "👩‍💻", "。", "—"])
@MainActor func visibleSeparatorsCanBelongToASavedSpelling(separator: String) async {
  let word = "wmp" + separator + "8iy["
  let saved = LayoutExceptions(words: [word])
  for prefix in ["🙂", "ก่อน。", "ก่อน\u{200B}"] {
    let input = prefix + word + "🙂 l;ylfu"
    await checkSmartSelection(input, prefix + word + "🙂 สวัสดี", exceptions: saved)
    await checkSmartSelection(
      input, prefix + "ไทย" + separator + "ครับ🙂 สวัสดี", exceptions: .init(words: []))
  }
  #expect(saved.protectedRanges(in: "x" + word).isEmpty)
  #expect(saved.protectedRanges(in: word + "x").isEmpty)
}

@Test(arguments: [
  "kung fu🙂", "kung fu.", "“kung fu”", "👩‍💻kung fu!", "(kung fu)", "_kung fu_", "__kung fu__",
  "kung\u{00A0}fu",
])
@MainActor func kungFuUsesWholeWordBoundaries(phrase: String) async {
  let input = "ผมฝึก " + phrase + " ทุกวัน"
  await checkSmartSelection(input, input)
  await checkSmartSelection(input + " l;ylfu", input + " สวัสดี")
}

@Test @MainActor func exceptionBoundariesKeepCommandScopeAndWholeSpellings() async {
  let escaped = #"df -h /tmp/My\ l;ylfu "#
  #expect(autoCandidate(escaped, exceptions: .init(words: []))?.source == "l;ylfu ")
  #expect(autoCandidate(#"df -h /tmp/My\\ l;ylfu "#)?.source == "l;ylfu ")
  #expect(autoCandidate("df -h /tmp/My\\\u{200B}8iy[ ")?.source == "8iy[ ")
  #expect(autoCandidate("df—wmp /yo ")?.source == "/yo ")
  #expect(autoCandidate("wmp—df /yo ") == nil)
  let word = "wmp\u{200B}8iy["
  let saved = LayoutExceptions(words: [word])
  for input in ["x" + word, word + "x", "wmp\u{FEFF}8iy[", "wmp8iy["] {
    #expect(saved.protectedRanges(in: input).isEmpty)
  }
  #expect(autoCandidate("🙂" + word + " /yo ", exceptions: saved)?.source == "/yo ")
  let mixed = LayoutExceptions(words: [word, "wmp\u{FEFF}hi\u{200B}8iy["])
  let protected = mixed.protectedRanges(in: "，" + word + "。")
  #expect(protected == IndexSet(integersIn: 1..<(1 + word.utf16.count)))
  for input in ["skung fu", "kung fun", "kung_fu", "kung\nfu", "x_kung fu", "kung fu_x"] {
    #expect(LayoutExceptions().protectedRanges(in: input).isEmpty)
  }
}

@Test(arguments: ["้ำสสน", "ืนกำ"])
@MainActor func savedThaiKeysKeepLeadingMarks(word: String) async {
  let saved = LayoutExceptions(words: [word])
  for (prefix, suffix) in [("(", ")"), ("“", "”"), ("**", "**"), ("—", ""), ("👩‍💻", ""), (" ", "")] {
    let token = prefix + word + suffix
    await checkSmartSelection(token + " l;ylfu", token + " สวัสดี", exceptions: saved)
    let start = prefix.utf16.count
    #expect(
      saved.protectedRanges(in: token).contains(integersIn: start..<(start + word.utf16.count)))
    #expect(autoCandidate(token + " ", exceptions: saved, layout: .thai) == nil)
  }
}

@Test(arguments: ["8iy[", "dfx6j,", "c#", "w/", "dk.", "wmp🙂8iy[", "wmp\u{200B}8iy["])
@MainActor func savedKeysInsideMultiwordWrappers(word: String) async {
  let saved = LayoutExceptions(words: [word])
  await checkSmartSelection("(\(word) l;ylfu)", "(\(word) สวัสดี)", exceptions: saved)
  await checkSmartSelection("(l;ylfu \(word))", "(สวัสดี \(word))", exceptions: saved)
  await checkSmartSelection("\"\(word) API\" l;ylfu", "\"\(word) API\" สวัสดี", exceptions: saved)
  await checkSmartSelection("'API \(word)' l;ylfu", "'API \(word)' สวัสดี", exceptions: saved)
  #expect(autoCandidate("(\(word) ", exceptions: saved) == nil)
  #expect(autoCandidate("(\(word) l;ylfu ", exceptions: saved)?.source == "l;ylfu ")
}

@Test(arguments: ["ผมฝึก kung fuทุกวัน", "ผมฝึกkung fuทุกวัน", "ฝึกkung fu", "kung fuทุกวัน"])
@MainActor func kungFuBesideThaiText(input: String) async {
  await checkSmartSelection(input, input)
  await checkSmartSelection(input + " l;ylfu", input + " สวัสดี")
}

@Test(arguments: [
  ("“", "”"), ("(", ")"), ("「", "」"), ("（", "）"), ("—", ""), ("\"", "\""), ("'", "'"), ("[", "]"),
  ("{", "}"),
])
@MainActor func keyPressInsideOuterPunctuation(open: String, close: String) async {
  await checkSmartSelection(
    "ช่วย \(open)df Enter\(close) ให้หน่อย", "ช่วย \(open)กด Enter\(close) ให้หน่อย")
  let command = open + "df Enter.txt" + close
  await checkSmartSelection(command + " l;ylfu", command + " สวัสดี")
}

@Test(arguments: ["🙂", "👩‍💻", "。", "\u{FEFF}"])
@MainActor func savedSeparatorEdgesKeepOnlyTheirSpelling(separator: String) async {
  for (prefix, word, suffix, expected) in [
    ("", "wmp" + separator, "l;ylfu", "wmp" + separator + "สวัสดี"),
    ("l;ylfu", separator + "wmp", "", "สวัสดี" + separator + "wmp"),
    ("📌", separator + "8iy[", "! l;ylfu", "📌" + separator + "8iy[! สวัสดี"),
  ] {
    let saved = LayoutExceptions(words: [word])
    let input = prefix + word + suffix
    await checkSmartSelection(input, expected, exceptions: saved)
    let start = prefix.utf16.count
    #expect(
      saved.protectedRanges(in: input).contains(integersIn: start..<(start + word.utf16.count)))
  }
  let saved = LayoutExceptions(words: [separator + "wmp"])
  #expect(autoCandidate("l;ylfu" + separator + "wmp ", exceptions: saved) == nil)
}

@Test @MainActor func ordinaryCommandExceptionsDoNotChangeThaiKeysElsewhereOnTheLine() async {
  for (source, expected) in [
    ("ส่ง 'ko นี้ให้ iv'", "ส่ง งาน นี้ให้ iv'"),
    ("ทำ 'ko กับ cd'", "ทำ งาน กับ cd'"),
    ("'jkp l;ylfu mv'", "ง่าย สวัสดี mv'"),
    ("ไป [hko ดู df]", "ไป บ้าน ดู df]"),
    ("ใช้ 'df ลอง lj'", "ใช้ 'df ลอง ส่ง"),
    ("ใช้ 'ls เสร็จแล้ว 9hv'", "ใช้ 'ls เสร็จแล้ว ต้อง"),
    ("ใช้ [df ลอง g,]", "ใช้ [df ลอง เมล"),
  ] {
    await checkSmartSelection(source, expected)
  }
  #expect(autoCandidate("ใช้ 'df สวัสดี lj' ")?.converted == "ส่ง ")
}

@Test @MainActor func exceptionWrappersPreserveKeyboardPunctuation() async {
  let saved = LayoutExceptions(words: ["8iy[", "“wmp”", "้ำสสน!"])
  for quote in ["\"", "'"] {
    let input = quote + "8iy[ l;ylfu" + quote
    await checkSmartSelection(input, quote + "8iy[ สวัสดี" + quote, exceptions: saved)
    #expect(autoCandidate(input + " ", exceptions: saved)?.converted == "สวัสดี" + quote + " ")
  }
  await checkSmartSelection("“wmp”l;ylfu", "“wmp”สวัสดี", exceptions: saved)
  await checkSmartSelection("(้ำสสน!) l;ylfu", "(้ำสสน!) สวัสดี", exceptions: saved)
  for token in ["8iy[]", "8iy['", "(8iy[}", "-8iy[", ";8iy["] {
    #expect(saved.protectedRanges(in: token).isEmpty)
  }
  for prefix in ["-df", "--df", "/df", "@df", "#df", ".df"] {
    let literal = prefix + " Enter"
    await checkSmartSelection(literal, literal)
  }
  for input in ["éKung fu", "kung fu9", "kung fu๒", "x_kung fu_", "kung fu_x"] {
    #expect(LayoutExceptions().protectedRanges(in: input).isEmpty)
  }
}
