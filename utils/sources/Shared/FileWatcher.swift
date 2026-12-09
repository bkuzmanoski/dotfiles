import CoreServices
import Foundation

enum FileWatcher {
  enum Error: Swift.Error, LocalizedError {
    case failedToCreateEventStream(path: String)
    case failedToStartEventStream(path: String)

    var errorDescription: String? {
      switch self {
      case .failedToCreateEventStream(let path):
        "Failed to create file watcher event stream for '\(path)'."

      case .failedToStartEventStream(let path):
        "Failed to start file watcher event stream for '\(path)'."
      }
    }
  }

  private final class EventHandler: Sendable {
    let path: String
    let continuation: AsyncStream<Void>.Continuation

    init(path: String, continuation: AsyncStream<Void>.Continuation) {
      self.path = path
      self.continuation = continuation
    }
  }

  static func changes(
    to url: URL,
    latency: Duration = .milliseconds(200),
    dispatchQueue: DispatchQueue = .main
  ) throws(Error) -> AsyncStream<Void> {
    precondition(dispatchQueue is DispatchSerialQueue, "dispatchQueue must be a serial queue")

    let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    let resolvedURL = url.resolvingSymlinksInPath()
    let resolvedPath = resolvedURL.path(percentEncoded: false)
    let handler = Unmanaged.passRetained(EventHandler(path: resolvedPath, continuation: continuation))

    var context = FSEventStreamContext(
      version: 0,
      info: handler.toOpaque(),
      retain: nil,
      release: { info in
        guard let info else {
          return
        }

        Unmanaged<EventHandler>.fromOpaque(info).release()
      },
      copyDescription: nil
    )

    guard
      let eventStream = FSEventStreamCreate(
        nil,
        { _, info, eventCount, eventPaths, _, _ in
          guard let info else {
            return
          }

          let handler = Unmanaged<EventHandler>.fromOpaque(info).takeUnretainedValue()
          let paths = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue() as? [String] ?? []

          if paths.prefix(eventCount).contains(handler.path) {
            handler.continuation.yield()
          }
        },
        &context,
        [resolvedURL.deletingLastPathComponent().path(percentEncoded: false)] as CFArray,
        FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
        latency / .seconds(1),
        FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes)
      )
    else {
      handler.release()
      throw .failedToCreateEventStream(path: resolvedPath)
    }

    nonisolated(unsafe) let unsafeEventStream = eventStream

    FSEventStreamSetDispatchQueue(unsafeEventStream, dispatchQueue)

    guard FSEventStreamStart(unsafeEventStream) else {
      FSEventStreamInvalidate(unsafeEventStream)
      FSEventStreamRelease(unsafeEventStream)

      throw .failedToStartEventStream(path: resolvedPath)
    }

    continuation.onTermination = { _ in
      dispatchQueue.async {
        FSEventStreamStop(unsafeEventStream)
        FSEventStreamInvalidate(unsafeEventStream)
        FSEventStreamRelease(unsafeEventStream)
      }
    }

    return stream
  }
}
