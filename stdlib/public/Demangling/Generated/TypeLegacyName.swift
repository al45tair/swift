@available(SwiftStdlib 6.4, *)
extension _Demangler {
  // The reader for the names that the Objective-C runtime has of Swift classes, which start with `_Tt`.
  //
  // They are in the mangling of Swift 3 and before, which is written with its operators in front of
  // what they are given (`C` and then the module and the name of a class), where the mangling of the
  // grammar has them behind, so a machine that reads the grammar can't read it, and this reader is
  // written by hand.  It reads what a class name can have: a class in a module, in another type, or
  // of a generic type, and the types that are given to a generic type that have the same forms, with
  // the abbreviations of the standard library and the substitutions.  Anything else (a function or
  // an extension as a context, a protocol, a tuple, a name that is local) is `unsupported`.
  //
  //   legacy-name ::= '_Tt' type
  //   type        ::= nominal | 'G' nominal level+ | 'S' substitution
  //   nominal     ::= 'C' decl | 'V' decl | 'O' decl | 'S' substitution
  //   decl        ::= context identifier | context 'P' identifier identifier
  //   context     ::= module | nominal | 'S' substitution
  //   module      ::= 's' | 'S' substitution | identifier
  //   level       ::= type* '_'        one for each nominal type that has the type in it, outermost first
  //   substitution ::= 'o' | 'C' | 'a' | 'b' | ... | index         `Si` is `Swift.Int`, `S_` the first thing written
  //   index       ::= '_' | NATURAL '_'
  //
  // Each module and each declaration is a substitution once it is read.
  //
  // The name can come from anywhere, so nothing here calls itself: what is waiting for a value is a
  // frame on the stack of the machine, which has a fixed size, and a name that nests too deeply for
  // it is an error.  The loop reads a value, and then completes the frames that were waiting for it.


  /// What a frame on the stack is waiting for
  private enum LegacyFrame {
    /// A declaration (`flags` is its kind) that has the context that it is in to come, and then its name
    static let declaration: UInt16 = 1
    /// A `G` that has the type that has arguments to come
    static let genericBase: UInt16 = 2
    /// The lists of arguments of a type that has them: `text` is the type, `flags` is how many lists there are
    /// and, from bit 8, how many have been read, and `prefix` is where in the scratch its arguments start
    static let arguments: UInt16 = 3
  }
}

@available(SwiftStdlib 6.4, *)
extension _Demangler.Machine where Context: _Demangler.TypeMachineContext, Context.Builder: _Demangler.TypeBuilder {
  // What an entry that this reader makes is: a module, or a type, with the number of nominal types it is
  // in, counting itself, which is in `flags`
  private static var legacyModule: UInt16 { 1 }
  private static var legacyNominal: UInt16 { 2 }

