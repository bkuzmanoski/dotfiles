import Foundation
import Synchronization

final class ProcessLineStream: Sendable {
  var standardOutputLines: AsyncLineSequence<FileHandle.AsyncBytes> { standardOutputFileHandle.bytes.lines }
  var standardErrorLines: AsyncLineSequence<FileHandle.AsyncBytes>? { standardErrorFileHandle?.bytes.lines }

  private let standardOutputFileHandle: FileHandle
  private let standardErrorFileHandle: FileHandle?
  private let process: Mutex<Process?>

  init(executableURL: URL, arguments: [String] = [], shouldCaptureStandardError: Bool = false) throws {
    let process = Process()
    let standardOutputPipe = Pipe()
    let standardErrorPipe = shouldCaptureStandardError ? Pipe() : nil

    process.executableURL = executableURL
    process.arguments = arguments
    process.standardOutput = standardOutputPipe
    process.standardError = standardErrorPipe ?? FileHandle.nullDevice

    try process.run()

    self.standardOutputFileHandle = standardOutputPipe.fileHandleForReading
    self.standardErrorFileHandle = standardErrorPipe?.fileHandleForReading
    self.process = Mutex(process)
  }

  deinit {
    terminate()
  }

  // Terminates the child process synchronously so clean shutdowns don't orphan it before `exit`.
  func terminate() {
    if let process = self.process.withLock({ $0.take() }), process.isRunning {
      process.terminate()
    }
  }
}
