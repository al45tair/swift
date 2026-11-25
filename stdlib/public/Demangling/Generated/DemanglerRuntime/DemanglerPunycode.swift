// The reader for `IDENTIFIER-PUNYCODE`: Punycode (RFC 3492) with `_` for the
// delimiter and the letters A to J for the digits 0 to 9, which is decoded
// into UTF-8.

@available(SwiftStdlib 6.4, *)
extension _Demangler.Machine {
  /// The character that a letter of an operator stands for
  func operatorCharacter(_ letter: UInt8) -> UInt8 {
    switch letter {
      case UInt8(ascii: "a"): return UInt8(ascii: "&")
      case UInt8(ascii: "c"): return UInt8(ascii: "@")
      case UInt8(ascii: "d"): return UInt8(ascii: "/")
      case UInt8(ascii: "e"): return UInt8(ascii: "=")
      case UInt8(ascii: "g"): return UInt8(ascii: ">")
      case UInt8(ascii: "l"): return UInt8(ascii: "<")
      case UInt8(ascii: "m"): return UInt8(ascii: "*")
      case UInt8(ascii: "n"): return UInt8(ascii: "!")
      case UInt8(ascii: "o"): return UInt8(ascii: "|")
      case UInt8(ascii: "p"): return UInt8(ascii: "+")
      case UInt8(ascii: "q"): return UInt8(ascii: "?")
      case UInt8(ascii: "r"): return UInt8(ascii: "%")
      case UInt8(ascii: "s"): return UInt8(ascii: "-")
      case UInt8(ascii: "t"): return UInt8(ascii: "~")
      case UInt8(ascii: "x"): return UInt8(ascii: "^")
      case UInt8(ascii: "z"): return UInt8(ascii: ".")
      default: return letter
    }
  }

  /// The value of a digit, or nil: `a` to `z` are 0 to 25, `A` to `J` are 26 to 35
  private func punycodeDigit(_ byte: UInt8) -> Int? {
    if byte >= 0x61 && byte <= 0x7a { return Int(byte) - 0x61 }
    if byte >= 0x41 && byte <= 0x4a { return Int(byte) - 0x41 + 26 }
    return nil
  }

  /// Adjusts the bias after a number is decoded, as RFC 3492 section 6.1 says.
  private func adapt(_ delta: Int, _ points: Int, first: Bool) -> Int {
    var delta = first ? delta / 700 : delta / 2
    delta += delta / points
    var k = 0
    while delta > ((36 - 1) * 26) / 2 {
      delta /= 36 - 1
      k += 36
    }
    return k + (36 * delta) / (delta + 38)
  }

    /// An identifier that has characters that aren't ASCII: `00`, the length, and the Punycode.
    mutating func readToken_IDENTIFIER_PUNYCODE() throws(_Demangler.DemangleError) -> _Demangler.Entry? {
    return try readPunycode(isOperator: false)
  }

  /// An operator that has characters that aren't ASCII: the Punycode of the
  /// letters that stand for the characters, `o` and the fixity
    mutating func readToken_OPERATOR_PUNYCODE() throws(_Demangler.DemangleError) -> _Demangler.Entry? {
    return try readPunycode(isOperator: true)
  }

  /// Reads `00`, the length and the Punycode, and decodes it into text of UTF-8.
  /// For an operator it also reads `o` and the fixity, and adds the fixity to the text.
  /// Returns nil if what is there isn't well formed; throws if the node or byte space is full.
  private mutating func readPunycode(isOperator: Bool) throws(_Demangler.DemangleError) -> _Demangler.Entry? {
    var p = position
    guard p + 2 < inputCount, input[p] == 0x30, input[p + 1] == 0x30 else { return nil }
    p += 2
    var length = 0
    var digits = 0
    while p < inputCount, input[p] >= 0x30 && input[p] <= 0x39 {
      length = length * 10 + Int(input[p] - 0x30)
      digits += 1
      p += 1
      if length > 4096 { return nil }
    }
    guard digits > 0, length > 0 else { return nil }
    if p < inputCount, input[p] == UInt8(ascii: "_") { p += 1 }
    guard p + length <= inputCount else { return nil }
    let end = p + length
    var fixity: StaticString = ""
    if isOperator {
      guard end + 1 < inputCount, input[end] == UInt8(ascii: "o") else { return nil }
      switch input[end + 1] {
        case UInt8(ascii: "p"): fixity = " prefix"
        case UInt8(ascii: "P"): fixity = " postfix"
        case UInt8(ascii: "i"): fixity = " infix"
        default: return nil
      }
    }

    let start = byteCount
    guard try decodePunycode(from: p, to: end, isOperator: isOperator) else { return nil }
    position = end
    if isOperator {
      position = end + 2
      var i = 0
      let count = fixity.utf8CodeUnitCount
      guard byteCount + count <= bytes.count else { byteCount = start; throw .tableFull(position: position) }
      while i < count {
        bytes[byteCount] = unsafe fixity.utf8Start[i]
        byteCount += 1
        i += 1
      }
    }
    return _Demangler.Entry(kind: .none, text: try generatedNode(from: start))
  }

