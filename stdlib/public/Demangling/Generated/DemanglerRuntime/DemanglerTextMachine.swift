@available(SwiftStdlib 6.4, *)
extension _Demangler {
  /// The part of a demangler that makes text which doesn't depend on the grammar: how the text
  /// that was made is written out, and the tokens that stand for text.

  /// What the machine that makes text needs besides what it has: nothing
  struct TextContext {
    /// Makes the context, which holds nothing.
    init() {}
  }
}

@available(SwiftStdlib 6.4, *)
extension _Demangler.Machine where Context == _Demangler.TextContext {
  /// Whether the text of a node starts with `other`: the bytes of `other` are all in it, in order,
  /// as far as it goes.  `offset` is how many of them it has been found to have.
  private func nodeStarts(_ id: Int32, with other: Span<UInt8>, offset: inout Int) -> Bool {
    let node = nodes[Int(id)]
    switch node.tag {
      case .none:
        return true
      case .input, .generated, .literal:
        let start = Int(node.payload >> 32)
        var i = 0
        while i < Int(node.length) {
          if offset == other.count { return true }
          let byte: UInt8
          switch node.tag {
            case .input: byte = input[start + i]
            case .generated: byte = bytes[start + i]
            default: byte = unsafe UnsafePointer<UInt8>(bitPattern: UInt(truncatingIfNeeded: node.payload)).unsafelyUnwrapped[i]
          }
          if byte != other[offset] { return false }
          offset += 1
          i += 1
        }
        return true
      case .list:
        let start = Int(node.payload >> 32)
        let count = Int(node.payload & 0xffff_ffff)
        var i = 0
        while i < count {
          if offset == other.count { return true }
          if !nodeStarts(kids[start + i], with: other, offset: &offset) { return false }
          i += 1
        }
        return true
    }
  }

  /// Whether the text of an entry is `text`
  func textEquals(_ entry: _Demangler.Entry, _ text: StaticString) -> Bool {
    let bytes = unsafe UnsafeBufferPointer(start: text.utf8Start, count: text.utf8CodeUnitCount)
    let other = unsafe bytes.span
    return Int(nodes[Int(entry.text)].length) == other.count && textStarts(entry, with: other)
  }

  /// Whether the text of an entry is the bytes, which are never the text of anything if there are none
  func textEquals(_ entry: _Demangler.Entry, _ other: Span<UInt8>) -> Bool {
    return !other.isEmpty && Int(nodes[Int(entry.text)].length) == other.count
      && textStarts(entry, with: other)
  }

  /// Whether the text of an entry starts with `text`
  func textStarts(_ entry: _Demangler.Entry, _ text: StaticString) -> Bool {
    let bytes = unsafe UnsafeBufferPointer(start: text.utf8Start, count: text.utf8CodeUnitCount)
    return textStarts(entry, with: unsafe bytes.span)
  }

  /// Whether the text of an entry starts with the bytes of `other`.
  private func textStarts(_ entry: _Demangler.Entry, with other: Span<UInt8>) -> Bool {
    var offset = 0
    return nodeStarts(entry.text, with: other, offset: &offset) && offset == other.count
  }

  /// Adds a number, in decimal, to the text that is being made.
  mutating func appendLoopIndex(_ value: Int) throws(_Demangler.DemangleError) {
    var digits = InlineArray<20, UInt8>(repeating: 0)
    var count = 0
    var rest = value
    repeat {
      digits[count] = UInt8(0x30 + rest % 10)
      count += 1
      rest /= 10
    } while rest > 0 && count < 20
    let start = byteCount
    guard byteCount + count <= bytes.count else { throw .tableFull(position: position) }
    var i = count - 1
    while i >= 0 {
      bytes[byteCount] = digits[i]
      byteCount += 1
      i -= 1
    }
    try append(_Demangler.Entry(kind: .none, text: try generatedNode(from: start)))
  }

  /// The items of an entry, with some text between them
  mutating func appendItems(_ entry: _Demangler.Entry, separator: StaticString) throws(_Demangler.DemangleError) {
    let count = itemCount(entry)
    var i = 0
    while i < count {
      if i > 0 { try append(separator) }
      try append(item(entry, i))
      i += 1
    }
  }

