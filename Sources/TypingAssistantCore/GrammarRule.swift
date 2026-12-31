import Foundation
import NaturalLanguage

/// What can be said for certain about one change, from the old and the new words and their neighbours.
/// It says why the new form fits, given that the correction is right. The words for the reader live in
/// the app.
package enum GrammarRule: Equatable, Sendable {
  package enum Kind: String, CaseIterable, Sendable {
    case agreement, tense, verbForm, article, nounNumber, preposition, pronoun, wordOrder
    case missingWord, extraWord, wordChoice, spelling, punctuation, comparison, capital

    /// Right English to look at again, the same for everyone. Nothing of it comes from the user's text.
    package var example: String {
      switch self {
      case .agreement: "He goes. They go."
      case .tense: "I went yesterday. I have lived here since 2020."
      case .verbForm: "I can go. I enjoy reading. I want to rest."
      case .article: "a book, an hour, the best one"
      case .nounNumber: "two books, some information"
      case .preposition: "on Monday, at 5 p.m., in July"
      case .pronoun: "He told me. This is my bag."
      case .wordOrder: "I know where he is."
      case .missingWord: "She is happy. It is raining."
      case .extraWord: "Although it rained, we went."
      case .wordChoice: "I am bored. The film is boring."
      case .spelling: "tomorrow, receive, definitely"
      case .punctuation: "It’s late. This is Nok’s bag."
      case .comparison: "taller, more useful, the best"
      case .capital: "I, Monday, English, Bangkok"
      }
    }
  }

  case singularVerb(String)
  case pluralVerb(String)
  case verbFor(String, String)
  case past(String)
  case unreal(String)
  case finishedPast(String)
  case present(String)
  case perfect(String)
  case pastPerfect(String)
  case noWill(after: String)
  case base(after: String)
  case ing(after: String)
  case participle(after: String)
  case irregularPast(String)
  case irregularParticiple(String)
  case continuous(String, after: String)
  case needsBe(String)
  case to(before: String)
  case noTo(before: String)
  case noBe(String, before: String)
  case needsDo(String)
  case needsDoNot(String)
  case noDo(String)
  case withoutDo(String, helper: String)
  case needsA, needsAn
  case an(before: String)
  case a(before: String)
  case needsThe, theBeforeSuperlative
  case per
  case noA, noThe, theKnown, aNew
  case noSecond(String)
  case plural(String)
  case singular(String)
  case uncountable(String)
  case pointsAtMany(String)
  case pointsAtOne(String)
  case countable(String)
  case notCounted(String)
  case preposition(String, phrase: String)
  case needsPreposition(String, phrase: String)
  case noPreposition(String, phrase: String)
  case dayOn, monthIn, clockAt, since, duration
  case subject(String)
  case object(String)
  case beforeNoun(String)
  case withoutNoun(String)
  case possessive(String)
  case samePerson(String)
  case order(String)
  case tellingOrder(String)
  case askingOrder(String)
  case missingBe(String)
  case missingSubject(String)
  case oneOf(String, String)
  case doubled(String)
  case shortComparison(String)
  case longComparison(String)
  case alreadyCompared(String)
  case irregular(String, String)
  case feeling(String)
  case cause(String)
  case pair(GrammarPair)
  case spelled(String)
  case capital(String)
  case itIs, youAre
  case question
  case itsOwn

  package var kind: Kind {
    switch self {
    case .singularVerb, .pluralVerb, .verbFor: .agreement
    case .past, .unreal, .finishedPast, .present, .perfect, .pastPerfect, .noWill: .tense
    case .base, .ing, .participle, .irregularPast, .irregularParticiple, .continuous, .needsBe, .to,
      .noTo, .noBe, .needsDo, .needsDoNot, .noDo, .withoutDo:
      .verbForm
    case .needsA, .needsAn, .an, .a, .per, .needsThe, .theBeforeSuperlative, .noA, .noThe,
      .theKnown, .aNew, .noSecond:
      .article
    case .plural, .singular, .uncountable, .pointsAtMany, .pointsAtOne, .countable, .notCounted:
      .nounNumber
    case .preposition, .needsPreposition, .noPreposition, .dayOn, .monthIn, .clockAt, .since,
      .duration:
      .preposition
    case .subject, .object, .beforeNoun, .withoutNoun, .samePerson, .itsOwn: .pronoun
    case .order, .tellingOrder, .askingOrder: .wordOrder
    case .missingBe, .missingSubject: .missingWord
    case .oneOf, .doubled: .extraWord
    case .shortComparison, .longComparison, .alreadyCompared, .irregular: .comparison
    case .feeling, .cause, .pair: .wordChoice
    case .spelled: .spelling
    case .capital: .capital
    case .itIs, .youAre, .possessive, .question: .punctuation
    }
  }
}

/// Words that Thai writers mix up, because Thai has one word for both.
package enum GrammarPair: String, CaseIterable, Sendable {
  case borrowLend, learnTeach, sayTell, openTurnOn, closeTurnOff, veryReally, hearListen, seeLook
  case seeWatch, funFunny, makeDo, thanThen, loseLoose, adviceAdvise, affectEffect, thereTheir

  private static let words: [(Self, Set<String>, Set<String>)] = [
    (.borrowLend, ["borrow", "lend"], ["borrow", "lend"]),
    (.learnTeach, ["learn", "teach"], ["learn", "teach"]),
    (.sayTell, ["say", "tell"], ["say", "tell"]), (.openTurnOn, ["open"], ["turn", "switch"]),
    (.closeTurnOff, ["close"], ["turn", "switch"]), (.veryReally, ["very"], ["really"]),
    (.hearListen, ["hear", "listen"], ["hear", "listen"]),
    (.seeLook, ["see", "look"], ["see", "look"]), (.seeWatch, ["see", "watch"], ["see", "watch"]),
    (.funFunny, ["fun", "funny"], ["fun", "funny"]), (.makeDo, ["make", "do"], ["make", "do"]),
    (.thanThen, ["than", "then"], ["than", "then"]),
    (.loseLoose, ["lose", "loose"], ["lose", "loose"]),
    (.adviceAdvise, ["advice", "advise"], ["advice", "advise"]),
    (.affectEffect, ["affect", "effect"], ["affect", "effect"]),
    (.thereTheir, ["there", "their", "they're"], ["there", "their", "they're"]),
  ]

  static func of(_ wrong: String, _ right: String) -> Self? {
    wrong == right ? nil : words.first { $0.1.contains(wrong) && $0.2.contains(right) }?.0
  }
}

