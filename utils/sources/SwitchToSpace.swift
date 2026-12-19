// Shared: Agent CGEvent Comparable Data DisplaySpaces Log NotificationCenter NSScreen Permission SkyLightFramework
// Shared: WindowManagerOverlay

import AppKit

private enum Configuration {
  static let subsystem = "industries.britown.SwitchToSpace"
  static let spaceTransitionTimeout: Duration = .seconds(2)
  static let spaceTransitionPollInterval: Duration = .milliseconds(10)
}

private enum ScrollDirection {
  case natural
  case classic

  static let didChangeNotification = Notification.Name("SwipeScrollDirectionDidChangeNotification")

  private static let preferenceKey = "com.apple.swipescrolldirection"

  static var current: ScrollDirection {
    CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
    return CFPreferencesCopyAppValue(preferenceKey as CFString, kCFPreferencesAnyApplication) as? Bool ?? true
      ? .natural
      : .classic
  }
}

private struct IOFixedPoint: RawRepresentable {
  static let leastNonzeroMagnitude = IOFixedPoint(rawValue: 1)
  static let min = IOFixedPoint(rawValue: .min)
  static let max = IOFixedPoint(rawValue: .max)

  private static let fractionalBits = 16
  private static let scale = Double(1 << fractionalBits)

  let rawValue: IOFixed

  init(rawValue: IOFixed) {
    self.rawValue = rawValue
  }

  init(clamping value: Double) {
    let scaled = (value * Self.scale).rounded(.towardZero)
    self.rawValue = IOFixed(scaled.clamped(to: Double(IOFixed.min)...Double(IOFixed.max)))
  }

  static prefix func - (value: IOFixedPoint) -> IOFixedPoint {
    return IOFixedPoint(rawValue: value.rawValue == .min ? .max : -value.rawValue)
  }
}

private struct DockSwipeEvent {
  private static let payloadSize = 0x44
  private static let payloadSizeWithVelocity = 0x60
  private static let cgEventDataKey: UInt16 = 0x106d
  private static let dockSwipeEventSize: UInt32 = 0x28
  private static let velocityEventSize: UInt32 = 0x1c
  private static let dockSwipeFlavor: UInt16 = 3
  private static let dockSwipePositionX = IOFixedPoint(clamping: 0.1)

  private enum Offset {
    static let timestamp = 0x00
    static let eventCount = 0x18
    static let dockSwipeEventSize = 0x1c
    static let dockSwipeEventType = 0x20
    static let dockSwipeOptions = 0x24
    static let dockSwipePositionX = 0x2c
    static let dockSwipeMotion = 0x3c
    static let dockSwipeFlavor = 0x3e
    static let dockSwipeProgress = 0x40
    static let velocityEventSize = 0x44
    static let velocityEventType = 0x48
    static let velocityEventDepth = 0x50
    static let velocityX = 0x54
  }

  private var bytes: [UInt8]

  var cgEvent: CGEvent? {
    guard let event = CGEvent(source: nil) else {
      return nil
    }

    event.cgsEventType = .dockControl

    guard var eventData = event.data as Data? else {
      return nil
    }

    eventData.appendBigEndian(UInt16(bytes.count))
    eventData.appendBigEndian(Self.cgEventDataKey)
    eventData.append(contentsOf: bytes)

    return CGEvent(withDataAllocator: nil, data: eventData as CFData)
  }

  init(
    timestamp: UInt64 = mach_absolute_time(),
    phase gesturePhase: CGGesturePhase,
    progress dockSwipeProgress: IOFixedPoint,
    velocityX: IOFixedPoint? = nil
  ) {
    self.bytes = [UInt8](repeating: 0, count: velocityX == nil ? Self.payloadSize : Self.payloadSizeWithVelocity)

    setValue(timestamp, at: Offset.timestamp)
    setValue(UInt32(velocityX == nil ? 1 : 2), at: Offset.eventCount)
    setValue(Self.dockSwipeEventSize, at: Offset.dockSwipeEventSize)
    setValue(IOHIDEventType.dockSwipe.rawValue, at: Offset.dockSwipeEventType)
    setValue(gesturePhase.rawValue << 24, at: Offset.dockSwipeOptions)
    setValue(Self.dockSwipePositionX.rawValue, at: Offset.dockSwipePositionX)
    setValue(IOHIDGestureMotion.horizontal.rawValue, at: Offset.dockSwipeMotion)
    setValue(Self.dockSwipeFlavor, at: Offset.dockSwipeFlavor)
    setValue(dockSwipeProgress.rawValue, at: Offset.dockSwipeProgress)

    if let velocityX {
      setValue(Self.velocityEventSize, at: Offset.velocityEventSize)
      setValue(IOHIDEventType.velocity.rawValue, at: Offset.velocityEventType)
      setValue(UInt32(1), at: Offset.velocityEventDepth)
      setValue(velocityX.rawValue, at: Offset.velocityX)
    }
  }

