import TypingAssistantCore

/// What a person reads about a mistake. Written by hand, because a model that explains grammar makes
/// reasons up. Each text says why the new form fits, not that the rule has no exception.
extension GrammarRule.Kind {
  var title: Localized {
    switch self {
    case .agreement: Localized("กริยาไม่ตรงกับประธาน", "Agreement")
    case .tense: Localized("เวลาของกริยา", "Tense")
    case .verbForm: Localized("รูปกริยา", "Verb form")
    case .article: Localized("คำนำหน้านาม a, an, the", "Article")
    case .nounNumber: Localized("เอกพจน์และพหูพจน์", "Singular or plural")
    case .preposition: Localized("คำบุพบท", "Preposition")
    case .pronoun: Localized("คำสรรพนาม", "Pronoun")
    case .wordOrder: Localized("ลำดับคำ", "Word order")
    case .missingWord: Localized("ขาดคำ", "Missing word")
    case .extraWord: Localized("คำเกิน", "Extra word")
    case .wordChoice: Localized("เลือกคำ", "Word choice")
    case .spelling: Localized("สะกดคำ", "Spelling")
    case .punctuation: Localized("เครื่องหมาย", "Punctuation")
    case .comparison: Localized("การเปรียบเทียบ", "Comparison")
    case .capital: Localized("ตัวพิมพ์ใหญ่", "Capital letter")
    }
  }
}

