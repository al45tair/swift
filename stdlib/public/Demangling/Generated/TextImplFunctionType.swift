@available(SwiftStdlib 6.4, *)
extension _Demangler {
  // The reader for `impl-function-type`.
  //
  // How many of the types before the `I` a function type takes depends on the
  // letters after it, so the letters are read first, and then the types are taken
  // from the stack.


  private enum ImplPiece {
    static let parameter: EntryFlags = 1
    static let result: EntryFlags = 2
    static let yield: EntryFlags = 3
    static let error: EntryFlags = 4

    static let noDerivative: EntryFlags = 1 << 16
    static let sending: EntryFlags = 2 << 16
    static let isolated: EntryFlags = 4 << 16
    static let leadingParameter: EntryFlags = 8 << 16

    /// The text of a parameter or yield convention letter, or nil if it isn't one.
    static func parameterConvention(_ letter: UInt8) -> StaticString? {
      switch letter {
        case UInt8(ascii: "i"): return "@in"
        case UInt8(ascii: "c"): return "@in_constant"
        case UInt8(ascii: "l"): return "@inout"
        case UInt8(ascii: "b"): return "@inout_aliasable"
        case UInt8(ascii: "n"): return "@in_guaranteed"
        case UInt8(ascii: "X"): return "@in_cxx"
        case UInt8(ascii: "x"): return "@owned"
        case UInt8(ascii: "y"): return "@unowned"
        case UInt8(ascii: "g"): return "@guaranteed"
        case UInt8(ascii: "e"): return "@deallocating"
        case UInt8(ascii: "v"): return "@pack_owned"
        case UInt8(ascii: "p"): return "@pack_guaranteed"
        case UInt8(ascii: "m"): return "@pack_inout"
        default: return nil
      }
    }

    /// The text of a result or error convention letter, or nil if it isn't one.
    static func resultConvention(_ letter: UInt8) -> StaticString? {
      switch letter {
        case UInt8(ascii: "r"): return "@out"
        case UInt8(ascii: "o"): return "@owned"
        case UInt8(ascii: "d"): return "@unowned"
        case UInt8(ascii: "u"): return "@unowned_inner_pointer"
        case UInt8(ascii: "a"): return "@autoreleased"
        case UInt8(ascii: "k"): return "@pack_out"
        case UInt8(ascii: "l"): return "@guaranteed_address"
        case UInt8(ascii: "g"): return "@guaranteed"
        case UInt8(ascii: "m"): return "@inout"
        default: return nil
      }
    }
  }
}

