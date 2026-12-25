import Foundation
import Synchronization
import System

final class ProcessLineStream: Sendable {
  enum Line: Sendable, Equatable {
    case standardOutput(String)
    case standardError(String)
  }

  struct Lines: AsyncSequence, Sendable {
    struct AsyncIterator: AsyncIteratorProtocol {
      private let owner: ProcessLineStream
      private var readyChannelIterator: AsyncStream<ChannelKind>.AsyncIterator

      fileprivate init(owner: ProcessLineStream) {
        self.owner = owner
        self.readyChannelIterator = owner.readyChannels.makeAsyncIterator()
      }

      mutating func next() async throws(Errno) -> Line? {
        while true {
          guard !Task.isCancelled else {
            owner.terminate()
            return nil
          }

          if let line = owner.nextPendingLine() {
            return line
          }

          let channelKind = await withTaskCancellationHandler {
            await readyChannelIterator.next()
          } onCancel: { [owner] in
            owner.terminate()
          }

          guard let channelKind else {
            return nil
          }

          try owner.readChunk(from: channelKind)
        }
      }
    }

    private let owner: ProcessLineStream

    fileprivate init(owner: ProcessLineStream) {
      self.owner = owner
    }

    func makeAsyncIterator() -> AsyncIterator {
      return AsyncIterator(owner: owner)
    }
  }

  private struct LineFramer {
    private static let lineFeed: UInt8 = 0x0A
    private static let carriageReturn: UInt8 = 0x0D
    private static let maximumRetainedIncompleteLineCapacity = 8_192

    private var incompleteLine: [UInt8] = []

    mutating func append(_ chunk: ArraySlice<UInt8>, yieldLine: (String) -> Void) {
      var sliceStart = chunk.startIndex

      for index in chunk.indices where chunk[index] == Self.lineFeed {
        let lineSlice = chunk[sliceStart..<index]

        if incompleteLine.isEmpty {
          yieldLine(Self.decodeTerminatedLine(lineSlice))
        } else {
          incompleteLine.append(contentsOf: lineSlice)
          yieldLine(Self.decodeTerminatedLine(incompleteLine[...]))
          incompleteLine.removeAll(
            keepingCapacity: incompleteLine.capacity <= Self.maximumRetainedIncompleteLineCapacity
          )
        }

        sliceStart = chunk.index(after: index)
      }

      if sliceStart < chunk.endIndex {
        self.incompleteLine.append(contentsOf: chunk[sliceStart...])
      }
    }

    mutating func finish(yieldLine: (String) -> Void) {
      guard !incompleteLine.isEmpty else {
        return
      }

      // Keep a trailing carriage return, as it is only part of a line ending when followed by a line feed.
      yieldLine(String(decoding: incompleteLine, as: UTF8.self))

      self.incompleteLine = []
    }

    private static func decodeTerminatedLine(_ bytes: ArraySlice<UInt8>) -> String {
      let trimmedBytes = bytes.last == carriageReturn ? bytes.dropLast() : bytes
      return String(decoding: trimmedBytes, as: UTF8.self)
    }
  }

  private enum ChannelKind {
    case standardOutput
    case standardError

    func line(_ text: String) -> Line {
      switch self {
      case .standardOutput: .standardOutput(text)
      case .standardError: .standardError(text)
      }
    }
  }

  // Owns the parent's end of a captured pipe; destroying the channel cancels its read source and closes the pipe.
  private struct Channel: ~Copyable {
    enum ReadResult {
      case lines([Line])
      case wouldBlock
      case endOfFile([Line])
    }

    private let kind: ChannelKind
    private let fileDescriptor: FileDescriptor
    private let readSource: any DispatchSourceRead
    private var isSuspended = false
    private var lineFramer = LineFramer()
    private var readBuffer: [UInt8]

    init(
      kind: ChannelKind,
      fileHandle: FileHandle,
      readBufferSize: Int,
      dispatchQueue: DispatchQueue,
      onReadable: @escaping @Sendable () -> Void
    ) {
      let readSource = DispatchSource.makeReadSource(fileDescriptor: fileHandle.fileDescriptor, queue: dispatchQueue)
      readSource.setEventHandler(handler: onReadable)

      readSource.setCancelHandler {
        // Close the handle only after kqueue deregisters its descriptor, avoiding descriptor-reuse races.
        try? fileHandle.close()
      }

      self.kind = kind
      self.fileDescriptor = FileDescriptor(rawValue: fileHandle.fileDescriptor)
      self.readSource = readSource
      self.readBuffer = [UInt8](repeating: 0, count: readBufferSize)

      readSource.resume()
    }

