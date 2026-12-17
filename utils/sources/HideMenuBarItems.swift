// Shared: Accessibility Agent Comparable FileWatcher Log Permission PrivateFramework ProcessLineStream RunningProcess
// Shared: SkyLightFramework Spaces

import AppKit
import System

private enum Configuration {
  static let subsystem = "industries.britown.HideMenuBarItems"
  static let shouldSuppressLiveActivityItems = true
}

private extension NSScreen {
  var notchXRange: ClosedRange<Int>? {
    // `auxiliaryTopLeftArea` starts at the display's left edge, so subtracting `leftArea.minX` yields display-local x
    // coordinates.
    if let leftArea = auxiliaryTopLeftArea,
      let rightArea = auxiliaryTopRightArea,
      leftArea.maxX < rightArea.minX
    {
      Int(leftArea.width.rounded(.down))...Int((rightArea.minX - leftArea.minX).rounded(.up))
    } else {
      nil
    }
  }
}

private struct MenuBarClientCoreFramework {
  enum Error: Swift.Error, LocalizedError {
    case failedToInstantiate(className: String)

    var errorDescription: String? {
      switch self {
      case .failedToInstantiate(let className):
        "Failed to instantiate \(className)."
      }
    }
  }

  @MainActor
  final class AssessmentModeAssertion {
    private var underlyingAssertion: AnyObject?
    private let invalidateSelector: Selector
    private let invalidateImplementation: InvalidateIMP

    fileprivate init(
      underlyingAssertion: AnyObject,
      invalidateSelector: Selector,
      invalidateImplementation: InvalidateIMP
    ) {
      self.underlyingAssertion = underlyingAssertion
      self.invalidateSelector = invalidateSelector
      self.invalidateImplementation = invalidateImplementation
    }

    isolated deinit {
      invalidate()
    }

    func invalidate() {
      guard let underlyingAssertion else {
        return
      }

      self.underlyingAssertion = nil

      invalidateImplementation(underlyingAssertion, invalidateSelector)
    }
  }

  fileprivate typealias InvalidateIMP = @Sendable @convention(c) (AnyObject, Selector) -> Void

  private typealias AllocIMP = @Sendable @convention(c) (AnyClass, Selector) -> Unmanaged<AnyObject>?
  private typealias InitIMP = @Sendable @convention(c) (Unmanaged<AnyObject>, Selector) -> Unmanaged<AnyObject>?
  private typealias ActivateIMP =
    @Sendable @convention(c) (
      AnyObject,
      Selector,
      AnyObject,
      @escaping @Sendable @convention(block) (NSError?) -> Void
    ) -> Void

  private static let configurationClassName = "MBAssessmentModeConfiguration"
  private static let assertionClassName = "MBAssessmentModeAssertion"

  private let configurationClass: AnyClass
  private let configurationAlloc: (selector: Selector, implementation: AllocIMP)
  private let configurationInitUnrestricted: (selector: Selector, implementation: InitIMP)
  private let assertionClass: AnyClass
  private let assertionAlloc: (selector: Selector, implementation: AllocIMP)
  private let assertionInit: (selector: Selector, implementation: InitIMP)
  private let assertionActivate: (selector: Selector, implementation: ActivateIMP)
  private let assertionInvalidate: (selector: Selector, implementation: InvalidateIMP)

  init() throws(PrivateFramework.Error) {
    let framework = try PrivateFramework(named: "MenuBarClientCore")
    let configurationClass: AnyClass = try framework.objcClass(named: Self.configurationClassName)
    let assertionClass: AnyClass = try framework.objcClass(named: Self.assertionClassName)

    self.configurationClass = configurationClass
    self.configurationAlloc = try framework.classMethod(named: "alloc", on: configurationClass)
    self.configurationInitUnrestricted = try framework.instanceMethod(
      named: "initWithUnrestrictedMenuBarItems",
      on: configurationClass
    )
    self.assertionClass = assertionClass
    self.assertionAlloc = try framework.classMethod(named: "alloc", on: assertionClass)
    self.assertionInit = try framework.instanceMethod(named: "init", on: assertionClass)
    self.assertionActivate = try framework.instanceMethod(
      named: "activateWithConfiguration:completionHandler:",
      on: assertionClass
    )
    self.assertionInvalidate = try framework.instanceMethod(named: "invalidate", on: assertionClass)
  }

  @MainActor
  func activateUnrestrictedAssessmentMode() async throws -> AssessmentModeAssertion {
    try Task.checkCancellation()

    guard
      let allocatedConfiguration = configurationAlloc.implementation(configurationClass, configurationAlloc.selector),
      let configuration = configurationInitUnrestricted.implementation(
        allocatedConfiguration,
        configurationInitUnrestricted.selector
      )?.takeRetainedValue()
    else {
      throw Error.failedToInstantiate(className: Self.configurationClassName)
    }

    guard
      let allocatedAssertion = assertionAlloc.implementation(assertionClass, assertionAlloc.selector),
      let underlyingAssertion = assertionInit.implementation(
        allocatedAssertion,
        assertionInit.selector
      )?.takeRetainedValue()
    else {
      throw Error.failedToInstantiate(className: Self.assertionClassName)
    }

    do {
      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Swift.Error>) in
        assertionActivate.implementation(underlyingAssertion, assertionActivate.selector, configuration) { error in
          if let error {
            continuation.resume(throwing: error)
          } else {
            continuation.resume()
          }
        }
      }
    } catch {
      try Task.checkCancellation()
      throw error
    }

    let assertion = AssessmentModeAssertion(
      underlyingAssertion: underlyingAssertion,
      invalidateSelector: assertionInvalidate.selector,
      invalidateImplementation: assertionInvalidate.implementation
    )

    // If cancelled while activation was in flight, throwing here drops `assertion` so its `isolated deinit`
    // invalidates the newly activated underlying assertion on the main actor.
    try Task.checkCancellation()

    return assertion
  }
}

private enum MenuBarAgentPositionStore {
  enum Error: Swift.Error, LocalizedError {
    case permissionDenied(path: String)
    case notReadable(path: String, underlyingError: any Swift.Error)

    var errorDescription: String? {
      switch self {
      case .permissionDenied(let path):
        "MenuBarAgent preferences not readable at '\(path)' (Full Disk Access not granted)."

      case .notReadable(let path, let underlyingError):
        "Failed to read MenuBarAgent preferences at '\(path)': \(underlyingError.localizedDescription)"
      }
    }
  }

  enum PositionUpdateResult {
    case unchanged
    case updated
    case missingReferencePosition
    case failed
  }

  private enum PositionsTableReadResult {
    case table([String: Any])
    case missing
    case unreadable
  }

  private static let statusItemOwner = Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
  private static let preferencesURL = URL.homeDirectory.appending(
    path: "Library/Group Containers/com.apple.MenuBar/Library/Preferences/com.apple.MenuBar.plist"
  )
  private static let preferencesPath = preferencesURL.path(percentEncoded: false)
  private static let positionsKey = "TrailingItemPreferredPositions"
  private static let positionTolerance = 0.001

  static func ensureAccessible() throws(Error) {
    do {
      try FileDescriptor.open(FilePath(preferencesPath), .readOnly).close()

    } catch Errno.noSuchFileOrDirectory {
      // MenuBarAgent may not have written the file yet; `position(ofStatusItemWithAutosaveName:)` handles its absence
      // gracefully.
      return

    } catch Errno.notPermitted, Errno.permissionDenied {
      throw .permissionDenied(path: preferencesPath)

    } catch {
      throw .notReadable(path: preferencesPath, underlyingError: error)
    }
  }

  static func position(ofStatusItemWithAutosaveName autosaveName: String) -> Double? {
    return positionsTable()?[positionKey(forAutosaveName: autosaveName)] as? Double
  }

  static func positions(ofStatusItemsWithAutosaveNames autosaveNames: [String]) -> [String: Double] {
    guard let table = positionsTable() else {
      return [:]
    }

    return Dictionary(
      autosaveNames.compactMap { autosaveName in
        (table[positionKey(forAutosaveName: autosaveName)] as? Double).map { (autosaveName, $0) }
      },
      uniquingKeysWith: { first, _ in first }
    )
  }

  static func autosaveName(prefix: String, suffix: String) -> String {
    return "\(prefix)\(suffix)"
  }

  static func setPositions(
    ofStatusItemsWithAutosaveNamePrefix prefix: String,
    suffixes: [String],
    leftOfStatusItemWithAutosaveName referenceAutosaveName: String,
    maximumIncrement: Double
  ) -> PositionUpdateResult {
    let autosaveNames = suffixes.map { autosaveName(prefix: prefix, suffix: $0) }
    let domain = preferencesPath as CFString

    // Read through CFPreferences before writing so we merge against `cfprefsd`'s latest table rather than risking
    // clobbering unflushed writes from the plist file.
    CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)

    let referenceKey = positionKey(forAutosaveName: referenceAutosaveName)

    guard
      let table = CFPreferencesCopyValue(
        positionsKey as CFString,
        domain,
        kCFPreferencesCurrentUser,
        kCFPreferencesAnyHost
      ) as? [String: Any]
    else {
      // `CFPreferencesCopyValue` returns `nil` for both a missing table and a `cfprefsd` failure; inspect the plist
      // directly to tell a genuinely absent reference position apart from a read failure.
      switch readPositionsTable() {
      case .table(let fallbackTable):
        return fallbackTable[referenceKey] is Double ? .failed : .missingReferencePosition

      case .missing:
        return .missingReferencePosition

      case .unreadable:
        return .failed
      }
    }

    guard let referencePosition = table[referenceKey] as? Double else {
      return .missingReferencePosition
    }

    let keyPrefix = positionKey(forAutosaveName: prefix)

    // Positions are measured from the menu bar's right edge, so larger values lie further left.
    let nearestLeftPosition =
      table
      .compactMap { key, value -> Double? in
        guard
          key != referenceKey,
          !key.hasPrefix(keyPrefix),
          let position = value as? Double,
          position > referencePosition
        else {
          return nil
        }

        return position
      }
      .min()

