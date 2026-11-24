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

// Reads the mangled name that an extension has of the type that it extends, for the code that makes the mangled name of a
// type that is declared in the extension.  It reads the name with the generated demangler, and what it makes is a
// description of the type: the contexts that it is in, from the outermost, and for each the generic parameters that are
// its arguments, which the extension has as the arguments of the types that it extends and which the mangled name of a
// type in the extension keeps as they are.  It is built only if `SWIFT_STDLIB_USE_GENERATED_DEMANGLER` is on.

/// Finds the descriptor of the type or protocol of a standard library type, which the letter of its mangling says.
@_silgen_name("_swift_rt_getStandardDescriptor")
private func getStandardDescriptor(_ letter: UInt8, _ result: inout UInt) -> Int

/// Finds the descriptor that a symbolic reference refers to, which is what is pointed to if `indirect`.
@_silgen_name("_swift_rt_resolveContextRef")
private func resolveContext(_ target: UInt, _ indirect: Bool, _ result: inout UInt) -> Int

/// What a context of the type is
@available(SwiftStdlib 6.4, *)
private enum LevelKind: UInt8, BitwiseCopyable {
  /// A module, which has a name
  case module = 0
  /// A type that is a descriptor, which has the contexts that it is in
  case descriptor
  /// A type that is found by its name, in the context before it
  case nominal
  /// A generic parameter, which is an argument of a type
  case parameter
}

/// One of the contexts, which is what a value of the builder is the number of.
@available(SwiftStdlib 6.4, *)
private struct Level: BitwiseCopyable {
  var parent: Int8 = -1
  var kind: LevelKind = .module
  /// For a type that has a name: 0 for a class, 1 for an enumeration, 2 for a structure and 3 for another
  var nominalKind: UInt8 = 0
  /// Which of the generic parameters are its arguments
  var argumentStart: UInt8 = 0
  var argumentCount: UInt8 = 0
  /// For a type that is in other types and has arguments for each of them: how many arguments each has, from the outermost
  var groupCount: UInt8 = 0
  var group0: UInt8 = 0
  var group1: UInt8 = 0
  var group2: UInt8 = 0
  var group3: UInt8 = 0
  /// The descriptor of a type that has one, or where the bytes of the name are
  var value: UInt = 0
  var length: Int32 = 0
  /// For a generic parameter: its depth and its index
  var depth: UInt32 = 0
  var index: UInt32 = 0
}

/// What the builder makes of a name, as the description that the walker reads: the number of contexts, and then for each,
/// from the outermost, its kind, what kind of type it is, the descriptor or where its name is, how long that is, how many
/// arguments it has, how many groups they are in (none if they are all of the type) and how many each group has, and the
/// depth and index of each argument.
@available(SwiftStdlib 6.4, *)
private struct ExtendedContextBuilder: _Demangler.SimpleTypeBuilder {
  typealias Value = Int8
  typealias Address = UInt

  private var levels = InlineArray<8, Level>(repeating: Level())
  private var levelCount = 0
  private var arguments = InlineArray<16, (depth: UInt32, index: UInt32)>(repeating: (0, 0))
  private var argumentCount = 0
  /// Where the bytes of the names are kept, which is the room that the caller gave
  private let names: UnsafeMutablePointer<UInt8>
  private let nameCapacity: Int
  private var nameCount = 0

  init(names: UnsafeMutablePointer<UInt8>, capacity: Int) {
    unsafe self.names = names
    self.nameCapacity = capacity
  }

  func other() -> Int8? { return nil }

  mutating func isOpaqueReference(address: UInt, indirect: Bool) -> Bool { return false }

  /// Keeps a context, and says its number.
  private mutating func add(_ level: Level) -> Int8? {
    guard levelCount < 8 else { return nil }
    levels[levelCount] = level
    levelCount += 1
    return Int8(levelCount - 1)
  }

  /// Keeps the bytes of a name, and says where.
  private mutating func keep(_ name: Span<UInt8>) -> (start: Int, length: Int)? {
    let length = name.count
    guard length > 0, nameCount + length <= nameCapacity else { return nil }
    let start = nameCount
    for index in 0..<length { unsafe names[start + index] = name[index] }
    nameCount += length
    return (start, length)
  }

