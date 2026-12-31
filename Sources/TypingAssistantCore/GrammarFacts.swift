import Foundation
import NaturalLanguage

/// What the writer said, and a correction has to keep: the numbers, the names, the days, who it is
/// about, each "not", and everything that is no English. Two answers of a model can agree on a change
/// that reads well and says something else, so agreement alone is not enough.
struct GrammarFacts {
  private typealias Words = GrammarWords
  private let text: String
  private let line: GrammarWords
  private let sentences: [Int]
  private let clauses: [Int]

  init(_ text: String, _ line: GrammarWords) {
    self.text = text
    self.line = line
    func starts(_ isEnd: (GrammarToken) -> Bool) -> [Int] {
      line.words.map(\.token).filter(isEnd).map { NSMaxRange($0.range) }
    }
    sentences = starts(\.endsSentence)
    clauses = starts { $0.endsSentence || Words.joints.contains($0.lower) }
  }

  /// The changes that every answer made. The changes of a sentence lean on each other, so a sentence
  /// counts as a whole: half of one answer would be a sentence that nobody wrote.
  func agreed(_ readings: [[GrammarChange]]) -> [GrammarChange] {
    let groups = readings.map { Dictionary(grouping: $0, by: { sentence($0.words.location) }) }
    return (groups.first ?? [:]).sorted { $0.key < $1.key }.flatMap { place, changes in
      let isSound =
        groups.allSatisfy { $0[place] == changes } && !changes.contains(where: isDamage)
        && keepsFacts(
          changes, of: line.words.filter { sentence($0.token.range.location) == place })
      return isSound ? changes : []
    }
  }

  /// Where each corrected sentence is, with the space that its changes take, and which changes it has.
  func sentences(of changes: [GrammarChange]) -> [(range: NSRange, changes: Range<Int>)] {
    let places = changes.map { sentence($0.words.location) }
    return Set(places).sorted().compactMap { place in
      guard let first = places.firstIndex(of: place), let last = places.lastIndex(of: place) else {
        return nil
      }
      let words = line.words.map(\.token.range).filter { sentence($0.location) == place }
      let range = (words + changes[first...last].map(\.range)).reduce(changes[first].range) {
        NSUnionRange($0, $1)
      }
      return (range, first..<(last + 1))
    }
  }

  private func sentence(_ place: Int) -> Int { sentences.count { $0 <= place } }

