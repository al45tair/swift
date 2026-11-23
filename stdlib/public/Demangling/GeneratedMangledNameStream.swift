//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2026 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

// A writer of the mangled name of a type that works from the operations that the runtime makes of its metadata
// as they come, and makes no tree of them.  Each operation makes the text of one value from the text of the values
// that it is made of, which are the last on a stack, and which are next to each other in the output.  A value that
// is the same as one that was written before is replaced by a reference to that, and what was written for it is
// taken back, which is why every value keeps what the writer was in before it.
//
// It knows a part of what `GeneratedMangledNameWriter.swift` does: modules, types and aliases, generic types,
// metatypes and tuples.  It says it can't (`-1`) for anything else, which is left to that.

/// The text that the grammar says, which is generated.
@available(SwiftStdlib 6.4, *)
private typealias StreamText = _Demangler.StreamText

/// How much room the writer has, in bytes, for the output, and what each part of the rest has.
private let outputCapacity = 768
private let frameCapacity = 64
private let consWordCapacity = 512
private let consCapacity = 96
private let substitutionCapacity = 64
private let nameCapacity = 40
private let wordCapacity = 26
private let replacementCapacity = 32

/// What the writer is in at a point of the output, so that it can go back to it.  The numbers are small, as
/// everything has a small room, so that this is no bigger than it has to be: it is copied a lot.
@available(SwiftStdlib 6.4, *)
private struct State: BitwiseCopyable {
  var out: Int16 = 0
  var substitutions: Int8 = 0
  var words: Int8 = 0
  /// Where the last run of substitutions is and how long it is, how many it has, and whether it is of standard types
  var mergePosition: Int16 = 0
  var mergeSize: Int8 = 0
  var mergeStandard: Int8 = 0
  var mergeCount: Int16 = 0
  /// How many of the bytes before `out` are in `bytes`
  var byteCount: Int16 = 0
  /// The bytes of the output before `out`, which writing a substitution can change
  var bytes: UInt64 = 0
}

/// A value that was made, which is the type that is on the stack.
@available(SwiftStdlib 6.4, *)
private struct Frame: BitwiseCopyable {
  /// What the writer was in before the first thing that the value is made of was written
  var before = State()
  /// Which value this is: values that are the same have the same number
  var id: Int16 = 0
  /// Bit 0 is the module `Swift`, and bit 1 is `Optional` of the standard library, which has no text until it has an argument
  var flags: Int16 = 0
}

/// A thing that can be substituted: a value or the text of an identifier, by its number
@available(SwiftStdlib 6.4, *)
private struct Substitution: BitwiseCopyable {
  var isIdentifier: Int32 = 0
  var id: Int32 = 0
}

/// The standard library's types that have a letter of their own, found by their names.  Their names and their
/// letters (what is after `S`) are each in one array, with where each starts.
@available(SwiftStdlib 6.4, *)
private struct StandardTypes {
  var nameBytes: [UInt8] = []
  var nameStarts: [Int32] = [0]
  var letterBytes: [UInt8] = []
  var letterStarts: [Int32] = [0]
  /// A chain of the types for each hash of a name, which are the indices of the types plus one, 0 for the end
  var buckets = [Int16](repeating: 0, count: 1024)
  var chains: [Int16] = []

  /// A hash of a name, which is its `length` bytes from `start`, that is the same for the same name
  static func hash(length: Int, first: UInt8, middle: UInt8, last: UInt8) -> Int {
    return (length &* 31 &+ Int(first) &* 7 &+ Int(last) &* 13 &+ Int(middle) &* 3) & 1023
  }

  init() {
    var entries: [(String, [UInt8])] = []
    // What the table writes for each, which is `S` and the letters, or `Sc` and the letter of the second set
    for (name, tag) in writerTable.standardTypes {
      var writer = _Demangler.TypeWriter(
        nodes: [_Demangler.WriterNode(method: .knownType, arguments: [.caseName(tag)])], table: writerTable)
      if let text = writer.write(0) { entries.append((name, Array(text.dropFirst()))) }
    }
    for (name, tag) in writerTable.secondStandardTypes {
      var writer = _Demangler.TypeWriter(
        nodes: [_Demangler.WriterNode(method: .knownType, arguments: [.data(.second, [.caseName(tag)])])],
        table: writerTable)
      if let text = writer.write(0) { entries.append((name, Array(text.dropFirst()))) }
    }
    chains = [Int16](repeating: 0, count: entries.count)
    for (index, entry) in entries.enumerated() {
      let bytes = Array(entry.0.utf8)
      nameBytes += bytes
      nameStarts.append(Int32(nameBytes.count))
      letterBytes += entry.1
      letterStarts.append(Int32(letterBytes.count))
      guard let first = bytes.first, let last = bytes.last else { continue }
      let h = StandardTypes.hash(length: bytes.count, first: first, middle: bytes[bytes.count / 2], last: last)
      chains[index] = buckets[h]
      buckets[h] = Int16(index + 1)
    }
  }

