@available(SwiftStdlib 6.4, *)
extension _Demangler {
  // The writer of the legacy mangling, which Swift 3 and before wrote and the Objective-C runtime still
  // has for the names of generic classes.
  //
  // It works as `TypeWriter` does: a tree of calls of a builder, and a table that is generated from the
  // grammar (`legacyWriterTable`) that says, for each production that has a `~>`, the shape of the call
  // that it makes and what it is made of.  What the grammar doesn't say is written by hand here: when
  // something is a substitution of what was written before (the grammar says what makes something that
  // can be, with `registers`), and the parts that the grammar writes with lists of operands: the
  // parameters of a function and the elements of a tuple, and the lists of arguments of a generic type, which
  // there is one of for each level that the type is nested in.


  /// What an operand of a production is read as
  enum LegacyWriterSource: Sendable {
    case rule(LegacyWriterRule)
    case token(LegacyWriterToken)
  }

  enum LegacyWriterItem: Sendable {
    case literal([UInt8])
    case operand(Int, LegacyWriterSource, WriterRepetition)
  }

  /// One of the operands that make up a list, which is what `elements` says
  struct LegacyWriterElement: Sendable {
    var operand: Int
    var spread: Bool
    var repeated: Bool
    var listRule: Bool

    /// An element with the given operand and flags.
    init(operand: Int, spread: Bool, repeated: Bool, listRule: Bool) {
      self.operand = operand
      self.spread = spread
      self.repeated = repeated
      self.listRule = listRule
    }
  }

  enum LegacyWriterBuild: Sendable {
    case elements([LegacyWriterElement])
    /// `~> $1`: the value is the operand's
    case pass(Int)
    case pattern(WriterPattern)
    /// No `~>`: a production of tokens that say nothing about the value
    case none
  }

  struct LegacyWriterProduction: Sendable {
    var rule: LegacyWriterRule
    var build: LegacyWriterBuild
    var items: [LegacyWriterItem]
    /// Whether what it writes is registered, so that a later write of the same is a substitution of it
    var substitutes: Bool
    /// How much it says about the shape of what it matches, so that the more exact one is tried first
    var specificity: Int
    var substituteSlot: Int?
    /// The method of the call that the production makes, if its value is one
    let head: WriterMethod?

    /// A production of `rule` with the given build, items and flags.
    init(
      rule: LegacyWriterRule, build: LegacyWriterBuild, items: [LegacyWriterItem], substitutes: Bool, specificity: Int,
      substituteSlot: Int? = nil
    ) {
      self.rule = rule
      self.build = build
      self.items = items
      self.substitutes = substitutes
      self.specificity = specificity
      self.substituteSlot = substituteSlot
      if case .pattern(let pattern) = build { self.head = LegacyWriterProduction.headMethod(of: pattern) } else { self.head = nil }
    }

    private static func headMethod(of pattern: WriterPattern) -> WriterMethod? {
      switch pattern {
        case .call(let method, _): return method
        case .bind(_, let inner): return headMethod(of: inner)
        default: return nil
      }
    }
  }

  struct LegacyWriterTable: Sendable {
    /// The productions of each rule, in the order that they are tried
    var productions: [[LegacyWriterProduction]]
    var enumerations: Set<LegacyWriterRule>
    var producers: [Set<WriterMethod>]
    var standardTypes: [String: WriterTag]
    var secondStandardTypes: [String: WriterTag]

    /// A table made of the given productions.
    init(
      productions: [[LegacyWriterProduction]], enumerations: Set<LegacyWriterRule>,
      producers: [Set<WriterMethod>], standardTypes: [String: WriterTag],
      secondStandardTypes: [String: WriterTag]
    ) {
      self.productions = productions
      self.enumerations = enumerations
      self.producers = producers
      self.standardTypes = standardTypes
      self.secondStandardTypes = secondStandardTypes
    }
  }

