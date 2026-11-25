// Whether the Punycode of a name in the legacy mangling is valid, which is what its reader has to know
// and not what the text is: it is read without a place to put the text.

@available(SwiftStdlib 6.4, *)
extension _Demangler.Machine {
  /// Whether the bytes of a Punycode identifier, `_` for the delimiter and `a` to `z` and `A` to `J` for
  /// the digits, decode to something.  The bytes start with the number of them, and an operator has its
  /// fixity before that, and has to be made of the characters that an operator can be made of.
  ///
  /// The text itself isn't made: where each code point goes only needs how many there are.  It is a
  /// method of the machine, and reads its input, so that it is where the code that calls it is however
  /// the code is put in a module.
  func legacyPunycodeIsValid(start: Int, end: Int, isOperator: Bool) -> Bool {
    var position = start
    if isOperator { position += 1 }
    while position < end, input[position] >= 0x30, input[position] <= 0x39 { position += 1 }
    guard position < end else { return false }
    // The last `_` ends the part that is ASCII
    var delimiter = -1
    var scan = position
    while scan < end {
      if input[scan] == UInt8(ascii: "_") { delimiter = scan }
      scan += 1
    }
    var length = 0
    if delimiter >= 0 {
      while position < delimiter {
        let byte = input[position]
        guard byte < 128 else { return false }
        if isOperator {
          switch byte {
            case UInt8(ascii: "a"), UInt8(ascii: "c"), UInt8(ascii: "d"), UInt8(ascii: "e"), UInt8(ascii: "g"),
              UInt8(ascii: "l"), UInt8(ascii: "m"), UInt8(ascii: "n"), UInt8(ascii: "o"), UInt8(ascii: "p"),
              UInt8(ascii: "q"), UInt8(ascii: "r"), UInt8(ascii: "s"), UInt8(ascii: "t"), UInt8(ascii: "x"),
              UInt8(ascii: "z"):
              break
            default:
              return false
          }
        }
        length += 1
        position += 1
      }
      position = delimiter + 1
    }
    func digit(_ byte: UInt8) -> Int? {
      if byte >= 0x61 && byte <= 0x7a { return Int(byte) - 0x61 }
      if byte >= 0x41 && byte <= 0x4a { return Int(byte) - 0x41 + 26 }
      return nil
    }
    var n = 128
    var i = 0
    var bias = 72
    while position < end {
      let oldi = i
      var w = 1
      var k = 36
      while true {
        guard position < end, let d = digit(input[position]) else { return false }
        position += 1
        guard d <= (Int.max - i) / w else { return false }
        i += d * w
        let t = k <= bias ? 1 : (k >= bias + 26 ? 26 : k - bias)
        if d < t { break }
        guard w <= Int.max / (36 - t) else { return false }
        w *= 36 - t
        k += 36
      }
      let count = length + 1
      var delta = oldi == 0 ? (i - oldi) / 700 : (i - oldi) / 2
      delta += delta / count
      var step = 0
      while delta > 35 * 26 / 2 {
        delta /= 35
        step += 36
      }
      bias = step + 36 * delta / (delta + 38)
      guard i / count <= 0x10FFFF - n else { return false }
      n += i / count
      i %= count
      length += 1
      i += 1
    }
    return length > 0
  }
}