  /// The index of the type that has a name, which is `length` bytes of `bytes` from `start`, if one does
  func find(_ bytes: Span<UInt8>, start: Int, length: Int) -> Int? {
    guard length > 0 else { return nil }
    let h = StandardTypes.hash(
      length: length, first: bytes[start], middle: bytes[start + length / 2], last: bytes[start + length - 1])
    var link = Int(buckets[h])
    while link != 0 {
      let index = link - 1
      let from = Int(nameStarts[index])
      if Int(nameStarts[index + 1]) - from == length {
        var same = true
        for k in 0..<length where nameBytes[from + k] != bytes[start + k] { same = false; break }
        if same { return index }
      }
      link = Int(chains[index])
    }
    return nil
  }
}

@available(SwiftStdlib 6.4, *)
private let standardTypes = StandardTypes()

/// What writes the name: the output and the state of all that a name is made of, which it keeps in itself, on the
/// stack, and not on the heap.
@available(SwiftStdlib 6.4, *)
private struct StreamWriter: ~Copyable {
  var out = InlineArray<384, UInt8>(uninitialized: ())
  var outCount = 0
  var frames = InlineArray<24, Frame>(uninitialized: ())
  var frameCount = 0
  var consWords = InlineArray<160, Int32>(uninitialized: ())
  var consWordCount = 0
  var consStarts = InlineArray<40, Int32>(uninitialized: ())
  var consLengths = InlineArray<40, Int32>(uninitialized: ())
  var consCount = 0
  var substitutions = InlineArray<32, Substitution>(uninitialized: ())
  var substitutionCount = 0
  /// The names that were met: where the bytes of each are in `nameBytes`, and how long
  var nameOffsets = InlineArray<20, Int32>(uninitialized: ())
  var nameLengths = InlineArray<20, Int32>(uninitialized: ())
  /// What each name is, if it is one that the writer knows: 1 `Swift`, 2 `__C_Synthesized`, 3 `__C` and 4 `Optional`
  var nameKinds = InlineArray<20, Int8>(uninitialized: ())
  var nameBytes = InlineArray<320, UInt8>(uninitialized: ())
  var nameByteCount = 0
  var nameCount = 0
  /// The words that identifiers have, and where
  var wordStarts = InlineArray<26, Int32>(uninitialized: ())
  var wordLengths = InlineArray<26, Int32>(uninitialized: ())
  var wordCount = 0
  var mergePosition = 0
  var mergeSize = 0
  var mergeCount = 0
  var mergeStandard = false
  var failed = false
  /// The operation that it doesn't write, if it stopped at one, which is for the log, and -1 if not
  var declined = -1
  /// The operations that are read, and which one is next
  var operations: UnsafePointer<UInt>
  var operationCount: Int
  var position = 0

  init(operations: UnsafePointer<UInt>, count: Int) {
    unsafe self.operations = operations
    self.operationCount = count
  }

  // MARK: Output

  /// Adds a byte to the output, or fails if there is no room.
  mutating func append(_ byte: UInt8) {
    guard outCount < 384 else { failed = true; return }
    out[outCount] = byte
    outCount += 1
  }

  /// Adds the bytes of some text that the grammar says.
  mutating func append(_ text: StaticString) {
    for index in 0..<text.utf8CodeUnitCount { append(unsafe text.utf8Start[index]) }
  }

  /// Writes the digits of a non-negative number.
  mutating func appendNumber(_ number: Int) {
    if number >= 10 { appendNumber(number / 10) }
    append(UInt8(ascii: "0") + UInt8(truncatingIfNeeded: number % 10))
  }

  /// Writes an index: `_` for 0, and otherwise the number that is one less, and `_`.
  mutating func appendIndex(_ value: Int) {
    if value == 0 { append(UInt8(ascii: "_")) } else { appendNumber(value - 1); append(UInt8(ascii: "_")) }
  }

  /// Makes room for one byte at a place in the output, which is where `y` or `_` goes: what is after moves up.
  mutating func openGap(at place: Int) {
    guard outCount < 384, place <= outCount else { failed = true; return }
    var index = outCount
    while index > place {
      out[index] = out[index - 1]
      index -= 1
    }
    outCount += 1
  }

  // MARK: States

  /// What the writer is in now.
  func state() -> State {
    var state = State()
    state.out = Int16(truncatingIfNeeded: outCount)
    state.substitutions = Int8(truncatingIfNeeded: substitutionCount)
    state.words = Int8(truncatingIfNeeded: wordCount)
    state.mergePosition = Int16(truncatingIfNeeded: mergePosition)
    state.mergeSize = Int8(truncatingIfNeeded: mergeSize)
    state.mergeCount = Int16(truncatingIfNeeded: mergeCount)
    state.mergeStandard = mergeStandard ? 1 : 0
    // The bytes that a merge can change are the last of the output
    let count = min(outCount, 8)
    var bytes: UInt64 = 0
    for index in 0..<count { bytes |= UInt64(out[outCount - count + index]) << UInt64(8 * index) }
    state.bytes = bytes
    state.byteCount = Int16(count)
    return state
  }

  /// Takes back what was written since a state: the output, what can be substituted, the words, and the run of substitutions.
  mutating func restore(_ state: State) {
    outCount = Int(state.out)
    substitutionCount = Int(state.substitutions)
    wordCount = Int(state.words)
    mergePosition = Int(state.mergePosition)
    mergeSize = Int(state.mergeSize)
    mergeCount = Int(state.mergeCount)
    mergeStandard = state.mergeStandard != 0
    let count = Int(state.byteCount)
    for index in 0..<count { out[outCount - count + index] = UInt8(truncatingIfNeeded: state.bytes >> UInt64(8 * index)) }
  }

