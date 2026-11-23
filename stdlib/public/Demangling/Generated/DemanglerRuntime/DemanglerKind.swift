@available(SwiftStdlib 6.4, *)
extension _Demangler {
  /// What an entry on the stack of a demangler is of: the rule of the grammar that made it, or a
  /// marker that a production uses to tell what comes next.
  ///
  /// The kinds are numbers, so that the code that is written by hand doesn't have to know them.
  /// The code that `demangle-gen` writes from a grammar adds a constant for each in an extension, and
  /// switches on the number.
  struct Kind: RawRepresentable, Hashable, BitwiseCopyable, Sendable {
    var rawValue: UInt8

    /// Makes a kind from its number.
    init(rawValue: UInt8) {
      self.rawValue = rawValue
    }

    /// No kind, which is what an entry is that is made of text, or is nothing
    static var none: Kind { Kind(rawValue: 0) }
  }
}