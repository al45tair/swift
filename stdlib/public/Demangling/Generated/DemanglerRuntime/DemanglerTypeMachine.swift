/// The part of a demangler that makes values with a builder which doesn't depend on the grammar: the
/// builder's room, the names that it is given, and the tokens that stand for values and not text.

@available(SwiftStdlib 6.4, *)
extension _Demangler.Machine where Context: _Demangler.TypeMachineContext {
  /// What the builder made, or an error if it couldn't make it
  @inline(__always)
  func need(_ value: Context.Builder.Value?) throws(_Demangler.DemangleError) -> Context.Builder.Value {
    guard let value else { throw .builderFailed(position: position) }
    return value
  }

  /// Keeps a value that the builder made, and says which it is
  mutating func addValue(_ value: Context.Builder.Value) throws(_Demangler.DemangleError) -> Int32 {
    guard let number = context.addValue(value) else { throw .tableFull(position: position) }
    return Int32(truncatingIfNeeded: number)
  }

  /// The value that an entry stands for, which `addValue` kept
  func storedValue(_ entry: _Demangler.Entry) -> Context.Builder.Value {
    return context.value(at: Int(entry.text))
  }

  /// Adds a value to the scratch for the values of a list, which there has to be room for
  mutating func pushScratchValue(_ value: Context.Builder.Value) throws(_Demangler.DemangleError) {
    guard context.valueScratchCount < context.valueScratchCapacity else { throw .listsFull(position: position) }
    context.setScratchValue(value, at: context.valueScratchCount)
    context.valueScratchCount += 1
  }

  /// The values that were added to the scratch from where it was when `first` was read
  func scratchValues(from first: Int) -> _Demangler.List<Context.Builder.Value> {
    return context.scratchValues(from: first, count: context.valueScratchCount - first)
  }

  /// One of what a recipe is made of
  func recipeItem(_ entry: _Demangler.Entry, _ index: Int) -> _Demangler.Entry {
    return unsafe items[unchecked: Int(entry.prefix) + index]
  }

  /// The address that a symbolic reference stands for
  func symbolicAddress(_ entry: _Demangler.Entry) throws(_Demangler.DemangleError) -> Context.Builder.Address {
    guard let base = context.nameBase else { throw .unsupported(position: position) }
    return context.memory.address(base, offsetBy: Int(Int32(truncatingIfNeeded: entry.flags)))
  }

  /// A substitution, except for a symbolic reference to the descriptor of an opaque type, which the
  /// C++ demangler doesn't make one of: what the builder says decides, as it is when the reference is
  /// read, and not when it is used, that the substitutions after it are numbered
  mutating func addSubstitution(_ entry: _Demangler.Entry, unlessOpaqueIndirect indirect: Bool) throws(_Demangler.DemangleError) {
    if let base = context.nameBase {
      let address = context.memory.address(base, offsetBy: Int(Int32(truncatingIfNeeded: entry.flags)))
      if context.builder.isOpaqueReference(address: address, indirect: indirect) { return }
    }
    try appendSubstitution(entry)
  }

  /// The depth and index that a generic parameter token read
  func genericParameterIndex(_ entry: _Demangler.Entry) -> _Demangler.GenericParamIndex {
    return _Demangler.GenericParamIndex(depth: Int((entry.flags >> 16) & 0x7fff), index: Int(entry.flags & 0xffff))
  }

  /// A name that is text that is in the program
  func staticName(_ text: StaticString) -> _Demangler.Name {
    return unsafe _Demangler.Name(UnsafeBufferPointer(start: text.utf8Start, count: text.utf8CodeUnitCount))
  }

  /// Room for a list of data, which is kept until `releaseScratch`
  mutating func rawList<T: ~Copyable>(
    of type: T.Type, count: Int
  ) throws(_Demangler.DemangleError) -> _Demangler.ListWriter<T> {
    guard let writer = context.rawWriter(of: type, count: count) else { throw .listsFull(position: position) }
    return writer
  }

  /// Lets go of the room that lists of data and of values have, after a call
  mutating func releaseScratch() {
    context.valueScratchCount = 0
    context.rawScratchCount = 0
  }

  /// How many items an entry has: none if it is nothing, and otherwise its list, or itself
  func itemCount(_ entry: _Demangler.Entry) -> Int {
    if entry.listCount >= 0 { return entry.listCount }
    return entry.isAbsent ? 0 : 1
  }

  /// An item of an entry
  func item(_ entry: _Demangler.Entry, _ index: Int) -> _Demangler.Entry {
    if entry.listCount >= 0 {
      return index < entry.listCount ? items[entry.listStart + index] : _Demangler.Entry.absent
    }
    return index == 0 && !entry.isAbsent ? entry : _Demangler.Entry.absent
  }

