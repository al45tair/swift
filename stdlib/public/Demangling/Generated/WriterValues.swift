@available(SwiftStdlib 6.4, *)
extension _Demangler {
  // The values that a writer reads: what a builder was asked to make, kept as a tree of calls, and the
  // patterns that say what shape of call a production makes.  They are the same for the writer of
  // every mangling.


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

  enum WriterRepetition: Sendable {
    case once
    case optional
    case many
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
}