  /// Writes the name of a type in the legacy mangling from a tree
  struct LegacyWriter {
    var nodes: [WriterNode]
    let table: LegacyWriterTable
    private(set) var out: [UInt8] = []
    /// Whether something was met that can't be written
    private(set) var failed = false
    private(set) var problem = ""

    /// What was written that a later write can be a substitution of, in the order that it was
    private var substitutions: [WriterValue] = []
    /// How many levels of the grammar are being written, which is limited so that a deep tree can't use the stack
    private var depth = 0
    private static let depthLimit = 120

    /// A writer for the tree `nodes`, using `table`.
    init(nodes: [WriterNode], table: LegacyWriterTable) {
      self.nodes = nodes
      self.table = table
      out.reserveCapacity(128)
    }

    /// The name of a type, as a whole: `_Tt` and the type
    mutating func write(_ root: Int) -> [UInt8]? {
      serialize(.value(root), as: .rule(.legacyTypeName))
      return failed ? nil : out
    }

    /// Records that writing failed, and keeps the message of the first failure.
    private mutating func fail(_ message: String) {
      if !failed { problem = message }
      failed = true
    }

    // MARK: Comparing

    /// Whether two values say the same: their nodes have the same method and the same arguments all the way down
    private func same(_ a: WriterValue, _ b: WriterValue) -> Bool {
      switch (a, b) {
        case (.value(let i), .value(let j)):
          if i == j { return true }
          let x = nodes[i], y = nodes[j]
          guard x.method == y.method, x.arguments.count == y.arguments.count else { return false }
          for (left, right) in zip(x.arguments, y.arguments) where !same(left, right) { return false }
          return true
        case (.name(let x), .name(let y)): return x == y
        case (.integer(let x), .integer(let y)): return x == y
        case (.boolean(let x), .boolean(let y)): return x == y
        case (.caseName(let x), .caseName(let y)): return x == y
        case (.data(let x, let xs), .data(let y, let ys)):
          guard x == y, xs.count == ys.count else { return false }
          for (left, right) in zip(xs, ys) where !same(left, right) { return false }
          return true
        case (.list(let xs), .list(let ys)):
          guard xs.count == ys.count else { return false }
          for (left, right) in zip(xs, ys) where !same(left, right) { return false }
          return true
        case (.optional(let x), .optional(let y)):
          switch (x, y) {
            case (nil, nil): return true
            case (let x?, let y?): return same(x, y)
            default: return false
          }
        default: return false
      }
    }

    // MARK: Matching

    /// The arguments of a node as a pattern of `count` sees them: the ones at the end that say nothing are left out,
    /// and a generic type that has arguments for each of its levels has them as one list
    private func arguments(of index: Int, for method: WriterMethod, count: Int) -> [WriterValue]? {
      let node = nodes[index]
      var given = node.arguments
      if node.method != method {
        guard method == .boundGeneric, node.method == .nestedBoundGeneric, given.count == 2,
          case .data(.genericArguments, let parts) = given[1], let arguments = parts.first
        else { return nil }
        given = [given[0], arguments]
      }
      // A generic type has its conformances as a third argument, which this has no way to write
      if method == .boundGeneric, given.count == 3 {
        guard case .list(let conformances) = given[2], conformances.isEmpty else { return nil }
        given.removeLast()
      }
      while given.count > count, case .optional(nil)? = given.last { given.removeLast() }
      // A generic parameter is one argument that has a depth and an index, and the grammar says `x` for 0 and 0
      if count == 2, given.count == 1, case .data(.genericParamIndex, let parts) = given[0] { given = parts }
      return given.count == count ? given : nil
    }

