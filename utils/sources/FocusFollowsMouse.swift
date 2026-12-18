// Shared: Accessibility Agent CGError CGPoint EventTap Log NotificationCenter NSRunningApplication Permission
// Shared: QueueTimer SkyLightFramework WindowInfo WindowManagerOverlay

import AppKit

private enum Configuration {
  static let subsystem = "industries.britown.FocusFollowsMouse"
  static let exemptBundleIdentifiers: Set<String> = ["com.anthropic.claudefordesktop"]
  static let focusableFloatingWindows: Set<WindowIdentity> = [
    WindowIdentity(bundleIdentifier: "com.raycast.macos", title: "AI Chat"),
    WindowIdentity(bundleIdentifier: "com.raycast.macos", title: "Notes")
  ]
  static let hoverDelay: Duration = .milliseconds(150)
  static let crossDisplayHoverDelay: Duration = .milliseconds(60)
  static let focusChangeGracePeriod: Duration = .milliseconds(500)
  static let jitterThreshold = 3
}

private struct WindowIdentity: Hashable {
  let bundleIdentifier: String
  let title: String
}

// swift-format-ignore: AlwaysUseLowerCamelCase
@_silgen_name("GetProcessForPID")
func GetProcessForPID(
  _ processIdentifier: pid_t,
  _ processSerialNumber: UnsafeMutablePointer<ProcessSerialNumber>
) -> OSStatus

// swift-format-ignore: AlwaysUseLowerCamelCase
@_silgen_name("SameProcess")
func SameProcess(
  _ firstProcessSerialNumber: UnsafePointer<ProcessSerialNumber>,
  _ secondProcessSerialNumber: UnsafePointer<ProcessSerialNumber>,
  _ isSameProcess: UnsafeMutablePointer<DarwinBoolean>
) -> OSStatus

@MainActor
private final class FocusChangeMonitor {
  struct FocusChange {
    let processIdentifier: pid_t
    let windowID: CGWindowID?
  }

  private static let launchTimeout: Duration = .seconds(2)

  private var activationObservationTask: Task<Void, Never>?
  private var observedProcessIdentifier: pid_t?
  private var applicationElement: AXUIElement?
  private var axObserver: AXObserver?
  private var runLoopSource: CFRunLoopSource?
  private var launchingApplication: NSRunningApplication?
  private var launchObservation: NSKeyValueObservation?
  private var launchTimeoutTask: Task<Void, Never>?
  private var continuation: AsyncStream<FocusChange>.Continuation?

  init() {
    self.activationObservationTask = NSWorkspace.shared.notificationCenter.observe(
      NSWorkspace.didActivateApplicationNotification,
      for: self
    ) { focusChangeMonitor, notification in
      guard let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
        return
      }

      focusChangeMonitor.handleActivation(of: application)
    }

