@available(SwiftStdlib 6.4, *)
extension _Demangler {
  // The runtime of the writer, which makes a mangled name of what a builder was asked to make.
  //
  // A `WritingBuilder`, which is generated, keeps each call as a node of a tree, with its arguments
  // as `WriterValue`s.  A `TypeWriter` then writes the name that the tree says, with a table
  // that is generated too (`writerTable`): for each production that has a `~>`, the shape of the call
  // that it makes and the tokens that it is made of.  What is written by hand here is what the grammar
  // doesn't say, which the compiler's names show: when a node is a substitution of one that was
  // written before, how substitutions that follow each other are merged, how an identifier is split
  // into words, and what the tokens of numbers look like.


  /// What an argument of a call was, in a form that doesn't depend on the type that the builder
  /// has for it
  indirect enum WriterValue: Equatable, Sendable {
    /// A node of the tree, which is what a method of the builder made
    case value(Int)
    /// The text of an identifier
    case name(String)
    case integer(Int)
    case boolean(Bool)
    /// A case of an enumeration, without values
    case caseName(WriterTag)
    /// A case of an enumeration with values, or a record
    case data(WriterTag, [WriterValue])
    case list([WriterValue])
    case optional(WriterValue?)
  }

  /// A call of a method of the builder
  struct WriterNode: Sendable {
    var method: WriterMethod
    var arguments: [WriterValue]

    /// A call of `method` with the given arguments.
    init(method: WriterMethod, arguments: [WriterValue]) {
      self.method = method
      self.arguments = arguments
    }
  }

  /// What the call that a production makes looks like: `nominal(kind: .structure, parent: $1, name: $2)`
  indirect enum WriterPattern: Sendable {
    /// `$1`
    case operand(Int)
    /// `$1...`
    case items(Int)
    /// `$1?`
    case optional(Int)
    /// A case, a number, a string or a boolean
    case constant(WriterValue)
    /// `method(...)`, which a value of the tree is
    case call(WriterMethod, [WriterPattern])
    /// `.name(...)`, which is data
    case data(WriterTag, [WriterPattern])
    /// `[a, $1...]`
    case list([WriterPattern])
    /// `$s=value`: the value, which a later part can refer to as slot `n`
    case bind(Int, WriterPattern)
  }

  /// What an operand of a production is read as
  enum WriterSource: Sendable {
    case rule(WriterRule)
    case token(WriterToken)
  }

  enum WriterRepetition: Sendable {
    case once
    case optional
    case many
  }

  enum WriterItem: Sendable {
    case literal([UInt8])
    case operand(Int, WriterSource, WriterRepetition)
  }

  /// One of the operands that make up a list, which is what `elements` says
  struct WriterElement: Sendable {
    var operand: Int
    /// `...1`: the items of the operand's list, and not the operand
    var spread: Bool
    /// Whether the operand can match more than once
    var repeated: Bool
    /// Whether the operand's rule makes lists, so that its value is the list that is left
    var listRule: Bool

    /// An element with the given operand and flags.
    init(operand: Int, spread: Bool, repeated: Bool, listRule: Bool) {
      self.operand = operand
      self.spread = spread
      self.repeated = repeated
      self.listRule = listRule
    }
  }

  enum WriterBuild: Sendable {
    /// `elements ...`: the value is a list that is made of the operands
    case elements([WriterElement])
    /// `~> $1`: the value is the operand's
    case pass(Int)
    case pattern(WriterPattern)
    /// No `~>`: a production of tokens that say nothing about the value, such as the `y` of `empty-list`
    case none
  }

  struct WriterProduction: Sendable {
    var rule: WriterRule
    var build: WriterBuild
    var items: [WriterItem]
    /// Whether what it writes is a substitution of what was written before, if it is the same
    var substitutes: Bool
    /// How much it says about the shape of what it matches, so that the more exact one is tried first
    var specificity: Int
    /// With `substitutes $s`, the slot of the value that is the substitution, in place of the production's own
    var substituteSlot: Int?
    /// The method of the call that the production makes, if its value is one, which a value that is made by
    /// another one can't be written by
    var head: WriterMethod?

    /// A production of `rule` with the given build, items and flags.
    init(
      rule: WriterRule, build: WriterBuild, items: [WriterItem], substitutes: Bool, specificity: Int,
      substituteSlot: Int? = nil
    ) {
      self.substituteSlot = substituteSlot
      self.rule = rule
      self.build = build
      self.items = items
      self.substitutes = substitutes
      self.specificity = specificity
      if case .pattern(let pattern) = build { self.head = WriterProduction.headMethod(of: pattern) }
    }