    /// Whether a value has the shape of a pattern, and if so, records in `bound` what each operand and slot is.
    private func matches(_ pattern: WriterPattern, _ value: WriterValue, _ bound: inout Bindings) -> Bool {
      switch pattern {
        case .operand(let n):
          bound[n] = value
          return true
        case .items(let n):
          guard case .list = value else { return false }
          bound[n] = value
          return true
        case .optional(let n):
          guard case .optional(let wrapped) = value else { return false }
          if let wrapped { bound[n] = wrapped }
          return true
        case .constant(let constant):
          return same(constant, value)
        case .call(let method, let patterns):
          guard case .value(let index) = value, let given = arguments(of: index, for: method, count: patterns.count) else {
            return false
          }
          for (pattern, argument) in zip(patterns, given) where !matches(pattern, argument, &bound) { return false }
          return true
        case .data(let name, let patterns):
          guard case .data(let other, let values) = value, other == name, values.count == patterns.count else { return false }
          for (pattern, argument) in zip(patterns, values) where !matches(pattern, argument, &bound) { return false }
          return true
        case .bind(let slot, let inner):
          guard matches(inner, value, &bound) else { return false }
          bound[slot] = value
          return true
        case .list(let patterns):
          guard case .list(let values) = value else { return false }
          if case .items(let n)? = patterns.last {
            guard values.count >= patterns.count - 1 else { return false }
            for (pattern, argument) in zip(patterns.dropLast(), values) where !matches(pattern, argument, &bound) { return false }
            bound[n] = .list(Array(values.dropFirst(patterns.count - 1)))
            return true
          }
          guard values.count == patterns.count else { return false }
          for (pattern, argument) in zip(patterns, values) where !matches(pattern, argument, &bound) { return false }
          return true
      }
    }

    /// Whether a token can write a value
    private func tokenCanWrite(_ token: LegacyWriterToken, _ value: WriterValue) -> Bool {
      switch token {
        case .identifier:
          if case .name = value { return true }
          return false
        case .index, .indexNumber, .naturalZero:
          if case .integer = value { return true }
          return false
        default:
          return false
      }
    }

    /// Whether a rule or a token can write a value, as far as what the value is can say
    private mutating func canRead(_ value: WriterValue, as source: LegacyWriterSource) -> Bool {
      switch source {
        case .token(let token):
          return tokenCanWrite(token, value)
        case .rule(let rule):
          if rule == .functionType {
            if case .data(.signature, _) = value { return true }
            return false
          }
          if rule == .tupleElement {
            if case .data(.parameter, _) = value { return true }
            return false
          }
          guard depth < LegacyWriter.depthLimit else { return false }
          depth += 1
          defer { depth -= 1 }
          return choose(value, as: rule) != nil
      }
    }

    /// The production of a rule that a value is written by, and what its operands are
    private mutating func choose(_ value: WriterValue, as rule: LegacyWriterRule) -> (LegacyWriterProduction, Bindings)? {
      var method: WriterMethod? = nil
      if case .value(let index) = value { method = nodes[index].method }
      var bound = Bindings()
      for production in table.productions[rule.rawValue] {
        if let head = production.head, let method, head != method {
          // A generic type with arguments for each level is written as one that has them for one
          guard head == .boundGeneric, method == .nestedBoundGeneric else { continue }
        }
        bound.reset()
        switch production.build {
          case .pass(let n):
            var source: LegacyWriterSource? = nil
            for item in production.items {
              if case .operand(n, let found, _) = item { source = found; break }
            }
            guard let source else { continue }
            // A production that wraps its own rule, such as an `inout` type, would never end
            if case .rule(let inner) = source, inner == rule { continue }
            guard canRead(value, as: source) else { continue }
            bound[n] = value
            return (production, bound)
          case .none, .elements:
            continue
          case .pattern(let pattern):
            guard matches(pattern, value, &bound) else { continue }
            var readable = true
            for item in production.items {
              guard case .operand(let n, let source, let repetition) = item, let operand = bound[n] else { continue }
              if repetition == .many { continue }
              if case .optional = repetition, case .optional = operand { continue }
              if !canRead(operand, as: source) { readable = false; break }
            }
            if readable { return (production, bound) }
        }
      }
      return nil
    }

    // MARK: Writing

