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

  /// Wraps the metadata address.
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

  /// Wraps the protocol descriptor address.
  init(_ rawValue: UnsafeRawPointer) {
    unsafe self.rawValue = rawValue
  }
}

/// The descriptor of a generic type, which makes metadata when it is given its arguments.  Nothing
/// here reads what it points to.
@unsafe
private struct DescriptorPointer: BitwiseCopyable {
  let rawValue: UnsafeRawPointer

  /// Wraps the generic type descriptor address.
  init(_ rawValue: UnsafeRawPointer) {
    unsafe self.rawValue = rawValue
  }
}

/// A reference to a context descriptor, which is what the name has an offset to: the address of the
/// descriptor, or of a pointer to it if the reference is indirect.  It is resolved by the runtime.
private struct DescriptorReference: BitwiseCopyable {
  let address: UInt
  let isIndirect: Bool
}

/// A pack of the metadata of types, which the runtime made: a pointer that has the bit set that says
/// that it is a pack and not metadata
@unsafe
private struct PackPointer: BitwiseCopyable {
  let rawValue: UnsafeRawPointer

  /// Wraps the pack address.
  init(_ rawValue: UnsafeRawPointer) {
    unsafe self.rawValue = rawValue
  }
}

/// What the lookup is given for a generic parameter: metadata, or a pack, which has the low bit
/// set, or the value of a value parameter, which can be 0
@unsafe
private struct Substitution: BitwiseCopyable {
  let bits: UInt

  /// Wraps the raw bits of a substitution.
  init(bits: UInt) {
    self.bits = bits
  }

  /// A substitution that is a pack: the pack address as the bits.
  init(_ pack: PackPointer) {
    unsafe self.bits = UInt(bitPattern: pack.rawValue)
  }

  /// The metadata that it is, if it isn't a pack, and a value, that has the low bit set
  var metadata: MetadataPointer? {
    guard bits & 1 == 0, let pointer = UnsafeRawPointer(bitPattern: bits) else { return nil }
    return unsafe MetadataPointer(pointer)
  }

  var pack: PackPointer? {
    guard bits & 1 == 1, let pointer = UnsafeRawPointer(bitPattern: bits) else { return nil }
    return unsafe PackPointer(pointer)
  }
}

/// The shape of an extended existential type, which is at an address
@unsafe
private struct ShapePointer: BitwiseCopyable {
  let address: UInt
  /// Whether it is the shape, and not a shape that is not unique
  let isUnique: Bool
}

/// What the builder makes: a type, or a protocol, which is a type if it is wanted as one, or
/// what isn't one yet, which is the descriptor of a generic type that has no arguments, an
/// integer, which is the argument of a generic parameter that has a value, or the
/// substitution of a generic parameter, which is metadata, an integer, or a pack
@unsafe
private enum BuiltValue: BitwiseCopyable {
  /// The metadata of a type, which is the type of a parameter that is an autoclosure if it says
  case type(MetadataPointer, isAutoclosure: Bool)
  case `protocol`(ProtocolPointer)
  /// The descriptor of a generic type, which has no arguments yet
  case descriptor(DescriptorPointer)
  /// The argument of a value parameter
  case integer(Int)
  /// What is substituted for a generic parameter
  case parameter(Substitution)
  case pack(PackPointer)
  /// What a `repeat each` of a pack is, which is the elements of it
  case expansion(PackPointer)
  /// What can't be made until it is known which element of a pack it is for: the index of an
  /// `Operation` of the builder
  case deferred(Int, isAutoclosure: Bool)
  /// A module, or a type or protocol that is found by its name, which is the index of a `Context`
  /// of the builder
  case context(Int)
  case shape(ShapePointer)
  case opaqueDescriptor(DescriptorReference)

  /// A value that is the metadata `type`, not an autoclosure parameter.
  init(_ type: MetadataPointer) {
    self = .type(type, isAutoclosure: false)
  }

  /// A value that is the protocol `protocolReference`.
  init(_ protocolReference: ProtocolPointer) {
    self = .protocol(protocolReference)
  }

  /// This, as the type of a parameter that is an autoclosure
  func autoclosure() -> BuiltValue {
    switch self {
      case .type(let type, _): return .type(type, isAutoclosure: true)
      case .deferred(let index, _): return .deferred(index, isAutoclosure: true)
      default: return self
    }
  }

  var isAutoclosure: Bool {
    switch self {
      case .type(_, let isAutoclosure): return isAutoclosure
      case .deferred(_, let isAutoclosure): return isAutoclosure
      default: return false
    }
  }

  var isDeferred: Bool {
    if case .deferred = self { return true }
    return false
  }

  var isExpansion: Bool {
    if case .expansion = self { return true }
    return false
  }

  var protocolReference: ProtocolPointer? {
    if case .protocol(let reference) = self { return reference }
    return nil
  }

  /// The metadata that this is, if it is
  var metadata: MetadataPointer? {
    switch self {
      case .type(let type, _): return type
      case .parameter(let substitution): return substitution.metadata
      default: return nil
    }
  }
}

// What the runtime has for the builder to call, in `MetadataLookup.cpp`.  Each makes the
// metadata, and puts it in `result`, and says with 0 that it did, and with -1 that the C++
// lookup has to look the name up.

/// Finds what a reference to a descriptor is: it returns 0 and the metadata if the type isn't
/// generic, 1 and the descriptor if it is, and -1 if it can't be made.
@_silgen_name("_swift_rt_getMetadataForDescriptorRef")
private func getMetadataForDescriptorRef(
  _ target: UInt, _ indirect: Bool, _ result: inout UnsafeRawPointer?
) -> Int

/// A generic argument, in the layout that `_swift_rt_getBoundGeneric` reads: 0 for `kind` is
/// metadata, 1 is an integer, and 2 is the substitution of a generic parameter
private struct GenericArgument {
  private var word: UInt
  private var kind: UInt

  /// An argument that is the metadata `metadata`.
  init(_ metadata: MetadataPointer) {
    unsafe self.word = UInt(bitPattern: metadata.rawValue)
    self.kind = 0
  }

  /// An argument that is the integer `integer`.
  init(integer: Int) {
    self.word = UInt(bitPattern: integer)
    self.kind = 1
  }

  /// An argument that is the substitution of a generic parameter.
  init(_ substitution: Substitution) {
    unsafe self.word = substitution.bits
    self.kind = 2
  }

  /// A pack, which is for a parameter that is a pack, so it is like metadata
  init(_ pack: PackPointer) {
    unsafe self.word = UInt(bitPattern: pack.rawValue)
    self.kind = 0
  }
}

/// Makes the metadata of a generic type from its descriptor and arguments.
@_silgen_name("_swift_rt_getBoundGeneric")
private func getBoundGeneric(
  _ descriptor: DescriptorPointer, _ arguments: Span<GenericArgument>,
  _ result: inout MetadataPointer?
) -> Int

/// Finds the descriptor for the standard library type or protocol that `letter` is the mangling of.
@_silgen_name("_swift_rt_getStandardDescriptor")
private func getStandardDescriptor(_ letter: UInt8, _ result: inout UInt) -> Int

/// Makes the metadata of the associated type `name` of `base` for the conformance to a protocol.
@_silgen_name("_swift_rt_getDependentMember")
private func getDependentMember(
  _ base: MetadataPointer, _ protocolReference: ProtocolPointer, _ name: Span<UInt8>,
  _ result: inout MetadataPointer?
) -> Int

/// Makes the metadata of a function type with the extended description, parameters and result.
@_silgen_name("_swift_rt_getFunctionFull")
private func getFunctionFull(
  _ parameters: Span<FunctionParameter>, _ function: inout FunctionDescription,
  _ result: inout MetadataPointer?
) -> Int

/// Looks a type up by the names of its contexts, and makes its metadata from the generic arguments.
@_silgen_name("_swift_rt_getNominalByName")
private func getNominalByName(
  _ components: Span<Component>, _ arguments: Span<GenericArgument>,
  _ result: inout MetadataPointer?
) -> Int

/// Looks a protocol up by the names of its contexts.
@_silgen_name("_swift_rt_getProtocolByName")
private func getProtocolByName(
  _ components: Span<Component>, _ result: inout ProtocolPointer?
) -> Int

/// Finds the descriptor of the concurrency type or protocol at `index`, which is there once that
/// library is loaded.
@_silgen_name("_swift_rt_getConcurrencyDescriptor")
private func getConcurrencyDescriptor(
  _ index: Int, _ result: inout UnsafeRawPointer?
) -> Int

/// Whether the reference is to the descriptor of an opaque type.
@_silgen_name("_swift_rt_isOpaqueDescriptorRef")
private func isOpaqueDescriptorRef(_ target: UInt, _ indirect: Bool) -> Bool

/// Finds the metadata of the builtin type that `name` is the two-byte mangling of.
@_silgen_name("_swift_rt_getBuiltinByMangling")
private func getBuiltinByMangling(_ name: Span<UInt8>, _ result: inout MetadataPointer?) -> Int

/// Makes the metadata of a builtin vector of `count` elements.
@_silgen_name("_swift_rt_getBuiltinVector")
private func getBuiltinVector(
  _ element: MetadataPointer, _ count: Int, _ result: inout MetadataPointer?
) -> Int

/// Finds the protocol that an Objective-C protocol reference at `address` is for.
@_silgen_name("_swift_rt_getObjCProtocolFromReference")
private func getObjCProtocolFromReference(
  _ address: UInt, _ result: inout ProtocolPointer?
) -> Int

/// Makes the metadata of a fixed-size array of `count` elements.
@_silgen_name("_swift_rt_getFixedArray")
private func getFixedArray(
  _ count: Int, _ element: MetadataPointer, _ result: inout MetadataPointer?
) -> Int

/// Makes the metadata of an extended existential from its shape and generic arguments.
@_silgen_name("_swift_rt_getExtendedExistential")
private func getExtendedExistential(
  _ shape: UInt, _ unique: Bool, _ arguments: Span<MetadataPointer>,
  _ result: inout MetadataPointer?
) -> Int

/// Makes the metadata of an opaque type from its descriptor, arguments and ordinal.
@_silgen_name("_swift_rt_getOpaque")
private func getOpaque(
  _ target: UInt, _ indirect: Bool, _ arguments: Span<GenericArgument>, _ ordinal: UInt,
  _ result: inout MetadataPointer?
) -> Int

/// Makes a pack of the metadata of `elements`.
@_silgen_name("_swift_rt_getPack")
private func getPack(_ elements: Span<MetadataPointer>, _ result: inout PackPointer?) -> Int

/// How many elements a pack has, or -1
@_silgen_name("_swift_rt_getPackCount")
private func getPackCount(_ pack: PackPointer) -> Int

/// The metadata of an element of a pack
@_silgen_name("_swift_rt_getPackElement")
private func getPackElement(_ pack: PackPointer, _ index: Int) -> MetadataPointer?