    /// The method that a pattern is a call of, or of the call that it binds.
    private static func headMethod(of pattern: WriterPattern) -> WriterMethod? {
      switch pattern {
        case .call(let method, _): return method
        case .bind(_, let inner): return headMethod(of: inner)
        default: return nil
      }
    }
  }

  /// What the operands and the slots of a production are bound to, by their numbers: operands are 1 to 9 and
  /// slots are 100 to 105.  It keeps them in the place that it has, and doesn't allocate.
  struct Bindings {
    private var storage = InlineArray<16, WriterValue?>(repeating: nil)
    /// Which places have a value
    private var present: UInt32 = 0

    /// Where a number is kept
    private static func place(_ slot: Int) -> Int {
      let place = slot >= 100 ? 10 + slot - 100 : slot
      precondition(place >= 0 && place < 16 && (slot < 100 ? slot < 10 : true), "a number of an operand or a slot that has no place")
      return place
    }

    /// What a number is bound to, if anything.
    subscript(slot: Int) -> WriterValue? {
      get {
        let place = Bindings.place(slot)
        return present & (1 << UInt32(place)) != 0 ? storage[place] : nil
      }
      set {
        let place = Bindings.place(slot)
        if let newValue {
          storage[place] = newValue
          present |= 1 << UInt32(place)
        } else {
          present &= ~(1 << UInt32(place))
        }
      }
    }

    /// Forgets what everything is bound to.
    mutating func reset() { present = 0 }
  }

  struct WriterTable: Sendable {
    /// The productions of each rule, in the order that they are tried
    var productions: [[WriterProduction]]
    /// The rules that only have constants, such as the kinds of known types
    var enumerations: Set<WriterRule>
    /// What methods of the builder the value of each rule can be made by, through the productions
    /// that pass a value on
    var producers: [Set<WriterMethod>]
    /// The name of each known type of the standard library, and its case
    var standardTypes: [String: WriterTag]
    /// The same for the second set of known types, which `knownType(.second(...))` makes
    var secondStandardTypes: [String: WriterTag]
    /// The `head` of each production of each rule, kept apart so that a production that can't write a value is
    /// passed over without copying it
    var heads: [[WriterMethod?]]

    /// A table made of the given productions, producers and known types.
    init(
      productions: [[WriterProduction]], enumerations: Set<WriterRule>,
      producers: [Set<WriterMethod>], standardTypes: [String: WriterTag],
      secondStandardTypes: [String: WriterTag]
    ) {
      self.productions = productions
      self.enumerations = enumerations
      self.producers = producers
      self.standardTypes = standardTypes
      self.secondStandardTypes = secondStandardTypes
      self.heads = productions.map { $0.map { $0.head } }
    }
  }

  /// Writes a name from a tree
  struct TypeWriter {
    var nodes: [WriterNode]
    let table: WriterTable
    internal(set) var out: [UInt8] = []
    /// Whether something was met that can't be written yet
    internal(set) var failed = false
    internal(set) var problem = ""

    /// What was written that a later write can be a substitution of, in the order that they were
    var substitutions: [Substituted] = []
    /// The hash of each node, which is 0 for one that hasn't one yet
    var nodeHashes: [UInt64] = []
    var words: [(start: Int, length: Int)] = []
    // The merging of substitutions that follow each other
    var lastSubstPosition = 0
    var lastSubstSize = 0
    var lastNumSubsts = 0
    var lastIsStandard = false

    /// A writer for the tree `nodes`, using `table`.
    init(nodes: [WriterNode], table: WriterTable) {
      self.nodes = nodes
      self.table = table
      out.reserveCapacity(128)
      substitutions.reserveCapacity(16)
      words.reserveCapacity(8)
      nodeHashes = Array(repeating: 0, count: nodes.count + 4)
    }

    /// The name that the node says, as a type
    mutating func write(_ root: Int, as rule: WriterRule = .type) -> [UInt8]? {
      serialize(.value(root), as: .rule(rule))
      return failed ? nil : out
    }

    /// Records that writing failed, and keeps the message of the first failure.
    mutating func fail(_ message: String) {
      if !failed { problem = message }
      failed = true
    }

    // MARK: Keys

    /// A value that was written, with its hash, which is what a later one is compared with
    struct Substituted {
      var hash: UInt64
      var value: WriterValue
      /// Whether it is the text of an identifier, which is not the same as a name in a node
      var isIdentifier: Bool
    }