/// A text with the word class and the plain form of each word.
struct GrammarWords {
  struct Word {
    let token: GrammarToken
    let tag: NLTag?
    /// Nil for a word that the system does not know.
    let lemma: String?
    /// A person, a place or a company.
    let isName: Bool
    var lower: String { token.lower }
  }
  let words: [Word]

  init(_ text: String) {
    let tagger = NLTagger(tagSchemes: [.lexicalClass, .lemma, .nameType])
    tagger.string = text
    tagger.setLanguage(.english, range: text.startIndex..<text.endIndex)
    words = GrammarToken.all(in: text).map { token in
      guard token.isWord, let start = Range(token.range, in: text)?.lowerBound else {
        return Word(token: token, tag: nil, lemma: nil, isName: false)
      }
      let lemma = tagger.tag(at: start, unit: .word, scheme: .lemma).0?.rawValue.lowercased()
      let name = tagger.tag(at: start, unit: .word, scheme: .nameType).0
      let tag = tagger.tag(at: start, unit: .word, scheme: .lexicalClass).0
      return Word(
        token: token, tag: Self.places.contains(token.lower) ? .adverb : tag,
        lemma: Self.lemmas[token.lower] ?? Self.irregular[token.lower] ?? lemma,
        isName: [.personalName, .placeName, .organizationName].contains(name))
    }
  }

  func inside(_ location: Int, length: Int) -> ArraySlice<Word> {
    let start = words.firstIndex { $0.token.range.location >= location } ?? words.count
    let end = words[start...].firstIndex { $0.token.range.location >= location + length }
    return words[start..<(end ?? words.count)]
  }

  /// "is" of "isn't", because the tagger cuts the word there.
  static func verb(_ word: String) -> String {
    let whole = ["won't": "will", "can't": "can", "cannot": "can", "i'm": "am"]
    if let known = whole[word] { return known }
    return word.hasSuffix("n't") ? String(word.dropLast(3)) : word
  }

  /// "I've" and "she's" in front of a past participle. "She's" may stand for "is" or "has", and both
  /// take one.
  static func leadsParticiple(_ word: String) -> Bool {
    let verb = verb(word)
    return have.contains(verb) || be.contains(verb)
      || (word.contains("'") && person(String(word.prefix { $0 != "'" })) != nil
        && ["'ve", "'s", "'re"].contains { word.hasSuffix($0) })
  }

  /// Forms that never stand alone as a past: "gone", not "went".
  static let participles: Set = [
    "been", "beaten", "become", "begun", "bitten", "blown", "broken", "chosen", "done", "drawn",
    "driven", "drunk", "eaten", "fallen", "flown", "forgotten", "frozen", "given", "gone", "gotten",
    "grown", "hidden", "known", "ridden", "risen", "seen", "shown", "spoken", "stolen", "sung",
    "swum", "taken", "thrown", "torn", "woken", "worn", "written",
  ]

  /// The tagger takes the "upstairs" of "the people upstairs" for a verb.
  private static let places: Set = ["upstairs", "downstairs", "abroad", "nearby"]

  /// The same in the present and in the past.
  static let unchanging: Set = ["put", "cut", "hit", "let", "set", "shut", "cost", "hurt", "quit"]

  /// Words that change into another word instead of taking -er or -est.
  static let degrees = [
    "better": "good", "best": "good", "worse": "bad", "worst": "bad", "farther": "far",
    "further": "far", "farthest": "far", "furthest": "far",
  ]

  private static let lemmas = [
    "am": "be", "is": "be", "are": "be", "was": "be", "were": "be", "been": "be", "being": "be",
    "has": "have", "had": "have", "having": "have", "does": "do", "did": "do", "done": "do",
    "better": "good", "best": "good", "worse": "bad", "worst": "bad",
  ]
  /// The tagger takes "found" behind "cannot" for another verb. Without words that are also something
  /// else, such as "saw" or "felt" of "to fell".
  private static let irregular: [String: String] = {
    let forms = """
      become became, begin began begun, break broke broken, bring brought, build built, buy bought,
      catch caught, choose chose chosen, come came, drink drank drunk, drive drove driven,
      eat ate eaten, fall fell fallen, feel felt, fight fought, find found, fly flew flown,
      forget forgot forgotten, get got gotten, give gave given, go went gone, grow grew grown,
      hear heard, hide hid hidden, hold held, keep kept, know knew known, lead led, leave left,
      lend lent, lose lost, make made, mean meant, meet met, pay paid, ride rode ridden,
      rise rose risen, run ran, say said, see seen, sell sold, send sent, sing sang sung, sit sat,
      sleep slept, speak spoke spoken, spend spent, stand stood, steal stole stolen, swim swam swum,
      take took taken, teach taught, tell told, think thought, throw threw thrown,
      understand understood, wake woke woken, wear wore worn, win won, write wrote written
      """
    return forms.split(separator: ",").reduce(into: [:]) { known, verb in
      let words = verb.split(whereSeparator: \.isWhitespace).map(String.init)
      for form in words.dropFirst() { known[form] = words[0] }
    }
  }()
  static func isIrregularPast(_ word: String) -> Bool { irregular[word] != nil }

  static let be: Set = ["am", "is", "are", "was", "were", "be", "been", "being"]
  static let have: Set = ["have", "has", "had"]
  static let modals: Set = [
    "will", "would", "can", "could", "may", "might", "must", "shall", "should",
  ]
  static let doing: Set = ["do", "does", "did"]
  static let finite = be.union(have).union(modals).union(doing)
  static let helpers = finite.union(["to", "not"])
  static let denials: Set = [
    "not", "no", "never", "nobody", "nothing", "none", "nowhere", "neither", "nor", "cannot",
    "hardly", "without", "unless",
  ]
  /// The denials that stand for a thing, a person or a time.
  static let quantities: Set = [
    "no", "never", "nobody", "nothing", "none", "nowhere", "neither", "nor", "hardly",
  ]
  /// Where one part of a sentence ends and the next one begins.
  static let joints: Set = [
    ",", ";", ":", "and", "but", "or", "so", "because", "although", "though", "when", "while", "if",
    "that", "unless",
  ]
  /// Not "one", which is also a pronoun.
  static let numbers: Set = [
    "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve",
    "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen", "twenty",
    "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety", "hundred", "thousand",
    "million", "billion", "dozen", "half", "first", "second", "third", "fourth", "fifth", "sixth",
    "seventh", "eighth", "ninth", "tenth",
  ]
  static let articles: Set = ["a", "an", "the"]
  static let prepositions: Set = [
    "about", "above", "across", "after", "against", "along", "among", "around", "at", "before",
    "behind", "below", "beside", "between", "by", "during", "for", "from", "in", "inside", "into",
    "near", "of", "off", "on", "onto", "over", "since", "through", "to", "toward", "towards",
    "under", "until", "up", "with", "within", "without",
  ]
  static let small = articles.union(prepositions)
  static let days: Set = [
    "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday", "mondays",
    "tuesdays", "wednesdays", "thursdays", "fridays", "saturdays", "sundays",
  ]
  static let months: Set = [
    "january", "february", "march", "april", "may", "june", "july", "august", "september",
    "october", "november", "december",
  ]
  static let calendar = days.union(months)
  static let uncountable: Set = [
    "advice", "information", "furniture", "equipment", "homework", "luggage", "baggage", "news",
    "knowledge", "money", "traffic", "software", "hardware", "feedback", "research", "evidence",
    "staff", "stuff", "work", "music", "weather", "progress", "help", "rice", "water", "bread",
    "electricity", "jewelry", "scenery", "housework", "garbage", "trash",
  ]
  static let feelings = [
    "bor", "interest", "excit", "tir", "confus", "surpris", "disappoint", "annoy", "embarrass",
    "frighten", "amaz", "shock", "satisf", "relax", "worr", "frustrat", "exhaust",
  ]

