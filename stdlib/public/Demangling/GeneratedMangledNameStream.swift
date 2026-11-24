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
// The runtime makes the operations (`GeneratedWalker` and `GeneratedReplay` in `Demangle.cpp`); this reads them.  It says
// it can't (`-1`) for a name that it has no room for or that has something it doesn't write, which is left to the remangler.

/// What a builtin type is, for `Operation.builtin`
private enum BuiltinOperand: UInt {
  case integer = 0, float, rawPointer, nativeObject, bridgeObject, unsafeValueBuffer
  case defaultActorStorage, nonDefaultDistributedActorStorage, executor, word, unknownObject
  case intLiteral
}

/// The operations, with the words that follow each in the list.  A name is a pointer and a length.  The list is in
/// postfix order, and in the order of the text that is written: an operation that has operands takes the values that were
/// made before it, and the operations that are only for text (`boundBegin`, `tupleSeparator`, and the parts of a function
/// and of a requirement) come where that text goes.
private enum Operation: UInt {
  /// A module: its name
  case module = 0
  /// A type that is declared: a kind, how its name is written (bit 0: it is a related entity), and the name (and
  /// what it is related by, if it is a related entity); the context that it is in is the value before it
  case nominal = 1
  /// A protocol: how its name is written (bit 0: a related entity, bit 1: as a type), and the name; the context is the
  /// value before it
  case `protocol` = 2
  /// An extension: the context that is extended is the value before the module
  case `extension` = 3
  /// A generic type: how many arguments, which are the values before it, after the type
  case bound = 4
  /// A type in a type that has arguments: how many levels, how many arguments each has, and the arguments, after the type
  case nested = 5
  /// A tuple: how many elements, and for each its label (a name, or null, which is written by `tupleLabel`) and whether it
  /// is variadic
  case tuple = 6
  case metatype = 7
  case existentialMetatype = 8
  /// A composition of protocols: how many, and a kind: 0 for just them, 1 for `AnyObject` too and 2 for a superclass,
  /// which is the value after them
  case composition = 9
  /// A type alias: how its name is written, and the name; the context is the value before it
  case typeAlias = 10
  /// A function type: its flags, how many parameters, and the flags of each; the types are written before it, in the order
  /// of the text, and these words say how the rest is written
  case function = 11
  /// A pack: how many elements, which are the values before it
  case pack = 12
  case integer = 13
  case negativeInteger = 14
  /// A builtin type: which (a `BuiltinOperand`), and how many bits if it is an integer or a float
  case builtin = 15
  /// A vector of the builtin type before it: how many
  case builtinVector = 16
  /// A generic parameter: its depth and its index
  case genericParameter = 17
  /// The name of the associated type that a requirement of a constrained existential is on, after the other type of the
  /// requirement
  case requirementName = 18
  /// A protocol composition with requirements that two types are the same: how many, which are the values before it,
  /// after the composition
  case constrainedExistential = 19
  /// Where the text of a generic type has `y`, after its base, and where a list has `_`, after its first
  case boundBegin = 20
  case tupleSeparator = 21
  /// The result of a function that is `()`, which has the text `y`, and the parts of a function in the order of its text
  case emptyResult = 22
  case parameterModifiers = 23
  case paramsEnd = 24
  case functionAttributes1 = 25
  case functionAttributes2 = 26
  /// The end of a requirement of a constrained existential: whether the name has a protocol, which is the value before
  /// it, and the depth and the index of the parameter that has the associated type
  case requirementEnd = 27
  /// The label of the element of a tuple that was written just before: a name
  case tupleLabel = 28
  /// Where the elements of a tuple begin, and where each ends, which is after its label: a tuple of many elements has no more
  /// than the one value on the stack while it is written
  case tupleBegin = 29
  case tupleElement = 30
}

/// The text that the grammar says, which is generated.
@available(SwiftStdlib 6.4, *)
private typealias StreamText = _Demangler.StreamText

/// What the writer is in at a point of the output, so that it can go back to it.  The numbers are small, as
/// everything has a small room, so that this is no bigger than it has to be: it is copied a lot.
@available(SwiftStdlib 6.4, *)
private struct State: BitwiseCopyable {
  var out: Int16 = 0
  var substitutions: Int16 = 0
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

/// Room for some values of one kind, which is part of a block of memory that a writer is given: a pointer and how many
/// values it has room for.  An index is checked.
@available(SwiftStdlib 6.4, *)
private struct Buf<Element: BitwiseCopyable>: BitwiseCopyable {
  var base: UnsafeMutablePointer<Element>
  var count: Int

  subscript(index: Int) -> Element {
    unsafeAddress {
      precondition(index >= 0 && index < count, "index out of range")
      return unsafe UnsafePointer(base + index)
    }
    nonmutating unsafeMutableAddress {
      precondition(index >= 0 && index < count, "index out of range")
      return unsafe base + index
    }
  }
}

/// How much room a writer has for each part of what it keeps, in values: the bytes of the output, the values on the
/// stack, the words that say what the values are made of and how many values that is, the words of the lists of elements,
/// the substitutions, the names that identifiers have and their bytes.
@available(SwiftStdlib 6.4, *)
private struct Room {
  var out: Int
  var frames: Int
  var consWords: Int
  var cons: Int
  var list: Int
  var substitutions: Int
  var names: Int
  var nameBytes: Int