    if let application = NSWorkspace.shared.frontmostApplication {
      observeFocusedWindowChanges(of: application)
    }
  }

  isolated deinit {
    stopObserving()
    activationObservationTask?.cancel()
    continuation?.finish()
  }

  func focusChanges() -> AsyncStream<FocusChange> {
    continuation?.finish()

    let (stream, continuation) = AsyncStream.makeStream(of: FocusChange.self)

    self.continuation = continuation

    return stream
  }

  private func handleActivation(of application: NSRunningApplication) {
    continuation?.yield(FocusChange(processIdentifier: application.processIdentifier, windowID: nil))
    observeFocusedWindowChanges(of: application)
  }

  private func observeFocusedWindowChanges(of application: NSRunningApplication) {
    let processIdentifier = application.processIdentifier

    guard processIdentifier != observedProcessIdentifier else {
      return
    }

    stopObserving()

    if !application.isFinishedLaunching {
      self.observedProcessIdentifier = processIdentifier
      self.launchingApplication = application

      self.launchObservation = application.observe(\.isFinishedLaunching) { [weak self] _, _ in
        Task { @MainActor in
          self?.handleLaunchFinished(of: processIdentifier)
        }
      }

      self.launchTimeoutTask = Task { [weak self] in
        do {
          try await Task.sleep(for: Self.launchTimeout)
        } catch {
          return
        }

        self?.handleLaunchTimeout(of: processIdentifier)
      }

      return
    }

    addAXObserver(for: processIdentifier)
  }

  private func handleLaunchFinished(of processIdentifier: pid_t) {
    guard
      let launchingApplication,
      launchingApplication.processIdentifier == processIdentifier,
      launchingApplication.isFinishedLaunching
    else {
      return
    }

    guard !launchingApplication.isTerminated else {
      stopObserving()
      return
    }

    continuation?.yield(FocusChange(processIdentifier: processIdentifier, windowID: nil))
    addAXObserver(for: processIdentifier)
  }

  private func handleLaunchTimeout(of processIdentifier: pid_t) {
    guard let launchingApplication, launchingApplication.processIdentifier == processIdentifier else {
      return
    }

    guard !launchingApplication.isTerminated else {
      stopObserving()
      return
    }

    addAXObserver(for: processIdentifier)
  }

  private func addAXObserver(for processIdentifier: pid_t) {
    stopObserving()

    let applicationElement = AXUIElementCreateApplication(processIdentifier)

    var axObserver: AXObserver?

    let createResult = AXObserverCreate(
      processIdentifier,
      { _, windowElement, _, refcon in
        guard let refcon else {
          return
        }

        MainActor.assumeIsolated {
          Unmanaged<FocusChangeMonitor>.fromOpaque(refcon).takeUnretainedValue().handleFocusedWindowChange(
            windowElement
          )
        }
      },
      &axObserver
    )

    guard createResult == .success, let axObserver else {
      Log.error(
        "Failed to create AX observer for process identifier \(processIdentifier): \(createResult.localizedDescription)"
      )
      return
    }

    let addNotificationResult = AXObserverAddNotification(
      axObserver,
      applicationElement,
      kAXFocusedWindowChangedNotification as CFString,
      Unmanaged.passUnretained(self).toOpaque()
    )

    guard addNotificationResult == .success else {
      Log.error(
        "Failed to observe focused window changes for process identifier \(processIdentifier): \(addNotificationResult.localizedDescription)"
      )
      return
    }

    let runLoopSource = AXObserverGetRunLoopSource(axObserver)

    CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)

    self.observedProcessIdentifier = processIdentifier
    self.applicationElement = applicationElement
    self.axObserver = axObserver
    self.runLoopSource = runLoopSource
  }

  private func stopObserving() {
    if let axObserver, let applicationElement {
      AXObserverRemoveNotification(axObserver, applicationElement, kAXFocusedWindowChangedNotification as CFString)
    }

    if let runLoopSource {
      CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
    }

    launchObservation?.invalidate()
    launchTimeoutTask?.cancel()

    self.launchObservation = nil
    self.launchingApplication = nil
    self.launchTimeoutTask = nil
    self.observedProcessIdentifier = nil
    self.applicationElement = nil
    self.axObserver = nil
    self.runLoopSource = nil
  }

  private func handleFocusedWindowChange(_ windowElement: AXUIElement) {
    guard let observedProcessIdentifier else {
      return
    }

    continuation?.yield(
      FocusChange(processIdentifier: observedProcessIdentifier, windowID: try? windowElement.windowID())
    )
  }
}

private struct WindowFocusPerformer: Sendable {
  let exemptBundleIdentifiers: Set<String>
  let focusableFloatingWindows: Set<WindowIdentity>

  static var isScreenLocked: Bool {
    (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] != nil
  }

  private static let suspendingWindowLevels: Set<CGWindowLevel> = [
    CGWindowLevelForKey(.modalPanelWindow),
    CGWindowLevelForKey(.popUpMenuWindow),
    CGWindowLevelForKey(.screenSaverWindow),
    CGWindowLevelForKey(.overlayWindow)
  ]

  private let skyLightFramework: SkyLightFramework

  init(
    exemptBundleIdentifiers: Set<String>,
    focusableFloatingWindows: Set<WindowIdentity>,
    skyLightFramework: SkyLightFramework
  ) {
    self.exemptBundleIdentifiers = exemptBundleIdentifiers
    self.focusableFloatingWindows = focusableFloatingWindows
    self.skyLightFramework = skyLightFramework
  }

  // Called off the main thread from `focusWindow(at:shouldFocus:)` (and on the main thread for diagnostics).
  // `WindowInfo.list` and `SkyLightFramework.parentWindowIDs(for:)` wait on the main connection's pending window
  // changes, which only avoids the ~500 ms main-thread stall described on `SkyLightFramework.Connection` because this
  // process never updates a window.
  func suspendingWindowsOnScreen() -> [WindowInfo] {
    return (WindowInfo.list(options: [.optionOnScreenOnly, .excludeDesktopElements]) ?? []).filter {
      isSuspendingWindow($0)
    }
  }