    /// A hash of a value that is the same for values that are the same, which are what `same` says.
    private mutating func hash(_ value: WriterValue) -> UInt64 {
      func mix(_ h: UInt64, _ x: UInt64) -> UInt64 {
        return (h ^ x) &* 0x0000_0100_0000_01B3 &+ (h >> 29)
      }
      switch value {
        case .value(let index):
          if index < nodeHashes.count, nodeHashes[index] != 0 { return nodeHashes[index] }
          let node = nodes[index]
          var h = mix(0xCBF2_9CE4_8422_2325, UInt64(node.method.rawValue))
          for argument in node.arguments { h = mix(h, hash(argument)) }
          h |= 1
          if nodeHashes.count <= index { nodeHashes += Array(repeating: 0, count: nodes.count - nodeHashes.count + 1) }
          nodeHashes[index] = h
          return h
        case .name(let name):
          var h: UInt64 = 0x11
          for byte in name.utf8 { h = mix(h, UInt64(byte)) }
          return h
        case .integer(let number): return mix(0x22, UInt64(bitPattern: Int64(number)))
        case .boolean(let flag): return flag ? 0x33 : 0x34
        case .caseName(let tag): return mix(0x44, UInt64(tag.rawValue))
        case .data(let tag, let values):
          var h = mix(0x55, UInt64(tag.rawValue))
          for element in values { h = mix(h, hash(element)) }
          return h
        case .list(let values):
          var h: UInt64 = 0x66
          for element in values { h = mix(h, hash(element)) }
          return h
        case .optional(let wrapped):
          return wrapped.map { mix(0x77, hash($0)) } ?? 0x78
      }
    }

    /// Whether two values say the same, which is that their nodes have the same method and the same arguments
    /// all the way down, and not that they are the same node.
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

    /// A value that a later write can be a substitution of
    mutating func substituted(_ value: WriterValue, isIdentifier: Bool = false) -> Substituted {
      return Substituted(hash: hash(value), value: value, isIdentifier: isIdentifier)
    }

    /// What a value is, for finding that it was written before
    func key(_ value: WriterValue) -> String {
      switch value {
        case .value(let index):
          let node = nodes[index]
          return String(node.method.rawValue) + "(" + node.arguments.map(key).joined(separator: ",") + ")"
        case .name(let name): return "\"" + name + "\""
        case .integer(let number): return "#\(number)"
        case .boolean(let flag): return flag ? "true" : "false"
        case .caseName(let name): return "." + String(name.rawValue)
        case .data(let name, let values): return "." + String(name.rawValue) + "(" + values.map(key).joined(separator: ",") + ")"
        case .list(let values): return "[" + values.map(key).joined(separator: ",") + "]"
        case .optional(let wrapped): return wrapped.map { "?" + key($0) } ?? "nil"
      }
    }

    // MARK: Matching

    /// Whether a value has the shape of a pattern, and if so, records in `bound` what each operand and slot is.
    private func matches(
      _ pattern: WriterPattern, _ value: WriterValue, _ bound: inout Bindings
    ) -> Bool {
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
          return constant == value
        case .call(let method, let arguments):
          guard case .value(let index) = value else { return false }
          var given = nodes[index].arguments
          if nodes[index].method != method {
            // A type of the standard library is the known type that it is, however it was made
            guard method == .knownType, let arguments = standardArguments(index) else { return false }
            given = arguments
          }
          // A generic parameter is one argument, which has a depth and an index, and `x` is the grammar's
          // way of saying 0 and 0
          if arguments.count == 2, given.count == 1, case .data(.genericParamIndex, let parts) = given[0] {
            given = parts
          }
          guard given.count == arguments.count else { return false }
          for (pattern, argument) in zip(arguments, given) {
            if !matches(pattern, argument, &bound) { return false }
          }
          return true
        case .data(let name, let arguments):
          guard case .data(let other, let values) = value, other == name, values.count == arguments.count else {
            return false
          }
          for (pattern, argument) in zip(arguments, values) {
            if !matches(pattern, argument, &bound) { return false }
          }
          return true
        case .bind(let slot, let inner):
          guard matches(inner, value, &bound) else { return false }
          bound[slot] = value
          return true
        case .list(let patterns):
          guard case .list(let values) = value else { return false }
          // `$1...` takes what is left
          if case .items(let n)? = patterns.last {
            guard values.count >= patterns.count - 1 else { return false }
            for (pattern, argument) in zip(patterns.dropLast(), values) {
              if !matches(pattern, argument, &bound) { return false }
            }
            bound[n] = .list(Array(values.dropFirst(patterns.count - 1)))
            return true
          }
          guard values.count == patterns.count else { return false }
          for (pattern, argument) in zip(patterns, values) {
            if !matches(pattern, argument, &bound) { return false }
          }
          return true
      }
    }

