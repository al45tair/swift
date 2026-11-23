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
  /// A function type: its flags, how many parameters, and the flags of each; the types of the
  /// parameters are the values before it, and then the result, the type that it throws if it is
  /// typed, and the global actor if it has one
  case function = 11
  /// A pack: how many elements, which are the values before it
  case pack = 12
  case integer = 13
  case negativeInteger = 14
  /// A builtin type: which, and how many bits if it is an integer or a float
  case builtin = 15
  /// A vector of the builtin type before it: how many
  case builtinVector = 16
  /// A generic parameter: its depth and its index
  case genericParameter = 17
  /// A type that is a member of the type before it: if it is in a protocol, which is the value
  /// before it, and its name
  case dependentMember = 18
  /// A protocol composition with requirements that two types are the same: how many, which are
  /// the values before it, in pairs, after the composition
  case constrainedExistential = 19
  /// The places where a writer that works as the operations come writes `y` and `_`, which this has no use for
  case boundBegin = 20
  case tupleSeparator = 21
  /// The result of a function that is `()`, which has the text `y`, and the parts of a function in the order of its text
  case emptyResult = 22
  case parameterModifiers = 23
  case paramsEnd = 24
  case functionAttributes1 = 25
  case functionAttributes2 = 26
}

/// What a builtin type is, for `Operation.builtin`
private enum BuiltinOperand: UInt {
  case integer = 0, float, rawPointer, nativeObject, bridgeObject, unsafeValueBuffer
  case defaultActorStorage, nonDefaultDistributedActorStorage, executor, word, unknownObject
  case intLiteral
}

@available(SwiftStdlib 6.4, *)
private struct Decoder {
  let words: UnsafeBufferPointer<UInt>
  var position = 0
  var nodes: [_Demangler.WriterNode] = []
  var stack: [Int] = []

  /// Reads the operations in `words`
  init(_ words: UnsafeBufferPointer<UInt>) { unsafe self.words = words }

