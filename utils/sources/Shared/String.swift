extension String {
  init(nulTerminatedBytes bytes: UnsafeRawBufferPointer) {
    self.init(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
  }

  init<Value>(nulTerminatedBytesOf value: Value) {
    self = withUnsafeBytes(of: value) { String(nulTerminatedBytes: $0) }
  }
}
