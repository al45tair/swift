// The reader for `nested-bound-generic-type`.
//
// A type that is nested in a generic type has a list of generic arguments for each
// level, and the lists are separated by `_`.  A builder is given all of the
// arguments, from the outermost level in, and how many each level has.


@available(SwiftStdlib 6.4, *)
extension _Demangler.Machine where Context: _Demangler.TypeMachineContext, Context.Builder: _Demangler.TypeBuilder {
  /// The numbers in a list of entries, together, for a call that the builder is given them in
  mutating func gatherIntegers(_ entry: _Demangler.Entry) throws(_Demangler.DemangleError) -> _Demangler.List<Int> {
    let count = itemCount(entry)
    var list = try rawList(of: Int.self, count: count)
    var i = 0
    while i < count {
      list.append(try integerValue(item(entry, i)))
      i += 1
    }
    return list.list
  }

  /// What the arguments of a generic type are on the stack: where they begin in the scratch
  /// list, how many `_` separate them, and the retroactive conformances
  struct PoppedArguments {
    var start: Int
    var argumentsStart: Int
    var markers: Int
    var conformances: _Demangler.Entry
  }

  /// Takes the retroactive conformances and the arguments, back to the `y` that begins them,
  /// off the stack.  If they aren't there, nothing is changed and the result is nil.
  mutating func popGenericArguments(saved: _Demangler.Saved) throws(_Demangler.DemangleError) -> PoppedArguments? {
    // The retroactive conformances are on top
    let start = scratchCount
    while depth > 0, stack[depth - 1].kind == .retroactiveConformance {
      try collect(stack[depth - 1])
      depth -= 1
    }
    var conformances = _Demangler.Entry.absent
    try listOfCollected(from: start, into: &conformances)
    let argumentsStart = scratchCount

    // What is on the stack, back to the `y`, is the arguments, from the last
    var markers = 0
    while true {
      guard depth > 0 else { restore(saved); scratchCount = start; return nil }
      let kind = stack[depth - 1].kind
      if kind == .emptyList {
        depth -= 1
        break
      }
      if kind == .label {
        try collect(stack[depth - 1])
        depth -= 1
        markers += 1
      } else if let argument = try tryPop_type() {
        try collect(argument)
      } else {
        restore(saved)
        scratchCount = start
        return nil
      }
    }
    return PoppedArguments(start: start, argumentsStart: argumentsStart, markers: markers, conformances: conformances)
  }

  /// The arguments in the order that they were in the name, and the size of each level
  mutating func gatherGenericArguments(_ popped: PoppedArguments) throws(_Demangler.DemangleError) -> _Demangler.GenericArguments<Context.Builder.Value> {
    let first = context.valueScratchCount
    var total = 0
    var i = scratchCount - 1
    while i >= popped.argumentsStart {
      if scratch[i].kind != .label { total += 1 }
      i -= 1
    }
    guard first + total <= context.valueScratchCapacity else { throw .listsFull(position: position) }

    // The values are made at the places that they have, and before the lists are: making one can
    // be to make a tuple, which lets go of the room that the values and the lists have, so that
    // anything that was in it by then would be written over
    var slot = first
    i = scratchCount - 1
    while i >= popped.argumentsStart {
      let entry = scratch[i]
      if entry.kind != .label {
        context.setScratchValue(try valueOf(entry), at: slot)
        slot += 1
      }
      i -= 1
    }
    context.valueScratchCount = slot

    var levels = try rawList(of: Int.self, count: popped.markers + 1)
    var inLevel = 0
    i = scratchCount - 1
    while i >= popped.argumentsStart {
      if scratch[i].kind == .label {
        levels.append(inLevel)
        inLevel = 0
      } else {
        inLevel += 1
      }
      i -= 1
    }
    levels.append(inLevel)
    let arguments = scratchValues(from: first)
    return _Demangler.GenericArguments(
      arguments: arguments, levels: levels.list,
      conformances: try materializeList_RetroactiveConformance(popped.conformances))
  }

  /// `G`, with the type that has arguments, `y`, and the lists of arguments, which are
  /// separated by `_`
  mutating func readRun_nested_bound_generic_type() throws(_Demangler.DemangleError) -> Bool {
    guard matches("G") else { return false }
    let saved = save()
    position += 1
    guard let popped = try popGenericArguments(saved: saved) else { return false }
    let start = popped.start
    // Only a type with more than one level has a marker
    guard popped.markers > 0, let type = try tryPop_type() else {
      restore(saved)
      scratchCount = start
      return false
    }
    let arguments = try gatherGenericArguments(popped)
    let baseType = try valueOf(type)
    let made = try need(context.builder.nestedBoundGeneric(base: baseType, arguments: arguments))
    releaseScratch()
    scratchCount = start

    let result = _Demangler.Entry(kind: .nestedBoundGenericType, text: try addValue(made))
    try addSubstitution(result)
    try push(result)
    return true
  }

  /// `Qo`, an index, with the arguments of the declaration that the opaque type is of
  mutating func readRun_opaque_type_with_arguments() throws(_Demangler.DemangleError) -> Bool {
    guard matches("Qo") else { return false }
    let saved = save()
    position += 2
    guard let index = try readToken_INDEX_VALUE() else { restore(saved); return false }
    guard let popped = try popGenericArguments(saved: saved) else { return false }
    let start = popped.start
    guard let declaration = try tryPop_opaque_type_decl_name() else {
      restore(saved)
      scratchCount = start
      return false
    }
    let arguments = try gatherGenericArguments(popped)
    let made = try need(context.builder.opaqueTypeWithArguments(
      decl: try valueOf(declaration), arguments: arguments, index: try integerValue(index)))
    releaseScratch()
    scratchCount = start

    let result = _Demangler.Entry(kind: .opaqueTypeWithArguments, text: try addValue(made))
    try addSubstitution(result)
    try push(result)
    return true
  }
}