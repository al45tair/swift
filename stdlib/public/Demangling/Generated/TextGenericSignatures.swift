// Reading the generic parameters of a signature, which marks some of them as packs or values: that
// depends on the kinds that the grammar has.


@available(SwiftStdlib 6.4, *)
extension _Demangler.Machine where Context == _Demangler.TextContext {
  /// `r`, a count of parameters for each depth, and `l`: read as the names of
  /// the parameters, with a comma between
  /// Whether a pack marker, on the stack under the requirements that are about
  /// to be part of the signature, says that a parameter is a pack
  /// The kind of marker that is for a parameter, or `.none`
  func marker(level: Int, index: Int) -> _Demangler.Kind {
    guard level < 8 && index < 16 else { return .none }
    let wanted = UInt8(1 + level * 16 + index)
    var i = depth - 1
    while i >= 0 {
      let entry = stack[i]
      switch entry.kind {
        case .genericParamPackMarker, .genericParamValueMarker:
          if entry.place == wanted { return entry.kind }
        case .requirement, .genericParamMarker:
          break
        default:
          return .none
      }
      i -= 1
    }
    return .none
  }

  /// `each ` or `let ` before the name of a parameter that has a marker
  mutating func writeMarkerPrefix(level: Int, index: Int, start: Int) throws(_Demangler.DemangleError) {
    let kind = marker(level: level, index: index)
    if kind == .none { return }
    let word: StaticString = kind == .genericParamPackMarker ? "each " : "let "
    let count = word.utf8CodeUnitCount
    guard byteCount + count <= bytes.count else { byteCount = start; throw .tableFull(position: position) }
    var i = 0
    while i < count {
      bytes[byteCount + i] = unsafe word.utf8Start[i]
      i += 1
    }
    byteCount += count
  }

  /// The counts of parameters at each depth, as in the machine that makes values, made into the text
  /// of their names: each has a marker prefix, `, ` goes between the names at one depth, and `><` between depths.
  mutating func readToken_GENERIC_PARAM_COUNTS() throws(_Demangler.DemangleError) -> _Demangler.Entry? {
    var p = position
    guard p < input.count else { return nil }
    // Just `l`: one parameter at the first depth
    if input[p] == 0x6c {
      let start = byteCount
      try writeMarkerPrefix(level: 0, index: 0, start: start)
      try writeParameterName(depth: 0, index: 0)
      position = p + 1
      return _Demangler.Entry(kind: .none, text: try generatedNode(from: start))
    }
    guard input[p] == 0x72 else { return nil }
    p += 1
    let start = byteCount
    var level = 0
    var first = true
    while true {
      guard p < input.count else { byteCount = start; return nil }
      if input[p] == 0x6c {
        p += 1
        break
      }
      var count = 0
      if input[p] == 0x7a {
        p += 1
      } else {
        guard let found = index(at: p) else { byteCount = start; return nil }
        count = found.value + 1
        p = found.end
      }
      var i = 0
      while i < count {
        // Parameters of the same depth are in one pair of angle brackets
        let first2: UInt8 = i == 0 ? 0x3e : 0x2c
        let second2: UInt8 = i == 0 ? 0x3c : 0x20
        if !first {
          guard byteCount + 2 <= bytes.count else { byteCount = start; throw .tableFull(position: position) }
          bytes[byteCount] = first2
          bytes[byteCount + 1] = second2
          byteCount += 2
        }
        first = false
        try writeMarkerPrefix(level: level, index: i, start: start)
        try writeParameterName(depth: level, index: i)
        i += 1
      }
      level += 1
    }
    let entry = _Demangler.Entry(kind: .none, text: try generatedNode(from: start))
    position = p
    return entry
  }

}