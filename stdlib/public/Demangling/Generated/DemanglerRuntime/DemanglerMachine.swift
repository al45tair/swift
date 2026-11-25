@available(SwiftStdlib 6.4, *)
extension _Demangler {
  /// The part of a stack-machine demangler that is the same however it is made from the grammar, and
  /// what it makes: text, or values that a builder makes.  The rest is code that `demangle-gen` writes,
  /// in the module that uses this, which reads a name by calling what is here.
  ///
  /// Text isn't copied while a name is read.  A piece of text is a node: some bytes of the name, a
  /// literal, or a list of other nodes, so a template that puts operands together only adds a node,
  /// and the bytes are made once, at the end.  Nothing is allocated: the stack, the substitution
  /// table, the lists and the nodes are fixed-size arrays that the caller gives it.
  ///
  /// `Context` is what the mode needs besides this: nothing for the demangler that makes text, and
  /// a builder, and where its values are kept, for the one that makes values.  It is the last
  /// of the stored properties, so that where the others are doesn't depend on it.
  /// What `{% if ?name %}` in a template asks, and which of `full:` and `simplified:` it prints.
  /// They are what `swift-demangle` and the runtime's demangler call their options, and the
  /// defaults are those of the compiler's `DemangleOptions`.
  struct MachineOptions: Sendable {
    /// Print the `simplified:` template of a production that has one, and not the `full:` one
    var simplified = false
    /// `?retroactive`: say which conformances of a generic type are retroactive
    var retroactive = false
    /// `?sugar`: write `Optional<X>` as `X?`, `Array<X>` as `[X]`, and so on
    var sugar = false
    /// `?stdlib-module`: write the module of what is in the standard library
    var stdlibModule = true
    /// `?objc-module`: write the module of what is imported from Objective-C
    var objcModule = true
    /// `?debugger-module`: write the module that the debugger makes for an expression
    var debuggerModule = true
    /// `?local-name-contexts`: write the context of a name that is local
    var localNameContexts = true
    /// `?closure-signature`: write the type of a closure
    var closureSignature = true
    /// `?module-names`: write the module that something is in
    var moduleNames = true
    /// `?qualify`: write the context that something is in, which is the type or the function that it is in, and its module
    var qualify = true
    /// `?private-discriminators`: write the discriminator of a name that is private
    var privateDiscriminators = true

    /// Makes options from the given settings.
    init(
      simplified: Bool = false, retroactive: Bool = false, sugar: Bool = false,
      stdlibModule: Bool = true, objcModule: Bool = true, debuggerModule: Bool = true,
      localNameContexts: Bool = true, closureSignature: Bool = true, moduleNames: Bool = true,
      qualify: Bool = true, privateDiscriminators: Bool = true
    ) {
      self.simplified = simplified
      self.retroactive = retroactive
      self.sugar = sugar
      self.stdlibModule = stdlibModule
      self.objcModule = objcModule
      self.debuggerModule = debuggerModule
      self.localNameContexts = localNameContexts
      self.closureSignature = closureSignature
      self.moduleNames = moduleNames
      self.qualify = qualify
      self.privateDiscriminators = privateDiscriminators
    }
  }