  // MARK: Values

  /// The number of the value that has these words, which is the same for the same words: an operation and what it
  /// is made of.
  mutating func cons(_ a: Int32, _ b: Int32 = 0, _ c: Int32 = 0, _ d: Int32 = 0, count: Int) -> Int32 {
    for index in 0..<consCount where Int(consLengths[index]) == count {
      let start = Int(consStarts[index])
      if consWords[start] == a && (count < 2 || consWords[start + 1] == b) && (count < 3 || consWords[start + 2] == c)
        && (count < 4 || consWords[start + 3] == d)
      {
        return Int32(index)
      }
    }
    guard consCount < 40, consWordCount + count <= 160 else { failed = true; return 0 }
    consStarts[consCount] = Int32(consWordCount)
    consLengths[consCount] = Int32(count)
    consWords[consWordCount] = a
    if count >= 2 { consWords[consWordCount + 1] = b }
    if count >= 3 { consWords[consWordCount + 2] = c }
    if count >= 4 { consWords[consWordCount + 3] = d }
    consWordCount += count
    consCount += 1
    return Int32(consCount - 1)
  }

  /// The number of the value that is made of a list of values, which are the last on the stack, by an operation.
  mutating func consOfFrames(_ operation: Int32, _ first: Int, _ count: Int) -> Int32 {
    // A list of up to nine values
    guard count <= 9 else { failed = true; return 0 }
    let wordsNeeded = count + 1
    for index in 0..<consCount where Int(consLengths[index]) == wordsNeeded {
      let start = Int(consStarts[index])
      if consWords[start] != operation { continue }
      var same = true
      for k in 0..<count where consWords[start + 1 + k] != Int32(frames[first + k].id) { same = false; break }
      if same { return Int32(index) }
    }
    guard consCount < 40, consWordCount + wordsNeeded <= 160 else { failed = true; return 0 }
    consStarts[consCount] = Int32(consWordCount)
    consLengths[consCount] = Int32(wordsNeeded)
    consWords[consWordCount] = operation
    for k in 0..<count { consWords[consWordCount + 1 + k] = Int32(frames[first + k].id) }
    consWordCount += wordsNeeded
    consCount += 1
    return Int32(consCount - 1)
  }

  /// The number of a name, which is the same for names that have the same bytes.  Its bytes are copied.
  mutating func nameNumber(_ address: UInt, _ length: Int) -> Int32 {
    guard let pointer = UnsafePointer<UInt8>(bitPattern: address) else { failed = true; return 0 }
    for index in 0..<nameCount where Int(nameLengths[index]) == length {
      let start = Int(nameOffsets[index])
      var same = true
      for k in 0..<length where unsafe nameBytes[start + k] != pointer[k] { same = false; break }
      if same { return Int32(index) }
    }
    guard nameCount < 20, nameByteCount + length <= 320 else { failed = true; return 0 }
    for k in 0..<length {
      let byte = unsafe pointer[k]
      // Punycode is left to the other writer
      if byte >= 0x80 { failed = true }
      nameBytes[nameByteCount + k] = byte
    }
    nameOffsets[nameCount] = Int32(nameByteCount)
    nameLengths[nameCount] = Int32(length)
    nameKinds[nameCount] = Int8(
      isBytes(nameByteCount, length, StreamText.moduleNameSwift) ? 1
        : isBytes(nameByteCount, length, StreamText.moduleNameSynthesized) ? 2
        : isBytes(nameByteCount, length, StreamText.moduleNameC) ? 3
        : isBytes(nameByteCount, length, StreamText.optionalName) ? 4 : 0)
    nameByteCount += length
    nameCount += 1
    return Int32(nameCount - 1)
  }

  /// Whether `length` bytes of `nameBytes` from `start` are these bytes.
  func isBytes(_ start: Int, _ length: Int, _ text: StaticString) -> Bool {
    guard length == text.utf8CodeUnitCount else { return false }
    for k in 0..<length where unsafe nameBytes[start + k] != text.utf8Start[k] { return false }
    return true
  }

  // MARK: Substitutions

  /// Writes a substitution letter as part of the run of substitutions that came just before, if the letter
  /// can be merged with it, which `GeneratedMangledNameWriter` explains: the same letter again gets a count,
  /// and another letter makes a word of the run.  Returns false, and starts a new run, if it can't.
  mutating func tryMerge(_ subst: UInt8, standard: Bool) -> Bool {
    if mergeCount > 0, mergeCount < 2048, outCount == mergePosition + mergeSize, mergeStandard == standard {
      var letterAt = outCount - mergeSize
      while letterAt < outCount && out[letterAt] >= 48 && out[letterAt] <= 57 { letterAt += 1 }
      let lastLetters = outCount - letterAt
      let last = lastLetters == 1 ? out[letterAt] : 0
      if !(lastLetters == 1 && last == subst) && !standard {
        // Another substitution of the same kind: AB is AbC
        mergePosition = outCount
        mergeCount = 1
        let previous = out[outCount - 1]
        outCount -= 1
        append(previous - UInt8(ascii: "A") + UInt8(ascii: "a"))
        append(subst)
        mergeSize = 1
        return true
      }
      if lastLetters == 1 && last == subst {
        // The same one again: AB is A2B
        mergeCount += 1
        outCount = mergePosition
        appendNumber(mergeCount)
        append(subst)
        mergeSize = outCount - mergePosition
        return true
      }
    }
    mergePosition = outCount + 1
    mergeSize = 1
    mergeCount = 1
    mergeStandard = standard
    return false
  }

