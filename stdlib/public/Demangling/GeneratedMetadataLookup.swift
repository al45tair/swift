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

// What the runtime has for the builder to call, in `MetadataLookup.cpp` and `Metadata.cpp`.
// The first two make the value that they return, as the bits of a `UInt`, and say with 0 that
// they did, and with -1 that the C++ lookup has to look the name up.

@_silgen_name("_swift_rt_getMetadataForDescriptorRef")
private func getMetadataForDescriptorRef(
  _ target: UInt, _ indirect: Bool, _ result: UnsafeMutablePointer<UInt>
) -> Int

@_silgen_name("_swift_rt_getExistentialMetatype")
private func getExistentialMetatype(_ instance: UInt, _ result: UnsafeMutablePointer<UInt>) -> Int

@_silgen_name("swift_getMetatypeMetadata")
private func getMetatypeMetadata(_ instance: UInt) -> UInt

/// What `_swift_generatedGetTypeByMangledName` returns if it made the metadata
private let found = 0

/// What it returns if the C++ runtime has to look the name up
private let unsupported = -1

/// Makes the address of the metadata of a type, as the bits of a `UInt`, from what the
/// demangler reads.  A builder method that it doesn't have returns `nil`, which makes the
/// demangler stop, and the name be looked up by the C++ runtime.
@available(SwiftStdlib 6.4, *)
private struct MetadataBuilder: _Demangler.SimpleTypeBuilder {
  typealias Value = UInt
  typealias Address = UInt

  func other() -> UInt? { return nil }

  /// A type that a descriptor of a nominal type refers to, which has no generic arguments.  The
  /// address is the descriptor, or the pointer to it, which the name has an offset to.
  mutating func nominalFromDescriptor(address: UInt, indirect: Bool) -> UInt? {
    var result: UInt = 0
    guard unsafe getMetadataForDescriptorRef(address, indirect, &result) == 0 else { return nil }
    return result
  }

  mutating func metatype(_ instance: UInt) -> UInt? {
    return unsafe getMetatypeMetadata(instance)
  }

  mutating func metatype(_ instance: UInt, representation: _Demangler.MetatypeRepr) -> UInt? {
    // The runtime makes the same metadata whatever the representation is
    return unsafe getMetatypeMetadata(instance)
  }

  mutating func existentialMetatype(_ instance: UInt) -> UInt? {
    var result: UInt = 0
    guard unsafe getExistentialMetatype(instance, &result) == 0 else { return nil }
    return result
  }

  mutating func existentialMetatype(
    _ instance: UInt, representation: _Demangler.MetatypeRepr
  ) -> UInt? {
    var result: UInt = 0
    guard unsafe getExistentialMetatype(instance, &result) == 0 else { return nil }
    return result
  }

  /// The metadata of the types of the standard library that have no generic parameters
  mutating func knownType(_ kind: _Demangler.KnownTypeKind) -> UInt? {
    switch kind {
      case .int: return metadata(of: Int.self)
      case .uInt: return metadata(of: UInt.self)
      case .bool: return metadata(of: Bool.self)
      case .double: return metadata(of: Double.self)
      case .float: return metadata(of: Float.self)
      case .string: return metadata(of: String.self)
      case .substring: return metadata(of: Substring.self)
      case .character: return metadata(of: Character.self)
      default: return nil
    }
  }

  private func metadata(of type: Any.Type) -> UInt {
    return unsafe unsafeBitCast(type, to: UInt.self)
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
    unsafe result.pointee = metadata
    return found
  } catch {
    return unsupported
  }
}
