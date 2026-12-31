import Foundation
import Testing

@testable import TypingAssistantCore

struct EnglishSpellingTests {
  private var pairs: [Substring] {
    let data = LayoutDetection.resource("english-spelling", extension: "tsv")
    return String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
  }

  private func matches(
    _ text: String, caret: Int? = nil, eligible: IndexSet? = nil, excluding: Set<String> = []
  ) -> [SpellingMatch] {
    SpellingMatch.all(
      in: text, caret: caret ?? text.utf16.count,
      eligible: [.english: eligible ?? IndexSet(integersIn: 0..<text.utf16.count)],
      exceptions: LayoutExceptions(words: excluding))
  }
  private func fixes(_ text: String) -> [String] { matches(text).map(\.replacement) }

  @Test(arguments: [
    ("teh", "the"), ("recieve", "receive"), ("wierd", "weird"), ("seperate", "separate"),
    ("freind", "friend"), ("speling", "spelling"), ("langauge", "language"), ("helo", "hello"),
    ("wrold", "world"), ("helllo", "hello"), ("adress", "address"), ("thier", "their"),
    ("sugestion", "suggestion"), ("tommorow", "tomorrow"), ("tommorrow", "tomorrow"),
    ("becuase", "because"), ("definately", "definitely"), ("occured", "occurred"),
    ("enviroment", "environment"), ("progamming", "programming"), ("mesage", "message"),
    ("engilsh", "english"), ("bussiness", "business"), ("computor", "computer"),
    ("meetin", "meeting"), ("keybaord", "keyboard"), ("beleive", "believe"),
  ])
  func commonTyposHaveTheirWord(_ typed: String, _ word: String) {
    #expect(fixes(typed) == [word])
    #expect(matches(word).isEmpty)
  }

  @Test(arguments: [
    ("hosptial", "hospital"), ("nubmer", "number"), ("telephne", "telephone"),
    ("brekfast", "breakfast"), ("custommer", "customer"), ("documment", "document"),
    ("universuty", "university"), ("kitchan", "kitchen"),
  ])
  func anUnlistedSlipFindsTheOnlyWordNearby(_ typed: String, _ word: String) {
    #expect(!pairs.contains { $0.hasPrefix(typed + "\t") })
    #expect(fixes(typed) == [word])
  }

  @Test func reviewedPairsAreUnambiguousAndDoNotChain() {
    var seen = Set<String>()
    for line in pairs {
      let words = line.split(separator: "\t").map(String.init)
      #expect(words.count == 2, "\(line)")
      guard words.count == 2 else { continue }
      #expect(seen.insert(words[0]).inserted, "\(line)")
      #expect(matches(words[1]).isEmpty, "\(line)")
      #expect(fixes(words[0]) == [words[1]], "\(line)")
    }
    #expect(seen.count > 300)
  }

  @Test(arguments: [
    "The quarterly report is ready and we should review it together before lunch",
    "She organised the colour catalogue at the theatre centre and travelled by aeroplane",
    "Their behaviour was favourable although the neighbours apologised",
    "Please refactor the backend and rerun the linter on every shader",
    "The webhook payload uses typescript and graphql with a redis cache",
    "Somchai and Nattapong moved from Sukhumvit to Thonglor near Phrom Phong",
    "sawasdee krub khun suda aroy mai",
    "open chatgpt slack swiftui macos codex github figma notion and kubernetes",
    "okay undo teal to correct testing thankyou", "leter marekt",
    "it's fine, I don't know, we couldn’t and they'll be the dogs' owners",
    "a well-known on-call hand-off", "café naïve résumé Zoë", "GPU NASA TEH API",
  ])
  func ordinaryTextIsLeftAlone(_ text: String) {
    #expect(matches(text).map(\.typed) == [])
  }

