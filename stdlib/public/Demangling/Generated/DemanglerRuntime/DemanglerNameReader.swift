@available(SwiftStdlib 6.4, *)
extension _Demangler {
  // Reading a mangled name out of memory.


  /// Appends the bytes of a mangled name from memory to `buffer`, which are the bytes
  /// up to a zero byte that isn't part of a symbolic reference, and says how many bytes of
  /// them are the name.  It can append bytes after the zero byte too.  The four bytes after a
  /// symbolic reference's marker, or a pointer's worth of them if it is an absolute reference,
  /// can have zero bytes in them.
  ///
  /// It returns nil if the name is longer than `buffer` has room for.
  static func readMangledName<Memory: DemanglerMemory>(
    from address: Memory.Address,
    memory: Memory,
    into buffer: inout OutputSpan<UInt8>
  ) throws(DemangleError) -> Int? {
    var current = address
    var payload = 0
    var scanned = buffer.count
    while true {
      var size = min(32, buffer.freeCapacity)
      if size <= 0 { return nil }
      let before = buffer.count
      // The memory may end before the chunk does: read less
      while true {
        do throws(MemoryError) {
          try memory.read(from: current, upTo: size, into: &buffer)
          break
        } catch {
          if buffer.count > before { buffer.removeLast(buffer.count - before) }
          if size == 1 { throw .unreadable }
          size = max(1, size / 2)
        }
      }
      let got = buffer.count - before
      if got == 0 { throw .unreadable }
      let bytes = buffer.span
      while scanned < bytes.count {
        let byte = bytes[scanned]
        if payload > 0 {
          payload -= 1
        } else if byte == 0 {
          return scanned
        } else if byte <= 0x17 {
          payload = 4
        } else if byte <= 0x1f {
          payload = memory.pointerSize
        }
        scanned += 1
      }
      current = memory.address(current, offsetBy: got)
    }
  }
}