  /// "The team are" and "the team is", "my going" and "me going": a writer may take either, and the
  /// model knows only one of them.
  func allowsBoth(_ change: GrammarChange) -> Bool {
    let old = GrammarToken.all(in: change.wrong).map(\.lower)
    let new = GrammarToken.all(in: change.right).map(\.lower)
    if (old, new) == (["there's"], ["there", "are"]) || (old, new) == (["real"], ["really"])
      || old == ["need", "be"]
    {
      return true
    }
    let place = change.words.location
    let next = line.words.first { $0.token.range.location >= NSMaxRange(change.words) }?.lower ?? ""
    // "Help me to find it" and "help me find it"
    if old + new == ["to"], next != "to" {
      return line.words.last { NSMaxRange($0.token.range) <= place }.map { last in
        let lead = line.words.filter { NSMaxRange($0.token.range) <= place }.suffix(3)
        return last.lower != "to"
          && lead.contains {
            $0.lemma == "help" && (old == ["to"] || $0.tag == .verb)
          }
      } ?? false
    }
    guard old.count == 1, new.count == 1, let from = old.first, let to = new.first else {
      return false
    }
    if let person = Words.person(from), person == Words.person(to), next.hasSuffix("ing"),
      Words.forms(from).union(Words.forms(to)).isSuperset(of: [.beforeNoun, .object])
    {
      return Words.forms(from).contains(.beforeNoun) || isGerund(behind: change)
    }

    let isVerb = line.inside(place, length: change.words.length).first?.tag == .verb
    let numbers: [Set] = [
      ["is", "are"], ["am", "are"], ["am", "is"], ["was", "were"], ["has", "have"], ["does", "do"],
    ]
    guard
      isVerb && (to == from + "s" || from == to + "s") || numbers.contains([from, to])
        || (from == "be" && to == "is")
    else { return false }
    func isMany(_ verb: String, unlike other: String) -> Bool {
      ["are", "were", "have", "do"].contains(verb) || other == verb + "s"
    }
    let sentence = line.words.filter {
      NSMaxRange($0.token.range) <= place
        && self.sentence($0.token.range.location) == self.sentence(place)
    }
    // "I suggest that he go" and "he dare not go"
    let isPlain = to == from + "s" || from == "be"
    let isWish = zip(sentence, sentence.dropFirst()).contains { word, next in
      Self.wishes.contains(word.lemma ?? word.lower)
        && (next.lower == "that" || Words.forms(next.lower) == [.subject])
    }
    if isPlain, isWish || (["dare", "need"].contains(from) && next == "not") { return true }
    // "Either you or I am", not "Either he or she are"
    let words = sentence.map(\.lower)
    if [["either", "or"], ["neither", "nor"]].contains(where: { Set($0).isSubset(of: words) }),
      let subject = sentence.last(where: { [.noun, .pronoun].contains($0.tag) }),
      Self.agrees(subject, with: from, isMany: isMany(from, unlike: to))
    {
      return true
    }
    // "Fish and chips is my favourite meal", not "Nok and Lek is my friends"
    let rest = line.words.filter {
      $0.token.range.location >= NSMaxRange(change.words) && $0.token.isWord
    }
    if words.contains("and"), Words.be.contains(from), let last = sentence.last {
      if last.token.amount != nil { return true }
    }
    if words.contains("and"), Words.be.contains(from), let last = sentence.last, last.tag == .noun,
      last.token.text == last.lower, !sentence.contains(where: { $0.tag == .verb }),
      Words.articles.contains(next) || Words.forms(next).contains(.beforeNoun),
      let noun = rest.first(where: { $0.tag == .noun }), noun.lemma == noun.lower
    {
      return true
    }
    return isGroup(in: sentence, isPlural: isMany(to, unlike: from))
  }

  private static func agrees(
    _ subject: GrammarWords.Word, with verb: String, isMany: Bool
  ) -> Bool {
    if subject.lower == "i" { return isMany ? !["are", "were"].contains(verb) : verb != "is" }
    let many: Set = ["we", "you", "they"]
    let isPlural = subject.lower.hasSuffix("s") && subject.lemma != subject.lower
    return isMany == (many.contains(subject.lower) || isPlural)
  }

  /// "Do you mind me going", not "me wedding ring". The tagger sees the noun only behind "my".
  private func isGerund(behind change: GrammarChange) -> Bool {
    let whole = NSRange(location: 0, length: text.utf16.count)
    let end = change.words.location + change.right.utf16.count
    return GrammarWords(GrammarChange.applying([change], to: text, in: whole)).words
      .first { $0.token.range.location >= end }?.tag == .verb
  }

  /// Many that count as one: "ten kilometres is far", "the team are here". Not "team members", and not
  /// "the members of the team".
  private func isGroup(in sentence: [GrammarWords.Word], isPlural: Bool) -> Bool {
    let clause = Array(sentence.reversed().prefix { !Words.joints.contains($0.lower) }.reversed())
    if let unit = clause.last?.lemma, Self.units.contains(unit),
      clause.dropLast().last?.token.amount != nil
    {
      return true
    }
    guard let place = clause.lastIndex(where: { Self.groups.contains($0.lower) }),
      clause[(place + 1)...].first?.tag != .noun
    else { return false }
    let inside: Set<NLTag> = [.determiner, .adjective, .noun, .pronoun]
    let lead = clause[..<place].last { $0.tag.map { !inside.contains($0) } ?? true }
    if let lead, Words.prepositions.contains(lead.lower) { return false }
    // "She made the staff work"
    if let lead, GrammarReading.causes.contains(lead.lemma ?? lead.lower) { return false }
    // The police are always many.
    return clause[place].lower != "police" || !isPlural
  }

