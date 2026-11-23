@available(SwiftStdlib 6.4, *)
extension _Demangler {
  // The reader for `impl-function-type`.
  //
  // How many of the types before the `I` a function type takes depends on the letters
  // after it, so the letters are read first, and then the types are taken from the stack.


  private enum ImplPiece {
    static let parameter: EntryFlags = 1
    static let result: EntryFlags = 2
    static let yield: EntryFlags = 3
    static let error: EntryFlags = 4

    static let noDerivative: EntryFlags = 1 << 16
    static let sending: EntryFlags = 2 << 16
    static let isolated: EntryFlags = 4 << 16
    static let leadingParameter: EntryFlags = 8 << 16

    /// The convention of a parameter or yield letter, or nil if it isn't one.
    static func parameterConvention(_ letter: UInt8) -> ImplParameterConvention? {
      switch letter {
        case UInt8(ascii: "i"): return .indirectIn
        case UInt8(ascii: "c"): return .indirectInConstant
        case UInt8(ascii: "l"): return .indirectInout
        case UInt8(ascii: "b"): return .indirectInoutAliasable
        case UInt8(ascii: "n"): return .indirectInGuaranteed
        case UInt8(ascii: "X"): return .indirectInCxx
        case UInt8(ascii: "x"): return .directOwned
        case UInt8(ascii: "y"): return .directUnowned
        case UInt8(ascii: "g"): return .directGuaranteed
        case UInt8(ascii: "e"): return .directDeallocating
        case UInt8(ascii: "v"): return .packOwned
        case UInt8(ascii: "p"): return .packGuaranteed
        case UInt8(ascii: "m"): return .packInout
        default: return nil
      }
    }

    /// The convention of a result or error letter, or nil if it isn't one.
    static func resultConvention(_ letter: UInt8) -> ImplResultConvention? {
      switch letter {
        case UInt8(ascii: "r"): return .indirect
        case UInt8(ascii: "o"): return .owned
        case UInt8(ascii: "d"): return .unowned
        case UInt8(ascii: "u"): return .unownedInnerPointer
        case UInt8(ascii: "a"): return .autoreleased
        case UInt8(ascii: "k"): return .pack
        case UInt8(ascii: "l"): return .guaranteedAddress
        case UInt8(ascii: "g"): return .guaranteed
        case UInt8(ascii: "m"): return .inout
        default: return nil
      }
    }
  }
}