  /// The next word, or nil at the end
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
    // A name that isn't UTF-8 is one that the remangler doesn't write either
    return unsafe String(validating: bytes, as: UTF8.self)
  }

  /// Adds a node for `method` with `arguments` and pushes it on the stack
  mutating func make(_ method: _Demangler.WriterMethod, _ arguments: [_Demangler.WriterValue]) {
    nodes.append(_Demangler.WriterNode(method: method, arguments: arguments))
    stack.append(nodes.count - 1)
  }

  /// Removes the top of the stack and returns it, or nil if it is empty
  mutating func pop() -> Int? { return stack.popLast() }

  /// Removes the top `count` of the stack and returns them in order, or nil if there aren't that many
  mutating func popMany(_ count: Int) -> [Int]? {
    guard count >= 0, stack.count >= count else { return nil }
    let items = Array(stack[(stack.count - count)...])
    stack.removeLast(count)
    return items
  }

  /// The value for a declared name: a related entity if `other` is given, otherwise a plain name.
  /// `kind` isn't used.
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
          if style & 1 != 0 { other = readName() }
          let kinds: [_Demangler.WriterTag] = [.class, .enum, .structure, .other]
          guard Int(kind) < kinds.count else { return nil }
          make(.nominal, [.caseName(kinds[Int(kind)]), .value(parent), declaration(0, name: name, other: other)])
        case .protocol:
          guard let style = next(), let name = readName(), let parent = pop() else { return nil }
          var other: String? = nil
          if style & 1 != 0 { other = readName() }
          make(style & 2 != 0 ? .protocolType : .protocol, [.value(parent), declaration(0, name: name, other: other)])
        case .typeAlias:
          guard let style = next(), let name = readName(), let parent = pop() else { return nil }
          var other: String? = nil
          if style & 1 != 0 { other = readName() }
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
              guard let valid = unsafe String(validating: bytes, as: UTF8.self) else { return nil }
              label = valid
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
        case .function:
          guard let flags = next(), let count = next() else { return nil }
          var parameterFlags: [UInt] = []
          for _ in 0..<Int(count) {
            guard let bits = next() else { return nil }
            parameterFlags.append(bits)
          }
          // bits 0-2 the kind, 3 async, 4 sendable, 5 sending result, 6-7 throws (untyped, typed),
          // 8-10 differentiable (forward, reverse, normal, linear), 11-12 isolation (any, nonsending, actor)
          let isolation = (flags >> 11) & 3
          let throwsKind = (flags >> 6) & 3
          var actor: Int? = nil
          if isolation == 3 { guard let found = pop() else { return nil }; actor = found }
          var thrown: Int? = nil
          if throwsKind == 2 { guard let found = pop() else { return nil }; thrown = found }
          guard let types = popMany(Int(count)), let result = pop() else { return nil }
          var parameters: [_Demangler.WriterValue] = []
          for (type, bits) in zip(types, parameterFlags) {
            let convention: _Demangler.WriterTag? = [nil, .inout, .shared, .owned][Int((bits >> 1) & 3)]
            // type, noDerivative, convention, isolated, sending, compileTimeLiteral, compileTimeConstant, label, variadic
            parameters.append(.data(.parameter, [
              .value(type), .optional(bits & 1 != 0 ? .boolean(true) : nil),
              .optional(convention.map { .caseName($0) }),
              .optional(bits & 8 != 0 ? .boolean(true) : nil), .optional(bits & 16 != 0 ? .boolean(true) : nil),
              .optional(nil), .optional(nil), .optional(nil), .optional(bits & 32 != 0 ? .boolean(true) : nil),
            ]))
          }
          var throwsValue: _Demangler.WriterValue? = nil
          if throwsKind == 1 { throwsValue = .caseName(.untyped) }
          if let thrown { throwsValue = .data(.typed, [.value(thrown)]) }
          let differentiable: _Demangler.WriterTag? = [nil, .forward, .reverse, .normal, .linear][Int(min((flags >> 8) & 7, 4))]
          var isolationValue: _Demangler.WriterValue? = nil
          if isolation == 1 { isolationValue = .caseName(.any) }
          if isolation == 2 { isolationValue = .caseName(.nonsending) }
          if let actor { isolationValue = .data(.globalActor, [.value(actor)]) }
          let signature: _Demangler.WriterValue = .data(.signature, [
            .value(result), .optional(nil), .list(parameters),
            .data(.attributes, [
              .optional(flags & 8 != 0 ? .boolean(true) : nil), .optional(flags & 16 != 0 ? .boolean(true) : nil),
              .optional(throwsValue), .optional(differentiable.map { .caseName($0) }),
              .optional(isolationValue), .optional(flags & 32 != 0 ? .boolean(true) : nil),
            ]),
          ])
          switch flags & 7 {
            case 0: make(.function, [signature])
            case 1: make(.specialFunction, [signature, .caseName(.noEscape)])
            case 2: make(.specialFunction, [signature, .caseName(.block)])
            case 3: make(.specialFunction, [signature, .caseName(.c)])
            case 4: make(.specialFunction, [signature, .caseName(.thin)])
            case 5: make(.specialFunction, [signature, .caseName(.calledOnce)])
            case 6: make(.specialFunction, [signature, .caseName(.calledAtMostOnce)])
            default: return nil
          }
        case .pack:
          guard let count = next(), let elements = popMany(Int(count)) else { return nil }
          make(.pack, [.list(elements.map { .value($0) })])
        case .integer:
          guard let value = next() else { return nil }
          make(.integerType, [.integer(Int(bitPattern: value))])
        case .negativeInteger:
          guard let value = next() else { return nil }
          make(.negativeIntegerType, [.integer(Int(bitPattern: value))])
        case .builtin:
          guard let code = next(), let number = next(), let kind = BuiltinOperand(rawValue: code) else { return nil }
          switch kind {
            case .integer: make(.builtinInteger, [.integer(Int(number))])
            case .float: make(.builtinFloat, [.integer(Int(number))])
            case .rawPointer: make(.builtin, [.caseName(.rawPointer)])
            case .nativeObject: make(.builtin, [.caseName(.nativeObject)])
            case .bridgeObject: make(.builtin, [.caseName(.bridgeObject)])
            case .unsafeValueBuffer: make(.builtin, [.caseName(.unsafeValueBuffer)])
            case .defaultActorStorage: make(.builtin, [.caseName(.defaultActorStorage)])
            case .nonDefaultDistributedActorStorage: make(.builtin, [.caseName(.nonDefaultDistributedActorStorage)])
            case .executor: make(.builtin, [.caseName(.executor)])
            case .word: make(.builtin, [.caseName(.word)])
            case .unknownObject: make(.builtin, [.caseName(.unknownObject)])
            case .intLiteral: make(.builtin, [.caseName(.intLiteral)])
          }
        case .builtinVector:
          guard let count = next(), let element = pop() else { return nil }
          make(.builtinVector, [.value(element), .integer(Int(count))])
        case .genericParameter:
          guard let depth = next(), let index = next() else { return nil }
          make(.genericParameter, [.data(.genericParamIndex, [.integer(Int(bitPattern: depth)), .integer(Int(bitPattern: index))])])
        case .dependentMember:
          guard let inProtocol = next(), let name = readName() else { return nil }
          var member: _Demangler.WriterValue = .data(.plain, [.name(name)])
          if inProtocol != 0 {
            guard let proto = pop() else { return nil }
            member = .data(.inProtocol, [.name(name), .value(proto)])
          }
          guard let base = pop() else { return nil }
          make(.dependentMember, [.value(base), member])
        case .boundBegin, .tupleSeparator:
          break
        case .emptyResult:
          make(.tuple, [.list([])])
        case .parameterModifiers, .functionAttributes1, .functionAttributes2:
          guard next() != nil else { return nil }
        case .paramsEnd:
          guard next() != nil, next() != nil else { return nil }
        case .constrainedExistential:
          guard let count = next(), let pairs = popMany(Int(count) * 2), let base = pop() else { return nil }
          var requirements: [_Demangler.WriterValue] = []
          for index in stride(from: 0, to: pairs.count, by: 2) {
            requirements.append(.data(.sameType, [.value(pairs[index]), .value(pairs[index + 1])]))
          }
          make(.constrainedExistential, [.value(base), .list(requirements)])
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
