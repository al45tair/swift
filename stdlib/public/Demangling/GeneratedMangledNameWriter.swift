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

// The entry that the C++ runtime calls to make the mangled name of a type from what it builds
// out of metadata, with the writer that is generated from the grammar of the mangling.  What the
// runtime has is a list of operations, which this makes into the tree that the writer writes the
// name from; an operation takes the values that were made before it from a stack, and
// makes one.  It is built only if `SWIFT_STDLIB_USE_GENERATED_DEMANGLER` is on.

/// The operations, with the words that follow each in the list.  A name is a pointer and a length.
private enum Operation: UInt {
  /// A module: its name
  case module = 0
  /// A type that is declared: a kind, how its name is written, and the name (and the other name that
  /// a related entity has); the context that it is in is the value before it
  case nominal = 1
  /// A protocol: how its name is written, and the name; the context is the value before it
  case `protocol` = 2
  /// An extension: the context that is extended is the value before the module
  case `extension` = 3
  /// A generic type: how many arguments, which are the values before it, after the type
  case bound = 4
  /// A type in a type that has arguments: how many levels, how many arguments each has, and the
  /// arguments, after the type
  case nested = 5
  /// A tuple: how many elements, and for each its label (a name, or null) and whether it is variadic
  case tuple = 6
  case metatype = 7
  case existentialMetatype = 8
  /// A composition of protocols: how many, and a kind: 0 for just them, 1 for `AnyObject` too and 2 for
  /// a superclass, which is the value after them
  case composition = 9
  /// A type alias: how its name is written, and the name; the context is the value before it
  case typeAlias = 10
}

@available(SwiftStdlib 6.4, *)
private struct Decoder {
  let words: UnsafeBufferPointer<UInt>
  var position = 0
  var nodes: [_Demangler.WriterNode] = []
  var stack: [Int] = []

  init(_ words: UnsafeBufferPointer<UInt>) { unsafe self.words = words }

  mutating func next() -> UInt? {
    guard position < words.count else { return nil }
    defer { position += 1 }
    return unsafe words[position]
  }

  /// A name, which is a pointer and a length
  mutating func readName() -> String? {
    guard let pointer = next(), let length = next() else { return nil }
    if pointer == 0 { return "" }
    let bytes = unsafe UnsafeBufferPointer(
      start: UnsafePointer<UInt8>(bitPattern: pointer), count: Int(length))
    return unsafe String(decoding: bytes, as: UTF8.self)
  }

  mutating func make(_ method: _Demangler.WriterMethod, _ arguments: [_Demangler.WriterValue]) {
    nodes.append(_Demangler.WriterNode(method: method, arguments: arguments))
    stack.append(nodes.count - 1)
  }

  mutating func pop() -> Int? { return stack.popLast() }

  mutating func popMany(_ count: Int) -> [Int]? {
    guard count >= 0, stack.count >= count else { return nil }
    let items = Array(stack[(stack.count - count)...])
    stack.removeLast(count)
    return items
  }

  func declaration(_ kind: UInt, name: String, other: String?) -> _Demangler.WriterValue {
    if let other { return .data(.related, [.name(name), .name(other)]) }
    return .data(.plain, [.name(name)])
  }

