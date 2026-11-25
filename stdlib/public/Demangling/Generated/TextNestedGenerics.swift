// The reader for `nested-bound-generic-type`.
//
// A nested type has a list of generic arguments for each level, and each list
// is printed after the name of its level, so the text of the type has to be
// taken apart and put together again.


@available(SwiftStdlib 6.4, *)
extension _Demangler.Machine where Context == _Demangler.TextContext {
  /// Whether a node is the text `.`
  private func isDot(_ id: Int32) -> Bool {
    let node = nodes[Int(id)]
    guard node.tag == .literal, node.length == 1 else { return false }
    guard let pointer = unsafe UnsafePointer<UInt8>(bitPattern: UInt(truncatingIfNeeded: node.payload)) else { return false }
    return unsafe pointer.pointee == UInt8(ascii: ".")
  }

  /// Whether a node is the text `(extension in `
  private func isExtensionPrefix(_ id: Int32) -> Bool {
    let node = nodes[Int(id)]
    guard node.tag == .literal, node.length == 14 else { return false }
    guard let pointer = unsafe UnsafePointer<UInt8>(bitPattern: UInt(truncatingIfNeeded: node.payload)) else { return false }
    return unsafe pointer.pointee == UInt8(ascii: "(") && pointer[11] == UInt8(ascii: "i")
  }

  /// The bytes of a literal node
  private func literalBytes(_ id: Int32) -> UnsafeBufferPointer<UInt8>? {
    let node = nodes[Int(id)]
    guard node.tag == .literal,
          let pointer = unsafe UnsafePointer<UInt8>(bitPattern: UInt(truncatingIfNeeded: node.payload)) else { return nil }
    return unsafe UnsafeBufferPointer(start: pointer, count: Int(node.length))
  }

  /// 1 for `Swift.Array`, 2 for `Swift.Optional`, 3 for `Swift.Dictionary`, which
  /// are written as `Swift.` and then the name, and 0 for anything else
  private func standardType(_ id: Int32) -> Int {
    let node = nodes[Int(id)]
    // Without the module, as it is when simplified, it is only the name
    if node.tag == .literal, let name = unsafe literalBytes(id) {
      if unsafe name.elementsEqual("Array".utf8) { return 1 }
      if unsafe name.elementsEqual("Optional".utf8) { return 2 }
      if unsafe name.elementsEqual("Dictionary".utf8) { return 3 }
      return 0
    }
    guard node.tag == .list, node.payload & 0xffff_ffff == 2 else { return 0 }
    let start = Int(node.payload >> 32)
    guard let module = unsafe literalBytes(kids[start]), unsafe module.elementsEqual("Swift.".utf8),
          let name = unsafe literalBytes(kids[start + 1]) else { return 0 }
    if unsafe name.elementsEqual("Array".utf8) { return 1 }
    if unsafe name.elementsEqual("Optional".utf8) { return 2 }
    if unsafe name.elementsEqual("Dictionary".utf8) { return 3 }
    return 0
  }

  /// The first byte of the text of a node, or 0 if it has none
  private func firstByte(_ id: Int32) -> UInt8 {
    // Down through the first thing in each list that has any text
    var node = nodes[Int(id)]
    while node.tag == .list {
      var start = Int(node.payload >> 32)
      let end = start + Int(node.payload & 0xffff_ffff)
      var next: _Demangler.Node? = nil
      while start < end {
        let child = nodes[Int(kids[start])]
        if child.length > 0 { next = child; break }
        start += 1
      }
      guard let found = next else { return 0 }
      node = found
    }
    switch node.tag {
      case .literal:
        return unsafe UnsafePointer<UInt8>(bitPattern: UInt(truncatingIfNeeded: node.payload))?.pointee ?? 0
      case .input:
        return node.length > 0 ? input[Int(node.payload >> 32)] : 0
      case .generated:
        return node.length > 0 ? bytes[Int(node.payload >> 32)] : 0
      case .list, .none:
        return 0
    }
  }

  /// The arguments of one level, in `<` and `>`, if there are any.  The
  /// arguments are in `items` from `start` to `end`.
  private mutating func appendArguments(from start: Int, to end: Int) throws(_Demangler.DemangleError) {
    guard end > start else { return }
    try append("<")
    var i = start
    while i < end {
      if i > start { try append(", ") }
      try append(items[i])
      i += 1
    }
    try append(">")
  }