    /// Writes a value as a rule or a token
    private mutating func serialize(_ value: WriterValue, as source: LegacyWriterSource) {
      if failed { return }
      switch source {
        case .token(let token):
          writeToken(token, value)
        case .rule(let rule):
          guard depth < LegacyWriter.depthLimit else { fail("a type that is nested too deeply"); return }
          depth += 1
          defer { depth -= 1 }
          if rule == .functionType { writeFunctionType(value); return }
          if rule == .tupleElement { writeTupleElement(value); return }
          guard let (production, bound) = choose(value, as: rule) else {
            fail("nothing writes a value as \(rule)")
            return
          }
          write(production, bound, value)
      }
    }

    /// Writes what a production is made of, or a substitution if its value was written before
    private mutating func write(_ production: LegacyWriterProduction, _ bound: Bindings, _ value: WriterValue) {
      if production.substitutes, case .value = value {
        if let index = substitutions.firstIndex(where: { same($0, value) }) {
          writeSubstitution(index)
          return
        }
      }
      if production.rule == .boundGenericType {
        writeBoundGeneric(bound, value)
      } else {
        for item in production.items {
          switch item {
            case .literal(let bytes):
              out += bytes
            case .operand(let n, let source, let repetition):
              guard let operand = bound[n] else {
                if repetition == .once { fail("an operand that isn't there") }
                continue
              }
              switch repetition {
                case .once, .optional:
                  serialize(operand, as: source)
                case .many:
                  guard case .list(let values) = operand else { fail("a list that isn't one"); return }
                  for element in values { serialize(element, as: source) }
              }
          }
        }
      }
      if production.substitutes, case .value = value { substitutions.append(value) }
    }

    /// `S`, which the grammar says a substitution starts with, and the index
    private mutating func writeSubstitution(_ index: Int) {
      for production in table.productions[LegacyWriterRule.substitution.rawValue] {
        for item in production.items {
          if case .literal(let bytes) = item { out += bytes; break }
          break
        }
        break
      }
      writeIndex(index)
    }

    /// An index: `_` for 0, and for another the number that is one less and `_`
    private mutating func writeIndex(_ value: Int) {
      if value > 0 { appendNumber(value - 1) }
      out.append(UInt8(ascii: "_"))
    }

    // MARK: Generic types

    /// How many levels of a nominal type's context have lists of generic arguments
    private func levels(of value: WriterValue) -> Int {
      guard case .value(let index) = value else { return 0 }
      let node = nodes[index]
      switch node.method {
        case .knownType: return 1
        case .nominal where node.arguments.count == 3, .typeAlias where node.arguments.count == 2:
          return 1 + levels(ofParent: node.arguments[node.method == .nominal ? 1 : 0])
        case .protocolType where node.arguments.count == 2:
          return 1 + levels(ofParent: node.arguments[0])
        default: return 0
      }
    }

    /// The levels that a parent contributes: a module or an entity has none
    private func levels(ofParent value: WriterValue) -> Int {
      guard case .value(let index) = value else { return 0 }
      switch nodes[index].method {
        case .nominal, .typeAlias, .protocolType, .knownType: return levels(of: value)
        case .boundGeneric, .nestedBoundGeneric:
          if case .value(let base)? = nodes[index].arguments.first { return levels(of: .value(base)) }
          return 0
        default: return 0
      }
    }

