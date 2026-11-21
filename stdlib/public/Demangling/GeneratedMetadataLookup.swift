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

// Finds the metadata of a type from its mangled name with the type demangler that
// is generated from the grammar of the mangling, in `Generated`, which calls a
// builder in place of making a tree of nodes.  It is built if
// `SWIFT_STDLIB_USE_GENERATED_METADATA_LOOKUP` is on, and the C++ runtime calls it
// from `swift_getTypeByMangledName`, and does what it did before for a name
// that this can't do.

import Builtin

/// A pointer to the metadata of a type.  Nothing here reads what it points to: it is
/// passed to the runtime, which made it, and given back as the result.
@unsafe
private struct MetadataPointer: BitwiseCopyable {
  let rawValue: UnsafeRawPointer

  init(_ rawValue: UnsafeRawPointer) {
    unsafe self.rawValue = rawValue
  }

  /// The metadata of a type that the standard library has
  init(of type: Any.Type) {
    unsafe self.rawValue = unsafeBitCast(type, to: UnsafeRawPointer.self)
  }
}

/// A reference to a protocol, which is what the runtime calls a `ProtocolDescriptorRef`: the address of the
/// descriptor of a Swift protocol, which is only passed on
@unsafe
private struct ProtocolPointer: BitwiseCopyable {
  let rawValue: UnsafeRawPointer

  init(_ rawValue: UnsafeRawPointer) {
    unsafe self.rawValue = rawValue
  }
}

/// What the builder makes: a type, or a protocol, which is a type if it is wanted as one, or
/// what isn't one yet, which is the descriptor of a generic type that has no arguments, an
/// integer, which is the argument of a generic parameter that has a value, or the
/// substitution of a generic parameter, which is metadata, an integer, or a pack
@unsafe
private struct BuiltValue: BitwiseCopyable {
  enum Kind: UInt8 {
    case type
    case `protocol`
    case descriptor
    case integer
    case parameter
    case pack
    case expansion
    case deferred
    case context
    case shape
    case nonUniqueShape
    case opaqueDescriptor
  }

  let word: UInt
  let kind: Kind

  /// Whether it is the type of a parameter that is an autoclosure, which the parameter says
  var isAutoclosure = false

  /// Whether the address of an opaque descriptor is of a pointer to it
  var isIndirect = false

  init(_ type: MetadataPointer) {
    unsafe self.word = UInt(bitPattern: type.rawValue)
    self.kind = .type
  }

  init(_ protocolReference: ProtocolPointer) {
    unsafe self.word = UInt(bitPattern: protocolReference.rawValue)
    self.kind = .protocol
  }

  init(descriptor: UInt) {
    self.word = descriptor
    self.kind = .descriptor
  }

  init(integer: Int) {
    self.word = UInt(bitPattern: integer)
    self.kind = .integer
  }

  init(parameter: UInt) {
    self.word = parameter
    self.kind = .parameter
  }

  /// The shape of an extended existential type, or the descriptor of an opaque type, which are at an
  /// address
  init(shape address: UInt, unique: Bool) {
    self.word = address
    self.kind = unique ? .shape : .nonUniqueShape
  }

  init(opaqueDescriptor address: UInt, indirect: Bool) {
    self.word = address
    self.kind = .opaqueDescriptor
    self.isIndirect = indirect
  }

  /// A module, or a type or protocol that is found by its name, which is the index of a `Context`
  /// of the builder
  init(context: Int) {
    self.word = UInt(bitPattern: context)
    self.kind = .context
  }

  /// What can't be made until it is known which element of a pack it is for: the index of an
  /// `Operation` of the builder
  init(deferred: Int) {
    self.word = UInt(bitPattern: deferred)
    self.kind = .deferred
  }

  /// A pack of the metadata of types, or what a `repeat each` of a pack is, which is the elements of it
  init(pack: UInt, expansion: Bool) {
    self.word = pack
    self.kind = expansion ? .expansion : .pack
  }

  func autoclosure() -> BuiltValue {
    var value = self
    value.isAutoclosure = true
    return value
  }

  var protocolReference: ProtocolPointer? {
    guard kind == .protocol else { return nil }
    return unsafe UnsafeRawPointer(bitPattern: word).map { unsafe ProtocolPointer($0) }
  }

  /// The metadata that this is, if it is: a substitution has to have the bit that makes a pack,
  /// and a value, clear
  var metadata: MetadataPointer? {
    guard kind == .type || (kind == .parameter && word & 1 == 0) else { return nil }
    return unsafe UnsafeRawPointer(bitPattern: word).map { unsafe MetadataPointer($0) }
  }
}

// What the runtime has for the builder to call, in `MetadataLookup.cpp`.  Each makes the
// metadata, and puts it in `result`, and says with 0 that it did, and with -1 that the C++
// lookup has to look the name up.

/// Finds what a reference to a descriptor is: it returns 0 and the metadata if the type isn't
/// generic, 1 and the descriptor if it is, and -1 if it can't be made.
@_silgen_name("_swift_rt_getMetadataForDescriptorRef")
private func getMetadataForDescriptorRef(
  _ target: UInt, _ indirect: Bool, _ result: UnsafeMutablePointer<UInt>
) -> Int

/// A generic argument, in the layout that `_swift_rt_getBoundGeneric` reads: 0 for `kind` is
/// metadata, 1 is an integer, and 2 is the substitution of a generic parameter
private struct GenericArgument {
  var word: UInt
  var kind: UInt
}

@_silgen_name("_swift_rt_getBoundGeneric")
private func getBoundGeneric(
  _ descriptor: UInt, _ arguments: UnsafePointer<GenericArgument>?, _ count: Int,
  _ result: UnsafeMutablePointer<MetadataPointer?>
) -> Int

@_silgen_name("_swift_rt_getTypeDescriptor")
private func getTypeDescriptor(
  _ metadata: MetadataPointer, _ result: UnsafeMutablePointer<UInt>
) -> Int

@_silgen_name("_swift_rt_getDependentMember")
private func getDependentMember(
  _ base: MetadataPointer, _ protocolReference: ProtocolPointer,
  _ name: UnsafePointer<UInt8>?, _ length: Int, _ result: UnsafeMutablePointer<MetadataPointer?>
) -> Int

@_silgen_name("_swift_rt_getFunctionFull")
private func getFunctionFull(
  _ parameters: UnsafePointer<FunctionParameter>?, _ count: Int,
  _ function: UnsafePointer<FunctionDescription>, _ result: UnsafeMutablePointer<MetadataPointer?>
) -> Int

@_silgen_name("_swift_rt_getNominalByName")
private func getNominalByName(
  _ components: UnsafePointer<Component>?, _ count: Int,
  _ arguments: UnsafePointer<GenericArgument>?, _ result: UnsafeMutablePointer<MetadataPointer?>
) -> Int

@_silgen_name("_swift_rt_getProtocolByName")
private func getProtocolByName(
  _ components: UnsafePointer<Component>?, _ count: Int,
  _ result: UnsafeMutablePointer<ProtocolPointer?>
) -> Int

@_silgen_name("_swift_rt_getConcurrencyDescriptor")
private func getConcurrencyDescriptor(
  _ index: Int, _ result: UnsafeMutablePointer<UInt>
) -> Int

@_silgen_name("_swift_rt_isOpaqueDescriptorRef")
private func isOpaqueDescriptorRef(_ target: UInt, _ indirect: Bool) -> Bool

@_silgen_name("_swift_rt_getFixedArray")
private func getFixedArray(
  _ count: Int, _ element: MetadataPointer, _ result: UnsafeMutablePointer<UInt>
) -> Int

@_silgen_name("_swift_rt_getExtendedExistential")
private func getExtendedExistential(
  _ shape: UInt, _ unique: Bool, _ arguments: UnsafePointer<UInt>?, _ count: Int,
  _ result: UnsafeMutablePointer<UInt>
) -> Int