  static func feeling(_ word: String) -> String? { feelings.first { word.hasPrefix($0) } }

  /// "You look tired" says how you are, as "you are tired" does.
  static let linking: Set = ["feel", "get", "become", "look", "seem", "sound", "stay", "grow"]

  static let questions: Set = ["what", "where", "when", "why", "who", "whom", "which", "how"]

  /// "Where can I …" asks. "Where I can …" and "What a day" do not.
  static func asks(_ words: [String]) -> Bool {
    guard words.count > 2, questions.contains(words[0]),
      finite.contains(verb(words[1]))
    else { return false }
    if mayTell(words), words.dropFirst(3).contains(where: { finite.contains(verb($0)) }) {
      return false
    }
    return !forms(words[2]).isDisjoint(with: [.subject, .beforeNoun]) || articles.contains(words[2])
  }

  static func mustAsk(_ words: [String]) -> Bool {
    asks(words) && (!mayTell(words) || forms(words[2]).contains(.subject) || words.count < 5)
  }

  /// "What was a small town is now a city" begins like a question too.
  private static func mayTell(_ words: [String]) -> Bool {
    ["what", "who", "which"].contains(words[0]) && be.contains(verb(words[1]))
  }

  /// "An hour" and "a university". Nil when the letters do not decide it, as for "MBA", "Xbox" or
  /// "historic".
  static func startsWithVowelSound(_ word: String) -> Bool? {
    let word = word.prefix { $0 != "-" }
    let lower = word.lowercased()
    guard word.contains(where: \.isLowercase), word.allSatisfy(\.isLetter), word.count > 1,
      lower.contains(where: { "aeiouy".contains($0) })
    else { return nil }
    func starts(_ leads: [String]) -> Bool { leads.contains { lower.hasPrefix($0) } }
    if starts(["hour", "honest", "honor", "honour", "heir"]) { return true }
    if starts(["herb", "histor", "hered", "hote", "homage", "hors", "oui"]) { return nil }
    let glides = [
      "eu", "ewe", "use", "usu", "unanim", "ugan", "unif", "unio", "uniq", "unit", "univ", "unis",
      "unic", "unil", "unip",
    ]
    if starts(["uniss", "unill", "unary", "ulys"]) { return nil }
    if ["one", "once", "ones"].contains(lower) || starts(glides) { return false }
    if starts(["uni"]) { return nil }
    if lower.hasPrefix("u") { return starts(["um", "un", "ug", "up", "ul"]) ? true : nil }
    if "aeio".contains(lower.prefix(1)) { return true }
    return "aeiouy".contains(lower.dropFirst().prefix(1)) || onsets.contains(lower.prefix(2))
      ? false : nil
  }

  /// The pairs that begin an English word. Any other one is read letter by letter, or as "ex".
  private static let onsets: Set<Substring> = [
    "bl", "br", "ch", "cl", "cr", "dr", "dw", "fl", "fr", "gh", "gl", "gn", "gr", "kn", "ph", "pl",
    "pr", "ps", "rh", "sc", "sh", "sk", "sl", "sm", "sn", "sp", "sq", "st", "sw", "th", "tr", "tw",
    "wh", "wr",
  ]

  enum PronounForm { case subject, object, beforeNoun, withoutNoun }
  private static let pronouns: [String: (Int, Set<PronounForm>)] = [
    "i": (0, [.subject]), "me": (0, [.object]), "my": (0, [.beforeNoun]),
    "mine": (0, [.withoutNoun]), "he": (1, [.subject]), "him": (1, [.object]),
    "his": (1, [.beforeNoun, .withoutNoun]), "she": (2, [.subject]),
    "her": (2, [.object, .beforeNoun]), "hers": (2, [.withoutNoun]), "we": (3, [.subject]),
    "us": (3, [.object]), "our": (3, [.beforeNoun]), "ours": (3, [.withoutNoun]),
    "they": (4, [.subject]), "them": (4, [.object]), "their": (4, [.beforeNoun]),
    "theirs": (4, [.withoutNoun]), "you": (5, [.subject, .object]), "your": (5, [.beforeNoun]),
    "yours": (5, [.withoutNoun]), "it": (6, [.subject, .object]), "its": (6, [.beforeNoun]),
  ]
  static func person(_ word: String) -> Int? { pronouns[word]?.0 }
  static func forms(_ word: String) -> Set<PronounForm> { pronouns[word]?.1 ?? [] }
}

enum VerbForm {
  case base, s, ing, past

  init(_ word: String, lemma: String) {
    let word = GrammarWords.verb(word)
    switch word {
    case "is", "has", "does": self = .s
    case "are", "am", "be", "have", "do", lemma: self = .base
    default: self = word.hasSuffix("ing") ? .ing : word.hasSuffix("s") ? .s : .past
    }
  }
}

/// Reads one change in its sentence. Every rule here needs proof in the words, or it stays silent.
struct GrammarExplanation {
  private typealias Words = GrammarWords
  private let change: GrammarChange
  private let old: ArraySlice<GrammarWords.Word>
  private let new: ArraySlice<GrammarWords.Word>
  /// The words of the corrected sentence in front of the change, and the ones behind it.
  private let previous: [GrammarWords.Word]
  private let next: [GrammarWords.Word]
  /// The part of `previous` behind its last comma.
  private let clause: [GrammarWords.Word]
  /// What only one side has, in lower case and without contractions.
  private let removed: [String]
  private let added: [String]
  private let lemmas: [String: String]
  private let sentence: GrammarReading
  /// The "did" of "I know why did he leave", when the correction took it away.
  private let lostHelper: String?