/// Finds what the lookup's substitution function gives for the generic parameter at `depth` and
/// `index`.
@_silgen_name("_swift_rt_substGenericParameter")
private func substGenericParameter(
  _ substitution: UnsafeRawPointer, _ depth: UInt32, _ index: UInt32,
  _ result: inout UInt
) -> Int

/// Finds the protocol that the reference to a protocol descriptor is for.
@_silgen_name("_swift_rt_getProtocolFromRef")
private func getProtocolFromRef(
  _ target: UInt, _ indirect: Bool, _ result: inout ProtocolPointer?
) -> Int

/// Makes the existential type of the protocols, with an optional superclass and class bound.
@_silgen_name("_swift_rt_getProtocolComposition")
private func getProtocolComposition(
  _ protocols: Span<ProtocolPointer>, _ superclass: MetadataPointer?, _ classBound: Bool,
  _ result: inout MetadataPointer?
) -> Int

/// Makes the metadata of a plain Swift function type, with the `options` bits, from its parameters
/// and result.
@_silgen_name("_swift_rt_getFunction")
private func getFunction(
  _ parameters: Span<MetadataPointer>, _ result: MetadataPointer, _ options: UInt32,
  _ resultPointer: inout MetadataPointer?
) -> Int

/// Makes the metatype of `instance`.
@_silgen_name("_swift_rt_getMetatype")
private func getMetatype(_ instance: MetadataPointer, _ result: inout MetadataPointer?) -> Int

/// Makes the existential metatype of `instance`.
@_silgen_name("_swift_rt_getExistentialMetatype")
private func getExistentialMetatype(
  _ instance: MetadataPointer, _ result: inout MetadataPointer?
) -> Int

/// A label of an element of a tuple, in the layout that `_swift_rt_getTuple` reads
private struct LabelReference {
  var start: UnsafePointer<UInt8>?
  var length: Int
}

/// Makes the metadata of a tuple from its elements and their labels.
@_silgen_name("_swift_rt_getTuple")
private func getTuple(
  _ elements: Span<MetadataPointer>, _ labels: Span<LabelReference>,
  _ result: inout MetadataPointer?
) -> Int

/// How many contexts, and how many bytes of their names, the builder has room for on the stack of the
/// lookup, which is set up when the lookup starts: more are kept on the heap
private let contextRoomCount = 32
private let nameRoomBytes = 512

/// What `_swift_generatedGetTypeByMangledName` returns if it made the metadata
private let found = 0

/// What it returns if the C++ runtime has to look the name up because the builder doesn't make
/// something in it, and doesn't say why
private let unsupported = -1

/// What it returns if the C++ runtime has to look the name up because the demangler can't read it
private let unreadable = -2

/// Why the builder didn't make a type, when it says: the lookup returns `failureBase - rawValue`,
/// and the name isn't looked up by the C++ runtime then
private enum Failure: UInt8 {
  /// The builder wasn't asked, or doesn't say
  case none = 0
  /// A kind of type that metadata isn't made of, such as a sugared type or a type of SIL
  case unsupported
  /// A type or protocol that isn't there
  case notFound
  /// A name that isn't of a type, or isn't whole
  case invalid
  /// Something that the runtime didn't accept, such as a generic requirement that isn't met
  case rejected
}
private let failureBase = -2

/// What a context that is found by its name is
private enum ContextKind: UInt {
  case module = 0
  case structure = 1
  case `class` = 2
  case `enum` = 3
  /// Another kind of type
  case other = 4
  case `protocol` = 5
  case typeAlias = 6
  /// An extension, which has the type that it extends
  case `extension` = 7
}

/// A module, or a type or protocol in a module or in another type, that is found by its name.  What
/// it keeps are 32-bit numbers, so that the room for 32 of them fits in the 1,024 bytes that
/// `withUnsafeTemporaryAllocation` keeps on the stack: a bigger one would have it on the heap, for
/// every lookup.
private struct Context {
  var kind: ContextKind
  private var _parent: Int32
  private var _extended: Int32
  private var _nameStart: Int32
  private var _nameLength: Int32
  private var _relatedStart: Int32
  private var _relatedLength: Int32

  /// Records a context with the name and related-name locations that it is given.
  init(
    kind: ContextKind, parent: Int, extended: Int = -1, nameStart: Int, nameLength: Int,
    relatedStart: Int = 0, relatedLength: Int = 0
  ) {
    self.kind = kind
    _parent = Int32(truncatingIfNeeded: parent)
    _extended = Int32(truncatingIfNeeded: extended)
    _nameStart = Int32(truncatingIfNeeded: nameStart)
    _nameLength = Int32(truncatingIfNeeded: nameLength)
    _relatedStart = Int32(truncatingIfNeeded: relatedStart)
    _relatedLength = Int32(truncatingIfNeeded: relatedLength)
  }

  /// What it is in, which is the index of a context, or -1 for a module
  var parent: Int { Int(_parent) }
  /// What an extension extends, which is the index of a context, or -1
  var extended: Int { Int(_extended) }
  /// Where its name is in the bytes that the builder keeps, and how long it is
  var nameStart: Int { Int(_nameStart) }
  var nameLength: Int { Int(_nameLength) }
  /// The tag of a name that is of a related entity, which is where it is and how long it is, or none
  var relatedStart: Int { Int(_relatedStart) }
  var relatedLength: Int { Int(_relatedLength) }
}

/// A context in the layout that `_swift_rt_getNominalByName` reads, which has `kind` as the
/// `GeneratedLookupComponent` of the runtime has it.  What a component is in, and what an extension
/// extends, are the indexes of components before it, and which of the arguments it has is where they
/// start and how many there are.
private struct Component {
  private var kind: UInt
  var name: UnsafePointer<UInt8>?
  var length: Int
  var related: UnsafePointer<UInt8>?
  var relatedLength: Int
  var parent: Int
  var extended: Int
  var argumentStart: Int
  var argumentCount: Int

  /// Fills in a component from the fields that it is given.
  init(
    kind: ContextKind, name: UnsafePointer<UInt8>?, length: Int, related: UnsafePointer<UInt8>?,
    relatedLength: Int, parent: Int, extended: Int, argumentStart: Int, argumentCount: Int
  ) {
    self.kind = kind.rawValue
    self.name = name
    self.length = length
    self.related = related
    self.relatedLength = relatedLength
    self.parent = parent
    self.extended = extended
    self.argumentStart = argumentStart
    self.argumentCount = argumentCount
  }
}

/// Tells the runtime that a lookup used memory on the heap.
@_silgen_name("_swift_rt_noteSpill")
private func noteSpill()

/// Elements that are kept in room on the stack of the lookup until there are more than it has, and
/// then in memory on the heap.  The room is not set up, so that it costs nothing if it isn't used, and
/// nor does the heap, which is only asked for when it is needed: it has to be let go of with
/// `releaseSpill`, which the lookup does when it is done.
@unsafe
private struct SpillingBuffer<Element: BitwiseCopyable> {
  private let room: UnsafeMutableBufferPointer<Element>
  private var inRoom = 0
  private var spill: UnsafeMutablePointer<Element>? = nil
  private var spillCount = 0
  private var spillCapacity = 0

  /// Starts empty, with `room` for the first elements.
  init(room: UnsafeMutableBufferPointer<Element>) {
    unsafe self.room = room
  }

  /// Adds `element` at the end, using the heap once the room is full.
  mutating func append(_ element: Element) {
    if inRoom < room.count {
      unsafe room[inRoom] = element
      inRoom += 1
      return
    }
    if spillCount == spillCapacity { grow() }
    unsafe spill.unsafelyUnwrapped[spillCount] = element
    spillCount += 1
  }

  /// Makes the heap memory bigger, at least twice as big.
  private mutating func grow() {
    if spillCapacity == 0 { noteSpill() }
    let capacity = max(spillCapacity * 2, 16)
    let bigger = UnsafeMutablePointer<Element>.allocate(capacity: capacity)
    if let spill = unsafe spill {
      unsafe bigger.moveInitialize(from: spill, count: spillCount)
      unsafe spill.deallocate()
    }
    unsafe spill = bigger
    spillCapacity = capacity
  }

  subscript(index: Int) -> Element {
    return index < inRoom ? unsafe room[index] : unsafe spill.unsafelyUnwrapped[index - inRoom]
  }

  /// Frees the heap memory and empties what was kept in it.
  mutating func releaseSpill() {
    unsafe spill?.deallocate()
    unsafe spill = nil
    spillCount = 0
    spillCapacity = 0
  }
}

/// The bytes of names, each of which is kept whole: in room on the stack of the lookup if it fits in what is
/// left of it, and if not in memory on the heap, which has to be let go of with `releaseSpill`.  What `add`
/// says is where it is, which `withPointers` gives the pointer to.
@unsafe
private struct NameStore {
  private let room: UnsafeMutableBufferPointer<UInt8>
  private var inRoom = 0
  private var spill: UnsafeMutablePointer<UInt8>? = nil
  private var spillCount = 0
  private var spillCapacity = 0

  /// Starts empty, with `room` for the first bytes.
  init(room: UnsafeMutableBufferPointer<UInt8>) {
    unsafe self.room = room
  }

  /// Copies `bytes` in and returns where they start, using the heap if they don't fit in the room.
  mutating func add(_ bytes: Span<UInt8>) -> Int {
    if inRoom + bytes.count <= room.count {
      let start = inRoom
      var destination = unsafe room.mutableSpan
      for k in 0..<bytes.count { destination[start + k] = bytes[k] }
      inRoom += bytes.count
      return start
    }
    if spillCount + bytes.count > spillCapacity { grow(toHold: spillCount + bytes.count) }
    let start = room.count + spillCount
    let heap = unsafe UnsafeMutableBufferPointer(start: spill, count: spillCapacity)
    var destination = unsafe heap.mutableSpan
    for k in 0..<bytes.count { destination[spillCount + k] = bytes[k] }
    spillCount += bytes.count
    return start
  }

  /// Makes the heap memory big enough for `needed` bytes, keeping what is there.
  private mutating func grow(toHold needed: Int) {
    if spillCapacity == 0 { noteSpill() }
    let capacity = max(needed, spillCapacity * 2, 64)
    let bigger = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
    if let spill = unsafe spill {
      unsafe bigger.moveInitialize(from: spill, count: spillCount)
      unsafe spill.deallocate()
    }
    unsafe spill = bigger
    spillCapacity = capacity
  }

  /// Gives `body` a function that makes the pointer to the bytes that `add` said where were
  func withPointers<R>(_ body: ((Int) -> UnsafePointer<UInt8>?) -> R) -> R {
    let capacity = room.count
    let roomBase = unsafe room.baseAddress
    let spillBase = unsafe spill
    return body { start in
      if start < capacity { return unsafe roomBase.map { UnsafePointer($0 + start) } }
      return unsafe spillBase.map { UnsafePointer($0 + (start - capacity)) }
    }
  }

