// Builds the character n-gram models that Automatic detection scores runs with.
//
//   swiftc -O scripts/build-layout-model.swift -o .build/build-layout-model
//   .build/build-layout-model <corpora> Sources/TypingAssistantCore/Resources [order] [min-count]
//
// <corpora>/th/*.txt and <corpora>/en/*.txt hold one document per line. A line's FNV-1a hash
// modulo 10 picks its role: bucket 0 is the held-out test, 1 the dev set for tuning, 2...9 train.
// Output: layout-thai.lm and layout-english.lm, interpolated modified Kneser-Ney log-probabilities
// plus the distributions of run lengths and letter-case shapes (see `CharacterModel` for the
// file format). The same corpora always produce the same bytes.
import Foundation

let arguments = CommandLine.arguments
guard arguments.count >= 3 else {
  FileHandle.standardError.write(
    "usage: build-layout-model <corpora> <output-dir> [order=4] [min-count=1]\n".data(using: .utf8)!
  )
  exit(2)
}
let corpora = arguments[1]
let output = arguments[2]
let order = arguments.count > 3 ? Int(arguments[3])! : 4
let minCount = arguments.count > 4 ? Int32(arguments[4])! : 1
precondition((1...4).contains(order), "order must be 1...4")

// MARK: - alphabets

struct Alphabet {
  let scalars: [UInt32]
  let ids: [UInt8]  // scalar value -> id (1...count), 0 when outside the alphabet
  let foldsCase: Bool

  init(_ values: [UInt32], foldsCase: Bool) {
    scalars = values
    var ids = [UInt8](repeating: 0, count: 0x0E80)
    for (index, value) in values.enumerated() { ids[Int(value)] = UInt8(index + 1) }
    self.ids = ids
    self.foldsCase = foldsCase
  }

  func id(_ value: UInt32) -> UInt8 {
    var value = value
    if foldsCase, (65...90).contains(value) { value += 32 }
    return value < 0x0E80 ? ids[Int(value)] : 0
  }
}

let punctuation = (0x21...0x7E).map(UInt32.init).filter {
  !(65...90).contains($0) && !(97...122).contains($0)
}
let thaiAlphabet = Alphabet((0x0E01...0x0E5B).map(UInt32.init) + punctuation, foldsCase: false)
let englishAlphabet = Alphabet((97...122).map(UInt32.init) + punctuation, foldsCase: true)

func isThai(_ value: UInt32) -> Bool { (0x0E00...0x0E7F).contains(value) }
func isLatin(_ value: UInt32) -> Bool { (65...90).contains(value) || (97...122).contains(value) }

// MARK: - counting

/// Runs of this many symbols or more share the last length bucket.
let lengthBuckets = 64

/// Letter-case shape of a run: 0 lower (or no letters), 1 capitalised or one capital, 2 all capitals,
/// 3 anything else (`iPhone`, and the `sNo` that Thai shift keys make on the ABC layout).
let shapeCount = 4

func shape(_ run: some Sequence<Unicode.Scalar>) -> Int {
  var letters = 0
  var capitals = 0
  var firstIsCapital = false
  for scalar in run {
    let isCapital = (65...90).contains(scalar.value)
    guard isCapital || (97...122).contains(scalar.value) else { continue }
    if letters == 0 { firstIsCapital = isCapital }
    letters += 1
    if isCapital { capitals += 1 }
  }
  if capitals == 0 { return 0 }
  if capitals == 1 && firstIsCapital { return 1 }
  return capitals == letters ? 2 : 3
}

func mask(_ symbols: Int) -> UInt32 { symbols == 0 ? 0 : UInt32((UInt64(1) << (8 * symbols)) - 1) }

struct Counts {
  var raw: [[UInt32: Int32]]
  var tokens = 0
  var symbols = 0
  var lengths = [Double](repeating: 0, count: lengthBuckets + 1)
  var shapes = [Double](repeating: 0, count: shapeCount)
  init() { raw = Array(repeating: [:], count: order + 1) }