  private mutating func setValue<T: FixedWidthInteger>(_ value: T, at offset: Int) {
    bytes.withUnsafeMutableBytes { $0.storeBytes(of: value.littleEndian, toByteOffset: offset, as: T.self) }
  }
}

@MainActor
private final class SpaceSwitcher: AgentController {
  enum Command: AgentCommand {
    case left
    case right
    case space(Int)

    static let validSpaceRange = 1...9

    static var allCases: [Command] { [.left, .right] + validSpaceRange.map { .space($0) } }

    var rawValue: String {
      switch self {
      case .left: "left"
      case .right: "right"
      case .space(let number): String(number)
      }
    }

    init?(rawValue: String) {
      switch rawValue {
      case "left":
        self = .left

      case "right":
        self = .right

      default:
        guard let number = Int(rawValue), Self.validSpaceRange.contains(number) else {
          return nil
        }

        self = .space(number)
      }
    }
  }

  private enum Direction {
    case left
    case right
  }

  private struct SwitchRequest {
    let displayIdentifier: DisplayIdentifier
    let targetSpaceID: SpaceID
  }

  private enum SwitchError: Error, LocalizedError {
    case failedToCreateEvent
    case timedOut

    var errorDescription: String? {
      switch self {
      case .failedToCreateEvent: "Failed to create Dock swipe event."
      case .timedOut: "Timed out waiting for space switch."
      }
    }
  }

  private let spaceTransitionTimeout: Duration
  private let spaceTransitionPollInterval: Duration
  private let skyLightFramework: SkyLightFramework
  private var scrollDirectionObservationTask: Task<Void, Never>?
  private var pendingSwitchRequest: SwitchRequest?
  private var switchTask: Task<Void, Never>?
  private var scrollDirection: ScrollDirection = .current
  private var timeoutCount = 0
  private var lastTimeoutDate: Date?

  private var isWindowManagerOverlaySuppressingDockSwipes: Bool {
    switch WindowManagerOverlay.onScreen {
    // App Exposé and Show Desktop don't switch spaces on Dock swipes.
    case .appExpose, .showDesktop: true
    case .missionControl, nil: false
    }
  }

  init(spaceTransitionTimeout: Duration, spaceTransitionPollInterval: Duration) throws {
    try Permission.systemAndAppProtectionOverride.ensureGranted()

    self.spaceTransitionTimeout = spaceTransitionTimeout
    self.spaceTransitionPollInterval = spaceTransitionPollInterval
    self.skyLightFramework = try SkyLightFramework()

    self.scrollDirectionObservationTask = DistributedNotificationCenter.default().observe(
      ScrollDirection.didChangeNotification,
      for: self
    ) { spaceSwitcher in
      spaceSwitcher.scrollDirection = .current
    }
  }

  isolated deinit {
    scrollDirectionObservationTask?.cancel()
    switchTask?.cancel()
  }

  func handleCommand(_ command: Command) {
    switch command {
    case .left: switchSpace(direction: .left)
    case .right: switchSpace(direction: .right)
    case .space(let number): switchToSpace(index: number - 1)
    }
  }

  func diagnosticLines() -> [String] {
    return [
      Permission.systemAndAppProtectionOverride.diagnosticLine,
      "Space switch in progress: \(switchTask != nil)",
      "Scroll direction: \(scrollDirection)",
      "Timeouts: \(timeoutCount)",
      "Last timeout: \(lastTimeoutDate?.formatted(.dateTime) ?? "never")"
    ]
  }

  private func switchSpace(direction: Direction) {
    guard let displaySpaces = displaySpacesContainingMouse() else {
      return
    }

    let pendingTargetSpaceIndex = pendingSwitchRequest.flatMap {
      $0.displayIdentifier == displaySpaces.displayIdentifier
        ? displaySpaces.spaceIDs.firstIndex(of: $0.targetSpaceID)
        : nil
    }

    guard let baseSpaceIndex = pendingTargetSpaceIndex ?? displaySpaces.currentSpaceIndex else {
      return
    }

    let offset = direction == .right ? 1 : -1
    let spaceCount = displaySpaces.spaceIDs.count

    requestSwitch(
      to: displaySpaces.spaceIDs[(baseSpaceIndex + offset + spaceCount) % spaceCount],
      on: displaySpaces.displayIdentifier
    )
  }

