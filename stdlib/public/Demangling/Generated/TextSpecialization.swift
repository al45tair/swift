@available(SwiftStdlib 6.4, *)
extension _Demangler {
  // The reader for `function-signature-specialization`.
  //
  // The grammar says that the arguments that the kinds of argument consume come
  // before `Tf`, and that the kinds follow it, so the kinds are put together with
  // the arguments that they take, working from the last, which a rule on its own
  // can't say.

  /// What a kind of argument stands for, in the low byte of an entry's flags

  private enum SpecKind {
    static let unmodified: EntryFlags = 0
    /// Some of `existential`, `dead`, `owned`, `guaranteed` and `exploded`
    static let combination: EntryFlags = 1
    static let inoutToOut: EntryFlags = 2
    static let boxToValue: EntryFlags = 3
    static let boxToStack: EntryFlags = 4
    static let closure: EntryFlags = 5
    static let escapingClosure: EntryFlags = 6
    static let sameClosure: EntryFlags = 7
    static let propagatedFunction: EntryFlags = 8
    static let propagatedGlobal: EntryFlags = 9
    static let propagatedInteger: EntryFlags = 10
    static let propagatedFloat: EntryFlags = 11
    static let propagatedString: EntryFlags = 12
    static let propagatedStruct: EntryFlags = 13
    static let propagatedKeyPath: EntryFlags = 14
    /// A constant that is another of those that the same argument has
    static let continuation: EntryFlags = 1 << 24

    static let existential: EntryFlags = 1 << 8
    static let dead: EntryFlags = 1 << 9
    static let owned: EntryFlags = 1 << 10
    static let guaranteed: EntryFlags = 1 << 11
    static let exploded: EntryFlags = 1 << 12
    /// For a string, `b` is 0, `w` is 1 and `c` is 2
    static let encodingShift: EntryFlags = 8

    /// Whether a kind of argument consumes arguments that were read before `Tf`.
    static func takesArguments(_ code: EntryFlags) -> Bool {
      return code == closure || code == escapingClosure || code == propagatedFunction
        || code == propagatedGlobal || code == propagatedString || code == propagatedStruct
        || code == propagatedKeyPath
    }
  }
}

@available(SwiftStdlib 6.4, *)
extension _Demangler.Machine where Context == _Demangler.TextContext {
  /// `T`, the arguments that were dropped, and then `g` or `B`, or `G` if
  /// `notReabstracted`
  private mutating func readGenericSpecialization(_ letters: (UInt8, UInt8)) -> _Demangler.Entry? {
    var p = position
    guard p < input.count, input[p] == UInt8(ascii: "T") else { return nil }
    p += 1
    while p < input.count, input[p] == UInt8(ascii: "t") {
      p += 1
      while isDigit(p) { p += 1 }
    }
    guard p < input.count, input[p] == letters.0 || input[p] == letters.1 else { return nil }
    position = p + 1
    return _Demangler.Entry(kind: .none, text: 0)
  }

  /// A generic specialization: `T`, the dropped arguments, and `g` or `B`.
  mutating func readToken_SPEC_GENERIC() throws(_Demangler.DemangleError) -> _Demangler.Entry? {
    return readGenericSpecialization((UInt8(ascii: "g"), UInt8(ascii: "B")))
  }

  /// A generic specialization that isn't reabstracted: `T`, the dropped arguments, and `G`.
  mutating func readToken_SPEC_GENERIC_NOT_REABSTRACTED() throws(_Demangler.DemangleError) -> _Demangler.Entry? {
    return readGenericSpecialization((UInt8(ascii: "G"), UInt8(ascii: "G")))
  }

  /// The information about a specialization: `serialized` for `q`, and nothing
  /// for the rest. A representation change, `r`, isn't one that is read.
  mutating func readToken_SPEC_INFO() throws(_Demangler.DemangleError) -> _Demangler.Entry? {
    var p = position
    var serialized = false
    if p < input.count, input[p] == UInt8(ascii: "q") { serialized = true; p += 1 }
    if p < input.count, input[p] == UInt8(ascii: "a") { p += 1 }
    guard isDigit(p) else { return nil }
    position = p + 1
    var entry = _Demangler.Entry(kind: .none, text: 0)
    if serialized {
      let mark = beginText()
      try append("serialized")
      entry.text = try endText(mark)
    }
    return entry
  }

  /// Whether the byte at `p` is a decimal digit.
  @inline(__always)
  private func isDigit(_ p: Int) -> Bool {
    return p < input.count && input[p] >= 0x30 && input[p] <= 0x39
  }