  /// `_Tt` and a type, which is the whole name
  mutating func readLegacyName() throws(_Demangler.DemangleError) -> _Demangler.Entry {
    position = 3
    depth = 0
    var finished: _Demangler.Entry? = nil
    while true {
      if let value = finished {
        finished = nil
        guard depth > 0 else {
          guard position == input.count else { throw .leftOvers(count: input.count - position) }
          return value
        }
        let frame = stack[depth - 1]
        switch frame.variant {
          case _Demangler.LegacyFrame.declaration:
            depth -= 1
            finished = try legacyFinishDeclaration(frame, in: value)
          case _Demangler.LegacyFrame.genericBase:
            depth -= 1
            guard value.variant == Self.legacyNominal else { throw .unsupported(position: position) }
            try legacyOpenArguments(of: value)
          default:
            // An argument of a type that has them
            guard value.variant == Self.legacyNominal else { throw .unsupported(position: position) }
            try collect(value)
        }
        continue
      }

      // The end of a list of arguments, which is also the end of the type that has them if it is the last
      if depth > 0, stack[depth - 1].variant == _Demangler.LegacyFrame.arguments, consume("_") {
        finished = try legacyEndArguments()
        continue
      }

      guard let byte = legacyPeek() else { throw .truncated(position: position) }
      let inContext = depth > 0 && stack[depth - 1].variant == _Demangler.LegacyFrame.declaration
      switch byte {
        case UInt8(ascii: "C"), UInt8(ascii: "V"), UInt8(ascii: "O"):
          // A declaration, which waits for the context that it is in
          var frame = _Demangler.Entry(kind: .type_, text: 0)
          frame.variant = _Demangler.LegacyFrame.declaration
          frame.flags = _Demangler.EntryFlags(truncatingIfNeeded: byte)
          position += 1
          try push(frame)
        case UInt8(ascii: "S"):
          position += 1
          finished = try legacySubstitution()
        case UInt8(ascii: "s") where inContext:
          position += 1
          finished = try legacyEntry(
            context.builder.module(name: staticName("Swift")), variant: Self.legacyModule)
        case UInt8(ascii: "0")...UInt8(ascii: "9") where inContext:
          finished = try legacyModule()
        case UInt8(ascii: "G") where !inContext:
          position += 1
          var frame = _Demangler.Entry(kind: .type_, text: 0)
          frame.variant = _Demangler.LegacyFrame.genericBase
          try push(frame)
        case UInt8(ascii: "E"), UInt8(ascii: "e"), UInt8(ascii: "G"), UInt8(ascii: "F"),
          UInt8(ascii: "Z"), UInt8(ascii: "v"), UInt8(ascii: "I"), UInt8(ascii: "i"), UInt8(ascii: "P"):
          // An extension, a bound generic type, a function, a protocol, ...
          throw .unsupported(position: position)
        default:
          throw .unknownOperator(position: position)
      }
    }
  }

  /// An entry for a value that the builder made, which is kept; throws if there isn't one.
  /// The entry has the given variant, and the number of nominal types it is in as its flags.
  private mutating func legacyEntry(
    _ value: Context.Builder.Value?, variant: UInt16, depth: Int = 1
  ) throws(_Demangler.DemangleError) -> _Demangler.Entry {
    var entry = _Demangler.Entry(kind: .type_, text: try addValue(try need(value)))
    entry.variant = variant
    entry.flags = _Demangler.EntryFlags(truncatingIfNeeded: depth)
    return entry
  }

  /// The next byte, or nil at the end of the input.
  private func legacyPeek() -> UInt8? {
    return position < input.count ? input[position] : nil
  }

  /// Reads a decimal number; throws if there isn't a digit, or if the number is 1 << 24 or more.
  private mutating func legacyNatural() throws(_Demangler.DemangleError) -> Int {
    guard let first = legacyPeek(), first >= UInt8(ascii: "0"), first <= UInt8(ascii: "9") else {
      throw .unknownOperator(position: position)
    }
    var number = 0
    while let byte = legacyPeek(), byte >= UInt8(ascii: "0"), byte <= UInt8(ascii: "9") {
      number = number * 10 + Int(byte - UInt8(ascii: "0"))
      guard number < 1 << 24 else { throw .unsupported(position: position) }
      position += 1
    }
    return number
  }

  /// `_` is 0, and a number and `_` is one more than the number
  private mutating func legacyIndex() throws(_Demangler.DemangleError) -> Int {
    if consume("_") { return 0 }
    let number = try legacyNatural()
    guard consume("_") else { throw .unknownOperator(position: position) }
    return number + 1
  }

  /// An identifier, which is its length and then its bytes: the ones that are punycode or operators
  /// aren't read
  private mutating func legacyIdentifier() throws(_Demangler.DemangleError) -> _Demangler.Name {
    if let first = legacyPeek(), first == UInt8(ascii: "X") || first == UInt8(ascii: "o") {
      throw .unsupported(position: position)
    }
    let length = try legacyNatural()
    guard length > 0, position + length <= input.count else { throw .truncated(position: position) }
    let node = try inputNode(position, position + length)
    position += length
    return try name(_Demangler.Entry(kind: .type_, text: node))
  }