  /// Frees the heap memory and empties what was kept in it.
  mutating func releaseSpill() {
    unsafe spill?.deallocate()
    unsafe spill = nil
    spillCount = 0
    spillCapacity = 0
  }
}

/// How a function type is called
private enum FunctionConvention: UInt32 {
  case swift = 0
  case block = 1
  case thin = 2
  case c = 3
}

/// How a function type is differentiable, if it is
private enum FunctionDifferentiability: UInt32 {
  case none = 0
  case forward = 1
  case reverse = 2
  case normal = 3
  case linear = 4
}

/// What a function type is, besides its convention and how it is differentiable, which are in the bits that
/// `_swift_rt_getFunctionFull` reads
private struct FunctionBits: OptionSet {
  var rawValue: UInt32

  static let `throws` = FunctionBits(rawValue: 1)
  static let async = FunctionBits(rawValue: 2)
  static let sendable = FunctionBits(rawValue: 4)
  static let escaping = FunctionBits(rawValue: 8)
  static let isolatedAny = FunctionBits(rawValue: 16)
  static let nonisolatedNonsending = FunctionBits(rawValue: 32)
  static let sendingResult = FunctionBits(rawValue: 64)
  static let typedThrows = FunctionBits(rawValue: 128)
  static let calledOnce = FunctionBits(rawValue: 256)
  static let calledAtMostOnce = FunctionBits(rawValue: 512)
}

/// What a function type is besides its parameters and result
private struct FunctionShape {
  var convention: FunctionConvention = .swift
  var differentiability: FunctionDifferentiability = .none
  var bits: FunctionBits = []
  var globalActor: BuiltValue? = nil
  var thrownError: BuiltValue? = nil
}

/// How a parameter of a function type is passed, and what it is, which are the bits that
/// `_swift_rt_getFunctionFull` reads
private struct ParameterFlags: OptionSet {
  var rawValue: UInt

  static let `inout` = ParameterFlags(rawValue: 1)
  static let borrowing = ParameterFlags(rawValue: 2)
  static let consuming = ParameterFlags(rawValue: 4)
  static let noDerivative = ParameterFlags(rawValue: 8)
  static let isolated = ParameterFlags(rawValue: 16)
  static let sending = ParameterFlags(rawValue: 32)
  static let autoclosure = ParameterFlags(rawValue: 64)
  static let variadic = ParameterFlags(rawValue: 128)
}

/// A parameter of a function type, in the layout that `_swift_rt_getFunctionFull` reads
private struct FunctionParameter {
  var type: MetadataPointer
  var flags: ParameterFlags
}

/// A function type in the layout that `_swift_rt_getFunctionFull` reads
private struct FunctionDescription {
  var result: MetadataPointer
  var globalActor: MetadataPointer?
  var thrownError: MetadataPointer?
  var convention: UInt32
  var differentiability: UInt32
  var bits: UInt32
}

/// What the builder keeps of a type that has a pack that is substituted for a parameter in it, as
/// the pattern of a pack expansion is made once for each element of the pack, and the type is
/// only known to be the pattern when the expansion has been read.  Its operands can be other
/// operations.
private enum Operation {
  /// The pack, which is what the parameter is substituted by
  case parameter(PackPointer)
  case bound(descriptor: BuiltValue, arguments: [BuiltValue])
  case tuple(elements: [BuiltValue], labels: [[UInt8]?])
  case function(
    parameters: [BuiltValue], flags: [ParameterFlags], result: BuiltValue, shape: FunctionShape)
  case metatype(BuiltValue)
  case existentialMetatype(BuiltValue)
  case member(base: BuiltValue, name: [UInt8], protocolValue: BuiltValue)
  /// A type that is found by its name, and the arguments of the types that it is in, from the
  /// outermost, with how many each of the levels has
  case named(context: Int, arguments: [BuiltValue], levels: [Int])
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

  /// Why the builder said no, which is the first reason that it gave, kept where the lookup can read it
  private let failure: UnsafeMutablePointer<Failure>

  /// Records `reason` if there is none yet, and returns nil.
  private func decline<T>(_ reason: Failure) -> T? {
    if unsafe failure.pointee == .none { unsafe failure.pointee = reason }
    return nil
  }

  /// How the type is held, which is the bits of `TypeReferenceOwnership` that the lookup gives
  /// back: 1 is weak, 2 is unowned and 4 is unmanaged
  var ownership: UInt8 = 0

  /// What isn't made yet because of a pack, which a `BuiltValue` of the kind `deferred` is the index of
  private var operations: [Operation] = []

  /// The modules and the types and protocols that are found by their names, which a `BuiltValue` of the
  /// kind `context` is the index of, and the bytes of their names.  The room for the first of them is on
  /// the stack of the lookup, and the rest are on the heap.
  private var contexts: SpillingBuffer<Context>
  private var contextCount = 0
  private var names: NameStore

  /// Starts a builder that keeps contexts and names in the given room and records failures in
  /// `failure`.
  init(
    substitution: UnsafeRawPointer?, failure: UnsafeMutablePointer<Failure>, contextRoom: UnsafeMutableBufferPointer<Context>,
    nameRoom: UnsafeMutableBufferPointer<UInt8>
  ) {
    unsafe self.substitution = substitution
    unsafe self.failure = failure
    unsafe self.contexts = SpillingBuffer(room: contextRoom)
    unsafe self.names = NameStore(room: nameRoom)
  }

  /// Whether there are types or protocols that are found by their names, which aren't looked up yet
  var hasNamedTypes: Bool { return contextCount > 0 }

  /// The context at `index`.
  private func context(_ index: Int) -> Context {
    return contexts[index]
  }

  /// Lets go of the memory on the heap that the names have, if they have any
  mutating func releaseSpill() {
    contexts.releaseSpill()
    names.releaseSpill()
  }

  /// Keeps a context, which has its name copied, and says what it is
  private mutating func addContext(
    kind: ContextKind, parent: Int, extended: Int = -1, name: Span<UInt8>,
    related: Span<UInt8>? = nil
  ) -> BuiltValue? {
    let start = names.add(name)
    var relatedStart = 0
    var relatedLength = 0
    if let related {
      relatedStart = names.add(related)
      relatedLength = related.count
    }
    contexts.append(Context(
      kind: kind, parent: parent, extended: extended, nameStart: start, nameLength: name.count,
      relatedStart: relatedStart, relatedLength: relatedLength))
    contextCount += 1
    return .context(contextCount - 1)
  }

  /// Keeps a context of `kind` in `parent` with the name given, or fails if the parent isn't a
  /// context or the name isn't a plain or related one.
  private mutating func add(
    kind: ContextKind, parent: BuiltValue, name: borrowing _Demangler.DeclName
  ) -> BuiltValue? {
    guard case .context(let parentIndex) = parent else { return nil }
    switch name {
      case .plain(let name):
        return addContext(kind: kind, parent: parentIndex, name: name.span)
      case .related(let name, let tag):
        // A type that the Clang importer makes, which has a tag
        return addContext(kind: kind, parent: parentIndex, name: name.span, related: tag.span)
      default: return decline(.invalid)
    }
  }

  /// An extension of a type, which has the module that it is in.  Its generic signature is not used
  /// by the C++ lookup, so it isn't here.
  mutating func extensionContext(extended: BuiltValue, module: BuiltValue) -> BuiltValue? {
    guard case .context(let extendedIndex) = extended, case .context(let moduleIndex) = module,
      context(moduleIndex).kind == .module
    else { return nil }
    return addContext(
      kind: .extension, parent: moduleIndex, extended: extendedIndex, name: Span())
  }

  /// Makes an extension context that ignores the generic signature.
  mutating func extensionContext(
    extended: BuiltValue, module: BuiltValue, signature: BuiltValue
  ) -> BuiltValue? {
    return extensionContext(extended: extended, module: module)
  }

  /// Keeps a module context with the given name.
  mutating func module(name: borrowing _Demangler.Name) -> BuiltValue? {
    return addContext(kind: .module, parent: -1, name: name.span)
  }

  /// Keeps a context for a type of `kind` in `parent`, which is found by its name later.
  mutating func nominal(
    kind: _Demangler.NominalKind, parent: BuiltValue, name: borrowing _Demangler.DeclName
  ) -> BuiltValue? {
    switch kind {
      case .structure: return add(kind: .structure, parent: parent, name: name)
      case .class: return add(kind: .class, parent: parent, name: name)
      case .enum: return add(kind: .enum, parent: parent, name: name)
      case .other: return add(kind: .other, parent: parent, name: name)
    }
  }

  /// A protocol, which is written as the name of one, and the type of one, which is the same
  mutating func `protocol`(parent: BuiltValue, name: borrowing _Demangler.DeclName) -> BuiltValue? {
    return add(kind: .protocol, parent: parent, name: name)
  }

  /// Keeps a context for a protocol in `parent`.
  mutating func protocolType(parent: BuiltValue, name: borrowing _Demangler.DeclName) -> BuiltValue? {
    return add(kind: .protocol, parent: parent, name: name)
  }

  /// Keeps a context for a type alias in `parent`.
  mutating func typeAlias(parent: BuiltValue, name: borrowing _Demangler.DeclName) -> BuiltValue? {
    return add(kind: .typeAlias, parent: parent, name: name)
  }

  /// Marks the type as weak and returns `base`.
  mutating func weakStorage(_ base: BuiltValue) -> BuiltValue? {
    ownership |= 1
    return base
  }

  /// Marks the type as unowned and returns `base`.
  mutating func unownedStorage(_ base: BuiltValue) -> BuiltValue? {
    ownership |= 2
    return base
  }

