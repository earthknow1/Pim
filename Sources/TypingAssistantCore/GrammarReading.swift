import Foundation
import NaturalLanguage

/// Whether a word is a noun or a verb where it stands. "Fix" and "work" are both, and the tagger of
/// macOS takes one for the other in every eighth sentence that was built to try it. The words around
/// decide, and without them nothing is said.
struct GrammarReading {
  enum Part { case noun, verb }
  private typealias Words = GrammarWords

  /// The corrected sentence without its marks.
  let words: [GrammarWords.Word]

  func part(at place: Int, plain: String) -> Part? {
    guard words.indices.contains(place), let tag = words[place].tag,
      [.noun, .verb, .adjective, .otherWord].contains(tag) || plain == "like"
    else { return nil }
    if let part = around(place, plain: plain) { return part }
    switch tag {
    case .verb:
      // "She sells cakes and drinks" and "she cooks and cleans the house"
      let next = words.dropFirst(place + 1).first
      let hasObject =
        next.map { Words.articles.contains($0.lower) || !Words.forms($0.lower).isEmpty } ?? false
      return hasObject || lacksVerb(without: place) ? .verb : nil
    case .noun: return Self.canBeVerb(plain) ? nil : .noun
    default: return nil
    }
  }

  /// The word that asks for a plain verb or a participle at this place: "didn't" in "He didn't go",
  /// and "does" in "Does your father work".
  func helper(in helpers: Set<String>, before place: Int) -> String? {
    let passed: Set<NLTag> = [.adverb, .pronoun, .noun, .determiner, .adjective]
    for spot in (0..<place).reversed().prefix(6) {
      let word = words[spot]
      if helpers.contains(Words.verb(word.lower)) {
        return word.token.text
      }
      guard let tag = word.tag, passed.contains(tag) || word.lower == "not" else { return nil }
    }
    return nil
  }

  /// The "made" of "She made the staff work", but not of "The song she made plays".
  func causer(before place: Int) -> String? {
    let phrase: Set<NLTag> = [.determiner, .adjective, .noun, .pronoun]
    guard let last = words[..<place].last,
      last.tag == .noun || Words.forms(last.lower).contains(.object)
    else { return nil }
    for word in words[..<(place - 1)].reversed().prefix(4) {
      if Self.causes.contains(word.lemma ?? word.lower) {
        return lacksVerb(without: place) ? nil : word.token.text
      }
      // "She made a birthday wish"
      guard let tag = word.tag, phrase.contains(tag), !Self.one.contains(word.lower) else {
        return nil
      }
    }
    return nil
  }

  private func around(_ place: Int, plain: String) -> Part? {
    let word = words[place]
    let isPlain = word.lower == plain
    guard place > 0 else { return nil }
    let last = words[place - 1]
    let before = place > 1 ? words[place - 2] : nil
    let causes = before.map { Self.causes.contains($0.lemma ?? $0.lower) } ?? false
    let forms = Words.forms(last.lower)
    let isOwner = forms.contains(.beforeNoun)

    guard isPlain || word.lower.hasSuffix("s") else {
      if ["ing", "ed"].contains(where: word.lower.hasSuffix) {
        let isNoun = isOwner || Words.articles.contains(last.lower) || last.tag == .adjective
        return isNoun ? nil : .verb
      }
      return Words.isIrregularPast(word.lower) || word.tag == .verb
        ? .verb : word.tag == .noun ? .noun : nil
    }
    if isPlain, causer(before: place) != nil { return .verb }
    if isOwner || Words.articles.contains(last.lower)
      || ["every", "no", "another"].contains(last.lower)
    {
      return .noun
    }
    if forms == [.subject] || last.lower == "who" { return .verb }
    if isPlain, helper(in: Words.modals.union(Words.doing), before: place) != nil { return .verb }
    if forms.contains(.object) {
      if causes { return isPlain || lacksVerb(without: place) ? .verb : nil }
      // "It works", "send you answers" and "the man who helped me works here"
      let isObject = before.map { $0.tag == .verb || $0.tag == .preposition } ?? false
      let isSubject = forms.contains(.subject) && !isObject
      return isSubject || lacksVerb(without: place) ? .verb : .noun
    }
    let lead = words[..<place].last { $0.tag != .adverb }
    if lead?.lower == "to" {
      guard isPlain else { return .noun }
      // "Wants to phone her" and "listens to music"
      let next = words.dropFirst(place + 1).first
      let hasObject =
        next.map {
          Words.articles.contains($0.lower) || !Words.forms($0.lower).isEmpty
        } ?? false
      let asker = words[..<place].dropLast().last
      if plain == "work", asker.map({ Self.goers.contains($0.lemma ?? $0.lower) }) == true {
        return .noun
      }
      let takesVerb = asker.map { Self.takers.contains($0.lemma ?? $0.lower) } ?? false
      return word.tag == .verb || takesVerb || hasObject ? .verb : nil
    }
    let isAdvice =
      last.lower == "better" && before.map { ["had", "'d"].contains($0.lower) } == true
    if isPlain, isAdvice || ["please", "not"].contains(last.lower) { return .verb }
    switch last.lower {
    case "that", "which":
      if before.map({ $0.tag == .noun || $0.tag == .pronoun }) == true { return .verb }
      return last.lower == "which" ? nil : isPlain ? .noun : .verb
    case "this": return isPlain ? .noun : .verb
    case "these", "those": return isPlain ? .verb : .noun
    default: break
    }
    // "Often visits" and "clearly works", not "two younger sisters", which the tagger calls an adverb.
    if last.tag == .adverb, word.tag != .adjective,
      last.lower.hasSuffix("ly") || Self.adverbs.contains(last.lower)
    {
      return .verb
    }
    return phrase(before: place, isPlain: isPlain)
  }