  @concurrent
  func focusWindow(at location: CGPoint, shouldFocus: @MainActor @Sendable (pid_t, CGWindowID) -> Bool) async {
    var targetProcessSerialNumber = ProcessSerialNumber()

    guard
      let (targetWindowID, targetProcessIdentifier) = skyLightFramework.findWindow(at: location),
      isFocusableWindow(targetWindowID),
      GetProcessForPID(targetProcessIdentifier, &targetProcessSerialNumber) == noErr
    else {
      return
    }

    var focusedWindow: (windowID: CGWindowID, processSerialNumber: ProcessSerialNumber)?
    var isSameProcess: DarwinBoolean = false

    if var focusedProcessSerialNumber = skyLightFramework.frontProcess,
      SameProcess(&targetProcessSerialNumber, &focusedProcessSerialNumber, &isSameProcess) == noErr,
      isSameProcess.boolValue
    {
      let focusedWindowID: CGWindowID?

      do {
        focusedWindowID = try AXUIElementCreateApplication(targetProcessIdentifier)
          .value(for: .focusedWindow, as: AXUIElement.self)
          .windowID()

      } catch AXError.noValue {
        focusedWindowID = nil

      } catch {
        focusedWindowID = nil
        Log.error(
          "Failed to retrieve focused window for process identifier \(targetProcessIdentifier): \(error.localizedDescription)"
        )
      }

      if let focusedWindowID {
        guard
          focusedWindowID != targetWindowID,
          !isRelatedWindow(targetWindowID, toFocusedWindow: focusedWindowID)
        else {
          return
        }

        focusedWindow = (focusedWindowID, focusedProcessSerialNumber)
      }
    }

    let targetApplication = NSRunningApplication(processIdentifier: targetProcessIdentifier)

    guard
      !Task.isCancelled,
      targetApplication?.isSystemAgent != true,
      !exemptBundleIdentifiers.contains(targetApplication?.bundleIdentifier ?? ""),
      !Self.isScreenLocked,
      suspendingWindowsOnScreen().isEmpty,
      !Task.isCancelled
    else {
      return
    }

    guard await shouldFocus(targetProcessIdentifier, targetWindowID) else {
      return
    }

    if let focusedWindow,
      skyLightFramework.postEvent(
        .focusTransition(windowID: focusedWindow.windowID, type: .resignKey),
        to: focusedWindow.processSerialNumber
      ) == .success
    {
      await withTaskCancellationShield {
        try? await Task.sleep(for: .milliseconds(10))
      }

      skyLightFramework.postEvent(
        .focusTransition(windowID: targetWindowID, type: .becomeKey),
        to: targetProcessSerialNumber
      )
    }

    guard
      skyLightFramework.setFrontProcess(
        targetProcessSerialNumber,
        windowID: targetWindowID,
        options: .userGenerated
      ) == .success,
      skyLightFramework.postEvent(
        .simulatedClick(windowID: targetWindowID, type: .leftMouseDown),
        to: targetProcessSerialNumber
      ) == .success
    else {
      return
    }

    skyLightFramework.postEvent(
      .simulatedClick(windowID: targetWindowID, type: .leftMouseUp),
      to: targetProcessSerialNumber
    )
  }

  private func isSuspendingWindow(_ windowInfo: WindowInfo) -> Bool {
    if WindowManagerOverlay.isOverlayWindow(windowInfo) {
      return true
    }

    guard Self.suspendingWindowLevels.contains(windowInfo.level), windowInfo.alpha > 0 else {
      return false
    }

    return !isFocusableFloatingWindow(windowInfo)
  }

  // Focusing a related window causes flicker as AppKit immediately restores the original key window. Calls
  // `parentWindowIDs(for:)` off the main thread; see `suspendingWindowsOnScreen()`.
  private func isRelatedWindow(_ windowID: CGWindowID, toFocusedWindow focusedWindowID: CGWindowID) -> Bool {
    if skyLightFramework.associatedWindows(for: focusedWindowID).contains(windowID) {
      return true
    }

    // For sheets that dim the document window, AX reports an offscreen `NSWindow` as focused, while hit testing returns
    // the onscreen window that renders the sheet. `associatedWindows(for:)` misses this pair, so also check whether
    // either window is the other's parent or both share a parent.
    let parentWindowIDs = skyLightFramework.parentWindowIDs(for: [focusedWindowID, windowID])
    let parentWindowID = parentWindowIDs[windowID]
    let focusedParentWindowID = parentWindowIDs[focusedWindowID]

    return parentWindowID == focusedWindowID
      || focusedParentWindowID == windowID
      || (parentWindowID != nil && parentWindowID == focusedParentWindowID)
  }