    let leftMaximumSpan = nearestLeftPosition.map { $0 - referencePosition } ?? .infinity
    // MenuBarAgent stores positions as 32-bit floats, so stay above float ULP resolution.
    let minimumFloatStep = Double(Float(referencePosition).ulp) * 4
    let increment = max(min(maximumIncrement, leftMaximumSpan / Double(autosaveNames.count + 1)), minimumFloatStep)
    let tolerance = min(positionTolerance, increment / 4)
    let currentPositions = table.filter { $0.key.hasPrefix(keyPrefix) }
    let newPositions = Dictionary(
      uniqueKeysWithValues: autosaveNames.enumerated().map { index, autosaveName in
        (positionKey(forAutosaveName: autosaveName), referencePosition + Double(index + 1) * increment)
      }
    )

    // Positions round-trip through 32-bit floats, so an exact comparison would rewrite them on every check.
    let isUpToDate =
      currentPositions.count == newPositions.count
      && newPositions.allSatisfy { key, position in
        (currentPositions[key] as? Double).map { abs($0 - position) <= tolerance } ?? false
      }

    guard !isUpToDate else {
      return .unchanged
    }

    let newTable =
      table
      .filter { !$0.key.hasPrefix(keyPrefix) }
      .merging(newPositions) { $1 }

    CFPreferencesSetValue(
      positionsKey as CFString,
      newTable as CFDictionary,
      domain,
      kCFPreferencesCurrentUser,
      kCFPreferencesAnyHost
    )

    return CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) ? .updated : .failed
  }

  static func changes() throws(FileWatcher.Error) -> AsyncStream<Void> {
    return try FileWatcher.changes(to: preferencesURL)
  }

  // Key format in MenuBarAgent's `TrailingItemPreferredPositions` table: `status:<owner>::<autosaveName>`, where
  // `<owner>` is the bundle identifier, or the process name for unbundled executables.
  private static func positionKey(forAutosaveName autosaveName: String) -> String {
    return "status:\(statusItemOwner)::\(autosaveName)"
  }

  private static func positionsTable() -> [String: Any]? {
    guard case .table(let table) = readPositionsTable() else {
      return nil
    }

    return table
  }

  private static func readPositionsTable() -> PositionsTableReadResult {
    // Read from the file directly for read-only queries, as CFPreferences caches a domain as missing if MenuBarAgent
    // hasn't written it yet.
    let data: Data

    do {
      data = try Data(contentsOf: preferencesURL)

    } catch CocoaError.fileReadNoSuchFile {
      return .missing

    } catch {
      return .unreadable
    }

    guard
      let preferences = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    else {
      return .unreadable
    }

    guard let value = preferences[positionsKey] else {
      return .missing
    }

    guard let table = value as? [String: Any] else {
      return .unreadable
    }

    return .table(table)
  }
}

private final class MenuBarAgentOverflowMonitor: Sendable {
  let events: AsyncStream<Void>

  private static let logExecutableURL = URL(filePath: "/usr/bin/log")
  private static let logPredicate = """
    process == "MenuBarAgent" AND subsystem == "com.apple.menubar" AND category == "analytics" \
    AND eventMessage CONTAINS "overflow.indicatorShown"
    """
  private static let logArguments = ["stream", "--style", "ndjson", "--predicate", logPredicate]
  private static let initialRestartDelay: Duration = .seconds(5)
  private static let maximumRestartDelay: Duration = .seconds(60)
  private static let minimumHealthyRunDuration: Duration = .seconds(30)

  private let continuation: AsyncStream<Void>.Continuation
  private let monitoringTask: Task<Void, Never>

  init() {
    let (events, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))

    let monitoringTask = Task {
      Self.terminateOrphanedLogProcesses()

      var restartDelay = Self.initialRestartDelay

      while !Task.isCancelled {
        let startedAt = ContinuousClock.now
        let streamError: any Error?

        do {
          let stream = try Self.startStream()

          // `onCancel` terminates the child process synchronously during shutdown; a cancel racing with `startStream()`
          // is left for `terminateOrphanedLogProcesses()` to clean up on the next launch.
          try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await Self.consume(stream) {
              restartDelay = Self.initialRestartDelay
              continuation.yield()
            }
          } onCancel: {
            stream.terminate()
          }

          streamError = nil

        } catch is CancellationError {
          return

        } catch {
          streamError = error
        }

        guard !Task.isCancelled else {
          return
        }

        if ContinuousClock.now - startedAt >= Self.minimumHealthyRunDuration {
          restartDelay = Self.initialRestartDelay
        }

        if let streamError {
          Log.error("Failed to stream MenuBarAgent log: \(streamError.localizedDescription)")
        } else {
          Log.error("MenuBarAgent log stream ended.")
        }

        Log.info("Restarting MenuBarAgent log stream in \(restartDelay).")

        do {
          try await Task.sleep(for: restartDelay)
        } catch {
          return
        }

        restartDelay = min(restartDelay * 2, Self.maximumRestartDelay)
      }
    }

    continuation.onTermination = { _ in
      monitoringTask.cancel()
    }

    self.events = events
    self.continuation = continuation
    self.monitoringTask = monitoringTask
  }

  deinit {
    terminate()
  }

  func terminate() {
    monitoringTask.cancel()
    continuation.finish()
  }

  // If the parent crashes or is force-killed, a child `log stream` survives until it next writes to the closed pipe.
  private static func terminateOrphanedLogProcesses() {
    let currentUserIdentifier = getuid()
    let expectedExecutablePath = FilePath(logExecutableURL.path(percentEncoded: false))

    for process in RunningProcess(processIdentifier: 1).childProcesses {
      guard
        let bsdInfo = process.bsdInfo,
        bsdInfo.parentProcessIdentifier == 1,
        bsdInfo.userIdentifier == currentUserIdentifier,
        process.executablePath == expectedExecutablePath,
        let arguments = process.arguments,
        arguments.dropFirst().elementsEqual(logArguments)
      else {
        continue
      }

      if kill(process.processIdentifier, SIGTERM) != 0 {
        let error = Errno(rawValue: errno)

        if error != .noSuchProcess {
          Log.error("Failed to terminate orphaned log stream process \(process.processIdentifier): \(error).")
        }
      }
    }
  }

  private static func startStream() throws -> ProcessLineStream {
    return try ProcessLineStream(
      executableURL: logExecutableURL,
      arguments: logArguments,
      shouldCaptureStandardError: true
    )
  }

  private static func consume(_ stream: ProcessLineStream, onEvent: () -> Void) async throws {
    async let standardErrorCompletion: Void = logStandardError(of: stream)

    // Declared after `async let` so cleanups run in reverse order, terminating the child process before awaiting stderr
    // EOF.
    defer {
      stream.terminate()
    }

    // Each event is a line holding a JSON object; the header line `log` prints first does not start with `{`.
    for try await line in stream.standardOutputLines where line.hasPrefix("{") {
      onEvent()
    }

    await standardErrorCompletion
  }

  private static func logStandardError(of stream: ProcessLineStream) async {
    guard let standardErrorLines = stream.standardErrorLines else {
      return
    }

    do {
      for try await line in standardErrorLines where !line.isEmpty {
        Log.error("MenuBarAgent log stream error: \(line)")
      }
    } catch {
      // Stream teardown or cancellation ends stderr reading; stdout reports any stream error.
    }
  }
}

private enum MenuBarAgentLayoutInspector {
  enum Error: Swift.Error, LocalizedError {
    case notRunning
    case layoutNotSettled

    var errorDescription: String? {
      switch self {
      case .notRunning:
        "MenuBarAgent is not running."

      case .layoutNotSettled:
        "MenuBarAgent layout did not settle within \(MenuBarAgentLayoutInspector.layoutSettleTimeout)."
      }
    }
  }

  struct MenuBarLayout {
    let screen: NSScreen
    let notchXRange: ClosedRange<Int>?
    let visibleStatusItemsMinX: CGFloat
    let reservedLiveActivitiesSpan: CGFloat
    let hasOwnStatusItemsInOverflow: Bool
  }

  private struct ScreenDescriptor: Sendable {
    let displayIdentifier: DisplayIdentifier?
    let notchXRange: ClosedRange<Int>?
  }

  private struct WindowSnapshot {
    let overflowIndicatorFrames: [CGRect]
    let liveActivityFrames: [CGRect]
    let ownStatusItemFrames: [CGRect]
    let otherStatusItemFrames: [CGRect]
  }

  private struct WindowMeasurement: Sendable {
    let visibleStatusItemsMinX: CGFloat
    let reservedLiveActivitiesSpan: CGFloat
    let hasOwnStatusItemsInOverflow: Bool
  }

  private static let menuBarAgentBundleIdentifier = "com.apple.MenuBarAgent"
  private static let overflowIndicatorAXIdentifierPrefix = "menu-bar-overflow-indicator"
  private static let liveActivityAXSubrole = "AXLiveActivity"

  // MenuBarAgent updates its accessibility tree atomically, typically 100–200 ms after a layout change, without posting
  // a notification. Removed menu bar items may remain in the tree temporarily with stale frames.
  private static let layoutPollInterval: Duration = .milliseconds(50)
  private static let layoutSettleTimeout: Duration = .seconds(2)

  static func widthCounts(from widths: some Sequence<CGFloat>) -> [Int: Int] {
    return Dictionary(widths.map { (Int($0.rounded()), 1) }, uniquingKeysWith: +)
  }