  /// Writes a reference to the substitution that has an index.
  mutating func writeSubstitution(_ index: Int) {
    if index >= 26 {
      append(UInt8(ascii: "A"))
      appendIndex(index - 26)
      return
    }
    let letter = UInt8(ascii: "A") + UInt8(index)
    if !tryMerge(letter, standard: false) {
      append(UInt8(ascii: "A"))
      append(letter)
    }
  }

  /// The index of the substitution of a value or an identifier that was written before, among the first `limit`.
  func findSubstitution(isIdentifier: Int32, id: Int32, limit: Int) -> Int? {
    for index in 0..<limit where substitutions[index].isIdentifier == isIdentifier && substitutions[index].id == id {
      return index
    }
    return nil
  }

  /// Makes what can be substituted of a value of this number, or takes back what was written for the value and
  /// writes the substitution if it was written before.  `before` is what the writer was in before it.
  mutating func substitute(id: Int32, before: State) {
    if let index = findSubstitution(isIdentifier: 0, id: id, limit: Int(before.substitutions)) {
      restore(before)
      writeSubstitution(index)
      return
    }
    guard substitutionCount < 32 else { failed = true; return }
    substitutions[substitutionCount] = Substitution(isIdentifier: 0, id: id)
    substitutionCount += 1
  }

  // MARK: Identifiers

  /// Whether a byte can start a word of an identifier: not a digit, `_` or NUL.
  func isWordStart(_ c: UInt8) -> Bool { return !(c >= 48 && c <= 57) && c != UInt8(ascii: "_") && c != 0 }
  /// Whether a word ends before `c`, which is `_`, NUL, or a capital after a byte that isn't one.
  func isWordEnd(_ c: UInt8, _ previous: UInt8) -> Bool {
    if c == UInt8(ascii: "_") || c == 0 { return true }
    return !(previous >= 65 && previous <= 90) && (c >= 65 && c <= 90)
  }

  /// Writes an identifier that has only ASCII, which is a name, with the words that were written before replaced by letters.
  mutating func writeIdentifier(_ name: Int32) {
    let base = Int(nameOffsets[Int(name)])
    let length = Int(nameLengths[Int(name)])
    var wordsInBuffer = wordCount
    var replacementPositions = InlineArray<16, Int>(repeating: 0)
    var replacementIndices = InlineArray<16, Int>(repeating: 0)
    var replacementCount = 0
    let notInside = Int.max
    var wordStart = notInside
    var position = 0
    while position <= length {
      let ch: UInt8 = position < length ? nameBytes[base + position] : 0
      if wordStart != notInside && isWordEnd(ch, nameBytes[base + position - 1]) {
        let wordLength = position - wordStart
        var index = -1
        for i in 0..<wordsInBuffer where Int(wordLengths[i]) == wordLength {
          let start = Int(wordStarts[i])
          var same = true
          for k in 0..<wordLength where out[start + k] != nameBytes[base + wordStart + k] { same = false; break }
          if same { index = i; break }
        }
        if index < 0 {
          for i in wordsInBuffer..<wordCount where Int(wordLengths[i]) == wordLength {
            let start = Int(wordStarts[i])
            var same = true
            for k in 0..<wordLength where nameBytes[base + start + k] != nameBytes[base + wordStart + k] { same = false; break }
            if same { index = i; break }
          }
        }
        if index >= 0 {
          guard replacementCount < 16 else { failed = true; return }
          replacementPositions[replacementCount] = wordStart
          replacementIndices[replacementCount] = index
          replacementCount += 1
        } else if wordLength >= 2 && wordCount < 26 {
          wordStarts[wordCount] = Int32(wordStart)
          wordLengths[wordCount] = Int32(wordLength)
          wordCount += 1
        }
        wordStart = notInside
      }
      if wordStart == notInside && isWordStart(ch) { wordStart = position }
      position += 1
    }
    if replacementCount > 0 { append(UInt8(ascii: "0")) }
    var at = 0
    for n in 0...replacementCount {
      var replacementPosition = length
      var replacementIndex = -1
      if n < replacementCount {
        replacementPosition = replacementPositions[n]
        replacementIndex = replacementIndices[n]
      }
      if at < replacementPosition {
        appendNumber(replacementPosition - at)
        var first = true
        repeat {
          if wordsInBuffer < wordCount && Int(wordStarts[wordsInBuffer]) == at {
            wordStarts[wordsInBuffer] = Int32(outCount)
            wordsInBuffer += 1
          }
          let byte = nameBytes[base + at]
          append(first && byte >= 48 && byte <= 57 ? UInt8(ascii: "X") : byte)
          at += 1
          first = false
        } while at < replacementPosition
      }
      if replacementIndex >= 0 {
        at += Int(wordLengths[replacementIndex])
        if n < replacementCount - 1 {
          append(UInt8(replacementIndex) + UInt8(ascii: "a"))
        } else {
          append(UInt8(replacementIndex) + UInt8(ascii: "A"))
          if at == length { append(UInt8(ascii: "0")) }
        }
      }
    }
  }

