// Shared: Comparable

import Darwin
import System

extension FileDescriptor {
  // Blocks the calling thread synchronously via `poll(2)`; avoid calling from Swift's cooperative thread pool. Returns
  // `true` when data or EOF (`POLLIN`/`POLLHUP`) is ready for a non-blocking read.
  func waitUntilReadable(timeout: Duration) -> Bool {
    let deadline = ContinuousClock.now + timeout

    var pollDescriptor = pollfd(fd: rawValue, events: Int16(POLLIN), revents: 0)
    var remainingTime = timeout

    while true {
      let timeoutMilliseconds = Int32(
        (remainingTime / .milliseconds(1)).rounded(.up).clamped(to: 0...Double(Int32.max))
      )

      let result = poll(&pollDescriptor, 1, timeoutMilliseconds)

      if result >= 0 {
        return result > 0 && (pollDescriptor.revents & Int16(POLLIN | POLLHUP)) != 0
      }

      guard errno == EINTR else {
        return false
      }

      remainingTime = deadline - .now

      guard remainingTime > .zero else {
        return false
      }
    }
  }

  func read(appendingTo bytes: inout [UInt8], maximumByteCount: Int = 256) throws -> Int {
    guard maximumByteCount > 0 else {
      return 0
    }

    return try withUnsafeTemporaryAllocation(byteCount: maximumByteCount, alignment: 1) { buffer in
      let bytesRead = try read(into: buffer)

      bytes.append(contentsOf: buffer[..<bytesRead])

      return bytesRead
    }
  }

  func writeLine(_ text: String) {
    _ = try? writeAll("\(text)\n".utf8)
  }
}