  /// The bytes of the text of an entry, as a name, which is valid for as long as the machine is
  mutating func name(_ entry: _Demangler.Entry) throws(_Demangler.DemangleError) -> _Demangler.Name {
    let node = nodes[Int(entry.text)]
    switch node.tag {
      case .none:
        return unsafe _Demangler.Name(UnsafeBufferPointer(start: nil, count: 0))
      case .input:
        let start = Int(node.payload >> 32)
        return unsafe _Demangler.Name(UnsafeBufferPointer(start: inputBase.unsafelyUnwrapped + start, count: Int(node.length)))
      case .literal:
        let pointer = unsafe UnsafePointer<UInt8>(bitPattern: UInt(truncatingIfNeeded: node.payload))
        return unsafe _Demangler.Name(UnsafeBufferPointer(start: pointer, count: Int(node.length)))
      case .generated:
        let start = Int(node.payload >> 32)
        return bytes.withUnsafeBufferPointer { buffer in
          unsafe _Demangler.Name(UnsafeBufferPointer(start: buffer.baseAddress.unsafelyUnwrapped + start, count: Int(node.length)))
        }
      case .list:
        // Put the pieces together after the other generated bytes
        let start = byteCount
        try appendBytes(of: entry.text, depth: 0)
        let count = byteCount - start
        return bytes.withUnsafeBufferPointer { buffer in
          unsafe _Demangler.Name(UnsafeBufferPointer(start: buffer.baseAddress.unsafelyUnwrapped + start, count: count))
        }
    }
  }

  /// Adds the bytes of a node to the generated bytes
  mutating func appendBytes(of id: Int32, depth: Int) throws(_Demangler.DemangleError) {
    guard depth < 8 else { throw .unsupported(position: position) }
    let node = nodes[Int(id)]
    switch node.tag {
      case .none:
        break
      case .list:
        let start = Int(node.payload >> 32)
        let count = Int(node.payload & 0xffff_ffff)
        var i = 0
        while i < count {
          try appendBytes(of: kids[start + i], depth: depth + 1)
          i += 1
        }
      case .input, .literal, .generated:
        let length = Int(node.length)
        guard byteCount + length <= bytes.count else { throw .nodesFull(position: position) }
        var i = 0
        while i < length {
          switch node.tag {
            case .input:
              unsafe bytes[unchecked: byteCount + i] = input[Int(node.payload >> 32) + i]
            case .literal:
              let pointer = unsafe UnsafePointer<UInt8>(bitPattern: UInt(truncatingIfNeeded: node.payload)).unsafelyUnwrapped
              unsafe bytes[unchecked: byteCount + i] = pointer[i]
            default:
              unsafe bytes[unchecked: byteCount + i] = bytes[Int(node.payload >> 32) + i]
          }
          i += 1
        }
        byteCount += length
    }
  }

  /// A generic parameter: `s` for the `Self` of a constrained existential, `z` for the first
  /// parameter at the first depth, `d` and two numbers for a depth and index, or one number for
  /// an index at the first depth.  The depth and index are kept in the entry's flags.
  mutating func readToken_GENERIC_PARAM_INDEX() throws(_Demangler.DemangleError) -> _Demangler.Entry? {
    var p = position
    guard p < inputCount else { return nil }
    var depth = 0
    var index = 0
    switch input[p] {
      case 0x73:
        // The `Self` of a constrained existential
        position = p + 1
        var entry = _Demangler.Entry(kind: .none, text: 0)
        entry.flags = 0x8000_0000
        return entry
      case 0x7a:
        p += 1
      case 0x64:
        guard let first = self.index(at: p + 1), let second = self.index(at: first.end) else { return nil }
        depth = first.value + 1
        index = second.value
        p = second.end
      default:
        guard let found = self.index(at: p) else { return nil }
        index = found.value + 1
        p = found.end
    }
    var entry = _Demangler.Entry(kind: .none, text: 0)
    entry.flags = 0x8000_0000 | _Demangler.EntryFlags(truncatingIfNeeded: depth) << 16 | _Demangler.EntryFlags(truncatingIfNeeded: index)
    // Where the parameter is, for a marker to be found by the counts
    if depth < 8 && index < 16 {
      entry.place = UInt8(1 + depth * 16 + index)
    }
    position = p
    return entry
  }