  private static let groups: Set = [
    "audience", "band", "choir", "class", "committee", "council", "couple", "crew", "crowd",
    "family",
    "government", "jury", "majority", "minority", "orchestra", "police", "public", "staff", "team",
  ]
  private static let units: Set = [
    "second", "minute", "hour", "day", "week", "month", "year", "metre", "meter", "kilometre",
    "kilometer", "mile", "litre", "liter", "gram", "kilo", "kilogram", "baht", "dollar", "pound",
    "euro", "degree", "percent",
  ]
  private static let wishes: Set = [
    "suggest", "recommend", "insist", "demand", "propose", "request", "ask", "important",
    "essential", "vital", "necessary", "crucial",
  ]

  /// A sentence that went or came, another person, or a name that the model does not know.
  private func isDamage(_ change: GrammarChange) -> Bool {
    let old = GrammarToken.all(in: change.wrong)
    let new = GrammarToken.all(in: change.right)
    let (gone, come) = (old.count(where: \.isWord), new.count(where: \.isWord))
    if abs(gone - come) > 3 || max(gone, come) > 12 { return true }
    func tabs(_ text: String) -> Int { text.count { $0.isWhitespace && $0 != " " } }
    if tabs((text as NSString).substring(with: change.range)) != tabs(change.replacement) {
      return true
    }
    // The words behind a full stop belong to a sentence that nobody asked to lose.
    if old.dropLast().contains(where: \.endsSentence) { return true }
    let (hadEnd, hasEnd) = (
      old.contains(where: \.endsSentence), new.contains(where: \.endsSentence)
    )
    if (come > gone && hasEnd && !hadEnd) || (gone > come && hadEnd && !hasEnd) { return true }

    let last = line.words.last { NSMaxRange($0.token.range) <= change.words.location }?.lower
    if old.count == 1, new.count == 1,
      losesComparison(old[0].lower, new[0].lower, behind: last ?? "")
    {
      return true
    }
    let (from, to) = (Set(old.map(\.lower)), Set(new.map(\.lower)))
    if from.subtracting(to).contains(where: { word in
      to.subtracting(from).contains { Self.isOpposite(word, $0) }
    }) {
      return true
    }

    // "Tell me where is the station" lost its only verb on the way to "where the station is".
    if new.isEmpty, old.count == 1, Words.be.contains(old[0].lower) {
      let lead = line.words.filter { NSMaxRange($0.token.range) <= change.words.location }.suffix(2)
      let next = line.words.first { $0.token.range.location >= NSMaxRange(change.words) }
      if lead.contains(where: { Words.questions.contains($0.lower) }), let next, next.token.isWord,
        ![.verb, .adverb].contains(next.tag)
      {
        return true
      }
    }

    // "Where is the bus stop." is no question about the bus.
    if gone > 0, come == 0, hasEnd { return true }

    let kept = Set(new.map(\.owner))
    if line.inside(change.words.location, length: change.words.length)
      .contains(where: { $0.isName && !kept.contains($0.token.owner) })
    {
      return true
    }

    // "It" and "they" change with the number. "He" and "she" are two people.
    func people(_ tokens: [GrammarToken]) -> Set<Int> {
      let things = Words.person("it")
      return Set(
        tokens.compactMap { Words.person($0.lower) ?? Words.person($0.stem) }.map {
          $0 == Words.person("they") ? things ?? $0 : $0
        })
    }
    let (gonePeople, newPeople) = (people(old), people(new))
    return !newPeople.isEmpty && !gonePeople.isSubset(of: newPeople)
      // "Is raining" lacks "It" in front of it, not "you" behind it.
      || old.isEmpty && new.count == 1 && !newPeople.isEmpty && isBehindLoneHelper(change)
  }

  /// "Untick" and "tick", "careful" and "careless".
  private static func isOpposite(_ a: String, _ b: String) -> Bool {
    let denials = ["un", "in", "im", "il", "ir", "dis", "non"]
    func isDenial(_ word: String, _ plain: String) -> Bool {
      plain.count > 2 && denials.contains { word == $0 + plain }
        || (word.hasSuffix("less") && plain == word.dropLast(4) + "ful")
    }
    return isDenial(a, b) || isDenial(b, a)
  }

