import ApplicationServices

// swift-format-ignore: AlwaysUseLowerCamelCase
@_silgen_name("GetProcessForPID")
private func GetProcessForPID(
  _ processIdentifier: pid_t,
  _ processSerialNumber: UnsafeMutablePointer<ProcessSerialNumber>
) -> OSStatus

// swift-format-ignore: AlwaysUseLowerCamelCase
@_silgen_name("SameProcess")
private func SameProcess(
  _ firstProcessSerialNumber: UnsafePointer<ProcessSerialNumber>,
  _ secondProcessSerialNumber: UnsafePointer<ProcessSerialNumber>,
  _ isSameProcess: UnsafeMutablePointer<DarwinBoolean>
) -> OSStatus

extension ProcessSerialNumber {
  init?(processIdentifier: pid_t) {
    self.init()

    guard GetProcessForPID(processIdentifier, &self) == noErr else {
      return nil
    }
  }

  // Resolves special values such as `kCurrentProcess`, which comparing the fields directly would not.
  func isSameProcess(as other: ProcessSerialNumber) -> Bool {
    var firstProcessSerialNumber = self
    var secondProcessSerialNumber = other
    var isSameProcess: DarwinBoolean = false

    return SameProcess(&firstProcessSerialNumber, &secondProcessSerialNumber, &isSameProcess) == noErr
      && isSameProcess.boolValue
  }
}
