// Shared: Accessibility Agent Comparable FileWatcher Log NotificationCenter NSScreen Permission PrivateFramework
// Shared: ProcessLineStream RunningProcess SkyLightFramework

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
    maximumWaitForAllMenuBarLayouts: Duration = .zero,
    maximumWaitForCondition: Duration = .zero,
    condition: ([MenuBarLayout]) -> Bool = { _ in true },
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

private enum MenuBarOwnerLayoutInspector {
  @MainActor
  static func appMenusMaxX(on screen: NSScreen) async -> CGFloat? {
    guard let menuBarOwner = NSWorkspace.shared.menuBarOwningApplication else {
      return nil
    }

    return await appMenusMaxX(for: menuBarOwner.processIdentifier, screenFrame: screen.frame)
  }

  @concurrent
  private static func appMenusMaxX(for processIdentifier: pid_t, screenFrame: CGRect) async -> CGFloat? {
    let applicationElement = AXUIElement.element(for: processIdentifier)

    guard
      let menuBar = try? applicationElement.value(for: .menuBar, as: AXUIElement.self),
      let menuBarMenus = try? menuBar.children(),
      menuBarMenus.count >= 2,
      let appleMenuFrame = try? menuBarMenus[0].frame(),
      let lastMenuFrame = try? menuBarMenus.last?.frame()
    else {
      return nil
    }

    // Anchor on the Apple menu's x-offset rather than y-coordinates as macOS can report stacked displays' menu bar
    // y-values relative to the topmost display.
    let appleMenuOffset = appleMenuFrame.minX - screenFrame.minX

    guard
      appleMenuFrame.width > 0,
      appleMenuOffset >= -1,
      appleMenuOffset <= appleMenuFrame.width,
      lastMenuFrame.maxX > appleMenuFrame.maxX,
      lastMenuFrame.maxX < screenFrame.maxX
    else {
      return nil
    }

    return lastMenuFrame.maxX - screenFrame.minX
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
// An overflowing status item does not always show the `«` overflow indicator, so its absence does not prove the
// blocking status item was dropped. On displays without a notch:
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
// closer to the app menus: if they reach it, a fitting status item fails test 1, passes test 2, and shows the `«`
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
    let isPrioritized: Bool
    var visibleStatusItemsShiftTolerance: Int

    // MenuBarAgent ignores status items wider than half the display width. Stay clear of the `halfWidth` boundary:
    // cap effective widths at `halfWidth - 1`, and require at least `halfWidth + 2` for widths meant to be ignored.
    var halfWidth: Int { width / 2 }
    var maximumEffectiveWidth: Int { halfWidth - 1 }
    var minimumIgnoredWidth: Int { halfWidth + 2 }
    // Rightward shifts past this x-coordinate widen the overflow area enough for the blocking status item to overflow
    // instead of being dropped; leftward shifts narrow it, so the blocking status item remains dropped.
    var maximumVisibleStatusItemsMinX: Int { visibleStatusItemsMinX + visibleStatusItemsShiftTolerance }

    init(
      width: CGFloat,
      visibleStatusItemsMinX: CGFloat,
      reservedLiveActivityItemsSpan: CGFloat,
      notchXRange: ClosedRange<Int>?,
      isPrioritized: Bool
    ) {
      self.width = Int(width)
      self.visibleStatusItemsMinX = Self.roundedVisibleStatusItemsMinX(visibleStatusItemsMinX)
      self.reservedLiveActivityItemsSpan = Int(reservedLiveActivityItemsSpan.rounded(.up))
      self.notchXRange = notchXRange
      self.isPrioritized = isPrioritized
      self.visibleStatusItemsShiftTolerance = StatusItemWidthSolver.defaultVisibleStatusItemsShiftTolerance
    }

    func covers(visibleStatusItemsMinX: CGFloat) -> Bool {
      return Self.roundedVisibleStatusItemsMinX(visibleStatusItemsMinX) <= maximumVisibleStatusItemsMinX
    }

    private static func roundedVisibleStatusItemsMinX(_ visibleStatusItemsMinX: CGFloat) -> Int {
      return Int(visibleStatusItemsMinX.rounded(.down))
    }
  }

  // Ordered from worst to best for synthesized `Comparable` conformance.
  enum DisplayOutcome: Sendable, Comparable {
    case unsatisfied
    case satisfiedForAppMenusUpTo(maxX: Int)
    case satisfiedForAllAppMenus
  }

  struct DisplaySolution: Sendable {
    // The constraints actually solved, which may use a lower shift tolerance than requested.
    let constraints: DisplayConstraints
    let outcome: DisplayOutcome
  }

  struct Solution: Sendable {
    let statusItemWidths: StatusItemWidths
    let displaySolutions: [DisplaySolution]
  }

