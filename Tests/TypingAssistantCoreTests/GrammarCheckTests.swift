import Foundation
import Testing

@testable import TypingAssistant
@testable import TypingAssistantCore

extension GrammarCheck {
  /// The same answer to every question about each line.
  init(_ source: String, answered answer: String) {
    let lines = Self.passages(in: answer).map { (answer as NSString).substring(with: $0) }
    self.init(
      source,
      passages: zip(Self.passages(in: source), lines).map { .init(range: $0, answers: [$1]) })
  }
}

@Suite struct GrammarCheckTests {
  private func check(_ source: String, _ answers: String...) -> GrammarCheck {
    let whole = NSRange(location: 0, length: source.utf16.count)
    return GrammarCheck(source, passages: [.init(range: whole, answers: answers)])
  }

  struct Example: CustomTestStringConvertible, Sendable {
    let source: String
    let answer: String
    let wrong: String
    let right: String
    let rule: GrammarRule
    var testDescription: String { source }
    init(
      _ source: String, _ answer: String, _ wrong: String, _ right: String, _ rule: GrammarRule
    ) {
      (self.source, self.answer, self.wrong, self.right) = (source, answer, wrong, right)
      self.rule = rule
    }
  }

  static let examples: [Example] = [
    .init("He go to work.", "He goes to work.", "go", "goes", .singularVerb("goes")),
    .init("My friends is waiting.", "My friends are waiting.", "is", "are", .pluralVerb("are")),
    .init(
      "Last night I watch a film.", "Last night I watched a film.", "watch", "watched",
      .past("watched")),
    .init(
      "She has finished it yesterday.", "She finished it yesterday.", "has", "",
      .finishedPast("finished")),
    .init(
      "I live here since 2019.", "I have lived here since 2019.", "live", "have lived",
      .perfect("have lived")),
    .init(
      "If I will have time, I will call.", "If I have time, I will call.", "will", "",
      .noWill(after: "If")),
    .init(
      "He can speaks Japanese.", "He can speak Japanese.", "speaks", "speak",
      .base(after: "can")),
    .init(
      "We cannot found the problem.", "We cannot find the problem.", "found", "find",
      .base(after: "cannot")),
    .init(
      "She don't has time.", "She doesn't have time.", "don't has", "doesn't have",
      .base(after: "doesn't")),
    .init(
      "I enjoy to cook at home.", "I enjoy cooking at home.", "to cook", "cooking",
      .ing(after: "enjoy")),
    .init(
      "I look forward to hear from you.", "I look forward to hearing from you.", "hear",
      "hearing", .ing(after: "to")),
    .init(
      "The report was wrote by Nan.", "The report was written by Nan.", "wrote", "written",
      .participle(after: "was")),
    .init("She wants buy a bag.", "She wants to buy a bag.", "", "to", .to(before: "buy")),
    .init(
      "They let us to use the room.", "They let us use the room.", "to", "",
      .noTo(before: "use")),
    .init("I am agree with you.", "I agree with you.", "am", "", .noBe("am", before: "agree")),
    .init("She very tired today.", "She is very tired today.", "", "is", .missingBe("is")),
    .init("Where you going?", "Where are you going?", "", "are", .needsBe("are")),
    .init("I want to be engineer.", "I want to be an engineer.", "", "an", .needsAn),
    .init("He bought a umbrella.", "He bought an umbrella.", "a", "an", .an(before: "umbrella")),
    .init(
      "She is best student here.", "She is the best student here.", "", "the",
      .theBeforeSuperlative),
    .init("This is my the book.", "This is my book.", "the", "", .noSecond("my")),
    .init(
      "It is the place where can we eat.", "It is the place where we can eat.", "can we", "we can",
      .order("we can")),
    .init("You was late.", "You were late.", "was", "were", .verbFor("You", "were")),
    .init("I need the help today.", "I need help today.", "the", "", .noThe),
    .init(
      "I have three brother.", "I have three brothers.", "brother", "brothers",
      .plural("brothers")),
    .init(
      "We need more informations.", "We need more information.", "informations",
      "information", .uncountable("information")),
    .init(
      "I arrived to the airport.", "I arrived at the airport.", "to", "at",
      .preposition("at", phrase: "arrived at the airport")),
    .init(
      "I listen music every day.", "I listen to music every day.", "", "to",
      .needsPreposition("to", phrase: "listen to music")),
    .init(
      "We discussed about the budget.", "We discussed the budget.", "about", "",
      .noPreposition("about", phrase: "discussed the budget")),
    .init("The meeting is in Monday.", "The meeting is on Monday.", "in", "on", .dayOn),
    .init(
      "I have waited since two years.", "I have waited for two years.", "since", "for",
      .duration),
    .init("My brother and me went home.", "My brother and I went home.", "me", "I", .subject("I")),
    .init(
      "Me and him went home.", "He and I went home.", "Me and him", "He and I",
      .subject("He and I")),
    .init("This book is my.", "This book is mine.", "my", "mine", .withoutNoun("mine")),
    .init(
      "The company changed it's logo.", "The company changed its logo.", "it's", "its",
      .itsOwn),
    .init("Its a good idea.", "It's a good idea.", "Its", "It's", .itIs),
    .init(
      "I don't know where is he.", "I don't know where he is.", "is he", "he is",
      .tellingOrder("he is")),
    .init(
      "Although it was late, but we went out.", "Although it was late, we went out.", "but", "",
      .oneOf("although", "but")),
    .init(
      "This road is more long.", "This road is longer.", "more long", "longer",
      .shortComparison("longer")),
    .init("It is more faster now.", "It is faster now.", "more", "", .alreadyCompared("faster")),
    .init(
      "Your idea is gooder.", "Your idea is better.", "gooder", "better",
      .irregular("good", "better")),
    .init(
      "The bus stop is farer away than I thought.", "The bus stop is farther away than I thought.",
      "farer", "farther", .irregular("far", "farther")),
    .init(
      "It is more far than the bank.", "It is further than the bank.", "more far", "further",
      .irregular("far", "further")),
    .init(
      "This one is beter than that.", "This one is better than that.", "beter", "better",
      .spelled("better")),
    .init(
      "This is the worsest idea.", "This is the worst idea.", "worsest", "worst",
      .irregular("bad", "worst")),
    .init(
      "I am very boring in this class.", "I am very bored in this class.", "boring", "bored",
      .feeling("bored")),
    .init("I did a mistake.", "I made a mistake.", "did", "made", .pair(.makeDo)),
    .init(
      "We recieved the box.", "We received the box.", "recieved", "received",
      .spelled("received")),
    .init("See you on friday.", "See you on Friday.", "friday", "Friday", .capital("Friday")),
    .init(
      "If I have money, I would buy a car.", "If I had money, I would buy a car.", "have", "had",
      .unreal("had")),
    .init("I wish I have a car.", "I wish I had a car.", "have", "had", .unreal("had")),
    .init(
      "When I was young, I will play here.", "When I was young, I played here.", "will play",
      "played", .past("played")),
    .init("I didn't saw him.", "I didn't see him.", "saw", "see", .base(after: "didn't")),
    .init("She made me cried.", "She made me cry.", "cried", "cry", .base(after: "made")),
    .init("She teached me.", "She taught me.", "teached", "taught", .irregularPast("taught")),
    .init(
      "This is my friend book.", "This is my friend's book.", "friend", "friend's",
      .possessive("friend's")),
    .init(
      "This book is interest.", "This book is interesting.", "interest", "interesting",
      .cause("interesting")),
    .init(
      "The informations are wrong.", "The information is wrong.", "informations are",
      "information is", .uncountable("information")),
    .init("The door is is closed.", "The door is closed.", "is", "", .doubled("is")),
    .init("I need the the file.", "I need the file.", "the", "", .doubled("the")),
    .init("He want eat rice.", "He wants to eat rice.", "want", "wants to", .to(before: "eat")),
    .init("I have lunch yesterday.", "I had lunch yesterday.", "have", "had", .past("had")),
    .init(
      "He doesn't has time.", "He doesn't have time.", "has", "have", .base(after: "doesn't")),
    .init(
      "If I am you, I would leave.", "If I were you, I would leave.", "am", "were",
      .unreal("were")),
    .init("He entered forest.", "He entered the forest.", "", "the", .needsThe),
    .init("I dont know.", "I don't know.", "dont", "don't", .spelled("don't")),
    .init(
      "I've never went there.", "I've never gone there.", "went", "gone",
      .participle(after: "I've")),
    .init(
      "She's already ate lunch.", "She's already eaten lunch.", "ate", "eaten",
      .participle(after: "She's")),
    .init(
      "I have eated lunch.", "I have eaten lunch.", "eated", "eaten", .irregularParticiple("eaten")),
    .init("Its stopped raining.", "It's stopped raining.", "Its", "It's", .itIs),
    .init(
      "Do you know where is Dr. Smith's office?", "Do you know where Dr. Smith's office is?",
      "is Dr. Smith's office", "Dr. Smith's office is", .tellingOrder("Dr. Smith's office is")),
    .init("Where can I park my car.", "Where can I park my car?", ".", "?", .question),
    .init("What is your name", "What is your name?", "", "?", .question),
    .init("We waited for a hour.", "We waited for an hour.", "a", "an", .an(before: "hour")),
    .init(
      "He has an university degree.", "He has a university degree.", "an", "a",
      .a(before: "university")),
    .init("You is late.", "You are late.", "is", "are", .verbFor("You", "are")),
    .init(
      "My friends and I is late.", "My friends and I are late.", "is", "are", .pluralVerb("are")),
    .init(
      "Please gives me the menu.", "Please give me the menu.", "gives", "give",
      .base(after: "Please")),
    .init(
      "Has anyone saw my keys?", "Has anyone seen my keys?", "saw", "seen",
      .participle(after: "Has")),
    .init(
      "She was sleep at ten.", "She was sleeping at ten.", "sleep", "sleeping",
      .continuous("sleeping", after: "was")),
    .init(
      "How long have you waiting?", "How long have you been waiting?", "", "been",
      .needsBe("been")),
    .init(
      "He has buyed a car.", "He has bought a car.", "buyed", "bought",
      .irregularParticiple("bought")),
    .init("He not like it.", "He does not like it.", "", "does", .needsDoNot("does")),
    .init("I putted it there.", "I put it there.", "putted", "put", .irregularPast("put")),
    .init(
      "What you are doing?", "What are you doing?", "you are", "are you",
      .askingOrder("are you")),
    .init("I go there twice week.", "I go there twice a week.", "", "a", .per),
    .init("This is a my book.", "This is my book.", "a", "", .noSecond("my")),
    .init("He gave me an advice.", "He gave me advice.", "an", "", .noA),
    .init(
      "I have two childrens.", "I have two children.", "childrens", "children",
      .plural("children")),
    .init("I go to works by bus.", "I go to work by bus.", "works", "work", .uncountable("work")),
    .init(
      "I listen music.", "I listen to music.", "", "to",
      .needsPreposition("to", phrase: "listen to music")),
  ]

