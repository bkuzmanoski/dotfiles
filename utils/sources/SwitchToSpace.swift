// Shared: Accessibility Agent CGError CGEvent Comparable Data DisplaySpaces Log NotificationCenter NSScreen Permission
// Shared: ProcessSerialNumber SkyLightFramework WindowManagerOverlay

import AppKit

// swift-format-ignore: AlwaysUseLowerCamelCase
@_silgen_name("CoreDockSendDragWindowMessage")
private func CoreDockSendDragWindowMessage(_ message: CInt, _ windowID: CGWindowID) -> CGError

private enum Configuration {
  static let subsystem = "industries.britown.SwitchToSpace"
}

private enum ScrollDirection {
  case natural
  case classic

  static let didChangeNotification = Notification.Name("SwipeScrollDirectionDidChangeNotification")

  private static let preferenceKey = "com.apple.swipescrolldirection"

  static func current() -> ScrollDirection {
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

  let rawValue: IOFixed

  private static let fractionalBits = 16
  private static let scale = Double(1 << fractionalBits)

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

  private static let payloadSize = 0x44
  private static let payloadSizeWithVelocity = 0x60
  private static let cgEventDataKey: UInt16 = 0x106d
  private static let dockSwipeEventSize: UInt32 = 0x28
  private static let velocityEventSize: UInt32 = 0x1c
  private static let dockSwipeFlavor: UInt16 = 3
  private static let dockSwipePositionX = IOFixedPoint(clamping: 0.1)

  private var bytes: [UInt8]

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

// Synthetic symbolic-hotkey press event as delivered by the window server. Posted directly to the Dock, it switches to
// the target user space without requiring the system keyboard shortcut to be enabled or assigned.
private struct DockDesktopSwitchEvent {
  let desktopNumber: Int

  var cgEvent: CGEvent? {
    guard let event = CGEvent(source: nil) else {
      return nil
    }

    let hotKeyIdentifier =
      Self.firstDesktopHotKeyIdentifier + (desktopNumber - 1) * Self.desktopHotKeyIdentifierStride

    event.type = .systemDefined
    event.setIntegerValueField(Self.subtypeField, value: Self.hotKeyPressedSubtype)
    event.setIntegerValueField(Self.hotKeyIdentifierField, value: Int64(hotKeyIdentifier))

    return event
  }

  private static let supportedDesktopRange = 1...16
  private static let subtypeField = CGEventField(rawValue: 83)!
  private static let hotKeyIdentifierField = CGEventField(rawValue: 100)!
  private static let hotKeyPressedSubtype: Int64 = 6
  // Dock-internal hotkey IDs. The ID after each desktop's is a variant of the same switch.
  private static let firstDesktopHotKeyIdentifier = 175
  private static let desktopHotKeyIdentifierStride = 2

  init?(desktopNumber: Int) {
    guard Self.supportedDesktopRange.contains(desktopNumber) else {
      return nil
    }

    self.desktopNumber = desktopNumber
  }
}

private struct DockWindowDrag: ~Copyable {
  private enum Message: CInt {
    case start = 1
    case end = 2
  }

  private let windowID: CGWindowID

  init(windowID: CGWindowID) throws(CGError) {
    let error = Self.send(.start, windowID: windowID)

    guard error == .success else {
      // The Dock may have started the drag even if its reply timed out.
      Self.endDrag(windowID: windowID)
      throw error
    }

    self.windowID = windowID
  }

  deinit {
    Self.endDrag(windowID: windowID)
  }

  // While a drag is active, the Dock ignores Dock swipe events, even after the process that started the drag exits.
  // Passing `kCGNullWindowID` ends any drag still active from a process that exited without cleanup.
  static func endOrphanedDrag() {
    endDrag(windowID: kCGNullWindowID)
  }

  private static func endDrag(windowID: CGWindowID) {
    let error = send(.end, windowID: windowID)

    guard error != .success else {
      return
    }

    Log.error("Failed to end Dock window drag, retrying: \(error.localizedDescription)")

    let retryError = send(.end, windowID: kCGNullWindowID)

    if retryError != .success {
      Log.error("Failed to end Dock window drag, space switches may time out: \(retryError.localizedDescription)")
    }
  }

  private static func send(_ message: Message, windowID: CGWindowID) -> CGError {
    return CoreDockSendDragWindowMessage(message.rawValue, windowID)
  }
}

private enum SpaceDestination: RawRepresentable, CaseIterable, CustomStringConvertible, Equatable, Sendable {
  case left
  case right
  case space(Int)

  enum ResolutionError: Error, LocalizedError {
    case spaceNotFound(spaceCount: Int)
    case targetSpaceNotUserSpace
    case startingSpaceNotUserSpace

    var errorDescription: String? {
      switch self {
      case .spaceNotFound(let spaceCount): "Display has \(spaceCount) spaces."
      case .targetSpaceNotUserSpace: "Space is full screen."
      case .startingSpaceNotUserSpace: "Current space is full screen."
      }
    }
  }

  static var allCases: [SpaceDestination] { [.left, .right] + validSpaceRange.map { .space($0) } }

  var rawValue: String {
    switch self {
    case .left: "left"
    case .right: "right"
    case .space(let number): String(number)
    }
  }

  var description: String {
    switch self {
    case .left: "Left Space"
    case .right: "Right Space"
    case .space(let number): "Space \(number)"
    }
  }

  private static let validSpaceRange = 1...9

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

  func spaceID(
    in displaySpaces: DisplaySpaces,
    relativeTo startingSpaceID: SpaceID,
    includingFullScreenSpaces shouldIncludeFullScreenSpaces: Bool
  ) throws(ResolutionError) -> SpaceID {
    let offset: Int

    switch self {
    case .left:
      offset = -1

    case .right:
      offset = 1

    case .space(let number):
      // Index against all spaces (including full-screen spaces) so a space number always refers to the same space.
      guard displaySpaces.spaces.indices.contains(number - 1) else {
        throw .spaceNotFound(spaceCount: displaySpaces.spaces.count)
      }

      let space = displaySpaces.spaces[number - 1]

      guard shouldIncludeFullScreenSpaces || space.isUserSpace else {
        throw .targetSpaceNotUserSpace
      }

      return space.id
    }

    let eligibleSpaceIDs = shouldIncludeFullScreenSpaces ? displaySpaces.spaceIDs : displaySpaces.userSpaceIDs

    guard let startingSpaceIndex = eligibleSpaceIDs.firstIndex(of: startingSpaceID) else {
      throw .startingSpaceNotUserSpace
    }

    return eligibleSpaceIDs[(startingSpaceIndex + offset + eligibleSpaceIDs.count) % eligibleSpaceIDs.count]
  }
}

private struct SpaceTransitionRequest {
  enum Kind: Equatable {
    case switchSpace(DisplayIdentifier)
    case moveWindow
  }

  let kind: Kind
  var destinations: [SpaceDestination]
}

// Coalesces consecutive requests of the same kind while preserving the order between space switches and window moves.
// Destinations are resolved at dequeue time because spaces and window focus can change during an earlier transition.
private struct SpaceTransitionRequestQueue {
  var isEmpty: Bool { requests.isEmpty }
  var count: Int { requests.count }

  private var requests: [SpaceTransitionRequest] = []

  mutating func enqueue(_ destination: SpaceDestination, kind: SpaceTransitionRequest.Kind) {
    if let lastIndex = requests.indices.last, requests[lastIndex].kind == kind {
      requests[lastIndex].destinations.append(destination)
    } else {
      requests.append(SpaceTransitionRequest(kind: kind, destinations: [destination]))
    }
  }

  mutating func dequeue() -> SpaceTransitionRequest? {
    return requests.isEmpty ? nil : requests.removeFirst()
  }
}

private struct Window: Sendable {
  let id: CGWindowID
  let processSerialNumber: ProcessSerialNumber

  // `AXUIElement` isn't `Sendable`, but it's an immutable reference that can be messaged from any thread.
  private nonisolated(unsafe) let element: AXUIElement

  // Accessibility calls block until the target process responds or the messaging timeout elapses, so they run off the
  // main actor.
  @concurrent
  static func focusedStandardWindow(of processIdentifier: pid_t) async throws -> Window? {
    guard let processSerialNumber = ProcessSerialNumber(processIdentifier: processIdentifier) else {
      return nil
    }

    do {
      let element = try AXUIElement.element(for: processIdentifier).value(for: .focusedWindow, as: AXUIElement.self)

      guard try element.value(for: .subrole, as: String.self) == NSAccessibility.Subrole.standardWindow.rawValue else {
        return nil
      }

      let windowID = try element.windowID()

      guard windowID != kCGNullWindowID else {
        return nil
      }

      return Window(id: windowID, processSerialNumber: processSerialNumber, element: element)

    } catch AXError.noValue {
      return nil
    }
  }

  @concurrent
  func raise() async throws {
    try element.performAction(.raise)
  }
}

private struct SpaceTransition {
  enum Operation {
    case switchSpace
    case moveWindow(Window)
  }

  enum Error: Swift.Error, LocalizedError {
    case failedToCreateEvent
    case failedToStartWindowDrag(CGError)
    case unsupportedDesktopNumber(Int)
    case dockNotRunning
    case timedOut

    var errorDescription: String? {
      switch self {
      case .failedToCreateEvent:
        "Failed to create space switch event."

      case .failedToStartWindowDrag(let error):
        "Failed to start Dock window drag: \(error.localizedDescription)"

      case .unsupportedDesktopNumber(let desktopNumber):
        "Dock doesn't support switching to Desktop \(desktopNumber)."

      case .dockNotRunning:
        "Dock is not running."

      case .timedOut:
        "Timed out waiting for space switch."
      }
    }
  }

  let displayIdentifier: DisplayIdentifier
  let targetSpaceID: SpaceID
  let operation: Operation
}

@MainActor
private final class SpaceSwitcher: AgentController {
  enum Command: AgentCommand {
    case switchSpace(SpaceDestination)
    case moveWindow(SpaceDestination)

    static var allCases: [Command] {
      SpaceDestination.allCases.map { .switchSpace($0) } + SpaceDestination.allCases.map { .moveWindow($0) }
    }

    var launchBehavior: AgentCommandLaunchBehavior { .performAfterLaunch }

    var rawValue: String {
      switch self {
      case .switchSpace(let destination): destination.rawValue
      case .moveWindow(let destination): Self.moveWindowCommandPrefix + destination.rawValue
      }
    }

    private static let moveWindowCommandPrefix = "move-window-"

    init?(rawValue: String) {
      let isMoveWindowCommand = rawValue.hasPrefix(Self.moveWindowCommandPrefix)
      let destinationRawValue =
        isMoveWindowCommand ? String(rawValue.dropFirst(Self.moveWindowCommandPrefix.count)) : rawValue

      guard let destination = SpaceDestination(rawValue: destinationRawValue) else {
        return nil
      }

      self = isMoveWindowCommand ? .moveWindow(destination) : .switchSpace(destination)
    }
  }

  private struct TransitionSession: ~Copyable {
    var requestQueue = SpaceTransitionRequestQueue()
    var dockWindowDrag: DockWindowDrag?

    var isMovingWindow: Bool { dockWindowDrag != nil }

    private let task: Task<Void, Never>

    init(task: Task<Void, Never>) {
      self.task = task
    }

    deinit {
      task.cancel()
    }
  }

  // macOS activates the target space's front process asynchronously after a transition completes, which can occur after
  // the transition task has exited.
  private struct PendingFocusChange {
    let targetSpaceID: SpaceID
    let deadline: ContinuousClock.Instant
  }

  private static let dockBundleIdentifier = "com.apple.dock"
  private static let transitionTimeout: Duration = .seconds(2)
  private static let transitionPollInterval: Duration = .milliseconds(10)
  private static let maximumWaitForFocusChange: Duration = .milliseconds(500)

  private let skyLightFramework: SkyLightFramework
  private var scrollDirection: ScrollDirection = .current()
  private var scrollDirectionObservationTask: Task<Void, Never>?
  private var transitionSession: TransitionSession?
  // Must outlive `transitionSession` so a subsequent session still waits for macOS to finish activating the previous
  // transition's target space before querying the focused window.
  private var pendingFocusChange: PendingFocusChange?
  private var timeoutCount = 0
  private var lastTimeoutDate: Date?

  private var isWindowManagerOverlaySuppressingDockSwipes: Bool {
    switch WindowManagerOverlay.onScreen {
    // App Exposé and Show Desktop suppress space switching from Dock swipe events.
    case .appExpose, .showDesktop: true
    case .missionControl, nil: false
    }
  }

  init() throws {
    try Permission.systemAndAppProtectionOverride.ensureGranted()

    self.skyLightFramework = try SkyLightFramework()

    self.scrollDirectionObservationTask = DistributedNotificationCenter.default().observe(
      ScrollDirection.didChangeNotification,
      for: self
    ) { spaceSwitcher in
      spaceSwitcher.scrollDirection = .current()
    }

    DockWindowDrag.endOrphanedDrag()
  }

  isolated deinit {
    invalidate()
  }

  func handleCommand(_ command: Command) {
    switch command {
    case .switchSpace(let destination):
      guard let displayIdentifier = NSScreen.screenContainingMouse?.displayIdentifier else {
        return
      }

      enqueueRequest(to: destination, kind: .switchSpace(displayIdentifier))

    case .moveWindow(let destination):
      enqueueRequest(to: destination, kind: .moveWindow)
    }
  }

  func invalidate() {
    scrollDirectionObservationTask.take()?.cancel()
    // Ends any active Dock window drag synchronously because the process exits before a cancelled task can resume.
    _ = transitionSession.take()
  }

  func diagnosticLines() -> [String] {
    return [
      Permission.systemAndAppProtectionOverride.diagnosticLine,
      "Space switch in progress: \(transitionSession != nil)",
      "Pending requests: \(transitionSession?.requestQueue.count ?? 0)",
      "Moving window: \(transitionSession?.isMovingWindow ?? false)",
      "Scroll direction: \(scrollDirection)",
      "Timeouts: \(timeoutCount)",
      "Last timeout: \(lastTimeoutDate?.formatted(.dateTime) ?? "never")"
    ]
  }

  private func enqueueRequest(to destination: SpaceDestination, kind: SpaceTransitionRequest.Kind) {
    if transitionSession == nil {
      self.transitionSession = TransitionSession(task: makeTransitionTask())
    }

    transitionSession?.requestQueue.enqueue(destination, kind: kind)
  }

  // Runs one transition at a time until the queue is empty. On error, remaining queued requests are discarded because
  // their destinations depend on the failed transition completing.
  private func makeTransitionTask() -> Task<Void, Never> {
    return Task { [weak self, skyLightFramework] in
      defer {
        // A cancelled task no longer owns `transitionSession`.
        if !Task.isCancelled {
          self?.transitionSession = nil
        }
      }

      var previousTransition: SpaceTransition?

      do {
        while !Task.isCancelled, let request = self?.transitionSession?.requestQueue.dequeue() {
          guard
            let (operation, displayIdentifier) = try await Self.resolvedOperation(
              for: request,
              following: previousTransition,
              awaiting: self?.pendingFocusChange,
              using: skyLightFramework
            )
          else {
            continue
          }

          try Task.checkCancellation()

          if let transition = try self?.startTransition(for: request, performing: operation, on: displayIdentifier) {
            try await Self.waitForCompletion(of: transition, using: skyLightFramework)
            try Task.checkCancellation()

            self?.transitionSession?.dockWindowDrag = nil
            self?.pendingFocusChange = PendingFocusChange(
              targetSpaceID: transition.targetSpaceID,
              deadline: ContinuousClock.now + Self.maximumWaitForFocusChange
            )

            previousTransition = transition
          }

          if self?.transitionSession?.requestQueue.isEmpty == true,
            case .moveWindow(let window) = previousTransition?.operation
          {
            await Self.focusAndRaise(window, using: skyLightFramework)
          }
        }

      } catch is CancellationError {
        return

      } catch {
        if case SpaceTransition.Error.timedOut = error {
          self?.timeoutCount += 1
          self?.lastTimeoutDate = .now
        }

        Log.error(error.localizedDescription)
      }
    }
  }

  // Returns `nil` if the space is already active or the transition cannot be started.
  private func startTransition(
    for request: SpaceTransitionRequest,
    performing operation: SpaceTransition.Operation,
    on displayIdentifier: DisplayIdentifier
  ) throws(SpaceTransition.Error) -> SpaceTransition? {
    let allDisplaySpaces = skyLightFramework.displaySpaces()

    guard
      let displaySpaces = allDisplaySpaces.displaySpaces(for: displayIdentifier),
      let currentSpaceID = displaySpaces.currentSpaceID
    else {
      return nil
    }

    let targetSpaceID = targetSpaceID(for: request, in: displaySpaces, startingAt: currentSpaceID)

    guard targetSpaceID != currentSpaceID else {
      return nil
    }

    let didStart =
      switch operation {
      case .switchSpace:
        try startSpaceSwitch(from: currentSpaceID, to: targetSpaceID, in: displaySpaces)

      case .moveWindow(let window):
        try startWindowMove(window.id, from: currentSpaceID, to: targetSpaceID, in: allDisplaySpaces)
      }

    guard didStart else {
      return nil
    }

    self.pendingFocusChange = nil

    return SpaceTransition(displayIdentifier: displayIdentifier, targetSpaceID: targetSpaceID, operation: operation)
  }

  private func targetSpaceID(
    for request: SpaceTransitionRequest,
    in displaySpaces: DisplaySpaces,
    startingAt currentSpaceID: SpaceID
  ) -> SpaceID {
    var targetSpaceID = currentSpaceID

    for destination in request.destinations {
      do {
        targetSpaceID = try destination.spaceID(
          in: displaySpaces,
          relativeTo: targetSpaceID,
          includingFullScreenSpaces: request.kind != .moveWindow
        )
      } catch {
        let action = request.kind == .moveWindow ? "window move" : "space switch"
        Log.info("Ignoring \(action) to '\(destination)': \(error.localizedDescription)")
      }
    }

    return targetSpaceID
  }

  // Posts all Dock swipe events for the request together so the Dock combines them into a single transition.
  private func startSpaceSwitch(
    from currentSpaceID: SpaceID,
    to targetSpaceID: SpaceID,
    in displaySpaces: DisplaySpaces
  ) throws(SpaceTransition.Error) -> Bool {
    guard
      !isWindowManagerOverlaySuppressingDockSwipes,
      let mouseDisplayIdentifier = NSScreen.screenContainingMouse?.displayIdentifier,
      displaySpaces.applies(to: mouseDisplayIdentifier),
      let currentSpaceIndex = displaySpaces.spaceIDs.firstIndex(of: currentSpaceID),
      let targetSpaceIndex = displaySpaces.spaceIDs.firstIndex(of: targetSpaceID)
    else {
      return false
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

    return true
  }

  private func post(_ event: DockSwipeEvent) throws(SpaceTransition.Error) {
    guard let cgEvent = event.cgEvent else {
      throw .failedToCreateEvent
    }

    cgEvent.post(tap: .cgSessionEventTap)
  }

  private func startWindowMove(
    _ windowID: CGWindowID,
    from currentSpaceID: SpaceID,
    to targetSpaceID: SpaceID,
    in allDisplaySpaces: [DisplaySpaces]
  ) throws(SpaceTransition.Error) -> Bool {
    let allUserSpaceIDs = allDisplaySpaces.flatMap(\.userSpaceIDs)

    guard
      WindowManagerOverlay.onScreen == nil,
      allUserSpaceIDs.contains(currentSpaceID),
      // Excludes windows assigned to all spaces or no longer on the current space.
      skyLightFramework.spaceIDs(forWindow: windowID, mask: .allSpaces) == [currentSpaceID],
      let targetSpaceIndex = allUserSpaceIDs.firstIndex(of: targetSpaceID)
    else {
      return false
    }

    let desktopNumber = targetSpaceIndex + 1

    guard let desktopSwitchEvent = DockDesktopSwitchEvent(desktopNumber: desktopNumber) else {
      throw .unsupportedDesktopNumber(desktopNumber)
    }

    guard let cgEvent = desktopSwitchEvent.cgEvent else {
      throw .failedToCreateEvent
    }

    guard
      let dockProcessIdentifier = NSRunningApplication.runningApplications(
        withBundleIdentifier: Self.dockBundleIdentifier
      ).first?.processIdentifier
    else {
      throw .dockNotRunning
    }

    do {
      transitionSession?.dockWindowDrag = try DockWindowDrag(windowID: windowID)
    } catch {
      throw .failedToStartWindowDrag(error)
    }

    cgEvent.postToPid(dockProcessIdentifier)

    return true
  }

  // Returns `nil` if no movable window is available.
  private static func resolvedOperation(
    for request: SpaceTransitionRequest,
    following previousTransition: SpaceTransition?,
    awaiting pendingFocusChange: PendingFocusChange?,
    using skyLightFramework: SkyLightFramework
  ) async throws -> (operation: SpaceTransition.Operation, displayIdentifier: DisplayIdentifier)? {
    switch request.kind {
    case .switchSpace(let displayIdentifier):
      return (.switchSpace, displayIdentifier)

    case .moveWindow:
      // Reuse the window from the previous move on consecutive requests, as focus can change during a transition.
      if let previousTransition, case .moveWindow = previousTransition.operation {
        return (previousTransition.operation, previousTransition.displayIdentifier)
      }

      guard
        let window = try await focusedWindow(awaiting: pendingFocusChange, using: skyLightFramework),
        let displayIdentifier = skyLightFramework.displayIdentifier(forWindow: window.id)
      else {
        return nil
      }

      return (.moveWindow(window), displayIdentifier)
    }
  }

  // Polls until the focused window belongs to the pending focus change's target space, falling back to whatever window
  // is focused at the deadline (focus may remain on another display).
  private static func focusedWindow(
    awaiting pendingFocusChange: PendingFocusChange?,
    using skyLightFramework: SkyLightFramework
  ) async throws -> Window? {
    while true {
      let window = await focusedWindow()

      guard
        let pendingFocusChange,
        ContinuousClock.now < pendingFocusChange.deadline,
        window.flatMap({ window in
          skyLightFramework.spaceIDs(forWindow: window.id, mask: .allSpaces)
        }) != [pendingFocusChange.targetSpaceID]
      else {
        return window
      }

      try await Task.sleep(for: Self.transitionPollInterval)
    }
  }

  private static func focusedWindow() async -> Window? {
    guard let application = NSWorkspace.shared.frontmostApplication else {
      return nil
    }

    do {
      return try await Window.focusedStandardWindow(of: application.processIdentifier)
    } catch {
      Log.error("Failed to retrieve focused window: \(error.localizedDescription)")
      return nil
    }
  }

  private static func waitForCompletion(
    of transition: SpaceTransition,
    using skyLightFramework: SkyLightFramework
  ) async throws {
    let deadline = ContinuousClock.now + Self.transitionTimeout

    while ContinuousClock.now < deadline {
      try await Task.sleep(for: Self.transitionPollInterval)
      // Cancellation can occur after the sleep finishes but before this task resumes on the main actor.
      try Task.checkCancellation()

      let displaySpaces = skyLightFramework.displaySpaces(for: transition.displayIdentifier)
      let isTargetSpaceCurrent = displaySpaces?.currentSpaceID == transition.targetSpaceID

      switch transition.operation {
      case .switchSpace:
        if isTargetSpaceCurrent {
          return
        }

      case .moveWindow(let window):
        let windowSpaceIDs = skyLightFramework.spaceIDs(forWindow: window.id, mask: .allSpaces)

        if isTargetSpaceCurrent, windowSpaceIDs == [transition.targetSpaceID] {
          return
        }

        // On arrival, macOS activates the target space's front process, which would briefly raise that process's windows
        // above the moved window. Updating the target space's front process before the window leaves its source space
        // has no effect, so update it repeatedly while the window is in transit (assigned to no space).
        if windowSpaceIDs?.isEmpty == true {
          try? skyLightFramework.setFrontProcess(window.processSerialNumber, forSpace: transition.targetSpaceID)
        }
      }
    }

    throw SpaceTransition.Error.timedOut
  }

  private static func focusAndRaise(_ window: Window, using skyLightFramework: SkyLightFramework) async {
    do {
      try skyLightFramework.focusWindow(window.id, ownedBy: window.processSerialNumber)
    } catch {
      Log.error("Failed to focus moved window: \(error.localizedDescription)")
      return
    }

    do {
      try await window.raise()
    } catch {
      Log.error("Failed to raise moved window: \(error.localizedDescription)")
    }
  }
}

@main
enum SwitchToSpace {
  static func main() {
    Agent.run(subsystem: Configuration.subsystem, activationPolicy: .prohibited) {
      AXUIElement.setGlobalMessagingTimeout(seconds: 1.0)
      return try SpaceSwitcher()
    }
  }
}