  @safe struct Machine<Context>: ~Copyable, ~Escapable {
    let input: Span<UInt8>
    /// The start of `input`, for the names that are made of bytes of it
    let inputBase: UnsafePointer<UInt8>?
    let simplified: Bool
    // What `?name` in a template asks
    let option_retroactive: Bool
    let option_sugar: Bool
    let option_stdlib_module: Bool
    let option_objc_module: Bool
    let option_debugger_module: Bool
    let option_local_name_contexts: Bool
    let option_closure_signature: Bool
    let option_module_names: Bool
    let option_qualify: Bool
    let option_private_discriminators: Bool
    /// The module that is not written as what an entity is in: what `{% if 1 == ?hiding-module %}`
    /// compares with, and which is never equal to anything if it is empty
    let option_hiding_module: Span<UInt8>
    var position = 0
    /// Where the input ends for what is being read, which is before the end of `input` while a name
    /// that is inside another is read
    var inputEnd = 0
    /// The first entry of `table` that the name being read can use
    var tableBase = 0
    /// How many names are being read inside one another
    var nestingLevel = 0
    /// The number of bytes of the input that are read
    @_transparent var inputCount: Int { return inputEnd }
    var stack: MutableSpan<Entry>
    var depth = 0
    var table: MutableSpan<Entry>
    var tableCount = 0
    var items: MutableSpan<Entry>
    var itemsCount = 0
    /// Somewhere to collect the entries of a repeat while they are popped, because
    /// popping one can make lists in `items`
    var scratch: MutableSpan<Entry>
    var scratchCount = 0
    /// The text that has been made; node 0 is no text
    var nodes: MutableSpan<Node>
    var nodeCount = 1
    /// The numbers of the nodes in each list of nodes
    var kids: MutableSpan<Int32>
    var kidCount = 0
    /// The start and end in the name of each identifier that was read, two
    /// numbers each, which is where the words of later identifiers come from
    var chunks: MutableSpan<Int32>
    var chunkCount = 0
    /// Text that was made while reading, such as the name of a generic parameter
    var bytes: MutableSpan<UInt8>
    var byteCount = 0
    /// The words that have been found so far in the chunks, as a start and an
    /// end, and how many chunks have been looked at for them
    var words: MutableSpan<Int32>
    var wordCount = 0
    var scannedChunks = 0
    /// The number of bytes in the kids of the text that is being made
    var textLength: Int32 = 0
    /// How many of the sequences that can put themselves together again are being put together, and
    /// how many there can be
    var composeDepth = 0
    static var deepest: Int { 128 }
    /// Why the last attempt to apply an operator failed
    var failure: DemangleError? = nil
    /// How many copies the run that was just read stands for
    var runCount = 1
    /// What the mode needs besides this
    var context: Context

    /// Makes a machine that reads `input` and keeps its state in the given arrays.
    @_lifetime(copy input, copy hidingModule, copy stack, copy table, copy items, copy scratch, copy nodes, copy kids, copy chunks, copy words, copy bytes)
    init(
      input: Span<UInt8>,
      stack: consuming MutableSpan<Entry>,
      table: consuming MutableSpan<Entry>,
      items: consuming MutableSpan<Entry>,
      scratch: consuming MutableSpan<Entry>,
      nodes: consuming MutableSpan<Node>,
      kids: consuming MutableSpan<Int32>,
      chunks: consuming MutableSpan<Int32>,
      words: consuming MutableSpan<Int32>,
      bytes: consuming MutableSpan<UInt8>,
      options: MachineOptions,
      hidingModule: Span<UInt8>,
      context: Context
    ) {
      self.input = input
      unsafe self.inputBase = input.withUnsafeBufferPointer { $0.baseAddress }
      self.stack = stack
      self.table = table
      self.items = items
      self.scratch = scratch
      self.nodes = nodes
      self.kids = kids
      self.chunks = chunks
      self.words = words
      self.bytes = bytes
      self.simplified = options.simplified
      self.option_retroactive = options.retroactive
      self.option_sugar = options.sugar
      self.option_stdlib_module = options.stdlibModule
      self.option_objc_module = options.objcModule
      self.option_debugger_module = options.debuggerModule
      self.option_local_name_contexts = options.localNameContexts
      self.option_closure_signature = options.closureSignature
      self.option_module_names = options.moduleNames
      self.option_qualify = options.qualify
      self.option_private_discriminators = options.privateDiscriminators
      self.option_hiding_module = hidingModule
      self.context = context
      self.inputEnd = input.count
      self.nodes[0] = Node.empty
    }

    /// Records where the machine is, to go back to with `restore`.
    func save() -> Saved {
      return Saved(position: position, depth: depth, itemsCount: itemsCount,
                   scratchCount: scratchCount, tableCount: tableCount,
                   nodeCount: nodeCount, kidCount: kidCount, chunkCount: chunkCount,
                   byteCount: byteCount)
    }

    /// Goes back to a recorded place, dropping what was added since, including words found in chunks that are gone.
    mutating func restore(_ saved: Saved) {
      position = saved.position
      depth = saved.depth
      itemsCount = saved.itemsCount
      scratchCount = saved.scratchCount
      tableCount = saved.tableCount
      nodeCount = saved.nodeCount
      kidCount = saved.kidCount
      chunkCount = saved.chunkCount
      byteCount = saved.byteCount
      // Words that were found in chunks that have gone are gone too: a chunk says how many
      // there were when it had been looked at
      if scannedChunks > chunkCount {
        scannedChunks = chunkCount
        wordCount = chunkCount > 0 ? Int(chunks[(chunkCount - 1) * 3 + 2]) : 0
      }
    }