  /// Writes the bytes of a node at `at`, and says if it could: a list that is in a list is
  /// remembered in `frames`, four numbers each, so that this doesn't call itself, which would
  /// make how deep a name can be depend on how much C stack there is.  This works on
  /// pointers, which the caller has checked are big enough, because it is the part that the
  /// time goes in.
  private static func write(
    _ id: Int32,
    nodes: UnsafePointer<_Demangler.Node>,
    kids: UnsafePointer<Int32>,
    input: UnsafePointer<UInt8>,
    bytes: UnsafePointer<UInt8>,
    output: UnsafeMutablePointer<UInt8>,
    frames: UnsafeMutablePointer<Int32>,
    frameCount: Int
  ) -> Bool {
    let root = unsafe nodes[Int(id)]
    switch root.tag {
      case .none:
        return true
      case .input:
        unsafe copy(from: input + Int(root.payload >> 32), to: output, count: Int(root.length))
        return true
      case .literal:
        unsafe copy(from: UnsafePointer<UInt8>(bitPattern: UInt(root.payload)).unsafelyUnwrapped,
             to: output, count: Int(root.length))
        return true
      case .generated:
        unsafe copy(from: bytes + Int(root.payload >> 32), to: output, count: Int(root.length))
        return true
      case .list:
        break
    }
    var level = 0
    var k = Int(root.payload >> 32)
    var end = k + Int(root.payload & 0xffff_ffff)
    var offset = 0
    while true {
      if k == end {
        if level == 0 { return true }
        level -= 1
        k = unsafe Int(frames[level &* 4])
        end = unsafe Int(frames[level &* 4 &+ 1])
        offset = unsafe Int(frames[level &* 4 &+ 2])
        continue
      }
      let kid = unsafe kids[k]
      let child = unsafe nodes[Int(kid)]
      k &+= 1
      // Most of what is in a list is text, so don't go anywhere else for that
      switch child.tag {
        case .input:
          unsafe copy(from: input + Int(child.payload >> 32), to: output + offset, count: Int(child.length))
        case .literal:
          unsafe copy(from: UnsafePointer<UInt8>(bitPattern: UInt(child.payload)).unsafelyUnwrapped,
               to: output + offset, count: Int(child.length))
        case .generated:
          unsafe copy(from: bytes + Int(child.payload >> 32), to: output + offset, count: Int(child.length))
        case .list:
          guard level < frameCount else { return false }
          unsafe frames[level &* 4] = Int32(truncatingIfNeeded: k)
          unsafe frames[level &* 4 &+ 1] = Int32(truncatingIfNeeded: end)
          unsafe frames[level &* 4 &+ 2] = Int32(truncatingIfNeeded: offset &+ Int(child.length))
          level &+= 1
          k = Int(child.payload >> 32)
          end = k &+ Int(child.payload & 0xffff_ffff)
          continue
        case .none:
          break
      }
      offset &+= Int(child.length)
    }
  }

  /// Copies `count` bytes; the two ranges must not partly overlap.
  @inline(__always)
  private static func copy(from: UnsafePointer<UInt8>, to: UnsafeMutablePointer<UInt8>, count: Int) {
    if count <= 16 {
      // A call to memmove costs more than copying this few bytes: two loads that overlap
      // and two stores that do
      let source = unsafe UnsafeRawPointer(from)
      let destination = UnsafeMutableRawPointer(to)
      if count >= 8 {
        let first = unsafe source.loadUnaligned(as: UInt64.self)
        let last = unsafe source.loadUnaligned(fromByteOffset: count &- 8, as: UInt64.self)
        unsafe destination.storeBytes(of: first, as: UInt64.self)
        unsafe destination.storeBytes(of: last, toByteOffset: count &- 8, as: UInt64.self)
      } else if count >= 4 {
        let first = unsafe source.loadUnaligned(as: UInt32.self)
        let last = unsafe source.loadUnaligned(fromByteOffset: count &- 4, as: UInt32.self)
        unsafe destination.storeBytes(of: first, as: UInt32.self)
        unsafe destination.storeBytes(of: last, toByteOffset: count &- 4, as: UInt32.self)
      } else if count > 0 {
        let first = unsafe from[0]
        let middle = unsafe from[count >> 1]
        let last = unsafe from[count &- 1]
        unsafe to[0] = first
        unsafe to[count >> 1] = middle
        unsafe to[count &- 1] = last
      }
    } else {
      // The compiler makes this a call to memcpy, which it is for
      unsafe to.initialize(from: from, count: count)
    }
  }

