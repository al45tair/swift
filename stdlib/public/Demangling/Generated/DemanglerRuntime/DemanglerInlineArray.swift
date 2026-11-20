@available(SwiftStdlib 6.4, *)
extension InlineArray where Element: BitwiseCopyable {
  /// An array that is not filled in.  It is for a buffer whose elements are all
  /// written before they are read, so it is quicker to leave it as it is.  In a
  /// debug build it is filled with a pattern that is unlikely to be taken for a
  /// real value, so that a test shows if something reads what it hasn't written.
  @inline(__always)
  init(uninitialized: ()) {
    self.init(initializingWith: { (span: inout OutputSpan<Element>) in
      unsafe span.withUnsafeMutableBufferPointer { buffer, count in
        #if DEBUG
        unsafe UnsafeMutableRawBufferPointer(buffer).initializeMemory(as: UInt8.self, repeating: 0xA5)
        #endif
        count = buffer.count
      }
    })
  }
}