  private func switchToSpace(index spaceIndex: Int) {
    guard let displaySpaces = displaySpacesContainingMouse() else {
      return
    }

    guard displaySpaces.spaceIDs.indices.contains(spaceIndex) else {
      Log.info(
        "Ignoring request to switch to space \(spaceIndex + 1): display has \(displaySpaces.spaceIDs.count) spaces."
      )
      return
    }

    requestSwitch(to: displaySpaces.spaceIDs[spaceIndex], on: displaySpaces.displayIdentifier)
  }

  private func displaySpacesContainingMouse() -> DisplaySpaces? {
    return NSScreen.screenContainingMouse.flatMap { skyLightFramework.displaySpaces(for: $0) }
  }

  // Sends all swipes for a request at once, allowing the Dock to combine them into one transition. Waits for that
  // transition to finish before processing the latest request, coalescing rapid input without overlapping transitions.
  private func requestSwitch(to targetSpaceID: SpaceID, on displayIdentifier: DisplayIdentifier) {
    self.pendingSwitchRequest = SwitchRequest(displayIdentifier: displayIdentifier, targetSpaceID: targetSpaceID)

    guard switchTask == nil else {
      return
    }

    self.switchTask = Task { [weak self, skyLightFramework, spaceTransitionTimeout, spaceTransitionPollInterval] in
      defer {
        self?.pendingSwitchRequest = nil
        self?.switchTask = nil
      }

      while !Task.isCancelled {
        do {
          guard let switchRequest = try self?.postNextDockSwipeEvents() else {
            return
          }

          try await Self.waitForSpaceTransition(
            to: switchRequest.targetSpaceID,
            on: switchRequest.displayIdentifier,
            using: skyLightFramework,
            timeout: spaceTransitionTimeout,
            pollInterval: spaceTransitionPollInterval
          )

        } catch is CancellationError {
          return

        } catch {
          if case SwitchError.timedOut = error {
            self?.timeoutCount += 1
            self?.lastTimeoutDate = .now
          }

          Log.error(error.localizedDescription)

          return
        }
      }
    }
  }

  private func postNextDockSwipeEvents() throws(SwitchError) -> SwitchRequest? {
    guard
      let switchRequest = pendingSwitchRequest,
      !isWindowManagerOverlaySuppressingDockSwipes,
      NSScreen.screenContainingMouse?.displayIdentifier == switchRequest.displayIdentifier,
      let displaySpaces = skyLightFramework.displaySpaces(for: switchRequest.displayIdentifier),
      let currentSpaceIndex = displaySpaces.currentSpaceIndex,
      let targetSpaceIndex = displaySpaces.spaceIDs.firstIndex(of: switchRequest.targetSpaceID),
      currentSpaceIndex != targetSpaceIndex
    else {
      return nil
    }

    let isLeftwardSwipe = (currentSpaceIndex < targetSpaceIndex) == (scrollDirection == .natural)
    let progress = isLeftwardSwipe ? -IOFixedPoint.leastNonzeroMagnitude : IOFixedPoint.leastNonzeroMagnitude
    let velocityX = isLeftwardSwipe ? -IOFixedPoint.max : IOFixedPoint.max

    for _ in 0..<abs(targetSpaceIndex - currentSpaceIndex) {
      try post(DockSwipeEvent(phase: .began, progress: progress))

      do {
        try post(DockSwipeEvent(phase: .ended, progress: progress, velocityX: velocityX))
      } catch {
        try? post(DockSwipeEvent(phase: .cancelled, progress: progress))
        throw error
      }
    }

    return switchRequest
  }

  private func post(_ event: DockSwipeEvent) throws(SwitchError) {
    guard let cgEvent = event.cgEvent else {
      throw .failedToCreateEvent
    }

    cgEvent.post(tap: .cgSessionEventTap)
  }

  private static func waitForSpaceTransition(
    to targetSpaceID: SpaceID,
    on displayIdentifier: DisplayIdentifier,
    using skyLightFramework: SkyLightFramework,
    timeout: Duration,
    pollInterval: Duration
  ) async throws {
    let deadline = ContinuousClock.now + timeout

    while ContinuousClock.now < deadline {
      try await Task.sleep(for: pollInterval)

      if skyLightFramework.displaySpaces(for: displayIdentifier)?.currentSpaceID == targetSpaceID {
        return
      }
    }

    try Task.checkCancellation()

    throw SwitchError.timedOut
  }
}

@main
enum SwitchToSpace {
  static func main() {
    Agent.run(subsystem: Configuration.subsystem, activationPolicy: .prohibited) {
      return try SpaceSwitcher(
        spaceTransitionTimeout: Configuration.spaceTransitionTimeout,
        spaceTransitionPollInterval: Configuration.spaceTransitionPollInterval
      )
    }
  }
}