  /// Writes the text of an entry at the start of the output, and says how long the text is and
  /// how much of it was written.  If it doesn't fit, `truncating` says to write what does, as far as
  /// the last whole character, and otherwise it is an error.
  mutating func writeResult(
    _ entry: _Demangler.Entry, into output: UnsafeMutableBufferPointer<UInt8>, truncating: Bool = false
  ) throws(_Demangler.DemangleError) -> (length: Int, written: Int) {
    let length = Int(nodes[Int(entry.text)].length)
    if length == 0 { return (0, 0) }
    if length > output.count {
      guard truncating else { throw .outOfSpace(position: position) }
      guard let written = unsafe writeTruncated(entry.text, into: output) else {
        throw .stackFull(position: position)
      }
      return (length, written)
    }
    let text = entry.text
    // The stack, which isn't needed any more, is where the lists that are being written are kept
    var fitted = true
    stack.withUnsafeMutableBufferPointer { stack in
      nodes.withUnsafeBufferPointer { nodes in
        kids.withUnsafeBufferPointer { kids in
          input.withUnsafeBufferPointer { input in
            bytes.withUnsafeBufferPointer { bytes in
              do {
                fitted = unsafe _Demangler.Machine.write(
                  text,
                  nodes: nodes.baseAddress.unsafelyUnwrapped,
                  kids: kids.baseAddress.unsafelyUnwrapped,
                  input: input.baseAddress.unsafelyUnwrapped,
                  bytes: bytes.baseAddress ?? input.baseAddress.unsafelyUnwrapped,
                  output: output.baseAddress.unsafelyUnwrapped,
                  frames: UnsafeMutableRawPointer(stack.baseAddress.unsafelyUnwrapped).assumingMemoryBound(to: Int32.self),
                  frameCount: stack.count)
              }
            }
          }
        }
      }
    }
    guard fitted else { throw .stackFull(position: position) }
    return (length, length)
  }

  /// Writes as much of the text at `id` as fits in `output`, which is too small for it, but not
  /// part of a character, and says how many bytes that is, or nil if the lists in it nest too
  /// deeply.  This is slower than `write`, which is for text that fits.
  private mutating func writeTruncated(
    _ id: Int32, into output: UnsafeMutableBufferPointer<UInt8>
  ) -> Int? {
    let capacity = output.count
    // The byte that comes first of what doesn't fit, to see if it is in the middle of a character
    var cut: UInt8? = nil
    var offset = 0
    /// Copies up to `count` bytes to the output at `offset`, as far as there is room.
    /// Records the first byte that doesn't fit, and advances `offset` by `count` regardless.
    func emit(_ from: UnsafePointer<UInt8>, _ count: Int) {
      if offset < capacity {
        let room = Swift.min(count, capacity &- offset)
        unsafe _Demangler.Machine.copy(from: from, to: output.baseAddress.unsafelyUnwrapped + offset, count: room)
      }
      if cut == nil && offset <= capacity && capacity < offset &+ count {
        cut = unsafe from[capacity &- offset]
      }
      offset &+= count
    }
    var complete = true
    stack.withUnsafeMutableBufferPointer { stack in
      nodes.withUnsafeBufferPointer { nodes in
        kids.withUnsafeBufferPointer { kids in
          input.withUnsafeBufferPointer { input in
            bytes.withUnsafeBufferPointer { bytes in
              let frames = unsafe UnsafeMutableRawPointer(stack.baseAddress.unsafelyUnwrapped).assumingMemoryBound(to: Int32.self)
              /// Emits the bytes of a node that isn't a list.
              func leaf(_ node: _Demangler.Node) {
                switch node.tag {
                  case .input: unsafe emit(input.baseAddress.unsafelyUnwrapped + Int(node.payload >> 32), Int(node.length))
                  case .literal: unsafe emit(UnsafePointer<UInt8>(bitPattern: UInt(node.payload)).unsafelyUnwrapped, Int(node.length))
                  case .generated:
                    unsafe emit((bytes.baseAddress ?? input.baseAddress.unsafelyUnwrapped) + Int(node.payload >> 32), Int(node.length))
                  case .none, .list: break
                }
              }
              let root = unsafe nodes[Int(id)]
              if root.tag != .list {
                leaf(root)
                return
              }
              var level = 0
              var k = Int(root.payload >> 32)
              var end = k + Int(root.payload & 0xffff_ffff)
              while true {
                if k == end {
                  if level == 0 { return }
                  level -= 1
                  k = unsafe Int(frames[level &* 4])
                  end = unsafe Int(frames[level &* 4 &+ 1])
                  continue
                }
                let child = unsafe nodes[Int(unsafe kids[k])]
                k &+= 1
                if child.tag == .list {
                  guard level < stack.count / 2 else { complete = false; return }
                  unsafe frames[level &* 4] = Int32(truncatingIfNeeded: k)
                  unsafe frames[level &* 4 &+ 1] = Int32(truncatingIfNeeded: end)
                  level &+= 1
                  k = Int(child.payload >> 32)
                  end = k &+ Int(child.payload & 0xffff_ffff)
                } else {
                  leaf(child)
                }
              }
            }
          }
        }
      }
    }
    guard complete else { return nil }
    // Back up to the start of a character, if the text is cut in the middle of one
    var written = capacity
    if let cut, cut & 0xc0 == 0x80 {
      while written > 0 {
        written -= 1
        if unsafe output[written] & 0xc0 != 0x80 { break }
      }
    }
    return written
  }