@available(SwiftStdlib 6.4, *)
extension _Demangler.Machine where Context: _Demangler.TypeMachineContext, Context.Builder: _Demangler.TypeBuilder {
  /// `I`, the letters that say what the function type is like, and `_`, with the types
  /// before the `I` that its parameters and results are
  mutating func readRun_impl_function_type() throws(_Demangler.DemangleError) -> Bool {
    guard matches("I") else { return false }
    let saved = save()
    position += 1

    /// Skips `letter` and returns true if it is next in the input; otherwise returns false.
    func next(_ letter: UInt8) -> Bool {
      if position < input.count, input[position] == letter { position += 1; return true }
      return false
    }
    let patternSubstitutions = next(UInt8(ascii: "s"))
    let invocationSubstitutions = next(UInt8(ascii: "I"))
    let pseudogeneric = next(UInt8(ascii: "P"))
    let escaping = next(UInt8(ascii: "e"))
    var isolation: _Demangler.FunctionIsolation<Context.Builder.Value>? = nil
    if next(UInt8(ascii: "A")) { isolation = .any } else if next(UInt8(ascii: "N")) { isolation = .nonsending }
    var calledOnce: _Demangler.ImplCalledOnce? = nil
    if next(UInt8(ascii: "O")) { calledOnce = next(UInt8(ascii: "o")) ? .atMostOnce : .once }
    var differentiable: _Demangler.Differentiable? = nil
    if next(UInt8(ascii: "d")) { differentiable = .normal }
    else if next(UInt8(ascii: "f")) { differentiable = .forward }
    else if next(UInt8(ascii: "r")) { differentiable = .reverse }
    else if next(UInt8(ascii: "l")) { differentiable = .linear }
    let callee: _Demangler.CalleeConvention
    if next(UInt8(ascii: "y")) { callee = .unowned }
    else if next(UInt8(ascii: "g")) { callee = .guaranteed }
    else if next(UInt8(ascii: "x")) { callee = .owned }
    else if next(UInt8(ascii: "t")) { callee = .thin }
    else { restore(saved); return false }
    var representation: _Demangler.ImplRepresentation? = nil
    if next(UInt8(ascii: "B")) { representation = .block }
    else if next(UInt8(ascii: "C")) { representation = .c }
    else if next(UInt8(ascii: "M")) { representation = .method }
    else if next(UInt8(ascii: "O")) { representation = .objcMethod }
    else if next(UInt8(ascii: "K")) { representation = .closure }
    else if next(UInt8(ascii: "V")) { representation = .comMethod }
    else if next(UInt8(ascii: "W")) { representation = .witness }
    else if matches("zB") || matches("zC") {
      // The C type is an identifier
      let isBlock = input[position + 1] == UInt8(ascii: "B")
      position += 2
      guard let cType = try readToken_IDENTIFIER_PLAIN() else { restore(saved); return false }
      let cName = try name(cType)
      representation = isBlock ? .blockWithCType(cName) : .cWithCType(cName)
    }
    var coroutine: _Demangler.ImplCoroutine? = nil
    if next(UInt8(ascii: "A")) { coroutine = .yieldOnce }
    else if next(UInt8(ascii: "I")) { coroutine = .yieldOnce2 }
    else if next(UInt8(ascii: "G")) { coroutine = .yieldMany }
    let sendable = next(UInt8(ascii: "h"))
    let async = next(UInt8(ascii: "H"))
    let sendingResult = next(UInt8(ascii: "T"))

    // The parameters, the results, the yields and the error
    /// An entry with no text, the given flags, and the bit that marks it as a piece of the function type.
    func entry(_ flags: _Demangler.EntryFlags) -> _Demangler.Entry {
      var e = _Demangler.Entry(kind: .none, text: 0)
      e.flags = flags | 0x8000_0000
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

    // A substituted function type has a signature and what its parameters are for, which
    // are on top, with `y` before the arguments
    let argumentsStart = scratchCount
    var patternSignature: _Demangler.Entry? = nil
    if patternSubstitutions {
      while true {
        guard depth > 0 else { scratchCount = base; restore(saved); return false }
        if stack[depth - 1].kind == .emptyList { depth -= 1; break }
        // Retroactive conformances aren't part of what it is
        if stack[depth - 1].kind == .retroactiveConformance { depth -= 1; continue }
        guard let argument = try tryPop_type() else { scratchCount = base; restore(saved); return false }
        try collect(argument)
      }
      guard let found = try tryPop_generic_signature() else { scratchCount = base; restore(saved); return false }
      patternSignature = found
    }
    let argumentsEnd = scratchCount
    // The substitutions of an invocation have no signature of their own: it is the function's
    if invocationSubstitutions {
      while true {
        guard depth > 0 else { scratchCount = base; restore(saved); return false }
        if stack[depth - 1].kind == .emptyList { depth -= 1; break }
        if stack[depth - 1].kind == .retroactiveConformance { depth -= 1; continue }
        guard let argument = try tryPop_type() else { scratchCount = base; restore(saved); return false }
        try collect(argument)
      }
    }
    let invocationEnd = scratchCount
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
    /// The type at `index` in the order that they were in the name, from the types that were popped.
    func typeAt(_ index: Int) -> _Demangler.Entry { return scratch[typesStart + count - 1 - index] }

    // What the builder is given
    var parameterList = try rawList(of: _Demangler.ImplParameter<Context.Builder.Value>.self, count: parameters)
    var resultList = try rawList(of: _Demangler.ImplResult<Context.Builder.Value>.self, count: results)
    var yieldList = try rawList(of: _Demangler.ImplYield<Context.Builder.Value>.self, count: yields)
    var errorResult: _Demangler.ImplResult<Context.Builder.Value>? = nil
    var index = 0
    while index < count {
      let piece = scratch[base + index]
      let letter = UInt8(truncatingIfNeeded: (piece.flags & 0x7fff_ffff) >> 8)
      let type = try valueOf(typeAt(index))
      switch piece.flags & 0xff {
        case _Demangler.ImplPiece.parameter:
          let leading = piece.flags & _Demangler.ImplPiece.leadingParameter != 0
          let isolated = piece.flags & _Demangler.ImplPiece.isolated != 0
          parameterList.append(_Demangler.ImplParameter(
            type: type, convention: _Demangler.ImplPiece.parameterConvention(letter)!,
            noDerivative: piece.flags & _Demangler.ImplPiece.noDerivative != 0,
            sending: piece.flags & _Demangler.ImplPiece.sending != 0,
            isolated: isolated, implicitLeading: leading))
        case _Demangler.ImplPiece.result:
          resultList.append(_Demangler.ImplResult(
            type: type, convention: _Demangler.ImplPiece.resultConvention(letter)!,
            noDerivative: piece.flags & _Demangler.ImplPiece.noDerivative != 0))
        case _Demangler.ImplPiece.yield:
          yieldList.append(_Demangler.ImplYield(type: type, convention: _Demangler.ImplPiece.parameterConvention(letter)!))
        default:
          errorResult = _Demangler.ImplResult(type: type, convention: _Demangler.ImplPiece.resultConvention(letter)!, noDerivative: false)
      }
      index += 1
    }
    // The arguments of the substitutions, in the order that they were in the name
    /// Pushes the values of the entries in `scratch` from `start` to `end`, last first, onto the value scratch
    /// and returns them as a list, so that they are in the order of the name.
    func values(from start: Int, to end: Int) throws(_Demangler.DemangleError) -> _Demangler.List<Context.Builder.Value> {
      let first = context.valueScratchCount
      var i = end - 1
      while i >= start {
        try pushScratchValue(try valueOf(scratch[i]))
        i -= 1
      }
      return scratchValues(from: first)
    }
    let patternArguments = try values(from: argumentsStart, to: argumentsEnd)
    let invocationArguments = try values(from: argumentsEnd, to: invocationEnd)
    var signatureValue: Context.Builder.Value? = nil
    if let signature { signatureValue = try valueOf(signature) }
    var patternValue: Context.Builder.Value? = nil
    if let patternSignature { patternValue = try valueOf(patternSignature) }
    let attributes = _Demangler.ImplFunctionAttributes<Context.Builder.Value>(
      callee: callee, representation: representation, coroutine: coroutine,
      differentiable: differentiable, isolation: isolation, calledOnce: calledOnce,
      pseudogeneric: pseudogeneric, escaping: escaping, sendable: sendable, async: async,
      sendingResult: sendingResult)
    let made = try need(context.builder.implFunction(function: _Demangler.ImplFunction(
      attributes: attributes, signature: signatureValue, patternSignature: patternValue,
      parameters: parameterList.list, results: resultList.list, yields: yieldList.list,
      error: errorResult, patternSubstitutions: patternArguments,
      invocationSubstitutions: invocationArguments)))
    releaseScratch()
    scratchCount = base
    try push(_Demangler.Entry(kind: .implFunctionType, text: try addValue(made)))
    return true
  }
}