  @MainActor
  static func settledMenuBarLayouts(
    ownStatusItemWidthCounts: () -> [Int: Int],
    maximumWaitForAllMenuBarLayouts: Duration = .zero,
    maximumWaitForOwnStatusItemOverflow: Duration = .zero,
    using skyLightFramework: SkyLightFramework
  ) async throws -> [MenuBarLayout] {
    let deadline = ContinuousClock.now + layoutSettleTimeout
    let allMenuBarLayoutsDeadline =
      maximumWaitForAllMenuBarLayouts > .zero ? ContinuousClock.now + maximumWaitForAllMenuBarLayouts : nil
    let ownStatusItemOverflowDeadline =
      maximumWaitForOwnStatusItemOverflow > .zero ? ContinuousClock.now + maximumWaitForOwnStatusItemOverflow : nil

    while true {
      do {
        guard
          let menuBarAgent = NSRunningApplication.runningApplications(
            withBundleIdentifier: menuBarAgentBundleIdentifier
          ).first
        else {
          throw Error.notRunning
        }

        let screens = NSScreen.screens

        let screenDescriptors = screens.map {
          ScreenDescriptor(displayIdentifier: $0.displayIdentifier, notchXRange: $0.notchXRange)
        }

        let widthCounts = ownStatusItemWidthCounts()
        let windowMeasurements = try await measureMenuBarWindows(
          menuBarAgentProcessIdentifier: menuBarAgent.processIdentifier,
          screenDescriptors: screenDescriptors,
          ownStatusItemWidthCounts: widthCounts,
          using: skyLightFramework
        )
        let menuBarLayouts = screens.indices.compactMap { screenIndex in
          windowMeasurements[screenIndex].map { measurement in
            MenuBarLayout(
              screen: screens[screenIndex],
              notchXRange: screenDescriptors[screenIndex].notchXRange,
              visibleStatusItemsMinX: measurement.visibleStatusItemsMinX,
              reservedLiveActivitiesSpan: measurement.reservedLiveActivitiesSpan,
              hasOwnStatusItemsInOverflow: measurement.hasOwnStatusItemsInOverflow
            )
          }
        }

        let expectedMenuBarLayoutCount = NSScreen.screensHaveSeparateSpaces ? screens.count : min(screens.count, 1)
        // When the screen is locked or displays are asleep, return an empty layout at the deadline instead of treating
        // the absence of menu bar windows as an unsettled layout.
        let isWaitingForAnyMenuBarLayout = expectedMenuBarLayoutCount > 0 && menuBarLayouts.isEmpty

        // Menu bar windows for newly connected displays may not exist yet.
        let isWaitingForRemainingMenuBarLayouts =
          allMenuBarLayoutsDeadline.map {
            ContinuousClock.now < $0 && menuBarLayouts.count < expectedMenuBarLayoutCount
          } ?? false

        let isWaitingForOwnStatusItemOverflow =
          ownStatusItemOverflowDeadline.map {
            ContinuousClock.now < $0 && !menuBarLayouts.contains(where: \.hasOwnStatusItemsInOverflow)
          } ?? false

        if (!isWaitingForAnyMenuBarLayout
          && !isWaitingForRemainingMenuBarLayouts
          && !isWaitingForOwnStatusItemOverflow)
          || ContinuousClock.now >= deadline
        {
          return menuBarLayouts
        }
      } catch Error.layoutNotSettled {
        guard ContinuousClock.now < deadline else {
          throw Error.layoutNotSettled
        }
      }

      try await Task.sleep(for: layoutPollInterval)
    }
  }

  @concurrent
  private static func measureMenuBarWindows(
    menuBarAgentProcessIdentifier: pid_t,
    screenDescriptors: [ScreenDescriptor],
    ownStatusItemWidthCounts: [Int: Int],
    using skyLightFramework: SkyLightFramework
  ) async throws -> [Int: WindowMeasurement] {
    let applicationElement = AXUIElement.element(for: menuBarAgentProcessIdentifier)

    var measurements: [Int: WindowMeasurement] = [:]

    do {
      for menuBarWindow in try applicationElement.value(for: .windows, as: [AXUIElement].self) {
        let menuBarWindowID: CGWindowID

        do {
          menuBarWindowID = try menuBarWindow.windowID()
        } catch AXError.illegalArgument {
          // Non-backed or transient AX windows without a `CGWindowID` return `.illegalArgument`; skip them.
          continue
        }

        // Some displays have more than one menu bar window; they contain the same items.
        guard
          let displayIdentifier = skyLightFramework.displayIdentifier(forWindow: menuBarWindowID),
          let matchedScreenIndex = screenDescriptors.firstIndex(where: { $0.displayIdentifier == displayIdentifier }),
          measurements[matchedScreenIndex] == nil
        else {
          continue
        }

        guard
          let attributes = try menuBarWindow.values(for: [.subrole, .position, .size]),
          !hasUnexpectedOptionalAttributeError(attributes[.subrole])
        else {
          throw Error.layoutNotSettled
        }

        // MenuBarAgent also creates non-dialog utility windows (such as `MenuBarRevealShield` over a notched display
        // when the menu bar is hidden); only dialog windows contain menu bar items.
        guard (attributes[.subrole] as? String) == NSAccessibility.Subrole.dialog.rawValue else {
          continue
        }

        guard let menuBarWindowFrame = AXUIElement.frame(from: attributes) else {
          throw Error.layoutNotSettled
        }

        let windowSnapshot = try windowSnapshot(from: menuBarWindow)

        measurements[matchedScreenIndex] = try measure(
          windowSnapshot,
          inWindowFrame: menuBarWindowFrame,
          notchXRange: screenDescriptors[matchedScreenIndex].notchXRange,
          ownStatusItemWidthCounts: ownStatusItemWidthCounts
        )

        if measurements.count == screenDescriptors.count {
          break
        }
      }

    } catch let error as AXError where isTransientLayoutError(error) {
      throw Error.layoutNotSettled

    } catch AXUIElement.Error.typeMismatch {
      throw Error.layoutNotSettled
    }

    return measurements
  }

  private static func windowSnapshot(from menuBarWindow: AXUIElement) throws -> WindowSnapshot {
    let processIdentifier = ProcessInfo.processInfo.processIdentifier
    var overflowIndicatorFrames: [CGRect] = []
    var liveActivityFrames: [CGRect] = []
    var ownStatusItemFrames: [CGRect] = []
    var otherStatusItemFrames: [CGRect] = []

    for menuBarItem in try menuBarWindow.children() {
      guard
        let attributes = try menuBarItem.values(for: [.position, .size, .subrole, .identifier, .children]),
        let frame = AXUIElement.frame(from: attributes),
        !hasUnexpectedOptionalAttributeError(attributes[.subrole]),
        !hasUnexpectedOptionalAttributeError(attributes[.identifier]),
        !hasUnexpectedOptionalAttributeError(attributes[.children])
      else {
        throw Error.layoutNotSettled
      }

      // Departing menu bar items briefly report zero width.
      guard frame.width > 0 else {
        continue
      }

      if (attributes[.identifier] as? String)?.hasPrefix(overflowIndicatorAXIdentifierPrefix) == true {
        overflowIndicatorFrames.append(frame)
        continue
      }

      if (attributes[.subrole] as? String) == liveActivityAXSubrole {
        liveActivityFrames.append(frame)
        continue
      }

      // MenuBarAgent hosts each status item in an AX container whose first child is the owning app's remote element.
      let firstChild = (attributes[.children] as? [AXUIElement])?.first

      if firstChild.flatMap({ try? $0.processIdentifier() }) == processIdentifier {
        ownStatusItemFrames.append(frame)
      } else {
        otherStatusItemFrames.append(frame)
      }
    }

    return WindowSnapshot(
      overflowIndicatorFrames: overflowIndicatorFrames,
      liveActivityFrames: liveActivityFrames,
      ownStatusItemFrames: ownStatusItemFrames,
      otherStatusItemFrames: otherStatusItemFrames
    )
  }

  private static func measure(
    _ windowSnapshot: WindowSnapshot,
    inWindowFrame menuBarWindowFrame: CGRect,
    notchXRange: ClosedRange<Int>?,
    ownStatusItemWidthCounts: [Int: Int]
  ) throws -> WindowMeasurement {
    // Until MenuBarAgent applies this process's latest status item lengths, they report prior widths or stale
    // duplicates.
    let observedWidthCounts = widthCounts(from: windowSnapshot.ownStatusItemFrames.map(\.width))

    guard observedWidthCounts.allSatisfy({ width, count in count <= (ownStatusItemWidthCounts[width] ?? 0) }) else {
      throw Error.layoutNotSettled
    }

    let nonOverflowingOwnStatusItemFrames = windowSnapshot.ownStatusItemFrames.filter {
      !isOverflowing($0, overflowIndicatorFrames: windowSnapshot.overflowIndicatorFrames)
    }

    let nonOverflowingOtherStatusItemFrames = windowSnapshot.otherStatusItemFrames.filter {
      !isOverflowing($0, overflowIndicatorFrames: windowSnapshot.overflowIndicatorFrames)
    }

    let isOverlappingOwnStatusItem = hasOverlappingFrames(nonOverflowingOwnStatusItemFrames)
    let isOverlappingOtherStatusItem = nonOverflowingOwnStatusItemFrames.contains { ownStatusItemFrame in
      nonOverflowingOtherStatusItemFrames.contains { $0.intersection(ownStatusItemFrame).width > 1 }
    }

    // Removed status items linger briefly with stale frames that overlap their replacements, so any overlap means the
    // layout has not yet settled.
    if isOverlappingOwnStatusItem || isOverlappingOtherStatusItem {
      throw Error.layoutNotSettled
    }

    // On notched displays, MenuBarAgent always reserves space for Live Activity items to the right of the notch. Wait
    // for them to stop overlapping, and measure only those on that side to avoid spanning the notch. On other displays,
    // Live Activity items are dropped alongside hidden status items, so no space is reserved.
    let reservedLiveActivitiesSpan: CGFloat

    if let notchXRange {
      let rightOfNotchMinX = menuBarWindowFrame.minX + CGFloat(notchXRange.upperBound) - 1
      let rightOfNotchLiveActivityFrames = windowSnapshot.liveActivityFrames.filter { $0.minX >= rightOfNotchMinX }

      if hasOverlappingFrames(rightOfNotchLiveActivityFrames) {
        throw Error.layoutNotSettled
      }

      reservedLiveActivitiesSpan = liveActivitiesSpan(from: rightOfNotchLiveActivityFrames)
    } else {
      reservedLiveActivitiesSpan = 0
    }

    let candidateVisibleStatusItemsMinX =
      (windowSnapshot.overflowIndicatorFrames + windowSnapshot.ownStatusItemFrames).map(\.maxX).max()
      ?? -CGFloat.infinity
    let visibleStatusItemsMinX =
      nonOverflowingOtherStatusItemFrames
      .map(\.minX)
      .filter { $0 >= candidateVisibleStatusItemsMinX - 1 }
      .min() ?? menuBarWindowFrame.maxX

    return WindowMeasurement(
      visibleStatusItemsMinX: visibleStatusItemsMinX - menuBarWindowFrame.minX,
      reservedLiveActivitiesSpan: reservedLiveActivitiesSpan,
      hasOwnStatusItemsInOverflow: nonOverflowingOwnStatusItemFrames.count < windowSnapshot.ownStatusItemFrames.count
    )
  }