    /// Whether a rule can read a value, for as far as what the value is can say.
    func canReadRule(_ value: WriterValue, _ rule: WriterRule) -> Bool {
      return canRead(value, as: .rule(rule))
    }

    /// The arguments that a node has for a pattern that is a call of a method with `patternCount` arguments,
    /// or nil if the node isn't a call of the method: a type of the standard library is a call of `knownType`,
    /// and a generic parameter with one argument that has a depth and an index is two to a pattern of two.
    func callArguments(_ index: Int, _ method: WriterMethod, _ patternCount: Int) -> [WriterValue]? {
      var given = nodes[index].arguments
      if nodes[index].method != method {
        guard method == .knownType, let arguments = standardArguments(index) else { return nil }
        given = arguments
      }
      if patternCount == 2, given.count == 1, case .data(.genericParamIndex, let parts) = given[0] { given = parts }
      return given
    }

    /// Whether a rule can read a value, for as far as what the value is can say
    func canRead(_ value: WriterValue, as source: WriterSource) -> Bool {
      switch source {
        case .token(let token):
          return tokenCanWrite(token, value)
        case .rule(let rule):
          if case .data(.spread, _) = value { return true }
          if rule == .identifier {
            if case .name = value { return true }
            return false
          }
          if case .value(let index) = value, let can = canProduce(rule, nodes[index].method) { return can }
          if table.enumerations.contains(rule) || !isValue(value) {
            var method: WriterMethod? = nil
            if case .value(let index) = value { method = nodes[index].method }
            let heads = table.heads[rule.rawValue]
            var bound = Bindings()
            for index in heads.indices {
              // A known type can be what a node of the standard library is
              if let head = heads[index], let method, head != method, head != .knownType { continue }
              bound.reset()
              switch table.productions[rule.rawValue][index].build {
                case .pattern(let pattern): if matches(pattern, value, &bound) { return true }
                case .elements(let elements): if matchElements(elements, value) != nil { return true }
                default: break
              }
            }
            return false
          }
          return false
      }
    }

    /// Whether a value is a node of the tree.
    func isValue(_ value: WriterValue) -> Bool {
      if case .value = value { return true }
      return false
    }

    /// What an `elements` production's operands are if the value is the list that it makes
    private func matchElements(_ elements: [WriterElement], _ value: WriterValue) -> Bindings? {
      guard case .list(let values) = value else { return nil }
      var bound = Bindings()
      var index = 0
      for element in elements {
        if element.spread {
          if element.listRule {
            bound[element.operand] = .list(Array(values[index...]))
          } else {
            // A single type stands for its own list: if there is one, it is the one, and if there are
            // more, they are the elements of a tuple
            guard index < values.count else { return nil }
            bound[element.operand] = .data(.spread, [.list(Array(values[index...]))])
          }
          index = values.count
        } else if element.repeated {
          bound[element.operand] = .list(Array(values[index...]))
          index = values.count
        } else {
          guard index < values.count else { return nil }
          bound[element.operand] = values[index]
          index += 1
        }
      }
      return index == values.count ? bound : nil
    }

    /// The production of a rule that a value is written by, and what its operands are
    private func choose(_ value: WriterValue, as rule: WriterRule) -> (WriterProduction, Bindings)? {
      // A production that makes a call of one method can't write a node that another method made
      var method: WriterMethod? = nil
      if case .value(let index) = value { method = nodes[index].method }
      var bound = Bindings()
      let heads = table.heads[rule.rawValue]
      for index in heads.indices {
        if let head = heads[index], let method, head != method { continue }
        let production = table.productions[rule.rawValue][index]
        bound.reset()
        switch production.build {
          case .pass(let n):
            // The operand is the value
            var source: WriterSource? = nil
            for item in production.items {
              if case .operand(n, let found, _) = item { source = found; break }
            }
            guard let source, canRead(value, as: source) else { continue }
            bound[n] = value
            return (production, bound)
          case .none:
            continue
          case .elements(let elements):
            guard let found = matchElements(elements, value) else { continue }
            bound = found
            var readable = true
            for item in production.items {
              guard case .operand(let n, let source, let repetition) = item, let operand = bound[n] else { continue }
              if repetition == .many { continue }
              if case .data(.spread, _) = operand { continue }
              if !canRead(operand, as: source) { readable = false; break }
            }
            if readable { return (production, bound) }
          case .pattern(let pattern):
            guard matches(pattern, value, &bound) else { continue }
            // What each operand is has to be what its rule reads, which is how `Swift` is a known module
            // and any other name is not
            var readable = true
            for item in production.items {
              guard case .operand(let n, let source, let repetition) = item, let operand = bound[n] else { continue }
              if repetition == .many { continue }
              if !canRead(operand, as: source) { readable = false; break }
            }
            if readable { return (production, bound) }
        }
      }
      return nil
    }