  /// What most names need
  static let small = Room(
    out: 384, frames: 24, consWords: 192, cons: 48, list: 32, substitutions: 32, names: 20, nameBytes: 320)
  /// What a name that is bigger needs
  static let medium = Room(
    out: 1536, frames: 96, consWords: 1024, cons: 192, list: 512, substitutions: 160, names: 80, nameBytes: 1280)
  /// What the biggest names need: a tuple of five thousand elements, which is more than a C array that is imported is likely to have
  static let large = Room(
    out: 12288, frames: 512, consWords: 8192, cons: 1024, list: 5120, substitutions: 1024, names: 320, nameBytes: 8192)

  /// How many bytes of memory the room is, with each part on a boundary of eight bytes
  var bytes: Int {
    func part(_ count: Int, _ size: Int) -> Int { return (count * size + 7) & ~7 }
    return part(out, 1) + part(frames, MemoryLayout<Frame>.stride) + part(consWords, 4) + 2 * part(cons, 4)
      + part(list, 4) + part(substitutions, MemoryLayout<Substitution>.stride) + 2 * part(names, 4) + part(names, 1)
      + part(nameBytes, 1)
  }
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
    let entries = StreamText.standardTypes
    chains = [Int16](repeating: 0, count: entries.count)
    for (index, entry) in entries.enumerated() {
      let bytes = Array(UnsafeBufferPointer(start: entry.name.utf8Start, count: entry.name.utf8CodeUnitCount))
      nameBytes += bytes
      nameStarts.append(Int32(nameBytes.count))
      letterBytes += Array(UnsafeBufferPointer(start: entry.letters.utf8Start, count: entry.letters.utf8CodeUnitCount))
      letterStarts.append(Int32(letterBytes.count))
      guard let first = bytes.first, let last = bytes.last else { continue }
      let h = StandardTypes.hash(length: bytes.count, first: first, middle: bytes[bytes.count / 2], last: last)
      chains[index] = buckets[h]
      buckets[h] = Int16(index + 1)
    }
  }