  /// Marks the type as unmanaged and returns `base`.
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
        if base.isDeferred {
          return record(.member(base: base, name: bytes, protocolValue: protocolValue))
        }
        return makeMember(of: base, bytes, protocolValue)
    }
  }

  /// Makes the associated type `name` of `base`.
  mutating func dependentMember(
    base: BuiltValue, member name: borrowing _Demangler.AssocTypeName<BuiltValue>
  ) -> BuiltValue? {
    return member(of: base, name)
  }

  /// Makes the associated type of `base` for each of `members` in turn, each in the one before.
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

  /// Fails, recording that the kind of type isn't supported.
  func other() -> BuiltValue? { return decline(.unsupported) }

  /// The metadata of what a value is, which for a protocol is the existential type of it
  /// The pack that says how many elements something that is made for each element of a pack has: the
  /// first pack that it is made of
  private func countingPack(of value: BuiltValue) -> PackPointer? {
    guard case .deferred(let index, _) = value else { return nil }
    switch operations[index] {
      case .parameter(let pack): return pack
      case .member(let base, _, _): return countingPack(of: base)
      case .metatype(let instance), .existentialMetatype(let instance): return countingPack(of: instance)
      case .bound(_, let arguments), .named(_, let arguments, _):
        for argument in arguments { if let pack = countingPack(of: argument) { return pack } }
        return nil
      case .tuple(let elements, _):
        for element in elements { if let pack = countingPack(of: element) { return pack } }
        return nil
      case .function(let parameters, _, let result, _):
        for parameter in parameters { if let pack = countingPack(of: parameter) { return pack } }
        return countingPack(of: result)
    }
  }

  /// What a name of a pack or of an integer is, as the bits that `MetadataPackOrValue` has: a pack has
  /// its pointer, with the low bit set, and an integer is itself
  func packOrValueBits(of value: BuiltValue, isValue: Bool) -> UInt? {
    // Something that is made for each element of a pack, such as the associated type of each of them,
    // is a pack of what is made
    if !isValue, case .deferred(let index, _) = value {
      if case .parameter = operations[index] {} else {
        guard let counted = countingPack(of: value), let elements = packElements(counted) else {
          return decline(.invalid)
        }
        var made: [MetadataPointer] = []
        for lane in 0..<elements.count {
          guard let element = evaluate(value, lane: lane), !element.isExpansion,
            let metadata = type(of: element)
          else { return decline(.invalid) }
          made.append(metadata)
        }
        guard let pack = makePack(made) else { return nil }
        return UInt(bitPattern: unsafe pack.rawValue)
      }
    }
    guard let value = evaluate(value, lane: nil) else { return decline(.invalid) }
    switch value {
      case .integer(let integer) where isValue:
        return UInt(bitPattern: integer)
      case .parameter(let substitution):
        // A value is what is given for a parameter, whatever bits it has, and a pack has the low bit
        if isValue { return unsafe substitution.bits }
        return unsafe substitution.bits & 1 == 1 ? substitution.bits : decline(.invalid)
      case .pack(let pack) where !isValue:
        return UInt(bitPattern: unsafe pack.rawValue)
      default:
        return decline(.invalid)
    }
  }

  /// The metadata that `value` is, or nil with a failure if it can't be made.
  func type(of value: BuiltValue) -> MetadataPointer? {
    guard let value = evaluate(value, lane: nil) else { return decline(.invalid) }
    if let protocolReference = value.protocolReference {
      return composition(of: protocolReference)
    }
    return value.metadata
  }

  /// Keeps `operation` to be made later and returns a deferred value for it.
  private mutating func record(_ operation: Operation) -> BuiltValue {
    operations.append(operation)
    return .deferred(operations.count - 1, isAutoclosure: false)
  }

  /// Whether any value of the list is deferred.
  private func isDeferred(_ list: borrowing _Demangler.List<BuiltValue>) -> Bool {
    var i = 0
    while i < list.count {
      if list[i].isDeferred { return true }
      i += 1
    }
    return false
  }

  /// The numbers of the list, as an array.
  private func levels(of list: borrowing _Demangler.List<Int>) -> [Int] {
    var levels: [Int] = []
    var i = 0
    while i < list.count {
      levels.append(list[i])
      i += 1
    }
    return levels
  }

  /// The values of the list, as an array.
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
    let index: Int
    switch value {
      case .context(let context): return resolve(context: context)
      case .deferred(let operation, _): index = operation
      default: return value
    }
    switch operations[index] {
      case .named(let context, let arguments, let levels):
        guard let evaluated = evaluate(all: arguments, lane: lane) else { return decline(.invalid) }
        return makeNamed(context, arguments: evaluated, levels: levels)
      case .parameter(let pack):
        guard let lane else { return .parameter(unsafe Substitution(pack)) }
        guard let elements = packElements(pack), lane < elements.count else { return decline(.invalid) }
        return BuiltValue(elements[lane])
      case .bound(let descriptor, let arguments):
        guard let evaluated = evaluate(all: arguments, lane: lane) else { return decline(.invalid) }
        return makeBound(descriptor, evaluated)
      case .tuple(let elements, let labels):
        guard let evaluated = evaluate(all: elements, lane: lane) else { return decline(.invalid) }
        return makeTuple(evaluated, labels)
      case .function(let parameters, let flags, let result, var shape):
        guard let evaluated = evaluate(all: parameters, lane: lane),
          let result = evaluate(result, lane: lane)
        else { return decline(.invalid) }
        if let globalActor = shape.globalActor {
          guard let evaluatedActor = evaluate(globalActor, lane: lane) else { return decline(.invalid) }
          shape.globalActor = evaluatedActor
        }
        if let thrownError = shape.thrownError {
          guard let evaluatedError = evaluate(thrownError, lane: lane) else { return decline(.invalid) }
          shape.thrownError = evaluatedError
        }
        return makeFunction(evaluated, flags, result, shape)
      case .metatype(let instance):
        guard let instance = evaluate(instance, lane: lane) else { return decline(.invalid) }
        return makeMetatype(instance)
      case .existentialMetatype(let instance):
        guard let instance = evaluate(instance, lane: lane) else { return decline(.invalid) }
        return makeExistentialMetatype(instance)
      case .member(let base, let name, let protocolValue):
        guard let base = evaluate(base, lane: lane) else { return decline(.invalid) }
        return makeMember(of: base, name, protocolValue)
    }
  }

  /// Evaluates each value for `lane`, or returns nil if one fails.
  private func evaluate(all values: [BuiltValue], lane: Int?) -> [BuiltValue]? {
    var result: [BuiltValue] = []
    for value in values {
      guard let evaluated = evaluate(value, lane: lane) else { return decline(.invalid) }
      result.append(evaluated)
    }
    return result
  }

  /// The metadata of the elements of a pack
  private func packElements(_ pack: PackPointer) -> [MetadataPointer]? {
    let count = unsafe getPackCount(pack)
    guard count >= 0 else { return nil }
    var elements: [MetadataPointer] = []
    elements.reserveCapacity(count)
    for index in 0..<count {
      guard let element = unsafe getPackElement(pack, index) else { return nil }
      elements.append(element)
    }
    return elements
  }

  /// The metadata that each element of a list is for a type that has them, in which a pack that
  /// is expanded is the elements that it is made of
  private func spliced(_ values: [BuiltValue]) -> [(metadata: MetadataPointer, index: Int)]? {
    var result: [(metadata: MetadataPointer, index: Int)] = []
    for (index, value) in values.enumerated() {
      if case .expansion(let pack) = value {
        guard let elements = packElements(pack) else { return decline(.invalid) }
        for element in elements { result.append((element, index)) }
      } else {
        guard let metadata = type(of: value) else { return decline(.invalid) }
        result.append((metadata, index))
      }
    }
    return result
  }

  /// How many components the context at `index` takes: itself, what it is in, and what it extends
  private func size(of index: Int) -> Int {
    let link = context(index)
    var size = 1
    if link.parent >= 0 { size += self.size(of: link.parent) }
    if link.kind == .extension, link.extended >= 0 { size += self.size(of: link.extended) }
    return size
  }

  /// What a context is without generic arguments: the metadata of a type, or the protocol
  private func resolve(context index: Int) -> BuiltValue? {
    if context(index).kind == .protocol {
      return withComponents(of: index, arguments: Span(), levels: Span()) { components, _ in
        var result: ProtocolPointer? = nil
        guard unsafe getProtocolByName(components, &result) == 0, let result else { return decline(.notFound) }
        return BuiltValue(result)
      }
    }
    return makeNamed(index, arguments: Span(), levels: Span())
  }

  /// The metadata of a type that is found by its name, in which each type that it is in has the
  /// arguments of a level: `levels` is how many each of them has, from the outermost, and the
  /// innermost types have them if there are fewer levels than types
  private func makeNamed(
    _ index: Int, arguments: Span<BuiltValue>, levels: Span<Int>
  ) -> BuiltValue? {
    return withComponents(of: index, arguments: arguments, levels: levels) {
      components, arguments in
      var result: MetadataPointer? = nil
      guard unsafe getNominalByName(components, arguments, &result) == 0, let result
      else { return decline(.notFound) }
      return BuiltValue(result)
    }
  }

  /// Makes the metadata of a named type, with arrays for the arguments and levels.
  private func makeNamed(_ index: Int, arguments: [BuiltValue], levels: [Int]) -> BuiltValue? {
    return makeNamed(index, arguments: arguments.span, levels: levels.span)
  }

  /// Puts the component of the context at `index` after the ones of what it is in and what it extends,
  /// which it says the places of.  A type that has lists of arguments has them from the innermost
  /// list, and what it is in has the next, as the C++ demangler gives them: `levels` is the
  /// size of each, from the outermost, and `listIndex` is how many have been given.
  private func appendComponents(
    of index: Int, levels: Span<Int>, listIndex: Int, listsUsed: inout Int,
    pointer: (Int) -> UnsafePointer<UInt8>?, into components: inout OutputSpan<Component>
  ) -> Int {
    let link = context(index)
    var argumentStart = 0
    var argumentCount = 0
    var next = listIndex
    if link.kind != .module && link.kind != .extension && listIndex < levels.count {
      let group = levels.count - 1 - listIndex
      for earlier in 0..<group { argumentStart += levels[earlier] }
      argumentCount = levels[group]
      next += 1
    }
    listsUsed = max(listsUsed, next)
    var parent = -1
    var extended = -1
    if link.parent >= 0 {
      // What is in an extension has the lists that come after its own
      parent = appendComponents(
        of: link.parent, levels: levels, listIndex: next, listsUsed: &listsUsed, pointer: pointer,
        into: &components)
    }
    if link.kind == .extension, link.extended >= 0 {
      extended = appendComponents(
        of: link.extended, levels: levels, listIndex: next, listsUsed: &listsUsed, pointer: pointer,
        into: &components)
    }
    components.append(Component(
      kind: link.kind, name: link.nameLength == 0 ? nil : pointer(link.nameStart),
      length: link.nameLength,
      related: link.relatedLength == 0 ? nil : pointer(link.relatedStart),
      relatedLength: link.relatedLength, parent: parent, extended: extended,
      argumentStart: argumentStart, argumentCount: argumentCount))
    return components.count - 1
  }

  /// Calls `body` with the components of the context at `index`, which is the last, and of what it is
  /// in, and with the arguments of them
  private func withComponents(
    of index: Int, arguments: Span<BuiltValue>, levels: Span<Int>,
    _ body: (Span<Component>, Span<GenericArgument>) -> BuiltValue?
  ) -> BuiltValue? {
    var total = 0
    for i in 0..<levels.count {
      guard levels[i] >= 0 else { return nil }
      total += levels[i]
    }
    guard total == arguments.count else { return nil }

    return names.withPointers { pointer in
      withTemporaryAllocation(
        of: GenericArgument.self, capacity: arguments.count
      ) { (converted: inout OutputSpan<GenericArgument>) -> BuiltValue? in
        for i in 0..<arguments.count {
          guard let argument = genericArgument(of: arguments[i]) else { return decline(.invalid) }
          converted.append(argument)
        }
        return withTemporaryAllocation(
          of: Component.self, capacity: size(of: index)
        ) { (components: inout OutputSpan<Component>) -> BuiltValue? in
          var listsUsed = 0
          _ = appendComponents(
            of: index, levels: levels, listIndex: 0, listsUsed: &listsUsed, pointer: pointer,
            into: &components)
          // Every list has to be for something, as for the C++ demangler
          guard listsUsed == levels.count else { return nil }
          return body(components.span, converted.span)
        }
      }
    }
  }

  /// What a value is as the argument of a generic type
  private func genericArgument(of argument: BuiltValue) -> GenericArgument? {
    switch argument {
      case .integer(let value): return GenericArgument(integer: value)
      case .parameter(let substitution): return GenericArgument(substitution)
      case .descriptor, .expansion, .deferred, .shape, .opaqueDescriptor: return nil
      case .pack(let pack): return GenericArgument(pack)
      case .type, .protocol, .context:
        guard let metadata = type(of: argument) else { return decline(.invalid) }
        return GenericArgument(metadata)
    }
  }

  /// Makes the metadata of a generic type from its descriptor, or nil if `descriptor` isn't one or
  /// the runtime rejects it.
  private func makeBound(_ descriptor: BuiltValue, _ arguments: [BuiltValue]) -> BuiltValue? {
    guard case .descriptor(let descriptor) = descriptor else { return nil }
    return withTemporaryAllocation(
      of: GenericArgument.self, capacity: arguments.count
    ) { (converted: inout OutputSpan<GenericArgument>) -> BuiltValue? in
      for argument in arguments {
        guard let argument = genericArgument(of: argument) else { return decline(.invalid) }
        converted.append(argument)
      }
      var result: MetadataPointer? = nil
      guard unsafe getBoundGeneric(descriptor, converted.span, &result) == 0, let result
      else { return decline(.rejected) }
      return BuiltValue(result)
    }
  }

  /// Makes a tuple of `elements`, with `labels` for them by index of the element before any pack is
  /// spliced in.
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
    let status = bytes.withUnsafeBufferPointer { bytes in
      let references = spans.map { span in
        unsafe LabelReference(
          start: span.length == 0 ? nil : bytes.baseAddress.map { $0 + span.offset },
          length: span.length)
      }
      return unsafe getTuple(metadata.span, references.span, &result)
    }
    guard status == 0, let result else { return decline(.rejected) }
    return BuiltValue(result)
  }

  /// Makes a function type from its parameters, their flags, the result and the shape, with the
  /// packs spliced in.
  private func makeFunction(
    _ parameters: [BuiltValue], _ flags: [ParameterFlags], _ result: BuiltValue,
    _ shape: FunctionShape
  ) -> BuiltValue? {
    guard let types = spliced(parameters), let resultType = type(of: result) else { return decline(.invalid) }
    var globalActor: MetadataPointer? = nil
    if let actor = shape.globalActor {
      guard let metadata = type(of: actor) else { return decline(.invalid) }
      globalActor = metadata
    }
    var thrownError: MetadataPointer? = nil
    if let error = shape.thrownError {
      guard let metadata = type(of: error) else { return decline(.invalid) }
      thrownError = metadata
    }
    var description = FunctionDescription(
      result: resultType, globalActor: globalActor, thrownError: thrownError,
      convention: shape.convention.rawValue, differentiability: shape.differentiability.rawValue,
      bits: shape.bits.rawValue)
    let converted = types.map { FunctionParameter(type: $0.metadata, flags: flags[$0.index]) }
    var made: MetadataPointer? = nil
    guard unsafe getFunctionFull(converted.span, &description, &made) == 0, let made else {
      return decline(.rejected)
    }
    return BuiltValue(made)
  }

  /// Makes the metatype of `instance`, or fails if the runtime rejects it.
  private func makeMetatype(_ instance: BuiltValue) -> BuiltValue? {
    guard let instance = type(of: instance) else { return decline(.invalid) }
    var result: MetadataPointer? = nil
    guard unsafe getMetatype(instance, &result) == 0, let result else { return decline(.rejected) }
    return BuiltValue(result)
  }

  /// Makes the existential metatype of `instance`, or fails if the runtime rejects it.
  private func makeExistentialMetatype(_ instance: BuiltValue) -> BuiltValue? {
    guard let instance = type(of: instance) else { return decline(.invalid) }
    var result: MetadataPointer? = nil
    guard unsafe getExistentialMetatype(instance, &result) == 0, let result else { return decline(.rejected) }
    return BuiltValue(result)
  }

  /// Makes the associated type `name` of `base` for the protocol that `protocolValue` is, or fails
  /// if the runtime rejects it.
  private func makeMember(
    of base: BuiltValue, _ name: [UInt8], _ protocolValue: BuiltValue
  ) -> BuiltValue? {
    guard let base = type(of: base),
      let protocolReference = evaluate(protocolValue, lane: nil)?.protocolReference
    else { return decline(.invalid) }
    var result: MetadataPointer? = nil
    guard unsafe getDependentMember(base, protocolReference, name.span, &result) == 0, let result
    else { return decline(.rejected) }
    return BuiltValue(result)
  }

  /// The existential type of one protocol
  private func composition(of protocolReference: ProtocolPointer) -> MetadataPointer? {
    let one: InlineArray<1, ProtocolPointer> = [protocolReference]
    var result: MetadataPointer? = nil
    guard unsafe getProtocolComposition(one.span, nil, false, &result) == 0 else { return decline(.rejected) }
    return result
  }

  /// The existential type of the protocols of a list of values, which have to be protocols, which is
  /// `Any` if there are none
  private func composition(
    of list: borrowing _Demangler.List<BuiltValue>, superclass: MetadataPointer?, classBound: Bool
  ) -> MetadataPointer? {
    return withTemporaryAllocation(
      of: ProtocolPointer.self, capacity: list.count
    ) { (protocols: inout OutputSpan<ProtocolPointer>) -> MetadataPointer? in
      for i in 0..<list.count {
        guard let reference = evaluate(list[i], lane: nil)?.protocolReference else { return decline(.invalid) }
        protocols.append(reference)
      }
      var result: MetadataPointer? = nil
      guard unsafe getProtocolComposition(protocols.span, superclass, classBound, &result) == 0
      else { return decline(.rejected) }
      return result
    }
  }

  /// A type that a descriptor of a nominal type refers to, which has no generic arguments.  The
  /// address is the descriptor, or the pointer to it, which the name has an offset to.
  mutating func nominalFromDescriptor(address: UInt, indirect: Bool) -> BuiltValue? {
    return nominal(DescriptorReference(address: address, isIndirect: indirect))
  }

  /// The metadata of the type that a descriptor is of, or the descriptor if the type is generic
  private func nominal(_ reference: DescriptorReference) -> BuiltValue? {
    var result: UnsafeRawPointer? = nil
    let status = unsafe getMetadataForDescriptorRef(reference.address, reference.isIndirect, &result)
    guard let result = unsafe result else { return nil }
    switch status {
      case 0: return BuiltValue(unsafe MetadataPointer(result))
      case 1: return .descriptor(unsafe DescriptorPointer(result))
      default: return decline(.invalid)
    }
  }

  /// Gives the substitution for the generic parameter, a pack made into an operation, or an empty
  /// one if there is nothing to substitute. Returns nil if the numbers don't fit in 32 bits.
  mutating func genericParameter(depth: Int, index: Int) -> BuiltValue? {
    guard depth >= 0, index >= 0, depth <= Int(UInt32.max), index <= Int(UInt32.max) else {
      return nil
    }
    // With nothing to substitute, as in a generic signature that a name has, it is nothing, which
    // makes a type that has it as an argument fail, as the C++ lookup does, and nothing else
    let none = BuiltValue.parameter(unsafe Substitution(bits: 0))
    guard let substitution = unsafe substitution else { return none }
    var result: UInt = 0
    guard unsafe substGenericParameter(
      substitution, UInt32(depth), UInt32(index), &result) == 0
    else { return none }
    let parameter = unsafe Substitution(bits: result)
    // A pack, which has to be made into its element in a pattern, or a value that has the bit
    // that a pack has
    if let pack = parameter.pack { return record(.parameter(pack)) }
    return .parameter(parameter)
  }

  /// Gives the substitution for the generic parameter.
  mutating func genericParameter(_ parameter: _Demangler.GenericParamIndex) -> BuiltValue? {
    return genericParameter(depth: parameter.depth, index: parameter.index)
  }

  /// A pack that is expanded has the pattern made for each element of the pack that is its count,
  /// as the C++ lookup does, and is spliced into what has it
  mutating func packExpansion(pattern: BuiltValue, count: BuiltValue) -> BuiltValue? {
    let countedPack: PackPointer
    switch evaluate(count, lane: nil) {
      case .some(.parameter(let substitution)):
        guard let pack = substitution.pack else { return nil }
        countedPack = pack
      case .some(.pack(let pack)): countedPack = pack
      default: return decline(.invalid)
    }
    // `repeat each T` is the pack of `T`
    if case .deferred(let index, _) = pattern, case .parameter(let pack) = operations[index],
      unsafe pack.rawValue == countedPack.rawValue
    {
      return .expansion(pack)
    }
    guard let elements = packElements(countedPack) else { return decline(.invalid) }
    var made: [MetadataPointer] = []
    for lane in 0..<elements.count {
      guard let value = evaluate(pattern, lane: lane), !value.isExpansion,
        let metadata = type(of: value)
      else { return decline(.invalid) }
      made.append(metadata)
    }
    guard let pack = makePack(made) else { return nil }
    return .expansion(pack)
  }

  /// A pack of some elements, in which the elements of a pack that is expanded are among them
  mutating func pack(_ elements: borrowing _Demangler.List<BuiltValue>) -> BuiltValue? {
    guard let types = spliced(values(of: elements)), let pack = makePack(types.map { $0.metadata })
    else { return nil }
    return .pack(pack)
  }

  /// Makes a pack of the metadata `elements`, or fails if the runtime rejects it.
  private func makePack(_ elements: [MetadataPointer]) -> PackPointer? {
    var result: PackPointer? = nil
    guard unsafe getPack(elements.span, &result) == 0 else { return decline(.rejected) }
    return result
  }

  /// Makes a fixed-size array, with `count` an integer or a substituted parameter, and fails if it
  /// isn't or the runtime rejects it.
  mutating func builtinFixedArray(count: BuiltValue, element: BuiltValue) -> BuiltValue? {
    // The count is an integer, or a parameter that is substituted by one
    let length: Int
    switch count {
      case .integer(let value): length = value
      case .parameter(let substitution): length = Int(bitPattern: unsafe substitution.bits)
      default: return decline(.invalid)
    }
    guard let element = type(of: element) else { return decline(.invalid) }
    var result: MetadataPointer? = nil
    guard unsafe getFixedArray(length, element, &result) == 0, let result else { return decline(.rejected) }
    return BuiltValue(result)
  }

  /// Makes a builtin vector of `count` elements, which is more than zero, and fails if the runtime
  /// rejects it.
  mutating func builtinVector(element: BuiltValue, count: Int) -> BuiltValue? {
    guard count > 0, let element = type(of: element) else { return decline(.invalid) }
    var result: MetadataPointer? = nil
    guard unsafe getBuiltinVector(element, count, &result) == 0, let result else { return decline(.rejected) }
    return BuiltValue(result)
  }

  /// Finds the Objective-C protocol at `address`, or fails if the runtime rejects it.
  mutating func objcProtocolFromReference(address: UInt) -> BuiltValue? {
    var result: ProtocolPointer? = nil
    guard unsafe getObjCProtocolFromReference(address, &result) == 0, let result else { return decline(.rejected) }
    return BuiltValue(result)
  }

  /// What a generic signature is, which the C++ lookup reads the type after and doesn't use
  mutating func genericSignature(
    markers: borrowing _Demangler.List<_Demangler.GenericParamMarker<BuiltValue>>,
    requirements: borrowing _Demangler.List<_Demangler.Requirement<BuiltValue>>,
    counts: borrowing _Demangler.GenericParamCounts
  ) -> BuiltValue? {
    return .integer(0)
  }

  /// A type that is in a generic signature is the type: the C++ lookup doesn't use the signature
  mutating func dependentGenericType(signature: BuiltValue, type: BuiltValue) -> BuiltValue? {
    return type
  }

  /// Keeps the address of a shape, and whether it is the unique one, as a value.
  mutating func existentialShape(address: UInt, unique: Bool) -> BuiltValue? {
    return .shape(ShapePointer(address: address, isUnique: unique))
  }

  /// Makes an extended existential from the shape and the arguments, which are all types.
  mutating func extendedExistential(
    shape: BuiltValue, arguments: borrowing _Demangler.List<BuiltValue>
  ) -> BuiltValue? {
    guard case .shape(let shape) = shape else { return nil }
    return withTemporaryAllocation(
      of: MetadataPointer.self, capacity: arguments.count
    ) { (metadata: inout OutputSpan<MetadataPointer>) -> BuiltValue? in
      for i in 0..<arguments.count {
        guard let argument = type(of: arguments[i]) else { return decline(.invalid) }
        metadata.append(argument)
      }
      var result: MetadataPointer? = nil
      guard unsafe getExtendedExistential(
        shape.address, shape.isUnique, metadata.span, &result) == 0, let result
      else { return decline(.rejected) }
      return BuiltValue(result)
    }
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

  /// Keeps the reference to an opaque type descriptor as a value.
  mutating func opaqueFromDescriptor(address: UInt, indirect: Bool) -> BuiltValue? {
    return .opaqueDescriptor(DescriptorReference(address: address, isIndirect: indirect))
  }

  /// Makes the opaque type of the descriptor, with `arguments` and the ordinal `index`, or nil if
  /// `decl` isn't an opaque descriptor.
  private func opaque(
    _ decl: BuiltValue, arguments: Span<GenericArgument>, _ index: Int
  ) -> BuiltValue? {
    guard case .opaqueDescriptor(let reference) = decl, index >= 0 else { return nil }
    var result: MetadataPointer? = nil
    guard unsafe getOpaque(
      reference.address, reference.isIndirect, arguments, UInt(index), &result) == 0, let result
    else { return decline(.rejected) }
    return BuiltValue(result)
  }

  /// Makes the opaque type without generic arguments.
  mutating func opaqueType(decl: BuiltValue, index: Int) -> BuiltValue? {
    return opaque(decl, arguments: Span(), index)
  }

  /// Makes the opaque type with the generic arguments, which are converted to the runtime's layout.
  mutating func opaqueTypeWithArguments(
    decl: BuiltValue, arguments: borrowing _Demangler.GenericArguments<BuiltValue>, index: Int
  ) -> BuiltValue? {
    return withTemporaryAllocation(
      of: GenericArgument.self, capacity: arguments.arguments.count
    ) { (converted: inout OutputSpan<GenericArgument>) -> BuiltValue? in
      for i in 0..<arguments.arguments.count {
        guard let argument = genericArgument(of: arguments.arguments[i]) else { return decline(.invalid) }
        converted.append(argument)
      }
      return opaque(decl, arguments: converted.span, index)
    }
  }

  /// Makes an integer type argument.  The reader gives the 64 bits of the number, so one that is more than an `Int` can be
  /// has its high bit set, and isn't made.
  mutating func integerType(_ value: Int) -> BuiltValue? {
    guard value >= 0 else { return decline(.invalid) }
    return .integer(value)
  }

  /// Makes a negative integer type argument from its magnitude, which are the 64 bits that the reader gives: the magnitude of
  /// the least `Int` has its high bit set, and is the only one that does that and is made.
  mutating func negativeIntegerType(_ magnitude: Int) -> BuiltValue? {
    guard magnitude >= 0 || magnitude == Int.min else { return decline(.invalid) }
    return .integer(Int(bitPattern: 0 &- UInt(bitPattern: magnitude)))
  }

  /// The metadata of a generic type, from its descriptor and arguments
  private func bound(
    descriptor: BuiltValue, arguments: borrowing _Demangler.List<BuiltValue>
  ) -> BuiltValue? {
    guard case .descriptor(let descriptor) = descriptor else { return nil }
    return withTemporaryAllocation(
      of: GenericArgument.self, capacity: arguments.count
    ) { (converted: inout OutputSpan<GenericArgument>) -> BuiltValue? in
      for i in 0..<arguments.count {
        guard let argument = genericArgument(of: arguments[i]) else { return decline(.invalid) }
        converted.append(argument)
      }
      var result: MetadataPointer? = nil
      guard unsafe getBoundGeneric(descriptor, converted.span, &result) == 0, let result
      else { return decline(.rejected) }
      return BuiltValue(result)
    }
  }

  /// Makes a generic type from `base`: a protocol that has one argument is the argument, a type
  /// found by name or a deferred one is recorded or made with its arguments, and otherwise `base`
  /// has to be a descriptor.
  mutating func boundGeneric(
    base: BuiltValue, arguments: borrowing _Demangler.List<BuiltValue>
  ) -> BuiltValue? {
    if case .context(let context) = base {
      // A protocol that has an argument is the type that is the argument, as it is for the C++ lookup
      if self.context(context).kind == .protocol {
        return arguments.count == 1 ? arguments[0] : nil
      }
      if isDeferred(arguments) {
        return record(.named(
          context: context, arguments: values(of: arguments), levels: [arguments.count]))
      }
      return withTemporaryAllocation(
        of: BuiltValue.self, capacity: arguments.count
      ) { (copy: inout OutputSpan<BuiltValue>) -> BuiltValue? in
        for i in 0..<arguments.count { copy.append(arguments[i]) }
        let level: InlineArray<1, Int> = [arguments.count]
        return makeNamed(context, arguments: copy.span, levels: level.span)
      }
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
    if case .context(let context) = base {
      if self.context(context).kind == .protocol {
        return arguments.arguments.count == 1 ? arguments.arguments[0] : nil
      }
      if isDeferred(arguments.arguments) {
        return record(.named(
          context: context, arguments: values(of: arguments.arguments),
          levels: levels(of: arguments.levels)))
      }
      return withTemporaryAllocation(
        of: BuiltValue.self, capacity: arguments.arguments.count
      ) { (copy: inout OutputSpan<BuiltValue>) -> BuiltValue? in
        withTemporaryAllocation(
          of: Int.self, capacity: arguments.levels.count
        ) { (levels: inout OutputSpan<Int>) -> BuiltValue? in
          for i in 0..<arguments.arguments.count { copy.append(arguments.arguments[i]) }
          for i in 0..<arguments.levels.count { levels.append(arguments.levels[i]) }
          return makeNamed(context, arguments: copy.span, levels: levels.span)
        }
      }
    }
    if isDeferred(arguments.arguments) {
      return record(.bound(descriptor: base, arguments: values(of: arguments.arguments)))
    }
    return bound(descriptor: base, arguments: arguments.arguments)
  }

  /// The descriptor of a generic type of the standard library, which the letter of its mangling says
  private func standardType(_ letter: Unicode.Scalar) -> BuiltValue? {
    var result: UInt = 0
    guard getStandardDescriptor(UInt8(ascii: letter), &result) == 0,
      let pointer = unsafe UnsafeRawPointer(bitPattern: result)
    else { return nil }
    return .descriptor(unsafe DescriptorPointer(pointer))
  }

  /// Makes the protocol that the descriptor at `address` is for.
  mutating func protocolFromDescriptor(address: UInt, indirect: Bool) -> BuiltValue? {
    return protocolReference(DescriptorReference(address: address, isIndirect: indirect))
  }

  /// Makes the protocol for the reference, or fails if the runtime rejects it.
  private func protocolReference(_ reference: DescriptorReference) -> BuiltValue? {
    var result: ProtocolPointer? = nil
    guard unsafe getProtocolFromRef(reference.address, reference.isIndirect, &result) == 0,
      let result
    else { return decline(.rejected) }
    return BuiltValue(result)
  }

  /// Makes the existential type of the protocols, with no superclass or class bound.
  mutating func protocolComposition(protocols list: borrowing _Demangler.List<BuiltValue>) -> BuiltValue? {
    guard let result = composition(of: list, superclass: nil, classBound: false) else { return nil }
    return BuiltValue(result)
  }

  /// Makes the existential type of the protocols that is bounded by a superclass.
  mutating func protocolComposition(
    protocols list: borrowing _Demangler.List<BuiltValue>, superclass: BuiltValue
  ) -> BuiltValue? {
    guard let superclass = type(of: superclass),
      let result = composition(of: list, superclass: superclass, classBound: false)
    else { return nil }
    return BuiltValue(result)
  }

  /// Makes the existential type of the protocols, which is class-bound if `classBound` is true.
  mutating func protocolComposition(
    protocols list: borrowing _Demangler.List<BuiltValue>, classBound: Bool
  ) -> BuiltValue? {
    guard let result = composition(of: list, superclass: nil, classBound: classBound) else {
      return nil
    }
    return BuiltValue(result)
  }

  /// Makes the metatype of `instance`, or records it if it is deferred.
  mutating func metatype(_ instance: BuiltValue) -> BuiltValue? {
    if instance.isDeferred { return record(.metatype(instance)) }
    return makeMetatype(instance)
  }

  /// Makes the metatype of `instance`, whatever its representation is.
  mutating func metatype(
    _ instance: BuiltValue, representation: _Demangler.MetatypeRepr
  ) -> BuiltValue? {
    // The runtime makes the same metadata whatever the representation is
    return metatype(instance)
  }

  /// Makes the existential metatype of `instance`, or records it if it is deferred.
  mutating func existentialMetatype(_ instance: BuiltValue) -> BuiltValue? {
    if instance.isDeferred { return record(.existentialMetatype(instance)) }
    return makeExistentialMetatype(instance)
  }

  /// Makes the existential metatype of `instance`, whatever its representation is.
  mutating func existentialMetatype(
    _ instance: BuiltValue, representation: _Demangler.MetatypeRepr
  ) -> BuiltValue? {
    return existentialMetatype(instance)
  }

  /// The metadata of a builtin type, which is the metatype of it
  private func builtin(_ metatype: Any.Type) -> BuiltValue? {
    return BuiltValue(MetadataPointer(of: metatype))
  }

  /// Makes the metadata of a builtin type. It returns nil for the kinds that the runtime has no
  /// metadata for.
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
      // The ones that the module has no name for, and the compiler can't make the metadata of
      case .unknownObject: return builtin(mangling: 0x42, 0x4F)
      case .defaultActorStorage: return builtin(mangling: 0x42, 0x44)
      case .nonDefaultDistributedActorStorage: return builtin(mangling: 0x42, 0x64)
      // The runtime has no metadata for these, as the C++ lookup has none
      case .theTupleType, .intLiteral, .packIndex, .silToken, .implicitActor: return nil
    }
  }

  /// A builtin type that the runtime finds by its mangling, which is two bytes
  private func builtin(mangling first: UInt8, _ second: UInt8) -> BuiltValue? {
    let name: InlineArray<2, UInt8> = [first, second]
    var result: MetadataPointer? = nil
    guard unsafe getBuiltinByMangling(name.span, &result) == 0, let result else { return decline(.rejected) }
    return BuiltValue(result)
  }

  /// Makes the builtin integer type of `bits`, or fails if there is none of that size.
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
      default: return decline(.invalid)
    }
  }

  /// Makes the builtin floating-point type of `bits`, or fails if there is none of that size.
  mutating func builtinFloat(bits: Int) -> BuiltValue? {
    switch bits {
      case 16: return builtin(Builtin.FPIEEE16.self)
      case 32: return builtin(Builtin.FPIEEE32.self)
      case 64: return builtin(Builtin.FPIEEE64.self)
      case 80: return builtin(Builtin.FPIEEE80.self)
      case 128: return builtin(Builtin.FPIEEE128.self)
      default: return decline(.invalid)
    }
  }

  /// A function type that is escaping, has no more than the attributes async, throws and Sendable,
  /// and has parameters that have nothing but their types, up to 16 of them
  mutating func function(
    _ signature: borrowing _Demangler.FunctionSignature<BuiltValue>
  ) -> BuiltValue? {
    return functionType(signature, convention: .swift, bits: .escaping)
  }

  /// Makes a function type of the convention that `kind` says, or nil for an uncurried one.
  mutating func specialFunction(
    _ signature: borrowing _Demangler.FunctionSignature<BuiltValue>,
    kind: borrowing _Demangler.FunctionKind
  ) -> BuiltValue? {
    switch kind {
      case .thin: return functionType(signature, convention: .thin, bits: [])
      case .uncurried: return nil
      case .autoclosureNoEscape:
        return functionType(signature, convention: .swift, bits: [])?.autoclosure()
      case .block: return functionType(signature, convention: .block, bits: [])
      case .blockWithCType: return functionType(signature, convention: .block, bits: [])
      case .escapingBlock: return functionType(signature, convention: .block, bits: .escaping)
      case .c: return functionType(signature, convention: .c, bits: [])
      case .cWithCType: return functionType(signature, convention: .c, bits: [])
      case .autoclosure:
        return functionType(signature, convention: .swift, bits: .escaping)?.autoclosure()
      case .noEscape: return functionType(signature, convention: .swift, bits: [])
      case .calledOnce:
        return functionType(signature, convention: .swift, bits: [.escaping, .calledOnce])
      case .calledAtMostOnce:
        return functionType(signature, convention: .swift, bits: [.escaping, .calledAtMostOnce])
    }
  }

  /// How a parameter is passed and what it is, or nil if it has something that the runtime has no flag for
  private func flags(of parameter: borrowing _Demangler.Parameter<BuiltValue>) -> ParameterFlags? {
    guard parameter.compileTimeLiteral == nil, parameter.compileTimeConstant == nil else {
      return nil
    }
    var flags: ParameterFlags = []
    switch parameter.convention {
      case .none: break
      case .some(.inout): flags.insert(.inout)
      case .some(.shared): flags.insert(.borrowing)
      case .some(.owned): flags.insert(.consuming)
    }
    if parameter.noDerivative == true { flags.insert(.noDerivative) }
    if parameter.isolated == true { flags.insert(.isolated) }
    if parameter.sending == true { flags.insert(.sending) }
    if parameter.type.isAutoclosure { flags.insert(.autoclosure) }
    if parameter.variadic == true { flags.insert(.variadic) }
    return flags
  }

  /// A function type, in which `bits` has what the kind of it says
  private mutating func functionType(
    _ signature: borrowing _Demangler.FunctionSignature<BuiltValue>, convention: FunctionConvention,
    bits: FunctionBits
  ) -> BuiltValue? {
    let count = signature.parameters.count
    guard signature.yields == nil else { return nil }
    let attributes = signature.attributes
    var shape = FunctionShape(convention: convention, bits: bits)
    if attributes.async == true { shape.bits.insert(.async) }
    if attributes.sendable == true { shape.bits.insert(.sendable) }
    if attributes.sendingResult == true { shape.bits.insert(.sendingResult) }
    switch attributes.throws {
      case .none: break
      case .some(.untyped): shape.bits.insert(.throws)
      case .some(.typed(let thrown)):
        shape.bits.formUnion([.throws, .typedThrows])
        shape.thrownError = thrown
    }
    switch attributes.differentiable {
      case .none: break
      case .some(.forward): shape.differentiability = .forward
      case .some(.reverse): shape.differentiability = .reverse
      case .some(.normal): shape.differentiability = .normal
      case .some(.linear): shape.differentiability = .linear
    }
    switch attributes.isolation {
      case .none: break
      case .some(.any): shape.bits.insert(.isolatedAny)
      case .some(.nonsending): shape.bits.insert(.nonisolatedNonsending)
      case .some(.globalActor(let actor)): shape.globalActor = actor
    }
    var special = signature.result.isDeferred || signature.result.isExpansion
    var isDeferred = signature.result.isDeferred
    if case .context = signature.result { special = true }
    if shape.globalActor?.isDeferred == true || shape.thrownError?.isDeferred == true {
      isDeferred = true
    }
    var anyFlags = false
    var i = 0
    while i < count {
      guard let parameterFlags = flags(of: signature.parameters[i]) else { return nil }
      if !parameterFlags.isEmpty { anyFlags = true }
      let type = signature.parameters[i].type
      if type.isDeferred || type.isExpansion { special = true }
      if type.isDeferred { isDeferred = true }
      i += 1
    }
    let plain = shape.convention == .swift && shape.differentiability == .none
      && shape.bits.isSubset(of: [.throws, .async, .sendable, .escaping])
      && shape.bits.contains(.escaping) && shape.globalActor == nil && shape.thrownError == nil
    if special || anyFlags || !plain {
      var parameters: [BuiltValue] = []
      var flags: [ParameterFlags] = []
      i = 0
      while i < count {
        parameters.append(signature.parameters[i].type)
        flags.append(self.flags(of: signature.parameters[i]) ?? [])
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
    if shape.bits.contains(.async) { options |= 1 }
    if shape.bits.contains(.throws) { options |= 2 }
    if shape.bits.contains(.sendable) { options |= 4 }
    guard let resultType = type(of: signature.result) else { return decline(.invalid) }
    return withTemporaryAllocation(
      of: MetadataPointer.self, capacity: count
    ) { (types: inout OutputSpan<MetadataPointer>) -> BuiltValue? in
      for i in 0..<count {
        guard let element = type(of: signature.parameters[i].type) else { return decline(.invalid) }
        types.append(element)
      }
      var result: MetadataPointer? = nil
      guard unsafe getFunction(types.span, resultType, options, &result) == 0, let result
      else { return nil }
      return BuiltValue(result)
    }
  }

  /// A tuple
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
      let type = elements[i].type
      if type.isDeferred || type.isExpansion { special = true }
      if type.isDeferred { isDeferred = true }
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
    return withTemporaryAllocation(
      of: MetadataPointer.self, capacity: count
    ) { (types: inout OutputSpan<MetadataPointer>) -> BuiltValue? in
      withTemporaryAllocation(
        of: LabelReference.self, capacity: count
      ) { (labels: inout OutputSpan<LabelReference>) -> BuiltValue? in
        for i in 0..<count {
          guard let element = type(of: elements[i].type) else { return decline(.invalid) }
          types.append(element)
          switch elements[i].label {
            case .some(let name):
              name.span.withUnsafeBufferPointer { bytes in
                labels.append(unsafe LabelReference(start: bytes.baseAddress, length: bytes.count))
              }
            case .none:
              labels.append(LabelReference(start: nil, length: 0))
          }
        }
        var result: MetadataPointer? = nil
        guard unsafe getTuple(types.span, labels.span, &result) == 0, let result else { return decline(.rejected) }
        return BuiltValue(result)
      }
    }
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
      case .optional: return standardType("q")
      case .array: return standardType("a")
      case .dictionary: return standardType("D")
      case .set: return standardType("h")
      case .range: return standardType("n")
      case .closedRange: return standardType("N")
      case .unsafePointer: return standardType("P")
      case .unsafeMutablePointer: return standardType("p")
      case .unsafeBufferPointer: return standardType("R")
      case .unsafeMutableBufferPointer: return standardType("r")
      case .defaultIndices: return standardType("I")
      case .second(let kind): return concurrency(kind)
      #if _runtime(_ObjC)
      case .autoreleasingUnsafeMutablePointer: return standardType("A")
      #else
      case .autoreleasingUnsafeMutablePointer: return nil
      #endif
      case .binaryFloatingPoint: return standardProtocol("B")
      case .encodable: return standardProtocol("E")
      case .decodable: return standardProtocol("e")
      case .floatingPoint: return standardProtocol("F")
      case .randomNumberGenerator: return standardProtocol("G")
      case .hashable: return standardProtocol("H")
      case .numeric: return standardProtocol("j")
      case .bidirectionalCollection: return standardProtocol("K")
      case .randomAccessCollection: return standardProtocol("k")
      case .comparable: return standardProtocol("L")
      case .collection: return standardProtocol("l")
      case .mutableCollection: return standardProtocol("M")
      case .rangeReplaceableCollection: return standardProtocol("m")
      case .equatable: return standardProtocol("Q")
      case .sequence: return standardProtocol("T")
      case .iteratorProtocol: return standardProtocol("t")
      case .unsignedInteger: return standardProtocol("U")
      case .rangeExpression: return standardProtocol("X")
      case .strideable: return standardProtocol("x")
      case .rawRepresentable: return standardProtocol("Y")
      case .stringProtocol: return standardProtocol("y")
      case .signedInteger: return standardProtocol("Z")
      case .binaryInteger: return standardProtocol("z")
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
    var descriptor: UnsafeRawPointer? = nil
    guard unsafe getConcurrencyDescriptor(index, &descriptor) == 0, let descriptor = unsafe descriptor
    else { return nil }
    let reference = DescriptorReference(
      address: UInt(bitPattern: descriptor), isIndirect: false)
    return isProtocol ? protocolReference(reference) : nominal(reference)
  }

  /// A protocol of the standard library, which the letter of its mangling says
  private func standardProtocol(_ letter: Unicode.Scalar) -> BuiltValue? {
    var result: UInt = 0
    guard getStandardDescriptor(UInt8(ascii: letter), &result) == 0,
      let pointer = unsafe UnsafeRawPointer(bitPattern: result)
    else { return nil }
    return BuiltValue(unsafe ProtocolPointer(pointer))
  }
}