  static func verdict(
    on change: GrammarChange, at place: Int, before: GrammarWords, after: GrammarWords
  ) -> (kind: GrammarRule.Kind?, rule: GrammarRule?, isProven: Bool) {
    let reader = Self(change, at: place, before: before, after: after)
    guard let rule = reader.rule else { return (reader.kind, nil, false) }
    return (rule.kind, rule, reader.proves(rule))
  }

  /// The words alone show the mistake. Every other rule takes the correction for right: "used to
  /// getting" is no mistake because a base form can stand behind "to". The examiner does not see that
  /// "adress" is no word.
  private func proves(_ rule: GrammarRule) -> Bool {
    switch rule {
    case .an, .a: true
    case .question: Words.mustAsk(previous.map(\.lower))
    case .spelled:
      removed.count == 1 && added.count == 1
        && change.wrong.lowercased() == removed[0] && change.right.lowercased() == added[0]
        && EnglishSpelling.shared.isSlip(removed[0], of: added[0])
    default: false
    }
  }

  private init(
    _ change: GrammarChange, at place: Int, before: GrammarWords, after: GrammarWords
  ) {
    self.change = change
    old = before.inside(change.words.location, length: change.words.length)
    new = after.inside(place, length: change.right.utf16.count)
    func ends(_ word: GrammarWords.Word) -> Bool { ".!?".contains(word.token.text) }
    let lead = after.words[..<new.startIndex]
    previous = lead[(lead.lastIndex(where: ends).map { $0 + 1 } ?? 0)...].filter(\.token.isWord)
    clause = previous.filter { word in
      !lead.contains {
        $0.token.text == "," && $0.token.range.location > word.token.range.location
      }
    }
    next = after.words[new.endIndex...].prefix { !ends($0) }.filter(\.token.isWord)
    sentence = GrammarReading(words: previous + new.filter(\.token.isWord) + next)
    let source = before.words[..<old.startIndex]
    let helpers = source[(source.lastIndex(where: ends).map { $0 + 1 } ?? 0)...].map(\.lower)
      .filter(Words.doing.contains)
    lostHelper =
      helpers.count > previous.count { Words.doing.contains($0.lower) } ? helpers.last : nil
    func plain(_ words: ArraySlice<GrammarWords.Word>) -> [String] {
      words.filter(\.token.isWord).flatMap { GrammarChange.long($0.lower) }
    }
    func without(_ a: [String], _ b: [String]) -> [String] {
      b.reduce(into: a) { rest, word in rest.firstIndex(of: word).map { _ = rest.remove(at: $0) } }
    }
    removed = without(plain(old), plain(new))
    added = without(plain(new), plain(old))
    lemmas = (before.words + after.words).reduce(into: [:]) { known, word in
      if let lemma = word.lemma { known[Words.verb(word.lower)] = lemma }
    }
  }

  /// Nil when the words do not even show what sort of mistake it was: "cares" can be a verb or a noun.
  private var kind: GrammarRule.Kind? {
    if removed.isEmpty, added.isEmpty { return .punctuation }
    if Set(removed + added).isSubset(of: Words.articles) { return .article }
    if removed.isEmpty { return .missingWord }
    if added.isEmpty { return .extraWord }
    if (removed + added).allSatisfy({ Words.person($0) != nil }) { return .pronoun }
    if ["its", "your", "their"].contains(removed[0]),
      change.right.contains(where: { "'’".contains($0) })
    {
      return .punctuation
    }
    if let verbs = mainVerbs, verbs.old != nil || verbs.new != nil { return .verbForm }
    guard removed.count == 1, added.count == 1, let from = lemma(removed[0]),
      let to = lemma(added[0]), from != to, Self.short(removed[0], added[0]) == nil,
      !isBaseForm(removed[0], of: added[0]), !isBaseForm(added[0], of: removed[0])
    else { return nil }
    return .wordChoice
  }

  private var rule: GrammarRule? {
    if removed.isEmpty, added.isEmpty {
      if ["", ".", "!"].contains(change.wrong), change.right == "?",
        Words.asks(previous.map(\.lower))
      {
        return .question
      }
      let (a, b) = (old.map(\.token.text), new.map(\.token.text))
      if a.map({ $0.lowercased() }) == b.map({ $0.lowercased() }) { return .capital(change.right) }
      return old.map(\.lower).sorted() == new.map(\.lower).sorted() && old.count > 1 ? order : nil
    }
    if added.isEmpty, removed.count == 1,
      [previous.last?.lower, next.first?.lower].contains(removed[0])
    {
      return .doubled(change.wrong)
    }
    let words = (removed, added)
    if words == (["its"], ["it", "is"]) { return .itIs }
    if words == (["it", "is"], ["its"]) { return .itsOwn }
    if words == (["your"], ["you", "are"]) { return .youAre }
    let readings: [GrammarRule?] = [
      article, comparison, pronoun, preposition, connection, amount, feeling, possessive, verb,
      noun, wordPair, irregularPast, spelling, subject,
    ]
    return readings.compactMap(\.self).first
  }

  /// "I know where he is" and "where is he".
  private var order: GrammarRule {
    let (first, last) = (new.first?.lower ?? "", new.last?.lower ?? "")
    let asker = previous.lastIndex {
      Words.questions.contains($0.lower) || ["if", "whether"].contains($0.lower)
    }
    // "The place where we can buy it" asks nothing.
    if let asker, asker > 0, previous[asker - 1].tag != .noun, Words.finite.contains(last),
      !Words.finite.contains(first)
    {
      return .tellingOrder(change.right)
    }
    if asker == 0, Words.finite.contains(first), !Words.finite.contains(last) {
      return .askingOrder(change.right)
    }
    return .order(change.right)
  }

  // MARK: Small words