  private static func isTransientLayoutError(_ error: AXError) -> Bool {
    switch error {
    case .invalidUIElement, .cannotComplete, .noValue, .attributeUnsupported: true
    default: false
    }
  }

  private static func hasUnexpectedOptionalAttributeError(_ attributeValue: Any?) -> Bool {
    guard let error = AXError(attributeValue: attributeValue) else {
      return false
    }

    return error != .attributeUnsupported && error != .noValue
  }

  private static func hasOverlappingFrames(_ frames: [CGRect]) -> Bool {
    return frames.enumerated().contains { index, frame in
      frames.dropFirst(index + 1).contains { $0.intersection(frame).width > 1 }
    }
  }

  // Overflowing status items collapse behind the `«` overflow indicator with their right edge inside the indicator's
  // horizontal bounds.
  private static func isOverflowing(_ frame: CGRect, overflowIndicatorFrames: [CGRect]) -> Bool {
    // Allow 1 pt beyond the right edge to account for rounding differences.
    return overflowIndicatorFrames.contains { frame.maxX > $0.minX && frame.maxX <= $0.maxX + 1 }
  }

  // Measures the span of Live Activity items, including MenuBarAgent's ~16 pt spacing between them. Excludes the gap
  // after the rightmost Live Activity item, which MenuBarAgent increases from 8 pt to 40 pt when status items overflow
  // or are dropped.
  private static func liveActivitiesSpan(from liveActivityFrames: [CGRect]) -> CGFloat {
    guard
      let minX = liveActivityFrames.map(\.minX).min(),
      let maxX = liveActivityFrames.map(\.maxX).max()
    else {
      return 0
    }

    return maxX - minX
  }
}

private enum MenuBarOwnerLayoutInspector {
  struct Metrics: Sendable {
    let appNameMaxX: CGFloat
    let menusMaxX: CGFloat
  }

  @MainActor
  static func metrics(for screen: NSScreen) async -> Metrics? {
    guard let menuBarOwner = NSWorkspace.shared.menuBarOwningApplication else {
      return nil
    }

    return await metrics(for: menuBarOwner.processIdentifier, screenFrame: screen.frame)
  }

  @concurrent
  private static func metrics(for processIdentifier: pid_t, screenFrame: CGRect) async -> Metrics? {
    let applicationElement = AXUIElement.element(for: processIdentifier)

    guard
      let menuBar = try? applicationElement.value(for: .menuBar, as: AXUIElement.self),
      let menuItems = try? menuBar.children(),
      menuItems.count >= 2,
      let appleMenuFrame = try? menuItems[0].frame(),
      let appNameFrame = try? menuItems[1].frame(),
      let lastMenuFrame = try? menuItems.last?.frame()
    else {
      return nil
    }

    // Anchor on the Apple menu's x-offset rather than y-coordinates, since macOS can report stacked displays' menu bar
    // y-values relative to the topmost display.
    let appleMenuOffset = appleMenuFrame.minX - screenFrame.minX

    guard
      appleMenuFrame.width > 0,
      appleMenuOffset >= -1,
      appleMenuOffset <= appleMenuFrame.width,
      appNameFrame.minX >= appleMenuFrame.minX - 1,
      appNameFrame.maxX > appleMenuFrame.maxX,
      lastMenuFrame.maxX >= appNameFrame.maxX,
      lastMenuFrame.maxX < screenFrame.maxX
    else {
      return nil
    }

    return Metrics(
      appNameMaxX: appNameFrame.maxX - screenFrame.minX,
      menusMaxX: lastMenuFrame.maxX - screenFrame.minX
    )
  }
}

private struct StatusItemLengths: Sendable {
  let boundary: Int
  let spacers: [Int]

  var rightToLeft: [Int] { [boundary] + spacers }
}

// Chooses status item lengths that hide menu bar items without showing MenuBarAgent's `«` overflow indicator: on each
// display, the first status item that doesn't fit must also exceed the width of the overflow area (spanning from the
// right edge of the app name menu to where the overflow indicator would appear), causing MenuBarAgent to drop that
// status item and every menu bar item to its left.
private enum StatusItemLengthSolver {
  struct DisplayConstraints: Sendable {
    let width: Int
    let visibleStatusItemsMinX: Int
    let reservedLiveActivitiesSpan: Int
    let overflowAreaMinX: Int
    let notchXRange: ClosedRange<Int>?
    let isPrioritized: Bool
    var visibleStatusItemsShiftTolerance: Int

    // MenuBarAgent ignores status items wider than half the display width. Stay clear of the `halfWidth` boundary:
    // cap effective lengths at `halfWidth - 1`, and require at least `halfWidth + 2` for lengths meant to be ignored.
    var halfWidth: Int { width / 2 }
    var maximumEffectiveLength: Int { halfWidth - 1 }
    var minimumIgnoredLength: Int { halfWidth + 2 }

    init(
      width: CGFloat,
      visibleStatusItemsMinX: CGFloat,
      reservedLiveActivitiesSpan: CGFloat,
      notchXRange: ClosedRange<Int>?,
      appNameMaxX: CGFloat? = nil,
      isPrioritized: Bool
    ) {
      self.width = Int(width)
      self.visibleStatusItemsMinX = Int(visibleStatusItemsMinX.rounded(.down))
      self.reservedLiveActivitiesSpan = Int(reservedLiveActivitiesSpan.rounded(.up))
      self.overflowAreaMinX =
        appNameMaxX.map { min(StatusItemLengthSolver.defaultOverflowAreaMinX, Int($0.rounded(.down))) }
        ?? StatusItemLengthSolver.defaultOverflowAreaMinX
      self.notchXRange = notchXRange
      self.isPrioritized = isPrioritized
      self.visibleStatusItemsShiftTolerance = StatusItemLengthSolver.defaultVisibleStatusItemsShiftTolerance
    }
  }

  // Ordered from worst to best for synthesized `Comparable` conformance.
  enum DisplayOutcome: Sendable, Comparable {
    case unsatisfied
    case satisfiedForAppMenusUpTo(maxX: Int)
    case satisfiedForAllAppMenus
  }

  struct Solution: Sendable {
    let statusItemLengths: StatusItemLengths
    let displayOutcomes: [DisplayOutcome]
  }

  private struct DisplayState {
    var placedStatusItemsMinX: Int
    var appMenusMaxXTarget: Int?
  }

  // Conservative lower bound for the overflow area's left edge (to the right of the app name menu). Used for
  // non-prioritized displays or when the menu bar owner's menus can't be read.
  private static let defaultOverflowAreaMinX = 115
  // Extra headroom (in points) added to layout bounds to absorb rounding differences and minor layout variance.
  private static let safetyMargin = 10
  // Spacer status item lengths depend on where visible status items begin, which shifts as status items resize. This
  // tolerance keeps lengths valid for shifts of up to this many points in either direction; larger shifts can briefly
  // show macOS's `«` overflow indicator until recalculated. Higher values prevent more resize flashes, but leave less
  // space before wide app menus reach the spacers and trigger the `«` overflow indicator (forcing a fallback to a
  // lower tolerance).
  private static let defaultVisibleStatusItemsShiftTolerance = 60
  private static let fallbackShiftTolerances = [40, 10, 0]
  // AppKit adds ~16 pt of button padding to each status item window; staying above that prevents padding compensation
  // from pushing `NSStatusItem.length` to 0 or negative sentinel values (`variableLength` / `squareLength`).
  private static let minimumStatusItemLength = 20
  // Clearance required between `notchXRange.upperBound` and visible status items beyond a fitting spacer's width:
  // ~44.5 pt beside third-party status items (~20.5 pt notch margin + ~24 pt reserved for the `«` overflow indicator),
  // plus ~14.5 pt of extra padding MenuBarAgent adds next to Control Center modules (Battery, Control Center, Clock),
  // totaling 59 pt.
  private static let rightOfNotchClearance = 59
  // When Live Activity items are present on a notched display, MenuBarAgent reserves a 40 pt overflow-indicator slot
  // (15 pt + 18 pt indicator + 7 pt) between them and the next status item even when the `«` overflow indicator is
  // hidden—16 pt wider than the ~24 pt overflow-indicator clearance accounted for in `rightOfNotchClearance`.
  private static let liveActivitiesOverflowSlotExtraClearance = 16

  @concurrent
  static func solve(
    for displayConstraints: [DisplayConstraints],
    prioritizedAppMenusMaxX: CGFloat?
  ) async -> Solution? {
    guard var solution = solve(for: displayConstraints) else {
      return nil
    }

    guard
      let prioritizedIndex = displayConstraints.firstIndex(where: \.isPrioritized),
      let prioritizedAppMenusMaxX
    else {
      return solution
    }

    let requiredOutcome = DisplayOutcome.satisfiedForAppMenusUpTo(
      maxX: Int(prioritizedAppMenusMaxX.rounded(.up)) + safetyMargin
    )

    // Proactively reduce shift tolerance when the menu bar owner's menus exceed the default limit. Do this even if
    // the `«` overflow indicator is hidden, preventing unrelated updates from restoring a narrower limit and causing it
    // to briefly appear.
    guard solution.displayOutcomes[prioritizedIndex] < requiredOutcome else {
      return solution
    }

    let currentShiftTolerance = displayConstraints[prioritizedIndex].visibleStatusItemsShiftTolerance

    for fallbackShiftTolerance in fallbackShiftTolerances where fallbackShiftTolerance < currentShiftTolerance {
      guard !Task.isCancelled else {
        return nil
      }

      var fallbackDisplayConstraints = displayConstraints
      fallbackDisplayConstraints[prioritizedIndex].visibleStatusItemsShiftTolerance = fallbackShiftTolerance

      guard let candidateSolution = solve(for: fallbackDisplayConstraints) else {
        continue
      }

      let candidateOutcome = candidateSolution.displayOutcomes[prioritizedIndex]

      if candidateOutcome > solution.displayOutcomes[prioritizedIndex] {
        solution = candidateSolution

        if candidateOutcome >= requiredOutcome {
          break
        }
      }
    }

    return solution
  }