/// What the lookup returns when the builder said no, with the reason if it gave one.  A type that is
/// found by its name isn't looked up until it is used, so a kind of type that isn't made, with such
/// a type in it, may be of a type that isn't there: the C++ runtime says which.
private func status(_ reason: Failure, hasNamedTypes: Bool) -> Int {
  if reason == .none || (reason == .unsupported && hasNamedTypes) { return unsupported }
  return failureBase - Int(reason.rawValue)
}

/// Finds the metadata that `name`, which is `length` bytes, is the mangled name of, and puts it
/// in `result`, if it can.  It has the Swift calling convention, and `MetadataLookup.cpp` declares it
/// with `SWIFT_CC(swift)`.
///
/// - Returns: 0 if it made the metadata, -1 if the C++ runtime has to do it because the name has
///   something that the builder doesn't make yet, -2 if it has to because the name can't be read,
///   and, if the name isn't of a type that can be made, -2 minus the `Failure`: -3 for a kind of
///   type that isn't made, -4 for a type or protocol that isn't found, -5 for a name that isn't of a
///   type, and -6 for what the runtime didn't accept.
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
  return generatedLookup(name, length, substitution, result, ownership, wanting: .type)
}

/// Finds the pack or the integer that `name` is the mangled name of, as the generic parameters of a
/// generic requirement are, and puts it in `result`: a pack as the pointer that `MetadataPackOrValue`
/// has, with the low bit set, and an integer as itself.  It has the Swift calling convention, and
/// `MetadataLookup.cpp` declares it with `SWIFT_CC(swift)`.
///
/// - Parameter isValue: Whether it is an integer that is wanted, and not a pack.
/// - Returns: What `_swift_generatedGetTypeByMangledName` does.
@available(SwiftStdlib 6.4, *)
@_silgen_name("_swift_generatedGetPackOrValueByMangledName")
@usableFromInline
internal func _swift_generatedGetPackOrValueByMangledName(
  _ name: UnsafePointer<CChar>?,
  _ length: Int,
  _ substitution: UnsafeRawPointer?,
  _ result: UnsafeMutablePointer<UInt>?,
  _ isValue: Bool
) -> Int {
  return generatedLookup(name, length, substitution, result, nil, wanting: isValue ? .value : .pack)
}