  /// A module that is written as a name, which is a substitution after it
  private mutating func legacyModule() throws(_Demangler.DemangleError) -> _Demangler.Entry {
    let name = try legacyIdentifier()
    let entry = try legacyEntry(context.builder.module(name: name), variant: Self.legacyModule)
    try appendSubstitution(entry)
    return entry
  }

  /// A declaration whose context has been read, which is the name that is after it: the type is a
  /// substitution
  private mutating func legacyFinishDeclaration(_ frame: _Demangler.Entry, in parent: _Demangler.Entry) throws(_Demangler.DemangleError) -> _Demangler.Entry {
    let kind: _Demangler.NominalKind
    switch UInt8(truncatingIfNeeded: frame.flags) {
      case UInt8(ascii: "C"): kind = .class
      case UInt8(ascii: "V"): kind = .structure
      default: kind = .enum
    }
    let parentValue = storedValue(parent)
    let made: Context.Builder.Value?
    if consume("L") {
      let discriminator = try legacyIndex()
      let name = try legacyIdentifier()
      made = context.builder.nominal(kind: kind, parent: parentValue, name: _Demangler.DeclName.local(name: name, index: discriminator))
    } else if consume("P") {
      let discriminator = try legacyIdentifier()
      let name = try legacyIdentifier()
      made = context.builder.nominal(kind: kind, parent: parentValue, name: _Demangler.DeclName.private(name: name, discriminator: discriminator))
    } else {
      let name = try legacyIdentifier()
      made = context.builder.nominal(kind: kind, parent: parentValue, name: _Demangler.DeclName.plain(name: name))
    }
    let depth = parent.variant == Self.legacyNominal ? Int(parent.flags) + 1 : 1
    let entry = try legacyEntry(made, variant: Self.legacyNominal, depth: depth)
    try appendSubstitution(entry)
    return entry
  }

  /// What is after an `S`: an abbreviation of the standard library, or of a module of Clang, or the
  /// number of something that was written before
  private mutating func legacySubstitution() throws(_Demangler.DemangleError) -> _Demangler.Entry {
    guard let byte = legacyPeek() else { throw .truncated(position: position) }
    /// Skips the letter and makes the entry for a type that the builder knows by kind.
    func known(_ kind: _Demangler.KnownTypeKind) throws(_Demangler.DemangleError) -> _Demangler.Entry {
      position += 1
      return try legacyEntry(context.builder.knownType(kind), variant: Self.legacyNominal)
    }
    /// Skips the letter and makes the entry for a type with the given name in the `Swift` module.
    func standard(_ kind: _Demangler.NominalKind, _ name: StaticString) throws(_Demangler.DemangleError) -> _Demangler.Entry {
      position += 1
      let module = try legacyEntry(context.builder.module(name: staticName("Swift")), variant: Self.legacyModule)
      return try legacyEntry(
        context.builder.nominal(kind: kind, parent: storedValue(module), name: _Demangler.DeclName.plain(name: staticName(name))),
        variant: Self.legacyNominal)
    }
    switch byte {
      case UInt8(ascii: "o"):
        position += 1
        return try legacyEntry(context.builder.module(name: staticName("__C")), variant: Self.legacyModule)
      case UInt8(ascii: "C"):
        position += 1
        return try legacyEntry(context.builder.module(name: staticName("__C_Synthesized")), variant: Self.legacyModule)
      case UInt8(ascii: "a"): return try known(.array)
      case UInt8(ascii: "b"): return try known(.bool)
      case UInt8(ascii: "c"): return try standard(.structure, "UnicodeScalar")
      case UInt8(ascii: "d"): return try known(.double)
      case UInt8(ascii: "f"): return try known(.float)
      case UInt8(ascii: "i"): return try known(.int)
      case UInt8(ascii: "V"): return try known(.unsafeRawPointer)
      case UInt8(ascii: "v"): return try known(.unsafeMutableRawPointer)
      case UInt8(ascii: "P"): return try known(.unsafePointer)
      case UInt8(ascii: "p"): return try known(.unsafeMutablePointer)
      case UInt8(ascii: "q"): return try known(.optional)
      case UInt8(ascii: "Q"): return try standard(.enum, "ImplicitlyUnwrappedOptional")
      case UInt8(ascii: "R"): return try known(.unsafeBufferPointer)
      case UInt8(ascii: "r"): return try known(.unsafeMutableBufferPointer)
      case UInt8(ascii: "S"): return try known(.string)
      case UInt8(ascii: "u"): return try known(.uInt)
      default:
        let index = try legacyIndex()
        guard index < tableCount else { throw .badSubstitution(position: position) }
        return table[index]
    }
  }

