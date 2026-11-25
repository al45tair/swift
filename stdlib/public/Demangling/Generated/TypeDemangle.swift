// How a name is demangled into values: the machine is given room, the name is read, and the builder
// is asked for what it says.


@available(SwiftStdlib 6.4, *)
extension _Demangler.Machine where Context: _Demangler.TypeMachineContext, Context.Builder: _Demangler.TypeBuilder {
  /// Reads the whole name, stopping at a NUL and skipping 0xFF padding, and returns what is left on the stack as the result.
  /// A name that starts with `_Tt` is read as a legacy class name.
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
  /// How much room the machine is given for a name that needed more than the three sizes on the stack:
  /// what a name of that length needs, from what the names of the SDK need, with room to spare, times
  /// `scale`.  It is on the stack if each part is no more than the 1,024 bytes that
  /// `withUnsafeTemporaryAllocation` keeps there, and allocated if not.
  struct Room {
    let stack: Int
    let table: Int
    let items: Int
    let scratch: Int
    let nodes: Int
    let kids: Int
    let chunks: Int
    let bytes: Int
    let raw: Int
    let values: Int
    let valueScratch: Int

    /// The most that a number that an entry keeps (of a node, a value, an item or a place in the scratch) can say,
    /// which is a signed 16 bits.  It isn't more than this, however long the name is.
    static let numberLimit = 32000
    /// The most items that there can be, which is what an unsigned 16 bits can say
    static let itemLimit = 65000

    /// Works out each size from the length of the name, times `scale`.  `legacy` is for the name that the
    /// Objective-C runtime has of a class, which is read with a frame for each thing that is being read and
    /// the operands that are waiting for it, and has no text.
    init(nameLength n: Int, scale: Int, legacy: Bool = false) {
      let limit = Room.numberLimit
      if legacy {
        stack = min(limit, scale * (8 + n / 4))
        table = min(limit, scale * (4 + n / 8))
        items = min(Room.itemLimit, scale * (4 + n / 8))
        scratch = min(limit, scale * (8 + n / 6))
        nodes = min(limit, scale * (8 + n / 6))
        kids = scale * 8
        chunks = 3 * scale * 6 + 2
        bytes = scale * 8
        raw = scale * (16 + n / 4)
        values = min(limit, scale * (8 + n / 4))
        valueScratch = scale * (4 + n / 8)
        return
      }
      stack = min(limit, scale * (8 + n / 8))
      table = min(limit, scale * (10 + n / 6))
      items = min(Room.itemLimit, scale * (10 + n / 10))
      scratch = scale * 6
      nodes = min(limit, scale * (16 + n / 6))
      kids = scale * (8 + n / 6)
      // Three numbers for each chunk, and two more
      chunks = 3 * scale * (6 + n / 10) + 2
      bytes = scale * (8 + n * 3 / 2)
      raw = scale * 24
      values = min(limit, scale * (12 + n / 8))
      valueScratch = scale * 4
    }
  }

  /// Makes the type that a mangled name says, with a builder.
  ///
  /// `name` is a type as it is in metadata: it doesn't start with `$s`.  It is a copy
  /// of bytes that are in `memory`, and `base` is the address in `memory` of its first
  /// byte, which is what its symbolic references are relative to; without it they are
  /// an error.  The machine is given room on the stack, in one of three sizes by the length
  /// of the name, so that a nested lookup takes only as much of the stack as that.  It is
  /// enough for nearly every name: a name that needs more is read again with room that is made
  /// to fit, and then with room that is allocated.
  static func demangleType<Builder: TypeBuilder, Memory: DemanglerMemory>(
    _ name: Span<UInt8>,
    at base: Memory.Address?,
    memory: Memory,
    builder: inout Builder
  ) throws(DemangleError) -> Builder.Value where Memory.Address == Builder.Address {
    // The name of a class that the Objective-C runtime has is read with room of its own
    if name.count >= 3, name[0] == UInt8(ascii: "_"), name[1] == UInt8(ascii: "T"), name[2] == UInt8(ascii: "t") {
      return try demangleLegacy(name, base: base, memory: memory, builder: &builder)
    }
    do {
      if name.count <= 48 {
        return try demangleSmall(name, base: base, memory: memory, builder: &builder)
      } else if name.count <= 100 {
        return try demangleMedium(name, base: base, memory: memory, builder: &builder)
      } else if name.count <= 200 {
        return try demangleLarge(name, base: base, memory: memory, builder: &builder)
      }
    } catch {
      switch error {
        case .stackFull, .tableFull, .listsFull, .nodesFull:
          break
        default:
          throw error
      }
    }
    do {
      return try demangleScaled(name, base: base, memory: memory, builder: &builder, scale: 8)
    } catch {
      switch error {
        case .stackFull, .tableFull, .listsFull, .nodesFull:
          return try demangleTypeWithMoreRoom(name, base: base, memory: memory, builder: &builder)
        default:
          throw error
      }
    }
  }
}