@_silgen_name("_swift_rt_getOpaque")
private func getOpaque(
  _ target: UInt, _ indirect: Bool, _ arguments: UnsafePointer<GenericArgument>?, _ count: Int,
  _ ordinal: UInt, _ result: UnsafeMutablePointer<UInt>
) -> Int

@_silgen_name("_swift_rt_getPack")
private func getPack(
  _ elements: UnsafePointer<UInt>?, _ count: Int, _ result: UnsafeMutablePointer<UInt>
) -> Int

@_silgen_name("_swift_rt_getPackElements")
private func getPackElements(
  _ pack: UInt, _ elements: UnsafeMutablePointer<UInt>?, _ capacity: Int
) -> Int

@_silgen_name("_swift_rt_substGenericParameter")
private func substGenericParameter(
  _ substitution: UnsafeRawPointer, _ depth: UInt32, _ index: UInt32,
  _ result: UnsafeMutablePointer<UInt>
) -> Int

@_silgen_name("_swift_rt_getProtocolFromRef")
private func getProtocolFromRef(
  _ target: UInt, _ indirect: Bool, _ result: UnsafeMutablePointer<ProtocolPointer?>
) -> Int

@_silgen_name("_swift_rt_getProtocolComposition")
private func getProtocolComposition(
  _ protocols: UnsafePointer<ProtocolPointer>?, _ count: Int, _ superclass: MetadataPointer?,
  _ classBound: Bool, _ result: UnsafeMutablePointer<MetadataPointer?>
) -> Int

@_silgen_name("_swift_rt_getFunction")
private func getFunction(
  _ parameters: UnsafePointer<MetadataPointer>?, _ count: Int, _ result: MetadataPointer,
  _ options: UInt32, _ resultPointer: UnsafeMutablePointer<MetadataPointer?>
) -> Int

@_silgen_name("_swift_rt_getMetatype")
private func getMetatype(
  _ instance: MetadataPointer, _ result: UnsafeMutablePointer<MetadataPointer?>
) -> Int

@_silgen_name("_swift_rt_getExistentialMetatype")
private func getExistentialMetatype(
  _ instance: MetadataPointer, _ result: UnsafeMutablePointer<MetadataPointer?>
) -> Int

/// A label of an element of a tuple, in the layout that `_swift_rt_getTuple` reads
private struct LabelReference {
  var start: UnsafePointer<UInt8>?
  var length: Int
}

@_silgen_name("_swift_rt_getTuple")
private func getTuple(
  _ elements: UnsafePointer<MetadataPointer>?, _ labels: UnsafePointer<LabelReference>?,
  _ count: Int, _ result: UnsafeMutablePointer<MetadataPointer?>
) -> Int

/// What `_swift_generatedGetTypeByMangledName` returns if it made the metadata
private let found = 0

/// What it returns if the C++ runtime has to look the name up because the builder doesn't make
/// something in it
private let unsupported = -1

/// What it returns if the C++ runtime has to look the name up because the demangler can't read it
private let unreadable = -2

/// A module, or a type or protocol in a module or in another type, that is found by its name
private struct Context {
  /// What the runtime's `GeneratedLookupComponent` has: 0 is a module, then 1 is a structure, 2 a
  /// class, 3 an enum, 4 another kind of type, 5 a protocol and 6 a type alias
  var kind: UInt
  var parent: Int
  var name: [UInt8]
}

/// A context in the layout that `_swift_rt_getNominalByName` reads
private struct Component {
  var kind: UInt
  var name: UnsafePointer<UInt8>?
  var length: Int
  var argumentCount: Int
}

/// What a function type is besides its parameters and result, which `_swift_rt_getFunctionFull` has the
/// bits of: `convention` is 0 for Swift, 1 for a block, 2 for thin and 3 for C, `differentiable` is
/// 0 for not and then forward, reverse, normal and linear, and the bits are 1 for throws, 2 async, 4
/// sendable, 8 escaping, 16 isolated(any), 32 nonisolated(nonsending), 64 sending result, 128 typed
/// throws, 256 called once and 512 called at most once
private struct FunctionShape {
  var convention: UInt32 = 0
  var differentiable: UInt32 = 0
  var bits: UInt32 = 0
  var globalActor: BuiltValue? = nil
  var thrownError: BuiltValue? = nil
}

private struct FunctionParameter {
  var type: UInt
  var flags: UInt
}

private struct FunctionDescription {
  var result: UInt
  var globalActor: UInt
  var thrownError: UInt
  var convention: UInt32
  var differentiable: UInt32
  var bits: UInt32
}

/// What the builder keeps of a type that has a pack that is substituted for a parameter in it, as
/// the pattern of a pack expansion is made once for each element of the pack, and the type is
/// only known to be the pattern when the expansion has been read.  Its operands can be other
/// operations.
private enum Operation {
  /// The pack, which is what the parameter is substituted by
  case parameter(UInt)
  case bound(descriptor: BuiltValue, arguments: [BuiltValue])
  case tuple(elements: [BuiltValue], labels: [[UInt8]?])
  case function(parameters: [BuiltValue], flags: [UInt], result: BuiltValue, shape: FunctionShape)
  case metatype(BuiltValue)
  case existentialMetatype(BuiltValue)
  case member(base: BuiltValue, name: [UInt8], protocolValue: BuiltValue)
  /// A type that is found by its name, and the arguments of each of the types that it is in, from the
  /// outermost
  case named(context: Int, groups: [[BuiltValue]])
}

/// Makes the metadata of a type from what the demangler reads.  A builder method that it doesn't
/// have returns `nil`, which makes the demangler stop, and the name be looked up by the C++
/// runtime.
@available(SwiftStdlib 6.4, *)
private struct MetadataBuilder: _Demangler.SimpleTypeBuilder {
  typealias Value = BuiltValue
  typealias Address = UInt

  /// The `SubstGenericParameterFn` that the lookup was given, or none
  let substitution: UnsafeRawPointer?

  /// How the type is held, which is the bits of `TypeReferenceOwnership` that the lookup gives
  /// back: 1 is weak, 2 is unowned and 4 is unmanaged
  var ownership: UInt8 = 0

  /// What isn't made yet because of a pack, which a `BuiltValue` of the kind `deferred` is the index of
  private var operations: [Operation] = []

  /// The modules and the types and protocols that are found by their names, which a `BuiltValue` of the
  /// kind `context` is the index of
  private var contexts: [Context] = []

  init(substitution: UnsafeRawPointer?) {
    unsafe self.substitution = substitution
  }

  private mutating func add(
    kind: UInt, parent: BuiltValue, name: borrowing _Demangler.DeclName
  ) -> BuiltValue? {
    guard parent.kind == .context else { return nil }
    switch name {
      case .plain(let name):
        var bytes: [UInt8] = []
        name.span.withUnsafeBufferPointer { buffer in bytes.append(contentsOf: buffer) }
        contexts.append(Context(kind: kind, parent: Int(parent.word), name: bytes))
        return BuiltValue(context: contexts.count - 1)
      default: return nil
    }
  }

  mutating func module(name: borrowing _Demangler.Name) -> BuiltValue? {
    var bytes: [UInt8] = []
    name.span.withUnsafeBufferPointer { buffer in bytes.append(contentsOf: buffer) }
    contexts.append(Context(kind: 0, parent: -1, name: bytes))
    return BuiltValue(context: contexts.count - 1)
  }

  mutating func nominal(
    kind: _Demangler.NominalKind, parent: BuiltValue, name: borrowing _Demangler.DeclName
  ) -> BuiltValue? {
    switch kind {
      case .structure: return add(kind: 1, parent: parent, name: name)
      case .class: return add(kind: 2, parent: parent, name: name)
      case .enum: return add(kind: 3, parent: parent, name: name)
      case .other: return add(kind: 4, parent: parent, name: name)
    }
  }

