// Shared: CGError SkyLightFramework

import CoreGraphics
import Foundation
import Synchronization

struct SkyLightEvent: Sendable {
  let type: SLSEventType

  private let payload: [UInt8]

  fileprivate init(type: SLSEventType, payload: [UInt8]) {
    self.type = type
    self.payload = payload
  }

  func load<Value: BitwiseCopyable>(fromByteOffset offset: Int = 0, as type: Value.Type) -> Value? {
    guard offset >= 0, payload.count - offset >= MemoryLayout<Value>.size else {
      return nil
    }

    return payload.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: type) }
  }
}

enum SkyLightEventMonitor {
  enum Error: Swift.Error, LocalizedError {
    case failedToRegisterForNotifications(eventType: SLSEventType, underlyingError: CGError)

    var errorDescription: String? {
      switch self {
      case .failedToRegisterForNotifications(let eventType, let underlyingError):
        "Failed to register for '\(eventType)' notifications: \(underlyingError.localizedDescription)"
      }
    }
  }

  struct Subscription: ~Copyable {
    let events: AsyncStream<SkyLightEvent>

    private let eventTypes: Set<SLSEventType>
    private let token: Int
    private let skyLightFramework: SkyLightFramework

    fileprivate init(
      events: AsyncStream<SkyLightEvent>,
      eventTypes: Set<SLSEventType>,
      token: Int,
      skyLightFramework: SkyLightFramework
    ) {
      self.events = events
      self.eventTypes = eventTypes
      self.token = token
      self.skyLightFramework = skyLightFramework
    }

    deinit {
      let continuation = continuationRegistry.withLock { $0.continuations.removeValue(forKey: token) }

      unregisterNotifyProc(
        for: eventTypes,
        context: UnsafeMutableRawPointer(bitPattern: token),
        using: skyLightFramework
      )
      continuation?.finish()
    }

    consuming func invalidate() {
      _ = consume self
    }
  }

  private struct ContinuationRegistry {
    var nextToken = 1
    var continuations: [Int: AsyncStream<SkyLightEvent>.Continuation] = [:]
  }

  // Pass an integer token instead of a raw heap pointer so an in-flight SkyLight callback on another thread can never
  // dereference freed memory during teardown.
  private static let continuationRegistry = Mutex(ContinuationRegistry())

  private static let notifyProc: SLSNotifyProc = { eventType, data, dataLength, context in
    guard
      let eventType = SLSEventType(rawValue: eventType),
      let context,
      let continuation = continuationRegistry.withLock({ $0.continuations[Int(bitPattern: context)] })
    else {
      return
    }

    let payload = data.map { [UInt8](UnsafeRawBufferPointer(start: $0, count: Int(dataLength))) } ?? []
    continuation.yield(SkyLightEvent(type: eventType, payload: payload))
  }

  static func subscribe(
    to eventTypes: Set<SLSEventType>,
    using skyLightFramework: SkyLightFramework
  ) throws(Error) -> Subscription {
    let (stream, continuation) = AsyncStream.makeStream(of: SkyLightEvent.self)

    let token = continuationRegistry.withLock { registry in
      let token = registry.nextToken
      registry.nextToken += 1
      registry.continuations[token] = continuation

      return token
    }

    let context = UnsafeMutableRawPointer(bitPattern: token)

    var registeredEventTypes: [SLSEventType] = []

    for eventType in eventTypes {
      do {
        try skyLightFramework.registerNotifyProc(notifyProc, for: eventType, context: context)
      } catch {
        continuationRegistry.withLock { $0.continuations[token] = nil }
        unregisterNotifyProc(for: registeredEventTypes, context: context, using: skyLightFramework)

        throw .failedToRegisterForNotifications(eventType: eventType, underlyingError: error)
      }

      registeredEventTypes.append(eventType)
    }

    return Subscription(
      events: stream,
      eventTypes: eventTypes,
      token: token,
      skyLightFramework: skyLightFramework
    )
  }

  private static func unregisterNotifyProc(
    for eventTypes: some Sequence<SLSEventType>,
    context: UnsafeMutableRawPointer?,
    using skyLightFramework: SkyLightFramework
  ) {
    for eventType in eventTypes {
      try? skyLightFramework.removeNotifyProc(notifyProc, for: eventType, context: context)
    }
  }
}