// The three sizes of room.  What the names of the SDK need is under half of these (the most for a name
// of 100 bytes is 6 entries of the stack, 18 of the table, 21 nodes and 137 bytes of text).  Each is
// in a function of its own, so that the frame of a lookup has only the room that its name asks for.

/// A go at a name with the smallest of the three sizes of room, which is on the stack.
@inline(never)
@available(SwiftStdlib 6.4, *)
private func demangleSmall<Builder: _Demangler.TypeBuilder, Memory: _Demangler.DemanglerMemory>(
  _ name: Span<UInt8>, base: Memory.Address?, memory: Memory, builder: inout Builder
) throws(_Demangler.DemangleError) -> Builder.Value where Memory.Address == Builder.Address {
  var stack = InlineArray<10, _Demangler.Entry>(uninitialized: ())
  var table = InlineArray<16, _Demangler.Entry>(uninitialized: ())
  var items = InlineArray<12, _Demangler.Entry>(uninitialized: ())
  var scratch = InlineArray<8, _Demangler.Entry>(uninitialized: ())
  var nodes = InlineArray<24, _Demangler.Node>(uninitialized: ())
  var kids = InlineArray<16, Int32>(uninitialized: ())
  var chunks = InlineArray<26, Int32>(uninitialized: ())
  var words = InlineArray<52, Int32>(uninitialized: ())
  var bytes = InlineArray<96, UInt8>(uninitialized: ())
  var raw = InlineArray<16, UInt64>(uninitialized: ())
  return try demangleWithRoom(
    name, base: base, memory: memory, builder: &builder, values: 16, raw: &raw,
    stack: &stack, table: &table, items: &items, scratch: &scratch,
    nodes: &nodes, kids: &kids, chunks: &chunks, words: &words, bytes: &bytes)
}

/// A go at a name with the middle of the three sizes of room, which is on the stack.
@inline(never)
@available(SwiftStdlib 6.4, *)
private func demangleMedium<Builder: _Demangler.TypeBuilder, Memory: _Demangler.DemanglerMemory>(
  _ name: Span<UInt8>, base: Memory.Address?, memory: Memory, builder: inout Builder
) throws(_Demangler.DemangleError) -> Builder.Value where Memory.Address == Builder.Address {
  var stack = InlineArray<10, _Demangler.Entry>(uninitialized: ())
  var table = InlineArray<24, _Demangler.Entry>(uninitialized: ())
  var items = InlineArray<16, _Demangler.Entry>(uninitialized: ())
  var scratch = InlineArray<8, _Demangler.Entry>(uninitialized: ())
  var nodes = InlineArray<32, _Demangler.Node>(uninitialized: ())
  var kids = InlineArray<24, Int32>(uninitialized: ())
  var chunks = InlineArray<32, Int32>(uninitialized: ())
  var words = InlineArray<52, Int32>(uninitialized: ())
  var bytes = InlineArray<176, UInt8>(uninitialized: ())
  var raw = InlineArray<24, UInt64>(uninitialized: ())
  return try demangleWithRoom(
    name, base: base, memory: memory, builder: &builder, values: 24, raw: &raw,
    stack: &stack, table: &table, items: &items, scratch: &scratch,
    nodes: &nodes, kids: &kids, chunks: &chunks, words: &words, bytes: &bytes)
}

/// A go at a name with the largest of the three sizes of room, which is on the stack.
@inline(never)
@available(SwiftStdlib 6.4, *)
private func demangleLarge<Builder: _Demangler.TypeBuilder, Memory: _Demangler.DemanglerMemory>(
  _ name: Span<UInt8>, base: Memory.Address?, memory: Memory, builder: inout Builder
) throws(_Demangler.DemangleError) -> Builder.Value where Memory.Address == Builder.Address {
  var stack = InlineArray<12, _Demangler.Entry>(uninitialized: ())
  var table = InlineArray<36, _Demangler.Entry>(uninitialized: ())
  var items = InlineArray<20, _Demangler.Entry>(uninitialized: ())
  var scratch = InlineArray<8, _Demangler.Entry>(uninitialized: ())
  var nodes = InlineArray<48, _Demangler.Node>(uninitialized: ())
  var kids = InlineArray<40, Int32>(uninitialized: ())
  var chunks = InlineArray<50, Int32>(uninitialized: ())
  var words = InlineArray<52, Int32>(uninitialized: ())
  var bytes = InlineArray<320, UInt8>(uninitialized: ())
  var raw = InlineArray<24, UInt64>(uninitialized: ())
  return try demangleWithRoom(
    name, base: base, memory: memory, builder: &builder, values: 40, raw: &raw,
    stack: &stack, table: &table, items: &items, scratch: &scratch,
    nodes: &nodes, kids: &kids, chunks: &chunks, words: &words, bytes: &bytes)
}