  mutating func add(_ token: [UInt8], shape: Int) {
    shapes[shape] += 1
    var history: UInt32 = 0  // start-of-token markers are id 0
    for symbol in token + [0] {  // the end marker is id 0 too
      for n in 1...order {
        raw[n][((history & mask(n - 1)) << 8) | UInt32(symbol), default: 0] += 1
      }
      history = ((history << 8) | UInt32(symbol)) & mask(order - 1)
    }
    tokens += 1
    symbols += token.count
    lengths[min(token.count, lengthBuckets)] += 1
  }
}

/// Splits a line into maximal runs of one alphabet and hands over the runs that contain a letter
/// of the model's script, with the run's letter-case shape.
func runs(
  _ line: [Unicode.Scalar], alphabet: Alphabet, letter: (UInt32) -> Bool,
  _ body: ([UInt8], Int) -> Void
) {
  var run: [UInt8] = []
  var start = 0
  var hasLetter = false
  for (index, scalar) in (line + [" "]).enumerated() {
    let id = alphabet.id(scalar.value)
    if id != 0 {
      if run.isEmpty { start = index }
      run.append(id)
      hasLetter = hasLetter || letter(scalar.value)
    } else {
      if hasLetter { body(run, shape(line[start..<index])) }
      run.removeAll(keepingCapacity: true)
      hasLetter = false
    }
  }
}