  // Calls `WindowInfo.list` off the main thread; see `suspendingWindowsOnScreen()`.
  private func isFocusableWindow(_ windowID: CGWindowID) -> Bool {
    if skyLightFramework.windowLevel(for: windowID) == kCGNormalWindowLevel {
      return true
    }

    guard
      !focusableFloatingWindows.isEmpty,
      let windowInfo = WindowInfo.list(options: .optionIncludingWindow, relativeTo: windowID)?.first
    else {
      return false
    }

    return isFocusableFloatingWindow(windowInfo)
  }

  private func isFocusableFloatingWindow(_ windowInfo: WindowInfo) -> Bool {
    guard
      !focusableFloatingWindows.isEmpty,
      let title = windowInfo.title,
      let bundleIdentifier = windowInfo.ownerBundleIdentifier
    else {
      return false
    }

    return focusableFloatingWindows.contains(WindowIdentity(bundleIdentifier: bundleIdentifier, title: title))
  }
}

@MainActor
private final class FocusManager: AgentController {
  private struct HoverState {
    private struct FocusedTarget {
      let processIdentifier: pid_t
      let windowID: CGWindowID
      let time: ContinuousClock.Instant
    }

    let hoverDelay: Duration
    let crossDisplayHoverDelay: Duration
    let focusChangeGracePeriod: Duration

    var focusDeadline: ContinuousClock.Instant? {
      pendingFocusDelay.map { lastMouseMoveTime + $0 }
    }

    private let jitterThresholdSquared: CGFloat
    private var lastMouseDisplayIndex: Int?
    private var lastMouseLocation: CGPoint = .zero
    private var lastMouseMoveTime: ContinuousClock.Instant = .now
    private var hasPendingDisplayCrossing = false
    private var pendingFocusDelay: Duration?
    private var lastExternalFocusChangeTime: ContinuousClock.Instant?
    private var lastFocusedTarget: FocusedTarget?

    init(
      hoverDelay: Duration,
      crossDisplayHoverDelay: Duration,
      focusChangeGracePeriod: Duration,
      jitterThreshold: Int
    ) {
      self.hoverDelay = hoverDelay
      self.crossDisplayHoverDelay = crossDisplayHoverDelay
      self.focusChangeGracePeriod = focusChangeGracePeriod
      self.jitterThresholdSquared = CGFloat(jitterThreshold * jitterThreshold)
    }

    func isInFocusChangeGracePeriod(at now: ContinuousClock.Instant) -> Bool {
      return lastExternalFocusChangeTime.map { now < $0 + focusChangeGracePeriod } ?? false
    }

    mutating func resetDisplayCrossingTracking() {
      self.lastMouseDisplayIndex = nil
      self.hasPendingDisplayCrossing = false
    }

    mutating func handleMouseMovement(
      to location: CGPoint,
      displayIndex: Int?,
      isFocusEnabled: Bool,
      at now: @autoclosure () -> ContinuousClock.Instant
    ) -> Duration? {
      if let displayIndex {
        if isFocusEnabled, let lastMouseDisplayIndex, displayIndex != lastMouseDisplayIndex {
          self.hasPendingDisplayCrossing = true
        }

        self.lastMouseDisplayIndex = displayIndex
      }

      guard isFocusEnabled, location.squaredDistance(to: lastMouseLocation) > jitterThresholdSquared else {
        return nil
      }

      self.lastMouseLocation = location
      self.lastMouseMoveTime = now()

      guard hasPendingDisplayCrossing || pendingFocusDelay == nil else {
        return nil
      }

      self.pendingFocusDelay = hasPendingDisplayCrossing ? crossDisplayHoverDelay : hoverDelay
      self.hasPendingDisplayCrossing = false

      return pendingFocusDelay
    }

    mutating func handleFocusChange(_ focusChange: FocusChangeMonitor.FocusChange, at now: ContinuousClock.Instant) {
      if let lastFocusedTarget, now < lastFocusedTarget.time + focusChangeGracePeriod {
        let isOwnFocusChange =
          focusChange.windowID.map { $0 == lastFocusedTarget.windowID }
          ?? (focusChange.processIdentifier == lastFocusedTarget.processIdentifier)

        guard !isOwnFocusChange else {
          return
        }
      }

      self.lastExternalFocusChangeTime = now
    }

