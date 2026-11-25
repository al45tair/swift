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

// The name that the Objective-C runtime has of a generic class, which is the name of the type in
// the mangling of Swift 3 and before.  The runtime makes the mangled name of the class with
// the writer that is generated from the grammar of the mangling, and this makes the old name
// of that: it reads the type, and writes it with the writer that is generated from the grammar
// of the old mangling.  It is built only if `SWIFT_STDLIB_USE_GENERATED_DEMANGLER` is on.

/// Writes the name of the type that is mangled at `name`, which is `length` bytes, and has no `$s`
/// or `D`, in the old mangling into `output`, which has room for `capacity` bytes, as `snprintf` does:
/// it returns how long the text is, which can be more than `capacity`, in which case nothing is
/// written.  It returns -1 if the type isn't one that the old mangling can write.  It has the Swift calling
/// convention, and `Demangle.cpp` declares it with `SWIFT_CC(swift)`.
@available(SwiftStdlib 6.4, *)
@_silgen_name("_swift_generatedLegacyTypeName")
@usableFromInline
internal func _swift_generatedLegacyTypeName(
  _ name: UnsafePointer<UInt8>?,
  _ length: Int,
  _ output: UnsafeMutablePointer<UInt8>?,
  _ capacity: Int
) -> Int {
  guard length > 0, capacity >= 0, let name = unsafe name else { return -1 }
  let input = unsafe UnsafeBufferPointer(start: name, count: length)
  var builder = _Demangler.WritingBuilder()
  do throws(_Demangler.DemangleError) {
    let root = unsafe try _Demangler.demangleType(
      input.span, at: UInt(bitPattern: name), memory: _Demangler.LocalMemory(), builder: &builder)
    var writer = _Demangler.LegacyWriter(nodes: builder.nodes, table: legacyWriterTable)
    guard let text = writer.write(root) else { return -1 }
    if let output = unsafe output, text.count <= capacity {
      for (index, byte) in text.enumerated() { unsafe output[index] = byte }
    }
    return text.count
  } catch {
    return -1
  }
}
