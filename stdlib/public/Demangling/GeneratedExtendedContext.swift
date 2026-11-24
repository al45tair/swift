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

// Finds the type that an extension extends, from the mangled name that its descriptor has of it, for the code that makes
// the mangled name of a type that is declared in an extension.  It reads the name with the generated demangler, and what
// it makes is only the descriptor of the type, and whether the name has generic arguments, which are parameters of the
// extension and not what the name is made of.  It is built only if `SWIFT_STDLIB_USE_GENERATED_DEMANGLER` is on.

/// Finds the descriptor of the type or protocol of a standard library type, which the letter of its mangling says.
@_silgen_name("_swift_rt_getStandardDescriptor")
private func getStandardDescriptor(_ letter: UInt8, _ result: inout UInt) -> Int

/// Finds the descriptor that a symbolic reference refers to, which is what is pointed to if `indirect`.
@_silgen_name("_swift_rt_resolveContextRef")
private func resolveContext(_ target: UInt, _ indirect: Bool, _ result: inout UInt) -> Int

/// What the builder makes: the descriptor of the type, and whether it has arguments.
@available(SwiftStdlib 6.4, *)
private struct ExtendedType: BitwiseCopyable {
  var descriptor: UInt
  var hasArguments: Bool
}

/// Makes the descriptor of a type that a name says, for a name that is a type, perhaps with generic parameters as arguments;
/// it says no to what else the name has.
@available(SwiftStdlib 6.4, *)
private struct ExtendedContextBuilder: _Demangler.SimpleTypeBuilder {
  typealias Value = ExtendedType
  typealias Address = UInt

  func other() -> ExtendedType? { return nil }

  mutating func isOpaqueReference(address: UInt, indirect: Bool) -> Bool { return false }

  /// The type that a symbolic reference is to
  mutating func nominalFromDescriptor(address: UInt, indirect: Bool) -> ExtendedType? {
    var result: UInt = 0
    guard unsafe resolveContext(address, indirect, &result) == 0, result != 0 else { return nil }
    return ExtendedType(descriptor: result, hasArguments: false)
  }

  /// A type of the standard library, which has the letter that its mangling has
  mutating func knownType(_ kind: _Demangler.KnownTypeKind) -> ExtendedType? {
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
    return ExtendedType(descriptor: result, hasArguments: false)
  }

  /// A type with arguments, which are the parameters of the extension
  mutating func boundGeneric(base: ExtendedType, arguments: borrowing _Demangler.List<ExtendedType>) -> ExtendedType? {
    return ExtendedType(descriptor: base.descriptor, hasArguments: true)
  }

  /// A parameter, which is an argument of the type
  mutating func genericParameter(depth: Int, index: Int) -> ExtendedType? {
    return ExtendedType(descriptor: 0, hasArguments: false)
  }

  mutating func genericParameter(_ index: _Demangler.GenericParamIndex) -> ExtendedType? {
    return ExtendedType(descriptor: 0, hasArguments: false)
  }
}

/// Reads the mangled name of the type that an extension extends, which is at `name` and has symbolic references that
/// are relative to it, and puts the address of the descriptor of the type in `descriptor`, and whether the type has
/// arguments in `hasArguments`.  Returns 0, or -1 if the name isn't of a type that it knows.  It has the Swift calling
/// convention, and `Demangle.cpp` declares it with `SWIFT_CC(swift)`.
@available(SwiftStdlib 6.4, *)
@_silgen_name("_swift_generatedExtendedContext")
@usableFromInline
internal func _swift_generatedExtendedContext(
  _ name: UnsafePointer<UInt8>?,
  _ length: Int,
  _ descriptor: UnsafeMutablePointer<UInt>?,
  _ hasArguments: UnsafeMutablePointer<Bool>?
) -> Int {
  guard length > 0, let name = unsafe name, let descriptor = unsafe descriptor, let hasArguments = unsafe hasArguments
  else { return -1 }
  let bytes = unsafe UnsafeBufferPointer(start: name, count: length)
  var builder = ExtendedContextBuilder()
  do throws(_Demangler.DemangleError) {
    let value = unsafe try _Demangler.demangleType(
      bytes.span, at: UInt(bitPattern: name), memory: _Demangler.LocalMemory(), builder: &builder)
    guard value.descriptor != 0 else { return -1 }
    unsafe descriptor.pointee = value.descriptor
    unsafe hasArguments.pointee = value.hasArguments
    return 0
  } catch {
    return -1
  }
}