  private struct DisplayState {
    var placedStatusItemsMinX: Int
    var appMenusMaxXTarget: Int?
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
  // app menus (risking showing the `«` overflow indicator). Larger shifts can briefly flash until recalculated;
  // fallbacks trade margin for wider app menus.
  private static let defaultVisibleStatusItemsShiftTolerance = 60
  private static let fallbackVisibleStatusItemsShiftTolerances = [40, 10, 0]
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

  @concurrent
  static func solve(
    for allDisplayConstraints: [DisplayConstraints],
    prioritizedAppMenusMaxX: CGFloat?
  ) async -> Solution? {
    guard var solution = solve(for: allDisplayConstraints) else {
      return nil
    }

    guard
      let prioritizedIndex = allDisplayConstraints.firstIndex(where: \.isPrioritized),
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
    guard solution.displaySolutions[prioritizedIndex].outcome < requiredOutcome else {
      return solution
    }

    let currentVisibleStatusItemsShiftTolerance =
      allDisplayConstraints[prioritizedIndex].visibleStatusItemsShiftTolerance

    for fallbackVisibleStatusItemsShiftTolerance in fallbackVisibleStatusItemsShiftTolerances
    where fallbackVisibleStatusItemsShiftTolerance < currentVisibleStatusItemsShiftTolerance {
      guard !Task.isCancelled else {
        return nil
      }

      var fallbackDisplayConstraints = allDisplayConstraints
      fallbackDisplayConstraints[prioritizedIndex].visibleStatusItemsShiftTolerance =
        fallbackVisibleStatusItemsShiftTolerance

      guard let candidateSolution = solve(for: fallbackDisplayConstraints) else {
        continue
      }

      let candidateOutcome = candidateSolution.displaySolutions[prioritizedIndex].outcome

      if candidateOutcome > solution.displaySolutions[prioritizedIndex].outcome {
        solution = candidateSolution

        if candidateOutcome >= requiredOutcome {
          break
        }
      }
    }

    return solution
  }