    /// The byte of the input at `i`, which has to be in it.  It is read through a pointer: a
    /// subscript of the span is a call that the compiler sometimes doesn't inline, which costs
    /// a few percent when there is a lot of code in the module.
    @inline(__always)
    func byte(unchecked i: Int) -> UInt8 {
      return unsafe inputBase.unsafelyUnwrapped[i]
    }

    /// Whether the input has `text` at the position.
    @inline(__always)
    func matches(_ text: StaticString) -> Bool {
      let count = text.utf8CodeUnitCount
      guard position + count <= inputCount else { return false }
      // The text is known where this is used, so the loop has few steps and is unrolled; there is
      // no call to anything
      let expected = unsafe text.utf8Start
      var i = 0
      while i < count {
        if unsafe byte(unchecked: position &+ i) != expected[i] { return false }
        i &+= 1
      }
      return true
    }

    /// Skips `text` and returns true if the input has it at the position; otherwise returns false.
    @inline(__always)
    mutating func consume(_ text: StaticString) -> Bool {
      guard matches(text) else { return false }
      position += text.utf8CodeUnitCount
      return true
    }

    /// The text of some bytes of the name
    mutating func inputNode(_ start: Int, _ end: Int) throws(DemangleError) -> Int32 {
      guard end > start else { return 0 }
      guard nodeCount < nodes.count, nodeCount <= Int(Int16.max) else { throw .nodesFull(position: position) }
      let id = nodeCount
      unsafe nodes[unchecked: id] = Node(tag: .input, length: Int32(truncatingIfNeeded: end - start),
                       payload: UInt64(truncatingIfNeeded: start) << 32 | UInt64(truncatingIfNeeded: end))
      nodeCount += 1
      return Int32(truncatingIfNeeded: id)
    }

    /// Starts a text, which is what is appended until `endText`
    @inline(__always)
    mutating func beginText() -> Int {
      textLength = 0
      return kidCount
    }

    /// Adds a node to the text that is being made; throws if there is no room.
    @inline(__always)
    mutating func appendKid(_ node: Int32) throws(DemangleError) {
      guard kidCount < kids.count else { throw .nodesFull(position: position) }
      unsafe kids[unchecked: kidCount] = node
      kidCount += 1
    }

    /// Adds the text of `entry`, if it has any, to the text that is being made.
    @inline(__always)
    mutating func append(_ entry: Entry) throws(DemangleError) {
      if entry.text != 0 {
        try appendKid(entry.text)
        unsafe textLength += nodes[unchecked: Int(entry.text)].length
      }
    }

    /// Adds a literal to the text that is being made; throws if there is no room.
    @inline(__always)
    mutating func append(_ text: StaticString) throws(DemangleError) {
      let count = text.utf8CodeUnitCount
      guard count > 0 else { return }
      guard nodeCount < nodes.count, nodeCount <= Int(Int16.max) else { throw .nodesFull(position: position) }
      let id = nodeCount
      unsafe nodes[unchecked: id] = Node(tag: .literal, length: Int32(truncatingIfNeeded: count),
                       payload: UInt64(UInt(bitPattern: text.utf8Start)))
      nodeCount += 1
      try appendKid(Int32(truncatingIfNeeded: id))
      textLength += Int32(truncatingIfNeeded: count)
    }

    /// The text that was appended since `beginText` returned `mark`
    mutating func endText(_ mark: Int) throws(DemangleError) -> Int32 {
      let count = kidCount - mark
      if count == 0 { return 0 }
      if count == 1 {
        kidCount = mark
        return unsafe kids[unchecked: mark]
      }
      guard nodeCount < nodes.count, nodeCount <= Int(Int16.max) else { throw .nodesFull(position: position) }
      let id = nodeCount
      unsafe nodes[unchecked: id] = Node(tag: .list, length: textLength,
                       payload: UInt64(truncatingIfNeeded: mark) << 32 | UInt64(truncatingIfNeeded: count))
      nodeCount += 1
      return Int32(truncatingIfNeeded: id)
    }