  private static func solve(for displayConstraints: [DisplayConstraints]) -> Solution? {
    guard !displayConstraints.isEmpty else {
      return nil
    }

    let prioritizedIndices = displayConstraints.indices.filter { displayConstraints[$0].isPrioritized }
    let otherIndices = displayConstraints.indices.filter { !displayConstraints[$0].isPrioritized }

    for requiredIndices in candidateSubsets(prioritized: prioritizedIndices, others: otherIndices) {
      var appMenusMaxXTargets = Dictionary(
        uniqueKeysWithValues: requiredIndices.map { ($0, displayConstraints[$0].overflowAreaMinX + safetyMargin) }
      )

      guard lengths(for: displayConstraints, appMenusMaxXTargets: appMenusMaxXTargets) != nil else {
        continue
      }

      let nonNotchedRequiredIndices = requiredIndices.filter { displayConstraints[$0].notchXRange == nil }

      if !nonNotchedRequiredIndices.isEmpty {
        let commonTarget = highestAppMenusMaxXTarget(
          for: displayConstraints,
          baseTargets: appMenusMaxXTargets,
          raising: nonNotchedRequiredIndices
        )

        for index in nonNotchedRequiredIndices {
          appMenusMaxXTargets[index] = commonTarget
        }
      }

      if nonNotchedRequiredIndices.count > 1 {
        for prioritizedIndex in prioritizedIndices where nonNotchedRequiredIndices.contains(prioritizedIndex) {
          appMenusMaxXTargets[prioritizedIndex] = highestAppMenusMaxXTarget(
            for: displayConstraints,
            baseTargets: appMenusMaxXTargets,
            raising: [prioritizedIndex]
          )
        }
      }

      guard
        let lengths = lengths(
          for: displayConstraints,
          appMenusMaxXTargets: appMenusMaxXTargets,
          // Status items cost backing-store memory in proportion to their length, so minimize total length.
          shouldMinimizeTotalLength: true
        ),
        let boundaryStatusItemLength = lengths.first
      else {
        continue
      }

      // Lengths are ordered right to left, so the first length applies to the rightmost (boundary) status item.
      return Solution(
        statusItemLengths: StatusItemLengths(boundary: boundaryStatusItemLength, spacers: Array(lengths.dropFirst())),
        displayOutcomes: displayConstraints.indices.map { index in
          requiredIndices.contains(index)
            ? displayOutcome(of: lengths, for: displayConstraints[index])
            : .unsatisfied
        }
      )
    }

    return nil
  }

  private static func candidateSubsets(prioritized: [Int], others: [Int]) -> [[Int]] {
    // Each bit of `mask` selects one of `others`; stable sorting by bit count tries the largest subsets first.
    let otherSubsets = (0..<(1 << others.count))
      .sorted { $0.nonzeroBitCount > $1.nonzeroBitCount }
      .map { mask in others.indices.filter { mask & (1 << $0) != 0 }.map { others[$0] } }
    let nonEmptyOthers = otherSubsets.filter { !$0.isEmpty }

    return prioritized.isEmpty ? nonEmptyOthers : otherSubsets.map { prioritized + $0 } + nonEmptyOthers
  }

  private static func highestAppMenusMaxXTarget(
    for displayConstraints: [DisplayConstraints],
    baseTargets: [Int: Int],
    raising indices: [Int]
  ) -> Int {
    var lowerBound = indices.compactMap { baseTargets[$0] }.min() ?? defaultOverflowAreaMinX
    var upperBound = (indices.map { displayConstraints[$0].visibleStatusItemsMinX }.max() ?? lowerBound) + 1

    while upperBound - lowerBound > 1 {
      let candidateTarget = (lowerBound + upperBound) / 2
      var candidateTargets = baseTargets

      for index in indices {
        candidateTargets[index] = candidateTarget
      }

      if lengths(for: displayConstraints, appMenusMaxXTargets: candidateTargets) != nil {
        lowerBound = candidateTarget
      } else {
        upperBound = candidateTarget
      }
    }

    return lowerBound
  }

  private static func lengths(
    for displayConstraints: [DisplayConstraints],
    appMenusMaxXTargets: [Int: Int],
    shouldMinimizeTotalLength: Bool = false
  ) -> [Int]? {
    var chosenLengths: [Int] = []
    var bestSolution: (lengths: [Int], totalLength: Int)?

    search(
      displayConstraints: displayConstraints,
      displayStates: initialStates(for: displayConstraints, appMenusMaxXTargets: appMenusMaxXTargets),
      chosenLengths: &chosenLengths,
      chosenTotalLength: 0,
      bestSolution: &bestSolution,
      shouldMinimizeTotalLength: shouldMinimizeTotalLength
    )

    return bestSolution?.lengths
  }

  private static func initialStates(
    for displayConstraints: [DisplayConstraints],
    appMenusMaxXTargets: [Int: Int]
  ) -> [DisplayState] {
    return displayConstraints.indices.map {
      DisplayState(
        placedStatusItemsMinX: displayConstraints[$0].visibleStatusItemsMinX,
        appMenusMaxXTarget: appMenusMaxXTargets[$0]
      )
    }
  }

  private static func search(
    displayConstraints: [DisplayConstraints],
    displayStates: [DisplayState],
    chosenLengths: inout [Int],
    chosenTotalLength: Int,
    bestSolution: inout (lengths: [Int], totalLength: Int)?,
    shouldMinimizeTotalLength: Bool
  ) {
    if let bestSolution, !shouldMinimizeTotalLength || chosenTotalLength >= bestSolution.totalLength {
      return
    }

    guard displayStates.contains(where: { $0.appMenusMaxXTarget != nil }) else {
      let candidateLengths = appendingCoverageSpacers(to: chosenLengths, for: displayConstraints)
      let candidateTotalLength = candidateLengths.reduce(0, +)

      if bestSolution.map({ candidateTotalLength < $0.totalLength }) ?? true {
        bestSolution = (lengths: candidateLengths, totalLength: candidateTotalLength)
      }

      return
    }

    // Cap search depth to bound exponential branching while allowing one spacer per display plus two fitting spacers.
    guard chosenLengths.count < displayConstraints.count + 2 else {
      return
    }

    // A length wider than every unresolved display's maximum effective length would be ignored on all of them.
    let maximumEffectiveLength =
      zip(displayConstraints, displayStates)
      .filter { _, displayState in displayState.appMenusMaxXTarget != nil }
      .map { constraints, _ in constraints.maximumEffectiveLength }
      .max() ?? 0

    var allowedLengths = RangeSet(minimumStatusItemLength..<(max(minimumStatusItemLength, maximumEffectiveLength) + 1))

    for (constraints, displayState) in zip(displayConstraints, displayStates) {
      if let appMenusMaxXTarget = displayState.appMenusMaxXTarget {
        allowedLengths.formIntersection(
          allowedLengthRanges(for: constraints, displayState: displayState, appMenusMaxXTarget: appMenusMaxXTarget)
        )
      }
    }

    let candidateLengths = allowedLengths.ranges.flatMap { [$0.upperBound - 1, $0.lowerBound] }

    for length in Set(candidateLengths).sorted(by: >) {
      chosenLengths.append(length)

      search(
        displayConstraints: displayConstraints,
        displayStates: zip(displayStates, displayConstraints).map { advance($0, for: $1, by: length) },
        chosenLengths: &chosenLengths,
        chosenTotalLength: chosenTotalLength + length,
        bestSolution: &bestSolution,
        shouldMinimizeTotalLength: shouldMinimizeTotalLength
      )

      chosenLengths.removeLast()
    }
  }

  private static func allowedLengthRanges(
    for displayConstraints: DisplayConstraints,
    displayState: DisplayState,
    appMenusMaxXTarget: Int
  ) -> RangeSet<Int> {
    let shiftTolerance = displayConstraints.visibleStatusItemsShiftTolerance
    var allowedRanges = RangeSet(displayConstraints.minimumIgnoredLength..<Int.max)

    // Each condition must hold wherever the visible status items' left edge is within the shift tolerance.
    let maximumFittingLength: Int
    let minimumDroppedLength: Int

    if let notchXRange = displayConstraints.notchXRange {
      maximumFittingLength = min(
        displayConstraints.maximumEffectiveLength,
        displayState.placedStatusItemsMinX - shiftTolerance - minimumFittingStatusItemMinX(for: displayConstraints)
      )
      minimumDroppedLength = max(
        minimumRightOfNotchDroppedLength(
          placedStatusItemsMinX: displayState.placedStatusItemsMinX,
          shiftTolerance: shiftTolerance,
          notchXRange: notchXRange
        ),
        minimumLeftOfNotchDroppedLength(
          notchXRange: notchXRange,
          overflowAreaMinX: displayConstraints.overflowAreaMinX
        )
      )
    } else {
      maximumFittingLength = min(
        displayConstraints.maximumEffectiveLength,
        displayState.placedStatusItemsMinX - shiftTolerance - appMenusMaxXTarget
      )
      minimumDroppedLength =
        displayState.placedStatusItemsMinX + shiftTolerance - displayConstraints.overflowAreaMinX + safetyMargin + 1
    }

    if maximumFittingLength >= minimumStatusItemLength {
      allowedRanges.insert(contentsOf: minimumStatusItemLength..<(maximumFittingLength + 1))
    }

    if minimumDroppedLength <= displayConstraints.maximumEffectiveLength {
      allowedRanges.insert(contentsOf: minimumDroppedLength..<(displayConstraints.maximumEffectiveLength + 1))
    }

    return allowedRanges
  }

  private static func advance(
    _ displayState: DisplayState,
    for displayConstraints: DisplayConstraints,
    by length: Int
  ) -> DisplayState {
    guard displayState.appMenusMaxXTarget != nil, length < displayConstraints.halfWidth else {
      return displayState
    }

    return displayState.placedStatusItemsMinX - length >= minimumFittingStatusItemMinX(for: displayConstraints)
      ? DisplayState(
        placedStatusItemsMinX: displayState.placedStatusItemsMinX - length,
        appMenusMaxXTarget: displayState.appMenusMaxXTarget
      )
      : DisplayState(placedStatusItemsMinX: displayState.placedStatusItemsMinX, appMenusMaxXTarget: nil)
  }