  mutating func protocolType(parent: BuiltValue, name: borrowing _Demangler.DeclName) -> BuiltValue? {
    return add(kind: 5, parent: parent, name: name)
  }

  mutating func typeAlias(parent: BuiltValue, name: borrowing _Demangler.DeclName) -> BuiltValue? {
    return add(kind: 6, parent: parent, name: name)
  }

  mutating func weakStorage(_ base: BuiltValue) -> BuiltValue? {
    ownership |= 1
    return base
  }

  mutating func unownedStorage(_ base: BuiltValue) -> BuiltValue? {
    ownership |= 2
    return base
  }

  mutating func unmanagedStorage(_ base: BuiltValue) -> BuiltValue? {
    ownership |= 4
    return base
  }

  /// The type that an associated type of a protocol is for a type
  private mutating func member(
    of base: BuiltValue, _ member: borrowing _Demangler.AssocTypeName<BuiltValue>
  ) -> BuiltValue? {
    switch member {
      case .plain: return nil
      case .inProtocol(let name, let protocolValue):
        var bytes: [UInt8] = []
        name.span.withUnsafeBufferPointer { buffer in bytes.append(contentsOf: buffer) }
        if base.kind == .deferred {
          return record(.member(base: base, name: bytes, protocolValue: protocolValue))
        }
        return makeMember(of: base, bytes, protocolValue)
    }
  }

  mutating func dependentMember(
    base: BuiltValue, member name: borrowing _Demangler.AssocTypeName<BuiltValue>
  ) -> BuiltValue? {
    return member(of: base, name)
  }

  mutating func dependentMemberChain(
    base: BuiltValue, members: borrowing _Demangler.List<_Demangler.AssocTypeName<BuiltValue>>
  ) -> BuiltValue? {
    var current = base
    var i = 0
    while i < members.count {
      guard let next = member(of: current, members[i]) else { return nil }
      current = next
      i += 1
    }
    return current
  }

  func other() -> BuiltValue? { return nil }

  /// The metadata of what a value is, which for a protocol is the existential type of it
  func type(of value: BuiltValue) -> MetadataPointer? {
    guard let value = evaluate(value, lane: nil) else { return nil }
    if let protocolReference = value.protocolReference {
      return composition(of: [protocolReference], superclass: nil, classBound: false)
    }
    return value.metadata
  }

  private mutating func record(_ operation: Operation) -> BuiltValue {
    operations.append(operation)
    return BuiltValue(deferred: operations.count - 1)
  }

  private func isDeferred(_ list: borrowing _Demangler.List<BuiltValue>) -> Bool {
    var i = 0
    while i < list.count {
      if list[i].kind == .deferred { return true }
      i += 1
    }
    return false
  }

  private func values(of list: borrowing _Demangler.List<BuiltValue>) -> [BuiltValue] {
    var values: [BuiltValue] = []
    var i = 0
    while i < list.count {
      values.append(list[i])
      i += 1
    }
    return values
  }

  /// What a value is for one element of the packs in it, which is `lane`, or for the packs
  /// themselves if there is none
  private func evaluate(_ value: BuiltValue, lane: Int?) -> BuiltValue? {
    if value.kind == .context { return resolve(context: Int(value.word)) }
    guard value.kind == .deferred else { return value }
    switch operations[Int(value.word)] {
      case .named(let context, let groups):
        var evaluated: [[BuiltValue]] = []
        for group in groups {
          guard let values = evaluate(all: group, lane: lane) else { return nil }
          evaluated.append(values)
        }
        return makeNamed(context, evaluated)
      case .parameter(let pack):
        guard let lane else { return BuiltValue(parameter: pack) }
        guard let elements = packElements(pack), lane < elements.count else { return nil }
        return BuiltValue(elements[lane])
      case .bound(let descriptor, let arguments):
        guard let evaluated = evaluate(all: arguments, lane: lane) else { return nil }
        return makeBound(descriptor, evaluated)
      case .tuple(let elements, let labels):
        guard let evaluated = evaluate(all: elements, lane: lane) else { return nil }
        return makeTuple(evaluated, labels)
      case .function(let parameters, let flags, let result, var shape):
        guard let evaluated = evaluate(all: parameters, lane: lane),
          let result = evaluate(result, lane: lane)
        else { return nil }
        if let globalActor = shape.globalActor {
          guard let evaluatedActor = evaluate(globalActor, lane: lane) else { return nil }
          shape.globalActor = evaluatedActor
        }
        if let thrownError = shape.thrownError {
          guard let evaluatedError = evaluate(thrownError, lane: lane) else { return nil }
          shape.thrownError = evaluatedError
        }
        return makeFunction(evaluated, flags, result, shape)
      case .metatype(let instance):
        guard let instance = evaluate(instance, lane: lane) else { return nil }
        return makeMetatype(instance)
      case .existentialMetatype(let instance):
        guard let instance = evaluate(instance, lane: lane) else { return nil }
        return makeExistentialMetatype(instance)
      case .member(let base, let name, let protocolValue):
        guard let base = evaluate(base, lane: lane) else { return nil }
        return makeMember(of: base, name, protocolValue)
    }
  }

  private func evaluate(all values: [BuiltValue], lane: Int?) -> [BuiltValue]? {
    var result: [BuiltValue] = []
    for value in values {
      guard let evaluated = evaluate(value, lane: lane) else { return nil }
      result.append(evaluated)
    }
    return result
  }

  /// The metadata of the elements of a pack, which is as many as it is in the C++ lookup, which
  /// has no limit
  private func packElements(_ pack: UInt) -> [MetadataPointer]? {
    return withUnsafeTemporaryAllocation(of: UInt.self, capacity: 64) { words in
      let count = unsafe getPackElements(pack, words.baseAddress, 64)
      guard count >= 0 else { return nil }
      var elements: [MetadataPointer] = []
      var i = 0
      while i < count {
        guard let pointer = unsafe UnsafeRawPointer(bitPattern: words[i]) else { return nil }
        elements.append(unsafe MetadataPointer(pointer))
        i += 1
      }
      return elements
    }
  }

  /// The metadata that each element of a list is for a type that has them, in which a pack that
  /// is expanded is the elements that it is made of
  private func spliced(_ values: [BuiltValue]) -> [(metadata: MetadataPointer, index: Int)]? {
    var result: [(metadata: MetadataPointer, index: Int)] = []
    for (index, value) in values.enumerated() {
      if value.kind == .expansion {
        guard let elements = packElements(value.word) else { return nil }
        for element in elements { result.append((element, index)) }
      } else {
        guard let metadata = type(of: value) else { return nil }
        result.append((metadata, index))
      }
    }
    return result
  }

  /// The contexts from the module to the one at `index`
  private func chain(of index: Int) -> [Int] {
    var chain: [Int] = []
    var current = index
    while current >= 0 {
      chain.append(current)
      current = contexts[current].parent
    }
    chain.reverse()
    return chain
  }

  /// What a context is without generic arguments: the metadata of a type, or the protocol
  private func resolve(context index: Int) -> BuiltValue? {
    if contexts[index].kind == 5 {
      return withComponents(of: index, groups: []) { components, _, count in
        var result: ProtocolPointer? = nil
        guard unsafe getProtocolByName(components, count, &result) == 0, let result else { return nil }
        return BuiltValue(result)
      }
    }
    return makeNamed(index, [])
  }