  /// Writes an identifier, or a reference to it if it was written before, and records it for later.
  mutating func writeIdentifierWithSubstitution(_ name: Int32) {
    if let index = findSubstitution(isIdentifier: 1, id: name, limit: substitutionCount) {
      writeSubstitution(index)
      return
    }
    writeIdentifier(name)
    guard substitutionCount < 32 else { failed = true; return }
    substitutions[substitutionCount] = Substitution(isIdentifier: 1, id: name)
    substitutionCount += 1
  }

  // MARK: Operations

  /// Puts a value on the stack.
  mutating func push(_ frame: Frame) {
    guard frameCount < 24 else { failed = true; return }
    frames[frameCount] = frame
    frameCount += 1
  }

  /// A module: its name, which is written as a letter or two if it is one that has them.
  mutating func module(_ name: Int32) {
    let before = state()
    var flags: Int16 = 0
    switch nameKinds[Int(name)] {
      case 1:
        append(StreamText.knownModuleSwift)
        flags = 1
      case 2:
        append(StreamText.knownModuleSynthesized)
      case 3:
        append(StreamText.knownModuleC)
      default:
        writeIdentifierWithSubstitution(name)
    }
    push(Frame(before: before, id: Int16(truncatingIfNeeded: cons(0, name, count: 2)), flags: flags))
  }

  /// A type that is declared, or an alias: the context that it is in is the last value, then its name and the letters
  /// that say what it is.  It is written as a letter of the standard library if it is one that has it.
  mutating func declared(kind: Int32, name: Int32, letters: StaticString) {
    guard frameCount >= 1 else { failed = true; return }
    let parent = frames[frameCount - 1]
    frameCount -= 1
    let before = parent.before
    let id = cons(1, kind, Int32(parent.id), name, count: 4)

    // A type of the standard library is its letter, or `S` and its letters, and the module isn't written
    if parent.flags & 1 != 0 && kind != 4 {
      let start = Int(nameOffsets[Int(name)])
      let length = Int(nameLengths[Int(name)])
      let found = standardTypes.find(nameBytes.span, start: start, length: length)
      if let found {
        restore(before)
        if nameKinds[Int(name)] == 4 {
          // It has no text until it has its argument
          push(Frame(before: before, id: Int16(truncatingIfNeeded: id), flags: 2))
          return
        }
        let from = Int(standardTypes.letterStarts[found])
        let to = Int(standardTypes.letterStarts[found + 1])
        if to - from == 1 {
          let letter = standardTypes.letterBytes[from]
          if !tryMerge(letter, standard: true) {
            append(StreamText.standardPrefixLetters)
            append(letter)
          }
        } else {
          append(StreamText.standardPrefixLetters)
          for index in from..<to { append(standardTypes.letterBytes[index]) }
        }
        push(Frame(before: before, id: Int16(truncatingIfNeeded: id), flags: 0))
        return
      }
    }
    writeIdentifierWithSubstitution(name)
    append(letters)
    if kind == 4 ? StreamText.substitutesAlias : StreamText.substitutesDeclared { substitute(id: id, before: before) }
    push(Frame(before: before, id: Int16(truncatingIfNeeded: id), flags: 0))
  }

  /// A generic type: the base, and then the arguments, which are the last values.  The base and the arguments are
  /// next to each other, and `y` goes between the base and the arguments, and `G` after them.
  mutating func bound(count: Int) {
    guard count >= 1, count <= 8, frameCount >= count + 1 else { failed = true; return }
    let base = frames[frameCount - count - 1]
    let first = frames[frameCount - count]
    let before = base.before
    _ = first
    let id = consOfFrames(4, frameCount - count - 1, count + 1)
    frameCount -= count + 1
    if base.flags & 2 != 0 {
      // Optional is its argument and `Sg`
      guard count == 1 else { failed = true; return }
      append(StreamText.optionalLetters)
      if StreamText.substitutesOptional { substitute(id: id, before: before) }
    } else {
      // The `y` after the base was written when the arguments began
      append(StreamText.boundEndLetters)
      if StreamText.substitutesBound { substitute(id: id, before: before) }
    }
    push(Frame(before: before, id: Int16(truncatingIfNeeded: id), flags: 0))
  }

  /// A metatype: its instance, which is the last value, and `m`.
  mutating func metatype() {
    guard frameCount >= 1 else { failed = true; return }
    let instance = frames[frameCount - 1]
    frameCount -= 1
    let id = cons(7, Int32(instance.id), count: 2)
    append(StreamText.metatypeLetters)
    if StreamText.substitutesMetatype { substitute(id: id, before: instance.before) }
    push(Frame(before: instance.before, id: Int16(truncatingIfNeeded: id), flags: 0))
  }

  /// A tuple of values that have no labels: the elements, which are the last values, with `_` after the first and
  /// `t` at the end, or `yt` for none.
  mutating func tuple(count: Int) {
    guard frameCount >= count, count <= 8 else { failed = true; return }
    var before = state()
    if count > 0 { before = frames[frameCount - count].before }
    let id = count > 0 ? consOfFrames(6, frameCount - count, count) : cons(6, count: 1)
    // The `_` after the first element was written when the next began
    if count == 0 { append(StreamText.emptyListLetters) }
    append(StreamText.tupleLetters)
    frameCount -= count
    if StreamText.substitutesTuple { substitute(id: id, before: before) }
    push(Frame(before: before, id: Int16(truncatingIfNeeded: id), flags: 0))
  }