  /// "It is expensiver" compares, and "It is expensive" does not. "As taller as" never did.
  private func losesComparison(_ old: String, _ new: String, behind last: String) -> Bool {
    ["er", "r", "est", "st"].contains { old == new + $0 }
      && !["as", "so", "too", "very", "more", "most"].contains(last)
  }

  private func isBehindLoneHelper(_ change: GrammarChange) -> Bool {
    let place = change.words.location
    let before = line.words.map(\.token).filter { $0.range.location < place }
    let behind = line.words.map(\.token).filter { $0.range.location >= place }
    let sentence = before.reversed().prefix { !$0.endsSentence }
    return sentence.count == 1 && behind.first(where: \.endsSentence)?.text != "?"
      && sentence.first.map { Words.helpers.contains($0.lower) } == true
  }

  private func keepsFacts(
    _ changes: [GrammarChange], of words: [GrammarWords.Word]
  ) -> Bool {
    func owner(_ word: GrammarWords.Word) -> GrammarChange? {
      changes.first { NSIntersectionRange($0.words, word.token.range).length > 0 }
    }
    let was = words.map(\.token)
    // In order. New words come in front of the one that they push away.
    let becomes =
      (changes.map { ($0.words.location, GrammarToken.all(in: $0.right)) }
      + words.filter { owner($0) == nil }.map { ($0.token.range.location, [$0.token]) })
      .enumerated().sorted { ($0.element.0, $0.offset) < ($1.element.0, $1.offset) }
      .flatMap(\.element.1)
    // "Too much tired" has a "much" too many. "So much free time" does not.
    let idle = words.indices.dropFirst().dropLast().filter { place in
      let follower = words[(place + 2)...].first
      return words[place].lower == "much"
        && ["too", "very", "so"].contains(words[place - 1].lower)
        && words[place + 1].tag == .adjective
        && (follower?.tag != .noun || Self.moments.contains(follower?.lower ?? ""))
    }.map { words[$0].token }
    let after = GrammarWords(becomes.map(\.text).joined(separator: " ")).words
    // "Being so patient" is more than "patience".
    func degrees(_ words: [GrammarWords.Word]) -> Int {
      zip(words, words.dropFirst()).count { $0.lower == "so" && $1.tag == .adjective }
    }
    guard Self.keepsWeights(was.filter { !idle.contains($0) }, becomes),
      degrees(words) <= degrees(after), !Self.isStillWrong(after, with: changes)
    else { return false }
    guard was.contains(where: \.isWord) == becomes.contains(where: \.isWord) else { return false }
    guard was.compactMap(\.foreign).sorted() == becomes.compactMap(\.foreign).sorted() else {
      return false
    }

    // "Fourty" had no number that could get lost.
    let spelled = changes.filter { change in
      words.contains { $0.lemma == nil && NSEqualRanges($0.token.range, change.words) }
    }.flatMap { GrammarToken.all(in: $0.right).compactMap(\.amount) }
    let (had, has) = (was.compactMap(\.amount), becomes.compactMap(\.amount))
    guard had.sorted() == has.sorted() || (had + spelled).sorted() == has.sorted() else {
      return false
    }

    // "I don't like beer, but I don't hate it" has two, and each one counts where it stands.
    func clause(_ place: Int) -> Int { clauses.count { $0 <= place } }
    let old = Dictionary(grouping: was) { clause($0.range.location) }
    var new = Dictionary(grouping: words.filter { owner($0) == nil }.map(\.token)) {
      clause($0.range.location)
    }
    // New words have no place in the line. They count from where their change begins.
    for change in changes {
      let parts = GrammarToken.all(in: change.right)
        .split(omittingEmptySubsequences: false) { Words.joints.contains($0.lower) }
      for (offset, part) in parts.enumerated() {
        new[clause(change.words.location) + offset, default: []] += part
      }
    }
    return Set(old.keys).union(new.keys).allSatisfy { place in
      let before = old[place] ?? []
      let (a, b) = (before.count(where: \.denies), (new[place] ?? []).count(where: \.denies))
      return a == b || (b == a - 1 && b > 0 && deniesTwice(before))
    }
  }