  /// Decodes the Punycode in `input[p..<end]` as UTF-8 at the end of `bytes`, with the letters of an
  /// operator mapped to what they stand for.  Returns false, with `bytes` as it was, if it isn't well formed.
  mutating func decodePunycode(from p: Int, to end: Int, isOperator: Bool) throws(_Demangler.DemangleError) -> Bool {
    // The code points are kept in `kids`, after what is used of it
    let capacity = kids.count - kidCount
    guard end - p <= capacity else { throw .nodesFull(position: position) }
    let points = kidCount
    var count = 0

    // The letters before the last `_` are in the text as they are
    var delimiter = -1
    var i = p
    while i < end {
      if input[i] == UInt8(ascii: "_") { delimiter = i }
      i += 1
    }
    var q = p
    if delimiter >= 0 {
      while q < delimiter {
        guard input[q] < 0x80 else { return false }
        kids[points + count] = Int32(input[q])
        count += 1
        q += 1
      }
      q = delimiter + 1
    }

    var n = 128
    var bias = 72
    var index = 0
    while q < end {
      let old = index
      var weight = 1
      var k = 36
      while true {
        guard q < end, let digit = punycodeDigit(input[q]) else { return false }
        q += 1
        index += digit * weight
        let threshold = k <= bias ? 1 : (k >= bias + 26 ? 26 : k - bias)
        if digit < threshold { break }
        weight *= 36 - threshold
        k += 36
        if weight > 1 << 40 { return false }
      }
      count += 1
      guard count <= capacity else { throw .nodesFull(position: position) }
      bias = adapt(index - old, count, first: old == 0)
      n += index / count
      index %= count
      if n > 0x10ffff { return false }
      // Insert the code point at `index`
      var j = count - 1
      while j > index {
        kids[points + j] = kids[points + j - 1]
        j -= 1
      }
      kids[points + index] = Int32(n)
      index += 1
    }

    // The text, as UTF-8
    let start = byteCount
    var c = 0
    while c < count {
      var point = Int(kids[points + c])
      // Characters that can't be in a symbol are mapped to 0xD800 and up, which
      // no character has, and are put back here
      if point >= 0xd800 && point < 0xd880 { point -= 0xd800 }
      if isOperator && point < 0x80 { point = Int(operatorCharacter(UInt8(point))) }
      guard byteCount + 4 <= bytes.count else { byteCount = start; throw .tableFull(position: position) }
      if point < 0x80 {
        bytes[byteCount] = UInt8(point); byteCount += 1
      } else if point < 0x800 {
        bytes[byteCount] = UInt8(0xc0 | point >> 6)
        bytes[byteCount + 1] = UInt8(0x80 | point & 0x3f)
        byteCount += 2
      } else if point < 0x10000 {
        bytes[byteCount] = UInt8(0xe0 | point >> 12)
        bytes[byteCount + 1] = UInt8(0x80 | (point >> 6) & 0x3f)
        bytes[byteCount + 2] = UInt8(0x80 | point & 0x3f)
        byteCount += 3
      } else {
        bytes[byteCount] = UInt8(0xf0 | point >> 18)
        bytes[byteCount + 1] = UInt8(0x80 | (point >> 12) & 0x3f)
        bytes[byteCount + 2] = UInt8(0x80 | (point >> 6) & 0x3f)
        bytes[byteCount + 3] = UInt8(0x80 | point & 0x3f)
        byteCount += 4
      }
      c += 1
    }
    return true
  }

}