  mutating func module(name: borrowing _Demangler.Name) -> Int8? {
    guard let place = keep(name.span) else { return nil }
    var level = Level()
    level.kind = .module
    level.value = UInt(place.start)
    level.length = Int32(place.length)
    return add(level)
  }

  /// A type that is found by its name in a context
  mutating func nominal(kind: _Demangler.NominalKind, parent: Int8, name: borrowing _Demangler.DeclName) -> Int8? {
    guard parent >= 0, Int(parent) < levelCount else { return nil }
    switch name {
      case .plain(let name):
        guard let place = keep(name.span) else { return nil }
        var level = Level()
        level.parent = parent
        level.kind = .nominal
        switch kind {
          case .class: level.nominalKind = 0
          case .enum: level.nominalKind = 1
          case .structure: level.nominalKind = 2
          case .other: level.nominalKind = 3
        }
        level.value = UInt(place.start)
        level.length = Int32(place.length)
        return add(level)
      default:
        return nil
    }
  }

  /// The type that a symbolic reference is to
  mutating func nominalFromDescriptor(address: UInt, indirect: Bool) -> Int8? {
    var result: UInt = 0
    guard unsafe resolveContext(address, indirect, &result) == 0, result != 0 else { return nil }
    var level = Level()
    level.kind = .descriptor
    level.value = result
    return add(level)
  }

  /// A type of the standard library, which has the letter that its mangling has
  mutating func knownType(_ kind: _Demangler.KnownTypeKind) -> Int8? {
    let letter: Unicode.Scalar
    switch kind {
      case .array: letter = "a"
      case .bool: letter = "b"
      case .dictionary: letter = "D"
      case .double: letter = "d"
      case .float: letter = "f"
      case .set: letter = "h"
      case .defaultIndices: letter = "I"
      case .int: letter = "i"
      case .character: letter = "J"
      case .closedRange: letter = "N"
      case .range: letter = "n"
      case .objectIdentifier: letter = "O"
      case .unsafePointer: letter = "P"
      case .unsafeMutablePointer: letter = "p"
      case .unsafeBufferPointer: letter = "R"
      case .unsafeMutableBufferPointer: letter = "r"
      case .string: letter = "S"
      case .substring: letter = "s"
      case .uInt: letter = "u"
      case .unsafeRawPointer: letter = "V"
      case .unsafeMutableRawPointer: letter = "v"
      case .unsafeRawBufferPointer: letter = "W"
      case .unsafeMutableRawBufferPointer: letter = "w"
      case .optional: letter = "q"
      default: return nil
    }
    var result: UInt = 0
    guard unsafe getStandardDescriptor(UInt8(ascii: letter), &result) == 0 else { return nil }
    var level = Level()
    level.kind = .descriptor
    level.value = result
    return add(level)
  }

  /// A type with arguments, which have to be generic parameters: they are kept with the type
  mutating func boundGeneric(base: Int8, arguments list: borrowing _Demangler.List<Int8>) -> Int8? {
    guard base >= 0, Int(base) < levelCount, levels[Int(base)].argumentCount == 0 else { return nil }
    let start = argumentCount
    for index in 0..<list.count {
      let argument = list[index]
      guard argument >= 0, Int(argument) < levelCount, levels[Int(argument)].kind == .parameter,
        argumentCount < 16
      else { return nil }
      arguments[argumentCount] = (levels[Int(argument)].depth, levels[Int(argument)].index)
      argumentCount += 1
    }
    levels[Int(base)].argumentStart = UInt8(start)
    levels[Int(base)].argumentCount = UInt8(argumentCount - start)
    return base
  }

  /// A type that is in other types, with the arguments of each, which have to be generic parameters
  mutating func nestedBoundGeneric(base: Int8, arguments generic: borrowing _Demangler.GenericArguments<Int8>) -> Int8? {
    guard generic.levels.count >= 1, generic.levels.count <= 4 else { return nil }
    var counts: [Int] = []
    var total = 0
    for index in 0..<generic.levels.count {
      counts.append(generic.levels[index])
      total += generic.levels[index]
    }
    guard total == generic.arguments.count, generic.conformances.count == 0,
      boundGeneric(base: base, arguments: generic.arguments) != nil
    else { return nil }
    levels[Int(base)].groupCount = UInt8(counts.count)
    levels[Int(base)].group0 = UInt8(truncatingIfNeeded: counts[0])
    if counts.count > 1 { levels[Int(base)].group1 = UInt8(truncatingIfNeeded: counts[1]) }
    if counts.count > 2 { levels[Int(base)].group2 = UInt8(truncatingIfNeeded: counts[2]) }
    if counts.count > 3 { levels[Int(base)].group3 = UInt8(truncatingIfNeeded: counts[3]) }
    return base
  }