  /// A protocol: the context that it is in is the last value, then its name.  It is written as a letter of the standard
  /// library if it is one that has it.  It isn't substituted as a value, but its name is as an identifier.
  mutating func protocolType(name: Int32) {
    guard frameCount >= 1 else { failed = true; return }
    let parent = frames[frameCount - 1]
    frameCount -= 1
    let before = parent.before
    let id = cons(2, Int32(parent.id), name, count: 3)
    if parent.flags & 1 != 0 {
      let start = Int(nameOffsets[Int(name)])
      let length = Int(nameLengths[Int(name)])
      if let found = standardTypes.find(nameBytes.span, start: start, length: length) {
        restore(before)
        let from = Int(standardTypes.letterStarts[found])
        let to = Int(standardTypes.letterStarts[found + 1])
        if to - from == 1 {
          let letter = standardTypes.letterBytes[from]
          if !tryMerge(letter, standard: true) {
            append(StreamText.standardPrefixLetters)
            append(letter)
          }
        } else {
          append(StreamText.standardPrefixLetters)
          for index in from..<to { append(standardTypes.letterBytes[index]) }
        }
        push(Frame(before: before, id: Int16(truncatingIfNeeded: id), flags: 0))
        return
      }
    }
    writeIdentifierWithSubstitution(name)
    if StreamText.substitutesProtocol { substitute(id: id, before: before) }
    push(Frame(before: before, id: Int16(truncatingIfNeeded: id), flags: 0))
  }

  /// A composition of protocols: the protocols, which are the last values, with `_` after the first, and then the
  /// superclass if there is one, and `p` for protocols only, `Xl` for the class bound and `Xc` for a superclass; or `y`
  /// first if there are no protocols.
  mutating func composition(count: Int, kind: Int) {
    let values = count + (kind == 2 ? 1 : 0)
    guard frameCount >= values, values <= 8, kind <= 2 else { failed = true; return }
    var before = state()
    if values > 0 { before = frames[frameCount - values].before }
    let id = values > 0 ? consOfFrames(Int32(9 + 100 * kind), frameCount - values, values) : cons(Int32(9 + 100 * kind), count: 1)
    if count == 0 { append(StreamText.emptyListLetters) }
    switch kind {
      case 0: append(StreamText.compositionLetters)
      case 1: append(StreamText.compositionClassBoundLetters)
      default: append(StreamText.compositionSuperclassLetters)
    }
    frameCount -= values
    if StreamText.substitutesComposition { substitute(id: id, before: before) }
    push(Frame(before: before, id: Int16(truncatingIfNeeded: id), flags: 0))
  }

  /// An extension context: the type that is extended, and then the module, which are the last values, and `E`.
  mutating func extensionContext() {
    guard frameCount >= 2 else { failed = true; return }
    let module = frames[frameCount - 1]
    let extended = frames[frameCount - 2]
    // Optional has no text until it has its argument
    guard extended.flags & 2 == 0 else { failed = true; return }
    frameCount -= 2
    let id = cons(3, Int32(extended.id), Int32(module.id), count: 3)
    append(StreamText.extensionLetters)
    if StreamText.substitutesExtension { substitute(id: id, before: extended.before) }
    push(Frame(before: extended.before, id: Int16(truncatingIfNeeded: id), flags: 0))
  }

  /// The result of a function that is `()`, which is `y`, and not `yt` as the type is.
  mutating func emptyResult() {
    let before = state()
    append(StreamText.emptyListLetters)
    push(Frame(before: before, id: Int16(truncatingIfNeeded: cons(22, count: 1)), flags: 0))
  }

  /// What follows the type of a parameter, which is the last value, by what it has: `Yk` that it has no derivative, `z`, `h` or `n`
  /// for its convention, `Yi` that it is isolated, `Yu` that it is sending, and `d` that it is variadic.
  mutating func parameterModifiers(_ bits: Int) {
    guard frameCount >= 1 else { failed = true; return }
    let parameter = frames[frameCount - 1]
    if bits & 1 != 0 { append(StreamText.noDerivativeLetters) }
    switch (bits >> 1) & 3 {
      case 1: append(StreamText.inoutLetters)
      case 2: append(StreamText.sharedLetters)
      case 3: append(StreamText.ownedLetters)
      default: break
    }
    if bits & 8 != 0 { append(StreamText.isolatedLetters) }
    if bits & 16 != 0 { append(StreamText.sendingLetters) }
    if bits & 32 != 0 { append(StreamText.variadicLetters) }
    frames[frameCount - 1].id = Int16(truncatingIfNeeded: cons(23, Int32(bits), Int32(parameter.id), count: 3))
  }

  /// The end of the parameters of a function: `y` if it has none, and `t` if they are written as a tuple.
  mutating func paramsEnd(wrapped: Bool, count: Int) {
    if count == 0 { append(StreamText.emptyListLetters) }
    if wrapped { append(StreamText.tupleLetters) }
  }