  private var article: GrammarRule? {
    guard Set(removed + added).isSubset(of: Words.articles) else { return nil }
    let follower = new.last(where: \.token.isWord).flatMap {
      Words.articles.contains($0.lower) ? nil : $0
    }
    // The change can hold the noun too: "The life" and "Life".
    let noun = (added.isEmpty ? new.first : follower) ?? next.first
    switch (removed.first, added.first) {
    case ("a", "an"), ("an", "a"):
      // "An xbox controller" and "a Xbox controller" differ in two words.
      let behind = new.drop { !Words.articles.contains($0.lower) }.dropFirst()
      let word = (behind.first(where: \.token.isWord) ?? next.first)?.token.text ?? ""
      let isVowel = added == ["an"]
      guard Words.startsWithVowelSound(word) == isVowel else { return nil }
      return isVowel ? .an(before: word) : .a(before: word)
    case ("the", "a"), ("the", "an"): return .aNew
    case (_?, "the"): return previous.last?.lemma == "play" ? nil : .theKnown
    case (nil, "the"):
      if noun.map(isSuperlative) == true { return .theBeforeSuperlative }
      // "Play the piano" and "in the morning" are set phrases.
      let isPhrase =
        previous.last?.lemma == "play"
        || ["morning", "afternoon", "evening"].contains(noun?.lower ?? "")
      // The Eiffel Tower has its article by custom.
      let isName = noun.map { !previous.isEmpty && $0.token.text != $0.lower } ?? false
      return isPhrase || isName ? nil : .needsThe
    case (nil, let new?):
      // "a few" and "a lot" are phrases of their own.
      guard !["few", "little", "lot", "bit", "couple"].contains(noun?.lower ?? "") else {
        return nil
      }
      if let last = previous.last,
        [
          "once", "twice", "times", "baht", "dollars", "euros", "pounds", "kilometres",
          "kilometers",
        ]
        .contains(last.lower)
      {
        return .per
      }
      return new == "a" ? .needsA : .needsAn
    case (let gone?, nil):
      if let owner = [previous.last, noun].compactMap(\.self).first(where: {
        Words.forms($0.lower).contains(.beforeNoun)
      }) {
        return .noSecond(owner.token.text)
      }
      let thing = (new + next).first { $0.tag == .noun }
      if gone == "the" {
        // Japan, Room 302 and next week are certain ones, and "at home" is a set phrase. None takes it.
        let isCertain =
          noun.map {
            $0.isName || Words.calendar.contains($0.lower) || ["next", "last"].contains($0.lower)
              || (!previous.isEmpty && $0.token.text != $0.lower)
          } ?? true
        let isPhrase =
          previous.last.map { Words.prepositions.contains($0.lower) } == true
          && thing.map { $0.lemma == $0.lower && !Words.uncountable.contains($0.lower) } ?? true
        // "The help with my work" can be a certain one.
        let behind = (new + next).drop { $0.token != thing?.token }.dropFirst().first
        let hasMore =
          behind.map {
            $0.tag == .preposition || Words.questions.contains($0.lower) || $0.lower == "that"
              || Words.forms($0.lower) == [.subject]
          } ?? false
        return isCertain || isPhrase || hasMore ? nil : .noThe
      }
      let isOne =
        thing.map { $0.lemma == $0.lower && !Words.uncountable.contains($0.lower) } ?? true
      return isOne ? nil : .noA
    default: return nil
    }
  }

  /// Not "forest", which is its own plain form.
  private func isSuperlative(_ word: GrammarWords.Word) -> Bool {
    ["best", "worst", "most", "least"].contains(word.lower)
      || (word.lower.hasSuffix("est") && word.lemma != nil && word.lemma != word.lower)
  }

  private func isCompared(_ word: String) -> Bool {
    ["better", "worse", "less", "best", "worst"].contains(word)
      || ((word.hasSuffix("er") || word.hasSuffix("est")) && word.count > 4)
  }

  private var comparison: GrammarRule? {
    let degree: Set = ["more", "most"]
    let wasLong = !degree.isDisjoint(with: removed)
    if wasLong, added.isEmpty, removed.count == 1 {
      let word = (new.last(where: \.token.isWord) ?? next.first)
      return word.flatMap { isCompared($0.lower) ? .alreadyCompared($0.token.text) : nil }
    }
    guard let made = added.last else { return nil }
    let made0 = removed.last { !degree.contains($0) } ?? ""
    // "gooder" and "more far", while "beter" is a slip in the spelling
    if let base = Words.degrees[made],
      wasLong
        || lemma(made0) == nil
          && (made0.hasPrefix(base) || Words.degrees.keys.contains(where: made0.hasPrefix))
    {
      return .irregular(base, made)
    }
    if wasLong, added.count == 1, isCompared(made) { return .shortComparison(made) }
    if !degree.isDisjoint(with: added), removed.count == 1, isCompared(made0) {
      return .longComparison(change.right)
    }
    return nil
  }

  private var pronoun: GrammarRule? {
    guard !removed.isEmpty, removed.count == added.count else { return nil }
    let (from, to) = (removed.map(Words.person), added.map(Words.person))
    guard !from.contains(nil), !to.contains(nil) else { return nil }
    guard Set(from) == Set(to) else { return added.count == 1 ? .samePerson(change.right) : nil }
    let forms = added.map(Words.forms).reduce(Words.forms(added[0])) { $0.intersection($1) }
    let isBeforeNoun = next.first.map { [.noun, .adjective].contains($0.tag) } == true
    // "saw her friend" and "saw her yesterday" look the same to the tagger.
    if added == ["her"], removed == ["she"], isBeforeNoun { return nil }
    if forms.contains(.beforeNoun), isBeforeNoun { return .beforeNoun(change.right) }
    if forms.contains(.subject), forms.count == 1 { return .subject(change.right) }
    if forms.contains(.object), forms.count == 1 || !isBeforeNoun { return .object(change.right) }
    if forms.contains(.withoutNoun), !isBeforeNoun { return .withoutNoun(change.right) }
    return nil
  }

  /// "arrived at the airport", so that the reader sees which words belong together.
  private func phrase(with word: String?) -> String {
    var words = previous.suffix(1).map(\.token.text) + (word.map { [$0] } ?? [])
    for (place, follower) in next.prefix(4).enumerated() {
      words.append(follower.token.text)
      // "At the boarding gate", not "at the boarding"
      let isDone = ![.determiner, .adjective, .number, .adverb].contains(follower.tag)
      if isDone, next.dropFirst(place + 1).first?.tag != .noun { break }
    }
    return words.joined(separator: " ")
  }

