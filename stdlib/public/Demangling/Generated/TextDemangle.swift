@available(SwiftStdlib 6.4, *)
extension _Demangler {
  // How a name is demangled into text: the machine is given room, the name is read, and the text is written.


  /// What a demangler is asked to print, with the names and the defaults of the compiler's
  /// `DemangleOptions`, which `swift-demangle` has options for, so that what is printed is the same.
  struct DemangleOptions: Sendable {
    /// Leave out module names and other detail, as `swift-demangle --simplified` does.  It also
    /// writes types with sugar, as the compiler's `SimplifiedUIDemangleOptions` does.
    var simplified: Bool
    /// Whether to allocate memory for a name that needs more room than the
    /// space that is kept on the stack.  If not, such a name is an error.
    var allowsAllocation: Bool
    /// Say which conformances of a generic type are retroactive, after the type, as
    /// `Z<X> (using X: @retroactive P)`.  Without this they aren't printed, as in
    /// `swift-demangle`.
    var showsRetroactiveConformances: Bool
    /// Write `Optional<X>` as `X?`, `Array<X>` as `[X]`, and so on (`SynthesizeSugarOnTypes`).  The
    /// compiler's default is not to, and `swift-demangle`'s is to.
    var synthesizesSugar: Bool
    /// Write the module of what is in the standard library (`DisplayStdlibModule`)
    var displaysStdlibModule: Bool
    /// Write the module of what is imported from Objective-C (`DisplayObjCModule`)
    var displaysObjCModule: Bool
    /// Write the module that the debugger makes for an expression (`DisplayDebuggerGeneratedModule`)
    var displaysDebuggerGeneratedModule: Bool
    /// Write the context of a name that is local (`DisplayLocalNameContexts`)
    var displaysLocalNameContexts: Bool
    /// Write the type of a closure (`ShowClosureSignature`)
    var showsClosureSignature: Bool
    /// Don't write the module of what is in the module with this name (`HidingCurrentModule`)
    var hidingModule: String
    /// Write the module that something is in (`DisplayModuleNames`).  If it isn't given, it is written
    /// unless `simplified`, as in the compiler's simplified options.
    var displaysModuleNames: Bool?
    /// Write the contexts that things are in, which are their types and functions and modules (`QualifyEntities`)
    var qualifiesEntities: Bool
    /// Write the discriminators of private names (`ShowPrivateDiscriminators`)
    var showsPrivateDiscriminators: Bool

    /// Makes options from the given settings.
    init(
      simplified: Bool = false,
      allowsAllocation: Bool = true,
      showsRetroactiveConformances: Bool = false,
      synthesizesSugar: Bool = false,
      displaysStdlibModule: Bool = true,
      displaysObjCModule: Bool = true,
      displaysDebuggerGeneratedModule: Bool = true,
      displaysLocalNameContexts: Bool = true,
      showsClosureSignature: Bool = true,
      hidingModule: String = "",
      displaysModuleNames: Bool? = nil,
      qualifiesEntities: Bool = true,
      showsPrivateDiscriminators: Bool = true
    ) {
      self.simplified = simplified
      self.allowsAllocation = allowsAllocation
      self.showsRetroactiveConformances = showsRetroactiveConformances
      self.synthesizesSugar = synthesizesSugar
      self.displaysStdlibModule = displaysStdlibModule
      self.displaysObjCModule = displaysObjCModule
      self.displaysDebuggerGeneratedModule = displaysDebuggerGeneratedModule
      self.displaysLocalNameContexts = displaysLocalNameContexts
      self.showsClosureSignature = showsClosureSignature
      self.hidingModule = hidingModule
      self.displaysModuleNames = displaysModuleNames
      self.qualifiesEntities = qualifiesEntities
      self.showsPrivateDiscriminators = showsPrivateDiscriminators
    }

    /// What the machine is asked.  The simplified options of the compiler write sugar, whatever
    /// `synthesizesSugar` says.
    var machineOptions: MachineOptions {
      // A name that has no context has no module either, whatever the options for modules say
      return MachineOptions(
        simplified: simplified, retroactive: showsRetroactiveConformances,
        sugar: synthesizesSugar || simplified, stdlibModule: displaysStdlibModule && qualifiesEntities,
        objcModule: displaysObjCModule && qualifiesEntities,
        debuggerModule: displaysDebuggerGeneratedModule && qualifiesEntities,
        localNameContexts: displaysLocalNameContexts, closureSignature: showsClosureSignature,
        moduleNames: (displaysModuleNames ?? !simplified) && qualifiesEntities, qualify: qualifiesEntities,
        privateDiscriminators: showsPrivateDiscriminators)
    }
  }
}

