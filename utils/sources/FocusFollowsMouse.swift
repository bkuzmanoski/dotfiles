// Shared: Accessibility Agent CGError CGPoint Duration EventTap Log NSRunningApplication Permission SkyLightFramework
// Shared: WindowInfo WindowManagerOverlay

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
func GetProcessForPID(_ pid: pid_t, _ psn: UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus

// swift-format-ignore: AlwaysUseLowerCamelCase
@_silgen_name("SameProcess")
func SameProcess(
  _ psn1: UnsafePointer<ProcessSerialNumber>,
  _ psn2: UnsafePointer<ProcessSerialNumber>,
  _ result: UnsafeMutablePointer<DarwinBoolean>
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
    self.activationObservationTask = Task { [weak self] in
      for await notification in NSWorkspace.shared.notificationCenter.notifications(
        named: NSWorkspace.didActivateApplicationNotification
      ) {
        guard let self else {
          break
        }

        guard
          let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        else {
          continue
        }

        handleActivation(of: application)
      }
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

    addObserver(for: processIdentifier)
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
    addObserver(for: processIdentifier)
  }

  private func handleLaunchTimeout(of processIdentifier: pid_t) {
    guard let launchingApplication, launchingApplication.processIdentifier == processIdentifier else {
      return
    }

    guard !launchingApplication.isTerminated else {
      stopObserving()
      return
    }

    addObserver(for: processIdentifier)
  }

  private func addObserver(for processIdentifier: pid_t) {
    stopObserving()

    let applicationElement = AXUIElementCreateApplication(processIdentifier)

    var axObserver: AXObserver?

    let createResult = AXObserverCreate(
      processIdentifier,
      { _, element, _, refcon in
        guard let refcon else {
          return
        }

        MainActor.assumeIsolated {
          Unmanaged<FocusChangeMonitor>.fromOpaque(refcon).takeUnretainedValue().handleFocusedWindowChange(element)
        }
      },
      &axObserver
    )

    guard createResult == .success, let axObserver else {
      Log.error("Failed to create observer for PID \(processIdentifier): \(createResult.localizedDescription)")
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
        "Failed to observe focused window changes for PID \(processIdentifier): \(addNotificationResult.localizedDescription)"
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
  func focusWindow(at point: CGPoint, shouldFocus: @MainActor @Sendable (pid_t, CGWindowID) -> Bool) async {
    var targetPSN = ProcessSerialNumber()

    guard
      let (targetWindowID, targetPID) = skyLightFramework.findWindow(at: point),
      isFocusableWindow(targetWindowID),
      GetProcessForPID(targetPID, &targetPSN) == noErr
    else {
      return
    }

    var focusedWindow: (windowID: CGWindowID, processSerialNumber: ProcessSerialNumber)?
    var isSameProcess: DarwinBoolean = false

    if var focusedPSN = skyLightFramework.frontProcess,
      SameProcess(&targetPSN, &focusedPSN, &isSameProcess) == noErr,
      isSameProcess.boolValue
    {
      let focusedWindowID: CGWindowID?

      do {
        focusedWindowID = try AXUIElementCreateApplication(targetPID)
          .value(for: .focusedWindow, as: AXUIElement.self)
          .windowID()

      } catch AXError.noValue {
        focusedWindowID = nil

      } catch {
        focusedWindowID = nil
        Log.error("Failed to retrieve focused window for PID \(targetPID): \(error.localizedDescription)")
      }

      if let focusedWindowID {
        guard
          focusedWindowID != targetWindowID,
          !isRelatedWindow(targetWindowID, toFocusedWindow: focusedWindowID)
        else {
          return
        }

        focusedWindow = (focusedWindowID, focusedPSN)
      }
    }

    let targetApplication = NSRunningApplication(processIdentifier: targetPID)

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

    guard await shouldFocus(targetPID, targetWindowID) else {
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

      skyLightFramework.postEvent(.focusTransition(windowID: targetWindowID, type: .becomeKey), to: targetPSN)
    }

    guard
      skyLightFramework.setFrontProcess(targetPSN, windowID: targetWindowID, options: .userGenerated) == .success,
      skyLightFramework.postEvent(
        .simulatedClick(windowID: targetWindowID, type: .leftMouseDown),
        to: targetPSN
      ) == .success
    else {
      return
    }

    skyLightFramework.postEvent(.simulatedClick(windowID: targetWindowID, type: .leftMouseUp), to: targetPSN)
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
private final class FocusManager {
  private struct FocusedTarget {
    let processIdentifier: pid_t
    let windowID: CGWindowID
    let time: ContinuousClock.Instant
  }

  private let startDate = Date.now
  private let hoverDelay: Duration
  private let crossDisplayHoverDelay: Duration
  private let focusChangeGracePeriod: Duration
  private let jitterThresholdSquared: CGFloat
  private let windowFocusPerformer: WindowFocusPerformer
  private let eventTap: EventTap
  private let focusChangeMonitor: FocusChangeMonitor
  private let debounceTimer: any DispatchSourceTimer
  private var observationTasks: [Task<Void, Never>] = []
  private var focusTask: Task<Void, Never>?
  private var isEnabled = true
  private var displayBounds: [CGRect] = []
  private var cursorDisplayIndex: Int?
  private var lastMouseLocation: CGPoint = .zero
  private var lastMouseMoveTime: ContinuousClock.Instant = .now
  private var isCommandKeyPressed = false
  private var hasPendingDisplayCrossing = false
  private var pendingFocusDelay: Duration?
  private var lastExternalFocusChangeTime: ContinuousClock.Instant?
  private var lastFocusedTarget: FocusedTarget?

  private var isInFocusChangeGracePeriod: Bool {
    lastExternalFocusChangeTime.map { ContinuousClock.now < $0 + focusChangeGracePeriod } ?? false
  }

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

    self.hoverDelay = hoverDelay
    self.crossDisplayHoverDelay = crossDisplayHoverDelay
    self.focusChangeGracePeriod = focusChangeGracePeriod
    self.jitterThresholdSquared = CGFloat(jitterThreshold * jitterThreshold)
    self.windowFocusPerformer = WindowFocusPerformer(
      exemptBundleIdentifiers: exemptBundleIdentifiers,
      focusableFloatingWindows: focusableFloatingWindows,
      skyLightFramework: skyLightFramework
    )
    self.eventTap = eventTap
    self.focusChangeMonitor = FocusChangeMonitor()
    self.debounceTimer = DispatchSource.makeTimerSource(queue: .main)

    let focusChanges = focusChangeMonitor.focusChanges()

    // Use separate `@MainActor` tasks instead of `withDiscardingTaskGroup` as nonisolated `group.addTask` bounces every
    // event through the cooperative pool. `group.addTask { @MainActor [weak self] in }` hits a Swift 6.4 `-O -wmo`
    // region-based isolation compiler bug.
    self.observationTasks = [
      Task { [weak self] in
        for await _ in NSWorkspace.shared.notificationCenter.notifications(
          named: NSWorkspace.activeSpaceDidChangeNotification
        ) {
          guard let self else {
            break
          }

          cancelPendingFocus()
        }
      },
      Task { [weak self] in
        for await _ in NotificationCenter.default.notifications(
          named: NSApplication.didChangeScreenParametersNotification
        ) {
          guard let self else {
            break
          }

          refreshDisplayBounds()
        }
      },
      Task { [weak self] in
        for await focusChange in focusChanges {
          guard let self else {
            break
          }

          handleFocusChange(focusChange)
        }
      }
    ]

    refreshDisplayBounds()

    eventTap.eventObserver = { [weak self] event in
      self?.handleCGEvent(event)
    }

    eventTap.interruptionHandler = { [weak self] in
      self?.updateCommandKeyState()
    }

    debounceTimer.setEventHandler { [weak self] in
      self?.handleTimerEvent()
    }

    eventTap.isEnabled = true
    debounceTimer.resume()
  }

  isolated deinit {
    for task in observationTasks {
      task.cancel()
    }

    focusTask?.cancel()
    debounceTimer.cancel()
  }

  func toggleEnabled() {
    self.isEnabled.toggle()

    resetDisplayCrossingTracking()
    updateEventTapState()
  }

  func logDiagnosticReport() {
    let isScreenLocked = WindowFocusPerformer.isScreenLocked

    let suspendingWindows = windowFocusPerformer.suspendingWindowsOnScreen().map {
      "\($0.id) (\($0.ownerName ?? "<unknown>"))"
    }

    Log.info(
      """
      Diagnostic report:
        Started: \(startDate.formatted(.dateTime))
        \(Permission.systemAndAppProtectionOverride.diagnosticLine)
        \(Permission.inputMonitoring.diagnosticLine)
        \(Permission.screenAndSystemAudioRecording.diagnosticLine)
        Enabled: \(isEnabled)
        Event tap active: \(eventTap.isActive)
        Event tap Mach port valid: \(eventTap.isMachPortValid)
        Suspended: \(isCommandKeyPressed || isScreenLocked || !suspendingWindows.isEmpty)
          Command key pressed: \(isCommandKeyPressed)
          Screen locked: \(isScreenLocked)
          Suspending windows on screen: \(suspendingWindows.isEmpty ? "none" : suspendingWindows.joined(separator: ", "))
        Focus pending: \(pendingFocusDelay != nil)
        Focus change grace period active: \(isInFocusChangeGracePeriod)
        Hover delay: \(hoverDelay)
        Cross-display hover delay: \(crossDisplayHoverDelay)
        Focus change grace period: \(focusChangeGracePeriod)
        Exempt bundle IDs: \(windowFocusPerformer.exemptBundleIdentifiers.sorted().joined(separator: ", "))
        Focusable floating windows: \(windowFocusPerformer.focusableFloatingWindows.map { "\($0.bundleIdentifier) \"\($0.title)\"" }.sorted().joined(separator: ", "))
      """
    )
  }

  private func updateEventTapState() {
    eventTap.isEnabled = isEnabled
    updateCommandKeyState()
  }

  private func updateCommandKeyState() {
    self.isCommandKeyPressed = CGEventSource.flagsState(.combinedSessionState).contains(.maskCommand)
  }

  private func refreshDisplayBounds() {
    resetDisplayCrossingTracking()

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

  private func updateCursorDisplayIndex(for location: CGPoint) -> Bool {
    guard let displayIndex = displayBounds.firstIndex(where: { $0.contains(location) }) else {
      return false
    }

    let didCrossDisplay = cursorDisplayIndex != nil && displayIndex != cursorDisplayIndex

    self.cursorDisplayIndex = displayIndex

    return didCrossDisplay
  }

  private func resetDisplayCrossingTracking() {
    self.cursorDisplayIndex = nil
    self.hasPendingDisplayCrossing = false
  }

  private func handleCGEvent(_ event: CGEvent) {
    switch event.type {
    case .mouseMoved:
      let didCrossDisplay = updateCursorDisplayIndex(for: event.location)

      guard isEnabled, !isCommandKeyPressed else {
        break
      }

      if didCrossDisplay {
        self.hasPendingDisplayCrossing = true
      }

      guard event.location.squaredDistance(to: lastMouseLocation) > jitterThresholdSquared else {
        break
      }

      self.lastMouseLocation = event.location
      self.lastMouseMoveTime = .now

      let isDisplayCrossing = hasPendingDisplayCrossing

      self.hasPendingDisplayCrossing = false

      if isDisplayCrossing {
        self.pendingFocusDelay = crossDisplayHoverDelay
        scheduleDebounceTimer(after: crossDisplayHoverDelay)
      } else if pendingFocusDelay == nil {
        self.pendingFocusDelay = hoverDelay
        scheduleDebounceTimer(after: hoverDelay)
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

  private func handleFocusChange(_ focusChange: FocusChangeMonitor.FocusChange) {
    let now = ContinuousClock.now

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

  private func recordFocusedTarget(processIdentifier: pid_t, windowID: CGWindowID) {
    self.lastFocusedTarget = FocusedTarget(processIdentifier: processIdentifier, windowID: windowID, time: .now)
  }

  private func handleTimerEvent() {
    guard let pendingFocusDelay else {
      return
    }

    guard isEnabled, !isCommandKeyPressed else {
      cancelPendingFocus()
      return
    }

    let now = ContinuousClock.now
    let focusDeadline = lastMouseMoveTime + pendingFocusDelay

    guard now >= focusDeadline else {
      scheduleDebounceTimer(after: focusDeadline - now)
      return
    }

    self.pendingFocusDelay = nil

    if isInFocusChangeGracePeriod {
      return
    }

    focusTask?.cancel()
    self.focusTask = Task { [weak self, windowFocusPerformer, lastMouseLocation] in
      await windowFocusPerformer.focusWindow(at: lastMouseLocation) { processIdentifier, windowID in
        guard let self, !Task.isCancelled else {
          return false
        }

        self.recordFocusedTarget(processIdentifier: processIdentifier, windowID: windowID)
        return true
      }
    }
  }

  private func scheduleDebounceTimer(after delay: Duration) {
    debounceTimer.schedule(deadline: .now() + delay.dispatchTimeInterval)
  }

  private func cancelPendingFocus() {
    focusTask?.cancel()

    self.focusTask = nil
    self.pendingFocusDelay = nil
    self.hasPendingDisplayCrossing = false
  }
}

@MainActor
private final class AppDelegate: NSObject, AgentDelegate {
  private var focusManager: FocusManager?

  func applicationDidFinishLaunching(_ notification: Notification) {
    AXUIElement.setGlobalMessagingTimeout(seconds: 0.5)

    do {
      self.focusManager = try FocusManager(
        hoverDelay: Configuration.hoverDelay,
        crossDisplayHoverDelay: Configuration.crossDisplayHoverDelay,
        focusChangeGracePeriod: Configuration.focusChangeGracePeriod,
        jitterThreshold: Configuration.jitterThreshold,
        exemptBundleIdentifiers: Configuration.exemptBundleIdentifiers,
        focusableFloatingWindows: Configuration.focusableFloatingWindows
      )
    } catch {
      Log.error(error.localizedDescription)
      exit(EXIT_FAILURE)
    }
  }

  func applicationWillTerminate(_ notification: Notification) {
    self.focusManager = nil
  }

  func handleIPCCommand(_ ipcCommand: IPCCommand) {
    switch ipcCommand {
    case .toggle: focusManager?.toggleEnabled()
    case .printLog: focusManager?.logDiagnosticReport()
    case .quit: NSApplication.shared.terminate(nil)
    }
  }
}

private enum IPCCommand: String, AgentIPCCommand {
  case toggle
  case printLog = "print-log"
  case quit
}

@main
enum FocusFollowsMouse {
  static func main() {
    Agent.run(subsystem: Configuration.subsystem, activationPolicy: .prohibited) {
      AppDelegate()
    }
  }
}