  /// A `G` and the type that has arguments: a frame that has the lists of them to come, one for each of
  /// the types that it is in, counting itself, outermost first
  private mutating func legacyOpenArguments(of type: _Demangler.Entry) throws(_Demangler.DemangleError) {
    var frame = _Demangler.Entry(kind: .type_, text: type.text)
    frame.variant = _Demangler.LegacyFrame.arguments
    frame.flags = type.flags
    frame.prefix = Int32(truncatingIfNeeded: scratchCount)
    try push(frame)
  }

  /// A `_`, which ends a list of arguments.  If there is another list, it is where the next starts, and
  /// this says nothing; if not, it makes the type that has them, and says it
  private mutating func legacyEndArguments() throws(_Demangler.DemangleError) -> _Demangler.Entry? {
    let frame = stack[depth - 1]
    let levels = Int(frame.flags & 0xff)
    let done = Int((frame.flags >> 8) & 0xff) + 1
    if done < levels {
      try collect(_Demangler.Entry(kind: .label, text: 0))
      stack[depth - 1].flags = _Demangler.EntryFlags(truncatingIfNeeded: levels | done << 8)
      return nil
    }
    depth -= 1
    let first = Int(frame.prefix)
    let base = storedValue(frame)
    var total = 0
    for i in first..<scratchCount where scratch[i].kind != .label { total += 1 }
    // With no arguments at any level it is the type, without them
    guard total > 0 else {
      scratchCount = first
      var entry = frame
      entry.variant = Self.legacyNominal
      return entry
    }
    let valueStart = context.valueScratchCount
    guard valueStart + total <= context.valueScratchCapacity else { throw .listsFull(position: position) }
    var slot = valueStart
    for i in first..<scratchCount where scratch[i].kind != .label {
      context.setScratchValue(storedValue(scratch[i]), at: slot)
      slot += 1
    }
    context.valueScratchCount = slot
    let arguments = scratchValues(from: valueStart)
    // Only the innermost type having arguments is what a name that has no levels is
    var outerHasArguments = false
    var inOuterLevel = 0
    for i in first..<scratchCount {
      if scratch[i].kind == .label {
        if inOuterLevel > 0 { outerHasArguments = true }
        inOuterLevel = 0
      } else {
        inOuterLevel += 1
      }
    }
    let made: Context.Builder.Value?
    if !outerHasArguments {
      made = context.builder.boundGeneric(base: base, arguments: arguments)
    } else {
      var counts = try rawList(of: Int.self, count: levels)
      var inLevel = 0
      for i in first..<scratchCount {
        if scratch[i].kind == .label {
          counts.append(inLevel)
          inLevel = 0
        } else {
          inLevel += 1
        }
      }
      counts.append(inLevel)
      made = context.builder.nestedBoundGeneric(
        base: base,
        arguments: _Demangler.GenericArguments(arguments: arguments, levels: counts.list, conformances: _Demangler.List()))
    }
    let result = try legacyEntry(made, variant: Self.legacyNominal, depth: levels)
    releaseScratch()
    scratchCount = first
    return result
  }
}