  /// The digits of a number in the name, as text, and where they end
  private mutating func readDigits(at p: Int) throws(_Demangler.DemangleError) -> (text: Int32, end: Int)? {
    guard isDigit(p) else { return nil }
    var end = p
    while isDigit(end) { end += 1 }
    return (try inputNode(p, end), end)
  }

  /// What a constant that an argument is replaced with, which is a letter and
  /// then what the letter needs, or nil if there isn't one
  private mutating func readConstantProperty() throws(_Demangler.DemangleError) -> _Demangler.Entry? {
    guard position < input.count else { return nil }
    var entry = _Demangler.Entry(kind: .none, text: 0)
    let which = input[position]
    switch which {
      case UInt8(ascii: "f"):
        position += 1
        entry.flags = _Demangler.SpecKind.propagatedFunction
      case UInt8(ascii: "g"):
        position += 1
        entry.flags = _Demangler.SpecKind.propagatedGlobal
      case UInt8(ascii: "S"):
        position += 1
        entry.flags = _Demangler.SpecKind.propagatedStruct
      case UInt8(ascii: "k"):
        position += 1
        entry.flags = _Demangler.SpecKind.propagatedKeyPath
      case UInt8(ascii: "i"), UInt8(ascii: "d"):
        guard let (text, end) = try readDigits(at: position + 1) else { return nil }
        entry.flags = which == UInt8(ascii: "i") ? _Demangler.SpecKind.propagatedInteger : _Demangler.SpecKind.propagatedFloat
        entry.text = text
        position = end
      case UInt8(ascii: "s"):
        guard position + 1 < input.count else { return nil }
        let encoding = input[position + 1]
        guard encoding == UInt8(ascii: "b") || encoding == UInt8(ascii: "w") || encoding == UInt8(ascii: "c") else {
          return nil
        }
        position += 2
        let number: _Demangler.EntryFlags = encoding == UInt8(ascii: "b") ? 0 : encoding == UInt8(ascii: "w") ? 1 : 2
        entry.flags = _Demangler.SpecKind.propagatedString | number << _Demangler.SpecKind.encodingShift
      default:
        return nil
    }
    return entry
  }

  /// A kind of argument, as an entry that describes it, or nil if there isn't one
  private mutating func readSpecKind() throws(_Demangler.DemangleError) -> _Demangler.Entry? {
    guard position < input.count else { return nil }
    var entry = _Demangler.Entry(kind: .none, text: 0)
    let byte = input[position]
    position += 1
    /// Skips `letter` and adds `flag` to the entry's flags if `letter` is next; returns whether it did.
    func more(_ letter: UInt8, _ flag: _Demangler.EntryFlags) -> Bool {
      if position < input.count, input[position] == letter {
        position += 1
        entry.flags |= flag
        return true
      }
      return false
    }
    switch byte {
      case UInt8(ascii: "n"):
        entry.flags = _Demangler.SpecKind.unmodified
      case UInt8(ascii: "c"):
        entry.flags = _Demangler.SpecKind.closure
      case UInt8(ascii: "E"):
        entry.flags = _Demangler.SpecKind.escapingClosure
      case UInt8(ascii: "C"):
        guard let (text, end) = try readDigits(at: position) else { position -= 1; return nil }
        entry.flags = _Demangler.SpecKind.sameClosure
        entry.text = text
        position = end
      case UInt8(ascii: "p"):
        guard let constant = try readConstantProperty() else { position -= 1; return nil }
        entry = constant
      case UInt8(ascii: "e"):
        entry.flags = _Demangler.SpecKind.combination | _Demangler.SpecKind.existential
        _ = more(UInt8(ascii: "D"), _Demangler.SpecKind.dead)
        _ = more(UInt8(ascii: "G"), _Demangler.SpecKind.owned)
        _ = more(UInt8(ascii: "O"), _Demangler.SpecKind.guaranteed)
        _ = more(UInt8(ascii: "X"), _Demangler.SpecKind.exploded)
      case UInt8(ascii: "d"):
        entry.flags = _Demangler.SpecKind.combination | _Demangler.SpecKind.dead
        _ = more(UInt8(ascii: "G"), _Demangler.SpecKind.owned)
        _ = more(UInt8(ascii: "O"), _Demangler.SpecKind.guaranteed)
        _ = more(UInt8(ascii: "X"), _Demangler.SpecKind.exploded)
      case UInt8(ascii: "g"):
        entry.flags = _Demangler.SpecKind.combination | _Demangler.SpecKind.owned
        _ = more(UInt8(ascii: "X"), _Demangler.SpecKind.exploded)
      case UInt8(ascii: "o"):
        entry.flags = _Demangler.SpecKind.combination | _Demangler.SpecKind.guaranteed
        _ = more(UInt8(ascii: "X"), _Demangler.SpecKind.exploded)
      case UInt8(ascii: "x"):
        entry.flags = _Demangler.SpecKind.combination | _Demangler.SpecKind.exploded
      case UInt8(ascii: "r"):
        entry.flags = _Demangler.SpecKind.inoutToOut
      case UInt8(ascii: "i"):
        entry.flags = _Demangler.SpecKind.boxToValue
      case UInt8(ascii: "s"):
        entry.flags = _Demangler.SpecKind.boxToStack
      default:
        position -= 1
        return nil
    }
    return entry
  }