  private var preposition: GrammarRule? {
    guard Set(removed + added).isSubset(of: Words.prepositions), removed.count < 2,
      added.count < 2
    else { return nil }
    let isVerb = nextPart == .verb && !Words.finite.contains(next.first?.lower ?? "")
    if !isVerb, nextPart == nil, removed == ["to"] || added == ["to"],
      let next = next.first, next.tag != .determiner, next.tag != .pronoun,
      next.tag == .verb || GrammarReading.canBeVerb(next.lower)
    {
      return nil
    }
    guard let made = added.first else {
      let gone = removed[0]
      if gone == "to", isVerb { return next.first.map { .noTo(before: $0.token.text) } }
      return .noPreposition(gone, phrase: phrase(with: nil))
    }
    if made == "to", isVerb { return next.first.map { .to(before: $0.token.text) } }
    let phrase = phrase(with: change.right)
    let time = next.first?.lower ?? ""
    let isYear = time.count == 4 && Int(time).map { 1000...2999 ~= $0 } == true
    let isClock =
      ["noon", "midnight"].contains(time) || time.contains(":")
      || (Int(time) != nil
        && next.dropFirst().first.map {
          ["am", "pm", "a.m", "p.m", "o'clock"].contains($0.lower)
        } == true)
    switch (removed.first, made) {
    case ("since", "for"): return .duration
    case ("for", "since"): return .since
    case (_, "on") where Words.days.contains(time): return .dayOn
    case (_, "in") where Words.months.contains(time) || isYear: return .monthIn
    case (_, "at") where isClock: return .clockAt
    case (nil, _): return .needsPreposition(made, phrase: phrase)
    default: return .preposition(made, phrase: phrase)
    }
  }

  /// Thai says "ถึงแม้ … แต่" and "เพราะ … จึง". English needs only one of the two.
  private var connection: GrammarRule? {
    guard added.isEmpty, removed.count == 1 else { return nil }
    let around = Set((previous + next).map(\.lower) + new.map(\.lower))
    for (first, second) in [
      ("although", "but"), ("though", "but"), ("because", "so"), ("since", "so"), ("if", "so"),
    ]
    where removed == [second] && around.contains(first)
      || removed == [first] && around.contains(second)
    {
      return .oneOf(first, second)
    }
    return nil
  }

  private var amount: GrammarRule? {
    guard removed.count == 1, added.count == 1 else { return nil }
    let made = change.right
    switch (removed[0], added[0]) {
    case ("this", "these"), ("that", "those"): return .pointsAtMany(made)
    case ("these", "this"), ("those", "that"): return .pointsAtOne(made)
    case ("much", "many"), ("less", "fewer"), ("little", "few"): return .countable(made)
    case ("many", "much"), ("fewer", "less"), ("few", "little"): return .notCounted(made)
    default: return nil
    }
  }

  private var subject: GrammarRule? {
    guard removed.isEmpty, added.count == 1,
      ["it", "i", "he", "she", "we", "they", "you"].contains(added[0]),
      new.last?.tag == .verb || next.first?.tag == .verb
    else { return nil }
    return .missingSubject(added[0] == "i" ? "I" : added[0])
  }

  // MARK: Verbs

  private func lemma(_ word: String) -> String? {
    // "saw" and "felt" are words of their own too, unless the other side has the verb.
    if let verb = ["saw": "see", "felt": "feel"][word],
      (removed + added).contains(where: { lemmas[$0] == verb })
    {
      return verb
    }
    return lemmas[word]
  }

  /// The main verb of both sides, when it is the same one or did not change at all.
  private var mainVerbs: (old: String?, new: String?)? {
    let (olds, news) = (
      removed.filter { !Words.helpers.contains($0) }, added.filter { !Words.helpers.contains($0) }
    )
    if olds.isEmpty, news.isEmpty { return (nil, nil) }
    guard olds.count == 1, news.count == 1 else { return nil }
    let (from, to) = (olds[0], news[0])
    let isMade = isBaseForm(from, of: to)
    guard let plain = isMade ? from : Self.short(from, to) ?? lemma(to),
      isMade || isBaseForm(to, of: from) || Self.short(from, to) != nil || lemma(from) == plain
    else { return nil }
    return part(of: to, plain: plain) == .verb ? (from, to) : nil
  }

  /// "Leave" of "leave" and "leaves", which the system takes for more than one leaf.
  private static func short(_ a: String, _ b: String) -> String? {
    a == b + "s" ? b : b == a + "s" ? a : nil
  }

  /// What the new word is where it stands now.
  private func part(of word: String, plain: String) -> GrammarReading.Part? {
    place(of: word).flatMap { sentence.part(at: $0, plain: plain) }
  }

  private func place(of word: String) -> Int? {
    new.filter(\.token.isWord).firstIndex { $0.lower == word || Words.verb($0.lower) == word }
      .map { previous.count + $0 }
  }

  /// What the first word behind the change is.
  private var nextPart: GrammarReading.Part? {
    next.first.flatMap { word in
      sentence.part(at: sentence.words.count - next.count, plain: word.lemma ?? word.lower)
    }
  }

  /// "Fix" of "fixing" and "fixed", without the lemma, which the system lacks for "practised".
  private func isBaseForm(_ word: String, of form: String) -> Bool {
    guard word.count > 1, let end = ["ing", "ied", "ed"].first(where: form.hasSuffix) else {
      return false
    }
    let stem = String(form.dropLast(end.count))
    if end == "ied" { return word == stem + "y" }
    return word == stem || word == stem + "e" || word + String(word.suffix(1)) == stem
  }

  private func shown(_ word: String) -> String {
    new.first { $0.lower == word || Words.verb($0.lower) == word }?.token.text ?? word
  }

  /// The word that decides the form of the verb behind it, over a subject or an adverb.
  private func helper(
    in words: Set<String>, over tags: Set<NLTag>, before verb: String
  ) -> String? {
    helper(over: tags, before: verb) { words.contains(Words.verb($0)) }
  }

  private func helper(
    over tags: Set<NLTag>, before verb: String, where isHelper: (String) -> Bool
  ) -> String? {
    let lead = previous + new.prefix { $0.lower != verb }.filter(\.token.isWord)
    for word in lead.reversed().prefix(5) {
      if isHelper(word.lower) { return word.token.text }
      guard let tag = word.tag, tags.contains(tag) || word.lower == "not" else { return nil }
    }
    return nil
  }

  private func participle(_ verb: String) -> GrammarRule? {
    // "Has anyone seen it"
    let asker = place(of: verb).flatMap { sentence.helper(in: Words.have, before: $0) }
    return (helper(over: [.adverb], before: verb, where: Words.leadsParticiple) ?? asker)
      .map { .participle(after: $0) }
  }

  /// "If I had money, I would go" and "I wish I had" are no past, and neither is "It's time we went".
  private func past(_ verb: String) -> GrammarRule? {
    if Words.participles.contains(verb.lowercased()) { return nil }
    let lead = previous.map(\.lower)
    let maybe: Set = ["would", "could", "might"]
    func holds(_ words: [String]) -> Bool { words.contains { maybe.contains(Words.verb($0)) } }
    if lead.suffix(4).contains(where: { $0.hasPrefix("wish") }) { return .unreal(verb) }
    if let place = lead.lastIndex(of: "if") {
      let isCondition =
        place == 0
        ? holds(next.map(\.lower)) && clause.count == previous.count : holds(Array(lead[..<place]))
      return isCondition ? .unreal(verb) : nil
    }
    return lead.suffix(3).contains("time") ? nil : .past(verb)
  }