  /// How many items an entry stands for: those of its list, or itself
  func itemCount(_ entry: _Demangler.Entry) -> Int {
    if entry.listCount >= 0 { return entry.listCount }
    return entry.isEmpty ? 0 : 1
  }

  /// The item of an entry at `index`: the entry itself if it isn't a list, or absent if there is no such item.
  func item(_ entry: _Demangler.Entry, _ index: Int) -> _Demangler.Entry {
    if entry.listCount >= 0 {
      return index < entry.listCount ? items[entry.listStart + index] : _Demangler.Entry.absent
    }
    return index == 0 && !entry.isEmpty ? entry : _Demangler.Entry.absent
  }

  /// Writes the name of a generic parameter into `bytes`: letters for the
  /// index, the least significant first (A, B, … Z, AB, …), and then a number
  /// if the depth isn't zero
  mutating func writeParameterName(depth: Int, index: Int) throws(_Demangler.DemangleError) {
    var remaining = index
    repeat {
      guard byteCount < bytes.count else { throw .tableFull(position: position) }
      bytes[byteCount] = UInt8(0x41 + remaining % 26)
      byteCount += 1
      remaining /= 26
    } while remaining > 0
    if depth != 0 {
      var digits = InlineArray<10, UInt8>(repeating: 0)
      var count = 0
      var rest = depth
      repeat {
        digits[count] = UInt8(0x30 + rest % 10)
        count += 1
        rest /= 10
      } while rest > 0 && count < 10
      guard byteCount + count <= bytes.count else { throw .tableFull(position: position) }
      var i = count - 1
      while i >= 0 {
        bytes[byteCount] = digits[i]
        byteCount += 1
        i -= 1
      }
    }
  }

  /// The place of a generic parameter, which is read as its name: `z` for the
  /// first, an index for another at the first depth, and `d` and two indexes
  /// for a depth and an index.  `s`, for the `Self` of an existential, isn't read.
  mutating func readToken_GENERIC_PARAM_INDEX() throws(_Demangler.DemangleError) -> _Demangler.Entry? {
    var p = position
    guard p < inputCount else { return nil }
    var depth = 0
    var index = 0
    switch input[p] {
      case 0x73:
        // The `Self` of a constrained existential
        let mark = beginText()
        try append("Self")
        position = p + 1
        return _Demangler.Entry(kind: .none, text: try endText(mark))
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
    let start = byteCount
    try writeParameterName(depth: depth, index: index)
    var entry = _Demangler.Entry(kind: .none, text: try generatedNode(from: start))
    // Where the parameter is, for a marker to be found by the counts
    if depth < 8 && index < 16 {
      entry.place = UInt8(1 + depth * 16 + index)
    }
    position = p
    return entry
  }

  /// An index, which is the bit number of the protocol: 0 is `Copyable`, 1 is
  /// `Escapable` and 2 is `Deinitable`
  mutating func readToken_INVERSE_KIND() throws(_Demangler.DemangleError) -> _Demangler.Entry? {
    guard let found = index(at: position), found.value <= 2 else { return nil }
    position = found.end
    let mark = beginText()
    switch found.value {
      case 0: try append("Copyable")
      case 1: try append("Escapable")
      default: try append("Deinitable")
    }
    return _Demangler.Entry(kind: .none, text: try endText(mark))
  }

}