  /// A number as text
  private mutating func appendNumber(_ value: Int) throws(_Demangler.DemangleError) {
    var digits = 1
    var rest = value / 10
    while rest > 0 { digits += 1; rest /= 10 }
    guard byteCount + digits <= bytes.count else { throw .tableFull(position: position) }
    let start = byteCount
    var remaining = value
    var i = digits - 1
    while i >= 0 {
      bytes[start + i] = UInt8(truncatingIfNeeded: 0x30 + remaining % 10)
      remaining /= 10
      i -= 1
    }
    byteCount += digits
    let node = try generatedNode(from: start)
    try appendKid(node)
    textLength += Int32(truncatingIfNeeded: digits)
  }

  /// The text of what a kind of argument does, if it takes no arguments
  private mutating func appendSpecKind(_ entry: _Demangler.Entry) throws(_Demangler.DemangleError) {
    let code = entry.flags & 0xff
    switch code {
      case _Demangler.SpecKind.combination:
        var first = true
        /// Whether the entry's flags have `flag`.
        func part(_ flag: _Demangler.EntryFlags) -> Bool {
          let has = entry.flags & flag != 0
          return has
        }
        if part(_Demangler.SpecKind.existential) { try append("Existential To Protocol Constrained Generic"); first = false }
        if part(_Demangler.SpecKind.dead) {
          if !first { try append(" and ") }
          try append("Dead"); first = false
        }
        if part(_Demangler.SpecKind.owned) {
          if !first { try append(" and ") }
          try append("Owned To Guaranteed"); first = false
        }
        if part(_Demangler.SpecKind.guaranteed) {
          if !first { try append(" and ") }
          try append("Guaranteed To Owned"); first = false
        }
        if part(_Demangler.SpecKind.exploded) {
          if !first { try append(" and ") }
          try append("Exploded")
        }
      case _Demangler.SpecKind.inoutToOut:
        try append("InOut Converted to Out")
      case _Demangler.SpecKind.boxToValue:
        try append("Value Promoted from Box")
      case _Demangler.SpecKind.boxToStack:
        try append("Stack Promoted from Box")
      case _Demangler.SpecKind.sameClosure:
        try append("[Same As Argument ")
        try append(entry)
        try append("]")
      case _Demangler.SpecKind.propagatedInteger:
        try append("[Constant Propagated Integer : ")
        try append(entry)
        try append("]")
      case _Demangler.SpecKind.propagatedFloat:
        try append("[Constant Propagated Float : ")
        try append(entry)
        try append("]")
      default:
        break
    }
  }