    /// Pushes an entry on the stack; throws if the stack is full.
    @inline(__always)
    mutating func push(_ entry: Entry) throws(DemangleError) {
      guard depth < stack.count else { throw .stackFull(position: position) }
      unsafe stack[unchecked: depth] = entry
      depth += 1
    }

    /// Pushes an entry as many times as a run says; a count that isn't at least
    /// one stands for one
    mutating func push(_ entry: Entry, copies: Int) throws(DemangleError) {
      var remaining = max(1, copies)
      while remaining > 0 {
        try push(entry)
        remaining -= 1
      }
    }

    /// Adds an entry to the table of substitutions.
    mutating func addSubstitution(_ entry: Entry) throws(DemangleError) {
      try appendSubstitution(entry)
    }

    /// A substitution, which a machine that can tell that the entry is a reference to an opaque type, which
    /// is not one, leaves out
    mutating func addSubstitution(_ entry: Entry, unlessOpaqueIndirect indirect: Bool) throws(DemangleError) {
      try appendSubstitution(entry)
    }

    /// Adds an entry to the table of substitutions; throws if the table is full.
    mutating func appendSubstitution(_ entry: Entry) throws(DemangleError) {
      guard tableCount < table.count else { throw .tableFull(position: position) }
      unsafe table[unchecked: tableCount] = entry
      tableCount += 1
    }

    /// Adds an entry to the items, which are where lists are kept; throws if there is no room.
    mutating func appendItem(_ entry: Entry) throws(DemangleError) {
      guard itemsCount < items.count, itemsCount <= Int(UInt16.max) else { throw .listsFull(position: position) }
      unsafe items[unchecked: itemsCount] = entry
      itemsCount += 1
    }

    /// Puts an entry that was popped aside, to be made into a list later
    mutating func collect(_ entry: Entry) throws(DemangleError) {
      guard scratchCount < scratch.count else { throw .listsFull(position: position) }
      unsafe scratch[unchecked: scratchCount] = entry
      scratchCount += 1
    }

    /// Makes a list of what was collected since `base`, in the order that they
    /// were on the stack, which is the opposite of the order they were popped in
    mutating func listOfCollected(from base: Int, into entry: inout Entry) throws(DemangleError) {
      let count = scratchCount - base
      let start = itemsCount
      var i = scratchCount - 1
      while i >= base {
        try appendItem(scratch[i])
        i -= 1
      }
      scratchCount = base
      entry.listStart = start
      entry.listCount = count
    }

    /// How many items an entry's list has, which is none if it has no list
    func listLength(_ entry: Entry) -> Int {
      return entry.listCount >= 0 ? entry.listCount : 0
    }

    /// A length and then that many characters: the characters are the text
    mutating func readToken_IDENTIFIER_PLAIN() throws(DemangleError) -> Entry? {
      let start = position
      // The length, and where the characters start (0 if there isn't a length)
      let (length, first) = input.withUnsafeBufferPointer { (buffer) -> (Int, Int) in
        let count = buffer.count
        var p = start
        guard p < count else { return (0, 0) }
        var digit = unsafe Int(buffer[p]) &- 0x30
        guard digit >= 1 && digit <= 9 else { return (0, 0) }
        var length = 0
        repeat {
          length = length &* 10 &+ digit
          p &+= 1
          if length > count || p >= count { return (0, 0) }
          digit = unsafe Int(buffer[p]) &- 0x30
        } while digit >= 0 && digit <= 9
        // The characters, the first of which can't be a digit
        guard p + length <= count else { return (0, 0) }
        return (length, p)
      }
      guard length > 0 else { return nil }
      // An operator starts like an identifier, and has `o` and a fixity after it,
      // which is rare enough that it is only looked for then
      let end = first + length
      if end + 1 < inputCount, input[end] == UInt8(ascii: "o"),
         input[end + 1] == UInt8(ascii: "p") || input[end + 1] == UInt8(ascii: "P") || input[end + 1] == UInt8(ascii: "i") {
        var i = first
        while i < end, "acdeglmnopqrstxz".utf8.contains(input[i]) { i += 1 }
        if i == end { return nil }
      }
      try addChunk(first, first + length)
      let entry = Entry(kind: .none, text: try inputNode(first, first + length))
      position = first + length
      return entry
    }