  /// How many generic parameters there are at each depth: `l` alone for one at the first depth,
  /// or `r`, then a count for each depth (`z` for none), then `l`.  The counts are items of the entry.
  mutating func readToken_GENERIC_PARAM_COUNTS() throws(_Demangler.DemangleError) -> _Demangler.Entry? {
    var p = position
    guard p < inputCount else { return nil }
    let start = itemsCount
    // Just `l`: one parameter at the first depth
    if input[p] == 0x6c {
      try appendItem(integerEntry(1))
      position = p + 1
    } else {
      guard input[p] == 0x72 else { return nil }
      p += 1
      while true {
        guard p < inputCount else { itemsCount = start; return nil }
        if input[p] == 0x6c {
          p += 1
          break
        }
        var count = 0
        if input[p] == 0x7a {
          p += 1
        } else {
          guard let found = index(at: p) else { itemsCount = start; return nil }
          count = found.value + 1
          p = found.end
        }
        try appendItem(integerEntry(count))
      }
      position = p
    }
    // How many parameters there are at each depth, as a list of numbers
    var entry = _Demangler.Entry(kind: .none, text: 0)
    entry.flags = 0x8000_0000
    entry.listStart = start
    entry.listCount = itemsCount - start
    return entry
  }

  /// The kind of an inverse requirement, a number from 0 to 2.
  mutating func readToken_INVERSE_KIND() throws(_Demangler.DemangleError) -> _Demangler.Entry? {
    guard let found = index(at: position), found.value <= 2 else { return nil }
    position = found.end
    return integerEntry(found.value)
  }

  /// An entry that stands for the number `number`, kept in its flags.
  func integerEntry(_ number: Int) -> _Demangler.Entry {
    var entry = _Demangler.Entry(kind: .none, text: 0)
    entry.variant = 2
    entry.flags = _Demangler.EntryFlags(truncatingIfNeeded: number)
    return entry
  }

  /// The number that an entry's text is, as the bits of an `Int` that the memory that the name is read from has: a number
  /// that is more than that `Int` can be is one that has its high bit set, and a builder says no to it.  The width is the
  /// size of a pointer in the memory, or of the `Int` of this platform if that is smaller, so that a name that is read from
  /// the memory of a process with 4-byte pointers has no number that is more than 32 bits, whatever reads it.
  func integerValue(_ entry: _Demangler.Entry) throws(_Demangler.DemangleError) -> Int {
    let (value, overflow) = integerDigits(entry)
    let width = min(context.memory.pointerSize, MemoryLayout<Int>.size) * 8
    guard !overflow else { throw .unsupported(position: position) }
    if width >= 64 {
      guard let bits = UInt(exactly: value) else { throw .unsupported(position: position) }
      return Int(bitPattern: bits)
    }
    guard value >> UInt64(width) == 0 else { throw .unsupported(position: position) }
    // The high bit of the width is the sign, and the sign is extended to the bits of an `Int` that there are
    if value >> UInt64(width - 1) != 0 { return Int(truncatingIfNeeded: Int64(bitPattern: value | ~((1 << UInt64(width)) - 1))) }
    return Int(truncatingIfNeeded: value)
  }

  /// A byte that marks an absolute symbolic reference and an address, which is as many bytes as a pointer
  /// has in the memory that the name is read from, and not as many as one has here.
  mutating func readToken_ABSOLUTE_SYMBOLIC_REFERENCE() throws(_Demangler.DemangleError) -> _Demangler.Entry? {
    guard position < inputCount, input[position] >= 0x18, input[position] <= 0x1f else { return nil }
    let end = position + 1 + context.memory.pointerSize
    guard end <= inputCount else { return nil }
    let entry = _Demangler.Entry(kind: .none, text: try inputNode(position, end))
    position = end
    return entry
  }

  /// Four bytes, in the byte order of the memory, that are a signed displacement from the
  /// position where they start.  The entry holds the position that this gives, in its flags.
  mutating func readToken_RELATIVE_OFFSET() throws(_Demangler.DemangleError) -> _Demangler.Entry? {
    guard position + 4 <= inputCount else { return nil }
    var raw: UInt32 = 0
    var i = 0
    while i < 4 {
      let byte = UInt32(input[position + i])
      raw |= context.memory.isLittleEndian ? byte << UInt32(8 * i) : byte << UInt32(24 - 8 * i)
      i += 1
    }
    let displacement = position + Int(Int32(bitPattern: raw))
    var entry = _Demangler.Entry(kind: .none, text: 0)
    entry.variant = 1
    entry.flags = _Demangler.EntryFlags(truncatingIfNeeded: UInt32(bitPattern: Int32(truncatingIfNeeded: displacement)))
    position += 4
    return entry
  }
}