@available(SwiftStdlib 6.4, *)
extension _Demangler.Machine where Context == _Demangler.TextContext {
  /// Reads the whole name, stopping at a NUL and skipping 0xFF padding, and returns what is left on the stack as the result.
  mutating func run() throws(_Demangler.DemangleError) -> _Demangler.Entry {
    position = 0
    while position < input.count {
      // A NUL where an operator is expected ends the name, as it does for the C++ demangler, so that
      // a name that has a NUL after it, with a length that is too long, still works
      if input[position] == 0 { break }
      // A 0xFF byte is alignment padding for a symbolic reference, and is skipped, as the C++ demangler
      // does, which wants an operator after it
      if input[position] == 0xFF {
        position += 1
        guard position < input.count else { throw .truncated(position: position) }
        continue
      }
      try step()
    }
    return try finish()
  }
}

/// Demangles one name with the buffers that it is given, and says how long the
/// result is.
@available(SwiftStdlib 6.4, *)
private func attempt(
  _ name: Span<UInt8>,
  options: _Demangler.DemangleOptions,
  buffer: UnsafeMutableBufferPointer<UInt8>,
  stack: consuming MutableSpan<_Demangler.Entry>,
  table: consuming MutableSpan<_Demangler.Entry>,
  items: consuming MutableSpan<_Demangler.Entry>,
  scratch: consuming MutableSpan<_Demangler.Entry>,
  nodes: consuming MutableSpan<_Demangler.Node>,
  kids: consuming MutableSpan<Int32>,
  chunks: consuming MutableSpan<Int32>,
  words: consuming MutableSpan<Int32>,
  bytes: consuming MutableSpan<UInt8>,
  truncating: Bool
) throws(_Demangler.DemangleError) -> (length: Int, written: Int) {
  var machine = _Demangler.Machine<_Demangler.TextContext>(
    input: name,
    stack: stack,
    table: table,
    items: items,
    scratch: scratch,
    nodes: nodes,
    kids: kids,
    chunks: chunks,
    words: words,
    bytes: bytes,
    options: options.machineOptions,
    hidingModule: options.hidingModule.utf8.span,
    context: _Demangler.TextContext()
  )
  let result: _Demangler.Entry
  if isLegacyName(name) {
    result = try machine.readLegacyTextName()
    // A name that is only a module has no text in simplified names, and isn't a name that is read
    if result.isEmpty { throw .unsupported(position: 0) }
  } else {
    result = try machine.run()
  }
  return unsafe try machine.writeResult(result, into: buffer, truncating: truncating)
}

/// Whether a name starts as a mangled name does: with `$s`, `$S`, `$e`, `_T` or
/// `@__swiftmacro_`, or is the async main entry point
@available(SwiftStdlib 6.4, *)
private func hasManglingPrefix(_ name: Span<UInt8>) -> Bool {
  /// Whether the name begins with `text`.
  func starts(_ text: StaticString) -> Bool {
    let count = text.utf8CodeUnitCount
    guard name.count >= count else { return false }
    var i = 0
    while i < count {
      if unsafe name[i] != text.utf8Start[i] { return false }
      i += 1
    }
    return true
  }
  return starts("$s") || starts("$S") || starts("$e") || starts("_T")
    || starts("@__swiftmacro_") || starts("async_Main")
}

/// Whether a name is in the legacy mangling, which Swift 3 and before wrote: `_T` and not `_T0`
@available(SwiftStdlib 6.4, *)
private func isLegacyName(_ name: Span<UInt8>) -> Bool {
  guard name.count >= 2, name[0] == UInt8(ascii: "_"), name[1] == UInt8(ascii: "T") else { return false }
  return name.count == 2 || name[2] != UInt8(ascii: "0")
}
@available(SwiftStdlib 6.4, *)
extension _Demangler {
  /// Demangles `name`, which starts with `$s` or another prefix, into `output`, which should be empty.
  ///
  /// The stack and the tables are kept on the stack, which is enough for nearly
  /// every name.  A name that needs more is run again with memory that is
  /// allocated, unless `options.allowsAllocation` is false.
  static func demangle(
    _ name: Span<UInt8>,
    options: DemangleOptions = DemangleOptions(),
    into output: inout OutputSpan<UInt8>
  ) throws(DemangleError) {
    unsafe try output.withUnsafeMutableBufferPointer { (buffer, count) throws(DemangleError) in
      count = unsafe try demangle(name, options: options, into: buffer, truncating: false).written
    }
  }

  /// Demangles `name` as `demangle(_:options:into:)` does, but writes as much of the text as fits
  /// in `output`, up to the last whole character, and does not fail if the text is longer.  It says how
  /// long the text is, so that if that is more than `output` has room for, the caller can try again
  /// with room for all of it.
  static func demangle(
    _ name: Span<UInt8>,
    options: DemangleOptions = DemangleOptions(),
    truncatingInto output: inout OutputSpan<UInt8>
  ) throws(DemangleError) -> Int {
    var length = 0
    unsafe try output.withUnsafeMutableBufferPointer { (buffer, count) throws(DemangleError) in
      let result = unsafe try demangle(name, options: options, into: buffer, truncating: true)
      count = result.written
      length = result.length
    }
    return length
  }