  // Appends additional spacers so hidden menu bar items still cannot fit even if all visible status items disappear.
  private static func appendingCoverageSpacers(
    to lengths: [Int],
    for displayConstraints: [DisplayConstraints]
  ) -> [Int] {
    var coveredLengths = lengths

    while true {
      let underCoveredDisplays = displayConstraints.compactMap {
        constraints -> (displayConstraints: DisplayConstraints, deficit: Int)? in
        let deficit = coverageDeficit(of: coveredLengths, for: constraints)
        return deficit > 0 ? (constraints, deficit) : nil
      }

      guard
        let spacerLengthLimit = underCoveredDisplays.map(\.displayConstraints.maximumEffectiveLength).min(),
        let maximumDeficit = underCoveredDisplays.map(\.deficit).max(),
        spacerLengthLimit >= minimumStatusItemLength
      else {
        return coveredLengths
      }

      // Cap each spacer at the largest remaining deficit to avoid allocating unnecessarily wide backing stores.
      coveredLengths.append(maximumDeficit.clamped(to: minimumStatusItemLength...spacerLengthLimit))
    }
  }

  private static func coverageDeficit(of lengths: [Int], for displayConstraints: DisplayConstraints) -> Int {
    let requiredLengthSum: Int

    // Total effective spacer width must cover the entire placeable region (to the right of the notch on notched
    // displays, or to the right of `overflowAreaMinX` otherwise).
    if let notchXRange = displayConstraints.notchXRange {
      requiredLengthSum = max(0, displayConstraints.width - notchXRange.upperBound + 1)
    } else {
      requiredLengthSum = max(0, displayConstraints.width - displayConstraints.overflowAreaMinX)
    }

    let effectiveLengthSum = lengths.filter { $0 < displayConstraints.halfWidth }.reduce(0, +)

    return requiredLengthSum - effectiveLengthSum
  }

  private static func displayOutcome(of lengths: [Int], for displayConstraints: DisplayConstraints) -> DisplayOutcome {
    var placedStatusItemsMinX = displayConstraints.visibleStatusItemsMinX

    for length in lengths where length < displayConstraints.halfWidth {
      if placedStatusItemsMinX - length >= minimumFittingStatusItemMinX(for: displayConstraints) {
        placedStatusItemsMinX -= length
        continue
      }

      if let notchXRange = displayConstraints.notchXRange {
        let requiredDroppedLength = minimumLeftOfNotchDroppedLength(
          notchXRange: notchXRange,
          overflowAreaMinX: displayConstraints.overflowAreaMinX
        )

        return length >= requiredDroppedLength ? .satisfiedForAllAppMenus : .unsatisfied
      }

      return .satisfiedForAppMenusUpTo(
        maxX: max(0, placedStatusItemsMinX - displayConstraints.visibleStatusItemsShiftTolerance)
      )
    }

    return .unsatisfied
  }

  private static func minimumFittingStatusItemMinX(for displayConstraints: DisplayConstraints) -> Int {
    if let notchXRange = displayConstraints.notchXRange {
      let liveActivitiesClearance =
        displayConstraints.reservedLiveActivitiesSpan > 0
        ? displayConstraints.reservedLiveActivitiesSpan + liveActivitiesOverflowSlotExtraClearance
        : 0
      return max(
        notchXRange.upperBound + rightOfNotchClearance + liveActivitiesClearance,
        displayConstraints.overflowAreaMinX
      ) + safetyMargin
    }

    return displayConstraints.overflowAreaMinX + safetyMargin
  }

  private static func minimumRightOfNotchDroppedLength(
    placedStatusItemsMinX: Int,
    shiftTolerance: Int,
    notchXRange: ClosedRange<Int>
  ) -> Int {
    // Assume the full right-of-notch width is available by excluding `rightOfNotchClearance` and
    // `reservedLiveActivitiesSpan`. This conservatively forces the spacer to drop and keeps it valid if Live Activity
    // items disappear.
    return placedStatusItemsMinX + shiftTolerance - notchXRange.upperBound + safetyMargin + 1
  }

  private static func minimumLeftOfNotchDroppedLength(notchXRange: ClosedRange<Int>, overflowAreaMinX: Int) -> Int {
    return notchXRange.lowerBound - overflowAreaMinX + safetyMargin + 1
  }
}

@MainActor
private final class MenuBarItemVisibilityController {
  enum Error: Swift.Error, LocalizedError {
    case rightToLeftLayoutUnsupported

    var errorDescription: String? {
      switch self {
      case .rightToLeftLayoutUnsupported:
        "Right-to-left user interface layouts are not supported."
      }
    }
  }

  private struct StatusItemLayout {
    struct Display {
      let name: String
      let isPrioritized: Bool
      let visibleStatusItemsMinX: Int
      let reservedLiveActivitiesSpan: Int
      let outcome: StatusItemLengthSolver.DisplayOutcome
    }

    let statusItemLengths: StatusItemLengths
    let displays: [Display]

    var diagnosticLines: [String] {
      displays.map { display in
        let outcomeDescription: String

        switch display.outcome {
        case .satisfiedForAllAppMenus: outcomeDescription = "satisfied for all app menus"
        case .satisfiedForAppMenusUpTo(let maxX): outcomeDescription = "satisfied for app menus up to x=\(maxX)"
        case .unsatisfied: outcomeDescription = "unsatisfied"
        }

        let priorityMarker = display.isPrioritized ? " (prioritized)" : ""
        let liveActivitiesDescription =
          display.reservedLiveActivitiesSpan > 0
          ? " (reserving \(display.reservedLiveActivitiesSpan)pt for Live Activity items)"
          : ""

        return
          "\(display.name)\(priorityMarker): visible status items start at x=\(display.visibleStatusItemsMinX)\(liveActivitiesDescription), \(outcomeDescription)"
      }
    }
  }

  @MainActor
  private final class HidingSession {
    enum LiveActivitySuppression {
      case activating(Task<Void, Never>)
      case active(MenuBarClientCoreFramework.AssessmentModeAssertion)
      case failed(String)

      var diagnosticDescription: String {
        switch self {
        case .activating: "activating"
        case .active: "active"
        case .failed(let reason): "failed (\(reason))"
        }
      }
    }

    private(set) var spacerStatusItems: [NSStatusItem] = []
    var liveActivitySuppression: LiveActivitySuppression?
    var appliedLayout: StatusItemLayout?

    private var pendingLayoutUpdate: (task: Task<Void, Never>, request: LayoutUpdateRequest)?

    isolated deinit {
      invalidate()
    }

    func scheduleLayoutUpdate(
      for request: LayoutUpdateRequest,
      operation: @escaping @MainActor (LayoutUpdateRequest) async -> Void
    ) {
      // Preserve the stricter delay, display-layout wait, and unconditional requirement of any superseded update so a
      // brief overflow event cannot cut short a pending display-reset measurement.
      let effectiveRequest = pendingLayoutUpdate?.request.merged(with: request) ?? request

      pendingLayoutUpdate?.task.cancel()
      self.pendingLayoutUpdate = (
        task: Task { [weak self] in
          await operation(effectiveRequest)

          // A superseded update is cancelled before its replacement is stored; do not clear the replacement.
          if !Task.isCancelled {
            self?.pendingLayoutUpdate = nil
          }
        },
        request: effectiveRequest
      )
    }

    func reconcileSpacerStatusItems(lengths: [Int]) {
      removeExcessSpacerStatusItems(keeping: lengths.count)

      while spacerStatusItems.count < lengths.count {
        let index = spacerStatusItems.count

        let spacerStatusItem = NSStatusBar.system.statusItem(withLength: CGFloat(lengths[index]))
        spacerStatusItem.autosaveName = MenuBarItemVisibilityController.spacerStatusItemAutosaveName(index: index)
        spacerStatusItem.behavior = .terminationOnRemoval
        spacerStatusItem.button?.isEnabled = false

        spacerStatusItems.append(spacerStatusItem)
      }
    }

    func removeSpacerStatusItems() {
      removeExcessSpacerStatusItems(keeping: 0)
    }

    func invalidate() {
      pendingLayoutUpdate?.task.cancel()

      switch liveActivitySuppression {
      case .activating(let task): task.cancel()
      case .active(let assertion): assertion.invalidate()
      case .failed, nil: break
      }

      removeSpacerStatusItems()

      self.liveActivitySuppression = nil
      self.appliedLayout = nil
      self.pendingLayoutUpdate = nil
    }

    private func removeExcessSpacerStatusItems(keeping count: Int) {
      // Remove leftmost (dropped/blocking) spacers before rightmost (fitting) ones so a blocking spacer can't briefly
      // shift into the overflow area and cause the `«` overflow indicator to appear during teardown on non-notched
      // displays.
      while spacerStatusItems.count > count, let spacerStatusItem = spacerStatusItems.popLast() {
        NSStatusBar.system.removeStatusItem(spacerStatusItem)
      }
    }
  }

  private struct LayoutUpdateRequest {
    let measureAt: ContinuousClock.Instant
    let maximumWaitForAllMenuBarLayouts: Duration
    let requiresOwnStatusItemOverflow: Bool

    func merged(with other: Self) -> Self {
      return LayoutUpdateRequest(
        measureAt: max(measureAt, other.measureAt),
        maximumWaitForAllMenuBarLayouts: max(maximumWaitForAllMenuBarLayouts, other.maximumWaitForAllMenuBarLayouts),
        requiresOwnStatusItemOverflow: requiresOwnStatusItemOverflow && other.requiresOwnStatusItemOverflow
      )
    }
  }

  private enum State {
    case active(ActiveState)
    case invalidated
  }

  @MainActor
  private final class ActiveState {
    let overflowMonitor: MenuBarAgentOverflowMonitor
    let boundaryStatusItem: NSStatusItem
    let observationTasks: [Task<Void, Never>]
    var hidingSession: HidingSession?

    var ownStatusItems: [NSStatusItem] { [boundaryStatusItem] + (hidingSession?.spacerStatusItems ?? []) }

    init(
      overflowMonitor: MenuBarAgentOverflowMonitor,
      boundaryStatusItem: NSStatusItem,
      observationTasks: [Task<Void, Never>]
    ) {
      self.overflowMonitor = overflowMonitor
      self.boundaryStatusItem = boundaryStatusItem
      self.observationTasks = observationTasks
    }

    func endHidingSession() {
      hidingSession?.invalidate()
      self.hidingSession = nil
    }

    func invalidate() {
      for task in observationTasks {
        task.cancel()
      }

      overflowMonitor.terminate()
      endHidingSession()
      NSStatusBar.system.removeStatusItem(boundaryStatusItem)
    }
  }