  mutating func genericParameter(depth: Int, index: Int) -> Int8? {
    guard depth >= 0, index >= 0, depth <= Int(UInt32.max), index <= Int(UInt32.max) else { return nil }
    var level = Level()
    level.kind = .parameter
    level.depth = UInt32(depth)
    level.index = UInt32(index)
    return add(level)
  }

  mutating func genericParameter(_ parameter: _Demangler.GenericParamIndex) -> Int8? {
    return genericParameter(depth: parameter.depth, index: parameter.index)
  }

  /// Writes the description of the type that `last` is the number of, with the contexts from the outermost, into `words`,
  /// which has room for `capacity` of them, and says how many it wrote.
  func describe(_ last: Int8, into words: UnsafeMutablePointer<UInt>, capacity: Int) -> Int? {
    guard last >= 0, Int(last) < levelCount, levels[Int(last)].kind != .parameter else { return nil }
    // The contexts, from the type to the outermost
    var chain: [Int] = []
    var at = Int(last)
    while true {
      chain.append(at)
      let parent = Int(levels[at].parent)
      if parent < 0 { break }
      guard chain.count < 8, parent < levelCount else { return nil }
      at = parent
    }
    var count = 1
    guard capacity >= 1 else { return nil }
    unsafe words[0] = UInt(chain.count)
    for position in chain.reversed() {
      let level = levels[position]
      guard count + 9 + 2 * Int(level.argumentCount) <= capacity else { return nil }
      unsafe words[count] = UInt(level.kind.rawValue)
      unsafe words[count + 1] = UInt(level.nominalKind)
      unsafe words[count + 2] = level.value
      unsafe words[count + 3] = UInt(level.length)
      unsafe words[count + 4] = UInt(level.argumentCount)
      unsafe words[count + 5] = UInt(level.groupCount)
      unsafe words[count + 6] = UInt(level.group0)
      unsafe words[count + 7] = UInt(level.group1)
      unsafe words[count + 8] = UInt(level.group2) | (UInt(level.group3) << 8)
      count += 9
      for argument in Int(level.argumentStart)..<Int(level.argumentStart) + Int(level.argumentCount) {
        unsafe words[count] = UInt(arguments[argument].depth)
        unsafe words[count + 1] = UInt(arguments[argument].index)
        count += 2
      }
    }
    return count
  }
}

/// Reads the mangled name of the type that an extension extends, which is at `name` and has symbolic references that
/// are relative to it, and writes a description of the type into `words`, which has room for `wordCapacity` words, with
/// the bytes of the names that it has in `bytes`, which has room for `byteCapacity`.  Returns how many words it wrote, or
/// -1 if the name isn't of a type that it knows.  It has the Swift calling convention, and `Demangle.cpp` declares it with
/// `SWIFT_CC(swift)`.
@available(SwiftStdlib 6.4, *)
@_silgen_name("_swift_generatedExtendedContext")
@usableFromInline
internal func _swift_generatedExtendedContext(
  _ name: UnsafePointer<UInt8>?,
  _ length: Int,
  _ words: UnsafeMutablePointer<UInt>?,
  _ wordCapacity: Int,
  _ bytes: UnsafeMutablePointer<UInt8>?,
  _ byteCapacity: Int
) -> Int {
  guard length > 0, let name = unsafe name, let words = unsafe words, let bytes = unsafe bytes else { return -1 }
  let input = unsafe UnsafeBufferPointer(start: name, count: length)
  var builder = unsafe ExtendedContextBuilder(names: bytes, capacity: byteCapacity)
  do throws(_Demangler.DemangleError) {
    let value = unsafe try _Demangler.demangleType(
      input.span, at: UInt(bitPattern: name), memory: _Demangler.LocalMemory(), builder: &builder)
    return unsafe builder.describe(value, into: words, capacity: wordCapacity) ?? -1
  } catch {
    return -1
  }
}