  private static func solve(for allDisplayConstraints: [DisplayConstraints]) -> Solution? {
    guard !allDisplayConstraints.isEmpty else {
      return nil
    }

    let prioritizedIndices = allDisplayConstraints.indices.filter { allDisplayConstraints[$0].isPrioritized }
    let otherIndices = allDisplayConstraints.indices.filter { !allDisplayConstraints[$0].isPrioritized }

    for requiredIndices in candidateSubsets(prioritized: prioritizedIndices, others: otherIndices) {
      var appMenusMaxXTargets = Dictionary(
        uniqueKeysWithValues: requiredIndices.map { ($0, overflowAreaMinX + safetyMargin) }
      )

      guard widths(for: allDisplayConstraints, appMenusMaxXTargets: appMenusMaxXTargets) != nil else {
        continue
      }

      let nonNotchedRequiredIndices = requiredIndices.filter { allDisplayConstraints[$0].notchXRange == nil }

      if !nonNotchedRequiredIndices.isEmpty {
        let commonTarget = highestAppMenusMaxXTarget(
          for: allDisplayConstraints,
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
            for: allDisplayConstraints,
            baseTargets: appMenusMaxXTargets,
            raising: [prioritizedIndex]
          )
        }
      }

      guard
        let widths = widths(
          for: allDisplayConstraints,
          appMenusMaxXTargets: appMenusMaxXTargets,
          // Status items cost backing-store memory in proportion to their width, so minimize total width.
          shouldMinimizeTotalWidth: true
        ),
        let boundaryStatusItemWidth = widths.first
      else {
        continue
      }

      // Widths are ordered right to left, so the first width applies to the rightmost (boundary) status item.
      return Solution(
        statusItemWidths: StatusItemWidths(boundary: boundaryStatusItemWidth, spacers: Array(widths.dropFirst())),
        displaySolutions: allDisplayConstraints.indices.map { index in
          let displayConstraints = allDisplayConstraints[index]
          let outcome: DisplayOutcome =
            requiredIndices.contains(index) ? displayOutcome(of: widths, for: displayConstraints) : .unsatisfied

          return DisplaySolution(constraints: displayConstraints, outcome: outcome)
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
    for allDisplayConstraints: [DisplayConstraints],
    baseTargets: [Int: Int],
    raising indices: [Int]
  ) -> Int {
    var lowerBound = indices.compactMap { baseTargets[$0] }.min() ?? overflowAreaMinX
    var upperBound = (indices.map { allDisplayConstraints[$0].visibleStatusItemsMinX }.max() ?? lowerBound) + 1

    while upperBound - lowerBound > 1 {
      let candidateTarget = (lowerBound + upperBound) / 2
      var candidateTargets = baseTargets

      for index in indices {
        candidateTargets[index] = candidateTarget
      }

      if widths(for: allDisplayConstraints, appMenusMaxXTargets: candidateTargets) != nil {
        lowerBound = candidateTarget
      } else {
        upperBound = candidateTarget
      }
    }

    return lowerBound
  }

  private static func widths(
    for allDisplayConstraints: [DisplayConstraints],
    appMenusMaxXTargets: [Int: Int],
    shouldMinimizeTotalWidth: Bool = false
  ) -> [Int]? {
    var chosenWidths: [Int] = []
    var bestCandidate: (widths: [Int], totalWidth: Int)?

    search(
      allDisplayConstraints: allDisplayConstraints,
      displayStates: initialDisplayStates(for: allDisplayConstraints, appMenusMaxXTargets: appMenusMaxXTargets),
      chosenWidths: &chosenWidths,
      chosenTotalWidth: 0,
      bestCandidate: &bestCandidate,
      shouldMinimizeTotalWidth: shouldMinimizeTotalWidth
    )

    return bestCandidate?.widths
  }

  private static func initialDisplayStates(
    for allDisplayConstraints: [DisplayConstraints],
    appMenusMaxXTargets: [Int: Int]
  ) -> [DisplayState] {
    return allDisplayConstraints.indices.map {
      DisplayState(
        placedStatusItemsMinX: allDisplayConstraints[$0].visibleStatusItemsMinX,
        appMenusMaxXTarget: appMenusMaxXTargets[$0]
      )
    }
  }

  private static func search(
    allDisplayConstraints: [DisplayConstraints],
    displayStates: [DisplayState],
    chosenWidths: inout [Int],
    chosenTotalWidth: Int,
    bestCandidate: inout (widths: [Int], totalWidth: Int)?,
    shouldMinimizeTotalWidth: Bool
  ) {
    if let bestCandidate, !shouldMinimizeTotalWidth || chosenTotalWidth >= bestCandidate.totalWidth {
      return
    }

    guard displayStates.contains(where: { $0.appMenusMaxXTarget != nil }) else {
      let candidateWidths = appendingCoverageSpacers(to: chosenWidths, for: allDisplayConstraints)
      let candidateTotalWidth = candidateWidths.reduce(0, +)

      if bestCandidate.map({ candidateTotalWidth < $0.totalWidth }) ?? true {
        bestCandidate = (widths: candidateWidths, totalWidth: candidateTotalWidth)
      }

      return
    }

    // Cap search depth to bound exponential branching while allowing one status item per display plus two fitting
    // status items.
    guard chosenWidths.count < allDisplayConstraints.count + 2 else {
      return
    }

    // A width wider than every unresolved display's maximum effective width would be ignored on all of them.
    let maximumEffectiveWidth =
      zip(allDisplayConstraints, displayStates)
      .filter { _, displayState in displayState.appMenusMaxXTarget != nil }
      .map { displayConstraints, _ in displayConstraints.maximumEffectiveWidth }
      .max() ?? 0

    var allowedWidths = RangeSet(minimumStatusItemWidth..<(max(minimumStatusItemWidth, maximumEffectiveWidth) + 1))

    for (displayConstraints, displayState) in zip(allDisplayConstraints, displayStates) {
      if let appMenusMaxXTarget = displayState.appMenusMaxXTarget {
        allowedWidths.formIntersection(
          allowedWidthRanges(
            for: displayConstraints,
            displayState: displayState,
            appMenusMaxXTarget: appMenusMaxXTarget
          )
        )
      }
    }

    let candidateWidths = allowedWidths.ranges.flatMap { [$0.upperBound - 1, $0.lowerBound] }

    for width in Set(candidateWidths).sorted(by: >) {
      chosenWidths.append(width)

      search(
        allDisplayConstraints: allDisplayConstraints,
        displayStates: zip(displayStates, allDisplayConstraints).map { advance($0, for: $1, by: width) },
        chosenWidths: &chosenWidths,
        chosenTotalWidth: chosenTotalWidth + width,
        bestCandidate: &bestCandidate,
        shouldMinimizeTotalWidth: shouldMinimizeTotalWidth
      )

      chosenWidths.removeLast()
    }
  }

  private static func allowedWidthRanges(
    for displayConstraints: DisplayConstraints,
    displayState: DisplayState,
    appMenusMaxXTarget: Int
  ) -> RangeSet<Int> {
    let visibleStatusItemsShiftTolerance = displayConstraints.visibleStatusItemsShiftTolerance
    var allowedRanges = RangeSet(displayConstraints.minimumIgnoredWidth..<Int.max)

    // Each condition must hold wherever the visible status items' left edge is within the shift tolerance.
    let maximumFittingWidth: Int
    let minimumDroppedWidth: Int

    if let notchXRange = displayConstraints.notchXRange {
      maximumFittingWidth = min(
        displayConstraints.maximumEffectiveWidth,
        displayState.placedStatusItemsMinX - visibleStatusItemsShiftTolerance
          - minimumFittingStatusItemMinX(for: displayConstraints)
      )
      minimumDroppedWidth = max(
        minimumRightOfNotchDroppedWidth(
          placedStatusItemsMinX: displayState.placedStatusItemsMinX,
          visibleStatusItemsShiftTolerance: visibleStatusItemsShiftTolerance,
          notchXRange: notchXRange
        ),
        minimumLeftOfNotchDroppedWidth(notchXRange: notchXRange)
      )
    } else {
      maximumFittingWidth = min(
        displayConstraints.maximumEffectiveWidth,
        displayState.placedStatusItemsMinX - visibleStatusItemsShiftTolerance - appMenusMaxXTarget
      )
      minimumDroppedWidth =
        displayState.placedStatusItemsMinX + visibleStatusItemsShiftTolerance - overflowAreaMinX + safetyMargin + 1
    }

    if maximumFittingWidth >= minimumStatusItemWidth {
      allowedRanges.insert(contentsOf: minimumStatusItemWidth..<(maximumFittingWidth + 1))
    }

    if minimumDroppedWidth <= displayConstraints.maximumEffectiveWidth {
      allowedRanges.insert(contentsOf: minimumDroppedWidth..<(displayConstraints.maximumEffectiveWidth + 1))
    }

    return allowedRanges
  }

  private static func advance(
    _ displayState: DisplayState,
    for displayConstraints: DisplayConstraints,
    by width: Int
  ) -> DisplayState {
    guard displayState.appMenusMaxXTarget != nil, width < displayConstraints.halfWidth else {
      return displayState
    }

    return displayState.placedStatusItemsMinX - width >= minimumFittingStatusItemMinX(for: displayConstraints)
      ? DisplayState(
        placedStatusItemsMinX: displayState.placedStatusItemsMinX - width,
        appMenusMaxXTarget: displayState.appMenusMaxXTarget
      )
      : DisplayState(placedStatusItemsMinX: displayState.placedStatusItemsMinX, appMenusMaxXTarget: nil)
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
    let requiredWidthSum: Int

    // Total effective status item width must cover the entire placeable region (to the right of the notch on notched
    // displays, or to the right of `overflowAreaMinX` otherwise).
    if let notchXRange = displayConstraints.notchXRange {
      requiredWidthSum = max(0, displayConstraints.width - notchXRange.upperBound + 1)
    } else {
      requiredWidthSum = max(0, displayConstraints.width - overflowAreaMinX)
    }

    let effectiveWidthSum = widths.filter { $0 < displayConstraints.halfWidth }.reduce(0, +)

    return requiredWidthSum - effectiveWidthSum
  }

  private static func displayOutcome(of widths: [Int], for displayConstraints: DisplayConstraints) -> DisplayOutcome {
    var placedStatusItemsMinX = displayConstraints.visibleStatusItemsMinX

    for width in widths where width < displayConstraints.halfWidth {
      if placedStatusItemsMinX - width >= minimumFittingStatusItemMinX(for: displayConstraints) {
        placedStatusItemsMinX -= width
        continue
      }

      if let notchXRange = displayConstraints.notchXRange {
        return width >= minimumLeftOfNotchDroppedWidth(notchXRange: notchXRange)
          ? .satisfiedForAllAppMenus
          : .unsatisfied
      }

      return .satisfiedForAppMenusUpTo(
        maxX: max(0, placedStatusItemsMinX - displayConstraints.visibleStatusItemsShiftTolerance)
      )
    }

    return .unsatisfied
  }

  private static func minimumFittingStatusItemMinX(for displayConstraints: DisplayConstraints) -> Int {
    if let notchXRange = displayConstraints.notchXRange {
      let liveActivityItemsClearance =
        displayConstraints.reservedLiveActivityItemsSpan > 0
        ? displayConstraints.reservedLiveActivityItemsSpan + liveActivityItemsOverflowSlotExtraClearance
        : 0
      return max(
        notchXRange.upperBound + rightOfNotchClearance + liveActivityItemsClearance,
        overflowAreaMinX
      ) + safetyMargin
    }

    return overflowAreaMinX + safetyMargin
  }

  private static func minimumRightOfNotchDroppedWidth(
    placedStatusItemsMinX: Int,
    visibleStatusItemsShiftTolerance: Int,
    notchXRange: ClosedRange<Int>
  ) -> Int {
    // Assume the full right-of-notch width is available by excluding `rightOfNotchClearance` and
    // `reservedLiveActivityItemsSpan`. This conservatively forces the status item to drop and keeps it valid if Live
    // Activity items disappear.
    return placedStatusItemsMinX + visibleStatusItemsShiftTolerance - notchXRange.upperBound + safetyMargin + 1
  }

  private static func minimumLeftOfNotchDroppedWidth(notchXRange: ClosedRange<Int>) -> Int {
    return notchXRange.lowerBound - overflowAreaMinX + safetyMargin + 1
  }
}

@MainActor
private final class MenuBarItemVisibilityController: AgentController {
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
      let displayIdentifier: DisplayIdentifier
      let name: String
      let solution: StatusItemWidthSolver.DisplaySolution
    }

    let statusItemWidths: StatusItemWidths
    let displays: [Display]

    var diagnosticLines: [String] {
      displays.map { display in
        let constraints = display.solution.constraints
        let outcomeDescription: String

        switch display.solution.outcome {
        case .satisfiedForAllAppMenus: outcomeDescription = "satisfied for all app menus"
        case .satisfiedForAppMenusUpTo(let maxX): outcomeDescription = "satisfied for app menus up to x=\(maxX)"
        case .unsatisfied: outcomeDescription = "unsatisfied"
        }

        let priorityMarker = constraints.isPrioritized ? " (prioritized)" : ""
        let liveActivityItemsDescription =
          constraints.reservedLiveActivityItemsSpan > 0
          ? " (reserving \(constraints.reservedLiveActivityItemsSpan)pt for Live Activity items)"
          : ""
        let validityDescription =
          display.solution.outcome != .unsatisfied
          ? ", valid through x=\(constraints.maximumVisibleStatusItemsMinX)"
          : ""

        return
          "\(display.name)\(priorityMarker): visible status items start at x=\(constraints.visibleStatusItemsMinX)\(liveActivityItemsDescription)\(validityDescription), \(outcomeDescription)"
      }
    }

    // Checks both reported overflow and visible-status-item position: a blocking status item can overflow without
    // showing the `«` overflow indicator, and Live Activity items cannot reliably detect that because they may appear
    // later (e.g. when screen recording starts). Displays missing from this layout (such as one whose menu bar window
    // appeared after the display-reset deadline) are treated as stale.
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

  @MainActor
  private final class HidingSession {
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

    private(set) var spacerStatusItems: [NSStatusItem] = []
    var liveActivityItemSuppression: LiveActivityItemSuppression?
    var appliedStatusItemLayout: StatusItemLayout?

    private var pendingLayoutUpdate: (task: Task<Void, Never>, request: LayoutUpdateRequest)?

    isolated deinit {
      invalidate()
    }

    func scheduleLayoutUpdate(
      for request: LayoutUpdateRequest,
      operation: @escaping @MainActor (LayoutUpdateRequest) async -> Void
    ) {
      // Preserve the stricter delay, menu-bar-layout wait, and unconditional requirement of any superseded update so a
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

    func updatePendingLayoutUpdateRequest(_ request: LayoutUpdateRequest) {
      guard !Task.isCancelled else {
        return
      }

      self.pendingLayoutUpdate?.request = request
    }

    func reconcileSpacerStatusItems(widths: [Int]) {
      removeExcessSpacerStatusItems(keeping: widths.count)

      while spacerStatusItems.count < widths.count {
        let index = spacerStatusItems.count

        let spacerStatusItem = NSStatusBar.system.statusItem(withLength: CGFloat(widths[index]))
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

      switch liveActivityItemSuppression.take() {
      case .activating(let task): task.cancel()
      case .active(let assertion): assertion.invalidate()
      case .failed, nil: break
      }

      removeSpacerStatusItems()

      self.appliedStatusItemLayout = nil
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
    enum Policy {
      case unconditional
      // An unconditional update that absorbed a conditional one. It solves without waiting for the accessibility tree to
      // reflect whatever triggered the conditional update, so it must verify afterwards that the layout is not stale.
      case unconditionalWithVerification(maximumWait: Duration)
      case ifStale(maximumWait: Duration)

      var shouldRequireStaleLayout: Bool {
        switch self {
        case .unconditional, .unconditionalWithVerification: false
        case .ifStale: true
        }
      }

      var maximumWaitForStaleLayout: Duration {
        switch self {
        case .unconditional, .unconditionalWithVerification: .zero
        case .ifStale(let maximumWait): maximumWait
        }
      }

      func combined(with other: Self) -> Self {
        switch (self, other) {
        case (.unconditional, .unconditional):
          return .unconditional

        case (.unconditional, .ifStale(let maximumWait)),
          (.ifStale(let maximumWait), .unconditional),
          (.unconditional, .unconditionalWithVerification(let maximumWait)),
          (.unconditionalWithVerification(let maximumWait), .unconditional):
          return .unconditionalWithVerification(maximumWait: maximumWait)

        case (
          .unconditionalWithVerification(let firstMaximumWait),
          .unconditionalWithVerification(let secondMaximumWait)
        ),
          (.unconditionalWithVerification(let firstMaximumWait), .ifStale(let secondMaximumWait)),
          (.ifStale(let firstMaximumWait), .unconditionalWithVerification(let secondMaximumWait)):
          return .unconditionalWithVerification(maximumWait: max(firstMaximumWait, secondMaximumWait))

        case (.ifStale(let firstMaximumWait), .ifStale(let secondMaximumWait)):
          return .ifStale(maximumWait: max(firstMaximumWait, secondMaximumWait))
        }
      }
    }

    let measureAt: ContinuousClock.Instant
    let maximumWaitForAllMenuBarLayouts: Duration
    let policy: Policy

    func merged(with other: Self) -> Self {
      return LayoutUpdateRequest(
        measureAt: max(measureAt, other.measureAt),
        maximumWaitForAllMenuBarLayouts: max(maximumWaitForAllMenuBarLayouts, other.maximumWaitForAllMenuBarLayouts),
        policy: policy.combined(with: other.policy)
      )
    }

    // MenuBarAgent does not log another `overflow.indicatorShown` event for overflow that persists, so a follow-up
    // verification request is needed to correct widths solved from a layout that was still changing.
    func verificationRequest(measuringAt measureAt: ContinuousClock.Instant, didChangeWidths: Bool) -> Self? {
      let maximumWait: Duration

      switch policy {
      case .unconditional:
        return nil

      case .unconditionalWithVerification(let maximumWaitForStaleLayout):
        maximumWait = maximumWaitForStaleLayout

      case .ifStale:
        // Unchanged widths mean that solving again can't help.
        guard didChangeWidths else {
          return nil
        }

        maximumWait = .zero
      }

      return LayoutUpdateRequest(
        measureAt: measureAt,
        maximumWaitForAllMenuBarLayouts: .zero,
        policy: .ifStale(maximumWait: maximumWait)
      )
    }
  }

  @MainActor
  private final class ActiveState {
    let boundaryStatusItem: NSStatusItem
    let observationTasks: [Task<Void, Never>]
    var hidingSession: HidingSession?

    var ownStatusItems: [NSStatusItem] { [boundaryStatusItem] + (hidingSession?.spacerStatusItems ?? []) }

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
  private static let spacerStatusItemAutosaveNamePrefix = "Spacer-"
  private static let maximumPositionIncrement = 0.01
  private static let widthMatchTolerance: CGFloat = 0.5
  private static let displayResetMeasurementDelay: Duration = .milliseconds(500)
  private static let positionRepairMeasurementDelay: Duration = .milliseconds(200)
  private static let postApplyVerificationDelay: Duration = .milliseconds(200)
  private static let maximumPostApplyVerificationCount = 2
  private static let staleLayoutMeasurementDelay: Duration = .milliseconds(50)
  private static let maximumWaitForAllMenuBarLayouts: Duration = .milliseconds(500)
  private static let maximumWaitForStaleLayout: Duration = .milliseconds(300)
  private static let layoutSettleRetryDelays: [Duration] = [.seconds(2), .seconds(5)]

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

            scheduleLayoutUpdateIfStale()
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
        NotificationCenter.default.observe(
          NSApplication.didChangeScreenParametersNotification,
          for: self
        ) { menuBarItemVisibilityController in
          menuBarItemVisibilityController.scheduleLayoutUpdateAfterDisplayReset()
        },
        // Private AppKit notification posted when the active display changes (e.g. focus moves to another display).
        // Only trigger a conditional update so switching displays does not rebuild spacers unless the applied widths no
        // longer hide menu bar items.
        NSWorkspace.shared.notificationCenter.observe(
          NSWorkspace.activeDisplayDidChangeNotification,
          for: self
        ) { menuBarItemVisibilityController in
          menuBarItemVisibilityController.scheduleLayoutUpdateIfStale()
        }
      ]
      + wakeNotifications.map { notificationCenter, notificationName in
        notificationCenter.observe(notificationName, for: self) { menuBarItemVisibilityController in
          menuBarItemVisibilityController.scheduleLayoutUpdateAfterDisplayReset()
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

    let hidingSession = HidingSession()

    activeState.boundaryStatusItem.button?.title = ""
    activeState.boundaryStatusItem.button?.isEnabled = false
    activeState.hidingSession = hidingSession

    startLiveActivityItemSuppression(for: hidingSession)
    // Measure immediately to avoid waiting ~0.5–0.8 s for suppressed Live Activity items to animate out. A temporarily
    // overestimated reservation on a notched display can reduce app-menu clearance on other displays; if a boundary or
    // spacer status item overflows, the overflow monitor triggers a fresh measurement.
    scheduleLayoutUpdate()
  }

  func handleCommand(_ command: ToggleAgentCommand) {
    switch command {
    case .toggle: toggleMenuBarItemVisibility()
    }
  }

  func invalidate() {
    // Tear down synchronously on termination as an in-flight layout update can retain the controller past `= nil` and
    // defer `deinit`, which would orphan the `log stream` child process.
    self.activeState.take()?.invalidate()
  }

  func diagnosticLines() -> [String] {
    guard let activeState else {
      return []
    }

    let ownStatusItems = activeState.ownStatusItems
    let positions = MenuBarAgentPositionStore.positions(
      ofStatusItemsWithAutosaveNames: ownStatusItems.compactMap(\.autosaveName)
    )
    let hidingSession = activeState.hidingSession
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

      if let targetWidth, windowWidth.map({ abs($0 - CGFloat(targetWidth)) >= Self.widthMatchTolerance }) ?? true {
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
      lines.append("Layout at last update:")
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

  private func handlePositionStoreChange() {
    guard let hidingSession = activeState?.hidingSession else {
      return
    }

    guard hidingSession.appliedStatusItemLayout != nil else {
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

  private func scheduleLayoutUpdateIfStale() {
    scheduleLayoutUpdate(
      after: Self.staleLayoutMeasurementDelay,
      policy: .ifStale(maximumWait: Self.maximumWaitForStaleLayout)
    )
  }

  private func scheduleLayoutUpdate(
    after delay: Duration = .zero,
    maximumWaitForAllMenuBarLayouts: Duration = .zero,
    policy: LayoutUpdateRequest.Policy = .unconditional
  ) {
    guard let hidingSession = activeState?.hidingSession else {
      return
    }

    let requestedUpdate = LayoutUpdateRequest(
      measureAt: ContinuousClock.now + delay,
      maximumWaitForAllMenuBarLayouts: maximumWaitForAllMenuBarLayouts,
      policy: policy
    )

    hidingSession.scheduleLayoutUpdate(for: requestedUpdate) { [weak self, weak hidingSession] effectiveRequest in
      guard let hidingSession else {
        return
      }

      await self?.performLayoutUpdate(for: effectiveRequest, in: hidingSession)
    }
  }

  private func performLayoutUpdate(for request: LayoutUpdateRequest, in hidingSession: HidingSession) async {
    var currentRequest = request
    var remainingVerificationCount = Self.maximumPostApplyVerificationCount

    while !Task.isCancelled {
      guard
        let menuBarLayouts = await settledMenuBarLayouts(for: currentRequest, in: hidingSession),
        !menuBarLayouts.isEmpty,
        !currentRequest.policy.shouldRequireStaleLayout || isLayoutStale(for: menuBarLayouts, in: hidingSession)
      else {
        return
      }

      let prioritizedScreen =
        NSScreen.screensHaveSeparateSpaces ? (NSScreen.main ?? NSScreen.screens.first) : NSScreen.screens.first

      let prioritizedAppMenusMaxX: CGFloat?

      if let prioritizedScreen {
        prioritizedAppMenusMaxX = await MenuBarOwnerLayoutInspector.appMenusMaxX(on: prioritizedScreen)
      } else {
        prioritizedAppMenusMaxX = nil
      }

      guard !Task.isCancelled else {
        return
      }

      let allDisplayConstraints = menuBarLayouts.map { menuBarLayout in
        StatusItemWidthSolver.DisplayConstraints(
          width: menuBarLayout.screen.frame.width,
          visibleStatusItemsMinX: menuBarLayout.visibleStatusItemsMinX,
          reservedLiveActivityItemsSpan: menuBarLayout.reservedLiveActivityItemsSpan,
          notchXRange: menuBarLayout.notchXRange,
          isPrioritized: menuBarLayout.screen == prioritizedScreen
        )
      }

      let solution = await StatusItemWidthSolver.solve(
        for: allDisplayConstraints,
        prioritizedAppMenusMaxX: prioritizedAppMenusMaxX
      )

      guard !Task.isCancelled else {
        return
      }

      guard let solution else {
        Log.info("Unable to find status item widths that hide menu bar items on any display.")
        return
      }

      let previousStatusItemWidths = hidingSession.appliedStatusItemLayout?.statusItemWidths
      let statusItemLayout = StatusItemLayout(
        statusItemWidths: solution.statusItemWidths,
        displays: zip(menuBarLayouts, solution.displaySolutions).map { menuBarLayout, displaySolution in
          StatusItemLayout.Display(
            displayIdentifier: menuBarLayout.displayIdentifier,
            name: menuBarLayout.screen.localizedName,
            solution: displaySolution
          )
        }
      )

      guard
        applyStatusItemLayout(statusItemLayout, to: hidingSession),
        remainingVerificationCount > 0,
        let verificationRequest = currentRequest.verificationRequest(
          measuringAt: .now + Self.postApplyVerificationDelay,
          didChangeWidths: statusItemLayout.statusItemWidths != previousStatusItemWidths
        )
      else {
        return
      }

      remainingVerificationCount -= 1
      // Update the stored pending request so any concurrent trigger preserves the post-apply delay and merges against
      // the verification rather than the original request.
      currentRequest = verificationRequest

      hidingSession.updatePendingLayoutUpdateRequest(verificationRequest)
    }
  }

  private func isLayoutStale(
    for menuBarLayouts: [MenuBarAgentLayoutInspector.MenuBarLayout],
    in hidingSession: HidingSession
  ) -> Bool {
    return hidingSession.appliedStatusItemLayout?.isStale(for: menuBarLayouts) ?? true
  }

  private func settledMenuBarLayouts(
    for request: LayoutUpdateRequest,
    in hidingSession: HidingSession
  ) async -> [MenuBarAgentLayoutInspector.MenuBarLayout]? {
    var measureAt = request.measureAt
    var maximumWaitForStaleLayout = request.policy.maximumWaitForStaleLayout
    var remainingRetryDelays = Self.layoutSettleRetryDelays[...]

    while !Task.isCancelled {
      do {
        try await Task.sleep(until: measureAt, clock: .continuous)

        let menuBarLayouts = try await MenuBarAgentLayoutInspector.settledMenuBarLayouts(
          ownStatusItemWidthCounts: ownStatusItemWidthCounts,
          maximumWaitForAllMenuBarLayouts: request.maximumWaitForAllMenuBarLayouts,
          maximumWaitForCondition: maximumWaitForStaleLayout,
          condition: { isLayoutStale(for: $0, in: hidingSession) },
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
    guard let activeState else {
      return [:]
    }

    return MenuBarAgentLayoutInspector.widthCounts(
      from: activeState.ownStatusItems.compactMap { $0.button?.window?.frame.width }
    )
  }

  private func applyStatusItemLayout(_ statusItemLayout: StatusItemLayout, to hidingSession: HidingSession) -> Bool {
    guard let activeState, activeState.hidingSession === hidingSession else {
      return false
    }

    // Write positions before creating the spacer status items as MenuBarAgent places each new item using the saved
    // position for its autosave name.
    switch setSpacerStatusItemPositions(count: statusItemLayout.statusItemWidths.spacers.count) {
    case .unchanged, .updated:
      break

    case .missingReferencePosition:
      showMenuBarItemsForMissingBoundaryStatusItemPosition()
      return false

    case .failed:
      // Stay in hiding mode (leaving Live Activity item suppression active) so the next trigger can recover if
      // MenuBarAgent's preferences become writable again.
      Log.error("Failed to place spacer status items (unable to write MenuBarAgent positions).")

      hidingSession.removeSpacerStatusItems()
      hidingSession.appliedStatusItemLayout = nil

      activeState.boundaryStatusItem.length = NSStatusItem.variableLength

      return false
    }

    hidingSession.reconcileSpacerStatusItems(widths: statusItemLayout.statusItemWidths.spacers)
    hidingSession.appliedStatusItemLayout = statusItemLayout

    for (statusItem, width) in zip(activeState.ownStatusItems, statusItemLayout.statusItemWidths.rightToLeft) {
      setWindowWidth(of: statusItem, to: CGFloat(width))
    }

    return true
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

  private func startLiveActivityItemSuppression(for hidingSession: HidingSession) {
    guard let menuBarClientCoreFramework else {
      return
    }

    // Holding an unrestricted `MBAssessmentModeAssertion` suppresses Live Activity items such as "System & App
    // Protection Override" on every display, including notched displays where spacers cannot hide them. The AV Controls
    // Live Activity (camera/mic/screen recording) item stays visible during an assertion, so right-of-notch Live
    // Activity item reservation is still needed.
    hidingSession.liveActivityItemSuppression = .activating(
      Task { [weak self, weak hidingSession] in
        do {
          let assertion = try await menuBarClientCoreFramework.activateUnrestrictedAssessmentMode()

          guard let hidingSession, self?.activeState?.hidingSession === hidingSession else {
            assertion.invalidate()
            return
          }

          hidingSession.liveActivityItemSuppression = .active(assertion)

        } catch is CancellationError {
          return

        } catch {
          guard let hidingSession, self?.activeState?.hidingSession === hidingSession else {
            return
          }

          Log.error("Failed to suppress Live Activity items: \(error.localizedDescription)")

          hidingSession.liveActivityItemSuppression = .failed(error.localizedDescription)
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