  private static let boundaryStatusItemAutosaveName = "Boundary"
  private static let spacerStatusItemAutosaveNamePrefix = "Spacer-"
  private static let maximumPositionIncrement = 0.01
  private static let widthMatchTolerance: CGFloat = 0.5
  private static let displayResetMeasurementDelay: Duration = .milliseconds(500)
  private static let positionRepairMeasurementDelay: Duration = .milliseconds(200)
  private static let overflowMeasurementDelay: Duration = .milliseconds(50)
  private static let maximumWaitForAllMenuBarLayouts: Duration = .milliseconds(500)
  private static let maximumWaitForOwnStatusItemOverflow: Duration = .milliseconds(300)
  private static let layoutSettleRetryDelays: [Duration] = [.seconds(2), .seconds(5)]

  private let startDate = Date.now
  private let skyLightFramework: SkyLightFramework
  private let menuBarClientCoreFramework: MenuBarClientCoreFramework?
  private var state: State = .invalidated

  init(shouldSuppressLiveActivityItems: Bool) throws {
    guard
      NSApplication.shared.userInterfaceLayoutDirection == .leftToRight,
      Locale.preferredLanguages.first.map({
        Locale.Language(identifier: $0).characterDirection != .rightToLeft
      }) ?? true
    else {
      throw Error.rightToLeftLayoutUnsupported
    }

    try Permission.systemAndAppProtectionOverride.ensureGranted()
    try MenuBarAgentPositionStore.ensureAccessible()

    let skyLightFramework = try SkyLightFramework()
    let menuBarClientCoreFramework = shouldSuppressLiveActivityItems ? try MenuBarClientCoreFramework() : nil
    let positionStoreChanges = try MenuBarAgentPositionStore.changes()
    let overflowMonitor = MenuBarAgentOverflowMonitor()

    self.skyLightFramework = skyLightFramework
    self.menuBarClientCoreFramework = menuBarClientCoreFramework

    let boundaryStatusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    boundaryStatusItem.autosaveName = Self.boundaryStatusItemAutosaveName
    boundaryStatusItem.behavior = .terminationOnRemoval
    boundaryStatusItem.button?.alphaValue = 0.5
    boundaryStatusItem.button?.target = self
    boundaryStatusItem.button?.action = #selector(hideMenuBarItems)

    let wakeNotifications: [(center: NotificationCenter, name: Notification.Name)] = [
      (NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification),
      (NSWorkspace.shared.notificationCenter, NSWorkspace.screensDidWakeNotification),
      (DistributedNotificationCenter.default(), Notification.Name("com.apple.screenIsUnlocked"))
    ]
    // Use separate `@MainActor` tasks instead of `withDiscardingTaskGroup` as nonisolated `group.addTask` bounces every
    // event through the cooperative pool. `group.addTask { @MainActor [weak self] in }` hits a Swift 6.4 `-O -wmo`
    // region-based isolation compiler bug.
    let observationTasks =
      [
        Task { [weak self] in
          for await _ in overflowMonitor.events {
            guard let self else {
              break
            }

            scheduleLayoutUpdateIfOverflowing()
          }
        },
        Task { [weak self] in
          for await _ in positionStoreChanges {
            guard let self else {
              break
            }

            handlePositionStoreChange()
          }
        },
        Task { [weak self] in
          for await _ in NotificationCenter.default.notifications(
            named: NSApplication.didChangeScreenParametersNotification
          ) {
            guard let self else {
              break
            }

            scheduleLayoutUpdateAfterDisplayReset()
          }
        },
        Task { [weak self] in
          // Private AppKit notification posted when the active display changes (e.g. focus moves to another display).
          // Only trigger a conditional update so switching displays does not rebuild spacers unless the `«` overflow
          // indicator appears.
          for await _ in NSWorkspace.shared.notificationCenter.notifications(
            named: Notification.Name("NSWorkspaceActiveDisplayDidChangeNotification")
          ) {
            guard let self else {
              break
            }

            scheduleLayoutUpdateIfOverflowing()
          }
        }
      ]
      + wakeNotifications.map { wakeNotification in
        Task { [weak self] in
          for await _ in wakeNotification.center.notifications(named: wakeNotification.name) {
            guard let self else {
              break
            }

            scheduleLayoutUpdateAfterDisplayReset()
          }
        }
      }

    self.state = .active(
      ActiveState(
        overflowMonitor: overflowMonitor,
        boundaryStatusItem: boundaryStatusItem,
        observationTasks: observationTasks
      )
    )

    // Leave menu bar items visible on first run so the boundary status item can be positioned before hiding.
    if MenuBarAgentPositionStore.position(ofStatusItemWithAutosaveName: Self.boundaryStatusItemAutosaveName) != nil {
      hideMenuBarItems()
    } else {
      showMenuBarItems()
    }
  }

  isolated deinit {
    invalidate()
  }

  func showMenuBarItems() {
    guard case .active(let activeState) = state else {
      return
    }

    activeState.endHidingSession()

    activeState.boundaryStatusItem.length = NSStatusItem.variableLength
    activeState.boundaryStatusItem.button?.title = "􂉏"
    activeState.boundaryStatusItem.button?.isEnabled = true
  }

  @objc func hideMenuBarItems() {
    guard case .active(let activeState) = state, activeState.hidingSession == nil else {
      return
    }

    let hidingSession = HidingSession()

    activeState.boundaryStatusItem.button?.title = ""
    activeState.boundaryStatusItem.button?.isEnabled = false
    activeState.hidingSession = hidingSession

    startLiveActivitySuppression(for: hidingSession)
    // Measure immediately to avoid waiting ~0.5–0.8 s for suppressed Live Activity items to animate out. A temporarily
    // overestimated reservation on a notched display can reduce app-menu clearance on other displays; if a boundary or
    // spacer status item overflows, the overflow monitor triggers a fresh measurement.
    scheduleLayoutUpdate()
  }

  func toggleMenuBarItemVisibility() {
    guard case .active(let activeState) = state else {
      return
    }

    if activeState.hidingSession != nil {
      showMenuBarItems()
    } else {
      hideMenuBarItems()
    }
  }

  func invalidate() {
    guard case .active(let activeState) = state else {
      return
    }

    self.state = .invalidated

    activeState.invalidate()
  }

  func logDiagnosticReport() {
    guard case .active(let activeState) = state else {
      return
    }

    let ownStatusItems = activeState.ownStatusItems
    let positions = MenuBarAgentPositionStore.positions(
      ofStatusItemsWithAutosaveNames: ownStatusItems.compactMap(\.autosaveName)
    )
    let isHiding = activeState.hidingSession != nil
    let liveActivitySuppressionDescription =
      menuBarClientCoreFramework == nil
      ? "disabled"
      : (activeState.hidingSession?.liveActivitySuppression?.diagnosticDescription ?? "inactive")
    let appliedLayout = activeState.hidingSession?.appliedLayout
    let targetLengths = appliedLayout?.statusItemLengths.rightToLeft ?? []

    var lines = [
      "Diagnostic report:",
      "  Started: \(startDate.formatted(.dateTime))",
      "  Screens have separate spaces: \(NSScreen.screensHaveSeparateSpaces)",
      "  Hiding menu bar items: \(isHiding)",
      "  Live Activity item suppression: \(liveActivitySuppressionDescription)",
      "  Status items:"
    ]

    for (index, statusItem) in ownStatusItems.enumerated() {
      let name = statusItem.autosaveName ?? "<none>"
      let windowWidth = statusItem.button?.window?.frame.width
      let windowWidthDescription = windowWidth?.description ?? "<unavailable>"
      let targetLength = targetLengths.indices.contains(index) ? targetLengths[index] : nil

      let widthDetails: String

      if let targetLength, windowWidth.map({ abs($0 - CGFloat(targetLength)) >= Self.widthMatchTolerance }) ?? true {
        widthDetails = "target \(targetLength), length \(statusItem.length)"
      } else {
        widthDetails = "length \(statusItem.length)"
      }

      let position = statusItem.autosaveName.flatMap { positions[$0]?.description } ?? "<unavailable>"
      let visibilitySuffix = statusItem.isVisible ? "" : ", not visible"

      lines.append(
        "    \(name): window width \(windowWidthDescription) (\(widthDetails)), position \(position)\(visibilitySuffix)"
      )
    }

    if let appliedLayout {
      lines.append("  Layout:")
      lines.append(contentsOf: appliedLayout.diagnosticLines.map { "    \($0)" })
    } else {
      lines.append("  Layout: <none>")
    }

    Log.info(lines.joined(separator: "\n"))
  }

  private func handlePositionStoreChange() {
    guard case .active(let activeState) = state, let hidingSession = activeState.hidingSession else {
      return
    }

    guard hidingSession.appliedLayout != nil else {
      scheduleLayoutUpdate()
      return
    }

    switch setSpacerStatusItemPositions(count: hidingSession.spacerStatusItems.count) {
    case .unchanged:
      // Writes from this process trigger the file watcher; ignore unchanged tables to avoid a feedback loop.
      return

    case .updated:
      scheduleLayoutUpdate(after: Self.positionRepairMeasurementDelay)

    case .missingReferencePosition:
      showMenuBarItemsForMissingBoundaryStatusItemPosition()

    case .failed:
      scheduleLayoutUpdate()
    }
  }

  private func scheduleLayoutUpdateAfterDisplayReset() {
    scheduleLayoutUpdate(
      after: Self.displayResetMeasurementDelay,
      maximumWaitForAllMenuBarLayouts: Self.maximumWaitForAllMenuBarLayouts
    )
  }

  private func scheduleLayoutUpdateIfOverflowing() {
    scheduleLayoutUpdate(after: Self.overflowMeasurementDelay, requiresOwnStatusItemOverflow: true)
  }

  private func scheduleLayoutUpdate(
    after delay: Duration = .zero,
    maximumWaitForAllMenuBarLayouts: Duration = .zero,
    requiresOwnStatusItemOverflow: Bool = false
  ) {
    guard case .active(let activeState) = state, let hidingSession = activeState.hidingSession else {
      return
    }

    let requestedUpdate = LayoutUpdateRequest(
      measureAt: ContinuousClock.now + delay,
      maximumWaitForAllMenuBarLayouts: maximumWaitForAllMenuBarLayouts,
      requiresOwnStatusItemOverflow: requiresOwnStatusItemOverflow
    )

    hidingSession.scheduleLayoutUpdate(for: requestedUpdate) { [weak self, weak hidingSession] effectiveRequest in
      guard let hidingSession else {
        return
      }

      await self?.performLayoutUpdate(for: effectiveRequest, in: hidingSession)
    }
  }

