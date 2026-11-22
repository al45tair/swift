// How a name is demangled into values: the machine is given room, the name is read, and the builder
// is asked for what it says.


@available(SwiftStdlib 6.4, *)
extension _Demangler.Machine where Context: _Demangler.TypeMachineContext, Context.Builder: _Demangler.TypeBuilder {
  mutating func run() throws(_Demangler.DemangleError) -> _Demangler.Entry {
    position = 0
    // The name that the Objective-C runtime has of a class, in the mangling of Swift 3 and before
    if matches("_Tt") { return try readLegacyName() }
    while position < input.count {
      // A NUL where an operator is expected ends the name, as it does for the C++ demangler, so that
      // a name that has a NUL after it, with a length that is too long, still works
      if input[position] == 0 { break }
      // A 0xFF byte is alignment padding for a symbolic reference, and is skipped, as the C++ demangler
      // does, which wants an operator after it
      if input[position] == 0xFF {
        position += 1
        guard position < input.count else { throw .truncated(position: position) }
        continue
      }
      try step()
    }
    return try finish()
  }
}
@available(SwiftStdlib 6.4, *)
extension _Demangler {
  /// Makes the type that a mangled name says, with a builder.
  ///
  /// `name` is a type as it is in metadata: it doesn't start with `$s`.  It is a copy
  /// of bytes that are in `memory`, and `base` is the address in `memory` of its first
  /// byte, which is what its symbolic references are relative to; without it they are
  /// an error.  The stack and the tables are kept on the stack, which is enough for
  /// nearly every name; a name that needs more is read again with memory that is
  /// allocated.
  static func demangleType<Builder: TypeBuilder, Memory: DemanglerMemory>(
    _ name: Span<UInt8>,
    at base: Memory.Address?,
    memory: Memory,
    builder: inout Builder
  ) throws(DemangleError) -> Builder.Value where Memory.Address == Builder.Address {
    var rawStorage = InlineArray<512, UInt64>(uninitialized: ())
    var stackStorage = InlineArray<128, Entry>(uninitialized: ())
    var tableStorage = InlineArray<128, Entry>(uninitialized: ())
    var itemsStorage = InlineArray<128, Entry>(uninitialized: ())
    var scratchStorage = InlineArray<64, Entry>(uninitialized: ())
    var nodeStorage = InlineArray<512, Node>(uninitialized: ())
    var kidStorage = InlineArray<1024, Int32>(uninitialized: ())
    var chunkStorage = InlineArray<384, Int32>(uninitialized: ())
    var wordStorage = InlineArray<52, Int32>(uninitialized: ())
    var byteStorage = InlineArray<512, UInt8>(uninitialized: ())
    do {
      // The values are made in place, as `InlineArray` would copy them out of a buffer.  Each room is at
      // most 1,024 bytes, which is the most that `withUnsafeTemporaryAllocation` keeps on the stack: a
      // name that has more values is read again with more room
      let roomForValues = max(16, 1024 / MemoryLayout<Builder.Value>.stride)
      return try withUnsafeTemporaryAllocation(of: Builder.Value.self, capacity: roomForValues) { (values) throws(DemangleError) in
        try withUnsafeTemporaryAllocation(of: Builder.Value.self, capacity: roomForValues) { (valueScratch) throws(DemangleError) in
          try withUnsafeMutablePointer(to: &rawStorage) { (rawPointer) throws(DemangleError) in
            // The builder is worked on where it is, so that it isn't copied in and out
            try withUnsafeMutablePointer(to: &builder) { (builderPointer) throws(DemangleError) in
              unsafe try attempt(
                name, base: base, memory: memory, builder: builderPointer,
                values: values, valueScratch: valueScratch,
                rawScratch: UnsafeMutableBufferPointer(
                  start: UnsafeMutableRawPointer(rawPointer).assumingMemoryBound(to: UInt64.self), count: 512),
                stack: stackStorage.mutableSpan, table: tableStorage.mutableSpan,
                items: itemsStorage.mutableSpan, scratch: scratchStorage.mutableSpan,
                nodes: nodeStorage.mutableSpan, kids: kidStorage.mutableSpan,
                chunks: chunkStorage.mutableSpan, words: wordStorage.mutableSpan,
                bytes: byteStorage.mutableSpan)
            }
          }
        }
      }
    } catch {
      switch error {
        case .stackFull, .tableFull, .listsFull, .nodesFull:
          return try demangleTypeWithMoreRoom(name, base: base, memory: memory, builder: &builder)
        default:
          throw error
      }
    }
  }