    /// Remembers some text of the name that words may be taken from
    mutating func addChunk(_ start: Int, _ end: Int) throws(DemangleError) {
      guard chunkCount * 3 + 2 < chunks.count else { throw .tableFull(position: position) }
      chunks[chunkCount * 3] = Int32(truncatingIfNeeded: start)
      chunks[chunkCount * 3 + 1] = Int32(truncatingIfNeeded: end)
      chunkCount += 1
    }

    /// Finds the words in the chunks that haven't been looked at, until there
    /// is the word with this number, or there are no more.  A word is two
    /// letters or more, and ends at an underscore or the end, or where a capital
    /// follows something that isn't a capital.
    mutating func hasWord(_ index: Int) -> Bool {
      if index < wordCount { return true }
      let text = input
      while wordCount <= index && scannedChunks < chunkCount && wordCount < 26 {
        let start = Int(chunks[scannedChunks * 3])
        let end = Int(chunks[scannedChunks * 3 + 1])
        let chunk = scannedChunks
        scannedChunks += 1
        defer { chunks[chunk * 3 + 2] = Int32(truncatingIfNeeded: wordCount) }
        // The bytes are in the name, between `start` and `end`, which `addChunk` has checked
        text.withUnsafeBufferPointer { buffer in
          let base = unsafe buffer.baseAddress.unsafelyUnwrapped
          var wordStart = -1
          var previous: UInt8 = 0
          var i = start
          while i <= end {
            let c: UInt8 = unsafe i < end ? base[i] : 0
            if wordStart >= 0 {
              // An end is an underscore or the end of the chunk, or a capital after something that isn't
              let capital = c &- 0x41 < 26
              let isEnd = c == 0x5f || c == 0 || (capital && !(previous &- 0x41 < 26))
              if isEnd {
                if i - wordStart >= 2 && wordCount < 26 {
                  words[wordCount * 2] = Int32(truncatingIfNeeded: wordStart)
                  words[wordCount * 2 + 1] = Int32(truncatingIfNeeded: i)
                  wordCount += 1
                }
                wordStart = -1
              }
            }
            if wordStart < 0 && c &- 0x30 >= 10 && c != 0x5f && c != 0 {
              wordStart = i
            }
            previous = c
            i += 1
          }
        }
      }
      return index < wordCount
    }

    /// An identifier that is made of words from earlier identifiers and pieces
    /// of its own: a zero, and then letters that name words (lower case for
    /// more, upper case for the last), each perhaps after some characters with
    /// a length in front, and a zero to end it if it hasn't any characters
    /// after the last letter.
    mutating func readToken_IDENTIFIER_WORDS() throws(DemangleError) -> Entry? {
      var p = position
      guard p < inputCount, input[p] == 0x30 else { return nil }
      p += 1
      // Two zeros is Punycode
      guard p < inputCount, input[p] != 0x30 else { return nil }
      let saved = save()
      let mark = beginText()
      var more = true
      repeat {
        while more, p < inputCount {
          let c = input[p]
          let lower = c >= 0x61 && c <= 0x7a
          guard lower || (c >= 0x41 && c <= 0x5a) else { break }
          p += 1
          let index = Int(lower ? c - 0x61 : c - 0x41)
          if !lower { more = false }
          guard hasWord(index) else { restore(saved); return nil }
          try append(Entry(kind: .none, text: try inputNode(Int(words[index * 2]), Int(words[index * 2 + 1]))))
        }
        if p < inputCount, input[p] == 0x30 {
          p += 1
          break
        }
        // The length, and the characters
        guard p < inputCount, input[p] >= 0x31 && input[p] <= 0x39 else { restore(saved); return nil }
        var length = 0
        while p < inputCount, input[p] >= 0x30 && input[p] <= 0x39 {
          length = length * 10 + Int(input[p] - 0x30)
          p += 1
          if length > inputCount { restore(saved); return nil }
        }
        guard p + length <= inputCount else { restore(saved); return nil }
        try addChunk(p, p + length)
        try append(Entry(kind: .none, text: try inputNode(p, p + length)))
        p += length
      } while more
      let text = try endText(mark)
      guard text != 0 else { restore(saved); return nil }
      position = p
      return Entry(kind: .none, text: text)
    }