    mutating func recordFocusedTarget(
      processIdentifier: pid_t,
      windowID: CGWindowID,
      at time: ContinuousClock.Instant
    ) {
      self.lastFocusedTarget = FocusedTarget(processIdentifier: processIdentifier, windowID: windowID, time: time)
    }

    mutating func takePendingFocus(at now: ContinuousClock.Instant) -> CGPoint? {
      guard pendingFocusDelay.take() != nil, !isInFocusChangeGracePeriod(at: now) else {
        return nil
      }

      return lastMouseLocation
    }

    mutating func cancelPendingFocus() {
      self.pendingFocusDelay = nil
      self.hasPendingDisplayCrossing = false
    }
  }

  private let windowFocusPerformer: WindowFocusPerformer
  private let eventTap: EventTap
  private let focusChangeMonitor: FocusChangeMonitor
  private var debounceTimer: QueueTimer?
  private var observationTasks: [Task<Void, Never>] = []
  private var focusTask: Task<Void, Never>?
  private var isEnabled = true
  private var displayBounds: [CGRect] = []
  private var isCommandKeyPressed = false
  private var hoverState: HoverState

  init(
    hoverDelay: Duration,
    crossDisplayHoverDelay: Duration,
    focusChangeGracePeriod: Duration,
    jitterThreshold: Int,
    exemptBundleIdentifiers: Set<String>,
    focusableFloatingWindows: Set<WindowIdentity>
  ) throws {
    try Permission.systemAndAppProtectionOverride.ensureGranted()

    if !focusableFloatingWindows.isEmpty {
      try Permission.screenAndSystemAudioRecording.ensureGranted()
    }

    let eventTap = try EventTap(
      location: .cgSessionEventTap,
      observing: [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .flagsChanged]
    )
    let skyLightFramework = try SkyLightFramework()

    self.hoverState = HoverState(
      hoverDelay: hoverDelay,
      crossDisplayHoverDelay: crossDisplayHoverDelay,
      focusChangeGracePeriod: focusChangeGracePeriod,
      jitterThreshold: jitterThreshold
    )
    self.windowFocusPerformer = WindowFocusPerformer(
      exemptBundleIdentifiers: exemptBundleIdentifiers,
      focusableFloatingWindows: focusableFloatingWindows,
      skyLightFramework: skyLightFramework
    )
    self.eventTap = eventTap
    self.focusChangeMonitor = FocusChangeMonitor()

    self.debounceTimer = QueueTimer(dispatchQueue: .main) { [weak self] in
      self?.handleDebounceTimerEvent()
    }

    let focusChanges = focusChangeMonitor.focusChanges()

    self.observationTasks = [
      NSWorkspace.shared.notificationCenter.observe(
        NSWorkspace.activeSpaceDidChangeNotification,
        for: self
      ) { focusManager in
        focusManager.cancelPendingFocus()
      },
      NotificationCenter.default.observe(
        NSApplication.didChangeScreenParametersNotification,
        for: self
      ) { focusManager in
        focusManager.refreshDisplayBounds()
      },
      Task { [weak self] in
        for await focusChange in focusChanges {
          guard let self else {
            break
          }

          self.hoverState.handleFocusChange(focusChange, at: .now)
        }
      }
    ]

    refreshDisplayBounds()

    eventTap.eventObserver = { [weak self] event in
      self?.handleEventTapEvent(event)
    }

    eventTap.interruptionHandler = { [weak self] in
      self?.updateCommandKeyState()
    }

    eventTap.isEnabled = true
  }

  isolated deinit {
    for task in observationTasks {
      task.cancel()
    }

    focusTask?.cancel()
  }

  func handleCommand(_ command: ToggleAgentCommand) {
    switch command {
    case .toggle: toggleEnabled()
    }
  }

