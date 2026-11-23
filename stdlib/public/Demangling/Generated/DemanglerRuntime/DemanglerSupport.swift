@available(SwiftStdlib 6.4, *)
extension _Demangler {
  // Types that the generated builder protocol uses.

  /// A list that a builder is given, which is valid only during the call.  It can't be copied, and a
  /// builder is given it as `borrowing`, so a builder can't keep it.  Reading it is safe; making one
  /// from memory is not, because the memory has to last as long as the list does.
  @safe struct List<Element: ~Copyable>: ~Copyable {
    let buffer: UnsafeBufferPointer<Element>

    /// A list with nothing in it
    init() {
      unsafe self.buffer = UnsafeBufferPointer(start: nil, count: 0)
    }

    /// A list of the elements of `buffer`, which must outlive the list.
    @unsafe
    init(_ buffer: UnsafeBufferPointer<Element>) {
      unsafe self.buffer = buffer
    }

    /// A list of the elements of `buffer`, which must outlive the list.
    @unsafe
    init(_ buffer: UnsafeMutableBufferPointer<Element>) {
      unsafe self.buffer = UnsafeBufferPointer(buffer)
    }

    /// A list of `count` elements from `start`, which must outlive the list.
    @unsafe
    init(start: UnsafePointer<Element>?, count: Int) {
      unsafe self.buffer = UnsafeBufferPointer(start: start, count: count)
    }

    var count: Int { unsafe buffer.count }
    var isEmpty: Bool { unsafe buffer.count == 0 }

    subscript(position: Int) -> Element {
      // `UnsafeBufferPointer` only checks this in debug builds
      unsafeAddress {
        precondition(position >= 0 && position < count, "index out of range")
        return unsafe UnsafePointer(buffer.baseAddress.unsafelyUnwrapped + position)
      }
    }

    /// The elements, for as long as the list is looked at
    var span: Span<Element> {
      @_lifetime(borrow self)
      get { unsafe buffer.span }
    }
  }
}

/// A list can be read with `for … in`, which borrows each element
@available(SwiftStdlib 6.4, *)
extension _Demangler.List: Iterable where Element: ~Copyable {
  typealias BorrowingIterator = Span<Element>.BorrowingIterator

  /// An iterator over the elements, which borrows the list.
  @_lifetime(borrow self)
  func makeBorrowingIterator() -> Span<Element>.BorrowingIterator {
    // The span is made from the same memory as the list, which the iterator borrows
    let elements = span
    let iterator = elements.makeBorrowingIterator()
    return unsafe _overrideLifetime(iterator, borrowing: self)
  }
}

@available(SwiftStdlib 6.4, *)
extension _Demangler.List where Element: Copyable {
  /// What the list has in it, copied
  var elements: [Element] {
    var result: [Element] = []
    result.reserveCapacity(count)
    for element in self { result.append(element) }
    return result
  }
}

@available(SwiftStdlib 6.4, *)
extension _Demangler.List where Element: ~Copyable {
  /// What `transform` makes of each element, in order
  func map<T>(_ transform: (borrowing Element) -> T) -> [T] {
    var result: [T] = []
    result.reserveCapacity(count)
    for element in self { result.append(transform(element)) }
    return result
  }
}
@available(SwiftStdlib 6.4, *)
extension _Demangler {
  /// Room for a list of data that the machine keeps until a call of the builder is over, which is
  /// written one element at a time, and is then a `List`
  @safe struct ListWriter<Element: ~Copyable>: ~Copyable {
    let buffer: UnsafeMutableBufferPointer<Element>
    var written = 0

    /// A writer that fills `buffer`, which must have room for every element appended.
    @unsafe
    init(buffer: UnsafeMutableBufferPointer<Element>) {
      unsafe self.buffer = buffer
    }

    /// Adds an element, which there has to be room for
    mutating func append(_ element: consuming Element) {
      precondition(unsafe written < buffer.count, "no room for another element")
      unsafe (buffer.baseAddress.unsafelyUnwrapped + written).initialize(to: element)
      written += 1
    }

    /// What has been written
    var list: List<Element> {
      unsafe List(start: UnsafePointer(buffer.baseAddress), count: written)
    }
  }

  /// The text of a name, which is valid only during the call.  It can't be copied, and a builder is
  /// given it as `borrowing`, so a builder can't keep it.  Its bytes are read through `span`.
  @safe struct Name: ~Copyable {
    let bytes: UnsafeBufferPointer<UInt8>

    /// A name of the bytes in `bytes`, which must outlive it.
    @unsafe
    init(_ bytes: UnsafeBufferPointer<UInt8>) {
      unsafe self.bytes = bytes
    }

    /// The bytes of the name
    var span: Span<UInt8> {
      @_lifetime(borrow self)
      get { unsafe bytes.span }
    }

    /// The name as a string
    var string: String {
      return unsafe String(decoding: bytes, as: UTF8.self)
    }
  }
}

@available(SwiftStdlib 6.4, *)
extension _Demangler.Name: Equatable {
  static func == (lhs: borrowing _Demangler.Name, rhs: borrowing _Demangler.Name) -> Bool {
    return unsafe lhs.bytes.elementsEqual(rhs.bytes)
  }
}
@available(SwiftStdlib 6.4, *)
extension _Demangler {
  /// A generic parameter, by the depth of the generic context it belongs to and its
  /// position there
  struct GenericParamIndex: Hashable, Sendable, BitwiseCopyable {
    var depth: Int
    var index: Int

    /// A parameter at the given depth and position.
    init(depth: Int, index: Int) {
      self.depth = depth
      self.index = index
    }
  }

  /// How many generic parameters there are at each depth
  typealias GenericParamCounts = List<Int>
}