  /// Makes the type that a mangled name says, with a builder.
  ///
  /// Nothing is read from memory, so a symbolic reference in `name` is an error.
  static func demangleType<Builder: TypeBuilder>(
    _ name: Span<UInt8>,
    builder: inout Builder
  ) throws(DemangleError) -> Builder.Value where Builder.Address == UInt {
    return try demangleType(name, at: nil, memory: NoMemory(), builder: &builder)
  }

  /// Says that the symbolic references of a name are followed, in `demangleType(_:symbolicReferences:builder:)`
  struct AllowedReferences: Sendable {
    static var allowed: AllowedReferences { AllowedReferences() }
  }

  /// Says that the symbolic references of a name aren't followed, in `demangleType(_:symbolicReferences:builder:)`
  struct NotAllowedReferences: Sendable {
    static var notAllowed: NotAllowedReferences { NotAllowedReferences() }
  }

  /// Makes the type that a mangled name in this process says, with a builder, and follows its
  /// symbolic references: each is an offset from where it is in `name`, and what it points to is
  /// read from the memory of this process.  The bytes of `name` have to be where its references
  /// expect them to be, not a copy.
  ///
  /// This is unsafe because the name decides what is read: a name that isn't trusted can make it
  /// read any address.  Use it for a name that is known to have good references, such as one that
  /// is in a binary's metadata.
  @unsafe
  static func demangleType<Builder: TypeBuilder>(
    _ name: UnsafeBufferPointer<UInt8>,
    symbolicReferences: AllowedReferences,
    builder: inout Builder
  ) throws(DemangleError) -> Builder.Value where Builder.Address == UInt {
    let base = unsafe name.baseAddress.map { UInt(bitPattern: $0) }
    return try unsafe demangleType(name.span, at: base, memory: LocalMemory(), builder: &builder)
  }

  /// Makes the type that a mangled name in memory that is `name` says, with a builder, and doesn't
  /// follow its symbolic references: one is an error.  It can be given a pointer and a length,
  /// which are trusted to be those of bytes that are there.
  static func demangleType<Builder: TypeBuilder>(
    _ name: UnsafeBufferPointer<UInt8>,
    symbolicReferences: NotAllowedReferences,
    builder: inout Builder
  ) throws(DemangleError) -> Builder.Value where Builder.Address == UInt {
    return try unsafe demangleType(name.span, builder: &builder)
  }
}

@available(SwiftStdlib 6.4, *)
private func attempt<Builder: _Demangler.TypeBuilder, Memory: _Demangler.DemanglerMemory>(
  _ name: Span<UInt8>,
  base: Memory.Address?,
  memory: Memory,
  builder: UnsafeMutablePointer<Builder>,
  values: UnsafeMutableBufferPointer<Builder.Value>,
  valueScratch: UnsafeMutableBufferPointer<Builder.Value>,
  rawScratch: UnsafeMutableBufferPointer<UInt64>,
  stack: consuming MutableSpan<_Demangler.Entry>,
  table: consuming MutableSpan<_Demangler.Entry>,
  items: consuming MutableSpan<_Demangler.Entry>,
  scratch: consuming MutableSpan<_Demangler.Entry>,
  nodes: consuming MutableSpan<_Demangler.Node>,
  kids: consuming MutableSpan<Int32>,
  chunks: consuming MutableSpan<Int32>,
  words: consuming MutableSpan<Int32>,
  bytes: consuming MutableSpan<UInt8>
) throws(_Demangler.DemangleError) -> Builder.Value where Memory.Address == Builder.Address {
  var machine = unsafe _Demangler.Machine<_Demangler.TypeContext<Builder, Memory>>(
    input: name, stack: stack, table: table, items: items, scratch: scratch,
    nodes: nodes, kids: kids, chunks: chunks, words: words, bytes: bytes,
    options: _Demangler.MachineOptions(), hidingModule: Span<UInt8>(),
    context: _Demangler.TypeContext(
      builder: builder, memory: memory, nameBase: base,
      values: values, valueScratch: valueScratch, rawScratch: rawScratch))
  let result = try machine.run()
  return try machine.valueOf(result)
}