    /// The text that was written to `bytes` since `start`
    mutating func generatedNode(from start: Int) throws(DemangleError) -> Int32 {
      guard byteCount > start else { return 0 }
      guard nodeCount < nodes.count, nodeCount <= Int(Int16.max) else { throw .nodesFull(position: position) }
      let id = nodeCount
      unsafe nodes[unchecked: id] = Node(tag: .generated, length: Int32(truncatingIfNeeded: byteCount - start),
                       payload: UInt64(truncatingIfNeeded: start) << 32 | UInt64(truncatingIfNeeded: byteCount))
      nodeCount += 1
      return Int32(truncatingIfNeeded: id)
    }

    /// An index in a name: `_` for 0, or a number and `_` for that number plus 1.
    /// Returns nil, and doesn't move, if there isn't one.
    func index(at p: Int) -> (value: Int, end: Int)? {
      guard p < inputCount else { return nil }
      if input[p] == 0x5f { return (0, p + 1) }
      var q = p
      var number = 0
      while q < inputCount, input[q] >= 0x30 && input[q] <= 0x39 {
        number = number * 10 + Int(input[q] - 0x30)
        q += 1
        if number > 1_000_000 { return nil }
      }
      guard q > p, q < inputCount, input[q] == 0x5f else { return nil }
      return (number + 1, q + 1)
    }

    /// The letters `S` and `U` that say which of a function's parameters or
    /// results are used, as the numbers of those that are: `{0, 2}`
    mutating func readToken_INDEX_SUBSET() throws(DemangleError) -> Entry? {
      var end = position
      while end < inputCount, input[end] == UInt8(ascii: "S") || input[end] == UInt8(ascii: "U") { end += 1 }
      guard end > position else { return nil }
      guard byteCount + 2 + (end - position) * 8 <= bytes.count else { throw .tableFull(position: position) }
      let start = byteCount
      bytes[byteCount] = UInt8(ascii: "{")
      byteCount += 1
      var first = true
      var i = position
      while i < end {
        if input[i] == UInt8(ascii: "S") {
          if !first {
            bytes[byteCount] = UInt8(ascii: ",")
            bytes[byteCount + 1] = UInt8(ascii: " ")
            byteCount += 2
          }
          first = false
          let number = i - position
          var divisor = 1
          while number / divisor >= 10 { divisor *= 10 }
          while divisor > 0 {
            bytes[byteCount] = UInt8(0x30 + (number / divisor) % 10)
            byteCount += 1
            divisor /= 10
          }
        }
        i += 1
      }
      bytes[byteCount] = UInt8(ascii: "}")
      byteCount += 1
      let entry = Entry(kind: .none, text: try generatedNode(from: start))
      position = end
      return entry
    }

    /// The index of a dependent conformance: `0_` is no index, and a number n
    /// and `_` is `#` and n - 1 and a space
    mutating func readToken_CONFORMANCE_INDEX() throws(DemangleError) -> Entry? {
      var end = position
      var value = 0
      while end < inputCount, input[end] >= UInt8(ascii: "0"), input[end] <= UInt8(ascii: "9") {
        // Exact up to half of what an `Int` can be (2^62 for 64 bits), which is what a bigger number is
        let limit = Int.max / 2 + 1
        value = value > (limit - 9) / 10 ? limit : value * 10 + Int(input[end] - UInt8(ascii: "0"))
        end += 1
      }
      guard end > position, end < inputCount, input[end] == UInt8(ascii: "_") else { return nil }
      var entry = Entry(kind: .none, text: 0)
      if value > 0 {
        guard byteCount + 22 <= bytes.count else { throw .tableFull(position: position) }
        let start = byteCount
        bytes[byteCount] = UInt8(ascii: "#")
        byteCount += 1
        let number = value - 1
        var divisor = 1
        while number / divisor >= 10 { divisor *= 10 }
        while divisor > 0 {
          bytes[byteCount] = UInt8(0x30 + (number / divisor) % 10)
          byteCount += 1
          divisor /= 10
        }
        bytes[byteCount] = UInt8(ascii: " ")
        byteCount += 1
        entry.text = try generatedNode(from: start)
      }
      position = end + 1
      return entry
    }