  @Test(arguments: [
    "https://example.com/recieve", "www.recieve.com", "recieve@example.com", "recieve.txt",
    "/tmp/recieve", "src/recieve", "@recieve", "#recieve", "recieve_all", "recieveAll", "reCieve",
    "recieve()", "$recieve", "--recieve", "`recieve`", "`let recieve = 1`", "recieve2", "2recieve",
    "recieve's", "self-recieve", "recieve;d", "recieve\u{301}", "recieveé", "key=recieve",
  ])
  func protectedTokensAreSkipped(_ token: String) {
    #expect(matches(token + " ").isEmpty)
    #expect(matches(token + " recieve ").map(\.range.location) == [token.utf16.count + 1])
  }

  @Test func theCaseOfTheWordStays() {
    #expect(fixes("Recieve recieve RECIEVE") == ["Receive", "receive", "RECEIVE"])
    #expect(fixes("Dont") == ["Don't"])
    #expect(fixes("Hosptial") == ["Hospital"])
    #expect(matches("My Hosptial HOSPTIAL").isEmpty)
  }

  @Test func quotesPunctuationThaiAndEmojiAreNoPartOfAWord() {
    let text = "🙂 (recieve), “teh” ไปrecieveครับ teh🙂 teh—teh"
    let found = matches(text)
    #expect(found.map(\.typed) == ["recieve", "teh", "recieve", "teh", "teh", "teh"])
    #expect(found.first?.range == NSRange(location: 4, length: 7))
    for match in found {
      #expect((text as NSString).substring(with: match.range) == match.typed)
      #expect(match.language == .english)
    }
  }

  @Test func onlyWholeTypedWordsInFrontOfTheCaretCount() {
    #expect(matches("recieve teh", caret: 7).map(\.typed) == ["recieve"])
    #expect(matches("recieve", caret: 4).isEmpty, "the caret stands inside the word")
    #expect(matches("recieve", eligible: IndexSet(integersIn: 1..<7)).isEmpty)
    #expect(matches("recieve", eligible: IndexSet()).isEmpty)
    #expect(matches("recieve", caret: -1).isEmpty && matches("recieve", caret: Int.max).isEmpty)
    #expect(matches("Recieve teh", excluding: ["recieve"]).map(\.typed) == ["teh"])
  }

  @Test func theListIsAboutTheCurrentSentence() {
    #expect(fixes("I recieve it.") == ["receive"], "until the next sentence begins")
    #expect(fixes("(I recieve it.) ") == ["receive"])
    #expect(fixes("I recieve it. We seperate") == ["separate"])
    #expect(fixes("I recieve it!\n").isEmpty)
    #expect(fixes("I recieve it from Dr. Smith at 5 p.m. on Monday") == ["receive"])
    #expect(fixes("I recieve fruit, e.g. seperate ones") == ["receive", "separate"])
  }

  @Test func bothLanguagesShareOneOrder() {
    let text = "🙂 recieve ไกล้ teh"
    let all = IndexSet(integersIn: 0..<text.utf16.count)
    func found(_ eligible: [SpellingLanguage: IndexSet]) -> [SpellingMatch] {
      SpellingMatch.all(
        in: text, caret: text.utf16.count, eligible: eligible, exceptions: .init())
    }
    let both = found([.english: all, .thai: all])
    #expect(both.map(\.language) == [.english, .thai, .english])
    #expect(both.map(\.range.location) == [3, 11, 16])
    #expect(found([.thai: all]).map(\.typed) == ["ไกล้"])
    #expect(found([.english: all]).map(\.typed) == ["recieve", "teh"])
    #expect(found([:]).isEmpty)
  }

  @Test func withoutTheListOnlyReviewedPairsAreLeft() throws {
    let spelling = EnglishSpelling(words: Data())
    func fix(_ word: String) throws -> String? {
      let units = Array(word.utf16)
      let text = try #require(
        SpellingText(word, units: units, caret: units.count, exceptions: .init()))
      return spelling.match(0..<units.count, in: text, exceptions: .init())?.replacement
    }
    #expect(try fix("recieve") == "receive")
    #expect(try fix("hosptial") == nil)
  }

  @Test func printingAMatchShowsNoText() throws {
    let match = try #require(matches("recieve").first)
    var text = ""
    dump(match, to: &text)
    #expect(!"\(match) \(String(reflecting: match)) \(text)".contains("rec"))
  }
}
