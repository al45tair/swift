@available(SwiftStdlib 6.4, *)
extension _Demangler {
  // The tokens of the legacy mangling that are read into text: they need the text machine.

  /// The tokens of the legacy mangling that are read into text by `legacyTokenText`
  enum LegacyTokenKind: Sendable {
    case `operator`
    case punycode
    case punycodeOperator
    case genericParameter
    case genericParameterCounts
    case specializationName
  }
}

@available(SwiftStdlib 6.4, *)
extension _Demangler.Machine where Context == _Demangler.TextContext {
  /// The text of a token of the legacy mangling that isn't written as it is: an operator, whose letters
  /// stand for characters and which has its fixity first, Punycode, or both; or generic parameters, which
  /// are written as their depth and index.  `start` is the start of the token, and `end` its end.
  /// Returns nil, with nothing written, if it isn't well formed.
  mutating func legacyTokenText(start: Int, end: Int, kind: _Demangler.LegacyTokenKind) throws(_Demangler.DemangleError) -> Int32? {
    switch kind {
      case .genericParameter: return try genericParameterText(start: start, end: end)
      case .genericParameterCounts: return try genericParameterCountsText(start: start, end: end)
      case .specializationName: return try specializationNameText(start: start, end: end)
      case .operator, .punycode, .punycodeOperator: break
    }
    let isOperator = kind != .punycode
    let isPunycode = kind != .operator
    var p = start
    var fixity: StaticString = ""
    if isOperator {
      guard p < end else { return nil }
      switch input[p] {
        case UInt8(ascii: "p"): fixity = " prefix"
        case UInt8(ascii: "P"): fixity = " postfix"
        case UInt8(ascii: "i"): fixity = " infix"
        default: return nil
      }
      p += 1
    }
    while p < end, input[p] >= 0x30, input[p] <= 0x39 { p += 1 }
    let first = byteCount
    if isPunycode {
      guard try decodePunycode(from: p, to: end, isOperator: isOperator) else { return nil }
    } else {
      guard byteCount + (end - p) <= bytes.count else { throw .tableFull(position: position) }
      while p < end {
        bytes[byteCount] = operatorCharacter(input[p])
        byteCount += 1
        p += 1
      }
    }
    let count = fixity.utf8CodeUnitCount
    guard byteCount + count <= bytes.count else { byteCount = first; throw .tableFull(position: position) }
    var i = 0
    while i < count {
      bytes[byteCount] = unsafe fixity.utf8Start[i]
      byteCount += 1
      i += 1
    }
    return try generatedNode(from: first)
  }

  /// The name of the generic parameter that is written as `d` and two indexes, or an index
  fileprivate mutating func genericParameterText(start: Int, end: Int) throws(_Demangler.DemangleError) -> Int32? {
    var depthOfParameter = 0
    var parameterIndex = 0
    var p = start
    guard p < end else { return nil }
    if input[p] == UInt8(ascii: "d") {
      guard let first = index(at: p + 1), let second = index(at: first.end), second.end == end else { return nil }
      depthOfParameter = first.value + 1
      parameterIndex = second.value
    } else {
      guard let found = index(at: p), found.end == end else { return nil }
      parameterIndex = found.value + 1
      p = found.end
    }
    let first = byteCount
    try writeParameterName(depth: depthOfParameter, index: parameterIndex)
    return try generatedNode(from: first)
  }

  /// The names of the parameters of a generic signature, from the counts of them at each depth: those
  /// of one depth are separated by `, ` and the depths by `><`.
  fileprivate mutating func genericParameterCountsText(start: Int, end: Int) throws(_Demangler.DemangleError) -> Int32? {
    let first = byteCount
    var p = start
    var level = 0
    var any = false
    // No count is one parameter
    if p == end {
      try writeParameterName(depth: 0, index: 0)
      return try generatedNode(from: first)
    }
    while p < end {
      var count = 0
      if input[p] == UInt8(ascii: "z") {
        p += 1
      } else {
        guard let found = index(at: p) else { byteCount = first; return nil }
        count = found.value + 1
        p = found.end
      }
      if level > 0 {
        guard byteCount + 2 <= bytes.count else { byteCount = first; throw .tableFull(position: position) }
        bytes[byteCount] = UInt8(ascii: ">")
        bytes[byteCount + 1] = UInt8(ascii: "<")
        byteCount += 2
      }
      var i = 0
      while i < count {
        if i > 0 {
          guard byteCount + 2 <= bytes.count else { byteCount = first; throw .tableFull(position: position) }
          bytes[byteCount] = UInt8(ascii: ",")
          bytes[byteCount + 1] = UInt8(ascii: " ")
          byteCount += 2
        }
        if i >= 128 {
          guard byteCount + 3 <= bytes.count else { byteCount = first; throw .tableFull(position: position) }
          bytes[byteCount] = UInt8(ascii: ".")
          bytes[byteCount + 1] = UInt8(ascii: ".")
          bytes[byteCount + 2] = UInt8(ascii: ".")
          byteCount += 3
          break
        }
        try writeParameterName(depth: level, index: i)
        i += 1
      }
      level += 1
      any = true
    }
    _ = any
    return try generatedNode(from: first)
  }

  /// Where the mangled name starts, if the name that a specialization has is one, which is read as a name
  /// inside the one that has it
  func legacyNestedNameStart(start: Int, end: Int) -> Int? {
    var p = start
    while p < end, input[p] >= 0x30, input[p] <= 0x39 { p += 1 }
    if p + 1 < end, input[p] == UInt8(ascii: "_"), input[p + 1] == UInt8(ascii: "T") { return p }
    return nil
  }

  /// The name that a specialization has, when it isn't a mangled name: the text of it
  fileprivate mutating func specializationNameText(start: Int, end: Int) throws(_Demangler.DemangleError) -> Int32? {
    var p = start
    while p < end, input[p] >= 0x30, input[p] <= 0x39 { p += 1 }
    return try inputNode(p, end)
  }
}