// The room for the name that the Objective-C runtime has of a class.  What the names that were measured
// need (a name of 57 bytes with a tuple and a function in it took 14 frames of the stack, 13 operands, 4 of
// the table, 27 items, 9 nodes, 14 values, 3 for a list of them and 30 of the raw scratch) is under two
// thirds of each size.

/// The name of a class, with the three sizes of room that are on the stack, then room that is made to fit
/// it, and then room that is allocated
@available(SwiftStdlib 6.4, *)
private func demangleLegacy<Builder: _Demangler.TypeBuilder, Memory: _Demangler.DemanglerMemory>(
  _ name: Span<UInt8>, base: Memory.Address?, memory: Memory, builder: inout Builder
) throws(_Demangler.DemangleError) -> Builder.Value where Memory.Address == Builder.Address {
  do {
    if name.count <= 48 {
      return try demangleLegacySmall(name, base: base, memory: memory, builder: &builder)
    } else if name.count <= 100 {
      return try demangleLegacyMedium(name, base: base, memory: memory, builder: &builder)
    } else if name.count <= 200 {
      return try demangleLegacyLarge(name, base: base, memory: memory, builder: &builder)
    }
  } catch {
    switch error {
      case .stackFull, .tableFull, .listsFull, .nodesFull:
        break
      default:
        throw error
    }
  }
  do {
    return try demangleScaled(name, base: base, memory: memory, builder: &builder, scale: 8, legacy: true)
  } catch {
    switch error {
      case .stackFull, .tableFull, .listsFull, .nodesFull:
        return try demangleTypeWithMoreRoom(name, base: base, memory: memory, builder: &builder)
      default:
        throw error
    }
  }
}

@inline(never)
@available(SwiftStdlib 6.4, *)
private func demangleLegacySmall<Builder: _Demangler.TypeBuilder, Memory: _Demangler.DemanglerMemory>(
  _ name: Span<UInt8>, base: Memory.Address?, memory: Memory, builder: inout Builder
) throws(_Demangler.DemangleError) -> Builder.Value where Memory.Address == Builder.Address {
  var stack = InlineArray<24, _Demangler.Entry>(uninitialized: ())
  var table = InlineArray<12, _Demangler.Entry>(uninitialized: ())
  var items = InlineArray<32, _Demangler.Entry>(uninitialized: ())
  var scratch = InlineArray<16, _Demangler.Entry>(uninitialized: ())
  var nodes = InlineArray<20, _Demangler.Node>(uninitialized: ())
  var kids = InlineArray<8, Int32>(uninitialized: ())
  var chunks = InlineArray<8, Int32>(uninitialized: ())
  var words = InlineArray<52, Int32>(uninitialized: ())
  var bytes = InlineArray<8, UInt8>(uninitialized: ())
  var raw = InlineArray<48, UInt64>(uninitialized: ())
  return try demangleWithRoom(
    name, base: base, memory: memory, builder: &builder, values: 24, valueScratch: 8, raw: &raw,
    stack: &stack, table: &table, items: &items, scratch: &scratch,
    nodes: &nodes, kids: &kids, chunks: &chunks, words: &words, bytes: &bytes)
}

@inline(never)
@available(SwiftStdlib 6.4, *)
private func demangleLegacyMedium<Builder: _Demangler.TypeBuilder, Memory: _Demangler.DemanglerMemory>(
  _ name: Span<UInt8>, base: Memory.Address?, memory: Memory, builder: inout Builder
) throws(_Demangler.DemangleError) -> Builder.Value where Memory.Address == Builder.Address {
  var stack = InlineArray<40, _Demangler.Entry>(uninitialized: ())
  var table = InlineArray<20, _Demangler.Entry>(uninitialized: ())
  var items = InlineArray<48, _Demangler.Entry>(uninitialized: ())
  var scratch = InlineArray<24, _Demangler.Entry>(uninitialized: ())
  var nodes = InlineArray<28, _Demangler.Node>(uninitialized: ())
  var kids = InlineArray<8, Int32>(uninitialized: ())
  var chunks = InlineArray<8, Int32>(uninitialized: ())
  var words = InlineArray<52, Int32>(uninitialized: ())
  var bytes = InlineArray<8, UInt8>(uninitialized: ())
  var raw = InlineArray<96, UInt64>(uninitialized: ())
  return try demangleWithRoom(
    name, base: base, memory: memory, builder: &builder, values: 32, valueScratch: 12, raw: &raw,
    stack: &stack, table: &table, items: &items, scratch: &scratch,
    nodes: &nodes, kids: &kids, chunks: &chunks, words: &words, bytes: &bytes)
}