  /// The bounds in `items` of group `group`, where the groups are separated by
  /// entries of kind `.label`
  private func bounds(ofGroup group: Int, from first: Int, to last: Int) -> (start: Int, end: Int) {
    var current = 0
    var start = first
    var i = first
    while i < last {
      if items[i].kind == .label {
        if current == group { return (start, i) }
        current += 1
        start = i + 1
      }
      i += 1
    }
    return current == group ? (start, last) : (last, last)
  }

  /// The text of a node, with the arguments for the last `levels` levels of its
  /// path put after the names, where `groups` is how many groups there are
  private mutating func appendPath(
    _ id: Int32, levels: Int, groups: Int, from first: Int, to last: Int, depth: Int = 0
  ) throws(_Demangler.DemangleError) {
    // A type nested more deeply than this is an error, and not more of the C stack
    guard depth < 100 else { throw .stackFull(position: position) }
    // With no contexts written the text of the type is only its name, which has the arguments of its own level, and the
    // arguments of the levels that it is in aren't written
    if !option_qualify {
      try append(_Demangler.Entry(kind: .none, text: id))
      if levels >= 1 {
        let (s, e) = bounds(ofGroup: groups - 1, from: first, to: last)
        try appendArguments(from: s, to: e)
      }
      return
    }
    let node = nodes[Int(id)]
    // `(extension in M):` and the extended type, and its signature: the arguments
    // of the extended type come before the signature
    // (with no signature, there are only the first four)
    if node.tag == .list, node.payload & 0xffff_ffff == 5 || node.payload & 0xffff_ffff == 4 {
      let start = Int(node.payload >> 32)
      let count = Int(node.payload & 0xffff_ffff)
      if isExtensionPrefix(kids[start]) {
        try append(_Demangler.Entry(kind: .none, text: kids[start]))
        try append(_Demangler.Entry(kind: .none, text: kids[start + 1]))
        try append(_Demangler.Entry(kind: .none, text: kids[start + 2]))
        try appendPath(kids[start + 3], levels: levels, groups: groups, from: first, to: last, depth: depth + 1)
        if count == 5 { try append(_Demangler.Entry(kind: .none, text: kids[start + 4])) }
        return
      }
    }
    // The same without the module, as it is when simplified: the extended type and
    // then its signature, which starts with `<`
    if node.tag == .list, node.payload & 0xffff_ffff == 2 {
      let start = Int(node.payload >> 32)
      if firstByte(kids[start + 1]) == UInt8(ascii: "<") && standardType(id) == 0 {
        try appendPath(kids[start], levels: levels, groups: groups, from: first, to: last, depth: depth + 1)
        try append(_Demangler.Entry(kind: .none, text: kids[start + 1]))
        return
      }
    }
    // A local declaration in an entity (`name #1 in Type.entity`): it has the last
    // level, the entity has one, and the arguments for the type are put after the
    // type in the entity
    if node.tag == .list, node.payload & 0xffff_ffff == 3, levels > 1 {
      let start = Int(node.payload >> 32)
      if let middle = unsafe literalBytes(kids[start + 1]), unsafe middle.elementsEqual(" in ".utf8) {
        try append(_Demangler.Entry(kind: .none, text: kids[start]))
        let (s, e) = bounds(ofGroup: levels - 1, from: first, to: last)
        try appendArguments(from: s, to: e)
        try append(" in ")
        let context = nodes[Int(kids[start + 2])]
        if context.tag == .list, context.payload & 0xffff_ffff >= 3 {
          let inner = Int(context.payload >> 32)
          let count = Int(context.payload & 0xffff_ffff)
          var hasDot = false
          var d = 1
          while d < count { if isDot(kids[inner + d]) { hasDot = true; break }; d += 1 }
          if hasDot {
            // The entity is after the last dot, and the names of the type's
            // levels are before it, with a dot between each
            var lastDot = count - 2
            while lastDot > 0, !isDot(kids[inner + lastDot]) { lastDot -= 1 }
            var i = 0
            while i < count {
              // A type that is made of parts, such as an extension, takes the arguments itself
              if i == lastDot - 1, nodes[Int(kids[inner + i])].tag == .list {
                try appendPath(kids[inner + i], levels: levels - 2, groups: groups, from: first, to: last, depth: depth + 1)
                i += 1
                continue
              }
              try append(_Demangler.Entry(kind: .none, text: kids[inner + i]))
              let fromEnd = lastDot - 1 - i
              if fromEnd >= 0, fromEnd % 2 == 0, fromEnd / 2 < levels - 2 {
                let (s, e) = bounds(ofGroup: levels - 3 - fromEnd / 2, from: first, to: last)
                try appendArguments(from: s, to: e)
              }
              i += 1
            }
            return
          }
        }
        try appendPath(kids[start + 2], levels: levels - 1, groups: groups, from: first, to: last, depth: depth + 1)
        return
      }
    }
    if node.tag == .list, node.payload & 0xffff_ffff == 3 {
      let start = Int(node.payload >> 32)
      if isDot(kids[start + 1]) {
        if levels > 1 {
          try appendPath(kids[start], levels: levels - 1, groups: groups, from: first, to: last, depth: depth + 1)
        } else {
          try append(_Demangler.Entry(kind: .none, text: kids[start]))
        }
        try append(".")
        try append(_Demangler.Entry(kind: .none, text: kids[start + 2]))
        let (s, e) = bounds(ofGroup: levels - 1, from: first, to: last)
        try appendArguments(from: s, to: e)
        return
      }
    }
    // A name that has no level for a list of arguments is wrong
    if levels > 1 { throw .wrongOperand(position: position, expected: .type_, found: .label) }
    if levels >= 1 && option_sugar {
      // The standard types that are written with brackets or a question mark
      let (s, e) = bounds(ofGroup: levels - 1, from: first, to: last)
      switch standardType(id) {
        case 1 where e - s == 1:
          try append("[")
          try append(items[s])
          try append("]")
          return
        case 2 where e - s == 1:
          try append(items[s])
          try append("?")
          return
        case 3 where e - s == 2:
          try append("[")
          try append(items[s])
          try append(" : ")
          try append(items[s + 1])
          try append("]")
          return
        default:
          break
      }
    }
    try append(_Demangler.Entry(kind: .none, text: id))
    if levels >= 1 {
      let (s, e) = bounds(ofGroup: levels - 1, from: first, to: last)
      try appendArguments(from: s, to: e)
    }
  }

