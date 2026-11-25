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

// The entry point that the C++ runtime calls to demangle a symbol with the
// demangler that is generated from the grammar of the mangling, which is in
// `Generated`.  It is built only if `SWIFT_STDLIB_USE_GENERATED_DEMANGLER` is on: with
// `Generated`, as a static library that is linked into the standard library, so that it can
// have its own LLVM inlining threshold, or, in the Runtimes build, as part of its module.

/// The bits of the flags that `_swift_generatedDemangleSymbol` has
private let simplifiedFlag: UInt32 = 1 << 0
private let sugarFlag: UInt32 = 1 << 1
private let hideStdlibModuleFlag: UInt32 = 1 << 2
private let hideObjCModuleFlag: UInt32 = 1 << 3
private let hideDebuggerModuleFlag: UInt32 = 1 << 4
private let hideLocalNameContextsFlag: UInt32 = 1 << 5
private let hideClosureSignatureFlag: UInt32 = 1 << 6
private let showModuleNamesFlag: UInt32 = 1 << 7
private let hideContextsFlag: UInt32 = 1 << 8
private let hidePrivateDiscriminatorsFlag: UInt32 = 1 << 9
private let knownFlags: UInt32 = (1 << 10) - 1

/// What `_swift_generatedDemangleSymbol` returns if this demangler can't make
/// text of the name: the C++ one can try
private let failed = -1

/// Demangles the symbol `name`, which is `length` bytes, into `output`, which has room for
/// `capacity` bytes, as `snprintf` writes: it returns how long the text is, which can be more than
/// `capacity`, in which case what is written is as much of the start as fits, up to the last whole
/// character.  If `output` is `NULL` nothing is written, and that is how to ask how long the text
/// is.  It has the Swift calling convention, and `Demangle.cpp` declares it with `SWIFT_CC(swift)`.
///
/// - Parameter flags: What the compiler's `DemangleOptions` are, as far as this demangler has
///   them: bit 0 is `SimplifiedUIDemangleOptions()`, bit 1 is `SynthesizeSugarOnTypes`, and bits 2
///   to 6 are for the options that leave things out, so that they are set if `DisplayStdlibModule`,
///   `DisplayObjCModule`, `DisplayDebuggerGeneratedModule`, `DisplayLocalNameContexts` or
///   `ShowClosureSignature` is off.  The other bits are reserved, and a name is not demangled if
///   one is set.  Bit 7 asks for module names to be written in the simplified text, which leaves
///   them out otherwise.
/// - Parameter hiding: `HidingCurrentModule`, the name of a module to leave out, which is
///   `hidingLength` bytes, or none.
/// - Parameter written: Where to put how many bytes were written, if it isn't `NULL`.
/// - Returns: How long the text is, which can be zero, and `-1` if the name isn't one that this
///   demangler makes text of.
@available(SwiftStdlib 6.4, *)
@_silgen_name("_swift_generatedDemangleSymbol")
@usableFromInline
internal func _swift_generatedDemangleSymbol(
  _ name: UnsafePointer<CChar>?,
  _ length: Int,
  _ output: UnsafeMutablePointer<CChar>?,
  _ capacity: Int,
  _ flags: UInt32,
  _ hiding: UnsafePointer<CChar>?,
  _ hidingLength: Int,
  _ written: UnsafeMutablePointer<Int>?
) -> Int {
  guard length > 0, capacity >= 0, hidingLength >= 0, flags & ~knownFlags == 0,
    let name = unsafe name
  else { return failed }

  let bytes = unsafe UnsafeBufferPointer(
    start: UnsafeRawPointer(name).assumingMemoryBound(to: UInt8.self), count: length)
  let input = unsafe bytes.span
  var hidingModule = ""
  if hidingLength > 0, let hiding = unsafe hiding {
    hidingModule = unsafe String(
      decoding: UnsafeBufferPointer(
        start: UnsafeRawPointer(hiding).assumingMemoryBound(to: UInt8.self), count: hidingLength),
      as: UTF8.self)
  }
  let options = _Demangler.DemangleOptions(
    simplified: flags & simplifiedFlag != 0,
    synthesizesSugar: flags & sugarFlag != 0,
    displaysStdlibModule: flags & hideStdlibModuleFlag == 0,
    displaysObjCModule: flags & hideObjCModuleFlag == 0,
    displaysDebuggerGeneratedModule: flags & hideDebuggerModuleFlag == 0,
    displaysLocalNameContexts: flags & hideLocalNameContextsFlag == 0,
    showsClosureSignature: flags & hideClosureSignatureFlag == 0,
    hidingModule: hidingModule,
    displaysModuleNames: flags & showModuleNamesFlag != 0 ? true : nil,
    qualifiesEntities: flags & hideContextsFlag == 0,
    showsPrivateDiscriminators: flags & hidePrivateDiscriminatorsFlag == 0)
  // With no output there is no room for any
  var buffer = unsafe UnsafeMutableBufferPointer<UInt8>(start: nil, count: 0)
  if let output = unsafe output {
    unsafe buffer = UnsafeMutableBufferPointer(
      start: UnsafeMutableRawPointer(output).assumingMemoryBound(to: UInt8.self), count: capacity)
  }
  do throws(_Demangler.DemangleError) {
    let result = unsafe try _Demangler.demangle(
      input, options: options, into: buffer, truncating: true)
    unsafe written?.pointee = result.written
    return result.length
  } catch {
    return failed
  }
}
