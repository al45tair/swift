@available(SwiftStdlib 6.4, *)
extension _Demangler {
  // The flags have room for 32 marks, which keeps an entry at 16 bytes.  A grammar that has more
  // is built with `ENTRY_FLAGS_64`, which makes them 64 bits and an entry 24 bytes; `demangle-gen`
  // writes the type into the files that it vendors, by what the grammar needs.
  typealias EntryFlags = UInt32

  /// A value on the stack of a demangler: some text, and perhaps a list of other values
  ///
  /// The numbers of nodes and items fit in 16 bits (the start of a list and the start of what a value is made of are unsigned, so
  /// that there is room for 65,535 items; a count of items and a node are signed, and 32,767 at most), which makes an entry exactly 16
  /// bytes with 32 flags, with no padding at the end, so that an array of them isn't copied
  /// element by element when it is made.
  struct Entry: BitwiseCopyable {
    /// Marks that the production that made it put on it, which templates can test
    var flags: EntryFlags
    var _text: Int16
    var _prefix: UInt16
    var _listStart: UInt16
    var _listCount: Int16
    /// Where a generic parameter is, as 1 + 16 * depth + index, or 0
    var place: UInt8 = 0
    var kind: Kind
    /// For what is made of other entries, which of the forms that it can have it is
    var variant: UInt16 = 0

    /// The text, as the number of a node, which is 0 for no text
    var text: Int32 {
      get { return Int32(_text) }
      set { _text = Int16(truncatingIfNeeded: newValue) }
    }
    /// Text that a production gave the value for what contains it to print
    /// somewhere else, as the number of a node, which is 0 for none
    var prefix: Int32 {
      get { return Int32(_prefix) }
      set { _prefix = UInt16(truncatingIfNeeded: newValue) }
    }
    /// The items in `Machine.items`, if `listCount` isn't negative
    var listStart: Int {
      get { return Int(_listStart) }
      set { _listStart = UInt16(truncatingIfNeeded: newValue) }
    }
    var listCount: Int {
      get { return Int(_listCount) }
      set { _listCount = Int16(truncatingIfNeeded: newValue) }
    }

    /// An entry of the given kind and text node, with no flags, prefix or list.
    init(kind: Kind, text: Int32) {
      self.kind = kind
      self._text = Int16(truncatingIfNeeded: text)
      self.flags = 0
      self.place = 0
      self._prefix = 0
      self._listStart = 0
      self._listCount = -1
    }

    static var absent: Entry { Entry(kind: .none, text: 0) }

    /// Whether it has no text, which is what a demangler that makes text asks
    var isEmpty: Bool { return _text == 0 }

    /// Whether it is no value at all: nothing in it, and not a recipe, a marker or a generic
    /// parameter, which is what a demangler that makes values asks
    var isAbsent: Bool { return _text == 0 && kind == .none && flags == 0 && variant == 0 }
  }
}