@available(SwiftStdlib 6.4, *)
extension _Demangler.Machine where Context == _Demangler.TextContext {
  /// `I`, the letters that say what the function type is like, and `_`, with
  /// the types before the `I` that its parameters and results are
  mutating func readRun_impl_function_type() throws(_Demangler.DemangleError) -> Bool {
    guard matches("I") else { return false }
    let saved = save()
    position += 1

    // The attributes, which are printed as they are read
    let attributeMark = beginText()
    /// Skips `letter` and returns true if it is next in the input; otherwise returns false.
    func next(_ letter: UInt8) -> Bool {
      if position < input.count, input[position] == letter { position += 1; return true }
      return false
    }
    // Invocation substitutions aren't handled
    let patternSubstitutions = next(UInt8(ascii: "s"))
    if matches("I") { restore(saved); return false }
    // A pseudogeneric signature is not printed
    _ = next(UInt8(ascii: "P"))
    if next(UInt8(ascii: "e")) { try append("@escaping ") }
    if next(UInt8(ascii: "A")) { try append("@isolated(any) ") }
    else if next(UInt8(ascii: "N")) { try append("@caller_isolated ") }
    if next(UInt8(ascii: "O")) {
      if next(UInt8(ascii: "o")) { try append("@callable(once) ") } else { try append("@once ") }
    }
    if next(UInt8(ascii: "d")) { try append("@differentiable ") }
    else if next(UInt8(ascii: "f")) { try append("@differentiable(_forward) ") }
    else if next(UInt8(ascii: "r")) { try append("@differentiable(reverse) ") }
    else if next(UInt8(ascii: "l")) { try append("@differentiable(_linear) ") }
    if next(UInt8(ascii: "y")) { try append("@callee_unowned ") }
    else if next(UInt8(ascii: "g")) { try append("@callee_guaranteed ") }
    else if next(UInt8(ascii: "x")) { try append("@callee_owned ") }
    else if next(UInt8(ascii: "t")) { try append("@convention(thin) ") }
    else { restore(saved); return false }
    if next(UInt8(ascii: "B")) { try append("@convention(block) ") }
    else if next(UInt8(ascii: "C")) { try append("@convention(c) ") }
    else if next(UInt8(ascii: "M")) { try append("@convention(method) ") }
    else if next(UInt8(ascii: "O")) { try append("@convention(objc_method) ") }
    else if next(UInt8(ascii: "K")) { try append("@convention(closure) ") }
    else if next(UInt8(ascii: "V")) { try append("@convention(com_method) ") }
    else if next(UInt8(ascii: "W")) { try append("@convention(witness_method) ") }
    else if matches("zB") || matches("zC") {
      // The C type is an identifier that is printed as it is
      let isBlock = input[position + 1] == UInt8(ascii: "B")
      position += 2
      guard let cType = try readToken_IDENTIFIER_PLAIN() else { restore(saved); return false }
      try append(isBlock ? "@convention(block, mangledCType: \"" : "@convention(c, mangledCType: \"")
      try append(cType)
      try append("\") ")
    }
    if next(UInt8(ascii: "A")) { try append("@yield_once ") }
    else if next(UInt8(ascii: "I")) { try append("@yield_once_2 ") }
    else if next(UInt8(ascii: "G")) { try append("@yield_many ") }
    if next(UInt8(ascii: "h")) { try append("@Sendable ") }
    if next(UInt8(ascii: "H")) { try append("@async ") }
    let sendingResult = next(UInt8(ascii: "T"))
    let attributeText = try endText(attributeMark)

    // The parameters, the results, the yields and the error
    /// An entry with no text and the given flags.
    func entry(_ flags: _Demangler.EntryFlags) -> _Demangler.Entry {
      var e = _Demangler.Entry(kind: .none, text: 0)
      e.flags = flags
      return e
    }
    let base = scratchCount
    var parameters = 0
    var results = 0
    var yields = 0
    var errors = 0
    while position < input.count {
      let letter = input[position]
      guard _Demangler.ImplPiece.parameterConvention(letter) != nil else { break }
      position += 1
      var flags = _Demangler.ImplPiece.parameter | _Demangler.EntryFlags(letter) << 8
      if next(UInt8(ascii: "w")) { flags |= _Demangler.ImplPiece.noDerivative }
      if next(UInt8(ascii: "T")) { flags |= _Demangler.ImplPiece.sending }
      else {
        if next(UInt8(ascii: "I")) { flags |= _Demangler.ImplPiece.isolated }
        if next(UInt8(ascii: "L")) { flags |= _Demangler.ImplPiece.leadingParameter }
        // Both are printed as nothing
        if flags & (_Demangler.ImplPiece.isolated | _Demangler.ImplPiece.leadingParameter) == _Demangler.ImplPiece.isolated | _Demangler.ImplPiece.leadingParameter {
          flags &= ~(_Demangler.ImplPiece.isolated | _Demangler.ImplPiece.leadingParameter)
        }
      }
      try collect(entry(flags))
      parameters += 1
    }
    while position < input.count {
      let letter = input[position]
      guard _Demangler.ImplPiece.resultConvention(letter) != nil else { break }
      position += 1
      var flags = _Demangler.ImplPiece.result | _Demangler.EntryFlags(letter) << 8
      if next(UInt8(ascii: "w")) { flags |= _Demangler.ImplPiece.noDerivative }
      try collect(entry(flags))
      results += 1
    }
    while next(UInt8(ascii: "Y")) {
      guard position < input.count, _Demangler.ImplPiece.parameterConvention(input[position]) != nil else {
        scratchCount = base; restore(saved); return false
      }
      try collect(entry(_Demangler.ImplPiece.yield | _Demangler.EntryFlags(input[position]) << 8))
      position += 1
      yields += 1
    }
    if next(UInt8(ascii: "z")) {
      guard position < input.count, _Demangler.ImplPiece.resultConvention(input[position]) != nil else {
        scratchCount = base; restore(saved); return false
      }
      try collect(entry(_Demangler.ImplPiece.error | _Demangler.EntryFlags(input[position]) << 8))
      position += 1
      errors += 1
    }
    guard next(UInt8(ascii: "_")) else { scratchCount = base; restore(saved); return false }
    let count = parameters + results + yields + errors

    // The signature and the types, which are on the stack in the order that
    // they are printed in, so they come off in the other order
    // The substituted function type has a signature and what its parameters are
    // for, which are on top, with `y` before the arguments
    let argumentsStart = scratchCount
    var argumentsEnd = scratchCount
    var patternSignature: _Demangler.Entry? = nil
    if patternSubstitutions {
      while true {
        guard depth > 0 else { scratchCount = base; restore(saved); return false }
        if stack[depth - 1].kind == .emptyList { depth -= 1; break }
        // Retroactive conformances aren't printed
        if stack[depth - 1].kind == .retroactiveConformance { depth -= 1; continue }
        guard let argument = try tryPop_type() else { scratchCount = base; restore(saved); return false }
        try collect(argument)
      }
      argumentsEnd = scratchCount
      guard let found = try tryPop_generic_signature() else { scratchCount = base; restore(saved); return false }
      patternSignature = found
    }
    let signature = try tryPop_generic_signature()
    let typesStart = scratchCount
    var taken = 0
    while taken < count {
      guard let popped = try tryPop_type() else {
        let found = depth > 0 ? stack[depth - 1].kind : nil
        scratchCount = base
        restore(saved)
        throw .wrongOperand(position: position, expected: .type_, found: found)
      }
      try collect(popped)
      taken += 1
    }
    /// The type at `index` in the order that they are printed, from the types that were popped.
    func typeAt(_ index: Int) -> _Demangler.Entry { return scratch[typesStart + count - 1 - index] }

    let mark = beginText()
    try append(_Demangler.Entry(kind: .none, text: attributeText))
    if let signature {
      try append(signature)
      try append(" ")
    }
    if let patternSignature {
      try append("@substituted ")
      try append(patternSignature)
      try append(" ")
    }
    try append("(")
    var index = 0
    while index < parameters {
      let piece = scratch[base + index]
      if index > 0 { try append(", ") }
      try append(_Demangler.ImplPiece.parameterConvention(UInt8(truncatingIfNeeded: piece.flags >> 8))!)
      if piece.flags & _Demangler.ImplPiece.noDerivative != 0 { try append(" @noDerivative") }
      if piece.flags & _Demangler.ImplPiece.sending != 0 { try append(" sending") }
      if piece.flags & _Demangler.ImplPiece.isolated != 0 { try append(" isolated") }
      if piece.flags & _Demangler.ImplPiece.leadingParameter != 0 { try append(" sil_implicit_leading_param") }
      try append(" ")
      try append(typeAt(index))
      index += 1
    }
    try append(sendingResult ? ") -> sending (" : ") -> (")
    while index < count {
      let piece = scratch[base + index]
      if index > parameters { try append(", ") }
      let letter = UInt8(truncatingIfNeeded: piece.flags >> 8)
      switch piece.flags & 0xff {
        case _Demangler.ImplPiece.result:
          try append(_Demangler.ImplPiece.resultConvention(letter)!)
          if piece.flags & _Demangler.ImplPiece.noDerivative != 0 { try append(" @noDerivative") }
        case _Demangler.ImplPiece.yield:
          try append("@yields ")
          try append(_Demangler.ImplPiece.parameterConvention(letter)!)
        default:
          try append("@error ")
          try append(_Demangler.ImplPiece.resultConvention(letter)!)
      }
      try append(" ")
      try append(typeAt(index))
      index += 1
    }
    try append(")")
    if patternSubstitutions {
      try append(" for <")
      var i = argumentsEnd - 1
      while i >= argumentsStart {
        try append(scratch[i])
        if i > argumentsStart { try append(", ") }
        i -= 1
      }
      try append(">")
    }
    let node = try endText(mark)
    scratchCount = base
    var result = _Demangler.Entry(kind: .implFunctionType, text: node)
    result.flags = _Demangler.Flag.anyType
    try push(result)
    return true
  }
}