  /// `G`, with the type that has arguments, `y`, and the lists of arguments,
  /// which are separated by `_`
  mutating func readRun_nested_bound_generic_type() throws(_Demangler.DemangleError) -> Bool {
    guard matches("G") else { return false }
    let saved = save()
    position += 1

    // The retroactive conformances are on top, and are printed after the type if asked
    let start = scratchCount
    while depth > 0, stack[depth - 1].kind == .retroactiveConformance {
      try collect(stack[depth - 1])
      depth -= 1
    }
    let conformancesEnd = scratchCount

    // What is on the stack, back to the `y`, is the arguments, from the last
    let base = scratchCount
    var markers = 0
    while true {
      guard depth > 0 else { restore(saved); return false }
      let kind = stack[depth - 1].kind
      if kind == .emptyList { depth -= 1; break }
      if kind == .label {
        try collect(stack[depth - 1])
        depth -= 1
        markers += 1
      } else if let argument = try tryPop_type() {
        try collect(argument)
      } else {
        restore(saved)
        scratchCount = start
        return false
      }
    }
    // Only a type with more than one level has a marker
    guard markers > 0, let type = try tryPop_type() else {
      restore(saved)
      scratchCount = start
      return false
    }

    // The arguments, in the order that they were in the name
    let first = itemsCount
    var i = scratchCount - 1
    while i >= base {
      try appendItem(scratch[i])
      i -= 1
    }
    let last = itemsCount

    let mark = beginText()
    if type.flags & _Demangler.Flag.knownTypeMask == _Demangler.Flag.protocol {
      // The arguments are the types that conform, written before the protocol
      var wrote = false
      var i = first
      while i < last {
        if items[i].kind != .label {
          if wrote { try append(", ") }
          try append(items[i])
          wrote = true
        }
        i += 1
      }
      try append(" as ")
      try appendPath(type.text, levels: 0, groups: markers + 1, from: first, to: last)
    } else {
      try appendPath(type.text, levels: markers + 1, groups: markers + 1, from: first, to: last)
    }
    if option_retroactive && conformancesEnd > start {
      try append(" (using ")
      var c = conformancesEnd - 1
      while c >= start {
        try append(scratch[c])
        if c > start { try append(", ") }
        c -= 1
      }
      try append(")")
    }
    scratchCount = start
    var result = _Demangler.Entry(kind: .nestedBoundGenericType, text: try endText(mark))
    itemsCount = first
    result.flags = type.flags
    try addSubstitution(result)
    try push(result)
    return true
  }
}