// Shared: Log NotificationCenter Permission

import AppKit

@MainActor
final class EventTap {
  enum Error: Swift.Error, LocalizedError {
    case failedToCreateEventTap
    case failedToCreateRunLoopSource

    var errorDescription: String? {
      switch self {
      case .failedToCreateEventTap: "Failed to create event tap."
      case .failedToCreateRunLoopSource: "Failed to create run loop source for event tap."
      }
    }
  }

  var eventHandler: ((CGEvent) -> Bool)?
  var eventObserver: ((CGEvent) -> Void)?
  var interruptionHandler: (() -> Void)?

  var isEnabled = false {
    didSet {
      if let tap, CGEvent.tapIsEnabled(tap: tap.machPort) != isEnabled {
        CGEvent.tapEnable(tap: tap.machPort, enable: isEnabled)
      }

      if isEnabled, !isActive {
        restoreTap()
      }
    }
  }

  var diagnosticLines: [String] {
    [
      "Event tap active: \(isActive)",
      "Event tap Mach port valid: \(isMachPortValid)"
    ]
  }

  private static let restoreNotifications: [(center: NotificationCenter, name: Notification.Name)] = [
    (NSWorkspace.shared.notificationCenter, NSWorkspace.screensDidWakeNotification),
    (NSWorkspace.shared.notificationCenter, NSWorkspace.sessionDidBecomeActiveNotification),
    (DistributedNotificationCenter.default(), DistributedNotificationCenter.screenIsUnlockedNotification)
  ]

  private let location: CGEventTapLocation
  private let options: CGEventTapOptions
  private let eventMask: CGEventMask
  private var observationTasks: [Task<Void, Never>] = []
  private var tap: (machPort: CFMachPort, runLoopSource: CFRunLoopSource)?

  private var isActive: Bool { tap.map { CGEvent.tapIsEnabled(tap: $0.machPort) } ?? false }
  private var isMachPortValid: Bool { tap.map { CFMachPortIsValid($0.machPort) } ?? false }

  convenience init(location: CGEventTapLocation, filtering eventTypes: [CGEventType]) throws {
    try Permission.systemAndAppProtectionOverride.ensureGranted()
    try self.init(location: location, options: .defaultTap, eventTypes: eventTypes)
  }

  convenience init(location: CGEventTapLocation, observing eventTypes: [CGEventType]) throws {
    try Permission.inputMonitoring.ensureGranted()
    try self.init(location: location, options: .listenOnly, eventTypes: eventTypes)
  }

  private init(location: CGEventTapLocation, options: CGEventTapOptions, eventTypes: [CGEventType]) throws {
    self.location = location
    self.options = options
    self.eventMask = CGEventMask(eventTypes.reduce(0) { $0 | (1 << $1.rawValue) })

    try createTap()

    self.observationTasks = Self.restoreNotifications.map { notificationCenter, notificationName in
      notificationCenter.observe(notificationName, for: self) { eventTap in
        eventTap.restoreTapIfNeeded()
      }
    }
  }

  isolated deinit {
    for task in observationTasks {
      task.cancel()
    }

    destroyTap()
  }

  private func createTap() throws {
    destroyTap()

    guard
      let machPort = CGEvent.tapCreate(
        tap: location,
        place: .headInsertEventTap,
        options: options,
        eventsOfInterest: eventMask,
        callback: { _, _, event, refcon in
          guard let refcon else {
            return Unmanaged.passUnretained(event)
          }

          return MainActor.assumeIsolated {
            Unmanaged<EventTap>.fromOpaque(refcon).takeUnretainedValue().handleEvent(event)
          }
            ? nil
            : Unmanaged.passUnretained(event)
        },
        userInfo: Unmanaged.passUnretained(self).toOpaque()
      )
    else {
      throw Error.failedToCreateEventTap
    }

    guard let runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, machPort, 0) else {
      CFMachPortInvalidate(machPort)
      throw Error.failedToCreateRunLoopSource
    }

    CGEvent.tapEnable(tap: machPort, enable: isEnabled)
    CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)

    self.tap = (machPort: machPort, runLoopSource: runLoopSource)
  }

  private func destroyTap() {
    if let tap {
      if CGEvent.tapIsEnabled(tap: tap.machPort) {
        CGEvent.tapEnable(tap: tap.machPort, enable: false)
      }

      CFRunLoopRemoveSource(CFRunLoopGetMain(), tap.runLoopSource, .commonModes)
      CFMachPortInvalidate(tap.machPort)
    }

    self.tap = nil
  }

  private func restoreTapIfNeeded() {
    if isEnabled, !isActive {
      restoreTap()
    }
  }

  private func restoreTap() {
    if let tap, CFMachPortIsValid(tap.machPort) {
      CGEvent.tapEnable(tap: tap.machPort, enable: true)

      if isActive {
        Log.info("Event tap re-enabled.")
        interruptionHandler?()

        return
      }
    }

    do {
      try createTap()
    } catch {
      Log.error("Failed to recreate event tap: \(error.localizedDescription)")
      return
    }

    guard isActive else {
      Log.error("Recreated event tap is not active.")
      return
    }

    Log.info("Event tap recreated.")
    interruptionHandler?()
  }

  private func handleEvent(_ event: CGEvent) -> Bool {
    switch event.type {
    case .tapDisabledByTimeout, .tapDisabledByUserInput:
      if let tap, isEnabled {
        CGEvent.tapEnable(tap: tap.machPort, enable: true)
      }

      if isEnabled, !isActive {
        Log.info("Event tap disabled (\(event.type == .tapDisabledByTimeout ? "timeout" : "user input")).")

        Task { [weak self] in
          self?.restoreTapIfNeeded()
        }
      }

      interruptionHandler?()

      return false

    default:
      eventObserver?(event)
      return eventHandler?(event) == true && options != .listenOnly
    }
  }
}