    // MARK: Writing

    /// Writes a value as a rule or a token, by choosing the production that writes it.
    /// A value that stands for several items is written as one, or as a tuple.  Fails if nothing writes it.
    mutating func serialize(_ value: WriterValue, as source: WriterSource) {
      if failed { return }
      switch source {
        case .token(let token):
          writeToken(token, value)
        case .rule(let rule):
          if case .data(.spread, let parts) = value, case .list(let items)? = parts.first {
            // One item is itself, and more are the elements of a tuple.  An item that is a type that is a tuple,
            // without anything about the parameter written on it, would be read as the elements of the tuple,
            // so it is the element of a tuple of one
            if items.count == 1, !needsTuple(items[0]) {
              serialize(items[0], as: source)
            } else {
              nodes.append(WriterNode(method: .tuple, arguments: [.list(items)]))
              var tuple = WriterValue.value(nodes.count - 1)
              // The operand is one of the items, which has the type and nothing said about it
              if case .data(let name, let fields)? = items.first {
                tuple = .data(name, [tuple] + Array(repeating: .optional(nil), count: fields.count - 1))
              }
              serialize(tuple, as: source)
            }
            return
          }
          if rule == .identifier {
            guard case .name(let name) = value else { fail("an identifier that isn't a name"); return }
            writeIdentifierWithSubstitution(name)
            return
          }
          var value = value
          if case .value(let index) = value {
            if nodes[index].method == .nestedBoundGeneric, rule == .type || rule == .anyGenericType {
              writeNestedBoundGeneric(index)
              return
            }
            if let standard = standardForm(index) { value = standard }
          }
          if fastWrite(value, rule) { return }
          guard let (production, bound) = choose(value, as: rule) else {
            fail("nothing writes \(key(value)) as \(rule)")
            return
          }
          write(production, bound, value)
      }
    }

    /// A single parameter that has to be written as the element of a tuple, because it has a label or
    /// is variadic, or is only a type that is a tuple
    private func needsTuple(_ value: WriterValue) -> Bool {
      guard case .data(.parameter, let fields) = value, case .value(let index)? = fields.first else { return false }
      // The label and whether it is variadic are the last two fields
      if fields.count >= 2, fields[fields.count - 1] != .optional(nil) || fields[fields.count - 2] != .optional(nil) {
        return true
      }
      return nodes[index].method == .tuple && fields.dropFirst().allSatisfy { $0 == .optional(nil) }
    }

    /// A type in a type that has arguments too: the arguments of each of the types that it is in, from the
    /// outermost, which is read by hand and not by a production, after one `y`, with `_` between them
    private mutating func writeNestedBoundGeneric(_ index: Int) {
      let node = nodes[index]
      guard node.arguments.count == 2, case .value = node.arguments[0],
        case .data(.genericArguments, let parts) = node.arguments[1], parts.count == 3,
        case .list(let arguments) = parts[0], case .list(let levels) = parts[1],
        case .list(let conformances) = parts[2], conformances.isEmpty
      else { fail("a nested generic type that has a form that isn't written"); return }
      let k = substituted(.value(index))
      if trySubstitution(k) { return }
      serialize(node.arguments[0], as: .rule(.type))
      out.append(UInt8(ascii: "y"))
      var next = 0
      for (position, level) in levels.enumerated() {
        guard case .integer(let count) = level, next + count <= arguments.count else { fail("a level of generic arguments"); return }
        if position > 0 { out.append(UInt8(ascii: "_")) }
        for argument in arguments[next..<next + count] { serialize(argument, as: .rule(.type)) }
        next += count
      }
      out.append(UInt8(ascii: "G"))
      substitutions.append(k)
    }

    /// What `knownType` is given for a type or a protocol of the standard library: the case of the
    /// known type, or of the second set
    func standardArguments(_ index: Int) -> [WriterValue]? {
      let node = nodes[index]
      let parent: Int
      let declaration: WriterValue
      switch node.method {
        case .nominal:
          guard node.arguments.count == 3, case .value(let found) = node.arguments[1] else { return nil }
          parent = found
          declaration = node.arguments[2]
        case .protocol, .protocolType:
          guard node.arguments.count == 2, case .value(let found) = node.arguments[0] else { return nil }
          parent = found
          declaration = node.arguments[1]
        default:
          return nil
      }
      guard nodes[parent].method == .module, nodes[parent].arguments == [.name("Swift")],
        case .data(.plain, let names) = declaration, case .name(let name)? = names.first
      else { return nil }
      if let tag = table.standardTypes[name] { return [.caseName(tag)] }
      if let tag = table.secondStandardTypes[name] { return [.data(.second, [.caseName(tag)])] }
      return nil
    }