  /// Words for how much, how sure, how often and when, which a corrector drops without a trace: "This
  /// is only key we have" became "This is the key we have". Each may turn into another one of its set.
  private static let weights: [Set<String>] = [
    ["only", "just"], ["even"], ["also", "too", "either"], ["almost", "nearly"], ["always"],
    ["usually", "normally", "generally"], ["often", "frequently"], ["sometimes", "occasionally"],
    ["already", "yet", "still"], ["maybe", "perhaps", "probably", "possibly", "may", "might"],
    ["must"], ["should", "ought"], ["can", "could", "able"], ["some", "any"], ["both"],
    ["all", "every", "each"], ["many", "much", "lot", "lots"], ["few", "little", "less", "fewer"],
    ["a few", "a little"], ["before", "ago"], ["after"], ["when", "while", "during"],
    ["if", "whether"], ["or", "nor"], ["last", "lasts"], ["next"], ["least"],
  ]

  private static let moments: Set = ["now", "today", "tonight", "tomorrow", "yesterday"]
  /// The sets where a second word in the same clause adds nothing: "also … too", "maybe he might".
  private static let repeatable: Set = ["also", "already", "maybe"]

  private static func keepsWeights(_ was: [GrammarToken], _ becomes: [GrammarToken]) -> Bool {
    func counts(_ tokens: [GrammarToken]) -> [Set<String>: Int] {
      var words = zip([""] + tokens.map(\.lower), tokens.map(\.lower)).map { last, word in
        last == "a" && ["few", "little"].contains(word) ? "a \(word)" : Words.verb(word)
      }
      // "Can be able to" and "must must" say it once.
      for place in words.indices where words[place] == "able" {
        let lead = words[..<place].suffix(3)
        if lead.contains(where: ["can", "could"].contains) { words[place] = "" }
      }
      let sets = words.map { word in weights.first { $0.contains(word) } }
      return zip([nil] + sets, sets).reduce(into: [:]) { counts, pair in
        if let set = pair.1, set != pair.0 { counts[set, default: 0] += 1 }
      }
    }
    let new = counts(becomes)
    let isOneClause = !was.contains { Words.joints.contains($0.lower) }
    return counts(was).allSatisfy { set, count in
      let least = isOneClause && !set.isDisjoint(with: repeatable) ? 1 : count
      return new[set, default: 0] >= least
    }
  }

  private static let times: Set = [
    "night", "week", "weekend", "month", "year", "summer", "winter", "spring", "autumn", "time",
  ]