  /// The metadata of a type that is found by its name, in which each type that it is in has the
  /// arguments of a group, if there are as many groups as the types, or the innermost types do
  private func makeNamed(_ index: Int, _ groups: [[BuiltValue]]) -> BuiltValue? {
    return withComponents(of: index, groups: groups) { components, arguments, count in
      var result: MetadataPointer? = nil
      guard unsafe getNominalByName(components, count, arguments, &result) == 0, let result
      else { return nil }
      return BuiltValue(result)
    }
  }

  private func withComponents(
    of index: Int, groups: [[BuiltValue]],
    _ body: (UnsafePointer<Component>?, UnsafePointer<GenericArgument>?, Int) -> BuiltValue?
  ) -> BuiltValue? {
    let chain = chain(of: index)
    guard contexts[chain[0]].kind == 0, groups.count < chain.count else { return nil }
    var bytes: [UInt8] = []
    var offsets: [Int] = []
    for link in chain {
      offsets.append(bytes.count)
      bytes.append(contentsOf: contexts[link].name)
    }
    // The innermost group is for the innermost type
    var arguments: [GenericArgument] = []
    var counts: [Int] = []
    for position in 0..<chain.count {
      let group = groups.count - (chain.count - position)
      var count = 0
      if position > 0, group >= 0 {
        for argument in groups[group] {
          guard let converted = genericArgument(of: argument) else { return nil }
          arguments.append(converted)
          count += 1
        }
      }
      counts.append(count)
    }
    return bytes.withUnsafeBufferPointer { bytes in
      var components: [Component] = []
      for (position, link) in chain.enumerated() {
        let length = contexts[link].name.count
        components.append(Component(
          kind: contexts[link].kind,
          name: length == 0 ? nil : unsafe bytes.baseAddress.map { $0 + offsets[position] },
          length: length, argumentCount: counts[position]))
      }
      return components.withUnsafeBufferPointer { components in
        arguments.withUnsafeBufferPointer { arguments in
          body(components.baseAddress, arguments.baseAddress, components.count)
        }
      }
    }
  }

  /// What a value is as the argument of a generic type
  private func genericArgument(of argument: BuiltValue) -> GenericArgument? {
    switch argument.kind {
      case .integer: return GenericArgument(word: argument.word, kind: 1)
      case .parameter: return GenericArgument(word: argument.word, kind: 2)
      case .descriptor, .expansion, .deferred, .shape, .nonUniqueShape, .opaqueDescriptor: return nil
      case .pack: return GenericArgument(word: argument.word, kind: 0)
      case .type, .protocol, .context:
        guard let metadata = type(of: argument) else { return nil }
        return GenericArgument(word: UInt(bitPattern: unsafe metadata.rawValue), kind: 0)
    }
  }

  private func makeBound(_ descriptor: BuiltValue, _ arguments: [BuiltValue]) -> BuiltValue? {
    guard descriptor.kind == .descriptor else { return nil }
    var converted: [GenericArgument] = []
    for argument in arguments {
      guard let argument = genericArgument(of: argument) else { return nil }
      converted.append(argument)
    }
    var result: MetadataPointer? = nil
    let status = converted.withUnsafeBufferPointer { buffer in
      unsafe getBoundGeneric(descriptor.word, buffer.baseAddress, buffer.count, &result)
    }
    guard status == 0, let result else { return nil }
    return BuiltValue(result)
  }

  private func makeTuple(_ elements: [BuiltValue], _ labels: [[UInt8]?]) -> BuiltValue? {
    guard let types = spliced(elements) else { return nil }
    var bytes: [UInt8] = []
    var spans: [(offset: Int, length: Int)] = []
    for type in types {
      if let label = labels[type.index], !label.isEmpty {
        spans.append((bytes.count, label.count))
        bytes.append(contentsOf: label)
      } else {
        spans.append((0, 0))
      }
    }
    let metadata = types.map { $0.metadata }
    var result: MetadataPointer? = nil
    let status = metadata.withUnsafeBufferPointer { metadata in
      bytes.withUnsafeBufferPointer { bytes in
        let references = spans.map { span in
          unsafe LabelReference(
            start: span.length == 0 ? nil : bytes.baseAddress.map { $0 + span.offset },
            length: span.length)
        }
        return references.withUnsafeBufferPointer { references in
          unsafe getTuple(metadata.baseAddress, references.baseAddress, metadata.count, &result)
        }
      }
    }
    guard status == 0, let result else { return nil }
    return BuiltValue(result)
  }

  private func makeFunction(
    _ parameters: [BuiltValue], _ flags: [UInt], _ result: BuiltValue, _ shape: FunctionShape
  ) -> BuiltValue? {
    guard let types = spliced(parameters), let resultType = type(of: result) else { return nil }
    var description = FunctionDescription(
      result: UInt(bitPattern: unsafe resultType.rawValue), globalActor: 0, thrownError: 0,
      convention: shape.convention, differentiable: shape.differentiable, bits: shape.bits)
    if let globalActor = shape.globalActor {
      guard let metadata = type(of: globalActor) else { return nil }
      description.globalActor = UInt(bitPattern: unsafe metadata.rawValue)
    }
    if let thrownError = shape.thrownError {
      guard let metadata = type(of: thrownError) else { return nil }
      description.thrownError = UInt(bitPattern: unsafe metadata.rawValue)
    }
    let converted = types.map {
      FunctionParameter(type: UInt(bitPattern: unsafe $0.metadata.rawValue), flags: flags[$0.index])
    }
    var made: MetadataPointer? = nil
    let status = converted.withUnsafeBufferPointer { converted in
      unsafe getFunctionFull(converted.baseAddress, converted.count, &description, &made)
    }
    guard status == 0, let made else { return nil }
    return BuiltValue(made)
  }

  private func makeMetatype(_ instance: BuiltValue) -> BuiltValue? {
    guard let instance = type(of: instance) else { return nil }
    var result: MetadataPointer? = nil
    guard unsafe getMetatype(instance, &result) == 0, let result else { return nil }
    return BuiltValue(result)
  }

  private func makeExistentialMetatype(_ instance: BuiltValue) -> BuiltValue? {
    guard let instance = type(of: instance) else { return nil }
    var result: MetadataPointer? = nil
    guard unsafe getExistentialMetatype(instance, &result) == 0, let result else { return nil }
    return BuiltValue(result)
  }

  private func makeMember(
    of base: BuiltValue, _ name: [UInt8], _ protocolValue: BuiltValue
  ) -> BuiltValue? {
    guard let base = type(of: base),
      let protocolReference = evaluate(protocolValue, lane: nil)?.protocolReference
    else { return nil }
    var result: MetadataPointer? = nil
    let status = name.withUnsafeBufferPointer { bytes in
      unsafe getDependentMember(base, protocolReference, bytes.baseAddress, bytes.count, &result)
    }
    guard status == 0, let result else { return nil }
    return BuiltValue(result)
  }

  /// The existential type of some protocols, which is `Any` if there are none
  private func composition(
    of protocols: [ProtocolPointer], superclass: MetadataPointer?, classBound: Bool
  ) -> MetadataPointer? {
    var result: MetadataPointer? = nil
    let status = protocols.withUnsafeBufferPointer { buffer in
      unsafe getProtocolComposition(buffer.baseAddress, buffer.count, superclass, classBound, &result)
    }
    return status == 0 ? result : nil
  }

  /// The protocols of a list of values, which have to be protocols
  private func protocols(
    of values: borrowing _Demangler.List<BuiltValue>
  ) -> [ProtocolPointer]? {
    var protocols: [ProtocolPointer] = []
    var i = 0
    while i < values.count {
      guard let reference = evaluate(values[i], lane: nil)?.protocolReference else { return nil }
      protocols.append(reference)
      i += 1
    }
    return protocols
  }