  /// The attributes of a function that are first: that it is async (`Ya`) and that it is sendable (`Yb`).
  mutating func functionAttributes1(_ flags: Int) {
    if flags & 8 != 0 { append(StreamText.asyncLetters) }
    if flags & 16 != 0 { append(StreamText.sendableLetters) }
  }

  /// The attributes of a function that are after the type that it throws: that it throws (`K`, and `YK` after the type
  /// if it is typed), and how it is differentiable.
  mutating func functionAttributes2(_ flags: Int) {
    switch (flags >> 6) & 3 {
      case 1: append(StreamText.throwsLetters)
      case 2: append(StreamText.typedThrowsLetters)
      default: break
    }
    switch (flags >> 8) & 7 {
      case 1: append(StreamText.differentiableForward)
      case 2: append(StreamText.differentiableReverse)
      case 3: append(StreamText.differentiableNormal)
      case 4: append(StreamText.differentiableLinear)
      default: break
    }
  }

  /// The end of a function type: how it is isolated, whether its result is sending, and its kind, and then it is made of the
  /// result, the parameters, and the type that it throws and its global actor if it has them, which are the last values.
  mutating func functionEnd(flags: Int, parameterCount: Int) {
    switch (flags >> 11) & 3 {
      case 1: append(StreamText.isolationAnyLetters)
      case 2: append(StreamText.isolationNonsendingLetters)
      case 3: append(StreamText.globalActorLetters)
      default: break
    }
    if flags & 32 != 0 { append(StreamText.sendingResultLetters) }
    switch flags & 7 {
      case 0: append(StreamText.functionLetters)
      case 1: append(StreamText.specialFunctionLetters); append(StreamText.functionKindNoEscape)
      case 2: append(StreamText.specialFunctionLetters); append(StreamText.functionKindBlock)
      case 3: append(StreamText.specialFunctionLetters); append(StreamText.functionKindC)
      case 4: append(StreamText.specialFunctionLetters); append(StreamText.functionKindThin)
      case 5: append(StreamText.specialFunctionLetters); append(StreamText.functionKindCalledOnce)
      case 6: append(StreamText.specialFunctionLetters); append(StreamText.functionKindCalledAtMostOnce)
      default: failed = true; return
    }
    let total = 1 + parameterCount + (((flags >> 6) & 3) == 2 ? 1 : 0) + (((flags >> 11) & 3) == 3 ? 1 : 0)
    guard frameCount >= total, total <= 9 else { failed = true; return }
    let before = frames[frameCount - total].before
    let id = consOfFrames(Int32(11 | (flags << 8)), frameCount - total, total)
    frameCount -= total
    if flags & 7 == 0 ? StreamText.substitutesFunction : StreamText.substitutesSpecialFunction {
      substitute(id: id, before: before)
    }
    push(Frame(before: before, id: Int16(truncatingIfNeeded: id), flags: 0))
  }

  /// A generic type that is in other types: the base, and then the arguments of each level, which are the last values: `y`
  /// was written before them, and `_` between the levels, and `G` is written after.
  mutating func nested(counts: [Int]) {
    var total = 0
    for count in counts { total += count }
    guard total >= 0, total <= 8, counts.count <= 5, frameCount >= total + 1 else { failed = true; return }
    var packed = 0
    for (index, count) in counts.enumerated() {
      guard count <= 15 else { failed = true; return }
      packed |= count << (4 * index)
    }
    let base = frames[frameCount - total - 1]
    let before = base.before
    guard base.flags & 2 == 0 else { failed = true; return }
    let id = consOfFrames(Int32(5 | (counts.count << 4) | (packed << 8)), frameCount - total - 1, total + 1)
    frameCount -= total + 1
    append(StreamText.boundEndLetters)
    substitute(id: id, before: before)
    push(Frame(before: before, id: Int16(truncatingIfNeeded: id), flags: 0))
  }

  /// An existential metatype: its instance, which is the last value, and `Xp`.
  mutating func existentialMetatype() {
    guard frameCount >= 1 else { failed = true; return }
    let instance = frames[frameCount - 1]
    frameCount -= 1
    let id = cons(8, Int32(instance.id), count: 2)
    append(StreamText.existentialMetatypeLetters)
    if StreamText.substitutesExistentialMetatype { substitute(id: id, before: instance.before) }
    push(Frame(before: instance.before, id: Int16(truncatingIfNeeded: id), flags: 0))
  }

  /// A pack: its elements, which are the last values, with `_` after the first, or `y` for none, and `QP`.
  mutating func pack(count: Int) {
    guard frameCount >= count, count <= 8 else { failed = true; return }
    var before = state()
    if count > 0 { before = frames[frameCount - count].before }
    let id = count > 0 ? consOfFrames(12, frameCount - count, count) : cons(12, count: 1)
    if count == 0 { append(StreamText.emptyListLetters) }
    append(StreamText.packLetters)
    frameCount -= count
    if StreamText.substitutesPack { substitute(id: id, before: before) }
    push(Frame(before: before, id: Int16(truncatingIfNeeded: id), flags: 0))
  }