  /// "Fix", "plan" and "visit" are nouns and verbs. The tagger of macOS gave a false reason in every
  /// eighth of 10,364 sentences like these.
  @Test func aWordThatIsNounAndVerbIsReadFromItsNeighbours() {
    func expect(
      _ wrong: String, _ right: String, _ rule: GrammarRule, _ line: Int = #line
    ) {
      let result = check(wrong, right, right)
      let location = SourceLocation(
        fileID: #fileID, filePath: #filePath, line: line, column: 1)
      #expect(result.text == right, sourceLocation: location)
      #expect(result.mistakes.map(\.rule) == [rule], "\(wrong)", sourceLocation: location)
    }
    for (plain, third, past, ing, rest) in [
      ("fix", "fixes", "fixed", "fixing", "bicycles for a living"),
      ("work", "works", "worked", "working", "at the airport"),
      ("smell", "smells", "smelled", "smelling", "like fresh bread"),
      ("visit", "visits", "visited", "visiting", "the temple in May"),
      ("paint", "paints", "painted", "painting", "old houses"),
      ("park", "parks", "parked", "parking", "near the bank"),
      ("answer", "answers", "answered", "answering", "all my questions"),
      ("rent", "rents", "rented", "renting", "a room near the school"),
      ("order", "orders", "ordered", "ordering", "the same soup"),
      ("leave", "leaves", "left", "leaving", "at seven"),
    ] {
      for one in [
        "My uncle", "The woman next door", "The man who lives upstairs", "The girl I met",
        "Every student here", "The shop on the corner", "He", "My uncle often", "What she says",
        "The man who helped me", "I know why my uncle", "My uncle, who wants to go,",
      ] { expect("\(one) \(plain) \(rest).", "\(one) \(third) \(rest).", .singularVerb(third)) }
      for many in [
        "My parents", "The people upstairs", "Both of my brothers", "The flowers on your desk",
        "The nurses in this hospital", "Most tourists", "These shops", "The boys and the girls",
        "People that", "People who help me",
      ] { expect("\(many) \(third) \(rest).", "\(many) \(plain) \(rest).", .pluralVerb(plain)) }
      for (lead, word) in [
        ("Does your father", "Does"), ("My sister doesn't", "doesn't"), ("You should", "should"),
        ("Please", "Please"), ("The girls want to", "to"), ("The boss made her", "made"),
        ("The boss made the staff", "made"), ("I saw him", "saw"), ("Please do not", "do"),
        ("I did the test, and he can", "can"),
      ] {
        for form in [third, past] {
          expect("\(lead) \(form) \(rest).", "\(lead) \(plain) \(rest).", .base(after: word))
        }
      }
      expect(
        "Last week my uncle \(plain) \(rest).", "Last week my uncle \(past) \(rest).", .past(past))
      expect("She enjoys \(plain) \(rest).", "She enjoys \(ing) \(rest).", .ing(after: "enjoys"))
      expect("She wants \(plain) \(rest).", "She wants to \(plain) \(rest).", .to(before: plain))
      for lead in ["Let me", "You had better", "He can"] {
        expect("\(lead) to \(plain) \(rest).", "\(lead) \(plain) \(rest).", .noTo(before: plain))
      }
    }
    for (one, many) in [
      ("visit", "visits"), ("plan", "plans"), ("shop", "shops"), ("answer", "answers"),
      ("brush", "brushes"), ("copy", "copies"), ("list", "lists"), ("phone", "phones"),
      ("film", "films"), ("ticket", "tickets"),
    ] {
      for frame in [
        "We have six * here.", "These * are new.", "I need three more * by Friday.",
        "The two old * are mine.", "I have two younger * now.", "Where are the *?",
        "A lot of the * are gone.", "I will send you * tonight.", "He talked to * about it.",
        "We did the old * last night.", "The office * are new.",
      ] {
        expect(
          frame.replacing("*", with: one), frame.replacing("*", with: many), .plural(many))
      }
      for frame in [
        "Every * was new.", "This * is mine.", "He made another * for me.",
        "I think that * is new.", "I did the * last night.", "The office * is new.",
        "She made a birthday * for me.",
      ] {
        expect(
          frame.replacing("*", with: many), frame.replacing("*", with: one), .singular(one))
      }
    }
  }

  /// Verbs that the tagger never takes for one in these places.
  @Test(
    arguments: [
      ("I have a friend who turn left.", "I have a friend who turns left.", .singularVerb("turns")),
      ("He clearly plant trees.", "He clearly plants trees.", .singularVerb("plants")),
      ("When the road turn left, stop.", "When the road turns left, stop.", .singularVerb("turns")),
      ("Yesterday he worry about it.", "Yesterday he worried about it.", .past("worried")),
      (
        "They decided taxi along the river.", "They decided to taxi along the river.",
        .to(before: "taxi")
      ),
      (
        "He came here to phones her mother.", "He came here to phone her mother.",
        .base(after: "to")
      ),
      (
        "Does your father worried about it?", "Does your father worry about it?",
        .base(after: "Does")
      ),
      (
        "Do not forget that the draft miss the point.",
        "Do not forget that the draft misses the point.", .singularVerb("misses")
      ),
      (
        "The draft we sent miss the point.", "The draft we sent misses the point.",
        .singularVerb("misses")
      ),
    ] as [(String, String, GrammarRule)])
  func aVerbThatLooksLikeANounIsOne(source: String, answer: String, rule: GrammarRule) {
    #expect(check(source, answer).mistakes.map(\.rule) == [rule])
  }

  @Test func aQuestionInsideASentenceLosesItsHelper() {
    let result = check("He asked me why did I leave.", "He asked me why I left.")
    #expect(result.mistakes.map(\.rule) == [.noDo("did"), .withoutDo("left", helper: "did")])
  }

  /// Nothing around these says why, and a set phrase needs no rule.
  @Test(arguments: [
    ("I play guitar.", "I play the guitar."), ("I run in morning.", "I run in the morning."),
    ("He is a tall.", "He is tall."), ("See you the next week.", "See you next week."),
    ("He plays a violin well.", "He plays the violin well."),
    ("I stayed at the home.", "I stayed at home."),
    ("We meet in the Room 302.", "We meet in Room 302."),
    ("It was a very good day.", "It was a really good day."),
  ]) func aSetPhraseHasNoReason(source: String, answer: String) throws {
    #expect(try #require(check(source, answer).mistakes.first).rule == nil)
  }

  @Test(arguments: examples) func theRuleComesFromTheWords(_ example: Example) throws {
    let result = check(example.source, example.answer, example.answer)
    #expect(result.text == example.answer)
    let mistake = try #require(result.mistakes.first)
    #expect(result.mistakes.count == 1)
    #expect(mistake.wrong == example.wrong && mistake.right == example.right)
    #expect(mistake.rule == example.rule && mistake.kind == example.rule.kind)
    #expect((example.source as NSString).substring(with: mistake.range) == example.wrong)
  }

  /// A small model corrects right sentences now and then. Two answers seldom do it in the same way.
  @Test func aChangeCountsOnlyWhenBothAnswersMakeIt() {
    let source = "Each of the students has a laptop. He go home."
    let result = check(
      source, "Each of the students have a laptop. He goes home.",
      "Each of the students has a laptop. He goes home.")
    #expect(result.text == "Each of the students has a laptop. He goes home.")
    #expect(result.mistakes.map(\.right) == ["goes"])
    #expect(check(source, source).mistakes.isEmpty)
    #expect(check(source).text == source)
  }

  @Test(arguments: [
    ("The colour of the centre has travelled.", "The color of the center has traveled."),
    ("We organise it, don't we?", "We organize it, do not we?"),
    ("They were tired but happy.", "They were tired, but happy."),
    ("Please wait, it is slow.", "Please wait. It is slow."),
    ("I met Somchai at the shop.", "I met Somehow at the shop."),
    ("Run build_2 at 5pm in src/main.swift now.", "Run built 2 at 5 p.m. in main.swift now."),
    ("Is very hot today.", "Is it very hot today?"),
    ("I will meet you at 5 pm.", "I will meet you at 5 p.m."),
    ("Dr Smith is here.", "Dr. Smith is here."),
    ("Is raining outside.", "Is it raining outside."),
    ("Can I borrow you my pen?", "Can I borrow your pen?"),
  ])
  func styleNamesCodeAndOtherMeaningsStay(source: String, answer: String) {
    let result = check(source, answer, answer)
    #expect(result.text == source && result.mistakes.isEmpty)
  }

  /// The model on the Mac made each of these changes twice, or one of the same family.
  @Test(arguments: [
    ("The band are playing tonight.", "The band is playing tonight."),
    ("The hotel staff were kind.", "The hotel staff was kind."),
    ("My family live in Chiang Mai.", "My family lives in Chiang Mai."),
    ("The police are here.", "The police is here."),
    ("I can't imagine his saying that.", "I can't imagine him saying that."),
    ("I don't mind you leaving early.", "I don't mind your leaving early."),
    ("It is vital that everyone arrive on time.", "It is vital that everyone arrives on time."),
    ("I insist that he be told.", "I insist that he is told."),
    ("Three years is a long time.", "Three years are a long time."),
    ("Either you or I am wrong.", "Either you or I are wrong."),
    ("Fish and chips is my favourite meal.", "Fish and chips are my favourite meal."),
    ("I wanna go home.", "I want to go home."), ("where r u?", "where are you?"),
    ("He dare not ask.", "He dares not ask."), ("Where I live.", "Where I live?"),
    ("What a nice day.", "What a nice day?"),
    ("Either you or I am right.", "Either you or I are right."),
    ("Would you mind my opening the window?", "Would you mind me opening the window?"),
    ("The police need help.", "The police needs help."),
    ("What was a small town is now a city.", "What was a small town is now a city?"),
    ("Five and five is ten.", "Five and five are ten."),
    ("There's two of us.", "There are two of us."),
    ("It's real nice of you.", "It's really nice of you."),
    ("The class are here.", "The class is here."),
    ("I ask that he leave early.", "I ask that he leaves early."),
    ("If need be, I'll come.", "If needed, I'll come."),
    ("She helped me to find a flat.", "She helped me find a flat."),
    ("Please help us move it.", "Please help us to move it."),
  ]) func whatAWriterMayChooseStays(source: String, answer: String) {
    #expect(check(source, answer, answer).text == source)
  }

  @Test(arguments: [
    ("The team members is here.", "The team members are here."),
    ("Nok and Lek is my friends.", "Nok and Lek are my friends."),
    ("My mother and father is here.", "My mother and father are here."),
    ("The members of the team is here.", "The members of the team are here."),
    ("The police is here.", "The police are here."),
    ("My friend live here.", "My friend lives here."),
    ("I have two cat.", "I have two cats."), ("Their is a problem.", "There is a problem."),
    ("He are late.", "He is late."),
    ("The two shops was closed.", "The two shops were closed."),
    ("You wedding ring is nice.", "Your wedding ring is nice."),
    ("I like you wedding ring.", "I like your wedding ring."),
    ("The police needs help.", "The police need help."),
    (
      "My parents are doctors and my sister are a teacher.",
      "My parents are doctors and my sister is a teacher."
    ),
    ("Either he or she are wrong.", "Either he or she is wrong."),
    ("He always ask what it is.", "He always asks what it is."),
    ("He and I has a meeting.", "He and I have a meeting."),
    ("Nok and Lek has a car.", "Nok and Lek have a car."),
    ("The cat and the dog has a bed.", "The cat and the dog have a bed."),
    ("I have an important friend who work here.", "I have an important friend who works here."),
  ]) func aRealMistakeIsNoChoice(source: String, answer: String) {
    #expect(check(source, answer, answer).text == answer)
  }

  /// A corrector drops such a word without a trace, and what is left reads well.
  @Test(arguments: [
    ("This is only key we have.", "This is the key we have."),
    ("We still waiting for your reply.", "We are waiting for your reply."),
    ("He always late.", "He is late."), ("I almost finish the report.", "I finished the report."),
    ("Maybe he come late.", "He comes late."), ("You must to pay.", "You should pay."),
    ("Some of the file are missing.", "The files are missing."),
    ("There are few reason to worry.", "There are a few reasons to worry."),
    ("Please send me both file.", "Please send me the file."),
    ("I call you when I arrive.", "I will call you before I arrive."),
    ("He is too tired for drive.", "He is very tired to drive."),
    ("Tell me where is the station.", "Tell me where the station."),
    ("He must go and I must to wait.", "He must go and I wait."),
    ("I can go and he can to wait.", "I can go and he waits."),
    ("I also like tea and he is too tired.", "I also like tea and he is tired."),
    ("It is so much better.", "It is so better."),
    ("Where is the bus stop.", "Where is the bus?"),
    ("I will untick the box.", "I will tick the box."), ("He is careless.", "He is careful."),
    ("I was unable attend.", "I was able to attend."),
    ("please untick the box.", "Please tick the box."),
    ("I have so much free time.", "I have free time."),
    ("The club hold its show last week.", "The club holds its show last week."),
    ("Thanks for your being so patient.", "Thanks for your patience."),
    ("I can swim, but she is able to drive.", "I can swim, but she drives."),
    ("How do I use C++.", "How do I use C?"), ("I learn C++ now.", "I learn C now."),
  ]) func aWordThatCarriesMeaningIsNotLost(source: String, answer: String) {
    #expect(check(source, answer, answer).text == source)
  }

  @Test(arguments: [
    ("I not finish it already.", "I haven't finished it yet."),
    ("He is a student of every schools.", "He is a student of all schools."),
    ("He can able to swim.", "He is able to swim."), ("He is works here.", "He works here."),
    ("I have few money.", "I have little money."),
    ("I came two days before.", "I came two days ago."),
    ("Although it rained, but we still went.", "Although it rained, we still went."),
    ("I am too much tired today.", "I am too tired today."), ("We must must go.", "We must go."),
    ("He can be able to swim.", "He can swim."), ("He is also tired too.", "He is also tired."),
    ("I went into to school.", "I went to school."),
  ]) func aWordMayTurnIntoItsNeighbour(source: String, answer: String) {
    #expect(check(source, answer, answer).text == answer)
  }

  @Test(arguments: [
    ("How I can change my password?", "How I can I change my password?"),
    ("I have went there yesterday.", "I have gone there yesterday."),
    ("He gave me many advices.", "He gave me many advice."),
    ("Yesterday, I had gone there.", "Yesterday, I have gone there."),
    ("I has seen it two days ago.", "I have seen it two days ago."),
  ]) func oneMistakeForAnotherIsNoCorrection(source: String, answer: String) {
    #expect(check(source, answer, answer).text == source)
  }

  @Test(arguments: [
    ("I have read the email you send yesterday.", "I have read the email you sent yesterday."),
    ("I lead several software project.", "I lead several software projects."),
    ("She has several software company.", "She has several software companies."),
    ("I have seen the email Ben send yesterday.", "I have seen the email Ben sent yesterday."),
    ("I can able to swim.", "I can swim."),
    ("I need help open the door.", "I need help to open the door."),
    ("She know what happened last week.", "She knows what happened last week."),
    ("I on leave until yesterday.", "I was on leave until yesterday."),
    ("The shoes I bought yesterday fits.", "The shoes I bought yesterday fit."),
    ("The bag I bought yesterday fit well.", "The bag I bought yesterday fits well."),
    ("Please help us to to move it.", "Please help us to move it."),
  ]) func aCorrectionBesideSuchWordsIsOne(source: String, answer: String) {
    #expect(check(source, answer, answer).text == answer)
  }

  @Test func whatTheWordsDoNotProveIsADoubt() {
    let source = "Hi! He gave a old umbrella to she. It take him a hour."
    let answer = "Hi! He gave an old umbrella to her. It takes him an hour."
    let result = check(source, answer, answer)
    #expect(
      result.sentences.map(\.range) == [
        NSRange(location: 4, length: 30), NSRange(location: 35, length: 19),
      ])
    #expect(
      result.sentences.map(\.corrected) == [
        "He gave an old umbrella to her.", "It takes him an hour.",
      ])
    #expect(
      result.sentences.map(\.doubts) == [
        ["He gave an old umbrella to she."], ["It take him an hour."],
      ])
    #expect(result.text == answer && GrammarCheck(source, sentences: []).text == source)
    let last = GrammarCheck(source, sentences: Array(result.sentences.suffix(1)))
    #expect(last.text == "Hi! He gave a old umbrella to she. It takes him an hour.")
    #expect(last.mistakes.map(\.right) == ["takes", "an"])
  }

  /// Only these are taken without the examiner.
  @Test(arguments: [
    ("I bought a umbrella.", "I bought an umbrella."),
    ("He is an useful man.", "He is a useful man."),
    ("It is an one-way street.", "It is a one-way street."),
    ("Where is he.", "Where is he?"), ("Where is he", "Where is he?"),
    ("What is your name.", "What is your name?"), ("Check the adress.", "Check the address."),
    ("I recieve mail.", "I receive mail."),
  ]) func theWordsProveThisMuch(wrong: String, right: String) {
    #expect(check(wrong, right).sentences.map(\.doubts) == [[]])
  }

  @Test(arguments: [
    ("I made a vlog.", "I made a blog."), ("She has a MBA.", "She has an MBA."),
    ("I am used to getting up.", "I am used to get up."),
    ("Go there now.", "Go here now."), ("I reposted it.", "I reported it."),
    ("It is beautifull.", "It is beautiful."), ("I definatly agree.", "I definitely agree."),
    ("We ran a pretest.", "We ran a protest."), ("What is your name:", "What is your name?"),
    ("I need an unissued passport.", "I need a unissued passport."),
    ("I bought an xbox controller.", "I bought a Xbox controller."),
    ("What was the name of the man.", "What was the name of the man?"),
    ("I bought an Xbox.", "I bought a Xbox."), ("It is an X-ray.", "It is a X-ray."),
    ("Send me an mp3 file.", "Send me a mp3 file."), ("Ask an fbi agent.", "Ask a fbi agent."),
    ("It was a unanimous vote.", "It was an unanimous vote."),
    ("He met a Ugandan.", "He met an Ugandan."),
  ]) func theWordsDoNotProveThis(wrong: String, right: String) {
    let result = check(wrong, right)
    #expect(result.sentences.map(\.doubts) == [[wrong]])
    // A reason that nothing shows would be made up.
    if result.mistakes.first?.kind == .article { #expect(result.mistakes.first?.rule == nil) }
    if wrong.contains("there") { #expect(result.mistakes.first?.rule == nil) }
  }

  @Test func spacesAndLinesStayWhereTheyWere() {
    let source = "To do:\n  - Check each items ,  please\n1. He go  home\n\nสวัสดีครับ\nOK"
    let ranges = GrammarCheck.passages(in: source)
    let lines = ranges.map { (source as NSString).substring(with: $0) }
    #expect(lines == ["To do:", "Check each items ,  please", "He go  home"])
    let answers = ["To do:", "Check each item, please", "He goes home"]
    let result = GrammarCheck(
      source, passages: zip(ranges, answers).map { .init(range: $0, answers: [$1, $1]) })
    #expect(
      result.text == "To do:\n  - Check each item ,  please\n1. He goes  home\n\nสวัสดีครับ\nOK")
    #expect(result.mistakes.map(\.wrong) == ["items", "go"])
  }

  @Test func aCommaInFrontOfNewWordsTakesTheSpace() {
    let answer = "In my city, there are many temples."
    #expect(check("In my city have many temples.", answer).text == answer)
    #expect(check("He is tired", "He is very tired").text == "He is very tired")
    #expect(check("Is it far", "Is it far away").text == "Is it far away")
    #expect(check("It is far away", "It is far").text == "It is far")
  }

  /// Both answers can make the same mistake, so the facts of the sentence decide too.
  @Test(arguments: [
    ("He go home. Then he slept for a long time.", "He go home."),
    ("It works. I agree.", "It works."),
    ("It works. I agree.", "I agree."), ("Write me a poem.", "Write me a poem. The sea is blue."),
    ("Thanks for the file.", "Thanks for the file. See you soon."),
    ("Thanks. Call me.", "Thanks. See you soon. Call me."),
    ("We need 15 chairs.", "We need 50 chairs."), ("We need chairs.", "We need 5 chairs."),
    ("We need two boxes.", "We need three boxes."), ("Call me in May.", "Call me in March."),
    ("I do not agree.", "I do agree."), ("I can't come.", "I can come."),
    ("Call me when you have time.", "Call me when you don't have time."),
    ("He left without his key.", "He left with his key."),
    ("I don't like beer, but I don't hate it.", "I don't like beer, but I hate it."),
    ("If you can come and you can't stay, call.", "If you can't come and you can stay, call."),
    ("He go home and he did not eat.", "He goes home and he did eat."),
    ("Pim is here.", "Jim is here."), ("He is my friend.", "She is my friend."),
    ("I called him.", "I called her."),
    ("Please type `I student` here.", "Please type `I am a student` here."),
    ("Send it tomorrow ครับ", "Send it tomorrow."), ("Send it today 🙏", "Send it today."),
    ("Send it to 👩‍👩‍👧 today.", "Send it to 👩‍👧 today."), ("He go home.", "He goes\nhome."),
    ("He go home.", ""), ("I can't not go to work.", "I can't go to work."),
    ("I don't want you to not come.", "I don't want you to come."),
    ("It is expensiver.", "It is expensive."), ("You go. I can't.", "You go!"),
    ("You go. I stay.", "You go!"),
    ("That is not nothing.", "That is nothing."),
    ("There is nothing I can't do.", "There is nothing I can do."),
    ("Nobody told me he isn't coming.", "Nobody told me he is coming."),
    ("I won't go unless you come.", "I will go unless you come."),
    ("He didn't leave without his key.", "He left without his key."),
    ("My sister said he's coming.", "My sister said she's coming."),
    ("I need twenty-one chairs.", "I need twenty-two chairs."),
    ("One\tTwo two\tThree", "One\tThree"),
  ]) func anAgreedChangeStillKeepsTheFacts(source: String, answer: String) {
    #expect(check(source, answer, answer).text == source)
  }

  @Test(arguments: [
    ("Why you not answer me?", "Why aren't you answering me?"),
    ("I live here since 5 years.", "I have lived here for 5 years."),
    ("Nobody didn't come.", "Nobody came."), ("I no have money.", "I don't have money."),
    ("I don't have nothing.", "I don't have anything."), ("I dont know.", "I don't know."),
    ("He is as taller as me.", "He is as tall as me."),
    ("I haven't no idea.", "I have no idea."), ("Nobody here didn't come.", "Nobody here came."),
    ("It is a two years contract.", "It is a two-year contract."),
    ("Mr. Smith have a car. He like it.", "Mr. Smith has a car. He likes it."),
    ("See you on wensday.", "See you on Wednesday."),
    ("We need fourty chairs.", "We need forty chairs."),
    ("I bought two books. It are good.", "I bought two books. They are good."),
    ("Definately yes.", "Definitely yes."), ("I going now 🙏", "I am going now 🙏"),
    ("He is teacher ครับ", "He is a teacher ครับ"),
  ]) func theFactsLetARealCorrectionThrough(source: String, answer: String) {
    #expect(check(source, answer, answer).text == answer)
  }

  /// Half of each answer would be a sentence that nobody wrote.
  @Test func aSentenceCountsAsAWhole() {
    let source = "Can you tell me where is the train station near the city center? He go home."
    let start = "Can you tell me where the train station near the city center is"
    #expect(
      check(source, start + "? He goes home.", start + " located? He goes home.").text
        == "Can you tell me where is the train station near the city center? He goes home.")
  }

  @Test func aLineIsReadWithoutItsNeighbours() {
    let lines = GrammarCheck(
      "I can\r\nI went every day.\r\nI can't eat meat\r\nI won't eat it",
      answered: "I can\r\nI go every day.\r\nI can eat meat\r\nI won't eat it")
    #expect(lines.text == "I can\r\nI go every day.\r\nI can't eat meat\r\nI won't eat it")
    #expect(lines.mistakes.map(\.rule) == [.present("go")])
    let listed = GrammarCheck(
      "He work\n- Its cold here. ", answered: "He works\n- It's cold here. ")
    #expect(listed.mistakes.map(\.right) == ["works", "It's"])
    #expect(listed.mistakes.last?.range == NSRange(location: 10, length: 3))
  }

  @Test func codeBetweenFencesIsNoEnglish() {
    let code = "```swift\nprint(\"He go home.\")\n```"
    #expect(GrammarCheck.passages(in: code).isEmpty)
    #expect(
      GrammarCheck.passages(in: "He go home.\n```\nHe go home.") == [
        NSRange(location: 0, length: 11)
      ])
    #expect(GrammarCheck.passages(in: code + "\nHe go home.").count == 1)
  }

  /// The change is right, but the usual reason for it would be false here.
  @Test(arguments: [
    ("It's time we go home.", "It's time we went home."),
    ("I would went there.", "I would have gone there."),
    ("The meeting will held on Friday.", "The meeting will be held on Friday."),
    ("I have told him the news before.", "I told him the news before."),
    ("He asked if I have time.", "He asked if I had time."),
    ("I went to the Japan.", "I went to Japan."),
    ("The letter wrote by Nok is here.", "The letter written by Nok is here."),
    ("See you on the Monday.", "See you on Monday."),
    ("I saw she yesterday.", "I saw her yesterday."),
    ("I no money.", "I have no money."), ("They no time then.", "They had no time then."),
    ("I take my meds.", "I take my mess."),
    ("I need the help with it.", "I need help with it."),
    ("We saw Eiffel Tower.", "We saw the Eiffel Tower."),
    ("If I was rich, I would go.", "If I were rich, I would go."),
    ("The rule will take affect now.", "The rule will take effect now."),
    ("I hope you arrived soon.", "I hope you arrive soon."),
    ("She sells cakes and drink.", "She sells cakes and drinks."),
    ("My uncle likes the office call.", "My uncle likes the office calls."),
    ("The nurses in this hospital turns left.", "The nurses in this hospital turn left."),
    ("I know that students causes trouble.", "I know that students cause trouble."),
    ("He asked the driver taxi here.", "He asked the driver to taxi here."),
    ("I love his paint.", "I love his painting."),
  ]) func aReasonThatWouldBeFalseStaysAway(source: String, answer: String) throws {
    let result = check(source, answer)
    #expect(result.text == answer)
    #expect(try #require(result.mistakes.first).rule == nil)
  }

  @Test func aSpellingReasonNamesOnlyItsWord() {
    let result = check("definately yes.", "Definitely yes.")
    #expect(result.mistakes.map(\.rule) == [.spelled("Definitely")])
    #expect(
      check("ok tomorow then.", "OK tomorrow then.").mistakes.last?.rule == .spelled("tomorrow"))
  }

  /// "can't findit." and "( noon)" came out once.
  @Test func eachSpaceGoesWhereTheAnswerHasIt() {
    for (source, answer) in [
      ("I lost my key and can't find.", "I lost my key and can't find it."),
      ("It is raining, isn't?", "It is raining, isn't it?"), ("Leave (noon).", "Leave (at noon)."),
      ("Leave (at noon).", "Leave (noon)."), ("Where can I find him is?", "Where can I find him?"),
      ("I like cats,dogs.", "I like cats and dogs."),
      ("I like cats and dogs.", "I like cats, dogs."),
      ("\"I like\" he said.", "\"I like it\" he said."), ("It is good good.", "It is good."),
      ("Go go home.", "Go home."), ("He is is happy.", "He is happy."),
      ("Who are you talking?", "Who are you talking to?"),
      ("I need the file file.", "I need the file."),
      ("Please review review\tit.", "Please review\tit."),
      ("She don't\thas time.", "She doesn't\thave time."), ("\tHe  go\thome", "\tHe  goes\thome"),
    ] { #expect(check(source, answer).text == answer) }
    #expect(check("Item item\tPrice", "Item Price").text == "Item\tPrice")
  }

  @Test func aChangeWithoutProofHasNoReason() throws {
    let mistake = try #require(
      check("Please repeat again the word.", "Please repeat the word.").mistakes.first)
    #expect(mistake.kind == .extraWord && mistake.rule == nil)
  }

  /// "Cares" is also a noun, so a title would guess.
  @Test func aFormThatNothingExplainsHasNoTitle() throws {
    let mistake = try #require(
      check("The colur is nice.", "The colour is nice.").mistakes.first)
    #expect(mistake.kind == nil && mistake.rule == nil)
    for (source, answer) in [
      ("I love his paint.", "I love his painting."), ("Nok and myself won.", "Nok and I won."),
    ] { #expect(check(source, answer).mistakes.map(\.kind) == [nil], "\(source)") }
  }

  @Test @MainActor func everyReasonSaysTheSameInBothLanguages() {
    let rules = Self.examples.map(\.rule) + GrammarPair.allCases.map { .pair($0) }
    for rule in rules {
      let reason = rule.reason
      #expect(reason.th.contains { ("ก"..."๛").contains($0) }, "\(rule)")
      #expect(!reason.en.contains { ("ก"..."๛").contains($0) }, "\(rule)")
    }
    for kind in GrammarRule.Kind.allCases {
      #expect(!kind.title.th.isEmpty && !kind.title.en.isEmpty)
    }
  }
}