  private var verb: GrammarRule? {
    if removed.count == 1, added.count == 1, Words.be.contains(removed[0]),
      Words.be.contains(added[0])
    {
      return beForm(from: removed[0], to: added[0])
    }
    if removed.count == 1, added.count == 1, Words.helpers.contains(added[0]),
      let plain = lemma(added[0]), plain == lemma(removed[0]), plain != "be"
    {
      return form(from: removed[0], to: added[0], plain: plain)
    }
    guard let main = mainVerbs else { return nil }
    let gone = Set(removed).intersection(Words.helpers)
    let came = Set(added).intersection(Words.helpers)
    if gone.isEmpty, came.isEmpty {
      guard let from = main.old, let to = main.new else { return nil }
      let plain =
        Self.short(from, to)
        ?? (isBaseForm(from, of: to) ? from : isBaseForm(to, of: from) ? to : lemma(to) ?? to)
      return form(from: from, to: to, plain: plain)
    }
    if let word = added.first(where: Words.doing.contains), !gone.isDisjoint(with: Words.doing),
      let last = added.last, last != word, last == lemma(last)
    {
      return .base(after: shown(word))
    }
    let made = main.new ?? next.first { $0.tag != .adverb }?.lower
    let isParticiple = made.map { VerbForm($0, lemma: lemma($0) ?? "") == .past } == true
    // "I have no money" has no other verb.
    if !came.isDisjoint(with: Words.have), !isParticiple { return nil }
    if came.contains("had") {
      guard case .past = past(change.right) else { return past(change.right) }
      return .pastPerfect(change.right)
    }
    if !came.isDisjoint(with: ["have", "has"]), gone.isDisjoint(with: Words.have) {
      let lead = (previous.suffix(2) + new).map { Words.verb($0.lower) }
      return Words.modals.isDisjoint(with: lead) ? .perfect(change.right) : nil
    }
    if gone.isSubset(of: Words.doing), came.isEmpty, main.new == nil, isAskedInside {
      return .noDo(removed[0])
    }
    if came.isEmpty { return helperGone(gone, main) }
    if gone.isEmpty { return helperCame(came, main) }
    return nil
  }

  /// "I know why he left" holds a question that does not ask.
  private var isAskedInside: Bool {
    previous.dropFirst().contains { Words.questions.contains($0.lower) }
  }

  /// "I" and "you" take the verb of many, so the number of the subject explains nothing there.
  private func agreement(_ verb: String, isMany: Bool) -> GrammarRule {
    let lead = previous.last { $0.tag != .adverb && !["not", "don't"].contains($0.lower) }
    let subject = [lead, new.last, next.first].compactMap(\.self).first {
      ["i", "you"].contains($0.lower)
    }
    guard isMany, let subject else { return isMany ? .pluralVerb(verb) : .singularVerb(verb) }
    let front = previous.last { NSMaxRange($0.token.range) <= subject.token.range.location - 1 }
    if subject.lower == lead?.lower, let front, ["and", "or"].contains(front.lower) {
      return .pluralVerb(verb)
    }
    return .verbFor(subject.token.text, verb)
  }

  private func beForm(from: String, to: String) -> GrammarRule? {
    let past: Set = ["was", "were"]
    if past.contains(to), !past.contains(from) { return self.past(change.right) }
    if past.contains(from), !past.contains(to) { return .present(change.right) }
    switch to {
    case "am": return .verbFor("I", change.right)
    case "is", "was": return .singularVerb(change.right)
    case "were":
      // "If I was rich" is a past already, only a less careful one.
      guard case .past = self.past(to) else { return nil }
      return agreement(change.right, isMany: true)
    case "are": return agreement(change.right, isMany: true)
    default: return nil
    }
  }

  private func form(from: String, to: String, plain: String) -> GrammarRule? {
    if let lostHelper, VerbForm(from, lemma: plain) == .base, VerbForm(to, lemma: plain) != .base {
      return .withoutDo(shown(to), helper: lostHelper)
    }
    // "Putted"
    if Words.unchanging.contains(to), from.hasSuffix("ed") { return .irregularPast(shown(to)) }
    switch VerbForm(to, lemma: plain) {
    case .s: return .singularVerb(shown(to))
    case .base:
      if Words.doing.contains(to) { return agreement(shown(to), isMany: true) }
      let place = place(of: to) ?? previous.count
      if let word = sentence.helper(in: Words.modals.union(Words.doing), before: place)
        ?? helper(in: ["to", "please"], over: [.adverb], before: to)
        ?? sentence.causer(before: place)
      {
        return .base(after: word)
      }
      // "Close the door" has no subject, and "people like" can have it far in front.
      guard previous.contains(where: { [.noun, .pronoun].contains($0.tag) }) else { return nil }
      if VerbForm(from, lemma: plain) == .s { return agreement(shown(to), isMany: true) }
      // Behind another verb, the base form can have other reasons.
      return clause.contains { $0.tag == .verb } ? nil : .present(shown(to))
    case .ing:
      guard let last = previous.last(where: { $0.tag != .adverb && $0.lower != "not" }) else {
        return nil
      }
      if Words.be.contains(Words.verb(last.lower)) {
        return .continuous(shown(to), after: last.token.text)
      }
      let leads = Words.prepositions.contains(last.lower) || last.tag == .verb
      return leads ? .ing(after: last.token.text) : nil
    case .past:
      return participle(to) ?? past(shown(to))
    }
  }

  private func helperGone(_ gone: Set<String>, _ main: (old: String?, new: String?)) -> GrammarRule?
  {
    let follower = main.new.map(shown) ?? next.first { $0.tag != .adverb }?.token.text ?? ""
    let plain = lemma(main.new ?? follower.lowercased()) ?? ""
    let result = VerbForm(main.new ?? follower.lowercased(), lemma: plain)
    if gone == ["to"] {
      if result == .ing, let last = previous.last { return .ing(after: last.token.text) }
      let isPlain = result == .base && !Words.finite.contains(follower.lowercased())
      return isPlain && nextPart == .verb ? .noTo(before: follower) : nil
    }
    if gone.isSubset(of: Words.have), result == .past {
      let times: Set = ["yesterday", "ago", "last"]
      return (previous + next).contains { times.contains($0.lower) } ? .finishedPast(follower) : nil
    }
    if gone == ["will"] {
      if result == .past { return past(follower) }
      let marks: Set = ["if", "when", "before", "after", "until", "unless", "once"]
      let mark = (clause + new).last { marks.contains($0.lower) }
      return result == .ing ? nil : mark.map { .noWill(after: $0.token.text) }
    }
    let isVerb =
      main.new != nil || nextPart == .verb || next.first { $0.tag != .adverb }?.tag == .verb
    if gone.isSubset(of: Words.be), gone.count == 1, isVerb, result != .ing {
      return .noBe(old.first { gone.contains($0.lower) }?.token.text ?? "be", before: follower)
    }
    return nil
  }

