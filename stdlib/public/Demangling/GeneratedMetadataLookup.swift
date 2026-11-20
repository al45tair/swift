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

// What the runtime has for the builder to call, in `MetadataLookup.cpp`.  Each makes the
// metadata, and puts it in `result`, and says with 0 that it did, and with -1 that the C++
// lookup has to look the name up.

@_silgen_name("_swift_rt_getMetadataForDescriptorRef")
private func getMetadataForDescriptorRef(
  _ target: UInt, _ indirect: Bool, _ result: UnsafeMutablePointer<MetadataPointer?>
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

/// What it returns if the C++ runtime has to look the name up
private let unsupported = -1

/// Makes the metadata of a type from what the demangler reads.  A builder method that it doesn't
/// have returns `nil`, which makes the demangler stop, and the name be looked up by the C++
/// runtime.
@available(SwiftStdlib 6.4, *)
private struct MetadataBuilder: _Demangler.SimpleTypeBuilder {
  typealias Value = MetadataPointer
  typealias Address = UInt

  func other() -> MetadataPointer? { return nil }

  /// A type that a descriptor of a nominal type refers to, which has no generic arguments.  The
  /// address is the descriptor, or the pointer to it, which the name has an offset to.
  mutating func nominalFromDescriptor(address: UInt, indirect: Bool) -> MetadataPointer? {
    var result: MetadataPointer? = nil
    guard unsafe getMetadataForDescriptorRef(address, indirect, &result) == 0 else { return nil }
    return result
  }

  mutating func metatype(_ instance: MetadataPointer) -> MetadataPointer? {
    var result: MetadataPointer? = nil
    guard unsafe getMetatype(instance, &result) == 0 else { return nil }
    return result
  }

  mutating func metatype(
    _ instance: MetadataPointer, representation: _Demangler.MetatypeRepr
  ) -> MetadataPointer? {
    // The runtime makes the same metadata whatever the representation is
    return metatype(instance)
  }

  mutating func existentialMetatype(_ instance: MetadataPointer) -> MetadataPointer? {
    var result: MetadataPointer? = nil
    guard unsafe getExistentialMetatype(instance, &result) == 0 else { return nil }
    return result
  }

  mutating func existentialMetatype(
    _ instance: MetadataPointer, representation: _Demangler.MetatypeRepr
  ) -> MetadataPointer? {
    return existentialMetatype(instance)
  }

  /// A tuple, of at most 16 elements
  mutating func tuple(
    _ elements: borrowing _Demangler.List<_Demangler.Parameter<MetadataPointer>>
  ) -> MetadataPointer? {
    let count = elements.count
    guard count <= 16 else { return nil }
    guard let none = unsafe UnsafeRawPointer(bitPattern: 8) else { return nil }
    var types = InlineArray<16, MetadataPointer>(repeating: MetadataPointer(none))
    var labels = InlineArray<16, LabelReference>(repeating: LabelReference(start: nil, length: 0))
    var i = 0
    while i < count {
      // A variadic element is an error for the C++ lookup, which says so
      if elements[i].variadic == true { return nil }
      types[i] = elements[i].type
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
    return status == 0 ? result : nil
  }

  /// The metadata of the types of the standard library that have no generic parameters
  mutating func knownType(_ kind: _Demangler.KnownTypeKind) -> MetadataPointer? {
    switch kind {
      case .int: return MetadataPointer(of: Int.self)
      case .uInt: return MetadataPointer(of: UInt.self)
      case .bool: return MetadataPointer(of: Bool.self)
      case .double: return MetadataPointer(of: Double.self)
      case .float: return MetadataPointer(of: Float.self)
      case .string: return MetadataPointer(of: String.self)
      case .substring: return MetadataPointer(of: Substring.self)
      case .character: return MetadataPointer(of: Character.self)
      default: return nil
    }
  }
}

/// Finds the metadata that `name`, which is `length` bytes, is the mangled name of, and puts it
/// in `result`, if it can.  It has the Swift calling convention, and `MetadataLookup.cpp` declares it
/// with `SWIFT_CC(swift)`.
///
/// - Returns: 0 if it made the metadata, and -1 if the C++ runtime has to do it, which it is for
///   every name that has anything this doesn't make yet, or has anything wrong with it.
@available(SwiftStdlib 6.4, *)
@_silgen_name("_swift_generatedGetTypeByMangledName")
@usableFromInline
internal func _swift_generatedGetTypeByMangledName(
  _ name: UnsafePointer<CChar>?,
  _ length: Int,
  _ result: UnsafeMutablePointer<UInt>?
) -> Int {
  guard length > 0, let name = unsafe name, let result = unsafe result else { return unsupported }
  let bytes = unsafe UnsafeBufferPointer(
    start: UnsafeRawPointer(name).assumingMemoryBound(to: UInt8.self), count: length)
  var builder = MetadataBuilder()
  do throws(_Demangler.DemangleError) {
    let metadata = unsafe try _Demangler.demangleType(
      bytes.span, at: UInt(bitPattern: name), memory: _Demangler.LocalMemory(), builder: &builder)
    unsafe result.pointee = UInt(bitPattern: metadata.rawValue)
    return found
  } catch {
    return unsupported
  }
}
