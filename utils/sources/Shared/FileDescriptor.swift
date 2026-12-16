import System

extension FileDescriptor {
  func writeLine(_ text: String) {
    _ = try? writeAll("\(text)\n".utf8)
  }
}