    /// A generic type: its base and a list of arguments for each level that the base is nested in, the outermost first.
    private mutating func writeBoundGeneric(_ bound: Bindings, _ value: WriterValue) {
      guard case .value(let index) = value, let base = bound[1], case .list(let flat)? = bound[2] else {
        fail("a generic type that isn't one")
        return
      }
      var counts: [Int] = []
      let node = nodes[index]
      if node.method == .nestedBoundGeneric {
        guard node.arguments.count == 2, case .data(.genericArguments, let parts) = node.arguments[1], parts.count == 3,
          case .list(let levelValues) = parts[1], case .list(let conformances) = parts[2], conformances.isEmpty
        else { fail("generic arguments that can't be written"); return }
        for level in levelValues {
          guard case .integer(let count) = level, count >= 0 else { fail("a level of arguments that isn't a count"); return }
          counts.append(count)
        }
      } else {
        let nesting = max(levels(of: base), 1)
        counts = Array(repeating: 0, count: nesting - 1) + [flat.count]
      }
      guard counts.reduce(0, +) == flat.count else { fail("arguments that the levels don't add up to"); return }
      serialize(base, as: .rule(.nominalType))
      var position = 0
      for count in counts {
        for argument in flat[position..<(position + count)] { serialize(argument, as: .rule(.type)) }
        position += count
        out.append(UInt8(ascii: "_"))
      }
    }

    // MARK: Functions and tuples

    /// The fields of a value of a parameter, which are the type, and then what is said about it
    private func parameterFields(_ value: WriterValue) -> [WriterValue]? {
      guard case .data(.parameter, let fields) = value, fields.count == 9 else { return nil }
      return fields
    }

    /// A parameter that is `inout` has `R` before its type, and what else is said about it can't be written
    private mutating func writeParameterType(_ fields: [WriterValue]) {
      for index in [1, 3, 4, 5, 6] {
        if case .optional(let wrapped) = fields[index], wrapped != nil { fail("a parameter that has more than a type"); return }
      }
      if case .optional(let convention?) = fields[2] {
        guard case .caseName(.`inout`) = convention else { fail("a parameter that isn't inout"); return }
        out.append(UInt8(ascii: "R"))
      }
      serialize(fields[0], as: .rule(.type))
    }

    /// An element of a tuple: its label, if it has one, and its type
    private mutating func writeTupleElement(_ value: WriterValue) {
      guard let fields = parameterFields(value) else { fail("an element of a tuple that isn't a parameter"); return }
      if case .optional(let variadic?) = fields[8], case .boolean(true) = variadic { fail("a variadic tuple"); return }
      if case .optional(let label?) = fields[7] {
        guard case .name = label else { fail("a label that isn't a name"); return }
        serialize(label, as: .token(.identifier))
      }
      writeParameterType(fields)
    }

    /// The type of what a function takes: a type of its own if there is one parameter that has nothing said about it that
    /// would make it a tuple, and a tuple of them otherwise
    private mutating func writeParameters(_ list: [WriterValue]) {
      if list.count == 1, let fields = parameterFields(list[0]) {
        let plain: Bool
        switch (fields[7], fields[8]) {
          case (.optional(nil), .optional(nil)): plain = true
          default: plain = false
        }
        var isTuple = false
        if case .value(let index) = fields[0], nodes[index].method == .tuple { isTuple = true }
        if plain && !isTuple {
          writeParameterType(fields)
          return
        }
      }
      out.append(UInt8(ascii: "T"))
      for element in list { writeTupleElement(element) }
      out.append(UInt8(ascii: "_"))
    }

    /// The flags of a function, its parameters and its result
    private mutating func writeFunctionType(_ value: WriterValue) {
      guard case .data(.signature, let parts) = value, parts.count == 4, case .list(let parameters) = parts[2],
        case .data(.attributes, let attributes) = parts[3], attributes.count == 6
      else { fail("a function that has no signature"); return }
      if case .optional(let yields) = parts[1], yields != nil { fail("a function that yields"); return }
      for index in [3, 4, 5] {
        if case .optional(let wrapped) = attributes[index], wrapped != nil { fail("a function that has more than flags"); return }
      }
      func isSet(_ index: Int) -> Bool {
        if case .optional(let wrapped?) = attributes[index] {
          if case .boolean(let flag) = wrapped { return flag }
          return true
        }
        return false
      }
      // The order that the grammar says: throws, `@Sendable` and async
      if isSet(2) { out.append(UInt8(ascii: "z")) }
      if isSet(1) { out.append(UInt8(ascii: "y")) }
      if isSet(0) { out.append(UInt8(ascii: "Z")) }
      writeParameters(parameters)
      serialize(parts[0], as: .rule(.type))
    }