func corpusLines(_ language: String, _ body: (_ line: [Unicode.Scalar], _ bucket: UInt64) -> Void) {
  let directory = corpora + "/" + language
  let names = ((try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? [])
    .filter { $0.hasSuffix(".txt") }.sorted()
  for name in names {
    guard let contents = try? String(contentsOfFile: directory + "/" + name, encoding: .utf8)
    else { continue }
    var line: [Unicode.Scalar] = []
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for scalar in contents.unicodeScalars {
      if scalar == "\n" {
        if !line.isEmpty { body(line, hash % 10) }
        line.removeAll(keepingCapacity: true)
        hash = 0xcbf2_9ce4_8422_2325
      } else {
        line.append(scalar)
        for byte in UTF8.encode(scalar)! { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
      }
    }
    if !line.isEmpty { body(line, hash % 10) }
    print("  read \(language)/\(name)")
  }
}

// MARK: - Kneser-Ney

struct Table {
  var keys: [UInt32] = []
  var logProbabilities: [Float] = []
  var contextKeys: [UInt32] = []
  var logBackoffs: [Float] = []
}

func estimate(_ counts: Counts, alphabetCount: Int) -> (tables: [Table], uniform: Float) {
  let vocabulary = Double(alphabetCount + 2)  // + boundary + unknown
  // Effective counts: raw at the top order and for n-grams whose context starts a token;
  // otherwise the number of distinct symbols seen before the n-gram (continuation counts).
  var effective = counts.raw
  for n in stride(from: order - 1, through: 1, by: -1) {
    var continuation: [UInt32: Int32] = [:]
    for key in counts.raw[n + 1].keys.sorted() { continuation[key & mask(n), default: 0] += 1 }
    for (key, value) in continuation where n == 1 || (key >> (8 * (n - 1))) & 0xFF != 0 {
      effective[n][key] = value
    }
  }
  var lower: [UInt32: Double] = [:]  // P_{n-1}
  var tables = [Table](repeating: Table(), count: order + 1)
  for n in 1...order {
    var countOfCounts = [0.0, 0, 0, 0, 0]
    for value in effective[n].values where value <= 4 { countOfCounts[Int(value)] += 1 }
    let y = countOfCounts[1] / max(1, countOfCounts[1] + 2 * countOfCounts[2])
    let discounts = [
      0,
      max(0.05, 1 - 2 * y * countOfCounts[2] / max(1, countOfCounts[1])),
      max(0.05, 2 - 3 * y * countOfCounts[3] / max(1, countOfCounts[2])),
      max(0.05, 3 - 4 * y * countOfCounts[4] / max(1, countOfCounts[3])),
    ]
    // Sorted so floating-point sums, and therefore the output bytes, never depend on hash order.
    let keys = effective[n].keys.sorted()
    var totals: [UInt32: Double] = [:]
    var mass: [UInt32: Double] = [:]
    for key in keys {
      let value = effective[n][key]!
      totals[key >> 8, default: 0] += Double(value)
      mass[key >> 8, default: 0] += discounts[Int(min(value, 3))]
    }
    var current: [UInt32: Double] = [:]
    current.reserveCapacity(keys.count)
    for key in keys {
      let value = effective[n][key]!
      let context = key >> 8
      let total = totals[context]!
      let backoff = n == 1 ? 1 / vocabulary : lower[key & mask(n - 1)]!
      let discounted = max(Double(value) - discounts[Int(min(value, 3))], 0) / total
      current[key] = discounted + mass[context]! / total * backoff
    }
    var table = Table()
    let kept = keys.filter { n < order || counts.raw[n][$0]! >= minCount }
    table.keys = kept
    table.logProbabilities = kept.map { Float(log(current[$0]!)) }
    table.contextKeys = totals.keys.sorted()
    table.logBackoffs = table.contextKeys.map { Float(log(mass[$0]! / totals[$0]!)) }
    tables[n] = table
    lower = current
    print(
      "  order \(n): \(kept.count) n-grams, \(totals.count) contexts, discounts "
        + discounts.dropFirst().map { String(format: "%.3f", $0) }.joined(separator: "/"))
  }
  return (tables, Float(log(1 / vocabulary)))
}

// MARK: - build

func build(name: String, alphabet: Alphabet, letter: (UInt32) -> Bool, sources: [String]) {
  print("\(name):")
  var counts = Counts()
  for language in sources {
    corpusLines(language) { line, bucket in
      guard bucket >= 2 else { return }
      runs(line, alphabet: alphabet, letter: letter) { counts.add($0, shape: $1) }
    }
  }
  print("  \(counts.tokens) training runs, \(counts.symbols) symbols")
  let (tables, uniform) = estimate(counts, alphabetCount: alphabet.scalars.count)
  // Add-one smoothed log P(length); bucket 0 is unused because runs are never empty.
  let logLengths = (1...lengthBuckets).map {
    Float(log((counts.lengths[$0] + 1) / (Double(counts.tokens) + Double(lengthBuckets))))
  }
  // Case shapes only carry evidence for a script with case; Thai stores none.
  let logShapes =
    alphabet.foldsCase
    ? counts.shapes.map { Float(log(($0 + 1) / (Double(counts.tokens) + Double(shapeCount)))) } : []
  print("  case shapes: " + logShapes.map { String(format: "%.2f", $0) }.joined(separator: " "))
  var data = Data("TALM".utf8)
  func append<T>(_ values: [T]) { values.withUnsafeBytes { data.append(contentsOf: $0) } }
  append([UInt32(3), UInt32(order), UInt32(alphabet.scalars.count), alphabet.foldsCase ? 1 : 0])
  append([uniform])
  append(alphabet.scalars)
  append([UInt32(lengthBuckets)])
  append(logLengths)
  append([UInt32(logShapes.count)])
  append(logShapes)
  for n in 1...order {
    append([UInt32(tables[n].keys.count)])
    append(tables[n].keys)
    append(tables[n].logProbabilities)
    append([UInt32(tables[n].contextKeys.count)])
    append(tables[n].contextKeys)
    append(tables[n].logBackoffs)
  }
  let path = output + "/" + name
  try! data.write(to: URL(fileURLWithPath: path))
  print("  wrote \(path) (\(data.count / 1024) KB)")
}

build(name: "layout-thai.lm", alphabet: thaiAlphabet, letter: isThai, sources: ["th"])
build(name: "layout-english.lm", alphabet: englishAlphabet, letter: isLatin, sources: ["en", "th"])