  /// A type that a descriptor of a nominal type refers to, which has no generic arguments.  The
  /// address is the descriptor, or the pointer to it, which the name has an offset to.
  mutating func nominalFromDescriptor(address: UInt, indirect: Bool) -> BuiltValue? {
    var result: UInt = 0
    switch unsafe getMetadataForDescriptorRef(address, indirect, &result) {
      case 0:
        guard let pointer = unsafe UnsafeRawPointer(bitPattern: result) else { return nil }
        return BuiltValue(unsafe MetadataPointer(pointer))
      case 1: return BuiltValue(descriptor: result)
      default: return nil
    }
  }

  mutating func genericParameter(depth: Int, index: Int) -> BuiltValue? {
    guard let substitution = unsafe substitution, depth >= 0, index >= 0,
      depth <= Int(UInt32.max), index <= Int(UInt32.max)
    else { return nil }
    var result: UInt = 0
    guard unsafe substGenericParameter(
      substitution, UInt32(depth), UInt32(index), &result) == 0, result != 0
    else { return nil }
    // A pack, which has to be made into its element in a pattern, or a value that has the bit
    // that a pack has
    return result & 1 == 1 ? record(.parameter(result)) : BuiltValue(parameter: result)
  }

  mutating func genericParameter(_ parameter: _Demangler.GenericParamIndex) -> BuiltValue? {
    return genericParameter(depth: parameter.depth, index: parameter.index)
  }

  /// A pack that is expanded has the pattern made for each element of the pack that is its count,
  /// as the C++ lookup does, and is spliced into what has it
  mutating func packExpansion(pattern: BuiltValue, count: BuiltValue) -> BuiltValue? {
    guard let counted = evaluate(count, lane: nil), counted.kind == .parameter || counted.kind == .pack,
      counted.word & 1 == 1
    else { return nil }
    // `repeat each T` is the pack of `T`
    if pattern.kind == .deferred, case .parameter(let pack) = operations[Int(pattern.word)],
      pack == counted.word
    {
      return BuiltValue(pack: pack, expansion: true)
    }
    guard let elements = packElements(counted.word) else { return nil }
    var words: [UInt] = []
    for lane in 0..<elements.count {
      guard let made = evaluate(pattern, lane: lane), made.kind != .expansion,
        let metadata = type(of: made)
      else { return nil }
      words.append(UInt(bitPattern: unsafe metadata.rawValue))
    }
    var result: UInt = 0
    let status = words.withUnsafeBufferPointer { buffer in
      unsafe getPack(buffer.baseAddress, buffer.count, &result)
    }
    guard status == 0 else { return nil }
    return BuiltValue(pack: result, expansion: true)
  }

  /// A pack of some elements, in which the elements of a pack that is expanded are among them
  mutating func pack(_ elements: borrowing _Demangler.List<BuiltValue>) -> BuiltValue? {
    guard let types = spliced(values(of: elements)) else { return nil }
    let words = types.map { UInt(bitPattern: unsafe $0.metadata.rawValue) }
    var result: UInt = 0
    let status = words.withUnsafeBufferPointer { buffer in
      unsafe getPack(buffer.baseAddress, buffer.count, &result)
    }
    guard status == 0 else { return nil }
    return BuiltValue(pack: result, expansion: false)
  }

  mutating func builtinFixedArray(count: BuiltValue, element: BuiltValue) -> BuiltValue? {
    // The count is an integer, or a parameter that is substituted by one
    guard count.kind == .integer || count.kind == .parameter, let element = type(of: element)
    else { return nil }
    var result: UInt = 0
    guard unsafe getFixedArray(Int(bitPattern: count.word), element, &result) == 0,
      let pointer = unsafe UnsafeRawPointer(bitPattern: result)
    else { return nil }
    return BuiltValue(unsafe MetadataPointer(pointer))
  }

  mutating func existentialShape(address: UInt, unique: Bool) -> BuiltValue? {
    return BuiltValue(shape: address, unique: unique)
  }

  mutating func extendedExistential(
    shape: BuiltValue, arguments: borrowing _Demangler.List<BuiltValue>
  ) -> BuiltValue? {
    guard shape.kind == .shape || shape.kind == .nonUniqueShape else { return nil }
    var words: [UInt] = []
    var i = 0
    while i < arguments.count {
      guard let metadata = type(of: arguments[i]) else { return nil }
      words.append(UInt(bitPattern: unsafe metadata.rawValue))
      i += 1
    }
    var result: UInt = 0
    let status = words.withUnsafeBufferPointer { buffer in
      unsafe getExtendedExistential(
        shape.word, shape.kind == .shape, buffer.baseAddress, buffer.count, &result)
    }
    guard status == 0, let pointer = unsafe UnsafeRawPointer(bitPattern: result) else { return nil }
    return BuiltValue(unsafe MetadataPointer(pointer))
  }

  /// The retroactive conformances are not part of the metadata, as the C++ lookup does
  mutating func extendedExistential(
    shape: BuiltValue, arguments: borrowing _Demangler.List<BuiltValue>,
    conformances: borrowing _Demangler.List<_Demangler.RetroactiveConformance<BuiltValue>>
  ) -> BuiltValue? {
    return extendedExistential(shape: shape, arguments: arguments)
  }

  /// The demangler asks, as it reads a reference, so that it doesn't number a reference to the
  /// descriptor of an opaque type as a substitution, which the C++ demangler doesn't
  mutating func isOpaqueReference(address: UInt, indirect: Bool) -> Bool {
    return isOpaqueDescriptorRef(address, indirect)
  }

  mutating func opaqueFromDescriptor(address: UInt, indirect: Bool) -> BuiltValue? {
    return BuiltValue(opaqueDescriptor: address, indirect: indirect)
  }

  private func opaque(
    _ decl: BuiltValue, _ arguments: [BuiltValue], _ index: Int
  ) -> BuiltValue? {
    guard decl.kind == .opaqueDescriptor, index >= 0 else { return nil }
    var converted: [GenericArgument] = []
    for argument in arguments {
      guard let argument = genericArgument(of: argument) else { return nil }
      converted.append(argument)
    }
    var result: UInt = 0
    let status = converted.withUnsafeBufferPointer { buffer in
      unsafe getOpaque(
        decl.word, decl.isIndirect, buffer.baseAddress, buffer.count, UInt(index), &result)
    }
    guard status == 0, let pointer = unsafe UnsafeRawPointer(bitPattern: result) else { return nil }
    return BuiltValue(unsafe MetadataPointer(pointer))
  }

  mutating func opaqueType(decl: BuiltValue, index: Int) -> BuiltValue? {
    return opaque(decl, [], index)
  }

  mutating func opaqueTypeWithArguments(
    decl: BuiltValue, arguments: borrowing _Demangler.GenericArguments<BuiltValue>, index: Int
  ) -> BuiltValue? {
    return opaque(decl, values(of: arguments.arguments), index)
  }

  mutating func integerType(_ value: Int) -> BuiltValue? {
    return BuiltValue(integer: value)
  }

  mutating func negativeIntegerType(_ value: Int) -> BuiltValue? {
    return BuiltValue(integer: -value)
  }

  /// The metadata of a generic type, from its descriptor and arguments
  private func bound(
    descriptor: BuiltValue, arguments: borrowing _Demangler.List<BuiltValue>
  ) -> BuiltValue? {
    let count = arguments.count
    guard descriptor.kind == .descriptor, count <= 16 else { return nil }
    return withUnsafeTemporaryAllocation(of: GenericArgument.self, capacity: 16) { converted in
      var i = 0
      while i < count {
        let argument = arguments[i]
        guard let converted_ = genericArgument(of: argument) else { return nil }
        unsafe converted[i] = converted_
        i += 1
      }
      var result: MetadataPointer? = nil
      guard unsafe getBoundGeneric(descriptor.word, converted.baseAddress, count, &result) == 0,
        let result
      else { return nil }
      return BuiltValue(result)
    }
  }