  /// The index of the type that has a name, which is `length` bytes of `bytes` from `start`, if one does
  func find(_ bytes: Buf<UInt8>, start: Int, length: Int) -> Int? {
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

/// What writes the name: the output and the state of all that a name is made of, which it keeps in the memory that it is
/// given, which is on the stack, and not on the heap.  A name that needs more than a writer has room for is written by one
/// that has more.
@available(SwiftStdlib 6.4, *)
private struct StreamWriter: ~Copyable {
  var out: Buf<UInt8>
  var outCount = 0
  var frames: Buf<Frame>
  var frameCount = 0
  var consWords: Buf<Int32>
  var consWordCount = 0
  var consStarts: Buf<Int32>
  var consLengths: Buf<Int32>
  var consCount = 0
  /// The values that the elements of the tuples that are being written are, which the tuple is made of
  var listWords: Buf<Int32>
  var listWordCount = 0
  var substitutions: Buf<Substitution>
  var substitutionCount = 0
  /// The names that were met: where the bytes of each are in `nameBytes`, and how long
  var nameOffsets: Buf<Int32>
  var nameLengths: Buf<Int32>
  /// What each name is, if it is one that the writer knows: 1 `Swift`, 2 `__C_Synthesized`, 3 `__C`, 4 `Optional`, and 5 for
  /// one that has bytes that aren't ASCII
  var nameKinds: Buf<Int8>
  var nameBytes: Buf<UInt8>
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
  /// How much room it has
  var cap: Room
  var failed = false
  /// Whether it stopped because it had no room, which is for a writer that has more
  var overflow = false
  /// The operation that it doesn't write, if it stopped at one, which is for the log, and -1 if not
  var declined = -1
  /// The operations that are read, and which one is next
  var operations: UnsafePointer<UInt>
  var operationCount: Int
  var position = 0

  /// A writer that has the room that `room` says, in `memory`, which has to have as many bytes as `room.bytes` says.
  init(operations: UnsafePointer<UInt>, count: Int, room: Room, memory: UnsafeMutableRawPointer) {
    unsafe self.operations = operations
    self.operationCount = count
    var next = unsafe memory
    func take<T: BitwiseCopyable>(_ count: Int, _ type: T.Type) -> Buf<T> {
      let buffer = unsafe Buf<T>(base: next.bindMemory(to: T.self, capacity: count), count: count)
      next = unsafe next + ((count * MemoryLayout<T>.stride + 7) & ~7)
      return buffer
    }
    out = take(room.out, UInt8.self)
    frames = take(room.frames, Frame.self)
    consWords = take(room.consWords, Int32.self)
    consStarts = take(room.cons, Int32.self)
    consLengths = take(room.cons, Int32.self)
    listWords = take(room.list, Int32.self)
    substitutions = take(room.substitutions, Substitution.self)
    nameOffsets = take(room.names, Int32.self)
    nameLengths = take(room.names, Int32.self)
    nameKinds = take(room.names, Int8.self)
    nameBytes = take(room.nameBytes, UInt8.self)
    cap = room
  }

  /// Stops because there is no room for something.
  mutating func full() {
    failed = true
    overflow = true
  }

  // MARK: Output

  /// Adds a byte to the output, or fails if there is no room.
  mutating func append(_ byte: UInt8) {
    guard outCount < cap.out else { full(); return }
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

  /// Writes the digits of a number that has no sign.
  mutating func appendNumber(_ number: UInt) {
    if number >= 10 { appendNumber(number / 10) }
    append(UInt8(ascii: "0") + UInt8(truncatingIfNeeded: number % 10))
  }

  /// Writes an index: `_` for 0, and otherwise the number that is one less, and `_`.
  mutating func appendIndex(_ value: UInt) {
    if value == 0 { append(UInt8(ascii: "_")) } else { appendNumber(value - 1); append(UInt8(ascii: "_")) }
  }

  /// Writes an index: `_` for 0, and otherwise the number that is one less, and `_`.
  mutating func appendIndex(_ value: Int) {
    if value == 0 { append(UInt8(ascii: "_")) } else { appendNumber(value - 1); append(UInt8(ascii: "_")) }
  }

  /// Makes room for one byte at a place in the output, which is where `y` or `_` goes: what is after moves up.
  mutating func openGap(at place: Int) {
    guard outCount < cap.out, place <= outCount else { full(); return }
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
    state.substitutions = Int16(truncatingIfNeeded: substitutionCount)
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
    guard consCount < cap.cons, consWordCount + count <= cap.consWords else { full(); return 0 }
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
    let wordsNeeded = count + 1
    for index in 0..<consCount where Int(consLengths[index]) == wordsNeeded {
      let start = Int(consStarts[index])
      if consWords[start] != operation { continue }
      var same = true
      for k in 0..<count where consWords[start + 1 + k] != Int32(frames[first + k].id) { same = false; break }
      if same { return Int32(index) }
    }
    guard consCount < cap.cons, consWordCount + wordsNeeded <= cap.consWords else { full(); return 0 }
    consStarts[consCount] = Int32(consWordCount)
    consLengths[consCount] = Int32(wordsNeeded)
    consWords[consWordCount] = operation
    for k in 0..<count { consWords[consWordCount + 1 + k] = Int32(frames[first + k].id) }
    consWordCount += wordsNeeded
    consCount += 1
    return Int32(consCount - 1)
  }

  /// The same for a value that has numbers besides, which are the counts of a generic type that is in other types.
  mutating func consOfFrames(_ operation: Int32, _ first: Int, _ count: Int, counts: [Int]) -> Int32 {
    // The operation, how many counts there are, the counts, and then the values
    let wordsNeeded = 2 + counts.count + count
    for index in 0..<consCount where Int(consLengths[index]) == wordsNeeded {
      let start = Int(consStarts[index])
      if consWords[start] != operation || Int(consWords[start + 1]) != counts.count { continue }
      var same = true
      for k in 0..<counts.count where Int(consWords[start + 2 + k]) != counts[k] { same = false; break }
      if !same { continue }
      for k in 0..<count where consWords[start + 2 + counts.count + k] != Int32(frames[first + k].id) { same = false; break }
      if same { return Int32(index) }
    }
    guard consCount < cap.cons, consWordCount + wordsNeeded <= cap.consWords else { full(); return 0 }
    consStarts[consCount] = Int32(consWordCount)
    consLengths[consCount] = Int32(wordsNeeded)
    consWords[consWordCount] = operation
    consWords[consWordCount + 1] = Int32(counts.count)
    for k in 0..<counts.count { consWords[consWordCount + 2 + k] = Int32(truncatingIfNeeded: counts[k]) }
    for k in 0..<count { consWords[consWordCount + 2 + counts.count + k] = Int32(frames[first + k].id) }
    consWordCount += wordsNeeded
    consCount += 1
    return Int32(consCount - 1)
  }

  /// The number of the value that is made of the values in the list from `start`, by an operation.
  mutating func consOfList(_ operation: Int32, _ start: Int, _ count: Int) -> Int32 {
    let wordsNeeded = 2 + count
    for index in 0..<consCount where Int(consLengths[index]) == wordsNeeded {
      let at = Int(consStarts[index])
      if consWords[at] != operation || consWords[at + 1] != 0 { continue }
      var same = true
      for k in 0..<count where consWords[at + 2 + k] != listWords[start + k] { same = false; break }
      if same { return Int32(index) }
    }
    guard consCount < cap.cons, consWordCount + wordsNeeded <= cap.consWords else { full(); return 0 }
    consStarts[consCount] = Int32(consWordCount)
    consLengths[consCount] = Int32(wordsNeeded)
    consWords[consWordCount] = operation
    consWords[consWordCount + 1] = 0
    for k in 0..<count { consWords[consWordCount + 2 + k] = listWords[start + k] }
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
    guard nameCount < cap.names, nameByteCount + length <= cap.nameBytes else { full(); return 0 }
    var hasNonASCII = false
    for k in 0..<length {
      let byte = unsafe pointer[k]
      if byte >= 0x80 { hasNonASCII = true }
      nameBytes[nameByteCount + k] = byte
    }
    nameOffsets[nameCount] = Int32(nameByteCount)
    nameLengths[nameCount] = Int32(length)
    nameKinds[nameCount] = Int8(
      hasNonASCII ? 5
        : isBytes(nameByteCount, length, StreamText.moduleNameSwift) ? 1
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
  /// can be merged with it, the same letter again gets a count,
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
    guard substitutionCount < cap.substitutions else { full(); return }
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
    if nameKinds[Int(name)] == 5 {
      writePunycode(base: base, length: length)
      return
    }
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

  /// Writes an identifier that has characters that aren't ASCII as `00`, the length of its punycode, and the punycode,
  /// which has no words substituted in it.  The punycode is Swift's: RFC 3492 with `_` for the delimiter and `a` to `z`
  /// and `A` to `J` for the digits, and the ASCII characters that a symbol can't have are moved to 0xD800 and up.
  mutating func writePunycode(base: Int, length: Int) {
    var points = InlineArray<96, UInt32>(repeating: 0)
    var pointCount = 0
    var at = 0
    while at < length {
      let first = nameBytes[base + at]
      var size = 1
      var value = UInt32(first)
      var least: UInt32 = 0
      if first >= 0xF0 && first < 0xF8 { size = 4; value = UInt32(first & 0x07); least = 0x10000 }
      else if first >= 0xE0 && first < 0xF0 { size = 3; value = UInt32(first & 0x0F); least = 0x800 }
      else if first >= 0xC0 && first < 0xE0 { size = 2; value = UInt32(first & 0x1F); least = 0x80 }
      else if first >= 0x80 { failed = true; return }
      guard at + size <= length, pointCount < 96 else { failed = true; return }
      if size > 1 {
        for k in 1..<size {
          let byte = nameBytes[base + at + k]
          guard byte & 0xC0 == 0x80 else { failed = true; return }
          value = (value << 6) | UInt32(byte & 0x3F)
        }
        guard value >= least, value <= 0x10FFFF, !(value >= 0xD800 && value < 0xE000) else { failed = true; return }
      } else {
        let isSymbol = (first >= 48 && first <= 57) || (first >= 65 && first <= 90) || (first >= 97 && first <= 122)
          || first == 95 || first == 36
        if !isSymbol { value += 0xD800 }
      }
      points[pointCount] = value
      pointCount += 1
      at += size
    }
    var result = InlineArray<192, UInt8>(repeating: 0)
    var resultCount = 0
    func digit(_ d: Int) -> UInt8 { return d < 26 ? UInt8(ascii: "a") + UInt8(d) : UInt8(ascii: "A") + UInt8(d - 26) }
    let punycodeBase = 36, minimum = 1, maximum = 26, skew = 38, damp = 700
    var n: UInt32 = 128
    var delta = 0
    var bias = 72
    var handled = 0
    for index in 0..<pointCount where points[index] < 0x80 {
      guard resultCount < 192 else { failed = true; return }
      result[resultCount] = UInt8(points[index])
      resultCount += 1
      handled += 1
    }
    let basic = handled
    if basic > 0 { result[resultCount] = UInt8(ascii: "_"); resultCount += 1 }
    while handled < pointCount {
      var m: UInt32 = 0x10FFFF
      for index in 0..<pointCount where points[index] >= n && points[index] < m { m = points[index] }
      let (product, overflow) = Int(m - n).multipliedReportingOverflow(by: handled + 1)
      guard !overflow, delta <= Int.max - product else { failed = true; return }
      delta += product
      n = m
      for index in 0..<pointCount {
        let c = points[index]
        if c < n { delta += 1 }
        if c == n {
          var q = delta
          var k = punycodeBase
          while true {
            let t = k <= bias ? minimum : k >= bias + maximum ? maximum : k - bias
            if q < t { break }
            guard resultCount < 191 else { failed = true; return }
            result[resultCount] = digit(t + ((q - t) % (punycodeBase - t)))
            resultCount += 1
            q = (q - t) / (punycodeBase - t)
            k += punycodeBase
          }
          guard resultCount < 191 else { failed = true; return }
          result[resultCount] = digit(q)
          resultCount += 1
          // Adjusts the bias after a number, as RFC 3492 section 6.1 says
          var adjusted = handled == basic ? delta / damp : delta / 2
          adjusted += adjusted / (handled + 1)
          var step = 0
          while adjusted > ((punycodeBase - minimum) * maximum) / 2 {
            adjusted /= punycodeBase - minimum
            step += punycodeBase
          }
          bias = step + (((punycodeBase - minimum + 1) * adjusted) / (adjusted + skew))
          delta = 0
          handled += 1
        }
      }
      delta += 1
      n += 1
    }
    append(UInt8(ascii: "0"))
    append(UInt8(ascii: "0"))
    appendNumber(resultCount)
    if resultCount > 0, result[0] >= 48 && result[0] <= 57 || result[0] == UInt8(ascii: "_") { append(UInt8(ascii: "_")) }
    for index in 0..<resultCount { append(result[index]) }
  }

  /// Writes an identifier, or a reference to it if it was written before, and records it for later.
  mutating func writeIdentifierWithSubstitution(_ name: Int32) {
    if let index = findSubstitution(isIdentifier: 1, id: name, limit: substitutionCount) {
      writeSubstitution(index)
      return
    }
    writeIdentifier(name)
    guard substitutionCount < cap.substitutions else { full(); return }
    substitutions[substitutionCount] = Substitution(isIdentifier: 1, id: name)
    substitutionCount += 1
  }

  // MARK: Operations

  /// Puts a value on the stack.
  mutating func push(_ frame: Frame) {
    guard frameCount < cap.frames else { full(); return }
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
  mutating func declared(kind: Int32, name: Int32, letters: StaticString, related: Int32 = -1) {
    guard frameCount >= 1 else { failed = true; return }
    let parent = frames[frameCount - 1]
    frameCount -= 1
    let before = parent.before
    let id = cons(1, kind + 16 * (related + 1), Int32(parent.id), name, count: 4)

    // A type of the standard library is its letter, or `S` and its letters, and the module isn't written
    if parent.flags & 1 != 0 && kind != 4 && related < 0 {
      let start = Int(nameOffsets[Int(name)])
      let length = Int(nameLengths[Int(name)])
      let found = standardTypes.find(nameBytes, start: start, length: length)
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
    if related >= 0 { writeRelated(related) }
    append(letters)
    if kind == 4 ? StreamText.substitutesAlias : StreamText.substitutesDeclared { substitute(id: id, before: before) }
    push(Frame(before: before, id: Int16(truncatingIfNeeded: id), flags: 0))
  }

  /// What follows the name of a related entity: the letter, and what it is related by.
  mutating func writeRelated(_ discriminator: Int32) {
    append(StreamText.relatedLetters)
    let start = Int(nameOffsets[Int(discriminator)])
    for index in 0..<Int(nameLengths[Int(discriminator)]) { append(nameBytes[start + index]) }
  }

  /// A generic type: the base, and then the arguments, which are the last values.  The base and the arguments are
  /// next to each other, and `y` goes between the base and the arguments, and `G` after them.
  mutating func bound(count: Int) {
    guard count >= 1, frameCount >= count + 1 else { failed = true; return }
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

  /// The beginning of a tuple: a value on the stack that the elements are added to, as each is written.
  mutating func tupleBegin() {
    push(Frame(before: state(), id: Int16(truncatingIfNeeded: listWordCount), flags: 8))
  }

  /// The end of an element of a tuple, which is the last value: it is added to the tuple that is before it.
  mutating func tupleElement() {
    guard frameCount >= 2, frames[frameCount - 2].flags == 8, listWordCount < cap.list else {
      if frameCount >= 2 && frames[frameCount - 2].flags == 8 { full() } else { failed = true }
      return
    }
    listWords[listWordCount] = Int32(frames[frameCount - 1].id)
    listWordCount += 1
    frameCount -= 1
  }

  /// A tuple, which has had its elements added: they have `_` after the first and `t` at the end, or `yt` for none.
  mutating func tuple(count: Int) {
    guard frameCount >= 1, frames[frameCount - 1].flags == 8 else { failed = true; return }
    let begun = frames[frameCount - 1]
    let start = Int(begun.id)
    guard listWordCount - start == count else { failed = true; return }
    let before = begun.before
    let id = count > 0 ? consOfList(6, start, count) : cons(6, count: 1)
    // The `_` after the first element was written when the next began
    if count == 0 { append(StreamText.emptyListLetters) }
    append(StreamText.tupleLetters)
    listWordCount = start
    frameCount -= 1
    if StreamText.substitutesTuple { substitute(id: id, before: before) }
    push(Frame(before: before, id: Int16(truncatingIfNeeded: id), flags: 0))
  }

  /// A protocol: the context that it is in is the last value, then its name.  It is written as a letter of the standard
  /// library if it is one that has it.  It isn't substituted as a value, but its name is as an identifier.
  mutating func protocolType(name: Int32, asType: Bool, related: Int32 = -1) {
    guard frameCount >= 1 else { failed = true; return }
    let parent = frames[frameCount - 1]
    frameCount -= 1
    let before = parent.before
    let id = cons(asType ? 102 : 2, Int32(parent.id), name + 64 * (related + 1), count: 3)
    if parent.flags & 1 != 0 && related < 0 {
      let start = Int(nameOffsets[Int(name)])
      let length = Int(nameLengths[Int(name)])
      if let found = standardTypes.find(nameBytes, start: start, length: length) {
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
    if related >= 0 { writeRelated(related) }
    if asType {
      append(StreamText.protocolTypeLetters)
      if StreamText.substitutesProtocolType { substitute(id: id, before: before) }
    } else if StreamText.substitutesProtocol {
      substitute(id: id, before: before)
    }
    push(Frame(before: before, id: Int16(truncatingIfNeeded: id), flags: 0))
  }

  /// Writes the index of a generic parameter that follows `q` or the letters of a requirement: `s` for the `Self` of a
  /// constrained existential, `z` for the first, a number and `_` for another of the first depth, and `d` and the
  /// depth and the index for another depth.
  mutating func appendParameterIndex(depth: Int, index: Int) {
    if depth == -1 {
      append(UInt8(ascii: "s"))
    } else if depth != 0 {
      append(UInt8(ascii: "d"))
      appendIndex(depth - 1)
      appendIndex(index)
    } else if index != 0 {
      appendIndex(index - 1)
    } else {
      append(UInt8(ascii: "z"))
    }
  }

  /// A builtin type: which one, and how many bits if it is an integer or a float.
  mutating func builtin(kind: BuiltinOperand, bits: Int) {
    let before = state()
    var substitutes = StreamText.substitutesBuiltin
    switch kind {
      case .integer:
        append(StreamText.builtinIntegerLetters)
        appendNumber(bits)
        append(StreamText.builtinIntegerEndLetters)
        substitutes = StreamText.substitutesBuiltinInteger
      case .float:
        append(StreamText.builtinFloatLetters)
        appendNumber(bits)
        append(StreamText.builtinFloatEndLetters)
        substitutes = StreamText.substitutesBuiltinFloat
      case .rawPointer: append(StreamText.builtinRawPointerLetters)
      case .nativeObject: append(StreamText.builtinNativeObjectLetters)
      case .bridgeObject: append(StreamText.builtinBridgeObjectLetters)
      case .unsafeValueBuffer: append(StreamText.builtinUnsafeValueBufferLetters)
      case .defaultActorStorage: append(StreamText.builtinDefaultActorStorageLetters)
      case .nonDefaultDistributedActorStorage: append(StreamText.builtinNonDefaultDistributedActorStorageLetters)
      case .executor: append(StreamText.builtinExecutorLetters)
      case .word: append(StreamText.builtinWordLetters)
      case .unknownObject: append(StreamText.builtinUnknownObjectLetters)
      case .intLiteral: append(StreamText.builtinIntLiteralLetters)
    }
    let id = cons(15, Int32(kind.rawValue), Int32(truncatingIfNeeded: bits), count: 3)
    if substitutes { substitute(id: id, before: before) }
    push(Frame(before: before, id: Int16(truncatingIfNeeded: id), flags: 0))
  }

  /// A vector of the builtin type that is the last value: how many it has.
  mutating func builtinVector(count: Int) {
    guard frameCount >= 1 else { failed = true; return }
    let element = frames[frameCount - 1]
    frameCount -= 1
    append(StreamText.builtinVectorLetters)
    appendNumber(count)
    append(StreamText.builtinVectorEndLetters)
    let id = cons(16, Int32(element.id), Int32(truncatingIfNeeded: count), count: 3)
    if StreamText.substitutesBuiltinVector { substitute(id: id, before: element.before) }
    push(Frame(before: element.before, id: Int16(truncatingIfNeeded: id), flags: 0))
  }

  /// The label of the element of a tuple that is the last value, which is written after it.
  mutating func tupleLabel(_ name: Int32) {
    guard frameCount >= 1 else { failed = true; return }
    writeIdentifierWithSubstitution(name)
    let element = frames[frameCount - 1]
    frames[frameCount - 1].id = Int16(truncatingIfNeeded: cons(28, Int32(element.id), name, count: 3))
  }

  /// A generic parameter, as a type.
  mutating func genericParameter(depth: Int, index: Int) {
    let before = state()
    if depth == 0 && index == 0 {
      append(StreamText.genericParameterFirstLetters)
    } else {
      append(StreamText.genericParameterLetters)
      appendParameterIndex(depth: depth, index: index)
    }
    let id = cons(17, Int32(truncatingIfNeeded: depth), Int32(truncatingIfNeeded: index), count: 3)
    push(Frame(before: before, id: Int16(truncatingIfNeeded: id), flags: 0))
  }

  /// The name of the associated type that a requirement is on, which is written after the other type of the
  /// requirement.  It is a value of the stack until the requirement ends.
  mutating func requirementName(_ name: Int32) {
    let before = state()
    writeIdentifierWithSubstitution(name)
    push(Frame(before: before, id: Int16(truncatingIfNeeded: name), flags: 4))
  }

  /// Makes what can be substituted of an associated type that a requirement is on, but doesn't write a reference to it
  /// if it was written before, as the text of the requirement isn't the text of the type.
  mutating func registerSubstitution(id: Int32) {
    if findSubstitution(isIdentifier: 0, id: id, limit: substitutionCount) != nil { failed = true; return }
    guard substitutionCount < cap.substitutions else { full(); return }
    substitutions[substitutionCount] = Substitution(isIdentifier: 0, id: id)
    substitutionCount += 1
  }

  /// The end of a requirement that a type is the same as an associated type of a parameter: the other type, the name,
  /// and the protocol of the name if it has one, are the last values.
  mutating func requirementEnd(inProtocol: Bool, depth: Int, index: Int) {
    guard frameCount >= (inProtocol ? 3 : 2) else { failed = true; return }
    var protocolId: Int32 = 0
    if inProtocol {
      protocolId = Int32(frames[frameCount - 1].id)
      frameCount -= 1
    }
    let name = frames[frameCount - 1]
    let other = frames[frameCount - 2]
    guard name.flags == 4 else { failed = true; return }
    frameCount -= 2
    let parameter = cons(17, Int32(truncatingIfNeeded: depth), Int32(truncatingIfNeeded: index), count: 3)
    let subject = cons(18, parameter, Int32(name.id), protocolId, count: 4)
    let id = cons(27, Int32(other.id), subject, count: 3)
    // If the associated type was written before, the requirement is the other type and a reference to it
    if let found = findSubstitution(isIdentifier: 0, id: subject, limit: Int(name.before.substitutions)) {
      restore(name.before)
      writeSubstitution(found)
      append(StreamText.requirementSubstitutedLetters)
    } else {
      append(StreamText.requirementSameTypeLetters)
      appendParameterIndex(depth: depth, index: index)
      if StreamText.substitutesRequirementSubject { registerSubstitution(id: subject) }
    }
    push(Frame(before: other.before, id: Int16(truncatingIfNeeded: id), flags: 0))
  }

  /// A constrained existential: the composition of protocols and then the requirements, which are the last values.
  mutating func constrainedExistential(count: Int) {
    guard count >= 1, frameCount >= count + 1 else { failed = true; return }
    let layout = frames[frameCount - count - 1]
    let id = consOfFrames(19, frameCount - count - 1, count + 1)
    append(StreamText.constrainedExistentialLetters)
    frameCount -= count + 1
    push(Frame(before: layout.before, id: Int16(truncatingIfNeeded: id), flags: 0))
  }

  /// A composition of protocols: the protocols, which are the last values, with `_` after the first, and then the
  /// superclass if there is one, and `p` for protocols only, `Xl` for the class bound and `Xc` for a superclass; or `y`
  /// first if there are no protocols.
  mutating func composition(count: Int, kind: Int) {
    let values = count + (kind == 2 ? 1 : 0)
    guard frameCount >= values, kind <= 2 else { failed = true; return }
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
    guard frameCount >= total else { failed = true; return }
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
    guard total >= 0, frameCount >= total + 1 else { failed = true; return }
    let base = frames[frameCount - total - 1]
    let before = base.before
    guard base.flags & 2 == 0 else { failed = true; return }
    let id = consOfFrames(5, frameCount - total - 1, total + 1, counts: counts)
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
    guard frameCount >= count else { failed = true; return }
    var before = state()
    if count > 0 { before = frames[frameCount - count].before }
    let id = count > 0 ? consOfFrames(12, frameCount - count, count) : cons(12, count: 1)
    if count == 0 { append(StreamText.emptyListLetters) }
    append(StreamText.packLetters)
    frameCount -= count
    if StreamText.substitutesPack { substitute(id: id, before: before) }
    push(Frame(before: before, id: Int16(truncatingIfNeeded: id), flags: 0))
  }

  /// A number as the argument of a generic type: `$` and its index, or `$n` and the index of what it is without its sign.  The
  /// magnitude is unsigned, as that of the least `Int` doesn't fit in one.
  mutating func integer(magnitude: UInt, negative: Bool) {
    let before = state()
    append(negative ? StreamText.negativeIntegerLetters : StreamText.integerLetters)
    appendIndex(magnitude)
    let low = Int32(truncatingIfNeeded: magnitude)
    let high = Int32(truncatingIfNeeded: magnitude >> 32)
    let id = cons(13, low, high, negative ? 1 : 0, count: 4)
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
      guard let operation = Operation(rawValue: code) else { declined = Int(code); return false }
      switch operation {
        case .module:
          guard let name = readName() else { return false }
          module(name)
        case .nominal:
          guard let kind = next(), let style = next(), style <= 1, let name = readName() else { return false }
          var related: Int32 = -1
          if style == 1 { guard let other = readName() else { return false }; related = other }
          let letters: StaticString
          switch kind {
            case 0: letters = StreamText.classLetters
            case 1: letters = StreamText.enumLetters
            case 2: letters = StreamText.structureLetters
            default: letters = StreamText.otherLetters
          }
          declared(kind: Int32(kind), name: name, letters: letters, related: related)
        case .typeAlias:
          guard let style = next(), style <= 1, let name = readName() else { return false }
          var related: Int32 = -1
          if style == 1 { guard let other = readName() else { return false }; related = other }
          declared(kind: 4, name: name, letters: StreamText.aliasLetters, related: related)
        case .bound:
          guard let argumentCount = next() else { return false }
          bound(count: Int(argumentCount))
        case .boundBegin:
          // The arguments of a generic type begin: `y`, unless the base is Optional, which has none
          guard frameCount >= 1 else { return false }
          if frames[frameCount - 1].flags & 2 == 0 { append(StreamText.boundBeginLetters) }
        case .tupleSeparator:
          append(StreamText.listSeparatorLetters)
        case .`protocol`:
          guard let style = next(), style <= 3, let name = readName() else { return false }
          var related: Int32 = -1
          if style & 1 != 0 { guard let other = readName() else { return false }; related = other }
          protocolType(name: name, asType: style & 2 != 0, related: related)
        case .builtin:
          guard let kind = next(), let which = BuiltinOperand(rawValue: kind), let bits = next() else { return false }
          builtin(kind: which, bits: Int(bits))
        case .builtinVector:
          guard let count = next() else { return false }
          builtinVector(count: Int(count))
        case .tupleLabel:
          guard let name = readName() else { return false }
          tupleLabel(name)
        case .tupleBegin:
          tupleBegin()
        case .tupleElement:
          tupleElement()
        case .genericParameter:
          guard let depth = next(), let index = next() else { return false }
          genericParameter(depth: Int(bitPattern: depth), index: Int(bitPattern: index))
        case .requirementName:
          guard let name = readName() else { return false }
          requirementName(name)
        case .requirementEnd:
          guard let inProtocol = next(), let depth = next(), let index = next() else { return false }
          requirementEnd(inProtocol: inProtocol != 0, depth: Int(bitPattern: depth), index: Int(bitPattern: index))
        case .constrainedExistential:
          guard let count = next() else { return false }
          constrainedExistential(count: Int(count))
        case .nested:
          guard let levelCount = next() else { return false }
          var counts: [Int] = []
          for _ in 0..<Int(levelCount) {
            guard let count = next() else { return false }
            counts.append(Int(count))
          }
          nested(counts: counts)
        case .existentialMetatype:
          existentialMetatype()
        case .pack:
          guard let elementCount = next() else { return false }
          pack(count: Int(elementCount))
        case .integer:
          guard let magnitude = next() else { return false }
          integer(magnitude: magnitude, negative: false)
        case .negativeInteger:
          guard let magnitude = next() else { return false }
          integer(magnitude: magnitude, negative: true)
        case .emptyResult:
          emptyResult()
        case .parameterModifiers:
          guard let bits = next() else { return false }
          parameterModifiers(Int(bits))
        case .paramsEnd:
          guard let wrapped = next(), let parameterCount = next() else { return false }
          paramsEnd(wrapped: wrapped != 0, count: Int(parameterCount))
        case .functionAttributes1:
          guard let flags = next() else { return false }
          functionAttributes1(Int(flags))
        case .functionAttributes2:
          guard let flags = next() else { return false }
          functionAttributes2(Int(flags))
        case .function:
          guard let flags = next(), let parameterCount = next() else { return false }
          for _ in 0..<Int(parameterCount) { guard next() != nil else { return false } }
          functionEnd(flags: Int(flags), parameterCount: Int(parameterCount))
        case .`extension`:
          extensionContext()
        case .composition:
          guard let protocolCount = next(), let kind = next() else { return false }
          composition(count: Int(protocolCount), kind: Int(kind))
        case .metatype:
          metatype()
        case .tuple:
          guard let elementCount = next() else { return false }
          for _ in 0..<Int(elementCount) {
            // A label was written when its element was, and a variadic marker isn't written
            guard let _ = next(), let _ = next(), let variadic = next(), variadic == 0 else { return false }
          }
          tuple(count: Int(elementCount))
      }
    }
    return !failed && frameCount == 1
  }
}

/// Copies the name that a writer made to the output, and says how long it is, which can be more than the room.
@available(SwiftStdlib 6.4, *)
private func finish(_ writer: borrowing StreamWriter, _ output: UnsafeMutablePointer<CChar>?, _ capacity: Int) -> Int {
  if let output = unsafe output {
    let room = min(capacity, writer.outCount)
    for index in 0..<room { unsafe output[index] = CChar(bitPattern: writer.out[index]) }
  }
  return writer.outCount
}

/// The result for a writer that didn't write the name: -1 if it stopped for another reason than the operation that it
/// doesn't write, and -2 less that operation if it did.
@available(SwiftStdlib 6.4, *)
private func failure(_ writer: borrowing StreamWriter) -> Int {
  return writer.declined >= 0 ? -2 - writer.declined : -1
}

/// How many names needed the second writer and the third, for the log of the runtime
@available(SwiftStdlib 6.4, *)
nonisolated(unsafe) private var tiersUsed = (second: 0, third: 0)

@available(SwiftStdlib 6.4, *)
@_silgen_name("_swift_generatedStreamTierCount")
@usableFromInline
internal func _swift_generatedStreamTierCount(_ tier: Int) -> Int {
  return tier == 2 ? tiersUsed.second : tiersUsed.third
}

/// The same with the room for the names that need more than the first writer has, which is the second, and then a third
/// that has still more.  Each is in a function of its own so that the stack that the first needs is no more than its room.
@available(SwiftStdlib 6.4, *)
@inline(never)
private func streamWithMoreRoom(
  _ operations: UnsafePointer<UInt>, _ count: Int, _ output: UnsafeMutablePointer<CChar>?, _ capacity: Int
) -> Int {
  tiersUsed.second += 1
  precondition(Room.medium.bytes <= 2000 * 8)
  var memory = InlineArray<2000, UInt64>(uninitialized: ())
  return unsafe withUnsafeMutablePointer(to: &memory) { pointer in
    var writer = unsafe StreamWriter(operations: operations, count: count, room: .medium, memory: UnsafeMutableRawPointer(pointer))
    if writer.run() { return finish(writer, output, capacity) }
    if writer.overflow { return unsafe streamWithMostRoom(operations, count, output, capacity) }
    return failure(writer)
  }
}

@available(SwiftStdlib 6.4, *)
@inline(never)
private func streamWithMostRoom(
  _ operations: UnsafePointer<UInt>, _ count: Int, _ output: UnsafeMutablePointer<CChar>?, _ capacity: Int
) -> Int {
  tiersUsed.third += 1
  precondition(Room.large.bytes <= 13800 * 8)
  var memory = InlineArray<13800, UInt64>(uninitialized: ())
  return unsafe withUnsafeMutablePointer(to: &memory) { pointer in
    var writer = unsafe StreamWriter(operations: operations, count: count, room: .large, memory: UnsafeMutableRawPointer(pointer))
    if writer.run() { return finish(writer, output, capacity) }
    return failure(writer)
  }
}

/// Makes the mangled name of the type that the operations say, as they are read.  It returns how long the name is, which
/// can be more than the room, and -1 if the operations say something that it doesn't write or it has no room for, which
/// is left to the remangler.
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
  precondition(Room.small.bytes <= 450 * 8)
  var memory = InlineArray<450, UInt64>(uninitialized: ())
  return unsafe withUnsafeMutablePointer(to: &memory) { pointer in
    var writer = unsafe StreamWriter(operations: operations, count: count, room: .small, memory: UnsafeMutableRawPointer(pointer))
    if writer.run() { return finish(writer, output, capacity) }
    if writer.overflow { return unsafe streamWithMoreRoom(operations, count, output, capacity) }
    return failure(writer)
  }
}