    deinit {
      // Resume before cancelling, as releasing a suspended dispatch source crashes.
      if isSuspended {
        readSource.resume()
      }

      readSource.cancel()
    }

    mutating func readChunk() throws(Errno) -> ReadResult {
      let bytesRead: Int

      do {
        bytesRead = try readBuffer.withUnsafeMutableBytes { buffer in
          try fileDescriptor.read(into: buffer)
        }

      } catch Errno.wouldBlock, Errno.resourceTemporarilyUnavailable {
        return .wouldBlock

      } catch let error as Errno {
        throw error

      } catch {
        throw .ioError
      }

      var lines: [Line] = []

      if bytesRead > 0 {
        lineFramer.append(readBuffer[..<bytesRead]) {
          lines.append(kind.line($0))
        }

        return .lines(lines)
      }

      lineFramer.finish {
        lines.append(kind.line($0))
      }

      return .endOfFile(lines)
    }

    mutating func suspend() -> Bool {
      guard !isSuspended else {
        return false
      }

      self.isSuspended = true

      readSource.suspend()

      return true
    }

    mutating func resume() {
      guard isSuspended else {
        return
      }

      self.isSuspended = false

      readSource.resume()
    }
  }

  private struct State: ~Copyable {
    enum ReadOutcome {
      case continued
      case finished
      case failed(Errno)
    }

    var process: Process?
    // `nil` once closed, or if never captured.
    var standardOutput: Channel?
    var standardError: Channel?

    private var pendingLines: ArraySlice<Line> = []

    init(process: Process) {
      self.process = process
    }

    mutating func popPendingLine() -> Line? {
      let line = pendingLines.popFirst()

      // `popFirst()` keeps popped lines alive in the slice's storage, so release it once drained rather than holding the
      // last chunk while idle.
      if pendingLines.isEmpty {
        self.pendingLines = []
      }

      return line
    }

    mutating func suspendChannel(_ channelKind: ChannelKind) -> Bool {
      switch channelKind {
      case .standardOutput: standardOutput?.suspend() ?? false
      case .standardError: standardError?.suspend() ?? false
      }
    }

    mutating func readChunk(from channelKind: ChannelKind) -> ReadOutcome {
      do throws(Errno) {
        switch channelKind {
        case .standardOutput: try Self.readChunk(from: &standardOutput, into: &pendingLines)
        case .standardError: try Self.readChunk(from: &standardError, into: &pendingLines)
        }
      } catch {
        terminate()
        return .failed(error)
      }

      return standardOutput == nil && standardError == nil ? .finished : .continued
    }

    mutating func terminate() {
      if let process = process.take(), process.isRunning {
        process.terminate()
      }

      self.standardOutput = nil
      self.standardError = nil
      self.pendingLines = []
    }

    private static func readChunk(
      from channel: inout Channel?,
      into pendingLines: inout ArraySlice<Line>
    ) throws(Errno) {
      // The channel may have closed after signalling readiness.
      guard let result = try channel?.readChunk() else {
        return
      }

      switch result {
      case .lines(let lines):
        append(lines, to: &pendingLines)
        channel?.resume()

      case .wouldBlock:
        channel?.resume()

      case .endOfFile(let lines):
        // Leave the child process running so it can exit naturally after closing stdout/stderr unless `terminate()` is
        // called.
        append(lines, to: &pendingLines)
        channel = nil
      }
    }

    private static func append(_ lines: [Line], to pendingLines: inout ArraySlice<Line>) {
      // Chunks are normally only read once drained, so adopt the array's storage instead of copying it.
      if pendingLines.isEmpty {
        pendingLines = lines[...]
      } else {
        pendingLines += lines
      }
    }
  }