  private func performLayoutUpdate(for request: LayoutUpdateRequest, in session: HidingSession) async {
    guard
      let menuBarLayouts = await settledMenuBarLayouts(for: request),
      !menuBarLayouts.isEmpty,
      !request.requiresOwnStatusItemOverflow || menuBarLayouts.contains(where: \.hasOwnStatusItemsInOverflow)
    else {
      return
    }

    let prioritizedScreen =
      NSScreen.screensHaveSeparateSpaces ? (NSScreen.main ?? NSScreen.screens.first) : NSScreen.screens.first

    let menuBarOwnerMetrics: MenuBarOwnerLayoutInspector.Metrics?

    if let prioritizedScreen {
      menuBarOwnerMetrics = await MenuBarOwnerLayoutInspector.metrics(for: prioritizedScreen)
    } else {
      menuBarOwnerMetrics = nil
    }

    guard !Task.isCancelled else {
      return
    }

    let displayConstraints = menuBarLayouts.map { menuBarLayout in
      let isPrioritized = menuBarLayout.screen == prioritizedScreen
      return StatusItemLengthSolver.DisplayConstraints(
        width: menuBarLayout.screen.frame.width,
        visibleStatusItemsMinX: menuBarLayout.visibleStatusItemsMinX,
        reservedLiveActivitiesSpan: menuBarLayout.reservedLiveActivitiesSpan,
        notchXRange: menuBarLayout.notchXRange,
        appNameMaxX: isPrioritized ? menuBarOwnerMetrics?.appNameMaxX : nil,
        isPrioritized: isPrioritized
      )
    }

    let solution = await StatusItemLengthSolver.solve(
      for: displayConstraints,
      prioritizedAppMenusMaxX: menuBarOwnerMetrics?.menusMaxX
    )

    guard !Task.isCancelled else {
      return
    }

    guard let solution else {
      Log.info("Unable to find status item lengths that hide menu bar items on any display.")
      return
    }

    let layout = StatusItemLayout(
      statusItemLengths: solution.statusItemLengths,
      displays: menuBarLayouts.indices.map { index in
        let constraints = displayConstraints[index]
        return StatusItemLayout.Display(
          name: menuBarLayouts[index].screen.localizedName,
          isPrioritized: constraints.isPrioritized,
          visibleStatusItemsMinX: constraints.visibleStatusItemsMinX,
          reservedLiveActivitiesSpan: constraints.reservedLiveActivitiesSpan,
          outcome: solution.displayOutcomes[index]
        )
      }
    )

    applyLayout(layout, to: session)
  }

  private func settledMenuBarLayouts(
    for request: LayoutUpdateRequest
  ) async -> [MenuBarAgentLayoutInspector.MenuBarLayout]? {
    var measureAt = request.measureAt
    var maximumWaitForOwnStatusItemOverflow =
      request.requiresOwnStatusItemOverflow ? Self.maximumWaitForOwnStatusItemOverflow : .zero
    var remainingRetryDelays = Self.layoutSettleRetryDelays[...]

    while !Task.isCancelled {
      do {
        try await Task.sleep(until: measureAt, clock: .continuous)

        let layouts = try await MenuBarAgentLayoutInspector.settledMenuBarLayouts(
          ownStatusItemWidthCounts: ownStatusItemWidthCounts,
          maximumWaitForAllMenuBarLayouts: request.maximumWaitForAllMenuBarLayouts,
          maximumWaitForOwnStatusItemOverflow: maximumWaitForOwnStatusItemOverflow,
          using: skyLightFramework
        )

        try Task.checkCancellation()

        return layouts

      } catch is CancellationError {
        return nil

      } catch let error as MenuBarAgentLayoutInspector.Error {
        guard !Task.isCancelled else {
          return nil
        }

        Log.error("Failed to read menu bar layout: \(error.localizedDescription)")

        guard let retryDelay = remainingRetryDelays.popFirst() else {
          return nil
        }

        Log.info("Retrying menu bar layout update in \(retryDelay).")

        measureAt = .now + retryDelay
        maximumWaitForOwnStatusItemOverflow = .zero

      } catch {
        if !Task.isCancelled {
          Log.error("Failed to read menu bar layout: \(error.localizedDescription)")
        }

        return nil
      }
    }

    return nil
  }

  private func ownStatusItemWidthCounts() -> [Int: Int] {
    guard case .active(let activeState) = state else {
      return [:]
    }

    return MenuBarAgentLayoutInspector.widthCounts(
      from: activeState.ownStatusItems.compactMap { $0.button?.window?.frame.width }
    )
  }

  private func applyLayout(_ layout: StatusItemLayout, to session: HidingSession) {
    guard case .active(let activeState) = state, activeState.hidingSession === session else {
      return
    }

    // Write positions before creating the spacer status items as MenuBarAgent places each new item using the saved
    // position for its autosave name.
    switch setSpacerStatusItemPositions(count: layout.statusItemLengths.spacers.count) {
    case .unchanged, .updated:
      break

    case .missingReferencePosition:
      showMenuBarItemsForMissingBoundaryStatusItemPosition()
      return

    case .failed:
      // Stay in hiding mode (leaving Live Activity item suppression active) so the next trigger can recover if
      // MenuBarAgent's preferences become writable again.
      Log.error("Failed to place spacer status items (unable to write MenuBarAgent positions).")

      session.removeSpacerStatusItems()
      session.appliedLayout = nil

      activeState.boundaryStatusItem.length = NSStatusItem.variableLength

      return
    }

    session.reconcileSpacerStatusItems(lengths: layout.statusItemLengths.spacers)
    session.appliedLayout = layout

    for (statusItem, width) in zip(activeState.ownStatusItems, layout.statusItemLengths.rightToLeft) {
      setWindowWidth(of: statusItem, to: CGFloat(width))
    }
  }

  private func setSpacerStatusItemPositions(count: Int) -> MenuBarAgentPositionStore.PositionUpdateResult {
    return MenuBarAgentPositionStore.setPositions(
      ofStatusItemsWithAutosaveNamePrefix: Self.spacerStatusItemAutosaveNamePrefix,
      suffixes: (0..<count).map(Self.spacerStatusItemAutosaveNameSuffix(index:)),
      leftOfStatusItemWithAutosaveName: Self.boundaryStatusItemAutosaveName,
      maximumIncrement: Self.maximumPositionIncrement
    )
  }

  private func setWindowWidth(of statusItem: NSStatusItem, to width: CGFloat) {
    // Avoid unnecessary length changes, as each one triggers MenuBarAgent to re-lay out the menu bar windows.
    if let currentWidth = statusItem.button?.window?.frame.width, abs(currentWidth - width) < Self.widthMatchTolerance {
      return
    }

    statusItem.length = width

    // Compensate for button padding so the window is exactly as wide as requested.
    if let windowWidth = statusItem.button?.window?.frame.width, windowWidth > width {
      statusItem.length -= windowWidth - width
    }
  }

  private func showMenuBarItemsForMissingBoundaryStatusItemPosition() {
    Log.error(
      "MenuBarAgent has no saved position for the boundary status item. Showing menu bar items to allow repositioning."
    )
    showMenuBarItems()
  }

  private func startLiveActivitySuppression(for session: HidingSession) {
    guard let menuBarClientCoreFramework else {
      return
    }

    // Holding an unrestricted `MBAssessmentModeAssertion` suppresses Live Activity items such as "System & App
    // Protection Override" on every display, including notched displays where spacers cannot hide them. The AV Controls
    // Live Activity (camera/mic/screen recording) item stays visible during an assertion, so right-of-notch Live
    // Activity item reservation is still needed.
    session.liveActivitySuppression = .activating(
      Task { [weak self, weak session] in
        do {
          let assertion = try await menuBarClientCoreFramework.activateUnrestrictedAssessmentMode()

          guard
            let self,
            let session,
            case .active(let activeState) = state,
            activeState.hidingSession === session
          else {
            assertion.invalidate()
            return
          }

          session.liveActivitySuppression = .active(assertion)

        } catch is CancellationError {
          return

        } catch {
          guard
            let self,
            let session,
            case .active(let activeState) = state,
            activeState.hidingSession === session
          else {
            return
          }

          Log.error("Failed to suppress Live Activity items: \(error.localizedDescription)")

          session.liveActivitySuppression = .failed(error.localizedDescription)
        }
      }
    )
  }

  private static func spacerStatusItemAutosaveName(index: Int) -> String {
    return MenuBarAgentPositionStore.autosaveName(
      prefix: spacerStatusItemAutosaveNamePrefix,
      suffix: spacerStatusItemAutosaveNameSuffix(index: index)
    )
  }

  private static func spacerStatusItemAutosaveNameSuffix(index: Int) -> String {
    return String(index)
  }
}

@MainActor
private final class AppDelegate: NSObject, AgentDelegate {
  private var menuBarItemVisibilityController: MenuBarItemVisibilityController?

  func applicationDidFinishLaunching(_ notification: Notification) {
    AXUIElement.setGlobalMessagingTimeout(seconds: 0.5)

    do {
      self.menuBarItemVisibilityController = try MenuBarItemVisibilityController(
        shouldSuppressLiveActivityItems: Configuration.shouldSuppressLiveActivityItems
      )
    } catch {
      Log.error(error.localizedDescription)
      exit(EXIT_FAILURE)
    }
  }

  func applicationWillTerminate(_ notification: Notification) {
    // Tear down synchronously before exit as an in-flight layout update can retain the controller past `= nil` and
    // defer `deinit`, which would orphan the `log stream` child process.
    menuBarItemVisibilityController?.invalidate()
    self.menuBarItemVisibilityController = nil
  }

  func handleIPCCommand(_ ipcCommand: IPCCommand) {
    switch ipcCommand {
    case .toggle: menuBarItemVisibilityController?.toggleMenuBarItemVisibility()
    case .printLog: menuBarItemVisibilityController?.logDiagnosticReport()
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
enum HideMenuBarItems {
  static func main() {
    Agent.run(subsystem: Configuration.subsystem, activationPolicy: .accessory) {
      AppDelegate()
    }
  }
}