@inline(never)
@available(SwiftStdlib 6.4, *)
private func demangleLegacyLarge<Builder: _Demangler.TypeBuilder, Memory: _Demangler.DemanglerMemory>(
  _ name: Span<UInt8>, base: Memory.Address?, memory: Memory, builder: inout Builder
) throws(_Demangler.DemangleError) -> Builder.Value where Memory.Address == Builder.Address {
  var stack = InlineArray<72, _Demangler.Entry>(uninitialized: ())
  var table = InlineArray<36, _Demangler.Entry>(uninitialized: ())
  var items = InlineArray<96, _Demangler.Entry>(uninitialized: ())
  var scratch = InlineArray<40, _Demangler.Entry>(uninitialized: ())
  var nodes = InlineArray<48, _Demangler.Node>(uninitialized: ())
  var kids = InlineArray<8, Int32>(uninitialized: ())
  var chunks = InlineArray<8, Int32>(uninitialized: ())
  var words = InlineArray<52, Int32>(uninitialized: ())
  var bytes = InlineArray<8, UInt8>(uninitialized: ())
  var raw = InlineArray<160, UInt64>(uninitialized: ())
  return try demangleWithRoom(
    name, base: base, memory: memory, builder: &builder, values: 56, valueScratch: 20, raw: &raw,
    stack: &stack, table: &table, items: &items, scratch: &scratch,
    nodes: &nodes, kids: &kids, chunks: &chunks, words: &words, bytes: &bytes)
}

/// A go at a name with room that is given, and room for `values` values, which is on the stack
@inline(never)
@available(SwiftStdlib 6.4, *)
private func demangleWithRoom<
  Builder: _Demangler.TypeBuilder, Memory: _Demangler.DemanglerMemory,
  let stackCount: Int, let tableCount: Int, let itemsCount: Int, let scratchCount: Int, let nodeCount: Int,
  let kidCount: Int, let chunkCount: Int, let wordCount: Int, let byteCount: Int, let rawCount: Int
>(
  _ name: Span<UInt8>,
  base: Memory.Address?,
  memory: Memory,
  builder: inout Builder,
  values valueCount: Int,
  valueScratch valueScratchSize: Int = 4,
  raw: inout InlineArray<rawCount, UInt64>,
  stack: inout InlineArray<stackCount, _Demangler.Entry>,
  table: inout InlineArray<tableCount, _Demangler.Entry>,
  items: inout InlineArray<itemsCount, _Demangler.Entry>,
  scratch: inout InlineArray<scratchCount, _Demangler.Entry>,
  nodes: inout InlineArray<nodeCount, _Demangler.Node>,
  kids: inout InlineArray<kidCount, Int32>,
  chunks: inout InlineArray<chunkCount, Int32>,
  words: inout InlineArray<wordCount, Int32>,
  bytes: inout InlineArray<byteCount, UInt8>
) throws(_Demangler.DemangleError) -> Builder.Value where Memory.Address == Builder.Address {
  // The values are made in place, as `InlineArray` would copy them out of a buffer
  return try withUnsafeTemporaryAllocation(of: Builder.Value.self, capacity: valueCount) { (values) throws(_Demangler.DemangleError) in
    try withUnsafeTemporaryAllocation(of: Builder.Value.self, capacity: valueScratchSize) { (valueScratch) throws(_Demangler.DemangleError) in
      try withUnsafeMutablePointer(to: &raw) { (rawPointer) throws(_Demangler.DemangleError) in
        // The builder is worked on where it is, so that it isn't copied in and out
        try withUnsafeMutablePointer(to: &builder) { (builderPointer) throws(_Demangler.DemangleError) in
          unsafe try attempt(
            name, base: base, memory: memory, builder: builderPointer,
            values: values, valueScratch: valueScratch,
            rawScratch: UnsafeMutableBufferPointer(
              start: UnsafeMutableRawPointer(rawPointer).assumingMemoryBound(to: UInt64.self), count: rawCount),
            stack: stack.mutableSpan, table: table.mutableSpan,
            items: items.mutableSpan, scratch: scratch.mutableSpan,
            nodes: nodes.mutableSpan, kids: kids.mutableSpan,
            chunks: chunks.mutableSpan, words: words.mutableSpan, bytes: bytes.mutableSpan)
        }
      }
    }
  }
}