extension GrammarRule {
  var reason: Localized {
    switch self {
    case .singularVerb(let verb):
      Localized(
        "ประธานเป็นเอกพจน์ จึงใช้ “\(verb)”", "The subject is singular, so the verb is “\(verb)”.")
    case .pluralVerb(let verb):
      Localized("ประธานเป็นพหูพจน์ จึงใช้ “\(verb)”", "The subject is plural, so the verb is “\(verb)”.")
    case .verbFor(let subject, let verb):
      Localized("“\(subject)” ใช้กับ “\(verb)”", "“\(subject)” goes with “\(verb)”.")
    case .past(let verb):
      Localized(
        "เรื่องนี้เกิดขึ้นแล้ว จึงใช้รูปอดีต “\(verb)”", "This already happened, so the past “\(verb)” fits.")
    case .unreal(let verb):
      Localized(
        "เป็นเรื่องสมมติ ไม่ใช่เรื่องที่เกิดจริง กริยาจึงใช้รูปอดีต “\(verb)”",
        "This is imagined, not real, so the verb steps back into the past: “\(verb)”.")
    case .finishedPast(let verb):
      Localized(
        "บอกเวลาที่ผ่านไปแล้วชัดเจน ใช้รูปอดีตธรรมดา “\(verb)” ไม่ใช้ have หรือ has",
        "The time is over and done, so use the simple past “\(verb)” without have or has.")
    case .present(let verb):
      Localized(
        "เป็นเรื่องปัจจุบันหรือเรื่องทั่วไป จึงใช้ “\(verb)”",
        "This is about now or about things in general, so use “\(verb)”.")
    case .perfect(let verb):
      Localized(
        "เกิดหรือเริ่มในอดีต แต่ยังเกี่ยวกับตอนนี้ จึงใช้ “\(verb)”",
        "It happened or began in the past and still matters now, so use “\(verb)”.")
    case .pastPerfect(let verb):
      Localized(
        "เกิดก่อนอีกเหตุการณ์หนึ่งในอดีต จึงใช้ “\(verb)”",
        "It happened before something else in the past, so use “\(verb)”.")
    case .noWill(let word):
      Localized(
        "“\(word)” ตรงนี้บอกเวลาหรือเงื่อนไข จึงใช้รูปปัจจุบันแม้พูดถึงอนาคต ไม่ใช้ will",
        "“\(word)” sets a time or a condition here, so the present stands for the future, without will."
      )
    case .base(let word) where word.lowercased() == "to":
      Localized(
        "“to” ตรงนี้นำหน้ากริยา กริยาจึงเป็นรูปเดิม ไม่ผัน",
        "“to” leads a verb here, so the verb keeps its base form.")
    case .base(let word):
      Localized("หลัง “\(word)” ใช้กริยารูปเดิม ไม่ผัน", "After “\(word)” the verb keeps its base form.")
    case .ing(let word) where word.lowercased() == "to":
      Localized(
        "“to” ตรงนี้เป็นคำบุพบท กริยาที่ตามมาจึงเติม -ing",
        "“to” is a preposition here, so the verb behind it ends in -ing.")
    case .ing(let word):
      Localized(
        "ตรงนี้กริยาที่ตามหลัง “\(word)” ใช้รูป -ing", "The verb after “\(word)” ends in -ing here.")
    case .participle(let word):
      Localized(
        "ตรงนี้กริยาที่ตามหลัง “\(word)” ใช้กริยาช่อง 3",
        "The verb after “\(word)” is a past participle here.")
    case .irregularPast(let verb):
      Localized(
        "กริยานี้ไม่เติม -ed รูปอดีตคือ “\(verb)”", "This verb takes no -ed. Its past is “\(verb)”.")
    case .irregularParticiple(let verb):
      Localized(
        "กริยานี้ไม่เติม -ed ช่อง 3 คือ “\(verb)”",
        "This verb takes no -ed. Its past participle is “\(verb)”.")
    case .continuous(let verb, let word):
      Localized(
        "บอกว่ากำลังเกิดขึ้น หลัง “\(word)” จึงเป็น “\(verb)”",
        "This was or is under way, so “\(verb)” follows “\(word)”.")
    case .needsBe(let word):
      Localized(
        "กริยา -ing ตรงนี้ต้องมี verb to be นำหน้า คือ “\(word)”",
        "The -ing verb needs a form of be in front of it here: “\(word)”.")
    case .to(let verb):
      Localized("ต้องมี “to” คั่นก่อนกริยา “\(verb)” ตรงนี้", "“\(verb)” needs “to” in front of it here.")
    case .noTo(let verb):
      Localized("ตรงนี้กริยา “\(verb)” ไม่ต้องมี “to” นำ", "“\(verb)” takes no “to” here.")
    case .noBe(let extra, let verb):
      Localized(
        "“\(verb)” ตรงนี้เป็นกริยาอยู่แล้ว ไม่ต้องมี “\(extra)”",
        "“\(verb)” is already the verb here, so “\(extra)” goes.")
    case .needsDo(let word):
      Localized(
        "คำถามนี้ต้องมี “\(word)” ช่วย", "This question needs “\(word)” to help the verb.")
    case .needsDoNot(let word):
      Localized(
        "ประโยคปฏิเสธนี้ต้องมี “\(word)” ช่วย",
        "This negative sentence needs “\(word)” to help the verb.")
    case .noDo(let word):
      Localized(
        "คำถามที่ซ้อนอยู่ในประโยคอื่นเรียงแบบประโยคบอกเล่า จึงไม่ใช้ “\(word)” เพื่อถาม",
        "A question inside another sentence is worded like a statement, so it takes no “\(word)” to ask."
      )
    case .withoutDo(let verb, let helper):
      Localized(
        "เมื่อไม่มี “\(helper)” แล้ว กริยาต้องผันเองเป็น “\(verb)”",
        "Without “\(helper)” the verb itself has to change: “\(verb)”.")
    case .needsA:
      Localized(
        "พูดถึงหนึ่งสิ่งที่นับได้และยังไม่เจาะจง จึงมี a นำหน้า",
        "This is one thing that can be counted, and no certain one, so it takes a.")
    case .needsAn:
      Localized(
        "พูดถึงหนึ่งสิ่งที่นับได้และยังไม่เจาะจง จึงมี an นำหน้า",
        "This is one thing that can be counted, and no certain one, so it takes an.")
    case .per:
      Localized(
        "a หรือ an ตรงนี้แปลว่า ต่อ เช่น twice a week", "A or an means per here, as in twice a week.")
    case .an(let word):
      Localized(
        "“\(word)” ขึ้นต้นด้วยเสียงสระ จึงใช้ an", "“\(word)” starts with a vowel sound, so it takes an.")
    case .a(let word):
      Localized(
        "“\(word)” ขึ้นต้นด้วยเสียงพยัญชนะ จึงใช้ a",
        "“\(word)” starts with a consonant sound, so it takes a.")
    case .needsThe:
      Localized(
        "ผู้อ่านรู้ว่าหมายถึงสิ่งไหน จึงมี the นำหน้า", "The reader knows which one you mean, so it takes the.")
    case .theBeforeSuperlative:
      Localized("ตรงนี้แปลว่า “ที่สุด” จึงมี the นำหน้า", "This is the top one of its kind, so it takes the.")
    case .noA:
      Localized(
        "ตรงนี้ไม่ได้พูดถึงหนึ่งสิ่งที่นับได้ จึงไม่มี a หรือ an",
        "This is not one thing that can be counted, so there is no a or an.")
    case .noThe:
      Localized(
        "ตรงนี้ไม่ได้ชี้ว่าเป็นอันไหน จึงไม่มี the",
        "This does not point at a certain one, so there is no the.")
    case .theKnown:
      Localized(
        "พูดถึงสิ่งที่รู้กันแล้วว่าอันไหน จึงใช้ the", "It is clear by now which one you mean, so use the.")
    case .aNew:
      Localized("ยังไม่ได้ชี้ว่าเป็นอันไหน จึงใช้ a หรือ an", "It is not a certain one yet, so use a or an.")
    case .noSecond(let word):
      Localized(
        "มี “\(word)” นำหน้าคำนามแล้ว จึงไม่ใส่ a, an หรือ the ซ้ำ",
        "“\(word)” already leads the noun, so it takes no a, an or the.")
    case .plural(let noun):
      Localized("ตรงนี้ใช้รูปพหูพจน์ “\(noun)”", "The plural “\(noun)” belongs here.")
    case .singular(let noun):
      Localized("ตรงนี้ใช้รูปเอกพจน์ “\(noun)”", "The singular “\(noun)” belongs here.")
    case .uncountable(let noun):
      Localized(
        "“\(noun)” ตรงนี้นับเป็นชิ้นไม่ได้ จึงไม่เติม s",
        "“\(noun)” cannot be counted here, so it takes no s.")
    case .pointsAtMany(let word):
      Localized("“\(word)” ใช้กับหลายสิ่ง", "“\(word)” points at more than one.")
    case .pointsAtOne(let word):
      Localized("“\(word)” ใช้กับสิ่งเดียว", "“\(word)” points at one.")
    case .countable(let word):
      Localized("“\(word)” ใช้กับสิ่งที่นับได้", "“\(word)” goes with things that can be counted.")
    case .notCounted(let word):
      Localized("“\(word)” ใช้กับสิ่งที่นับไม่ได้", "“\(word)” goes with things that cannot be counted.")
    case .preposition(let word, let phrase):
      Localized("ตรงนี้ใช้ “\(word)”: \(phrase)", "The word here is “\(word)”: \(phrase)")
    case .needsPreposition(let word, let phrase):
      Localized("ตรงนี้ต้องมี “\(word)”: \(phrase)", "It needs “\(word)” here: \(phrase)")
    case .noPreposition(let word, let phrase):
      Localized("ตรงนี้ไม่ต้องมี “\(word)”: \(phrase)", "It takes no “\(word)” here: \(phrase)")
    case .dayOn:
      Localized(
        "on ตรงนี้นำหน้าชื่อวัน เช่น on Monday",
        "On goes with the name of a day here, for example on Monday.")
    case .monthIn:
      Localized(
        "in ตรงนี้นำหน้าเดือนหรือปี เช่น in July, in 2019",
        "In goes with a month or a year here, for example in July or in 2019.")
    case .clockAt:
      Localized(
        "at ตรงนี้นำหน้าเวลาบนนาฬิกา เช่น at 9 a.m.",
        "At goes with a time on the clock here, for example at 9 a.m.")
    case .since:
      Localized(
        "since ตรงนี้ตามด้วยจุดเริ่ม เช่น since 2019", "Since goes with the start here, as in since 2019.")
    case .duration:
      Localized(
        "for ตรงนี้ตามด้วยระยะเวลา เช่น for two years",
        "For goes with a length of time here, as in for two years.")
    case .subject(let word):
      Localized(
        "เป็นประธานของกริยา จึงใช้ “\(word)”", "It is the subject of the verb, so use “\(word)”.")
    case .object(let word):
      Localized(
        "เป็นกรรมของกริยาหรือคำบุพบท จึงใช้ “\(word)”",
        "It is the object of a verb or a preposition, so use “\(word)”.")
    case .beforeNoun(let word):
      Localized(
        "“\(word)” อยู่หน้าคำนาม เพื่อบอกว่าเป็นของใคร",
        "“\(word)” stands in front of a noun and says whose it is.")
    case .withoutNoun(let word):
      Localized(
        "บอกว่าเป็นของใครโดยไม่มีคำนามตามหลัง จึงใช้ “\(word)”",
        "It says whose it is without a noun behind it, so use “\(word)”.")
    case .possessive(let word):
      Localized("’s ตรงนี้บอกว่าเป็นของใคร: “\(word)”", "’s says whose it is here: “\(word)”.")
    case .samePerson(let word):
      Localized(
        "ต้องตรงกับคนหรือสิ่งที่พูดถึง จึงใช้ “\(word)”", "It has to match who or what you mean: “\(word)”.")
    case .itsOwn:
      Localized(
        "its แปลว่า ของมัน ส่วน it’s ย่อจาก it is หรือ it has อย่างใน it’s been",
        "Its says whose it is. It’s is short for it is, or for it has as in it’s been.")
    case .question:
      Localized("ประโยคนี้เป็นคำถาม จึงจบด้วย ?", "This is a question, so it ends with “?”.")
    case .itIs:
      Localized(
        "it’s ย่อจาก it is หรือ it has อย่างใน it’s been ส่วน its แปลว่า ของมัน",
        "It’s is short for it is, or for it has as in it’s been. Its says whose it is.")
    case .youAre:
      Localized(
        "you’re ย่อจาก you are ส่วน your แปลว่า ของคุณ",
        "You’re is short for you are. Your says whose it is.")
    case .order(let words):
      Localized("ตรงนี้เรียงเป็น “\(words)”", "The order here is “\(words)”.")
    case .tellingOrder(let words):
      Localized(
        "คำถามที่ซ้อนอยู่ในประโยคเรียงประธานก่อนกริยา คือ “\(words)”",
        "A question inside a sentence puts the subject before the verb: “\(words)”.")
    case .askingOrder(let words):
      Localized(
        "ในคำถามนี้ กริยาช่วยหรือ verb to be มาก่อนประธาน คือ “\(words)”",
        "In this question the helping verb or be comes before the subject: “\(words)”.")
    case .missingBe(let word):
      Localized(
        "ตรงนี้ยังไม่มีกริยา ต้องมี “\(word)”", "There is no verb here yet. It needs “\(word)”.")
    case .missingSubject(let word):
      Localized(
        "ตรงนี้ยังไม่มีประธาน ต้องมี “\(word)”", "There is no subject here yet. It needs “\(word)”.")
    case .oneOf(let first, let second):
      Localized(
        "\(first) กับ \(second) เชื่อมสองส่วนนี้เหมือนกัน ใช้แค่คำเดียว",
        "“\(first)” and “\(second)” both join these two parts. One is enough.")
    case .doubled(let word):
      Localized("“\(word)” เขียนซ้ำกันสองครั้ง", "“\(word)” stands there twice.")
    case .shortComparison(let word):
      Localized(
        "คำนี้เปรียบเทียบด้วยรูป “\(word)” จึงไม่ใช้ more หรือ most",
        "This word compares with its own form “\(word)”, so it takes no more or most.")
    case .longComparison(let words):
      Localized(
        "คำนี้ไม่เติม -er หรือ -est ใช้ “\(words)”", "This word takes no -er or -est. Use “\(words)”.")
    case .alreadyCompared(let word):
      Localized(
        "“\(word)” เทียบอยู่ในตัวแล้ว ไม่ต้องมี more หรือ most",
        "“\(word)” already compares, so more or most goes.")
    case .irregular(let from, let to):
      Localized("“\(from)” เปลี่ยนรูปเป็น “\(to)”", "“\(from)” changes to “\(to)”.")
    case .feeling(let word):
      Localized(
        "“\(word)” บอกว่ารู้สึกอย่างไร ส่วนรูป -ing บอกสิ่งที่ทำให้รู้สึก",
        "“\(word)” says how someone feels. The form in -ing says what causes it.")
    case .cause(let word):
      Localized(
        "“\(word)” บอกสิ่งที่ทำให้รู้สึก ส่วนรูป -ed บอกว่ารู้สึกอย่างไร",
        "“\(word)” says what causes the feeling. The form in -ed says how someone feels.")
    case .pair(let pair): pair.reason
    case .spelled(let word): Localized("สะกดว่า “\(word)”", "The spelling is “\(word)”.")
    case .capital(let word): Localized("เขียน “\(word)”", "Write “\(word)”.")
    }
  }
}