    /// The digits of a number, as text
    mutating func decimalNode(_ number: UInt64) throws(DemangleError) -> Int32 {
      let start = byteCount
      // The digits of the number, the last first
      var value = number
      // A number has at most 19 digits
      var digits = InlineArray<20, UInt8>(repeating: 0)
      var count = 0
      repeat {
        digits[count] = UInt8(truncatingIfNeeded: 0x30 + value % 10)
        count += 1
        value /= 10
      } while value > 0 && count < 20
      guard byteCount + count <= bytes.count else { throw .tableFull(position: position) }
      var i = count - 1
      while i >= 0 {
        bytes[byteCount] = digits[i]
        byteCount += 1
        i -= 1
      }
      return try generatedNode(from: start)
    }

    /// An index that says whether the error parameter means an error when it is
    /// zero or not zero: `_` for neither, and the indexes 1 and 2 for the two
    mutating func readToken_COMPLETION_ERROR() throws(DemangleError) -> Entry? {
      guard let found = index(at: position), found.value <= 2 else { return nil }
      position = found.end
      if found.value == 0 { return Entry(kind: .none, text: 0) }
      let mark = beginText()
      if found.value == 1 { try append(" nonzero on error") } else { try append(" zero on error") }
      return Entry(kind: .none, text: try endText(mark))
    }

    /// The letters of a bridge-spec: a kind, parameters that are `n` or `b` and
    /// perhaps `g`, a return, and `_`.  The text is what comes before the `_`.
    mutating func readToken_BRIDGE_SPEC() throws(DemangleError) -> Entry? {
      var p = position
      guard p < inputCount else { return nil }
      switch input[p] {
        case UInt8(ascii: "m"), UInt8(ascii: "a"), UInt8(ascii: "p"), UInt8(ascii: "o"): p += 1
        default: return nil
      }
      // Everything up to the `_` has to be made of the letters that can be in it
      let start = position
      while p < inputCount, input[p] != UInt8(ascii: "_") {
        switch input[p] {
          case UInt8(ascii: "n"), UInt8(ascii: "b"), UInt8(ascii: "g"): p += 1
          default: return nil
        }
      }
      guard p < inputCount, p > start + 1 else { return nil }
      let node = try inputNode(start, p)
      position = p + 1
      return Entry(kind: .none, text: node)
    }

    /// An operator: a length, that many letters that stand for characters, `o`
    /// and a letter for the fixity.  The text is the operator, a space, and the fixity.
    mutating func readToken_OPERATOR() throws(DemangleError) -> Entry? {
      var p = position
      guard p < inputCount, input[p] >= 0x31 && input[p] <= 0x39 else { return nil }
      var length = 0
      while p < inputCount, input[p] >= 0x30 && input[p] <= 0x39 {
        length = length * 10 + Int(input[p] - 0x30)
        if length > 255 { return nil }
        p += 1
      }
      guard p + length + 2 <= inputCount, input[p + length] == UInt8(ascii: "o") else { return nil }
      let fixity = input[p + length + 1]
      let word: StaticString
      switch fixity {
        case UInt8(ascii: "p"): word = " prefix"
        case UInt8(ascii: "P"): word = " postfix"
        case UInt8(ascii: "i"): word = " infix"
        default: return nil
      }
      // The letters are an identifier as far as the words are concerned
      try addChunk(p, p + length)
      let start = byteCount
      guard byteCount + length + word.utf8CodeUnitCount <= bytes.count else { return nil }
      var i = 0
      while i < length {
        let mapped: UInt8
        switch input[p + i] {
          case UInt8(ascii: "a"): mapped = UInt8(ascii: "&")
          case UInt8(ascii: "c"): mapped = UInt8(ascii: "@")
          case UInt8(ascii: "d"): mapped = UInt8(ascii: "/")
          case UInt8(ascii: "e"): mapped = UInt8(ascii: "=")
          case UInt8(ascii: "g"): mapped = UInt8(ascii: ">")
          case UInt8(ascii: "l"): mapped = UInt8(ascii: "<")
          case UInt8(ascii: "m"): mapped = UInt8(ascii: "*")
          case UInt8(ascii: "n"): mapped = UInt8(ascii: "!")
          case UInt8(ascii: "o"): mapped = UInt8(ascii: "|")
          case UInt8(ascii: "p"): mapped = UInt8(ascii: "+")
          case UInt8(ascii: "q"): mapped = UInt8(ascii: "?")
          case UInt8(ascii: "r"): mapped = UInt8(ascii: "%")
          case UInt8(ascii: "s"): mapped = UInt8(ascii: "-")
          case UInt8(ascii: "t"): mapped = UInt8(ascii: "~")
          case UInt8(ascii: "x"): mapped = UInt8(ascii: "^")
          case UInt8(ascii: "z"): mapped = UInt8(ascii: ".")
          default: return nil
        }
        bytes[byteCount] = mapped
        byteCount += 1
        i += 1
      }
      let suffix = unsafe UnsafeBufferPointer(start: word.utf8Start, count: word.utf8CodeUnitCount)
      for unsafe byte in unsafe suffix {
        bytes[byteCount] = byte
        byteCount += 1
      }
      position = p + length + 2
      return Entry(kind: .none, text: try generatedNode(from: start))
    }