/// A go at a name with the room that `Room` says for a scale
@available(SwiftStdlib 6.4, *)
private func demangleScaled<Builder: _Demangler.TypeBuilder, Memory: _Demangler.DemanglerMemory>(
  _ name: Span<UInt8>,
  base: Memory.Address?,
  memory: Memory,
  builder: inout Builder,
  scale: Int,
  legacy: Bool = false
) throws(_Demangler.DemangleError) -> Builder.Value where Memory.Address == Builder.Address {
  let room = _Demangler.Room(nameLength: name.count, scale: scale, legacy: legacy)
  var wordStorage = InlineArray<52, Int32>(uninitialized: ())
  return try withUnsafeTemporaryAllocation(of: _Demangler.Entry.self, capacity: room.stack) { (stack) throws(_Demangler.DemangleError) in
  try withUnsafeTemporaryAllocation(of: _Demangler.Entry.self, capacity: room.table) { (table) throws(_Demangler.DemangleError) in
  try withUnsafeTemporaryAllocation(of: _Demangler.Entry.self, capacity: room.items) { (items) throws(_Demangler.DemangleError) in
  try withUnsafeTemporaryAllocation(of: _Demangler.Entry.self, capacity: room.scratch) { (scratch) throws(_Demangler.DemangleError) in
  try withUnsafeTemporaryAllocation(of: _Demangler.Node.self, capacity: room.nodes) { (nodes) throws(_Demangler.DemangleError) in
  try withUnsafeTemporaryAllocation(of: Int32.self, capacity: room.kids) { (kids) throws(_Demangler.DemangleError) in
  try withUnsafeTemporaryAllocation(of: Int32.self, capacity: room.chunks) { (chunks) throws(_Demangler.DemangleError) in
  try withUnsafeTemporaryAllocation(of: UInt8.self, capacity: room.bytes) { (bytes) throws(_Demangler.DemangleError) in
  try withUnsafeTemporaryAllocation(of: UInt64.self, capacity: room.raw) { (raw) throws(_Demangler.DemangleError) in
  try withUnsafeTemporaryAllocation(of: Builder.Value.self, capacity: room.values) { (values) throws(_Demangler.DemangleError) in
  try withUnsafeTemporaryAllocation(of: Builder.Value.self, capacity: room.valueScratch) { (valueScratch) throws(_Demangler.DemangleError) in
  // The builder is worked on where it is, so that it isn't copied in and out
  try withUnsafeMutablePointer(to: &builder) { (builderPointer) throws(_Demangler.DemangleError) in
    unsafe try attempt(
      name, base: base, memory: memory, builder: builderPointer,
      values: values, valueScratch: valueScratch, rawScratch: raw,
      stack: stack.mutableSpan, table: table.mutableSpan,
      items: items.mutableSpan, scratch: scratch.mutableSpan,
      nodes: nodes.mutableSpan, kids: kids.mutableSpan,
      chunks: chunks.mutableSpan, words: wordStorage.mutableSpan,
      bytes: bytes.mutableSpan)
  }}}}}}}}}}}}
}
@available(SwiftStdlib 6.4, *)
extension _Demangler {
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

/// Makes a machine over the room that it is given, reads the name, and returns the value that the name says.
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
  // The most that a number in an entry can say, which is what the lists and the nodes have room for
  let entryCount = 4096
  let itemCount = _Demangler.Room.itemLimit
  let nodeCount = _Demangler.Room.numberLimit
  let kidCount = 65536
  let stackCount = nodeCount
  let entries = UnsafeMutableBufferPointer<_Demangler.Entry>.allocate(capacity: stackCount * 2 + entryCount + itemCount)
  let values = UnsafeMutableBufferPointer<Builder.Value>.allocate(capacity: nodeCount + stackCount)
  let raw = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 1 << 20)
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
      items: UnsafeMutableBufferPointer(start: entryBase + stackCount + entryCount, count: itemCount).mutableSpan,
      scratch: UnsafeMutableBufferPointer(start: entryBase + stackCount + entryCount + itemCount, count: stackCount).mutableSpan,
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