  // Splits lines on LF and CRLF while preserving empty lines, reading one chunk on demand so backpressure flows
  // through the OS pipes (an individual unterminated line is still buffered until a newline or EOF).
  //
  // Iteration ends with `nil` once every captured pipe reaches EOF, or after `terminate()`; thrown errors report pipe
  // read failures. Capturing stderr therefore keeps iteration waiting for as long as the child process holds it open,
  // even after stdout closes.
  //
  // Cancelling the iterating task terminates the stream when `next()` is waiting or next called. A task cancelled inside
  // its loop body that exits without requesting another line leaves the stream alive, so callers that need prompt
  // cleanup should also call `terminate()`.
  //
  // Unread lines are held by the stream, so a later loop continues where an earlier one stopped, but only one task may
  // iterate at a time. `Lines` and its iterator retain the stream so inline iteration
  // (`for try await line in try ProcessLineStream(...).lines`) keeps the child process alive.
  var lines: Lines { Lines(owner: self) }

  // Unbounded is safe here: each channel suspends its read source before yielding, so at most one readiness token per
  // channel can be queued at once.
  private let readyChannels: AsyncStream<ChannelKind>
  private let readyChannelContinuation: AsyncStream<ChannelKind>.Continuation
  private let state: Mutex<State>

  init(
    executableURL: URL,
    arguments: [String] = [],
    capturingStandardError shouldCaptureStandardError: Bool = false,
    readBufferSize: Int = 4_096
  ) throws {
    precondition(readBufferSize > 0, "Read buffer size must be positive")

    let standardOutputPipe = Pipe()
    let standardErrorPipe = shouldCaptureStandardError ? Pipe() : nil

    // Enable non-blocking reads before spawning the child so a setup failure doesn't leave a running process and reads
    // held under the state mutex never block.
    try Self.enableNonBlockingMode(on: standardOutputPipe)
    try standardErrorPipe.map(Self.enableNonBlockingMode)

    let process = Process()
    process.executableURL = executableURL
    process.arguments = arguments
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = standardOutputPipe
    process.standardError = standardErrorPipe ?? FileHandle.nullDevice

    try process.run()

    // Close the parent's write ends immediately so EOF arrives as soon as the child closes its descriptors.
    try? standardOutputPipe.fileHandleForWriting.close()
    try? standardErrorPipe?.fileHandleForWriting.close()

    let (readyChannels, readyChannelContinuation) = AsyncStream.makeStream(of: ChannelKind.self)

    self.readyChannels = readyChannels
    self.readyChannelContinuation = readyChannelContinuation
    self.state = Mutex(State(process: process))

    let dispatchQueue = DispatchQueue(label: "ProcessLineStream")

    // Create channels under the mutex so readiness can't be signalled before they are stored.
    state.withLock { state in
      state.standardOutput = Channel(
        kind: .standardOutput,
        fileHandle: standardOutputPipe.fileHandleForReading,
        readBufferSize: readBufferSize,
        dispatchQueue: dispatchQueue
      ) { [weak self] in
        self?.signalReadiness(of: .standardOutput)
      }

      if let standardErrorPipe {
        state.standardError = Channel(
          kind: .standardError,
          fileHandle: standardErrorPipe.fileHandleForReading,
          readBufferSize: readBufferSize,
          dispatchQueue: dispatchQueue
        ) { [weak self] in
          self?.signalReadiness(of: .standardError)
        }
      }
    }
  }

  deinit {
    terminate()
  }

  // Synchronously terminates the child process so shutdown does not orphan it before `exit`, closes both channels, and
  // ends any awaiting consumer.
  func terminate() {
    state.withLock { $0.terminate() }
    readyChannelContinuation.finish()
  }

  private func nextPendingLine() -> Line? {
    return state.withLock { $0.popPendingLine() }
  }

  private func signalReadiness(of channelKind: ChannelKind) {
    if state.withLock({ $0.suspendChannel(channelKind) }) {
      readyChannelContinuation.yield(channelKind)
    }
  }

  private func readChunk(from channelKind: ChannelKind) throws(Errno) {
    switch state.withLock({ $0.readChunk(from: channelKind) }) {
    case .continued:
      break

    case .finished:
      readyChannelContinuation.finish()

    case .failed(let error):
      readyChannelContinuation.finish()
      throw error
    }
  }

  private static func enableNonBlockingMode(on pipe: Pipe) throws(Errno) {
    let fileDescriptor = pipe.fileHandleForReading.fileDescriptor
    let flags = fcntl(fileDescriptor, F_GETFL)

    guard flags >= 0 else {
      throw Errno(rawValue: errno)
    }

    guard fcntl(fileDescriptor, F_SETFL, flags | O_NONBLOCK) >= 0 else {
      throw Errno(rawValue: errno)
    }
  }
}