  /// The tree, or nil if the operations aren't well formed
  mutating func decode() -> Int? {
    while let code = next() {
      guard let operation = Operation(rawValue: code) else { return nil }
      switch operation {
        case .module:
          guard let name = readName() else { return nil }
          make(.module, [.name(name)])
        case .nominal:
          guard let kind = next(), let style = next(), let name = readName(), let parent = pop() else { return nil }
          var other: String? = nil
          if style == 1 { other = readName() }
          let kinds: [_Demangler.WriterTag] = [.class, .enum, .structure, .other]
          guard Int(kind) < kinds.count else { return nil }
          make(.nominal, [.caseName(kinds[Int(kind)]), .value(parent), declaration(kind, name: name, other: other)])
        case .protocol:
          guard let style = next(), let name = readName(), let parent = pop() else { return nil }
          var other: String? = nil
          if style == 1 { other = readName() }
          make(.protocol, [.value(parent), declaration(0, name: name, other: other)])
        case .typeAlias:
          guard let style = next(), let name = readName(), let parent = pop() else { return nil }
          var other: String? = nil
          if style == 1 { other = readName() }
          make(.typeAlias, [.value(parent), declaration(0, name: name, other: other)])
        case .extension:
          guard let module = pop(), let extended = pop() else { return nil }
          make(.extensionContext, [.value(extended), .value(module)])
        case .bound:
          guard let count = next(), let arguments = popMany(Int(count)), let base = pop() else { return nil }
          make(.boundGeneric, [.value(base), .list(arguments.map { .value($0) })])
        case .nested:
          guard let levelCount = next() else { return nil }
          var counts: [Int] = []
          for _ in 0..<Int(levelCount) {
            guard let count = next() else { return nil }
            counts.append(Int(count))
          }
          let total = counts.reduce(0, +)
          guard let arguments = popMany(total), let base = pop() else { return nil }
          make(.nestedBoundGeneric, [
            .value(base),
            .data(.genericArguments, [
              .list(arguments.map { .value($0) }), .list(counts.map { .integer($0) }), .list([]),
            ]),
          ])
        case .tuple:
          guard let count = next() else { return nil }
          var labels: [(String?, Bool)] = []
          for _ in 0..<Int(count) {
            guard let pointer = next(), let length = next(), let variadic = next() else { return nil }
            var label: String? = nil
            if pointer != 0 {
              let bytes = unsafe UnsafeBufferPointer(
                start: UnsafePointer<UInt8>(bitPattern: pointer), count: Int(length))
              label = unsafe String(decoding: bytes, as: UTF8.self)
            }
            labels.append((label, variadic != 0))
          }
          guard let elements = popMany(Int(count)) else { return nil }
          var parameters: [_Demangler.WriterValue] = []
          for (element, (label, variadic)) in zip(elements, labels) {
            // type, noDerivative, convention, isolated, sending, compileTimeLiteral, compileTimeConstant, label, variadic
            parameters.append(.data(.parameter, [
              .value(element), .optional(nil), .optional(nil), .optional(nil), .optional(nil), .optional(nil),
              .optional(nil), .optional(label.map { .name($0) }), .optional(variadic ? .boolean(true) : nil),
            ]))
          }
          make(.tuple, [.list(parameters)])
        case .metatype:
          guard let instance = pop() else { return nil }
          make(.metatype, [.value(instance)])
        case .existentialMetatype:
          guard let instance = pop() else { return nil }
          make(.existentialMetatype, [.value(instance)])
        case .composition:
          guard let count = next(), let kind = next() else { return nil }
          var superclass: Int? = nil
          if kind == 2 { superclass = pop() }
          guard let protocols = popMany(Int(count)) else { return nil }
          var arguments: [_Demangler.WriterValue] = [.list(protocols.map { .value($0) })]
          if kind == 1 { arguments.append(.boolean(true)) }
          if let superclass { arguments.append(.value(superclass)) }
          make(.protocolComposition, arguments)
      }
    }
    return stack.count == 1 ? stack[0] : nil
  }
}

/// Makes the mangled name of the type that the operations say, with the writer that is generated from
/// the grammar, into `output`, which has room for `capacity` bytes, and says how long the name is,
/// which can be more than the room.  It has the Swift calling convention, and `Demangle.cpp`
/// declares it with `SWIFT_CC(swift)`.
///
/// - Returns: How long the name is, and -1 if the operations aren't well formed, or say what the
///   writer can't write yet.
@available(SwiftStdlib 6.4, *)
@_silgen_name("_swift_generatedWriteMangledName")
@usableFromInline
internal func _swift_generatedWriteMangledName(
  _ operations: UnsafePointer<UInt>?,
  _ count: Int,
  _ output: UnsafeMutablePointer<CChar>?,
  _ capacity: Int
) -> Int {
  guard let operations = unsafe operations, count > 0 else { return -1 }
  var decoder = unsafe Decoder(UnsafeBufferPointer(start: operations, count: count))
  guard let root = decoder.decode() else { return -1 }
  var writer = _Demangler.TypeWriter(nodes: decoder.nodes, table: writerTable)
  guard let name = writer.write(root) else { return -1 }
  if let output = unsafe output {
    let room = min(capacity, name.count)
    for index in 0..<room { unsafe output[index] = CChar(bitPattern: name[index]) }
  }
  return name.count
}