/// Another go at a name that needed more room, with room that is allocated
@available(SwiftStdlib 6.4, *)
private func demangleTypeWithMoreRoom<Builder: _Demangler.TypeBuilder, Memory: _Demangler.DemanglerMemory>(
  _ name: Span<UInt8>,
  base: Memory.Address?,
  memory: Memory,
  builder: inout Builder
) throws(_Demangler.DemangleError) -> Builder.Value where Memory.Address == Builder.Address {
  let entryCount = 4096
  let nodeCount = 32000
  let kidCount = 65536
  let stackCount = nodeCount
  let entries = UnsafeMutableBufferPointer<_Demangler.Entry>.allocate(capacity: stackCount * 2 + entryCount * 2)
  let values = UnsafeMutableBufferPointer<Builder.Value>.allocate(capacity: nodeCount + stackCount)
  let raw = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 65536)
  let nodes = UnsafeMutableBufferPointer<_Demangler.Node>.allocate(capacity: nodeCount)
  let kids = UnsafeMutableBufferPointer<Int32>.allocate(capacity: kidCount)
  let chunks = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 49152)
  let words = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 52)
  let bytes = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 65536)
  defer {
    unsafe bytes.deallocate()
    unsafe entries.deallocate()
    unsafe values.deallocate()
    unsafe raw.deallocate()
    unsafe nodes.deallocate()
    unsafe kids.deallocate()
    unsafe chunks.deallocate()
    unsafe words.deallocate()
  }
  unsafe nodes[0] = _Demangler.Node.empty
  let entryBase = unsafe entries.baseAddress.unsafelyUnwrapped
  let valueBase = unsafe values.baseAddress.unsafelyUnwrapped
  // The builder is worked on where it is, so that it isn't copied in and out
  return try withUnsafeMutablePointer(to: &builder) { (builderPointer) throws(_Demangler.DemangleError) in
    unsafe try attempt(
      name, base: base, memory: memory, builder: builderPointer,
      values: UnsafeMutableBufferPointer(start: valueBase, count: nodeCount),
      valueScratch: UnsafeMutableBufferPointer(start: valueBase + nodeCount, count: stackCount),
      rawScratch: raw,
      stack: UnsafeMutableBufferPointer(start: entryBase, count: stackCount).mutableSpan,
      table: UnsafeMutableBufferPointer(start: entryBase + stackCount, count: entryCount).mutableSpan,
      items: UnsafeMutableBufferPointer(start: entryBase + stackCount + entryCount, count: entryCount).mutableSpan,
      scratch: UnsafeMutableBufferPointer(start: entryBase + stackCount + 2 * entryCount, count: stackCount).mutableSpan,
      nodes: nodes.mutableSpan,
      kids: kids.mutableSpan,
      chunks: chunks.mutableSpan,
      words: words.mutableSpan,
      bytes: bytes.mutableSpan)
  }
}
@available(SwiftStdlib 6.4, *)
extension _Demangler {
  /// Makes the type that the mangled name at `address` in `memory` says, with a builder.
  ///
  /// The name is copied out of the memory, and then read as it is by
  /// `demangleType(_:at:memory:builder:)`.
  static func demangleType<Builder: TypeBuilder, Memory: DemanglerMemory>(
    at address: Memory.Address,
    memory: Memory,
    builder: inout Builder
  ) throws(DemangleError) -> Builder.Value where Memory.Address == Builder.Address {
    // A short name is read into room on the stack
    let short = try withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 512) {
      (room) throws(DemangleError) -> Builder.Value? in
      var output = unsafe OutputSpan<UInt8>(buffer: room, initializedCount: 0)
      guard let length = try readMangledName(from: address, memory: memory, into: &output) else { return nil }
      return try demangleType(output.span.extracting(0..<length), at: address, memory: memory, builder: &builder)
    }
    if let short { return short }
    // A long name
    let capacity = 65536
    var length = 0
    let big = try [UInt8](capacity: capacity) { (output: inout OutputSpan<UInt8>) throws(DemangleError) in
      guard let found = try readMangledName(from: address, memory: memory, into: &output) else {
        throw .nodesFull(position: capacity)
      }
      length = found
    }
    return try demangleType(big.span.extracting(0..<length), at: address, memory: memory, builder: &builder)
  }
}