    /// `A`, then runs of indexes: a letter, with a count before it if it is more
    /// than one, and the last one in capitals
    mutating func readRun_substitution() throws(DemangleError) -> Bool {
      guard matches("A") else { return false }
      let saved = save()
      position += 1
      // `A` and an index is the substitution of that number plus 26
      if let found = index(at: position) {
        let number = found.value + 26
        guard number < tableCount else { restore(saved); throw .badSubstitution(position: found.end) }
        position = found.end
        try push(table[number])
        return true
      }
      while true {
        var count = 0
        var sawCount = false
        while position < inputCount, input[position] >= 0x30 && input[position] <= 0x39 {
          count = count * 10 + Int(input[position] - 0x30)
          sawCount = true
          position += 1
          if count > 2048 { restore(saved); return false }
        }
        if !sawCount { count = 1 }
        guard position < inputCount else { restore(saved); throw .truncated(position: position) }
        let byte = input[position]
        position += 1
        let last: Bool
        let index: Int
        if byte >= 0x61 && byte <= 0x7a {
          last = false
          index = Int(byte - 0x61)
        } else if byte >= 0x41 && byte <= 0x5a {
          last = true
          index = Int(byte - 0x41)
        } else {
          restore(saved)
          return false
        }
        guard index < tableCount else { throw .badSubstitution(position: position) }
        var i = 0
        while i < count {
          try push(table[index])
          i += 1
        }
        if last { return true }
      }
    }

    /// The digits of a number that an entry's text is, as 64 bits, and whether there were more digits than they have room for.
    func integerDigits(_ entry: Entry) -> (value: UInt64, overflow: Bool) {
      if entry.variant == 2 { return (UInt64(entry.flags), false) }
      let node = nodes[Int(entry.text)]
      var value: UInt64 = 0
      var first = 0
      var end = 0
      switch node.tag {
        case .input:
          first = Int(node.payload >> 32)
          end = Int(node.payload & 0xffff_ffff)
          for i in first..<end {
            let (times, timesOverflow) = value.multipliedReportingOverflow(by: 10)
            let (sum, sumOverflow) = times.addingReportingOverflow(UInt64(input[i] &- 0x30))
            if timesOverflow || sumOverflow { return (UInt64.max, true) }
            value = sum
          }
        case .generated:
          // An index is written out as the digits of its number
          first = Int(node.payload >> 32)
          end = first + Int(node.length)
          for i in first..<end {
            let (times, timesOverflow) = value.multipliedReportingOverflow(by: 10)
            let (sum, sumOverflow) = times.addingReportingOverflow(UInt64(bytes[i] &- 0x30))
            if timesOverflow || sumOverflow { return (UInt64.max, true) }
            value = sum
          }
        default:
          return (0, false)
      }
      return (value, false)
    }

    /// The number that an entry's text is, which is a run of digits in the name, as the bits of an `Int` that are its value: a
    /// number that is more than an `Int` can be is one that has its high bit set, and a builder says no to it.  It is an
    /// error if the digits are more than an `Int` has bits for.
    func integerValue(_ entry: Entry) throws(DemangleError) -> Int {
      let (value, overflow) = integerDigits(entry)
      // An `Int` is as wide as a pointer, so on a platform that has fewer than 64 bits it is an error if there are more
      guard !overflow, let bits = UInt(exactly: value) else { throw .unsupported(position: position) }
      return Int(bitPattern: bits)
    }

    /// A number that is a count, which a name can't have more of than its length: it is no more than 2^40, whatever it is.
    func integerCount(_ entry: Entry) -> Int {
      let (value, _) = integerDigits(entry)
      return Int(min(value, UInt64(Int.max), 1 << 40))
    }
  }
}