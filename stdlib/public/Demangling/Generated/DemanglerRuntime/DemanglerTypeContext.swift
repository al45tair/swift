@available(SwiftStdlib 6.4, *)
extension _Demangler {
  /// What a builder is: it makes values of a type, and the addresses in the memory that a name is in
  /// are of a type.  `TypeBuilder`, which is made from the grammar, is what has the methods that make
  /// the values.
  protocol ValueBuilder {
    /// What the builder makes: a type, a context or a protocol
    associatedtype Value: BitwiseCopyable
    /// An address in the memory of what is being demangled
    associatedtype Address: BitwiseCopyable

    /// Whether a symbolic reference to a context is to the descriptor of an opaque type, which is
    /// not a substitution, as the C++ demangler resolves it when it reads it and then leaves it out.
    /// A builder that can't tell says no.
    mutating func isOpaqueReference(address: Address, indirect: Bool) -> Bool
  }
}

@available(SwiftStdlib 6.4, *)
extension _Demangler.ValueBuilder {
  /// Says no.
  mutating func isOpaqueReference(address: Address, indirect: Bool) -> Bool {
    return false
  }
}
@available(SwiftStdlib 6.4, *)
extension _Demangler {
  /// What the machine that makes values has besides what it has: the builder, the memory that the
  /// name is in, and the rooms for the values and the lists that a call of the builder is given
  protocol TypeMachineContext {
    associatedtype Builder: ValueBuilder
    associatedtype Memory: DemanglerMemory where Memory.Address == Builder.Address

    var builder: Builder { get set }
    var memory: Memory { get }
    /// The address in the memory of the first byte of the name, if it is known
    var nameBase: Memory.Address? { get }

    /// What the builder made, from 1: an entry stands for one by its `text`, which is its number
    func value(at number: Int) -> Builder.Value
    /// Keeps a value, and says its number, or says nil if there is no room for it
    mutating func addValue(_ value: Builder.Value) -> Int?

    /// Somewhere to put the values of a list while the builder is called with it
    var valueScratchCount: Int { get set }
    var valueScratchCapacity: Int { get }
    /// Puts a value at a place in the scratch for values.
    mutating func setScratchValue(_ value: Builder.Value, at index: Int)
    /// The values from `start` to `start + count`, which are valid until the scratch is let go of
    func scratchValues(from start: Int, count: Int) -> List<Builder.Value>

    /// Somewhere to put the lists of data that a call is given, which is in eight-byte units
    var rawScratchCount: Int { get set }
    /// Room for `count` elements, or nil if there isn't any
    mutating func rawWriter<T: ~Copyable>(of type: T.Type, count: Int) -> ListWriter<T>?
  }

  @safe struct TypeContext<Builder: ValueBuilder, Memory: DemanglerMemory>: TypeMachineContext
  where Memory.Address == Builder.Address {
    /// The builder, which is where the caller has it: the context works on that, not on a copy
    let builderPointer: UnsafeMutablePointer<Builder>
    var builder: Builder {
      unsafeAddress { unsafe UnsafePointer(builderPointer) }
      nonmutating unsafeMutableAddress { unsafe builderPointer }
    }
    let memory: Memory
    let nameBaseBits: UInt64
    let hasNameBase: Bool
    /// The address in the memory of the first byte of the name, if it is known
    var nameBase: Memory.Address? {
      hasNameBase ? memory.address(bits: nameBaseBits) : nil
    }
    let valuesBase: UnsafeMutablePointer<Builder.Value>?
    let valuesCapacity: Int
    var valueCount = 1
    let valueScratchBase: UnsafeMutablePointer<Builder.Value>?
    let valueScratchCapacity: Int
    var valueScratchCount = 0
    let rawScratchBase: UnsafeMutablePointer<UInt64>?
    let rawScratchCapacity: Int
    var rawScratchCount = 0

    /// A context that keeps what it has in the memory that it is given, which has to be there for as
    /// long as the context is, and works on the builder that `builder` points to, which has to be too
    @unsafe
    init(
      builder: UnsafeMutablePointer<Builder>,
      memory: Memory,
      nameBase: Memory.Address?,
      values: UnsafeMutableBufferPointer<Builder.Value>,
      valueScratch: UnsafeMutableBufferPointer<Builder.Value>,
      rawScratch: UnsafeMutableBufferPointer<UInt64>
    ) {
      unsafe self.builderPointer = builder
      self.memory = memory
      self.hasNameBase = nameBase != nil
      self.nameBaseBits = nameBase.map { memory.bits(of: $0) } ?? 0
      unsafe self.valuesBase = values.baseAddress
      self.valuesCapacity = values.count
      unsafe self.valueScratchBase = valueScratch.baseAddress
      self.valueScratchCapacity = valueScratch.count
      unsafe self.rawScratchBase = rawScratch.baseAddress
      self.rawScratchCapacity = rawScratch.count
    }

    /// The value that has the given number, which must have been added.
    func value(at number: Int) -> Builder.Value {
      precondition(number >= 0 && number < valueCount, "no such value")
      return unsafe valuesBase.unsafelyUnwrapped[number]
    }

    /// Keeps a value and returns its number, or returns nil if the room for values is full.
    mutating func addValue(_ value: Builder.Value) -> Int? {
      guard valueCount < valuesCapacity, valueCount <= Int(Int16.max) else { return nil }
      unsafe valuesBase.unsafelyUnwrapped[valueCount] = value
      valueCount += 1
      return valueCount - 1
    }

    /// Puts a value at a place in the scratch for values, which must be in it.
    mutating func setScratchValue(_ value: Builder.Value, at index: Int) {
      precondition(index >= 0 && index < valueScratchCapacity, "no such place in the scratch")
      unsafe valueScratchBase.unsafelyUnwrapped[index] = value
    }

    /// The values in the scratch from `start`, as a list; the range must be in the scratch.
    func scratchValues(from start: Int, count: Int) -> List<Builder.Value> {
      precondition(start >= 0 && count >= 0 && start + count <= valueScratchCapacity, "no such values in the scratch")
      let first = unsafe valueScratchBase.map { unsafe UnsafePointer($0 + start) }
      return unsafe List(start: first, count: count)
    }

    /// Takes room for `count` elements of `T` from the raw scratch and returns a writer for it,
    /// or nil if there isn't enough.
    mutating func rawWriter<T: ~Copyable>(of type: T.Type, count: Int) -> ListWriter<T>? {
      let units = (MemoryLayout<T>.stride * count + 7) / 8
      guard rawScratchCount + units <= rawScratchCapacity else { return nil }
      let start = rawScratchCount
      rawScratchCount += units
      let elements = unsafe UnsafeMutableRawPointer(rawScratchBase.unsafelyUnwrapped + start).assumingMemoryBound(to: T.self)
      return unsafe ListWriter(buffer: UnsafeMutableBufferPointer(start: elements, count: count))
    }
  }
}