  mutating func boundGeneric(
    base: BuiltValue, arguments: borrowing _Demangler.List<BuiltValue>
  ) -> BuiltValue? {
    if base.kind == .context {
      let group = values(of: arguments)
      if isDeferred(arguments) { return record(.named(context: Int(base.word), groups: [group])) }
      return makeNamed(Int(base.word), [group])
    }
    if isDeferred(arguments) {
      return record(.bound(descriptor: base, arguments: values(of: arguments)))
    }
    return bound(descriptor: base, arguments: arguments)
  }

  /// The retroactive conformances are not part of the metadata, as the C++ lookup does
  mutating func boundGeneric(
    base: BuiltValue, arguments: borrowing _Demangler.List<BuiltValue>,
    conformances: borrowing _Demangler.List<_Demangler.RetroactiveConformance<BuiltValue>>
  ) -> BuiltValue? {
    return boundGeneric(base: base, arguments: arguments)
  }

  /// The arguments of every level are given to the descriptor together, as the C++ lookup does
  /// for a reference to a descriptor, which has no parent type
  mutating func nestedBoundGeneric(
    base: BuiltValue, arguments: borrowing _Demangler.GenericArguments<BuiltValue>
  ) -> BuiltValue? {
    if base.kind == .context {
      // The levels are in groups, from the outermost
      let all = values(of: arguments.arguments)
      var groups: [[BuiltValue]] = []
      var start = 0
      var i = 0
      while i < arguments.levels.count {
        let count = arguments.levels[i]
        guard count >= 0, start + count <= all.count else { return nil }
        groups.append(Array(all[start..<start + count]))
        start += count
        i += 1
      }
      guard start == all.count else { return nil }
      if isDeferred(arguments.arguments) {
        return record(.named(context: Int(base.word), groups: groups))
      }
      return makeNamed(Int(base.word), groups)
    }
    if isDeferred(arguments.arguments) {
      return record(.bound(descriptor: base, arguments: values(of: arguments.arguments)))
    }
    return bound(descriptor: base, arguments: arguments.arguments)
  }

  /// The descriptor of a generic type of the standard library, which the metadata of one of
  /// its instances has
  private func descriptor(of instance: Any.Type) -> BuiltValue? {
    var result: UInt = 0
    guard unsafe getTypeDescriptor(MetadataPointer(of: instance), &result) == 0 else { return nil }
    return BuiltValue(descriptor: result)
  }

  mutating func protocolFromDescriptor(address: UInt, indirect: Bool) -> BuiltValue? {
    var result: ProtocolPointer? = nil
    guard unsafe getProtocolFromRef(address, indirect, &result) == 0, let result else { return nil }
    return BuiltValue(result)
  }

  mutating func protocolComposition(protocols list: borrowing _Demangler.List<BuiltValue>) -> BuiltValue? {
    guard let protocols = protocols(of: list), let result = composition(
      of: protocols, superclass: nil, classBound: false)
    else { return nil }
    return BuiltValue(result)
  }

  mutating func protocolComposition(
    protocols list: borrowing _Demangler.List<BuiltValue>, superclass: BuiltValue
  ) -> BuiltValue? {
    guard let protocols = protocols(of: list), let superclass = type(of: superclass),
      let result = composition(of: protocols, superclass: superclass, classBound: false)
    else { return nil }
    return BuiltValue(result)
  }

  mutating func protocolComposition(
    protocols list: borrowing _Demangler.List<BuiltValue>, classBound: Bool
  ) -> BuiltValue? {
    guard let protocols = protocols(of: list), let result = composition(
      of: protocols, superclass: nil, classBound: classBound)
    else { return nil }
    return BuiltValue(result)
  }

  mutating func metatype(_ instance: BuiltValue) -> BuiltValue? {
    if instance.kind == .deferred { return record(.metatype(instance)) }
    return makeMetatype(instance)
  }

  mutating func metatype(
    _ instance: BuiltValue, representation: _Demangler.MetatypeRepr
  ) -> BuiltValue? {
    // The runtime makes the same metadata whatever the representation is
    return metatype(instance)
  }

  mutating func existentialMetatype(_ instance: BuiltValue) -> BuiltValue? {
    if instance.kind == .deferred { return record(.existentialMetatype(instance)) }
    return makeExistentialMetatype(instance)
  }

  mutating func existentialMetatype(
    _ instance: BuiltValue, representation: _Demangler.MetatypeRepr
  ) -> BuiltValue? {
    return existentialMetatype(instance)
  }

  /// The metadata of a builtin type, which is the metatype of it.  The module has no name for
  /// `Builtin.UnknownObject`, and the compiler can't make the metadata of `Builtin.DefaultActorStorage` or
  /// `Builtin.NonDefaultDistributedActorStorage`, so the C++ lookup makes those.
  private func builtin(_ metatype: Any.Type) -> BuiltValue? {
    return BuiltValue(MetadataPointer(of: metatype))
  }

  mutating func builtin(_ kind: _Demangler.BuiltinKind) -> BuiltValue? {
    switch kind {
      case .bridgeObject: return builtin(Builtin.BridgeObject.self)
      case .unsafeValueBuffer: return builtin(Builtin.UnsafeValueBuffer.self)
      case .rawUnsafeContinuation: return builtin(Builtin.RawUnsafeContinuation.self)
      case .executor: return builtin(Builtin.Executor.self)
      case .job: return builtin(Builtin.Job.self)
      case .nativeObject: return builtin(Builtin.NativeObject.self)
      case .rawPointer: return builtin(Builtin.RawPointer.self)
      case .word: return builtin(Builtin.Word.self)
      default: return nil
    }
  }

  mutating func builtinInteger(bits: Int) -> BuiltValue? {
    switch bits {
      case 1: return builtin(Builtin.Int1.self)
      case 7: return builtin(Builtin.Int7.self)
      case 8: return builtin(Builtin.Int8.self)
      case 16: return builtin(Builtin.Int16.self)
      case 32: return builtin(Builtin.Int32.self)
      case 63: return builtin(Builtin.Int63.self)
      case 64: return builtin(Builtin.Int64.self)
      case 128: return builtin(Builtin.Int128.self)
      case 256: return builtin(Builtin.Int256.self)
      case 512: return builtin(Builtin.Int512.self)
      default: return nil
    }
  }

  mutating func builtinFloat(bits: Int) -> BuiltValue? {
    switch bits {
      case 16: return builtin(Builtin.FPIEEE16.self)
      case 32: return builtin(Builtin.FPIEEE32.self)
      case 64: return builtin(Builtin.FPIEEE64.self)
      case 80: return builtin(Builtin.FPIEEE80.self)
      case 128: return builtin(Builtin.FPIEEE128.self)
      default: return nil
    }
  }

  /// A function type that is escaping, has no more than the attributes async, throws and Sendable,
  /// and has parameters that have nothing but their types, up to 16 of them
  mutating func function(
    _ signature: borrowing _Demangler.FunctionSignature<BuiltValue>
  ) -> BuiltValue? {
    return functionType(signature, convention: 0, bits: 8)
  }

  mutating func specialFunction(
    _ signature: borrowing _Demangler.FunctionSignature<BuiltValue>,
    kind: borrowing _Demangler.FunctionKind
  ) -> BuiltValue? {
    switch kind {
      case .thin: return functionType(signature, convention: 2, bits: 0)
      case .uncurried: return nil
      case .autoclosureNoEscape:
        return functionType(signature, convention: 0, bits: 0)?.autoclosure()
      case .block: return functionType(signature, convention: 1, bits: 0)
      case .blockWithCType: return functionType(signature, convention: 1, bits: 0)
      case .escapingBlock: return functionType(signature, convention: 1, bits: 8)
      case .c: return functionType(signature, convention: 3, bits: 0)
      case .cWithCType: return functionType(signature, convention: 3, bits: 0)
      case .autoclosure: return functionType(signature, convention: 0, bits: 8)?.autoclosure()
      case .noEscape: return functionType(signature, convention: 0, bits: 0)
      case .calledOnce: return functionType(signature, convention: 0, bits: 8 | 256)
      case .calledAtMostOnce: return functionType(signature, convention: 0, bits: 8 | 512)
    }
  }