    /// A type of the standard library, as the known type that it is
    private mutating func standardForm(_ index: Int) -> WriterValue? {
      guard let arguments = standardArguments(index) else { return nil }
      nodes.append(WriterNode(method: .knownType, arguments: arguments))
      return .value(nodes.count - 1)
    }

    /// Writes the items of a production for the operands that were found, using a substitution
    /// instead if the value was written before, and records the value as one that can be substituted.
    private mutating func write(
      _ production: WriterProduction, _ bound: Bindings, _ value: WriterValue
    ) {
      var entry: Substituted? = nil
      if production.substitutes, isValue(value) {
        let k = substituted(value)
        if trySubstitution(k) { return }
        entry = k
      }
      if production.rule == .standardSubstitutions {
        writeStandardSubstitution(production, bound)
      } else {
        for item in production.items {
          switch item {
            case .literal(let bytes):
              out += bytes
            case .operand(let n, let source, let repetition):
              guard let operand = bound[n] else {
                // An operand that the call doesn't use is tokens that say nothing about the value
                if repetition == .once, case .rule(let rule) = source { writeStructure(rule) }
                else if repetition == .once { fail("an operand that isn't there") }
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
      if let entry { substitutions.append(entry) }
      if let slot = production.substituteSlot, let captured = bound[slot] { substitutions.append(substituted(captured)) }
    }

    /// What a rule writes if its production has no `~>`: the tokens that it is made of
    mutating func writeStructure(_ rule: WriterRule) {
      for production in table.productions[rule.rawValue] {
        switch production.build {
          case .none: break
          case .elements(let elements) where elements.isEmpty: break
          default: continue
        }
        for item in production.items {
          switch item {
            case .literal(let bytes): out += bytes
            case .operand(_, let source, _):
              if case .rule(let inner) = source { writeStructure(inner) } else { fail("a token that has no value") }
          }
        }
        return
      }
      fail("nothing writes the structure of \(rule)")
    }

    /// `S` and the letter of a known type, which is merged with the substitutions that are next to it
    private mutating func writeStandardSubstitution(_ production: WriterProduction, _ bound: Bindings) {
      // What is written is held back until it is known to be one letter, which is merged
      var start = out.count
      var length = 0
      for item in production.items {
        guard case .operand(let n, let source, _) = item, let operand = bound[n] else { continue }
        start = out.count
        serialize(operand, as: source)
        length = out.count - start
        if length == 1 { break }
        // More than a letter is written as it is, after `S`
        let text = Array(out[start...])
        out.removeSubrange(start...)
        out.append(UInt8(ascii: "S"))
        out += text
        return
      }
      guard length == 1 else {
        out.append(UInt8(ascii: "S"))
        return
      }
      let letter = out[start]
      out.removeLast()
      if !tryMerge(letter, standard: true) {
        out.append(UInt8(ascii: "S"))
        out.append(letter)
      }
    }

    // MARK: Tokens

    /// Whether a token can write a value, by what kind of value it is.
    func tokenCanWrite(_ token: WriterToken, _ value: WriterValue) -> Bool {
      switch token {
        case .natural, .naturalZero, .indexValue, .indexNumber, .index, .conformanceIndex, .inverseKind:
          if case .integer = value { return true }
          return false
        case .genericParamIndex:
          if case .data(.genericParamIndex, _) = value { return true }
          return false
        case .genericParamCounts:
          if case .list = value { return true }
          return false
        default:
          return false
      }
    }

    /// Writes the text of a token for a value: a number, an index, a generic parameter or its counts.
    /// Fails for a token or value that isn't handled.
    private mutating func writeToken(_ token: WriterToken, _ value: WriterValue) {
      switch (token, value) {
        case (.natural, .integer(let n)), (.naturalZero, .integer(let n)):
          appendNumber(n)
        case (.indexValue, .integer(let n)), (.inverseKind, .integer(let n)):
          // `_` is 0, and a number and `_` is one more than the number
          if n == 0 { out.append(UInt8(ascii: "_")) } else { appendNumber(n - 1); out.append(UInt8(ascii: "_")) }
        case (.indexNumber, .integer(let n)):
          if n <= 1 { out.append(UInt8(ascii: "_")) } else { appendNumber(n - 2); out.append(UInt8(ascii: "_")) }
        case (.genericParamIndex, .data(.genericParamIndex, let parts)):
          guard case .integer(let depth) = parts[0], case .integer(let index) = parts[1] else { fail("a generic parameter"); return }
          // The `q` or the other letter is in front of it, in the production.  A depth of -1 is the `Self`
          // of a constrained existential, which the runtime makes, and which is not the parameter 0 0
          if depth == -1 {
            out.append(UInt8(ascii: "s"))
          } else if depth != 0 {
            out.append(UInt8(ascii: "d"))
            mangleIndex(depth - 1)
            mangleIndex(index)
          } else if index != 0 {
            mangleIndex(index - 1)
          } else {
            out.append(UInt8(ascii: "z"))
          }
        case (.genericParamCounts, .list(let counts)):
          // One parameter at the first depth is `l`, and otherwise `r`, how many there are at each depth, and `l`
          if counts == [.integer(1)] {
            out.append(UInt8(ascii: "l"))
          } else {
            out.append(UInt8(ascii: "r"))
            for count in counts {
              guard case .integer(let n) = count else { fail("a count of generic parameters"); return }
              if n > 0 { mangleIndex(n - 1) } else { out.append(UInt8(ascii: "z")) }
            }
            out.append(UInt8(ascii: "l"))
          }
        default:
          fail("the token \(token) isn't written yet")
      }
    }

    // MARK: Substitutions

    /// Whether the byte is an ASCII decimal digit.
    private func isDigit(_ c: UInt8) -> Bool { return c >= 48 && c <= 57 }

    /// Writes an index: `_` for 0, and otherwise the number that is one less, and `_`.
    private mutating func mangleIndex(_ value: Int) {
      if value == 0 { out.append(UInt8(ascii: "_")) } else { appendNumber(value - 1); out.append(UInt8(ascii: "_")) }
    }

    /// Writes a substitution letter as part of the run of substitutions that came just before, if the letter
    /// can be merged with it: the same letter again gets a count, and another letter makes a word of the run.
    /// Returns false, and starts a new run, if it can't, in which case the caller writes the letter.
    private mutating func tryMerge(_ subst: UInt8, standard: Bool) -> Bool {
      if lastNumSubsts > 0, lastNumSubsts < 2048, out.count == lastSubstPosition + lastSubstSize,
        lastIsStandard == standard
      {
        // The letter of the last one is the byte after any digits of its count
        var letterAt = out.count - lastSubstSize
        while letterAt < out.count && isDigit(out[letterAt]) { letterAt += 1 }
        let lastLetters = out.count - letterAt
        let lastSubst = lastLetters == 1 ? out[letterAt] : 0
        if !(lastLetters == 1 && lastSubst == subst) && !standard {
          // Another substitution of the same kind: AB is AbC
          lastSubstPosition = out.count
          lastNumSubsts = 1
          let last = out.removeLast()
          out.append(last - UInt8(ascii: "A") + UInt8(ascii: "a"))
          out.append(subst)
          lastSubstSize = 1
          return true
        }
        if lastLetters == 1 && lastSubst == subst {
          // The same one again: AB is A2B
          lastNumSubsts += 1
          out.removeSubrange(lastSubstPosition...)
          appendNumber(lastNumSubsts)
          out.append(subst)
          lastSubstSize = out.count - lastSubstPosition
          return true
        }
      }
      lastSubstPosition = out.count + 1
      lastSubstSize = 1
      lastNumSubsts = 1
      lastIsStandard = standard
      return false
    }

    /// Writes a reference to an earlier substitution with this key, and returns true, or returns false if there isn't one.
    mutating func trySubstitution(_ key: Substituted) -> Bool {
      var found: Int? = nil
      for (position, entry) in substitutions.enumerated()
      where entry.hash == key.hash && entry.isIdentifier == key.isIdentifier && same(entry.value, key.value) {
        found = position
        break
      }
      guard let index = found else { return false }
      if index >= 26 {
        out.append(UInt8(ascii: "A"))
        mangleIndex(index - 26)
        return true
      }
      let letter = UInt8(ascii: "A") + UInt8(index)
      if !tryMerge(letter, standard: false) {
        out.append(UInt8(ascii: "A"))
        out.append(letter)
      }
      return true
    }

    // MARK: Identifiers

    /// Whether a byte can start a word of an identifier: not a digit, `_` or NUL.
    private func isWordStart(_ c: UInt8) -> Bool { return !isDigit(c) && c != UInt8(ascii: "_") && c != 0 }
    /// Whether the byte is an ASCII capital letter.
    private func isUpper(_ c: UInt8) -> Bool { return c >= 65 && c <= 90 }
    /// Whether a word ends before `c`, which is `_`, NUL, or a capital after a byte that isn't one.
    private func isWordEnd(_ c: UInt8, _ previous: UInt8) -> Bool {
      if c == UInt8(ascii: "_") || c == 0 { return true }
      return !isUpper(previous) && isUpper(c)
    }

    /// Writes an identifier, or a reference to it if it was written before, and records it for later.
    private mutating func writeIdentifierWithSubstitution(_ string: String) {
      let k = substituted(.name(string), isIdentifier: true)
      if trySubstitution(k) { return }
      writeIdentifier(string)
      substitutions.append(k)
    }

    /// Swift's punycode (RFC 3492 with `_` for the delimiter, `a`...`z` and `A`...`J` for digits) of an
    /// identifier, in which the ASCII characters that aren't in a symbol are mapped to 0xD800 and up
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
      /// The letter for a digit of 0 to 35: `a` to `z`, then `A` to `J`.
      func digit(_ d: Int) -> UInt8 { return d < 26 ? UInt8(ascii: "a") + UInt8(d) : UInt8(ascii: "A") + UInt8(d - 26) }
      /// Adjusts the bias after a number is encoded, as RFC 3492 section 6.1 says.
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

    /// Writes the digits of a non-negative number.
    private mutating func appendNumber(_ number: Int) {
      if number >= 10 { appendNumber(number / 10) }
      out.append(UInt8(ascii: "0") + UInt8(truncatingIfNeeded: number % 10))
    }

    /// Writes an identifier: its length and bytes, with a word that was seen before replaced by a letter.
    /// One that has characters that aren't ASCII is written as `00`, the length, and the Punycode.
    private mutating func writeIdentifier(_ string: String) {
      var copy = string
      let wasWritten = copy.withUTF8 { (ident) -> Bool in
        if ident.contains(where: { $0 >= 0x80 }) { return false }
        writeAsciiIdentifier(ident)
        return true
      }
      if wasWritten { return }
      // `00`, the length of the punycode, and the punycode, which has no words substituted in it
      guard let punycode = encodePunycode(string) else { fail("an identifier that can't be punycode"); return }
      out.append(UInt8(ascii: "0"))
      out.append(UInt8(ascii: "0"))
      appendNumber(punycode.count)
      if let first = punycode.first, isDigit(first) || first == UInt8(ascii: "_") { out.append(UInt8(ascii: "_")) }
      out += punycode
    }

    /// Writes the bytes of an identifier that is ASCII, with the words that were seen before replaced.
    private mutating func writeAsciiIdentifier(_ ident: UnsafeBufferPointer<UInt8>) {
      var wordsInBuffer = words.count
      var replacements: [(position: Int, index: Int)] = []
      let notInside = Int.max
      var wordStart = notInside
      var position = 0
      while position <= ident.count {
        let ch: UInt8 = position < ident.count ? ident[position] : 0
        if wordStart != notInside && isWordEnd(ch, ident[position - 1]) {
          let length = position - wordStart
          let word = ident[wordStart..<position]
          var index = -1
          for i in 0..<wordsInBuffer {
            let w = words[i]
            if w.length == length && out[w.start..<w.start + w.length].elementsEqual(word) { index = i; break }
          }
          if index < 0 {
            for i in wordsInBuffer..<words.count {
              let w = words[i]
              if w.length == length && ident[w.start..<w.start + w.length].elementsEqual(word) { index = i; break }
            }
          }
          if index >= 0 {
            replacements.append((wordStart, index))
          } else if length >= 2 && words.count < 26 {
            words.append((wordStart, length))
          }
          wordStart = notInside
        }
        if wordStart == notInside && isWordStart(ch) { wordStart = position }
        position += 1
      }
      if !replacements.isEmpty { out.append(UInt8(ascii: "0")) }
      var at = 0
      replacements.append((ident.count, -1))
      for (n, replacement) in replacements.enumerated() {
        if at < replacement.position {
          appendNumber(replacement.position - at)
          var first = true
          repeat {
            if wordsInBuffer < words.count && words[wordsInBuffer].start == at {
              words[wordsInBuffer].start = out.count
              wordsInBuffer += 1
            }
            out.append(first && isDigit(ident[at]) ? UInt8(ascii: "X") : ident[at])
            at += 1
            first = false
          } while at < replacement.position
        }
        if replacement.index >= 0 {
          at += words[replacement.index].length
          if n < replacements.count - 2 {
            out.append(UInt8(replacement.index) + UInt8(ascii: "a"))
          } else {
            out.append(UInt8(replacement.index) + UInt8(ascii: "A"))
            if at == ident.count { out.append(UInt8(ascii: "0")) }
          }
        }
      }
    }
  }
}