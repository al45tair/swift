@available(SwiftStdlib 6.4, *)
extension _Demangler {
  /// A piece of text
  struct Node: BitwiseCopyable {
    enum Tag: UInt8, BitwiseCopyable {
      case none, input, literal, list
      /// Text that was made while reading, which is in `Machine.bytes`
      case generated
    }

    var tag: Tag
    /// The number of bytes of text
    var length: Int32
    /// Where the bytes are: the start and end in the name, a pointer to a
    /// literal, or the start in `Machine.kids` and the number of kids
    var payload: UInt64

    /// Makes a node from its parts.
    init(tag: Tag, length: Int32, payload: UInt64) {
      self.tag = tag
      self.length = length
      self.payload = payload
    }

    static var empty: Node { Node(tag: .none, length: 0, payload: 0) }
  }
}