  /// A function type, in which `bits` has what the kind of it says
  private mutating func functionType(
    _ signature: borrowing _Demangler.FunctionSignature<BuiltValue>, convention: UInt32, bits: UInt32
  ) -> BuiltValue? {
    let count = signature.parameters.count
    guard signature.yields == nil else { return nil }
    let attributes = signature.attributes
    var shape = FunctionShape(convention: convention, bits: bits)
    if attributes.async == true { shape.bits |= 2 }
    if attributes.sendable == true { shape.bits |= 4 }
    if attributes.sendingResult == true { shape.bits |= 64 }
    switch attributes.throws {
      case .none: break
      case .some(.untyped): shape.bits |= 1
      case .some(.typed(let thrown)):
        shape.bits |= 1 | 128
        shape.thrownError = thrown
    }
    switch attributes.differentiable {
      case .none: break
      case .some(.forward): shape.differentiable = 1
      case .some(.reverse): shape.differentiable = 2
      case .some(.normal): shape.differentiable = 3
      case .some(.linear): shape.differentiable = 4
    }
    switch attributes.isolation {
      case .none: break
      case .some(.any): shape.bits |= 16
      case .some(.nonsending): shape.bits |= 32
      case .some(.globalActor(let actor)): shape.globalActor = actor
    }
    let resultKind = signature.result.kind
    var special = resultKind == .deferred || resultKind == .expansion
    var isDeferred = resultKind == .deferred
    if shape.globalActor?.kind == .deferred || shape.thrownError?.kind == .deferred {
      isDeferred = true
    }
    var anyFlags = false
    var flags: [UInt] = []
    var i = 0
    while i < count {
      guard signature.parameters[i].compileTimeLiteral == nil,
        signature.parameters[i].compileTimeConstant == nil
      else { return nil }
      var parameterFlags: UInt = 0
      switch signature.parameters[i].convention {
        case .none: break
        case .some(.inout): parameterFlags |= 1
        case .some(.shared): parameterFlags |= 2
        case .some(.owned): parameterFlags |= 4
      }
      if signature.parameters[i].noDerivative == true { parameterFlags |= 8 }
      if signature.parameters[i].isolated == true { parameterFlags |= 16 }
      if signature.parameters[i].sending == true { parameterFlags |= 32 }
      if signature.parameters[i].type.isAutoclosure { parameterFlags |= 64 }
      if signature.parameters[i].variadic == true { parameterFlags |= 128 }
      if parameterFlags != 0 { anyFlags = true }
      flags.append(parameterFlags)
      let kind = signature.parameters[i].type.kind
      if kind == .deferred || kind == .expansion { special = true }
      if kind == .deferred { isDeferred = true }
      i += 1
    }
    let plain = convention == 0 && shape.differentiable == 0 && shape.bits & ~(8 | 7) == 0
      && shape.bits & 8 != 0 && shape.globalActor == nil && shape.thrownError == nil
    if special || anyFlags || !plain || count > 16 || signature.result.kind == .context {
      var parameters: [BuiltValue] = []
      i = 0
      while i < count {
        parameters.append(signature.parameters[i].type)
        i += 1
      }
      if isDeferred {
        return record(.function(
          parameters: parameters, flags: flags, result: signature.result, shape: shape))
      }
      return makeFunction(parameters, flags, signature.result, shape)
    }
    // The common case, of parameters with no flags
    var options: UInt32 = 0
    if shape.bits & 2 != 0 { options |= 1 }
    if shape.bits & 1 != 0 { options |= 2 }
    if shape.bits & 4 != 0 { options |= 4 }
    guard let resultType = type(of: signature.result) else { return nil }
    guard let none = unsafe UnsafeRawPointer(bitPattern: 8) else { return nil }
    var types = InlineArray<16, MetadataPointer>(repeating: unsafe MetadataPointer(none))
    i = 0
    while i < count {
      guard let element = type(of: signature.parameters[i].type) else { return nil }
      types[i] = element
      i += 1
    }
    var result: MetadataPointer? = nil
    let status = unsafe types.span.withUnsafeBufferPointer { types in
      unsafe getFunction(types.baseAddress, count, resultType, options, &result)
    }
    guard status == 0, let result else { return nil }
    return BuiltValue(result)
  }

  /// A tuple, of which the elements that aren't made from packs are at most 16
  mutating func tuple(
    _ elements: borrowing _Demangler.List<_Demangler.Parameter<BuiltValue>>
  ) -> BuiltValue? {
    let count = elements.count
    var special = false
    var isDeferred = false
    var i = 0
    while i < count {
      // A variadic element is an error for the C++ lookup, which says so
      if elements[i].variadic == true { return nil }
      let kind = elements[i].type.kind
      if kind == .deferred || kind == .expansion { special = true }
      if kind == .deferred { isDeferred = true }
      i += 1
    }
    if special {
      var types: [BuiltValue] = []
      var labels: [[UInt8]?] = []
      i = 0
      while i < count {
        types.append(elements[i].type)
        switch elements[i].label {
          case .some(let name):
            var bytes: [UInt8] = []
            name.span.withUnsafeBufferPointer { buffer in bytes.append(contentsOf: buffer) }
            labels.append(bytes)
          case .none:
            labels.append(nil)
        }
        i += 1
      }
      if isDeferred { return record(.tuple(elements: types, labels: labels)) }
      return makeTuple(types, labels)
    }
    guard count <= 16 else { return nil }
    guard let none = unsafe UnsafeRawPointer(bitPattern: 8) else { return nil }
    var types = InlineArray<16, MetadataPointer>(repeating: unsafe MetadataPointer(none))
    var labels = InlineArray<16, LabelReference>(repeating: LabelReference(start: nil, length: 0))
    i = 0
    while i < count {
      guard let element = type(of: elements[i].type) else { return nil }
      types[i] = element
      switch elements[i].label {
        case .some(let name):
          name.span.withUnsafeBufferPointer { bytes in
            labels[i] = LabelReference(start: bytes.baseAddress, length: bytes.count)
          }
        case .none:
          break
      }
      i += 1
    }
    var result: MetadataPointer? = nil
    let status = unsafe types.span.withUnsafeBufferPointer { types in
      labels.span.withUnsafeBufferPointer { labels in
        unsafe getTuple(types.baseAddress, labels.baseAddress, count, &result)
      }
    }
    guard status == 0, let result else { return nil }
    return BuiltValue(result)
  }

