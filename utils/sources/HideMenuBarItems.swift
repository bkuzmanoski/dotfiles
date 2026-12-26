// Shared: Accessibility Agent CGPoint Comparable FileWatcher Log NotificationCenter NSScreen Permission
// Shared: PrivateFramework ProcessLineStream RunningProcess SkyLightFramework

import AppKit
import System

private enum Configuration {
  static let subsystem = "industries.britown.HideMenuBarItems"
  static let shouldSuppressLiveActivityItems = true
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

private struct MenuBarAgentOverflowMonitor: ~Copyable, Sendable {
  let events: AsyncStream<Void>

  private static let logExecutableURL = URL(filePath: "/usr/bin/log")
  // MenuBarAgent also logs this event when a status item overflows without showing the `«` overflow indicator.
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
    monitoringTask.cancel()
    continuation.finish()
  }

  consuming func invalidate() {
    _ = consume self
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
      capturingStandardError: true
    )
  }

  private static func consume(_ stream: ProcessLineStream, onEvent: () -> Void) async throws {
    defer {
      stream.terminate()
    }

    for try await streamLine in stream.lines {
      switch streamLine {
      case .standardOutput(let line):
        // Each event is a JSON object line; `log` prints a non-JSON header line first.
        if line.hasPrefix("{") {
          onEvent()
        }

      case .standardError(let line):
        if !line.isEmpty {
          Log.error("MenuBarAgent log stream error: \(line)")
        }
      }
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
    let displayIdentifier: DisplayIdentifier
    let screen: NSScreen
    let notchXRange: ClosedRange<Int>?
    let visibleStatusItemsMinX: CGFloat
    let reservedLiveActivityItemsSpan: CGFloat
    let hasOwnStatusItemsInOverflow: Bool
  }

  private struct ScreenDescriptor: Sendable {
    let displayIdentifier: DisplayIdentifier?
    let notchXRange: ClosedRange<Int>?
  }

  private struct MenuBarWindowSnapshot {
    let overflowIndicatorFrames: [CGRect]
    let liveActivityItemFrames: [CGRect]
    let ownStatusItemFrames: [CGRect]
    let otherStatusItemFrames: [CGRect]
  }

  private struct MenuBarWindowMeasurement: Sendable {
    let visibleStatusItemsMinX: CGFloat
    let reservedLiveActivityItemsSpan: CGFloat
    let hasOwnStatusItemsInOverflow: Bool
  }

  private static let menuBarAgentBundleIdentifier = "com.apple.MenuBarAgent"
  private static let overflowIndicatorAXIdentifierPrefix = "menu-bar-overflow-indicator"
  private static let liveActivityItemAXSubrole = "AXLiveActivity"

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
    maximumWaitForAllMenuBarLayouts: Duration,
    maximumWaitForCondition: Duration,
    condition: ([MenuBarLayout]) -> Bool,
    using skyLightFramework: SkyLightFramework
  ) async throws -> [MenuBarLayout] {
    let startTime = ContinuousClock.now
    let deadline = startTime + layoutSettleTimeout
    let allMenuBarLayoutsDeadline =
      maximumWaitForAllMenuBarLayouts > .zero ? startTime + maximumWaitForAllMenuBarLayouts : nil
    let conditionDeadline = maximumWaitForCondition > .zero ? startTime + maximumWaitForCondition : nil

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
          ScreenDescriptor(
            displayIdentifier: $0.displayIdentifier,
            notchXRange: $0.localNotchFrame.map { Int($0.minX.rounded(.down))...Int($0.maxX.rounded(.up)) }
          )
        }

        let widthCounts = ownStatusItemWidthCounts()
        let menuBarWindowMeasurements = try await measureMenuBarWindows(
          menuBarAgentProcessIdentifier: menuBarAgent.processIdentifier,
          screenDescriptors: screenDescriptors,
          ownStatusItemWidthCounts: widthCounts,
          using: skyLightFramework
        )
        let menuBarLayouts = screens.indices.compactMap { screenIndex -> MenuBarLayout? in
          let screenDescriptor = screenDescriptors[screenIndex]

          guard
            let displayIdentifier = screenDescriptor.displayIdentifier,
            let measurement = menuBarWindowMeasurements[screenIndex]
          else {
            return nil
          }

          return MenuBarLayout(
            displayIdentifier: displayIdentifier,
            screen: screens[screenIndex],
            notchXRange: screenDescriptor.notchXRange,
            visibleStatusItemsMinX: measurement.visibleStatusItemsMinX,
            reservedLiveActivityItemsSpan: measurement.reservedLiveActivityItemsSpan,
            hasOwnStatusItemsInOverflow: measurement.hasOwnStatusItemsInOverflow
          )
        }

        let now = ContinuousClock.now
        let expectedMenuBarLayoutCount = NSScreen.screensHaveSeparateSpaces ? screens.count : min(screens.count, 1)
        // When the screen is locked or displays are asleep, return an empty layout at the deadline instead of treating
        // the absence of menu bar windows as an unsettled layout.
        let isWaitingForAnyMenuBarLayout = expectedMenuBarLayoutCount > 0 && menuBarLayouts.isEmpty
        // Menu bar windows for newly connected displays may not exist yet.
        let isWaitingForRemainingMenuBarLayouts =
          allMenuBarLayoutsDeadline.map { now < $0 && menuBarLayouts.count < expectedMenuBarLayoutCount } ?? false
        let isWaitingForCondition =
          conditionDeadline.map { now < $0 && !condition(menuBarLayouts) } ?? false

        if (!isWaitingForAnyMenuBarLayout
          && !isWaitingForRemainingMenuBarLayouts
          && !isWaitingForCondition)
          || now >= deadline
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
  ) async throws -> [Int: MenuBarWindowMeasurement] {
    let applicationElement = AXUIElement.element(for: menuBarAgentProcessIdentifier)

    var measurements: [Int: MenuBarWindowMeasurement] = [:]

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

        let menuBarWindowSnapshot = try menuBarWindowSnapshot(from: menuBarWindow)

        measurements[matchedScreenIndex] = try measure(
          menuBarWindowSnapshot,
          inMenuBarWindowFrame: menuBarWindowFrame,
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

  private static func menuBarWindowSnapshot(from menuBarWindow: AXUIElement) throws -> MenuBarWindowSnapshot {
    let processIdentifier = ProcessInfo.processInfo.processIdentifier
    var overflowIndicatorFrames: [CGRect] = []
    var liveActivityItemFrames: [CGRect] = []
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

      if (attributes[.subrole] as? String) == liveActivityItemAXSubrole {
        liveActivityItemFrames.append(frame)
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

    return MenuBarWindowSnapshot(
      overflowIndicatorFrames: overflowIndicatorFrames,
      liveActivityItemFrames: liveActivityItemFrames,
      ownStatusItemFrames: ownStatusItemFrames,
      otherStatusItemFrames: otherStatusItemFrames
    )
  }

  private static func measure(
    _ menuBarWindowSnapshot: MenuBarWindowSnapshot,
    inMenuBarWindowFrame menuBarWindowFrame: CGRect,
    notchXRange: ClosedRange<Int>?,
    ownStatusItemWidthCounts: [Int: Int]
  ) throws -> MenuBarWindowMeasurement {
    // Until MenuBarAgent applies this process's latest status item widths, they report prior widths or stale
    // duplicates.
    let observedWidthCounts = widthCounts(from: menuBarWindowSnapshot.ownStatusItemFrames.map(\.width))

    guard observedWidthCounts.allSatisfy({ width, count in count <= (ownStatusItemWidthCounts[width] ?? 0) }) else {
      throw Error.layoutNotSettled
    }

    let nonOverflowingOwnStatusItemFrames = menuBarWindowSnapshot.ownStatusItemFrames.filter {
      !isOverflowing($0, overflowIndicatorFrames: menuBarWindowSnapshot.overflowIndicatorFrames)
    }

    let nonOverflowingOtherStatusItemFrames = menuBarWindowSnapshot.otherStatusItemFrames.filter {
      !isOverflowing($0, overflowIndicatorFrames: menuBarWindowSnapshot.overflowIndicatorFrames)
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
    // Live Activity items are dropped along with the blocking status item (see `StatusItemWidthSolver`), so no space is
    // reserved.
    let reservedLiveActivityItemsSpan: CGFloat

    if let notchXRange {
      let rightOfNotchMinX = menuBarWindowFrame.minX + CGFloat(notchXRange.upperBound) - 1

      let rightOfNotchLiveActivityItemFrames = menuBarWindowSnapshot.liveActivityItemFrames.filter {
        $0.minX >= rightOfNotchMinX
      }

      if hasOverlappingFrames(rightOfNotchLiveActivityItemFrames) {
        throw Error.layoutNotSettled
      }

      reservedLiveActivityItemsSpan = liveActivityItemsSpan(from: rightOfNotchLiveActivityItemFrames)
    } else {
      reservedLiveActivityItemsSpan = 0
    }

    let candidateVisibleStatusItemsMinX =
      (menuBarWindowSnapshot.overflowIndicatorFrames + menuBarWindowSnapshot.ownStatusItemFrames).map(\.maxX).max()
      ?? -CGFloat.infinity
    let visibleStatusItemsMinX =
      nonOverflowingOtherStatusItemFrames
      .map(\.minX)
      .filter { $0 >= candidateVisibleStatusItemsMinX - 1 }
      .min() ?? menuBarWindowFrame.maxX

    return MenuBarWindowMeasurement(
      visibleStatusItemsMinX: visibleStatusItemsMinX - menuBarWindowFrame.minX,
      reservedLiveActivityItemsSpan: reservedLiveActivityItemsSpan,
      hasOwnStatusItemsInOverflow:
        nonOverflowingOwnStatusItemFrames.count < menuBarWindowSnapshot.ownStatusItemFrames.count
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
  private static func liveActivityItemsSpan(from liveActivityItemFrames: [CGRect]) -> CGFloat {
    guard
      let minX = liveActivityItemFrames.map(\.minX).min(),
      let maxX = liveActivityItemFrames.map(\.maxX).max()
    else {
      return 0
    }

    return maxX - minX
  }
}

// Measures where app menus end on each display, including inactive displays showing the menu of their last active app.
private enum MenuBarOwnerLayoutInspector {
  private static let appleMenuHitTestOffset = CGPoint(x: 20, y: 12)
  private static let appleMenuMinX: CGFloat = 10
  private static let menuOverlap: CGFloat = 1
  // Deadline for starting further AX requests per display. A request already in flight can overrun it by up to the
  // messaging timeout.
  private static let maximumMeasurementDurationPerDisplay: Duration = .seconds(1)

  // Omits displays where the menu bar is hidden, covered, or owned by an app that does not respond in time.
  @MainActor
  static func appMenusMaxX(on screens: [DisplayIdentifier: NSScreen]) async -> [DisplayIdentifier: CGFloat] {
    let displayOrigins = screens.mapValues {
      NSScreen.quartzPoint(fromCocoa: CGPoint(x: $0.frame.minX, y: $0.frame.maxY))
    }

    return await withTaskGroup(of: (displayIdentifier: DisplayIdentifier, appMenusMaxX: CGFloat?).self) { group in
      for (displayIdentifier, displayOrigin) in displayOrigins {
        group.addTask {
          (displayIdentifier: displayIdentifier, appMenusMaxX: await appMenusMaxX(onDisplayAt: displayOrigin))
        }
      }

      var appMenusMaxXByDisplay: [DisplayIdentifier: CGFloat] = [:]

      for await (displayIdentifier, appMenusMaxX) in group {
        appMenusMaxXByDisplay[displayIdentifier] = appMenusMaxX
      }

      return appMenusMaxXByDisplay
    }
  }

  @concurrent
  private static func appMenusMaxX(onDisplayAt displayOrigin: CGPoint) async -> CGFloat? {
    let deadline = ContinuousClock.now + maximumMeasurementDurationPerDisplay

    // macOS provides no API for the app shown on an inactive display, but system-wide AX hit-testing resolves to that
    // app (even though the app's own menu bar element still reports coordinates from the display where its menus were
    // last laid out). Fetch `.children` directly rather than via `children()` to use one AX request instead of two
    // against slow apps.
    guard
      let menuBarElement = try? AXUIElement.element(
        at: displayOrigin.offsetBy(dx: appleMenuHitTestOffset.x, dy: appleMenuHitTestOffset.y)
      ),
      shouldContinueMeasuring(until: deadline),
      let role = try? menuBarElement.value(for: .role, as: String.self),
      role == NSAccessibility.Role.menuBar.rawValue || role == NSAccessibility.Role.menuBarItem.rawValue,
      shouldContinueMeasuring(until: deadline),
      let processIdentifier = try? menuBarElement.processIdentifier(),
      let menuBar = try? AXUIElement.element(for: processIdentifier).value(for: .menuBar, as: AXUIElement.self),
      shouldContinueMeasuring(until: deadline),
      let menuBarMenus = try? menuBar.value(for: .children, as: [AXUIElement].self),
      menuBarMenus.count >= 2
    else {
      return nil
    }

    var totalMenuWidth: CGFloat = 0

    for menu in menuBarMenus {
      guard
        shouldContinueMeasuring(until: deadline),
        let menuWidth = try? menu.frame().width,
        menuWidth > 0 // Menus report zero width until first laid out.
      else {
        return nil
      }

      totalMenuWidth += menuWidth
    }

    // Sum widths rather than reading positions as macOS may have last laid the menus out on another display with
    // tighter spacing or notch wrapping.
    return appleMenuMinX + totalMenuWidth - menuOverlap * CGFloat(menuBarMenus.count - 1)
  }

  private static func shouldContinueMeasuring(until deadline: ContinuousClock.Instant) -> Bool {
    return !Task.isCancelled && ContinuousClock.now < deadline
  }
}

private struct StatusItemWidths: Sendable, Equatable {
  let boundary: Int
  let spacers: [Int]

  var rightToLeft: [Int] { [boundary] + spacers }
}

// Chooses status item widths that hide menu bar items without showing MenuBarAgent's `«` overflow indicator.
//
// MenuBarAgent places status items from right to left, skipping any wider than half the display, and tests whether each
// one fits:
//
//   1. Between the app menus and the status items already placed. If it fits, it is shown.
//   2. Otherwise, in the overflow area, which ignores the app menus and extends left to the app name menu. If it fits,
//      it overflows; otherwise MenuBarAgent drops it along with every menu bar item to its left.
//
// Hiding menu bar items therefore requires one blocking status item that fails both tests. Any fitting status items to
// its right are shown as empty space and narrow the overflow area until the blocking status item exceeds it:
//
//   overflowAreaMinX              placedStatusItemsMinX    visibleStatusItemsMinX
//          |                                |                        |
//   Finder | File  Edit  View               | fitting status item(s) | visible status items
//          |<-------- overflow area ------->|
//      |<------ blocking status item ------>|
//
// MenuBarAgent does not always show the `«` overflow indicator when a status item overflows, so its absence does not
// prove the blocking status item was dropped. On displays without a notch:
//
//   Blocking status item width             `«` overflow indicator    Live Activity items
//   ------------------------------------   ----------------------    -------------------
//   Wider than the overflow area           Hidden                    Dropped
//   Narrower by up to ~50 pt               Hidden                    Shown
//   Narrower by > ~50 pt                   Shown                     Shown
//
// The overflow area grows when visible status items shrink, which can happen without a notification. For example, a
// 76 pt shift lets a previously dropped blocking status item overflow instead:
//
//   Before   Finder |<-- overflow area: 668 -->|<- fitting: 326 ->| visible status items
//                   719 > 668: dropped
//
//   After    Finder |<------ overflow area: 744 ------>|<- fitting: 326 ->| visible
//                   719 < 744: overflows
//
// `visibleStatusItemsShiftTolerance` absorbs such shifts. Because the blocking status item cannot exceed half the
// display width, this margin comes from widening the fitting status items instead. That moves `placedStatusItemsMinX`
// closer to the app menus: if they reach it, a fitting status item fails test 1, passes test 2, and triggers the `«`
// overflow indicator. Tolerating larger shifts therefore reduces the maximum supported app-menu width.
//
// On displays with a notch, the overflow area is split in two, and the blocking status item must exceed both the space
// to the right of the notch and the space between the app name menu and the notch.
private enum StatusItemWidthSolver {
  struct DisplayConstraints: Sendable {
    let width: Int
    let visibleStatusItemsMinX: Int
    let reservedLiveActivityItemsSpan: Int
    let notchXRange: ClosedRange<Int>?
    // Required app-menu clearance (including safety margin), or `nil` if unknown. Ignored on notched displays.
    let requiredAppMenusMaxX: Int?
    fileprivate(set) var visibleStatusItemsShiftTolerance = 0

    // MenuBarAgent ignores status items wider than half the display width. Stay clear of the `halfWidth` boundary:
    // cap effective widths at `halfWidth - 1`, and require at least `halfWidth + 2` for widths meant to be ignored.
    var halfWidth: Int { width / 2 }
    var maximumEffectiveWidth: Int { halfWidth - 1 }
    var minimumIgnoredWidth: Int { halfWidth + 2 }
    // Rightward shifts past this x-coordinate widen the overflow area enough for the blocking status item to overflow
    // instead of being dropped; leftward shifts narrow it, so the blocking status item remains dropped.
    var maximumVisibleStatusItemsMinX: Int { visibleStatusItemsMinX + visibleStatusItemsShiftTolerance }
    // Left edge of the overflow area where status items are placed (the right edge of the notch on notched displays).
    var trailingOverflowAreaMinX: Int { notchXRange?.upperBound ?? StatusItemWidthSolver.overflowAreaMinX }

    // Leftmost x-coordinate a fitting status item can reach, ignoring app menus.
    var minimumFittingStatusItemMinX: Int {
      var clearance = StatusItemWidthSolver.safetyMargin

      if notchXRange != nil {
        clearance += StatusItemWidthSolver.rightOfNotchClearance

        if reservedLiveActivityItemsSpan > 0 {
          clearance += reservedLiveActivityItemsSpan + StatusItemWidthSolver.liveActivityItemsOverflowSlotExtraClearance
        }
      }

      return trailingOverflowAreaMinX + clearance
    }

    init(
      width: CGFloat,
      visibleStatusItemsMinX: CGFloat,
      reservedLiveActivityItemsSpan: CGFloat,
      notchXRange: ClosedRange<Int>?,
      appMenusMaxX: CGFloat?
    ) {
      self.width = Int(width)
      self.visibleStatusItemsMinX = Self.roundedVisibleStatusItemsMinX(visibleStatusItemsMinX)
      self.reservedLiveActivityItemsSpan = Int(reservedLiveActivityItemsSpan.rounded(.up))
      self.notchXRange = notchXRange
      self.requiredAppMenusMaxX = appMenusMaxX.map { Int($0.rounded(.up)) + StatusItemWidthSolver.safetyMargin }
    }

    func covers(visibleStatusItemsMinX: CGFloat) -> Bool {
      return Self.roundedVisibleStatusItemsMinX(visibleStatusItemsMinX) <= maximumVisibleStatusItemsMinX
    }

    // Returns the left edge of the placed status items once a status item of `width` is placed to their left, or `nil`
    // if it doesn't fit and becomes the blocking status item. Ignored status items leave the edge unchanged.
    func placedStatusItemsMinX(afterPlacing width: Int, leftOf placedStatusItemsMinX: Int) -> Int? {
      guard width < halfWidth else {
        return placedStatusItemsMinX
      }

      let statusItemMinX = placedStatusItemsMinX - width

      return statusItemMinX >= minimumFittingStatusItemMinX ? statusItemMinX : nil
    }

    private static func roundedVisibleStatusItemsMinX(_ visibleStatusItemsMinX: CGFloat) -> Int {
      return Int(visibleStatusItemsMinX.rounded(.down))
    }
  }

  enum DisplayOutcome: Sendable, Equatable {
    case unsatisfied
    case satisfiedForAppMenusUpTo(maxX: Int)
    case satisfiedForAllAppMenus
  }

  struct DisplaySolution: Sendable {
    // The constraints as solved, including the shift tolerance chosen for the display.
    let constraints: DisplayConstraints
    let outcome: DisplayOutcome
  }

  struct Solution: Sendable {
    let statusItemWidths: StatusItemWidths
    let displaySolutions: [DisplaySolution]
  }

  // What a solution must achieve on a display, ordered from least to most demanding.
  private enum DisplayGoal: Comparable, CaseIterable {
    case none
    case hideMenuBarItems
    case hideMenuBarItemsBesideAppMenus
  }

  // Finds status item widths, ordered from right to left, that hide menu bar items on every display with a target while
  // leaving room for app menus up to that target.
  private struct WidthSearch {
    // A display that still needs a blocking status item. Displays that already have one, or have no target, are `nil`
    // instead, so that states differing only in irrelevant positions are equal.
    private struct DisplayState: Hashable {
      let placedStatusItemsMinX: Int
      let appMenusMaxXTarget: Int
    }

    // The widths a display allows for its next status item, which can fit, be dropped (blocking hidden menu bar items), or
    // be ignored. Bounds hold wherever the visible status items' left edge is within the shift tolerance.
    private struct WidthBounds {
      let maximumEffectiveWidth: Int

      // Whether a blocking status item can still be placed, after additional fitting status items if necessary.
      var hasRoomForBlockingStatusItem: Bool {
        guard hasRoomForAppMenus else {
          return false
        }

        return requiredFittingWidth <= 0 || availableFittingWidth >= max(requiredFittingWidth, minimumStatusItemWidth)
      }

      // The ends of each allowed range, plus two widths needed when multiple displays are tightly constrained:
      //
      //   - The widest width that still leaves room for another fitting status item, since a range's upper bound can
      //     leave a gap narrower than `minimumStatusItemWidth`.
      //   - The narrowest fitting width that allows the next status item to be the blocking one, leaving the most room
      //     for other displays.
      var boundaryWidths: [Int] {
        [
          maximumFittingWidth,
          maximumEffectiveWidth,
          minimumIgnoredWidth,
          maximumFittingWidth - minimumStatusItemWidth,
          requiredFittingWidth
        ] + (minimumDroppedWidth <= maximumEffectiveWidth ? [minimumDroppedWidth] : [])
      }

      private let minimumIgnoredWidth: Int
      // Total width available for fitting status items while staying clear of app menus (or the notch).
      private let availableFittingWidth: Int
      private let minimumDroppedWidth: Int
      private let hasRoomForAppMenus: Bool

      private var maximumFittingWidth: Int { min(maximumEffectiveWidth, availableFittingWidth) }
      // Total width of fitting status items needed before a status item can be wide enough to be dropped.
      private var requiredFittingWidth: Int { minimumDroppedWidth - maximumEffectiveWidth }

      init(for displayConstraints: DisplayConstraints, displayState: DisplayState) {
        let placedStatusItemsMinX = displayState.placedStatusItemsMinX
        let appMenusMaxXTarget = displayState.appMenusMaxXTarget
        let visibleStatusItemsShiftTolerance = displayConstraints.visibleStatusItemsShiftTolerance
        // On displays with a notch, assume the full width to its right is available by excluding
        // `rightOfNotchClearance` and `reservedLiveActivityItemsSpan`. This conservatively forces the status item to be
        // dropped and keeps the width valid if Live Activity items disappear.
        let minimumTrailingDroppedWidth =
          placedStatusItemsMinX
          + visibleStatusItemsShiftTolerance
          - displayConstraints.trailingOverflowAreaMinX
          + safetyMargin + 1

        self.maximumEffectiveWidth = displayConstraints.maximumEffectiveWidth
        self.minimumIgnoredWidth = displayConstraints.minimumIgnoredWidth

        if let notchXRange = displayConstraints.notchXRange {
          self.availableFittingWidth =
            placedStatusItemsMinX - visibleStatusItemsShiftTolerance - displayConstraints.minimumFittingStatusItemMinX
          self.minimumDroppedWidth = max(
            minimumTrailingDroppedWidth,
            notchXRange.lowerBound - overflowAreaMinX + safetyMargin + 1
          )
          self.hasRoomForAppMenus = true
        } else {
          self.availableFittingWidth = placedStatusItemsMinX - visibleStatusItemsShiftTolerance - appMenusMaxXTarget
          self.minimumDroppedWidth = minimumTrailingDroppedWidth
          // App menus that reach the visible status items leave no room, even if no fitting status items are placed.
          self.hasRoomForAppMenus = placedStatusItemsMinX >= appMenusMaxXTarget
        }
      }

      func allows(_ width: Int) -> Bool {
        return width <= maximumFittingWidth
          || (width >= minimumDroppedWidth && width <= maximumEffectiveWidth)
          || width >= minimumIgnoredWidth
      }
    }

    private let allDisplayConstraints: [DisplayConstraints]
    private let shouldMinimizeTotalWidth: Bool
    private var chosenWidths: [Int] = []
    private var bestCandidate: (widths: [Int], totalWidth: Int)?
    // The fewest widths chosen before searching from each combination of display states.
    private var searchedWidthCounts: [[DisplayState?]: Int] = [:]

    private init(allDisplayConstraints: [DisplayConstraints], shouldMinimizeTotalWidth: Bool) {
      self.allDisplayConstraints = allDisplayConstraints
      self.shouldMinimizeTotalWidth = shouldMinimizeTotalWidth
    }

    static func widths(
      for allDisplayConstraints: [DisplayConstraints],
      appMenusMaxXTargets: [Int: Int],
      shouldMinimizeTotalWidth: Bool = false
    ) -> [Int]? {
      var widthSearch = WidthSearch(
        allDisplayConstraints: allDisplayConstraints,
        shouldMinimizeTotalWidth: shouldMinimizeTotalWidth
      )

      widthSearch.search(
        from: allDisplayConstraints.enumerated().map { index, displayConstraints in
          appMenusMaxXTargets[index].map {
            DisplayState(placedStatusItemsMinX: displayConstraints.visibleStatusItemsMinX, appMenusMaxXTarget: $0)
          }
        }
      )

      return widthSearch.bestCandidate?.widths
    }

    // Stops early if cancelled, in which case the absence of a candidate does not mean that there is no solution.
    private mutating func search(from displayStates: [DisplayState?]) {
      guard !Task.isCancelled else {
        return
      }

      if let bestCandidate,
        !shouldMinimizeTotalWidth || chosenWidths.reduce(0, +) >= bestCandidate.totalWidth
      {
        return
      }

      guard displayStates.contains(where: { $0 != nil }) else {
        let candidateWidths = Self.appendingCoverageSpacers(to: chosenWidths, for: allDisplayConstraints)
        let candidateTotalWidth = candidateWidths.reduce(0, +)

        if bestCandidate.map({ candidateTotalWidth < $0.totalWidth }) ?? true {
          bestCandidate = (widths: candidateWidths, totalWidth: candidateTotalWidth)
        }

        return
      }

      // Cap search depth to bound branching: in the worst case, each display needs one fitting status item and one
      // blocking status item.
      guard chosenWidths.count < allDisplayConstraints.count * 2 else {
        return
      }

      let allWidthBounds = zip(allDisplayConstraints, displayStates).compactMap { displayConstraints, displayState in
        displayState.map { WidthBounds(for: displayConstraints, displayState: $0) }
      }

      // Prune once a blocking status item can no longer be placed on some display.
      guard allWidthBounds.allSatisfy(\.hasRoomForBlockingStatusItem) else {
        return
      }

      // Memoize infeasible states during feasibility checks; skip revisiting a state unless more depth remains.
      if !shouldMinimizeTotalWidth {
        guard chosenWidths.count < searchedWidthCounts[displayStates, default: .max] else {
          return
        }

        searchedWidthCounts[displayStates] = chosenWidths.count
      }

      for width in Self.candidateWidths(within: allWidthBounds) {
        chosenWidths.append(width)
        search(from: zip(displayStates, allDisplayConstraints).map { Self.advance($0, for: $1, by: width) })
        chosenWidths.removeLast()
      }
    }

    // Candidate widths allowed by every unresolved display, widest first. The ends of the ranges they all allow are always
    // the end of one display's range, so there is no need to intersect them.
    private static func candidateWidths(within allWidthBounds: [WidthBounds]) -> [Int] {
      // A width wider than every unresolved display's maximum effective width would be ignored on all of them.
      let maximumWidth = allWidthBounds.map(\.maximumEffectiveWidth).max() ?? 0
      return Set([minimumStatusItemWidth] + allWidthBounds.flatMap(\.boundaryWidths))
        .filter { width in
          width >= minimumStatusItemWidth && width <= maximumWidth && allWidthBounds.allSatisfy { $0.allows(width) }
        }
        .sorted(by: >)
    }

    // Returns `nil` if the display already has a blocking status item, or if this status item becomes it.
    private static func advance(
      _ displayState: DisplayState?,
      for displayConstraints: DisplayConstraints,
      by width: Int
    ) -> DisplayState? {
      guard
        let displayState,
        let placedStatusItemsMinX = displayConstraints.placedStatusItemsMinX(
          afterPlacing: width,
          leftOf: displayState.placedStatusItemsMinX
        )
      else {
        return nil
      }

      return DisplayState(
        placedStatusItemsMinX: placedStatusItemsMinX,
        appMenusMaxXTarget: displayState.appMenusMaxXTarget
      )
    }

    // Appends additional spacers so hidden menu bar items still cannot fit even if all visible status items disappear.
    private static func appendingCoverageSpacers(
      to widths: [Int],
      for allDisplayConstraints: [DisplayConstraints]
    ) -> [Int] {
      var coveredWidths = widths

      while true {
        let underCoveredDisplays = allDisplayConstraints.compactMap {
          displayConstraints -> (displayConstraints: DisplayConstraints, deficit: Int)? in
          let deficit = coverageDeficit(of: coveredWidths, for: displayConstraints)
          return deficit > 0 ? (displayConstraints, deficit) : nil
        }

        guard
          let spacerWidthLimit = underCoveredDisplays.map(\.displayConstraints.maximumEffectiveWidth).min(),
          let maximumDeficit = underCoveredDisplays.map(\.deficit).max(),
          spacerWidthLimit >= minimumStatusItemWidth
        else {
          return coveredWidths
        }

        // Cap each spacer at the largest remaining deficit to avoid allocating unnecessarily wide backing stores.
        coveredWidths.append(maximumDeficit.clamped(to: minimumStatusItemWidth...spacerWidthLimit))
      }
    }

    private static func coverageDeficit(of widths: [Int], for displayConstraints: DisplayConstraints) -> Int {
      // Total effective status item width must cover the entire region status items can be placed in.
      let requiredWidthSum = max(0, displayConstraints.width - displayConstraints.trailingOverflowAreaMinX + 1)
      let effectiveWidthSum = widths.filter { $0 < displayConstraints.halfWidth }.reduce(0, +)

      return requiredWidthSum - effectiveWidthSum
    }
  }

  // Conservative lower bound for the overflow area's left edge, which MenuBarAgent places ~10 pt left of the app name
  // menu's right edge (e.g. x=82 for "TV", 98 for "Code", 105 for "Finder"). The true edge varies by frontmost app and
  // is unavailable on unfocused displays: values too high allow the blocking status item to overflow, while each point
  // lower reduces the maximum supported app-menu width by 1 pt.
  private static let overflowAreaMinX = 80
  // Extra headroom (in points) added to layout bounds to absorb rounding differences and minor layout variance.
  private static let safetyMargin = 10
  // Shift margin (in points) in either direction before widths need recalculation: rightward shifts widen the overflow
  // area (risking overflow of the blocking status item), while leftward shifts push fitting status items toward the
  // app menus (risking triggering the `«` overflow indicator). Larger shifts can cause brief flashes until widths are
  // recalculated. Ordered by preference: lower tolerances trade margin for wider app menus.
  private static let visibleStatusItemsShiftTolerances = [60, 40, 10, 0]
  // AppKit adds ~16 pt of button padding to each status item window; staying above that prevents padding compensation
  // from pushing `NSStatusItem.length` to 0 or negative sentinel values (`variableLength` / `squareLength`).
  private static let minimumStatusItemWidth = 20
  // Clearance required between `notchXRange.upperBound` and visible status items beyond a fitting status item's width:
  // ~44.5 pt beside third-party status items (~20.5 pt notch margin + ~24 pt reserved for the `«` overflow indicator),
  // plus ~14.5 pt of extra padding MenuBarAgent adds next to Control Center modules (Battery, Control Center, Clock),
  // totaling 59 pt.
  private static let rightOfNotchClearance = 59
  // When Live Activity items are present on a notched display, MenuBarAgent reserves a 40 pt overflow-indicator slot
  // (15 pt + 18 pt indicator + 7 pt) between them and the next status item even when the `«` overflow indicator is
  // hidden—16 pt wider than the ~24 pt overflow-indicator clearance accounted for in `rightOfNotchClearance`.
  private static let liveActivityItemsOverflowSlotExtraClearance = 16

  // Expects displays in order of priority, starting with the one that has focus.
  @concurrent
  static func solve(for allDisplayConstraints: [DisplayConstraints]) async -> Solution? {
    var allRequiredAppMenusMaxX = allDisplayConstraints.map(\.requiredAppMenusMaxX)

    // If the first display's app menus are unknown, reserve the room it would get if no display had requirements, so that
    // other displays' requirements cannot reduce it.
    if let firstDisplayConstraints = allDisplayConstraints.first,
      firstDisplayConstraints.notchXRange == nil,
      firstDisplayConstraints.requiredAppMenusMaxX == nil,
      allDisplayConstraints.contains(where: { $0.requiredAppMenusMaxX != nil }),
      let unconstrainedSolution = solution(
        for: allDisplayConstraints,
        allRequiredAppMenusMaxX: allDisplayConstraints.map { _ in nil }
      ),
      case .satisfiedForAppMenusUpTo(let maxX) = unconstrainedSolution.displaySolutions[0].outcome
    {
      allRequiredAppMenusMaxX[0] = maxX
    }

    return solution(for: allDisplayConstraints, allRequiredAppMenusMaxX: allRequiredAppMenusMaxX)
  }

  private static func solution(
    for allDisplayConstraints: [DisplayConstraints],
    allRequiredAppMenusMaxX: [Int?]
  ) -> Solution? {
    // Start without any shift tolerance. Lowering it only relaxes a display's constraints, so goals that cannot be met
    // without tolerance cannot be met at all. This avoids having to search every combination of tolerances.
    var solvedDisplayConstraints = allDisplayConstraints

    for displayGoals in displayGoalCombinations(displayCount: allDisplayConstraints.count) {
      guard !Task.isCancelled else {
        return nil
      }

      var appMenusMaxXTargets = appMenusMaxXTargets(
        for: displayGoals,
        allRequiredAppMenusMaxX: allRequiredAppMenusMaxX
      )

      guard WidthSearch.widths(for: solvedDisplayConstraints, appMenusMaxXTargets: appMenusMaxXTargets) != nil else {
        continue
      }

      // Give each display the highest tolerance that still meets every goal, in order of priority.
      // Displays whose app menus don't fit keep no tolerance, to get as close as possible.
      for index in displayGoals.indices where displayGoals[index] == .hideMenuBarItemsBesideAppMenus {
        for shiftTolerance in visibleStatusItemsShiftTolerances {
          solvedDisplayConstraints[index].visibleStatusItemsShiftTolerance = shiftTolerance

          if WidthSearch.widths(for: solvedDisplayConstraints, appMenusMaxXTargets: appMenusMaxXTargets) != nil {
            break
          }
        }
      }

      // Raise app-menu limits beyond current requirements so switching to an app with wider menus is less likely to
      // trigger the `«` overflow indicator: first raise all non-notched displays together to the bottleneck limit, then
      // raise each display individually in priority order.
      let raisableIndices = allDisplayConstraints.indices.filter {
        appMenusMaxXTargets[$0] != nil && allDisplayConstraints[$0].notchXRange == nil
      }

      let raisableIndexGroups = (raisableIndices.count > 1 ? [raisableIndices] : []) + raisableIndices.map { [$0] }

      for indices in raisableIndexGroups {
        appMenusMaxXTargets = raisedAppMenusMaxXTargets(
          from: appMenusMaxXTargets,
          raising: indices,
          for: solvedDisplayConstraints
        )
      }

      guard
        let widths = WidthSearch.widths(
          for: solvedDisplayConstraints,
          appMenusMaxXTargets: appMenusMaxXTargets,
          // Status items cost backing-store memory in proportion to their width, so minimize total width.
          shouldMinimizeTotalWidth: true
        ),
        let boundaryStatusItemWidth = widths.first
      else {
        return nil
      }

      // Widths are ordered right to left, so the first width applies to the rightmost (boundary) status item.
      return Solution(
        statusItemWidths: StatusItemWidths(boundary: boundaryStatusItemWidth, spacers: Array(widths.dropFirst())),
        displaySolutions: zip(solvedDisplayConstraints, displayGoals).map { displayConstraints, displayGoal in
          DisplaySolution(
            constraints: displayConstraints,
            outcome: displayGoal == .none ? .unsatisfied : displayOutcome(of: widths, for: displayConstraints)
          )
        }
      )
    }

    return nil
  }

  // Every combination of goals with at least one display to hide menu bar items on, from most to least desirable: the
  // first display's goal matters most, then the number of displays whose app menus fit, then the number of displays
  // with menu bar items hidden.
  private static func displayGoalCombinations(displayCount: Int) -> [[DisplayGoal]] {
    let combinations = (0..<displayCount).reduce([[DisplayGoal]]([[]])) { combinations, _ in
      combinations.flatMap { combination in DisplayGoal.allCases.reversed().map { combination + [$0] } }
    }

    return
      combinations
      .filter { combination in combination.contains { $0 != .none } }
      .map { combination in
        (
          displayGoals: combination,
          firstDisplayGoal: combination[0],
          fittingAppMenusCount: combination.count { $0 == .hideMenuBarItemsBesideAppMenus },
          hidingCount: combination.count { $0 != .none }
        )
      }
      .sorted {
        ($0.firstDisplayGoal, $0.fittingAppMenusCount, $0.hidingCount)
          > ($1.firstDisplayGoal, $1.fittingAppMenusCount, $1.hidingCount)
      }
      .map(\.displayGoals)
  }

  private static func appMenusMaxXTargets(
    for displayGoals: [DisplayGoal],
    allRequiredAppMenusMaxX: [Int?]
  ) -> [Int: Int] {
    let minimumTarget = overflowAreaMinX + safetyMargin
    var appMenusMaxXTargets: [Int: Int] = [:]

    for (index, displayGoal) in displayGoals.enumerated() {
      switch displayGoal {
      case .none:
        break

      case .hideMenuBarItems:
        appMenusMaxXTargets[index] = minimumTarget

      case .hideMenuBarItemsBesideAppMenus:
        appMenusMaxXTargets[index] = max(minimumTarget, allRequiredAppMenusMaxX[index] ?? minimumTarget)
      }
    }

    return appMenusMaxXTargets
  }

  // Raises the targets of the displays at `indices` to the highest common value that can be met. Targets that are
  // already higher stay unchanged.
  private static func raisedAppMenusMaxXTargets(
    from appMenusMaxXTargets: [Int: Int],
    raising indices: [Int],
    for allDisplayConstraints: [DisplayConstraints]
  ) -> [Int: Int] {
    var raisedTargets = appMenusMaxXTargets
    var lowerBound = indices.compactMap { appMenusMaxXTargets[$0] }.min() ?? 0
    var upperBound = (indices.map { allDisplayConstraints[$0].visibleStatusItemsMinX }.max() ?? 0) + 1

    while upperBound - lowerBound > 1 {
      let candidateTarget = (lowerBound + upperBound) / 2
      var candidateTargets = appMenusMaxXTargets

      for index in indices {
        candidateTargets[index] = max(appMenusMaxXTargets[index] ?? 0, candidateTarget)
      }

      if WidthSearch.widths(for: allDisplayConstraints, appMenusMaxXTargets: candidateTargets) != nil {
        raisedTargets = candidateTargets
        lowerBound = candidateTarget
      } else {
        upperBound = candidateTarget
      }
    }

    return raisedTargets
  }

  private static func displayOutcome(of widths: [Int], for displayConstraints: DisplayConstraints) -> DisplayOutcome {
    var placedStatusItemsMinX = displayConstraints.visibleStatusItemsMinX

    for width in widths {
      guard
        let minX = displayConstraints.placedStatusItemsMinX(afterPlacing: width, leftOf: placedStatusItemsMinX)
      else {
        guard displayConstraints.notchXRange == nil else {
          return .satisfiedForAllAppMenus
        }

        // The shift tolerance only reduces room for app menus if there are fitting status items to keep clear of them.
        let hasFittingStatusItems = placedStatusItemsMinX < displayConstraints.visibleStatusItemsMinX
        let shiftTolerance = hasFittingStatusItems ? displayConstraints.visibleStatusItemsShiftTolerance : 0

        return .satisfiedForAppMenusUpTo(maxX: max(0, placedStatusItemsMinX - shiftTolerance))
      }

      placedStatusItemsMinX = minX
    }

    return .unsatisfied
  }
}

// Hides menu bar items from creation until invalidated, updating status item widths as menu bar layouts change.
@MainActor
private final class MenuBarItemHidingSession {
  enum LiveActivityItemSuppression {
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

  struct StatusItemLayout {
    struct Display {
      let displayIdentifier: DisplayIdentifier
      let name: String
      let solution: StatusItemWidthSolver.DisplaySolution
    }

    let statusItemWidths: StatusItemWidths
    let displays: [Display] // In order of priority.

    var diagnosticLines: [String] {
      displays.map { display in
        let constraints = display.solution.constraints
        let outcomeDescription: String

        switch display.solution.outcome {
        case .satisfiedForAllAppMenus: outcomeDescription = "satisfied for all app menus"
        case .satisfiedForAppMenusUpTo(let maxX): outcomeDescription = "satisfied for app menus up to x=\(maxX)"
        case .unsatisfied: outcomeDescription = "unsatisfied"
        }

        let liveActivityItemsDescription =
          constraints.reservedLiveActivityItemsSpan > 0
          ? " (reserving \(constraints.reservedLiveActivityItemsSpan)pt for Live Activity items)"
          : ""
        let appMenusDescription =
          constraints.notchXRange == nil
          ? constraints.requiredAppMenusMaxX.map { ", app menus need up to x=\($0)" } ?? ", app menus unknown"
          : ""
        let validityDescription =
          display.solution.outcome != .unsatisfied
          ? ", valid through x=\(constraints.maximumVisibleStatusItemsMinX)"
          : ""

        return
          "\(display.name): visible status items start at x=\(constraints.visibleStatusItemsMinX)\(liveActivityItemsDescription)\(appMenusDescription)\(validityDescription), \(outcomeDescription)"
      }
    }

    // Checks both reported overflow and visible-status-item position: a blocking status item can overflow without
    // triggering the `«` overflow indicator, and checking for Live Activity items cannot reliably detect that because
    // they may appear only later (e.g. when screen recording starts). Displays missing from this layout (such as one
    // whose menu bar window appeared after the display-reset deadline) are treated as stale.
    //
    // Unsatisfied displays only go stale through reported overflow, as their solved position is meaningless. Re-solving
    // then can satisfy one that has since been prioritized, and otherwise stops once widths are unchanged.
    func isStale(for menuBarLayouts: [MenuBarAgentLayoutInspector.MenuBarLayout]) -> Bool {
      return menuBarLayouts.contains(where: isStale(for:))
    }

    private func isStale(for menuBarLayout: MenuBarAgentLayoutInspector.MenuBarLayout) -> Bool {
      if menuBarLayout.hasOwnStatusItemsInOverflow {
        return true
      }

      guard let display = displays.first(where: { $0.displayIdentifier == menuBarLayout.displayIdentifier }) else {
        return true
      }

      return display.solution.outcome != .unsatisfied
        && !display.solution.constraints.covers(visibleStatusItemsMinX: menuBarLayout.visibleStatusItemsMinX)
    }
  }

  private struct LayoutUpdateRequest {
    enum Policy {
      // Updates only if the applied layout is stale. The accessibility tree may take up to `maximumWait` to reflect
      // whatever triggered the update.
      case ifStale(maximumWait: Duration)
      // An unconditional update that absorbed a conditional one keeps its wait. Because the update solves without
      // waiting, a follow-up check must verify that the layout is not stale.
      case unconditional(verificationMaximumWait: Duration?)

      var requiresStaleLayout: Bool {
        switch self {
        case .ifStale: true
        case .unconditional: false
        }
      }

      var maximumWaitForStaleLayout: Duration {
        switch self {
        case .ifStale(let maximumWait): maximumWait
        case .unconditional: .zero
        }
      }

      private var conditionalMaximumWait: Duration? {
        switch self {
        case .ifStale(let maximumWait): maximumWait
        case .unconditional(let verificationMaximumWait): verificationMaximumWait
        }
      }

      func merged(with other: Self) -> Self {
        if case .ifStale(let maximumWait) = self, case .ifStale(let otherMaximumWait) = other {
          return .ifStale(maximumWait: max(maximumWait, otherMaximumWait))
        }

        return .unconditional(
          verificationMaximumWait: [conditionalMaximumWait, other.conditionalMaximumWait].compactMap { $0 }.max()
        )
      }
    }

    let measureAt: ContinuousClock.Instant
    let maximumWaitForAllMenuBarLayouts: Duration
    let policy: Policy

    static func ifStale(measuringAt measureAt: ContinuousClock.Instant, maximumWait: Duration = .zero) -> Self {
      return LayoutUpdateRequest(
        measureAt: measureAt,
        maximumWaitForAllMenuBarLayouts: .zero,
        policy: .ifStale(maximumWait: maximumWait)
      )
    }

    func merged(with other: Self) -> Self {
      return LayoutUpdateRequest(
        measureAt: max(measureAt, other.measureAt),
        maximumWaitForAllMenuBarLayouts: max(maximumWaitForAllMenuBarLayouts, other.maximumWaitForAllMenuBarLayouts),
        policy: policy.merged(with: other.policy)
      )
    }

    // MenuBarAgent does not log another `overflow.indicatorShown` event for overflow that persists, so a follow-up
    // verification request is needed to correct widths solved from a layout that was still changing.
    func verificationRequest(measuringAt measureAt: ContinuousClock.Instant, didChangeWidths: Bool) -> Self? {
      switch policy {
      case .ifStale:
        // Unchanged widths mean that solving again can't help.
        return didChangeWidths ? .ifStale(measuringAt: measureAt) : nil

      case .unconditional(let verificationMaximumWait):
        return verificationMaximumWait.map { .ifStale(measuringAt: measureAt, maximumWait: $0) }
      }
    }
  }

  static let widthMatchTolerance: CGFloat = 0.5

  private(set) var liveActivityItemSuppression: LiveActivityItemSuppression?
  private(set) var appliedStatusItemLayout: StatusItemLayout?

  var ownStatusItems: [NSStatusItem] { [boundaryStatusItem] + spacerStatusItems }

  private static let spacerStatusItemAutosaveNamePrefix = "Spacer-"
  private static let maximumPositionIncrement = 0.01
  private static let displayResetMeasurementDelay: Duration = .milliseconds(500)
  private static let positionRepairMeasurementDelay: Duration = .milliseconds(200)
  private static let postApplyVerificationDelay: Duration = .milliseconds(200)
  private static let maximumPostApplyVerificationCount = 2
  private static let staleLayoutMeasurementDelay: Duration = .milliseconds(50)
  private static let maximumWaitForAllMenuBarLayouts: Duration = .milliseconds(500)
  private static let maximumWaitForStaleLayout: Duration = .milliseconds(300)
  private static let layoutUpdateRetryDelays: [Duration] = [.seconds(2), .seconds(5)]

  private let boundaryStatusItem: NSStatusItem
  private let skyLightFramework: SkyLightFramework
  private let onMissingBoundaryStatusItemPosition: @MainActor () -> Void
  private var spacerStatusItems: [NSStatusItem] = []
  // `request` is `nil` once it has been applied and the task is only waiting to retry.
  private var pendingLayoutUpdate: (task: Task<Void, Never>, request: LayoutUpdateRequest?)?

  // Calls `onMissingBoundaryStatusItemPosition` if spacer status items cannot be placed because MenuBarAgent has no saved
  // position for the boundary status item. The owner is expected to end the session.
  init(
    boundaryStatusItem: NSStatusItem,
    skyLightFramework: SkyLightFramework,
    menuBarClientCoreFramework: MenuBarClientCoreFramework?,
    onMissingBoundaryStatusItemPosition: @escaping @MainActor () -> Void
  ) {
    self.boundaryStatusItem = boundaryStatusItem
    self.skyLightFramework = skyLightFramework
    self.onMissingBoundaryStatusItemPosition = onMissingBoundaryStatusItemPosition

    if let menuBarClientCoreFramework {
      startLiveActivityItemSuppression(using: menuBarClientCoreFramework)
    }

    // Measure immediately to avoid waiting ~0.5–0.8 s for suppressed Live Activity items to animate out. A temporarily
    // overestimated reservation on a notched display can reduce app-menu clearance on other displays; if a boundary or
    // spacer status item overflows, the overflow monitor triggers a fresh measurement.
    scheduleLayoutUpdate()
  }

  isolated deinit {
    invalidate()
  }

  func scheduleLayoutUpdateAfterDisplayReset() {
    scheduleLayoutUpdate(
      after: Self.displayResetMeasurementDelay,
      maximumWaitForAllMenuBarLayouts: Self.maximumWaitForAllMenuBarLayouts
    )
  }

  func scheduleLayoutUpdateIfStale() {
    scheduleLayoutUpdate(
      after: Self.staleLayoutMeasurementDelay,
      policy: .ifStale(maximumWait: Self.maximumWaitForStaleLayout)
    )
  }

  func handlePositionStoreChange() {
    guard appliedStatusItemLayout != nil else {
      scheduleLayoutUpdate()
      return
    }

    switch setSpacerStatusItemPositions(count: spacerStatusItems.count) {
    case .unchanged:
      // Writes from this process trigger the file watcher; ignore unchanged tables to avoid a feedback loop.
      return

    case .updated:
      scheduleLayoutUpdate(after: Self.positionRepairMeasurementDelay)

    case .missingReferencePosition:
      onMissingBoundaryStatusItemPosition()

    case .failed:
      scheduleLayoutUpdate()
    }
  }

  func invalidate() {
    self.pendingLayoutUpdate.take()?.task.cancel()

    switch liveActivityItemSuppression.take() {
    case .activating(let task): task.cancel()
    case .active(let assertion): assertion.invalidate()
    case .failed, nil: break
    }

    removeSpacerStatusItems()

    self.appliedStatusItemLayout = nil
  }

  private func scheduleLayoutUpdate(
    after delay: Duration = .zero,
    maximumWaitForAllMenuBarLayouts: Duration = .zero,
    policy: LayoutUpdateRequest.Policy = .unconditional(verificationMaximumWait: nil)
  ) {
    let request = LayoutUpdateRequest(
      measureAt: .now + delay,
      maximumWaitForAllMenuBarLayouts: maximumWaitForAllMenuBarLayouts,
      policy: policy
    )
    // Preserve the stricter delay, menu-bar-layout wait, and unconditional requirement of any superseded update so a
    // brief overflow event cannot cut short a pending display-reset measurement.
    let effectiveRequest = pendingLayoutUpdate?.request?.merged(with: request) ?? request

    pendingLayoutUpdate?.task.cancel()
    self.pendingLayoutUpdate = (
      task: Task { [weak self] in
        await self?.performLayoutUpdate(for: effectiveRequest)

        // A superseded update is cancelled before its replacement is stored; do not clear the replacement.
        if !Task.isCancelled {
          self?.pendingLayoutUpdate = nil
        }
      },
      request: effectiveRequest
    )
  }

  private func performLayoutUpdate(for request: LayoutUpdateRequest) async {
    var currentRequest = request
    var remainingVerificationCount = Self.maximumPostApplyVerificationCount
    var remainingUnknownAppMenusRetryDelays = Self.layoutUpdateRetryDelays[...]

    while !Task.isCancelled {
      guard
        let menuBarLayouts = await settledMenuBarLayouts(for: currentRequest),
        !menuBarLayouts.isEmpty,
        !currentRequest.policy.requiresStaleLayout || isLayoutStale(for: menuBarLayouts)
      else {
        return
      }

      guard
        let (statusItemLayout, hasUnknownAppMenus) = await solveStatusItemLayout(for: menuBarLayouts),
        !Task.isCancelled
      else {
        return
      }

      let previousStatusItemWidths = appliedStatusItemLayout?.statusItemWidths

      guard applyStatusItemLayout(statusItemLayout) else {
        return
      }

      if remainingVerificationCount > 0,
        let verificationRequest = currentRequest.verificationRequest(
          measuringAt: .now + Self.postApplyVerificationDelay,
          didChangeWidths: statusItemLayout.statusItemWidths != previousStatusItemWidths
        )
      {
        remainingVerificationCount -= 1
        // Update the stored pending request so any concurrent trigger preserves the post-apply delay and merges against
        // the verification rather than the original request.
        currentRequest = verificationRequest
        self.pendingLayoutUpdate?.request = verificationRequest

      } else if hasUnknownAppMenus, let retryDelay = remainingUnknownAppMenusRetryDelays.popFirst() {
        // If an unresponsive app's menus caused overflow, nothing else triggers an update once it recovers.
        currentRequest = .ifStale(measuringAt: .now + retryDelay)
        remainingVerificationCount = Self.maximumPostApplyVerificationCount
        // This update has been applied, so concurrent triggers should neither repeat it nor wait for the retry.
        self.pendingLayoutUpdate?.request = nil

      } else {
        return
      }
    }
  }

  // Returns `nil` if cancelled, or if no status item widths hide menu bar items on any display.
  private func solveStatusItemLayout(
    for menuBarLayouts: [MenuBarAgentLayoutInspector.MenuBarLayout]
  ) async -> (statusItemLayout: StatusItemLayout, hasUnknownAppMenus: Bool)? {
    // App menus don't limit status item widths on displays with a notch, so avoid waiting for the apps shown there.
    let screensWithoutNotch = Dictionary(
      uniqueKeysWithValues: menuBarLayouts.filter { $0.notchXRange == nil }.map { ($0.displayIdentifier, $0.screen) }
    )
    let appMenusMaxXByDisplay = await MenuBarOwnerLayoutInspector.appMenusMaxX(on: screensWithoutNotch)

    guard !Task.isCancelled else {
      return nil
    }

    // The display with the active menu bar. Without separate spaces, only the primary display
    // (`NSScreen.screens.first`) has one.
    let activeScreen =
      NSScreen.screensHaveSeparateSpaces ? (NSScreen.main ?? NSScreen.screens.first) : NSScreen.screens.first
    let prioritizedMenuBarLayouts =
      menuBarLayouts.filter { $0.screen == activeScreen } + menuBarLayouts.filter { $0.screen != activeScreen }

    let allDisplayConstraints = prioritizedMenuBarLayouts.map { menuBarLayout in
      StatusItemWidthSolver.DisplayConstraints(
        width: menuBarLayout.screen.frame.width,
        visibleStatusItemsMinX: menuBarLayout.visibleStatusItemsMinX,
        reservedLiveActivityItemsSpan: menuBarLayout.reservedLiveActivityItemsSpan,
        notchXRange: menuBarLayout.notchXRange,
        appMenusMaxX: appMenusMaxXByDisplay[menuBarLayout.displayIdentifier]
      )
    }

    let solution = await StatusItemWidthSolver.solve(for: allDisplayConstraints)

    guard !Task.isCancelled else {
      return nil
    }

    guard let solution else {
      Log.info("Unable to find status item widths that hide menu bar items on any display.")
      return nil
    }

    let statusItemLayout = StatusItemLayout(
      statusItemWidths: solution.statusItemWidths,
      displays: zip(prioritizedMenuBarLayouts, solution.displaySolutions).map { menuBarLayout, displaySolution in
        StatusItemLayout.Display(
          displayIdentifier: menuBarLayout.displayIdentifier,
          name: menuBarLayout.screen.localizedName,
          solution: displaySolution
        )
      }
    )

    return (
      statusItemLayout: statusItemLayout,
      hasUnknownAppMenus: appMenusMaxXByDisplay.count < screensWithoutNotch.count
    )
  }

  private func isLayoutStale(for menuBarLayouts: [MenuBarAgentLayoutInspector.MenuBarLayout]) -> Bool {
    return appliedStatusItemLayout?.isStale(for: menuBarLayouts) ?? true
  }

  private func settledMenuBarLayouts(
    for request: LayoutUpdateRequest
  ) async -> [MenuBarAgentLayoutInspector.MenuBarLayout]? {
    var measureAt = request.measureAt
    var maximumWaitForStaleLayout = request.policy.maximumWaitForStaleLayout
    var remainingRetryDelays = Self.layoutUpdateRetryDelays[...]

    while !Task.isCancelled {
      do {
        try await Task.sleep(until: measureAt, clock: .continuous)

        let menuBarLayouts = try await MenuBarAgentLayoutInspector.settledMenuBarLayouts(
          ownStatusItemWidthCounts: ownStatusItemWidthCounts,
          maximumWaitForAllMenuBarLayouts: request.maximumWaitForAllMenuBarLayouts,
          maximumWaitForCondition: maximumWaitForStaleLayout,
          condition: { isLayoutStale(for: $0) },
          using: skyLightFramework
        )

        try Task.checkCancellation()

        return menuBarLayouts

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
        maximumWaitForStaleLayout = .zero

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
    return MenuBarAgentLayoutInspector.widthCounts(
      from: ownStatusItems.compactMap { $0.button?.window?.frame.width }
    )
  }

  private func applyStatusItemLayout(_ statusItemLayout: StatusItemLayout) -> Bool {
    // Write positions before creating the spacer status items as MenuBarAgent places each new item using the saved
    // position for its autosave name.
    switch setSpacerStatusItemPositions(count: statusItemLayout.statusItemWidths.spacers.count) {
    case .unchanged, .updated:
      break

    case .missingReferencePosition:
      onMissingBoundaryStatusItemPosition()
      return false

    case .failed:
      Log.error("Failed to place spacer status items (unable to write MenuBarAgent positions).")

      // Clear the spacers and stay in hiding mode (leaving Live Activity item suppression active) so the next trigger
      // can recover if MenuBarAgent's preferences become writable again.
      removeSpacerStatusItems()

      self.appliedStatusItemLayout = nil

      boundaryStatusItem.length = NSStatusItem.variableLength

      return false
    }

    reconcileSpacerStatusItems(widths: statusItemLayout.statusItemWidths.spacers)

    self.appliedStatusItemLayout = statusItemLayout

    for (statusItem, width) in zip(ownStatusItems, statusItemLayout.statusItemWidths.rightToLeft) {
      setWindowWidth(of: statusItem, to: CGFloat(width))
    }

    return true
  }

  private func setSpacerStatusItemPositions(count: Int) -> MenuBarAgentPositionStore.PositionUpdateResult {
    return MenuBarAgentPositionStore.setPositions(
      ofStatusItemsWithAutosaveNamePrefix: Self.spacerStatusItemAutosaveNamePrefix,
      suffixes: (0..<count).map(Self.spacerStatusItemAutosaveNameSuffix(index:)),
      leftOfStatusItemWithAutosaveName: boundaryStatusItem.autosaveName,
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

  private func reconcileSpacerStatusItems(widths: [Int]) {
    removeExcessSpacerStatusItems(keeping: widths.count)

    while spacerStatusItems.count < widths.count {
      let index = spacerStatusItems.count

      let spacerStatusItem = NSStatusBar.system.statusItem(withLength: CGFloat(widths[index]))
      spacerStatusItem.autosaveName = Self.spacerStatusItemAutosaveName(index: index)
      spacerStatusItem.behavior = .terminationOnRemoval
      spacerStatusItem.button?.isEnabled = false

      spacerStatusItems.append(spacerStatusItem)
    }
  }

  private func removeSpacerStatusItems() {
    removeExcessSpacerStatusItems(keeping: 0)
  }

  private func removeExcessSpacerStatusItems(keeping count: Int) {
    // Remove leftmost (dropped/blocking) spacers before rightmost (fitting) ones so a blocking spacer can't briefly
    // shift into the overflow area and cause the `«` overflow indicator to appear during teardown on non-notched
    // displays.
    while spacerStatusItems.count > count, let spacerStatusItem = spacerStatusItems.popLast() {
      NSStatusBar.system.removeStatusItem(spacerStatusItem)
    }
  }

  private func startLiveActivityItemSuppression(using menuBarClientCoreFramework: MenuBarClientCoreFramework) {
    // Holding an unrestricted `MBAssessmentModeAssertion` suppresses Live Activity items such as "System & App
    // Protection Override" on every display, including notched displays where spacers cannot hide them. The AV Controls
    // Live Activity (camera/mic/screen recording) item stays visible during an assertion, so right-of-notch Live
    // Activity item reservation is still needed.
    self.liveActivityItemSuppression = .activating(
      Task { [weak self] in
        do {
          let assertion = try await menuBarClientCoreFramework.activateUnrestrictedAssessmentMode()

          guard let self, !Task.isCancelled else {
            assertion.invalidate()
            return
          }

          self.liveActivityItemSuppression = .active(assertion)

        } catch {
          guard let self, !Task.isCancelled else {
            return
          }

          Log.error("Failed to suppress Live Activity items: \(error.localizedDescription)")

          self.liveActivityItemSuppression = .failed(error.localizedDescription)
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
private final class MenuBarItemVisibilityController: AgentController {
  enum Error: Swift.Error, LocalizedError {
    case rightToLeftLayoutUnsupported

    var errorDescription: String? {
      switch self {
      case .rightToLeftLayoutUnsupported: "Right-to-left user interface layouts are not supported."
      }
    }
  }

  @MainActor
  private final class ActiveState {
    let boundaryStatusItem: NSStatusItem
    let observationTasks: [Task<Void, Never>]
    var hidingSession: MenuBarItemHidingSession?

    private var overflowMonitor: MenuBarAgentOverflowMonitor?

    init(
      overflowMonitor: consuming MenuBarAgentOverflowMonitor,
      boundaryStatusItem: NSStatusItem,
      observationTasks: [Task<Void, Never>]
    ) {
      self.overflowMonitor = consume overflowMonitor
      self.boundaryStatusItem = boundaryStatusItem
      self.observationTasks = observationTasks
    }

    func endHidingSession() {
      self.hidingSession.take()?.invalidate()
    }

    func invalidate() {
      for task in observationTasks {
        task.cancel()
      }

      self.overflowMonitor.take()?.invalidate()
      endHidingSession()
      NSStatusBar.system.removeStatusItem(boundaryStatusItem)
    }
  }

  private static let boundaryStatusItemAutosaveName = "Boundary"

  private let skyLightFramework: SkyLightFramework
  private let menuBarClientCoreFramework: MenuBarClientCoreFramework?
  private var activeState: ActiveState?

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
      (DistributedNotificationCenter.default(), DistributedNotificationCenter.screenIsUnlockedNotification)
    ]
    let observationTasks =
      [
        Task { [weak self, events = overflowMonitor.events] in
          for await _ in events {
            guard let self else {
              break
            }

            activeState?.hidingSession?.scheduleLayoutUpdateIfStale()
          }
        },
        Task { [weak self] in
          for await _ in positionStoreChanges {
            guard let self else {
              break
            }

            activeState?.hidingSession?.handlePositionStoreChange()
          }
        },
        NotificationCenter.default.observe(
          NSApplication.didChangeScreenParametersNotification,
          for: self
        ) { menuBarItemVisibilityController in
          menuBarItemVisibilityController.activeState?.hidingSession?.scheduleLayoutUpdateAfterDisplayReset()
        },
        // Private AppKit notification posted when the active display changes (e.g. focus moves to another display).
        // Only trigger a conditional update so switching displays does not rebuild spacers unless the applied widths no
        // longer hide menu bar items.
        NSWorkspace.shared.notificationCenter.observe(
          NSWorkspace.activeDisplayDidChangeNotification,
          for: self
        ) { menuBarItemVisibilityController in
          menuBarItemVisibilityController.activeState?.hidingSession?.scheduleLayoutUpdateIfStale()
        }
      ]
      + wakeNotifications.map { notificationCenter, notificationName in
        notificationCenter.observe(notificationName, for: self) { menuBarItemVisibilityController in
          menuBarItemVisibilityController.activeState?.hidingSession?.scheduleLayoutUpdateAfterDisplayReset()
        }
      }

    self.activeState = ActiveState(
      overflowMonitor: overflowMonitor,
      boundaryStatusItem: boundaryStatusItem,
      observationTasks: observationTasks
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
    guard let activeState else {
      return
    }

    activeState.endHidingSession()

    activeState.boundaryStatusItem.length = NSStatusItem.variableLength
    activeState.boundaryStatusItem.button?.title = "􂉏"
    activeState.boundaryStatusItem.button?.isEnabled = true
  }

  @objc func hideMenuBarItems() {
    guard let activeState, activeState.hidingSession == nil else {
      return
    }

    activeState.boundaryStatusItem.button?.title = ""
    activeState.boundaryStatusItem.button?.isEnabled = false
    activeState.hidingSession = MenuBarItemHidingSession(
      boundaryStatusItem: activeState.boundaryStatusItem,
      skyLightFramework: skyLightFramework,
      menuBarClientCoreFramework: menuBarClientCoreFramework,
      onMissingBoundaryStatusItemPosition: { [weak self] in
        self?.showMenuBarItemsForMissingBoundaryStatusItemPosition()
      }
    )
  }

  func handleCommand(_ command: ToggleAgentCommand) {
    switch command {
    case .toggle: toggleMenuBarItemVisibility()
    }
  }

  func invalidate() {
    // Tear down synchronously on termination as anything still retaining the controller would defer `deinit` and orphan
    // the `log stream` child process.
    self.activeState.take()?.invalidate()
  }

  func diagnosticLines() -> [String] {
    guard let activeState else {
      return []
    }

    let hidingSession = activeState.hidingSession
    let ownStatusItems = hidingSession?.ownStatusItems ?? [activeState.boundaryStatusItem]
    let positions = MenuBarAgentPositionStore.positions(
      ofStatusItemsWithAutosaveNames: ownStatusItems.compactMap(\.autosaveName)
    )
    let liveActivityItemSuppressionDescription =
      menuBarClientCoreFramework == nil
      ? "disabled"
      : (hidingSession?.liveActivityItemSuppression?.diagnosticDescription ?? "inactive")
    let appliedStatusItemLayout = hidingSession?.appliedStatusItemLayout
    let targetWidths = appliedStatusItemLayout?.statusItemWidths.rightToLeft ?? []

    var lines = [
      "Screens have separate spaces: \(NSScreen.screensHaveSeparateSpaces)",
      "Hiding menu bar items: \(hidingSession != nil)",
      "Live Activity item suppression: \(liveActivityItemSuppressionDescription)",
      "Status items:"
    ]

    for (index, statusItem) in ownStatusItems.enumerated() {
      let autosaveNameDescription = statusItem.autosaveName ?? "<none>"
      let windowWidth = statusItem.button?.window?.frame.width
      let windowWidthDescription = windowWidth?.description ?? "<unavailable>"
      let targetWidth = targetWidths.indices.contains(index) ? targetWidths[index] : nil

      let widthDetails: String

      if let targetWidth,
        windowWidth.map({ abs($0 - CGFloat(targetWidth)) >= MenuBarItemHidingSession.widthMatchTolerance }) ?? true
      {
        widthDetails = "target \(targetWidth), length \(statusItem.length)"
      } else {
        widthDetails = "length \(statusItem.length)"
      }

      let positionDescription = statusItem.autosaveName.flatMap { positions[$0]?.description } ?? "<unavailable>"
      let visibilitySuffix = statusItem.isVisible ? "" : ", not visible"

      lines.append(
        "  \(autosaveNameDescription): window width \(windowWidthDescription) (\(widthDetails)), position \(positionDescription)\(visibilitySuffix)"
      )
    }

    if let appliedStatusItemLayout {
      lines.append("Layout at last update (in order of priority):")
      lines.append(contentsOf: appliedStatusItemLayout.diagnosticLines.map { "  \($0)" })
    } else {
      lines.append("Layout at last update: <none>")
    }

    return lines
  }

  private func toggleMenuBarItemVisibility() {
    guard let activeState else {
      return
    }

    if activeState.hidingSession != nil {
      showMenuBarItems()
    } else {
      hideMenuBarItems()
    }
  }

  private func showMenuBarItemsForMissingBoundaryStatusItemPosition() {
    Log.error(
      "MenuBarAgent has no saved position for the boundary status item. Showing menu bar items to allow repositioning."
    )
    showMenuBarItems()
  }
}

@main
enum HideMenuBarItems {
  static func main() {
    Agent.run(subsystem: Configuration.subsystem, activationPolicy: .accessory) {
      AXUIElement.setGlobalMessagingTimeout(seconds: 0.5)
      return try MenuBarItemVisibilityController(
        shouldSuppressLiveActivityItems: Configuration.shouldSuppressLiveActivityItems
      )
    }
  }
}