  /// `Tf`, the kinds of argument, which take the arguments before it, and what
  /// it says about the function it is for.  Pushes the text that goes before the
  /// name of the function.
  mutating func readRun_function_signature_specialization() throws(_Demangler.DemangleError) -> Bool {
    guard matches("Tf") else { return false }
    let saved = save()
    position += 2

    // Only the representation changed
    if position < input.count, input[position] == UInt8(ascii: "r") {
      guard isDigit(position + 1) else { restore(saved); return false }
      position += 2
      let mark = beginText()
      if simplified { try append("specialized ") } else { try append("representation changed of ") }
      let node = try endText(mark)
      try push(_Demangler.Entry(kind: .functionSignatureSpecialization, text: node))
      return true
    }

    var serialized = false
    if position < input.count, input[position] == UInt8(ascii: "q") { serialized = true; position += 1 }
    if position < input.count, input[position] == UInt8(ascii: "a") { position += 1 }
    if position < input.count, input[position] == UInt8(ascii: "r") { position += 1 }
    guard isDigit(position) else { restore(saved); return false }
    position += 1

    // The kinds of argument
    let base = scratchCount
    while position < input.count, input[position] != UInt8(ascii: "_") {
      guard let kind = try readSpecKind() else { restore(saved); return false }
      try collect(kind)
      // A constant can be followed by others, which belong to the same argument
      if kind.flags & 0xff >= _Demangler.SpecKind.propagatedFunction && kind.flags & 0xff <= _Demangler.SpecKind.propagatedKeyPath {
        while var more = try readConstantProperty() {
          more.flags |= _Demangler.SpecKind.continuation
          try collect(more)
        }
      }
    }
    guard position < input.count else { restore(saved); throw .truncated(position: position) }
    position += 1
    guard let returned = try readSpecKind(),
          !_Demangler.SpecKind.takesArguments(returned.flags & 0xff) else { restore(saved); return false }
    let count = scratchCount - base

    // What the arguments are, from the last
    var index = count - 1
    while index >= 0 {
      var entry = scratch[base + index]
      let code = entry.flags & 0xff
      if _Demangler.SpecKind.takesArguments(code) {
        let typesStart = scratchCount
        if code == _Demangler.SpecKind.closure || code == _Demangler.SpecKind.escapingClosure || code == _Demangler.SpecKind.propagatedKeyPath {
          while let type = try tryPop_type() { try collect(type) }
        }
        let name: _Demangler.Entry
        if code == _Demangler.SpecKind.propagatedStruct {
          if let found = try tryPop_type() {
            name = found
          } else {
            restore(saved)
            throw .wrongOperand(position: position, expected: .type_, found: depth > 0 ? stack[depth - 1].kind : nil)
          }
        } else if let found = try tryPop_identifier() {
          name = found
        } else {
          restore(saved)
          throw .wrongOperand(position: position, expected: .identifier, found: depth > 0 ? stack[depth - 1].kind : nil)
        }
        if simplified {
          entry.text = 0
        } else {
          let mark = beginText()
          switch code {
            case _Demangler.SpecKind.closure, _Demangler.SpecKind.escapingClosure:
              try append(code == _Demangler.SpecKind.closure ? "[Closure Propagated : " : "[Escaping Closure Propagated : ")
              try append(name)
              try append(", Argument Types : [")
              var i = scratchCount - 1
              while i >= typesStart {
                try append(scratch[i])
                if i > typesStart { try append(", ") }
                i -= 1
              }
              try append("]]")
            case _Demangler.SpecKind.propagatedFunction:
              try append("[Constant Propagated Function : ")
              try append(name)
              try append("]")
            case _Demangler.SpecKind.propagatedGlobal:
              try append("[Constant Propagated Global : ")
              try append(name)
              try append("]")
            case _Demangler.SpecKind.propagatedStruct:
              try append("[Constant Propagated Struct : ")
              try append(name)
              try append("]")
            case _Demangler.SpecKind.propagatedKeyPath:
              try append("[Constant Propagated KeyPath : ")
              try append(name)
              try append("<")
              var i = scratchCount - 1
              while i >= typesStart {
                try append(scratch[i])
                if i > typesStart { try append(",") }
                i -= 1
              }
              try append(">]")
            default:
              try append("[Constant Propagated String : ")
              switch (entry.flags >> _Demangler.SpecKind.encodingShift) & 0xff {
                case 0: try append("u8'")
                case 1: try append("u16'")
                default: try append("objc'")
              }
              // A leading underscore was only put there to keep a digit or an
              // underscore from being the first character of the identifier
              var text = name
              let node = nodes[Int(name.text)]
              if node.tag == .input {
                let start = Int(node.payload >> 32)
                let end = Int(node.payload & 0xffff_ffff)
                if end - start > 1, input[start] == UInt8(ascii: "_") {
                  text.text = try inputNode(start + 1, end)
                }
              }
              try append(text)
              try append("']")
          }
          entry.text = try endText(mark)
        }
        scratchCount = typesStart
        scratch[base + index] = entry
      }
      index -= 1
    }

    let mark = beginText()
    if simplified {
      try append("specialized ")
    } else {
      try append("function signature specialization <")
      var first = true
      if serialized { try append("serialized"); first = false }
      var i = 0
      var argument = -1
      while i < count {
        let entry = scratch[base + i]
        let code = entry.flags & 0xff
        if entry.flags & _Demangler.SpecKind.continuation == 0 { argument += 1 }
        if entry.flags & _Demangler.SpecKind.continuation != 0 {
          // Another constant of the same argument
          if _Demangler.SpecKind.takesArguments(code) { try append(entry) } else { try appendSpecKind(entry) }
        } else if code != _Demangler.SpecKind.unmodified {
          if !first { try append(", ") }
          first = false
          try append("Arg[")
          try appendNumber(argument)
          try append("] = ")
          if _Demangler.SpecKind.takesArguments(code) {
            try append(entry)
          } else {
            try appendSpecKind(entry)
          }
        }
        i += 1
      }
      if returned.flags & 0xff != _Demangler.SpecKind.unmodified {
        if !first { try append(", ") }
        try append("Return = ")
        try appendSpecKind(returned)
      }
      try append("> of ")
    }
    let node = try endText(mark)
    scratchCount = base
    try push(_Demangler.Entry(kind: .functionSignatureSpecialization, text: node))
    return true
  }
}