/// What a lookup of a name is to make
private enum Wanted {
  case type, pack, value
}

/// Demangles `name` with a `MetadataBuilder` and stores what `wanting` says in `result`, and the
/// ownership if it is given. Returns what the entry points return.
@available(SwiftStdlib 6.4, *)
private func generatedLookup(
  _ name: UnsafePointer<CChar>?,
  _ length: Int,
  _ substitution: UnsafeRawPointer?,
  _ result: UnsafeMutablePointer<UInt>?,
  _ ownership: UnsafeMutablePointer<UInt8>?,
  wanting: Wanted
) -> Int {
  guard length > 0, let name = unsafe name, let result = unsafe result else { return unsupported }
  let bytes = unsafe UnsafeBufferPointer(
    start: UnsafeRawPointer(name).assumingMemoryBound(to: UInt8.self), count: length)
  // The builder keeps what it needs for the names of types in its own room, which is on the stack
  return withUnsafeTemporaryAllocation(of: Failure.self, capacity: 1) { reason in
  unsafe reason[0] = .none
  return withUnsafeTemporaryAllocation(of: Context.self, capacity: contextRoomCount) { contexts in
    withUnsafeTemporaryAllocation(of: UInt8.self, capacity: nameRoomBytes) { names in
      var builder = MetadataBuilder(
        substitution: unsafe substitution, failure: reason.baseAddress.unsafelyUnwrapped,
        contextRoom: contexts, nameRoom: names)
      defer { builder.releaseSpill() }
      do throws(_Demangler.DemangleError) {
        let value = unsafe try _Demangler.demangleType(
          bytes.span, at: UInt(bitPattern: name), memory: _Demangler.LocalMemory(),
          builder: &builder)
        switch wanting {
          case .type:
            // A name that is a protocol means the type of the protocol
            guard let metadata = builder.type(of: value) else {
              return status(unsafe reason[0], hasNamedTypes: builder.hasNamedTypes)
            }
            unsafe result.pointee = UInt(bitPattern: metadata.rawValue)
            unsafe ownership?.pointee = builder.ownership
          case .pack, .value:
            guard let bits = builder.packOrValueBits(of: value, isValue: wanting == .value) else {
              return status(unsafe reason[0], hasNamedTypes: builder.hasNamedTypes)
            }
            unsafe result.pointee = bits
        }
        return found
      } catch {
        switch error {
          case .builderFailed, .unsupported:
            return status(unsafe reason[0], hasNamedTypes: builder.hasNamedTypes)
          default: return unreadable
        }
      }
    }
  }
  }
}