  /// How long the text of `name` is, which is how much room `demangle(_:options:into:)` needs
  static func demangledLength(
    _ name: Span<UInt8>,
    options: DemangleOptions = DemangleOptions()
  ) throws(DemangleError) -> Int {
    return unsafe try demangle(name, options: options, into: UnsafeMutableBufferPointer<UInt8>(start: nil, count: 0), truncating: true).length
  }

  /// The same for a buffer that might not be there, which is what a caller from C has: the text is
  /// written to as much of it as there is room for (none, if it is empty), and what is returned
  /// is how long the text is and how much of it was written.
  @unsafe
  static func demangle(
    _ name: Span<UInt8>,
    options: DemangleOptions = DemangleOptions(),
    into buffer: UnsafeMutableBufferPointer<UInt8>,
    truncating: Bool
  ) throws(DemangleError) -> (length: Int, written: Int) {
    guard hasManglingPrefix(name) else {
      throw .notMangled
    }
    // These start out uninitialized: the machine only reads what it has written,
    // so there is no need to pay for filling them, and they can be big.
    var stackStorage = InlineArray<128, Entry>(uninitialized: ())
    var tableStorage = InlineArray<128, Entry>(uninitialized: ())
    var itemsStorage = InlineArray<128, Entry>(uninitialized: ())
    var scratchStorage = InlineArray<64, Entry>(uninitialized: ())
    var nodeStorage = InlineArray<512, Node>(uninitialized: ())
    var kidStorage = InlineArray<1024, Int32>(uninitialized: ())
    var chunkStorage = InlineArray<384, Int32>(uninitialized: ())
    var wordStorage = InlineArray<52, Int32>(uninitialized: ())
    var byteStorage = InlineArray<512, UInt8>(uninitialized: ())
    do throws(DemangleError) {
      return unsafe try attempt(
        name, options: options, buffer: buffer,
        stack: stackStorage.mutableSpan, table: tableStorage.mutableSpan,
        items: itemsStorage.mutableSpan, scratch: scratchStorage.mutableSpan,
        nodes: nodeStorage.mutableSpan, kids: kidStorage.mutableSpan,
        chunks: chunkStorage.mutableSpan, words: wordStorage.mutableSpan,
        bytes: byteStorage.mutableSpan, truncating: truncating)
    } catch {
      switch error {
        case .stackFull, .tableFull, .listsFull, .nodesFull:
          guard options.allowsAllocation else { throw error }
          return unsafe try demangleWithMoreRoom(name, options: options, buffer: buffer, truncating: truncating)
        default:
          throw error
      }
    }
  }
}

/// Another go at a name that needed more room, with room that is allocated
@available(SwiftStdlib 6.4, *)
private func demangleWithMoreRoom(
  _ name: Span<UInt8>,
  options: _Demangler.DemangleOptions,
  buffer: UnsafeMutableBufferPointer<UInt8>,
  truncating: Bool
) throws(_Demangler.DemangleError) -> (length: Int, written: Int) {
  let entryCount = 4096
  // Node numbers are 16 bits, and the numbers of items are 16 bits that aren't signed
  let nodeCount = 32000
  let itemCount = 65000
  let kidCount = 65536
  // The stack is also where the nested lists of text are kept as it is written, so it has room
  // for as many as there are nodes
  // and the groups of a left-nested name are kept in `scratch`, which has room too
  let stackCount = nodeCount
  let entries = UnsafeMutableBufferPointer<_Demangler.Entry>.allocate(capacity: stackCount * 2 + entryCount + itemCount)
  let nodes = UnsafeMutableBufferPointer<_Demangler.Node>.allocate(capacity: nodeCount)
  let kids = UnsafeMutableBufferPointer<Int32>.allocate(capacity: kidCount)
  let chunks = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 49152)
  let words = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 52)
  let bytes = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 65536)
  defer {
    unsafe bytes.deallocate()
    unsafe entries.deallocate()
    unsafe nodes.deallocate()
    unsafe kids.deallocate()
    unsafe chunks.deallocate()
    unsafe words.deallocate()
  }
  // Nothing is read that hasn't been written, so the memory is as it is, as it is for
  // the room on the stack
  unsafe nodes[0] = _Demangler.Node.empty
  let base = unsafe entries.baseAddress.unsafelyUnwrapped
  return unsafe try attempt(
    name, options: options, buffer: buffer,
    stack: UnsafeMutableBufferPointer(start: base, count: stackCount).mutableSpan,
    table: UnsafeMutableBufferPointer(start: base + stackCount, count: entryCount).mutableSpan,
    items: UnsafeMutableBufferPointer(start: base + stackCount + entryCount, count: itemCount).mutableSpan,
    scratch: UnsafeMutableBufferPointer(start: base + stackCount + entryCount + itemCount, count: stackCount).mutableSpan,
    nodes: nodes.mutableSpan,
    kids: kids.mutableSpan,
    chunks: chunks.mutableSpan,
    words: words.mutableSpan,
    bytes: bytes.mutableSpan, truncating: truncating)
}