    // MARK: Tokens

    private func isDigit(_ c: UInt8) -> Bool { return c >= 48 && c <= 57 }

    /// Writes the digits of a non-negative number.
    private mutating func appendNumber(_ number: Int) {
      if number >= 10 { appendNumber(number / 10) }
      out.append(UInt8(ascii: "0") + UInt8(truncatingIfNeeded: number % 10))
    }

    private mutating func writeToken(_ token: LegacyWriterToken, _ value: WriterValue) {
      switch (token, value) {
        case (.identifier, .name(let name)):
          writeIdentifier(name)
        case (.index, .integer(let number)):
          writeIndex(number)
        default:
          fail("a token that can't be written")
      }
    }

    /// An identifier: its length and its bytes.  One that has characters that aren't ASCII is `X`, the
    /// length of its Punycode, and the Punycode.
    private mutating func writeIdentifier(_ string: String) {
      guard !string.isEmpty else { fail("an identifier that is empty"); return }
      var copy = string
      let wasWritten = copy.withUTF8 { (identifier) -> Bool in
        if identifier.contains(where: { $0 >= 0x80 }) { return false }
        appendNumber(identifier.count)
        out += identifier
        return true
      }
      if wasWritten { return }
      guard let punycode = encodePunycode(string), let first = punycode.first, !isDigit(first) else {
        fail("an identifier that can't be Punycode")
        return
      }
      out.append(UInt8(ascii: "X"))
      appendNumber(punycode.count)
      out += punycode
    }

    /// The Punycode of a string (RFC 3492), with `_` for the delimiter and `a` to `z` and `A` to `J` for the digits
    private func encodePunycode(_ string: String) -> [UInt8]? {
      let base = 36, tmin = 1, tmax = 26, skew = 38, damp = 700
      var codePoints: [UInt32] = []
      for scalar in string.unicodeScalars {
        var value = scalar.value
        if value < 0x80 {
          let c = UInt8(value)
          let symbol = (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 || c == 36
          if !symbol { value += 0xD800 }
        }
        codePoints.append(value)
      }
      func digit(_ d: Int) -> UInt8 { return d < 26 ? UInt8(ascii: "a") + UInt8(d) : UInt8(ascii: "A") + UInt8(d - 26) }
      func adapt(_ delta: Int, _ points: Int, _ first: Bool) -> Int {
        var delta = first ? delta / damp : delta / 2
        delta += delta / points
        var k = 0
        while delta > ((base - tmin) * tmax) / 2 {
          delta /= base - tmin
          k += base
        }
        return k + (((base - tmin + 1) * delta) / (delta + skew))
      }
      var result: [UInt8] = []
      var n: UInt32 = 128
      var delta = 0
      var bias = 72
      var h = 0
      for c in codePoints where c < 0x80 {
        h += 1
        result.append(UInt8(c))
      }
      let b = h
      if b > 0 { result.append(UInt8(ascii: "_")) }
      while h < codePoints.count {
        var m: UInt32 = 0x10FFFF
        for c in codePoints where c >= n && c < m { m = c }
        let (product, overflow) = Int(m - n).multipliedReportingOverflow(by: h + 1)
        guard !overflow, delta <= Int.max - product else { return nil }
        delta += product
        n = m
        for c in codePoints {
          if c < n { delta += 1 }
          if c == n {
            var q = delta
            var k = base
            while true {
              let t = k <= bias ? tmin : k >= bias + tmax ? tmax : k - bias
              if q < t { break }
              result.append(digit(t + ((q - t) % (base - t))))
              q = (q - t) / (base - t)
              k += base
            }
            result.append(digit(q))
            bias = adapt(delta, h + 1, h == b)
            delta = 0
            h += 1
          }
        }
        delta += 1
        n += 1
      }
      return result
    }
  }
}