  /// A number as the argument of a generic type: `$` and its index, or `$n` and the index of what it is without its sign.
  mutating func integer(_ value: Int) {
    let before = state()
    append(value < 0 ? StreamText.negativeIntegerLetters : StreamText.integerLetters)
    appendIndex(value < 0 ? -value : value)
    let low = Int32(truncatingIfNeeded: value)
    let high = Int32(truncatingIfNeeded: value >> 32)
    let id = cons(13, low, high, count: 3)
    if StreamText.substitutesInteger { substitute(id: id, before: before) }
    push(Frame(before: before, id: Int16(truncatingIfNeeded: id), flags: 0))
  }

  // MARK: Reading

  /// The next word of the operations, or nothing at the end.
  mutating func next() -> UInt? {
    guard position < operationCount else { failed = true; return nil }
    defer { position += 1 }
    return unsafe operations[position]
  }

  /// A name, which is a pointer and a length: its number.
  mutating func readName() -> Int32? {
    guard let pointer = next(), let length = next(), pointer != 0 else { return nil }
    return nameNumber(pointer, Int(length))
  }

  /// Makes the name of the type that the operations say, which are the words of what `Demangle.cpp` makes, and says
  /// whether it could.
  mutating func run() -> Bool {
    while position < operationCount && !failed {
      guard let code = next() else { return false }
      switch code {
        case 0:
          guard let name = readName() else { return false }
          module(name)
        case 1:
          guard let kind = next(), let style = next(), style == 0, let name = readName() else { return false }
          let letters: StaticString
          switch kind {
            case 0: letters = StreamText.classLetters
            case 1: letters = StreamText.enumLetters
            case 2: letters = StreamText.structureLetters
            default: letters = StreamText.otherLetters
          }
          declared(kind: Int32(kind), name: name, letters: letters)
        case 10:
          guard let style = next(), style == 0, let name = readName() else { return false }
          declared(kind: 4, name: name, letters: StreamText.aliasLetters)
        case 4:
          guard let argumentCount = next() else { return false }
          bound(count: Int(argumentCount))
        case 20:
          // The arguments of a generic type begin: `y`, unless the base is Optional, which has none
          guard frameCount >= 1 else { return false }
          if frames[frameCount - 1].flags & 2 == 0 { append(StreamText.boundBeginLetters) }
        case 21:
          append(StreamText.listSeparatorLetters)
        case 2:
          // A protocol that is a type, or one that is a related entity, is left to the other
          guard let style = next(), style == 0, let name = readName() else { return false }
          protocolType(name: name)
        case 5:
          guard let levelCount = next(), levelCount <= 5 else { return false }
          var counts: [Int] = []
          for _ in 0..<Int(levelCount) {
            guard let count = next() else { return false }
            counts.append(Int(count))
          }
          nested(counts: counts)
        case 8:
          existentialMetatype()
        case 12:
          guard let elementCount = next() else { return false }
          pack(count: Int(elementCount))
        case 13:
          guard let value = next() else { return false }
          integer(Int(bitPattern: value))
        case 14:
          guard let magnitude = next() else { return false }
          integer(-Int(bitPattern: magnitude))
        case 22:
          emptyResult()
        case 23:
          guard let bits = next() else { return false }
          parameterModifiers(Int(bits))
        case 24:
          guard let wrapped = next(), let parameterCount = next() else { return false }
          paramsEnd(wrapped: wrapped != 0, count: Int(parameterCount))
        case 25:
          guard let flags = next() else { return false }
          functionAttributes1(Int(flags))
        case 26:
          guard let flags = next() else { return false }
          functionAttributes2(Int(flags))
        case 11:
          guard let flags = next(), let parameterCount = next() else { return false }
          for _ in 0..<Int(parameterCount) { guard next() != nil else { return false } }
          functionEnd(flags: Int(flags), parameterCount: Int(parameterCount))
        case 3:
          extensionContext()
        case 9:
          guard let protocolCount = next(), let kind = next() else { return false }
          composition(count: Int(protocolCount), kind: Int(kind))
        case 7:
          metatype()
        case 6:
          guard let elementCount = next() else { return false }
          for _ in 0..<Int(elementCount) {
            // A label or a variadic marker isn't written here
            guard let pointer = next(), let _ = next(), let variadic = next(), pointer == 0, variadic == 0 else { return false }
          }
          tuple(count: Int(elementCount))
        default:
          declined = Int(code)
          return false
      }
    }
    return !failed && frameCount == 1
  }
}

/// Makes the mangled name of the type that the operations say, as `_swift_generatedWriteMangledName` does, but
/// from the operations as they are read and not from a tree of them.  It returns -1 if the operations say something
/// that it doesn't write, which is left to that.
@available(SwiftStdlib 6.4, *)
@_silgen_name("_swift_generatedStreamMangledName")
@usableFromInline
internal func _swift_generatedStreamMangledName(
  _ operations: UnsafePointer<UInt>?,
  _ count: Int,
  _ output: UnsafeMutablePointer<CChar>?,
  _ capacity: Int
) -> Int {
  guard let operations = unsafe operations, count > 0 else { return -1 }
  var writer = unsafe StreamWriter(operations: operations, count: count)
  // -1 if it stopped for another reason, and -2 less the operation that it doesn't write
  guard writer.run() else { return writer.declined >= 0 ? -2 - writer.declined : -1 }
  if let output = unsafe output {
    let room = min(capacity, writer.outCount)
    for index in 0..<room { unsafe output[index] = CChar(bitPattern: writer.out[index]) }
  }
  return writer.outCount
}