/// What a type expression of an extended existential is built to: how many metatypes it has around
/// a generic parameter, and whether what is in them is one
@available(SwiftStdlib 6.4, *)
private struct ShapeExpression: BitwiseCopyable {
  var metatypes: Int32
  var isParameter: Bool
}

/// Reads the type expression of an extended existential, which has to be a generic parameter with
/// metatypes around it
@available(SwiftStdlib 6.4, *)
private struct ShapeExpressionBuilder: _Demangler.SimpleTypeBuilder {
  typealias Value = ShapeExpression
  typealias Address = UInt

  /// Fails, as no other kind of type is accepted.
  func other() -> Value? { return nil }

  /// A generic parameter, whatever its position.
  mutating func genericParameter(depth: Int, index: Int) -> Value? {
    return ShapeExpression(metatypes: 0, isParameter: true)
  }

  /// A generic parameter, whatever its position.
  mutating func genericParameter(_ index: _Demangler.GenericParamIndex) -> Value? {
    return ShapeExpression(metatypes: 0, isParameter: true)
  }

  /// One more metatype around `instance`.
  mutating func metatype(_ instance: Value) -> Value? {
    return ShapeExpression(metatypes: instance.metatypes + 1, isParameter: instance.isParameter)
  }

  /// One more metatype around `instance`, whatever its representation is.
  mutating func metatype(_ instance: Value, representation: _Demangler.MetatypeRepr) -> Value? {
    return metatype(instance)
  }
}