  /// "Two old shops" and "every shop" against "two friends work" and "every student works".
  private func phrase(before place: Int, isPlain: Bool) -> Part? {
    var (hasNoun, hasMany) = (false, false)
    scan: for spot in (0..<place).reversed().prefix(6) {
      let word = words[spot]
      let digits = word.token.text.filter(\.isNumber)
      if Self.many.contains(word.lower) || (!digits.isEmpty && digits != "1") {
        if hasMany { return lacksVerb(without: place) ? .verb : nil }
        return isPlain ? nil : .noun
      }
      if Self.one.contains(word.lower) {
        if isPlain {
          guard hasNoun else { return .noun }
          // "The nurses in this hospital answer", not "a coffee shop"
          if lacksVerb(without: place) { return .verb }
          let front = words[..<spot].last?.tag
          return hasMany || (front == .preposition && !Words.articles.contains(word.lower))
            ? nil : .noun
        }
        return hasNoun || !Words.articles.contains(word.lower) ? .verb : nil
      }
      if Words.articles.contains(word.lower) || Words.forms(word.lower).contains(.beforeNoun) {
        guard hasNoun else { return .noun }
        break scan
      }
      switch word.tag {
      case .noun:
        hasNoun = true
        hasMany =
          hasMany || Self.people.contains(word.lower)
          || (word.lower.hasSuffix("s") && word.lemma.map { $0 != word.lower } ?? false)
      case .adjective, .adverb: continue
      case .preposition, .verb:
        guard hasNoun else {
          if Words.helpers.contains(Words.verb(word.lower)) { return nil }
          // "The girl I met answers"
          return lacksVerb(without: place) ? .verb : .noun
        }
        break scan
      default: break scan
      }
    }
    guard hasNoun else { return nil }
    let next = words.dropFirst(place + 1).first.map { Words.verb($0.lower) } ?? ""
    if isPlain ? ["is", "was", "has"].contains(next) : ["are", "were"].contains(next) {
      return .noun
    }
    return lacksVerb(without: place) ? .verb : nil
  }

  /// "My uncle fixes bicycles" has no other verb, so "fixes" is the one. Each "who" and "when" needs a
  /// verb of its own.
  private func lacksVerb(without place: Int) -> Bool {
    var (found, needed) = (0, 1)
    var isInside = false
    for (spot, word) in words.enumerated() where spot != place {
      let next = words.dropFirst(spot + 1).first
      let startsClause =
        next.map {
          Words.forms($0.lower).contains(.subject) || Words.forms($0.lower).contains(.beforeNoun)
            || Words.articles.contains($0.lower)
        } ?? false
      // Not the month.
      let isFinite =
        Words.finite.contains(Words.verb(word.lower)) && (spot == 0 || word.token.text != "May")
      if isFinite || word.tag == .verb {
        let lead = words[..<spot].last { $0.tag != .adverb }?.lower
        let isLoose = lead == "to" || (word.lower.hasSuffix("ing") && !isInside)
        if !isLoose, !isInside {
          found += 1
          isInside = true
        }
        if Self.opinions.contains(word.lemma ?? ""), startsClause { needed += 1 }
        continue
      }
      if word.tag != .adverb, word.lower != "not" { isInside = false }
      if word.tag == .noun, let next, Words.forms(next.lower) == [.subject] { needed += 1 }
      // "What she says works", but not "What works"
      let leadsClause = spot > 0 || startsClause
      if Self.openers.contains(word.lower) || (leadsClause && Words.questions.contains(word.lower))
      {
        needed += 1
      } else if ["and", "but", "so", "that"].contains(word.lower), startsClause,
        next.map({ Words.forms($0.lower).contains(.subject) }) == true
      {
        needed += 1
      }
    }
    return found < needed
  }

  /// "Fixing" and "phoned" are words, "sistering" and "sistered" are none.
  static func canBeVerb(_ plain: String) -> Bool {
    [plain, String(plain.dropLast(plain.hasSuffix("e") ? 1 : 0)), plain + plain.suffix(1)]
      .contains { stem in
        ["ing", "ed"].contains { EnglishSpelling.shared.isKnown(stem + $0) }
      }
  }

  /// The system takes "saw" for a tool.
  static let causes: Set = ["let", "make", "help", "see", "saw", "hear", "watch"]
  private static let goers: Set = ["go", "come", "get", "drive", "walk", "ride", "travel", "way"]
  private static let takers: Set = [
    "want", "need", "decide", "have", "plan", "hope", "try", "like", "love", "start", "begin",
    "learn", "forget", "remember", "agree", "refuse", "promise", "able", "ready", "going", "how",
  ]
  private static let opinions: Set = [
    "think", "know", "say", "hope", "believe", "guess", "suppose",
  ]
  private static let openers: Set = [
    "if", "because", "while", "although", "though", "unless", "until", "whether",
  ]
  private static let adverbs: Set = [
    "always", "often", "sometimes", "never", "also", "still", "just", "already", "even", "now",
    "then", "here", "there", "upstairs", "downstairs", "abroad", "nearby", "soon", "seldom",
  ]
  private static let one: Set = ["a", "an", "one", "each", "every", "another", "this", "that"]
  private static let many: Set = [
    "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve",
    "twenty", "thirty", "forty", "fifty", "hundred", "thousand", "many", "several", "few", "some",
    "these", "those", "both", "all", "most", "more", "other", "various",
  ]
  private static let people: Set = ["people", "men", "women", "children", "police", "staff"]
}