  func diagnosticLines() -> [String] {
    let isScreenLocked = WindowFocusPerformer.isScreenLocked

    let suspendingWindows = windowFocusPerformer.suspendingWindowsOnScreen().map {
      "\($0.id) (\($0.ownerName ?? "<unknown>"))"
    }

    return
      [
        Permission.systemAndAppProtectionOverride.diagnosticLine,
        Permission.inputMonitoring.diagnosticLine,
        Permission.screenAndSystemAudioRecording.diagnosticLine,
        "Enabled: \(isEnabled)"
      ]
      + eventTap.diagnosticLines
      + [
        "Suspended: \(isCommandKeyPressed || isScreenLocked || !suspendingWindows.isEmpty)",
        "  Command key pressed: \(isCommandKeyPressed)",
        "  Screen locked: \(isScreenLocked)",
        "  Suspending windows on screen: \(suspendingWindows.isEmpty ? "none" : suspendingWindows.joined(separator: ", "))",
        "Focus pending: \(hoverState.focusDeadline != nil)",
        "Focus change grace period active: \(hoverState.isInFocusChangeGracePeriod(at: .now))",
        "Hover delay: \(hoverState.hoverDelay)",
        "Cross-display hover delay: \(hoverState.crossDisplayHoverDelay)",
        "Focus change grace period: \(hoverState.focusChangeGracePeriod)",
        "Exempt bundle identifiers: \(windowFocusPerformer.exemptBundleIdentifiers.sorted().joined(separator: ", "))",
        "Focusable floating windows: \(windowFocusPerformer.focusableFloatingWindows.map { "\($0.bundleIdentifier) \"\($0.title)\"" }.sorted().joined(separator: ", "))"
      ]
  }

  private func toggleEnabled() {
    self.isEnabled.toggle()
    self.hoverState.resetDisplayCrossingTracking()

    updateEventTapState()
  }

  private func updateEventTapState() {
    eventTap.isEnabled = isEnabled
    updateCommandKeyState()
  }

  private func updateCommandKeyState() {
    self.isCommandKeyPressed = CGEventSource.flagsState(.combinedSessionState).contains(.maskCommand)
  }

  private func refreshDisplayBounds() {
    self.hoverState.resetDisplayCrossingTracking()

    var displayCount: UInt32 = 0

    guard CGGetActiveDisplayList(0, nil, &displayCount) == .success else {
      self.displayBounds = []
      return
    }

    var displayIDs = [CGDirectDisplayID](repeating: 0, count: Int(displayCount))

    guard CGGetActiveDisplayList(displayCount, &displayIDs, &displayCount) == .success else {
      self.displayBounds = []
      return
    }

    self.displayBounds = displayIDs.prefix(Int(displayCount)).map(CGDisplayBounds)
  }

  private func handleEventTapEvent(_ event: CGEvent) {
    switch event.type {
    case .mouseMoved:
      let location = event.location
      let delay = hoverState.handleMouseMovement(
        to: location,
        displayIndex: displayBounds.firstIndex { $0.contains(location) },
        isFocusEnabled: isEnabled && !isCommandKeyPressed,
        at: .now
      )

      if let delay {
        scheduleDebounceTimer(after: delay)
      }

    case .leftMouseDragged, .rightMouseDragged:
      cancelPendingFocus()

    case .flagsChanged:
      self.isCommandKeyPressed = event.flags.contains(.maskCommand)

      if isCommandKeyPressed {
        cancelPendingFocus()
      }

    default:
      break
    }
  }

  private func handleDebounceTimerEvent() {
    guard let deadline = hoverState.focusDeadline else {
      return
    }

    guard isEnabled, !isCommandKeyPressed else {
      cancelPendingFocus()
      return
    }

    let now = ContinuousClock.now

    guard now >= deadline else {
      scheduleDebounceTimer(after: deadline - now)
      return
    }

    guard let location = hoverState.takePendingFocus(at: now) else {
      return
    }

    focusTask?.cancel()
    self.focusTask = Task { [weak self, windowFocusPerformer] in
      await windowFocusPerformer.focusWindow(at: location) { processIdentifier, windowID in
        guard let self, !Task.isCancelled else {
          return false
        }

        self.hoverState.recordFocusedTarget(processIdentifier: processIdentifier, windowID: windowID, at: .now)
        return true
      }
    }
  }

  private func scheduleDebounceTimer(after delay: Duration) {
    self.debounceTimer?.schedule(after: delay)
  }

  private func cancelPendingFocus() {
    focusTask?.cancel()

    self.focusTask = nil
    self.hoverState.cancelPendingFocus()
  }
}

@main
enum FocusFollowsMouse {
  static func main() {
    Agent.run(subsystem: Configuration.subsystem, activationPolicy: .prohibited) {
      AXUIElement.setGlobalMessagingTimeout(seconds: 0.5)
      return try FocusManager(
        hoverDelay: Configuration.hoverDelay,
        crossDisplayHoverDelay: Configuration.crossDisplayHoverDelay,
        focusChangeGracePeriod: Configuration.focusChangeGracePeriod,
        jitterThreshold: Configuration.jitterThreshold,
        exemptBundleIdentifiers: Configuration.exemptBundleIdentifiers,
        focusableFloatingWindows: Configuration.focusableFloatingWindows
      )
    }
  }
}
