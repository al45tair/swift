@available(SwiftStdlib 6.4, *)
extension _Demangler {
  /// Where a demangler was, so that it can go back to it
  struct Saved {
    var position: Int
    var depth: Int
    var itemsCount: Int
    var scratchCount: Int
    var tableCount: Int
    var nodeCount: Int
    var kidCount: Int
    var chunkCount: Int
    var byteCount: Int

    /// Records the given position and counts.
    init(position: Int, depth: Int, itemsCount: Int, scratchCount: Int, tableCount: Int, nodeCount: Int, kidCount: Int, chunkCount: Int, byteCount: Int) {
      self.position = position
      self.depth = depth
      self.itemsCount = itemsCount
      self.scratchCount = scratchCount
      self.tableCount = tableCount
      self.nodeCount = nodeCount
      self.kidCount = kidCount
      self.chunkCount = chunkCount
      self.byteCount = byteCount
    }
  }
}