  /// A type of the standard library that has no generic parameters, or a protocol of it
  mutating func knownType(_ kind: _Demangler.KnownTypeKind) -> BuiltValue? {
    switch kind {
      case .int: return BuiltValue(MetadataPointer(of: Int.self))
      case .uInt: return BuiltValue(MetadataPointer(of: UInt.self))
      case .bool: return BuiltValue(MetadataPointer(of: Bool.self))
      case .double: return BuiltValue(MetadataPointer(of: Double.self))
      case .float: return BuiltValue(MetadataPointer(of: Float.self))
      case .string: return BuiltValue(MetadataPointer(of: String.self))
      case .substring: return BuiltValue(MetadataPointer(of: Substring.self))
      case .character: return BuiltValue(MetadataPointer(of: Character.self))
      case .objectIdentifier: return BuiltValue(MetadataPointer(of: ObjectIdentifier.self))
      case .unsafeRawPointer: return BuiltValue(MetadataPointer(of: UnsafeRawPointer.self))
      case .unsafeMutableRawPointer:
        return BuiltValue(MetadataPointer(of: UnsafeMutableRawPointer.self))
      case .unsafeRawBufferPointer:
        return BuiltValue(MetadataPointer(of: UnsafeRawBufferPointer.self))
      case .unsafeMutableRawBufferPointer:
        return BuiltValue(MetadataPointer(of: UnsafeMutableRawBufferPointer.self))
      case .optional: return descriptor(of: Int?.self)
      case .array: return descriptor(of: [Int].self)
      case .dictionary: return descriptor(of: [Int: Int].self)
      case .set: return descriptor(of: Set<Int>.self)
      case .range: return descriptor(of: Range<Int>.self)
      case .closedRange: return descriptor(of: ClosedRange<Int>.self)
      case .unsafePointer: return descriptor(of: UnsafePointer<Int>.self)
      case .unsafeMutablePointer: return descriptor(of: UnsafeMutablePointer<Int>.self)
      case .unsafeBufferPointer: return descriptor(of: UnsafeBufferPointer<Int>.self)
      case .unsafeMutableBufferPointer: return descriptor(of: UnsafeMutableBufferPointer<Int>.self)
      case .defaultIndices: return descriptor(of: DefaultIndices<[Int]>.self)
      case .second(let kind): return concurrency(kind)
      #if _runtime(_ObjC)
      case .autoreleasingUnsafeMutablePointer:
        return descriptor(of: AutoreleasingUnsafeMutablePointer<Int>.self)
      #else
      case .autoreleasingUnsafeMutablePointer: return nil
      #endif
      case .binaryFloatingPoint: return standardProtocol((any BinaryFloatingPoint).self)
      case .encodable: return standardProtocol((any Encodable).self)
      case .decodable: return standardProtocol((any Decodable).self)
      case .floatingPoint: return standardProtocol((any FloatingPoint).self)
      case .randomNumberGenerator: return standardProtocol((any RandomNumberGenerator).self)
      case .hashable: return standardProtocol((any Hashable).self)
      case .numeric: return standardProtocol((any Numeric).self)
      case .bidirectionalCollection: return standardProtocol((any BidirectionalCollection).self)
      case .randomAccessCollection: return standardProtocol((any RandomAccessCollection).self)
      case .comparable: return standardProtocol((any Comparable).self)
      case .collection: return standardProtocol((any Collection).self)
      case .mutableCollection: return standardProtocol((any MutableCollection).self)
      case .rangeReplaceableCollection: return standardProtocol((any RangeReplaceableCollection).self)
      case .equatable: return standardProtocol((any Equatable).self)
      case .sequence: return standardProtocol((any Sequence).self)
      case .iteratorProtocol: return standardProtocol((any IteratorProtocol).self)
      case .unsignedInteger: return standardProtocol((any UnsignedInteger).self)
      case .rangeExpression: return standardProtocol((any RangeExpression).self)
      case .strideable: return standardProtocol((any Strideable).self)
      case .rawRepresentable: return standardProtocol((any RawRepresentable).self)
      case .stringProtocol: return standardProtocol((any StringProtocol).self)
      case .signedInteger: return standardProtocol((any SignedInteger).self)
      case .binaryInteger: return standardProtocol((any BinaryInteger).self)
    }
  }

  /// A type or protocol of the concurrency library, which is only there once that is loaded
  private mutating func concurrency(_ kind: _Demangler.KnownTypeKind2) -> BuiltValue? {
    let index: Int
    var isProtocol = false
    switch kind {
      case .actor: index = 0; isProtocol = true
      case .checkedContinuation: index = 1
      case .unsafeContinuation: index = 2
      case .cancellationError: index = 3
      case .unownedSerialExecutor: index = 4
      case .executor: index = 5; isProtocol = true
      case .serialExecutor: index = 6; isProtocol = true
      case .taskGroup: index = 7
      case .throwingTaskGroup: index = 8
      case .taskExecutor: index = 9; isProtocol = true
      case .asyncIteratorProtocol: index = 10; isProtocol = true
      case .asyncSequence: index = 11; isProtocol = true
      case .unownedJob: index = 12
      case .mainActor: index = 13
      case .taskPriority: index = 14
      case .asyncStream: index = 15
      case .asyncThrowingStream: index = 16
      case .task: index = 17
      case .unsafeCurrentTask: index = 18
    }
    var descriptor: UInt = 0
    guard unsafe getConcurrencyDescriptor(index, &descriptor) == 0 else { return nil }
    if isProtocol {
      var result: ProtocolPointer? = nil
      guard unsafe getProtocolFromRef(descriptor, false, &result) == 0, let result else { return nil }
      return BuiltValue(result)
    }
    return nominalFromDescriptor(address: descriptor, indirect: false)
  }

  /// The protocol of an existential type of one protocol, such as `any Hashable`, which is what the
  /// metadata of it has after its flags: the layout of existential metadata is part of the ABI
  private func standardProtocol(_ existential: Any.Type) -> BuiltValue? {
    let metadata = unsafe unsafeBitCast(existential, to: UnsafeRawPointer.self)
    // The kind of an existential type, then its flags and the number of its protocols, which
    // are followed by a superclass, if the flags say, and the protocols
    let existentialKind: UInt = 0x303
    let hasSuperclass: UInt32 = 0x4000_0000
    guard unsafe metadata.load(as: UInt.self) == existentialKind,
      unsafe metadata.load(fromByteOffset: 8, as: UInt32.self) & hasSuperclass == 0,
      unsafe metadata.load(fromByteOffset: 12, as: UInt32.self) == 1
    else { return nil }
    let reference = unsafe metadata.load(fromByteOffset: 16, as: UInt.self)
    // The low bit says that it is an Objective-C protocol, which these are not
    guard reference != 0, reference & 1 == 0,
      let descriptor = unsafe UnsafeRawPointer(bitPattern: reference)
    else { return nil }
    return BuiltValue(unsafe ProtocolPointer(descriptor))
  }
}

/// Finds the metadata that `name`, which is `length` bytes, is the mangled name of, and puts it
/// in `result`, if it can.  It has the Swift calling convention, and `MetadataLookup.cpp` declares it
/// with `SWIFT_CC(swift)`.
///
/// - Returns: 0 if it made the metadata, -1 if the C++ runtime has to do it because the name has
///   something that the builder doesn't make yet, and -2 if it has to because the name can't be read.
@available(SwiftStdlib 6.4, *)
@_silgen_name("_swift_generatedGetTypeByMangledName")
@usableFromInline
internal func _swift_generatedGetTypeByMangledName(
  _ name: UnsafePointer<CChar>?,
  _ length: Int,
  _ substitution: UnsafeRawPointer?,
  _ result: UnsafeMutablePointer<UInt>?,
  _ ownership: UnsafeMutablePointer<UInt8>?
) -> Int {
  guard length > 0, let name = unsafe name, let result = unsafe result else { return unsupported }
  let bytes = unsafe UnsafeBufferPointer(
    start: UnsafeRawPointer(name).assumingMemoryBound(to: UInt8.self), count: length)
  var builder = MetadataBuilder(substitution: unsafe substitution)
  do throws(_Demangler.DemangleError) {
    let value = unsafe try _Demangler.demangleType(
      bytes.span, at: UInt(bitPattern: name), memory: _Demangler.LocalMemory(), builder: &builder)
    // A name that is a protocol means the type of the protocol
    guard let metadata = builder.type(of: value) else { return unsupported }
    unsafe result.pointee = UInt(bitPattern: metadata.rawValue)
    unsafe ownership?.pointee = builder.ownership
    return found
  } catch {
    switch error {
      case .builderFailed, .unsupported: return unsupported
      default: return unreadable
    }
  }
}