/// How many metatypes the type expression of an extended existential has around its generic
/// parameter, which `name`, `length` bytes, is the mangled name of.  It has the Swift calling
/// convention, and `DynamicCast.cpp` declares it with `SWIFT_CC(swift)`.
///
/// - Returns: The number of metatypes, which can be zero, -1 if the name isn't metatypes around a
///   generic parameter, and -2 if the name can't be read.
@available(SwiftStdlib 6.4, *)
@_silgen_name("_swift_generatedShapeExpressionMetatypes")
@usableFromInline
internal func _swift_generatedShapeExpressionMetatypes(
  _ name: UnsafePointer<CChar>?,
  _ length: Int
) -> Int {
  guard length > 0, let name = unsafe name else { return -1 }
  let bytes = unsafe UnsafeBufferPointer(
    start: UnsafeRawPointer(name).assumingMemoryBound(to: UInt8.self), count: length)
  var builder = ShapeExpressionBuilder()
  do throws(_Demangler.DemangleError) {
    let value = unsafe try _Demangler.demangleType(bytes.span, builder: &builder)
    return value.isParameter ? Int(value.metatypes) : -1
  } catch {
    switch error {
      case .builderFailed, .unsupported: return -1
      default: return -2
    }
  }
}

/// Where a generic parameter is, which is what a name that is only one is
@available(SwiftStdlib 6.4, *)
private struct GenericParameterReference: BitwiseCopyable {
  var depth: UInt32
  var index: UInt32
}

/// Reads a name that has to be a generic parameter, and nothing else
@available(SwiftStdlib 6.4, *)
private struct GenericParameterBuilder: _Demangler.SimpleTypeBuilder {
  typealias Value = GenericParameterReference
  typealias Address = UInt

  /// Fails, as no other kind of type is accepted.
  func other() -> Value? { return nil }

  /// Makes the reference to the generic parameter, or nil if a number doesn't fit in 32 bits.
  mutating func genericParameter(depth: Int, index: Int) -> Value? {
    guard depth >= 0, index >= 0, depth <= Int(UInt32.max), index <= Int(UInt32.max) else { return nil }
    return GenericParameterReference(depth: UInt32(depth), index: UInt32(index))
  }

  /// Makes the reference to the generic parameter.
  mutating func genericParameter(_ index: _Demangler.GenericParamIndex) -> Value? {
    return genericParameter(depth: index.depth, index: index.index)
  }
}

/// The depth and index of the generic parameter that `name`, `length` bytes, is the mangled name of.
/// It has the Swift calling convention, and `MetadataLookup.cpp` declares it with `SWIFT_CC(swift)`.
///
/// - Returns: 0 if it is one, which `depth` and `index` are, -1 if the name is of something else, and
///   -2 if the name can't be read.
@available(SwiftStdlib 6.4, *)
@_silgen_name("_swift_generatedGenericParameterReference")
@usableFromInline
internal func _swift_generatedGenericParameterReference(
  _ name: UnsafePointer<CChar>?,
  _ length: Int,
  _ depth: UnsafeMutablePointer<UInt32>?,
  _ index: UnsafeMutablePointer<UInt32>?
) -> Int {
  guard length > 0, let name = unsafe name, let depth = unsafe depth, let index = unsafe index else {
    return -1
  }
  let bytes = unsafe UnsafeBufferPointer(
    start: UnsafeRawPointer(name).assumingMemoryBound(to: UInt8.self), count: length)
  var builder = GenericParameterBuilder()
  do throws(_Demangler.DemangleError) {
    let value = unsafe try _Demangler.demangleType(bytes.span, builder: &builder)
    unsafe depth.pointee = value.depth
    unsafe index.pointee = value.index
    return 0
  } catch {
    switch error {
      case .builderFailed, .unsupported: return -1
      default: return -2
    }
  }
}
