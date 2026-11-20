@available(SwiftStdlib 6.4, *)
extension _Demangler {
  /// Why a name can't be demangled
  enum DemangleError: Error, Equatable, Sendable {
    /// The name doesn't start with `$s` or another prefix of a mangled name
    case notMangled
    /// The name stops in the middle of something
    case truncated(position: Int)
    /// Nothing in the grammar starts here
    case unknownOperator(position: Int)
    /// An operator found the wrong kind of operand, or none
    case wrongOperand(position: Int, expected: Kind, found: Kind?)
    /// A substitution that isn't in the table
    case badSubstitution(position: Int)
    case stackFull(position: Int)
    case tableFull(position: Int)
    case listsFull(position: Int)
    case nodesFull(position: Int)
    /// The output buffer is too small
    case outOfSpace(position: Int)
    /// The name ended with something other than one result on the stack
    case leftOvers(count: Int)
    /// The builder couldn't make what it was asked for
    case builderFailed(position: Int)
    /// The grammar has something here that the demangler doesn't make yet
    case unsupported(position: Int)
    /// The memory that the name or what it refers to is in couldn't be read
    case unreadable
  }
}