  private func helperCame(_ came: Set<String>, _ main: (old: String?, new: String?)) -> GrammarRule?
  {
    if came == ["to"] {
      let behind = (new.drop { $0.lower != "to" }.dropFirst() + next).first
      let place = place(of: "to").map { $0 + 1 } ?? 0
      let part = sentence.part(at: place, plain: behind?.lemma ?? "")
      return part == .verb ? .to(before: behind?.token.text ?? "") : nil
    }
    if let word = came.first(where: Words.doing.contains),
      came.isSubset(of: Words.doing.union(["not"]))
    {
      let helper = shown(word)
      let isDenied =
        helper.lowercased().hasSuffix("n't") || came.contains("not")
        || (new.drop { $0.token.text != helper }.dropFirst() + next).first?.lower == "not"
      return isDenied ? .needsDoNot(helper) : .needsDo(helper)
    }
    guard let word = came.first, came.count == 1, Words.be.contains(word) else { return nil }
    if let made = main.new, let plain = lemma(made) {
      return switch VerbForm(made, lemma: plain) {
      case .ing: .continuous(shown(made), after: shown(word))
      case .past: .participle(after: shown(word))
      default: nil
      }
    }
    let rest = Array(new.drop { $0.lower != word }.dropFirst()) + next
    let verb = rest.prefix(3).first { $0.tag == .verb && Words.feeling($0.lower) == nil }
    if verb?.lower.hasSuffix("ing") == true { return .needsBe(shown(word)) }
    // "will be held" had its verb. What was missing there is the passive.
    return verb == nil ? .missingBe(shown(word)) : nil
  }

  // MARK: Nouns and other words

  private var noun: GrammarRule? {
    // "The informations are" changes in two words.
    let (from, to) = (
      removed.filter { !Words.be.contains($0) }, added.filter { !Words.be.contains($0) }
    )
    guard from.count == 1, to.count == 1, let from = from.first, let to = to.first,
      let plain = Self.short(from, to) ?? lemma(to),
      Self.short(from, to) != nil || plain == lemma(from) || from == plain + "s",
      to == plain || !["ing", "ed"].contains(where: to.hasSuffix),
      part(of: to, plain: plain) == .noun
    else { return nil }
    let word = shown(to)
    if Words.uncountable.contains(to), from == to + "s" { return .uncountable(word) }
    // "Children" is the plain form of "childrens" only.
    return to == plain && lemma(to) == to ? .singular(word) : .plural(word)
  }

  /// "my friend book" and "my friend's book".
  private var possessive: GrammarRule? {
    guard removed.count == 1, added.count == 1, added[0].hasSuffix("'s"),
      added[0] == removed[0] + "'s" || added[0].replacing("'", with: "") == removed[0],
      next.first.map({ [.noun, .adjective].contains($0.tag) }) == true
    else { return nil }
    return .possessive(change.right)
  }

  private var feeling: GrammarRule? {
    guard removed.count == 1, added.count == 1, let stem = Words.feeling(removed[0]),
      stem == Words.feeling(added[0]),
      let last = (previous + new.dropLast()).last(where: { $0.tag != .adverb && $0.lower != "not" }
      ),
      Words.be.contains(Words.verb(last.lower)) || Words.linking.contains(last.lemma ?? ""),
      // "It surprised me" has an object, "I am surprised" has none.
      next.first.map({ $0.tag != .pronoun && $0.tag != .determiner }) ?? true
    else { return nil }
    let word = shown(added[0])
    if word.hasSuffix("ed") { return removed[0].hasSuffix("ed") ? nil : .feeling(word) }
    return word.hasSuffix("ing") && stem != "worr" ? .cause(word) : nil
  }

  private var wordPair: GrammarRule? {
    guard let from = removed.first, let to = added.first else { return nil }
    guard let pair = GrammarPair.of(lemma(from) ?? from, lemma(to) ?? to) else { return nil }
    // "Very good" is right too, "very like" is not.
    // "Take effect" is a phrase of its own.
    let isPhrase = pair == .affectEffect && previous.last?.lemma == "take"
    return isPhrase || (pair == .veryReally && nextPart != .verb) ? nil : .pair(pair)
  }

  /// "buyed"
  private var irregularPast: GrammarRule? {
    guard removed.count == 1, added.count == 1, removed[0].hasSuffix("ed"),
      !added[0].hasSuffix("ed"), let plain = lemma(added[0]),
      plain != added[0] || Words.unchanging.contains(plain),
      [plain + "ed", plain + "d", plain + String(plain.suffix(1)) + "ed"].contains(removed[0])
    else { return nil }
    if Words.unchanging.contains(added[0]) { return .irregularPast(shown(added[0])) }
    if participle(added[0]) != nil { return .irregularParticiple(shown(added[0])) }
    return Words.participles.contains(added[0]) ? nil : .irregularPast(shown(added[0]))
  }

  private var spelling: GrammarRule? {
    // "dont"
    if change.right.contains(where: { "'’".contains($0) }),
      change.right.lowercased().filter({ !"'’".contains($0) }) == change.wrong.lowercased()
    {
      return .spelled(change.right)
    }
    guard removed.count == 1, (1...2).contains(added.count),
      let wrong = old.first(where: {
        $0.lower == removed[0]
      }), wrong.lemma == nil, !EnglishSpelling.shared.isFrequent(removed[0]),
      !removed[0].contains(where: \.isNumber),
      added.allSatisfy({ lemma($0) != nil }), isNear(removed[0], added.joined())
    else { return nil }
    return .spelled(added.map(shown).joined(separator: " "))
  }

  /// A few letters apart. A larger distance is another word.
  private func isNear(_ a: String, _ b: String) -> Bool {
    let (a, b) = (Array(a), Array(b))
    var row = Array(0...b.count)
    for (i, letter) in a.enumerated() {
      var corner = row[0]
      row[0] = i + 1
      for (j, other) in b.enumerated() {
        let step = min(row[j] + 1, row[j + 1] + 1, corner + (letter == other ? 0 : 1))
        corner = row[j + 1]
        row[j + 1] = step
      }
    }
    return row[b.count] <= max(2, b.count / 3)
  }
}