  /// One mistake for another: "How I can I change it", "I have gone there yesterday", "many advice".
  private static func isStillWrong(
    _ becomes: [GrammarWords.Word], with changes: [GrammarChange]
  ) -> Bool {
    let words = becomes.map(\.lower)
    let verbs = words.map(Words.verb)
    let isTwice = words.indices.dropFirst(2).contains { place in
      words[place] == words[place - 2] && Words.forms(words[place]).contains(.subject)
        && Words.modals.union(Words.be).union(Words.doing).contains(verbs[place - 1])
    }
    let counted: Set = ["many", "few", "several"]
    // Not "several software projects".
    let isCounted = words.indices.dropFirst().contains { place in
      counted.contains(words[place - 1]) && Words.uncountable.contains(words[place])
        && becomes[(place + 1)...].first?.tag != .noun
    }
    // Not "I have seen the email you sent yesterday".
    let ends = words.indices.filter { place in
      let next = words.dropFirst(place + 1).first ?? ""
      return ["yesterday", "ago"].contains(words[place])
        || words[place] == "last" && (times.contains(next) || Words.calendar.contains(next))
          && !(place > 0 && Words.articles.contains(words[place - 1]))
    }
    let borders = Words.joints.subtracting([","])
    func isOver(behind verb: Range<Int>) -> Bool {
      ends.contains { end in
        // "The shoes I bought yesterday fit"
        if end < verb.lowerBound, becomes[..<end].contains(where: { $0.tag == .verb }) {
          return false
        }
        let between =
          end < verb.lowerBound
          ? becomes[(end + 1)..<verb.lowerBound].dropLast()
          : becomes[verb.upperBound..<end].dropFirst()
        return !between.contains {
          borders.contains($0.lower) || Words.forms($0.lower).contains(.subject) || $0.tag == .verb
        }
      }
    }
    let isPerfect = words.indices.dropLast().contains { place in
      ["have", "has"].contains(verbs[place]) && Words.participles.contains(words[place + 1])
        && isOver(behind: place..<(place + 2))
    }
    // "The club hold its show last week" is no "holds".
    let reading = GrammarReading(words: becomes.filter(\.token.isWord))
    let isPresent = changes.contains { change in
      let (old, new) = (change.wrong.lowercased(), change.right.lowercased())
      guard old.count > 1, new.hasPrefix(old.dropLast(old.hasSuffix("y") ? 1 : 0)),
        new.hasSuffix("s"), new != old,
        let place = words.firstIndex(of: new),
        let word = reading.words.firstIndex(where: { $0.lower == new }),
        reading.part(at: word, plain: old) == .verb
      else { return false }
      return isOver(behind: place..<(place + 1))
    }
    return isTwice || isCounted || ((isPerfect || isPresent) && !words.contains("since"))
  }

  /// "I don't have nothing" and "Nobody didn't come" mean one "not". "I can't not go" and "There is
  /// nothing I can't do" mean both.
  private func deniesTwice(_ clause: [GrammarToken]) -> Bool {
    let places = clause.indices.filter { clause[$0].denies }
    guard places.count == 2 else { return false }
    let isNot = places.map { !Words.quantities.contains(clause[$0].lower) }
    let between = clause[(places[0] + 1)..<places[1]]
    // "That is not nothing" is right.
    func isPlain(_ word: String) -> Bool { word == "not" || Words.be.contains(Words.verb(word)) }
    let hasOwnSubject = between.contains { Words.forms($0.lower).contains(.subject) }
    return isNot[0] != isNot[1] && !hasOwnSubject && between.count <= (isNot[0] ? 4 : 1)
      && !(between.isEmpty && isPlain(clause[places[0]].lower))
  }
}

extension GrammarToken {
  var endsSentence: Bool { ".!?".contains(text) }
  /// "Nok" of "Nok's".
  var owner: String { lower.hasSuffix("'s") ? String(lower.dropLast(2)) : plain.lowercased() }
  /// "he" of "he's" and "he'll".
  var stem: String { String(lower.prefix { $0 != "'" }) }

  var denies: Bool {
    lower.hasSuffix("n't") || GrammarWords.denials.contains(lower)
      || (lower.hasSuffix("nt") && GrammarWords.helpers.contains(String(lower.dropLast(2))))
      || ["cant", "wont"].contains(lower)
  }

  /// A number, a day or a month, however it is written.
  var amount: String? {
    let digits = text.filter(\.isNumber)
    if !digits.isEmpty { return digits }
    // "two-year" holds the two of "two years", and "twenty-one" is more than its twenty.
    let known = GrammarWords.numbers.union(GrammarWords.calendar)
    let parts = lower.split(separator: "-").map { $0.hasSuffix("s") ? $0.dropLast() : $0 }
      .map(String.init)
    guard parts.contains(where: known.contains) else { return nil }
    return parts.filter { known.contains($0) || $0 == "one" }.joined(separator: "-")
  }

  /// Thai, an emoji, the "+" of "C++" or any other sign that is no plain English writing.
  var foreign: String? {
    let isEnglish = text.unicodeScalars.allSatisfy {
      $0.isASCII && isWord || ($0.properties.isAlphabetic && $0.value < 0x250)
        || ".,!?;:'\"()-“”‘’—–…".unicodeScalars.contains($0)
    }
    return isEnglish ? nil : text
  }
}