extension GrammarPair {
  var reason: Localized {
    switch self {
    case .borrowLend:
      Localized(
        "borrow คือ ขอยืมจากคนอื่น ส่วน lend คือ ให้คนอื่นยืม", "You borrow from someone and lend to someone."
      )
    case .learnTeach:
      Localized(
        "learn คือ เรียนรู้ ส่วน teach คือ สอนให้คนอื่นรู้",
        "Learn is to take in knowledge. Teach is to give it to someone.")
    case .sayTell:
      Localized(
        "tell มักตามด้วยคนฟัง เช่น tell me ส่วน say มักตามด้วยคำพูด เช่น say hello",
        "Tell usually takes the listener, as in tell me. Say usually takes the words, as in say hello."
      )
    case .openTurnOn:
      Localized(
        "เปิดไฟหรือเครื่องใช้ใช้ turn on ส่วน open ใช้กับของอย่างประตู หน้าต่าง หรือหนังสือ",
        "You turn on a light or a device. Open is for things like a door, a window or a book.")
    case .closeTurnOff:
      Localized(
        "ปิดไฟหรือเครื่องใช้ใช้ turn off ส่วน close ใช้กับของอย่างประตู หน้าต่าง หรือหนังสือ",
        "You turn off a light or a device. Close is for things like a door, a window or a book.")
    case .veryReally:
      Localized(
        "very วางหน้ากริยาตรง ๆ ไม่ได้ ใช้ really แทน",
        "Very cannot stand right before a verb. Really can.")
    case .hearListen:
      Localized("hear คือ ได้ยิน ส่วน listen คือ ตั้งใจฟัง", "You hear a sound, and you listen on purpose.")
    case .seeLook:
      Localized("see คือ เห็น ส่วน look คือ ตั้งใจมอง", "You see something, and you look on purpose.")
    case .seeWatch:
      Localized(
        "see คือ เห็น ส่วน watch คือ ตั้งใจดูอยู่ช่วงหนึ่ง",
        "You see something, and you watch it on purpose for some time.")
    case .funFunny:
      Localized("fun คือ สนุก ส่วน funny คือ ตลก", "Fun is enjoyable, funny makes you laugh.")
    case .makeDo:
      Localized(
        "make และ do ใช้คู่กับคำต่างกัน เช่น make a mistake, do homework",
        "Make and do go with different words: make a mistake, do homework.")
    case .thanThen:
      Localized(
        "than ใช้เปรียบเทียบ ส่วน then บอกเวลาหรือสิ่งที่ตามมา",
        "Than compares, then says when or what follows."
      )
    case .loseLoose:
      Localized(
        "lose เป็นกริยา คือ ทำหายหรือแพ้ ส่วน loose คือ หลวม",
        "Lose is a verb: to no longer have, or not to win. Loose means not tight.")
    case .adviceAdvise:
      Localized(
        "advice เป็นคำนาม คือ คำแนะนำ ส่วน advise เป็นกริยา คือ แนะนำ",
        "Advice is the noun. Advise is the verb.")
    case .affectEffect:
      Localized(
        "affect มักแปลว่า ส่งผลต่อ ส่วน effect มักแปลว่า ผล",
        "Affect usually means to influence. Effect usually means a result.")
    case .thereTheir:
      Localized(
        "there คือ ที่นั่น หรือขึ้นต้น there is ส่วน their คือ ของพวกเขา และ they’re ย่อจาก they are",
        "There means in that place or begins there is, their says whose it is, they’re is short for they are."
      )
    }
  }
}
