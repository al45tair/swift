@available(SwiftStdlib 6.4, *)
extension _Demangler {
  // How a demangler reads the memory that a name is in.

  /// Something went wrong reading memory
  struct MemoryError: Error, Equatable {
    /// Makes the error; it carries no detail.
    init() {}
  }

  /// The memory that a name, and what its symbolic references point to, are in.
  /// It can be the memory of this process, of another process, or of a file.
  protocol DemanglerMemory {
    /// An address in the memory, which is as wide as the memory's pointers are
    associatedtype Address: BitwiseCopyable

    /// The size in bytes of a pointer in the memory
    var pointerSize: Int { get }

    /// Whether numbers in the memory have their least significant byte first
    var isLittleEndian: Bool { get }

    /// An address as a number, and a number as an address, for keeping an address where its type
    /// isn't known
    func bits(of address: Address) -> UInt64
    /// The address that has the given bits, the reverse of `bits(of:)`.
    func address(bits: UInt64) -> Address

    /// The address that is `offset` bytes from `address`, which can be before it
    func address(_ address: Address, offsetBy offset: Int) -> Address

    /// Appends to `buffer` the bytes from `address`, which are `count` of them unless the memory ends
    /// first, and fewer if it does.  `count` is at most `buffer.freeCapacity`.  If it throws, nothing
    /// was appended.
    func read(
      from address: Address, upTo count: Int, into buffer: inout OutputSpan<UInt8>
    ) throws(MemoryError)
  }
}

@available(SwiftStdlib 6.4, *)
extension _Demangler.DemanglerMemory {
  var isLittleEndian: Bool { return true }
}
@available(SwiftStdlib 6.4, *)
extension _Demangler {
  /// The memory of this process.  Reading it is unsafe: an address is read wherever it is, so
  /// the addresses that it is given have to be of memory that is there.
  @unsafe
  struct LocalMemory: @unsafe DemanglerMemory {
    typealias Address = UInt

    /// Makes a value that reads this process.
    init() {}

    var pointerSize: Int { MemoryLayout<UInt>.size }

    /// The address as a number.
    func bits(of address: UInt) -> UInt64 { UInt64(truncatingIfNeeded: address) }
    /// The address that a number stands for.
    func address(bits: UInt64) -> UInt { UInt(truncatingIfNeeded: bits) }

    /// The address `offset` bytes from `address`, wrapping on overflow.
    func address(_ address: UInt, offsetBy offset: Int) -> UInt {
      return UInt(bitPattern: Int(bitPattern: address) &+ offset)
    }

    /// Copies `count` bytes from `address` into `buffer`; throws if `address` is null.
    func read(
      from address: UInt, upTo count: Int, into buffer: inout OutputSpan<UInt8>
    ) throws(MemoryError) {
      guard let source = unsafe UnsafePointer<UInt8>(bitPattern: address) else { throw MemoryError() }
      for i in 0..<count { buffer.append(unsafe source[i]) }
    }
  }

  /// No memory: nothing can be read from it.  With it, the addresses that a name's symbolic
  /// references have are worked out, and given to a builder, but nothing is read from them.
  struct NoMemory: DemanglerMemory {
    typealias Address = UInt

    /// Makes a value that reads nothing.
    init() {}

    var pointerSize: Int { MemoryLayout<UInt>.size }

    /// The address as a number.
    func bits(of address: UInt) -> UInt64 { UInt64(truncatingIfNeeded: address) }
    /// The address that a number stands for.
    func address(bits: UInt64) -> UInt { UInt(truncatingIfNeeded: bits) }

    /// The address `offset` bytes from `address`, wrapping on overflow.
    func address(_ address: UInt, offsetBy offset: Int) -> UInt {
      return UInt(bitPattern: Int(bitPattern: address) &+ offset)
    }

    /// Always throws, because there is no memory to read.
    func read(
      from address: UInt, upTo count: Int, into buffer: inout OutputSpan<UInt8>
    ) throws(MemoryError) {
      throw MemoryError()
    }
  }
}