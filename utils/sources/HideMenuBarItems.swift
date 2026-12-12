// Shared: Accessibility Agent Comparable FileWatcher Log ProcessLineStream RunningProcess SkyLightFramework Spaces

import AppKit
import System

private enum Configuration {
  static let subsystem = "industries.britown.HideMenuBarItems"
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

  enum MenuBarItem: Hashable {
    case module(String)
    case statusItem(autosaveName: String)

    static let privacyIndicator = Self.module("AudioVideoModule")

    private static let statusItemOwner = Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName

    // Key format in MenuBarAgent's `TrailingItemPreferredPositions` table: `module:<name>` for built-in system modules,
    // and `status:<owner>::<autosaveName>` for AppKit `NSStatusItem`s (where `<owner>` is the bundle identifier, or the
    // process name for unbundled executables).
    fileprivate var positionKey: String {
      switch self {
      case .module(let name): "module:\(name)"
      case .statusItem(let autosaveName): "status:\(Self.statusItemOwner)::\(autosaveName)"
      }
    }
  }

  enum PositionUpdateResult {
    case unchanged
    case updated
    case missingReferencePosition
    case failed
  }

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
      // MenuBarAgent may not have written the file yet; `position(of:)` handles its absence gracefully.
      return

    } catch Errno.notPermitted, Errno.permissionDenied {
      throw .permissionDenied(path: preferencesPath)

    } catch {
      throw .notReadable(path: preferencesPath, underlyingError: error)
    }
  }

  static func position(of item: MenuBarItem) -> Double? {
    return positionsTable()?[item.positionKey] as? Double
  }

  static func positions(of items: [MenuBarItem]) -> [MenuBarItem: Double] {
    guard let table = positionsTable() else {
      return [:]
    }

    return Dictionary(
      items.compactMap { item in
        (table[item.positionKey] as? Double).map { (item, $0) }
      },
      uniquingKeysWith: { first, _ in first }
    )
  }

  static func isMenuBarItem(_ item: MenuBarItem, positionedLeftOf otherItem: MenuBarItem) -> Bool {
    guard
      let positions = positionsTable(),
      let position = positions[item.positionKey] as? Double,
      let otherPosition = positions[otherItem.positionKey] as? Double
    else {
      return false
    }

    return position > otherPosition
  }

  static func setPositions(
    of items: [MenuBarItem],
    leftOf referenceItem: MenuBarItem,
    replacingStatusItemsWithAutosaveNamePrefix prefix: String,
    keepingRightOfReference itemsKeptRightOfReference: [MenuBarItem] = [],
    maximumIncrement: Double
  ) -> PositionUpdateResult {
    let keyPrefix = MenuBarItem.statusItem(autosaveName: prefix).positionKey

    precondition(
      items.allSatisfy { $0.positionKey.hasPrefix(keyPrefix) },
      "All items must match the replaced autosave name prefix."
    )

    let domain = preferencesPath as CFString

    // Read through CFPreferences before writing so we merge against `cfprefsd`'s latest table rather than risking
    // clobbering unflushed writes from the plist file.
    CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)

    guard
      let table = CFPreferencesCopyValue(
        positionsKey as CFString,
        domain,
        kCFPreferencesCurrentUser,
        kCFPreferencesAnyHost
      ) as? [String: Any]
    else {
      return position(of: referenceItem) == nil ? .missingReferencePosition : .failed
    }

    let referenceKey = referenceItem.positionKey

    guard let referencePosition = table[referenceKey] as? Double else {
      return .missingReferencePosition
    }

    let driftedKeys =
      itemsKeptRightOfReference
      .map(\.positionKey)
      .filter { key in
        (table[key] as? Double).map { $0 >= referencePosition } ?? false
      }

    let neighborPositions = table.compactMap { key, value -> Double? in
      guard
        key != referenceKey,
        !key.hasPrefix(keyPrefix),
        !driftedKeys.contains(key),
        let position = value as? Double
      else {
        return nil
      }

      return position
    }

    // Positions are measured from the menu bar's right edge, so larger values lie further left.
    let nearestLeftPosition = neighborPositions.filter { $0 > referencePosition }.min()
    let leftMaximumSpan = nearestLeftPosition.map { $0 - referencePosition } ?? .infinity
    // MenuBarAgent stores positions as 32-bit floats, so stay above float ULP resolution.
    let minimumFloatStep = Double(Float(referencePosition).ulp) * 4
    let increment = positionIncrement(
      maximumIncrement: maximumIncrement,
      span: leftMaximumSpan,
      itemCount: items.count,
      minimumStep: minimumFloatStep
    )
    let tolerance = min(positionTolerance, increment / 4)
    let currentPositions = table.filter { $0.key.hasPrefix(keyPrefix) }
    let newPositions = Dictionary(
      uniqueKeysWithValues: items.enumerated().map { index, item in
        (item.positionKey, referencePosition + Double(index + 1) * increment)
      }
    )

    // Positions round-trip through 32-bit floats, so an exact comparison would rewrite them on every check.
    let isUpToDate =
      driftedKeys.isEmpty
      && currentPositions.count == newPositions.count
      && newPositions.allSatisfy { key, position in
        (currentPositions[key] as? Double).map { abs($0 - position) <= tolerance } ?? false
      }

    guard !isUpToDate else {
      return .unchanged
    }

    var repairedPositions: [String: Double] = [:]

    if !driftedKeys.isEmpty {
      let nearestRightPosition = neighborPositions.filter { $0 < referencePosition }.max()
      let rightMaximumSpan = nearestRightPosition.map { referencePosition - $0 } ?? referencePosition
      let rightIncrement = positionIncrement(
        maximumIncrement: maximumIncrement,
        span: rightMaximumSpan,
        itemCount: driftedKeys.count,
        minimumStep: minimumFloatStep
      )

      for (index, key) in driftedKeys.enumerated() {
        repairedPositions[key] = referencePosition - Double(index + 1) * rightIncrement
      }
    }

    let newTable =
      table
      .filter { !$0.key.hasPrefix(keyPrefix) }
      .merging(newPositions) { $1 }
      .merging(repairedPositions) { $1 }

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

  private static func positionIncrement(
    maximumIncrement: Double,
    span: Double,
    itemCount: Int,
    minimumStep: Double
  ) -> Double {
    return max(min(maximumIncrement, span / Double(itemCount + 1)), minimumStep)
  }

  private static func positionsTable() -> [String: Any]? {
    // Read from the file directly for read-only queries, as CFPreferences caches a domain as missing if MenuBarAgent
    // hasn't written it yet.
    guard
      let preferences = try? PropertyListSerialization.propertyList(
        from: Data(contentsOf: preferencesURL),
        format: nil
      ) as? [String: Any]
    else {
      return nil
    }

    return preferences[positionsKey] as? [String: Any]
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

          // `onCancel` terminates the child synchronously during shutdown; a cancel racing with `startStream()` is left
          // to `terminateOrphanedLogProcesses()` on the next launch.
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

    // Declared after `async let` so cleanups run in reverse order, terminating the child before awaiting stderr EOF.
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
    let visibleStatusItemsMinX: CGFloat
    let hasOwnStatusItemsInOverflow: Bool
  }

  private struct WindowMeasurement: Sendable {
    let visibleStatusItemsMinX: CGFloat
    let hasOwnStatusItemsInOverflow: Bool
  }

  private static let menuBarAgentBundleIdentifier = "com.apple.MenuBarAgent"
  private static let overflowIndicatorAXIdentifierPrefix = "menu-bar-overflow-indicator"
  private static let privacyIndicatorAXIdentifier = "com.apple.menuextra.audiovideo"

  // MenuBarAgent updates its accessibility tree atomically, typically 100–200ms after a layout change, without posting
  // a notification. Removed items may remain in the tree temporarily with stale frames.
  private static let layoutPollInterval: Duration = .milliseconds(50)
  private static let layoutSettleTimeout: Duration = .seconds(2)

  static func widthCounts(from widths: some Sequence<CGFloat>) -> [Int: Int] {
    return Dictionary(widths.map { (Int($0.rounded()), 1) }, uniquingKeysWith: +)
  }

  @MainActor
  static func settledMenuBarLayouts(
    ownStatusItemWidthCounts: () -> [Int: Int],
    isPrivacyIndicatorInHiddenSection: Bool,
    maxWaitForAllMenuBarLayouts: Duration = .zero,
    maxWaitForOwnStatusItemOverflow: Duration = .zero,
    using skyLightFramework: SkyLightFramework
  ) async throws -> [MenuBarLayout] {
    let deadline = ContinuousClock.now + layoutSettleTimeout
    let allMenuBarLayoutsDeadline =
      maxWaitForAllMenuBarLayouts > .zero ? ContinuousClock.now + maxWaitForAllMenuBarLayouts : nil
    let ownStatusItemOverflowDeadline =
      maxWaitForOwnStatusItemOverflow > .zero ? ContinuousClock.now + maxWaitForOwnStatusItemOverflow : nil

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
        let expectedMenuBarLayoutCount = NSScreen.screensHaveSeparateSpaces ? screens.count : min(screens.count, 1)
        let screenDisplayIdentifiers = screens.map(\.displayIdentifier)
        let widthCounts = ownStatusItemWidthCounts()
        let windowMeasurements = try await measureMenuBarWindows(
          menuBarAgentProcessIdentifier: menuBarAgent.processIdentifier,
          screenDisplayIdentifiers: screenDisplayIdentifiers,
          ownStatusItemWidthCounts: widthCounts,
          isPrivacyIndicatorInHiddenSection: isPrivacyIndicatorInHiddenSection,
          using: skyLightFramework
        )
        let menuBarLayouts = screens.indices.compactMap { screenIndex in
          windowMeasurements[screenIndex].map { measurement in
            MenuBarLayout(
              screen: screens[screenIndex],
              visibleStatusItemsMinX: measurement.visibleStatusItemsMinX,
              hasOwnStatusItemsInOverflow: measurement.hasOwnStatusItemsInOverflow
            )
          }
        }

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
    screenDisplayIdentifiers: [DisplayIdentifier?],
    ownStatusItemWidthCounts: [Int: Int],
    isPrivacyIndicatorInHiddenSection: Bool,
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
          let matchedScreenIndex = screenDisplayIdentifiers.firstIndex(of: displayIdentifier),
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

        measurements[matchedScreenIndex] = try measure(
          menuBarWindow,
          withFrame: menuBarWindowFrame,
          ownStatusItemWidthCounts: ownStatusItemWidthCounts,
          isPrivacyIndicatorInHiddenSection: isPrivacyIndicatorInHiddenSection
        )

        if measurements.count == screenDisplayIdentifiers.count {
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

  private static func measure(
    _ menuBarWindow: AXUIElement,
    withFrame menuBarWindowFrame: CGRect,
    ownStatusItemWidthCounts: [Int: Int],
    isPrivacyIndicatorInHiddenSection: Bool
  ) throws -> WindowMeasurement {
    let processIdentifier = ProcessInfo.processInfo.processIdentifier
    var overflowIndicatorFrames: [CGRect] = []
    var ownStatusItemFrames: [CGRect] = []
    var otherStatusItems: [(frame: CGRect, child: AXUIElement?)] = []

    for statusItem in try menuBarWindow.children() {
      guard
        let attributes = try statusItem.values(for: [.position, .size, .identifier, .children]),
        let frame = AXUIElement.frame(from: attributes),
        !hasUnexpectedOptionalAttributeError(attributes[.identifier]),
        !hasUnexpectedOptionalAttributeError(attributes[.children])
      else {
        throw Error.layoutNotSettled
      }

      // Departing status items briefly report zero width.
      guard frame.width > 0 else {
        continue
      }

      if (attributes[.identifier] as? String)?.hasPrefix(overflowIndicatorAXIdentifierPrefix) == true {
        overflowIndicatorFrames.append(frame)
        continue
      }

      // MenuBarAgent hosts each status item in an AX container whose first child is the owning app's remote element.
      let firstChild = (attributes[.children] as? [AXUIElement])?.first

      if firstChild.flatMap({ try? $0.processIdentifier() }) == processIdentifier {
        ownStatusItemFrames.append(frame)
      } else {
        otherStatusItems.append((frame: frame, child: firstChild))
      }
    }

    // Until MenuBarAgent applies this process's latest lengths, its status items report prior widths or stale
    // duplicates.
    let observedWidthCounts = widthCounts(from: ownStatusItemFrames.map(\.width))

    guard observedWidthCounts.allSatisfy({ width, count in count <= (ownStatusItemWidthCounts[width] ?? 0) }) else {
      throw Error.layoutNotSettled
    }

    let nonOverflowingOwnStatusItemFrames = ownStatusItemFrames.filter {
      !isOverflowing($0, overflowIndicatorFrames: overflowIndicatorFrames)
    }

    let nonOverflowingOtherStatusItems = otherStatusItems.filter {
      !isOverflowing($0.frame, overflowIndicatorFrames: overflowIndicatorFrames)
    }

    let hasOverflowIndicator = !overflowIndicatorFrames.isEmpty

    for (index, ownStatusItemFrame) in nonOverflowingOwnStatusItemFrames.enumerated() {
      let isOverlappingOtherStatusItem = nonOverflowingOtherStatusItems.contains { otherStatusItem in
        // MenuBarAgent exempts privacy indicators (e.g. screen sharing) from being dropped with hidden items. As a
        // precaution, ignore overlap with a privacy indicator while `«` is present so it cannot stall settling.
        otherStatusItem.frame.intersection(ownStatusItemFrame).width > 1
          && !(hasOverflowIndicator && isPrivacyIndicatorElement(otherStatusItem.child))
      }

      let isOverlappingOwnStatusItem = nonOverflowingOwnStatusItemFrames.dropFirst(index + 1).contains {
        $0.intersection(ownStatusItemFrame).width > 1
      }

      // Removed status items linger briefly with stale frames that overlap their replacements, so any overlap means the
      // layout has not yet settled.
      if isOverlappingOtherStatusItem || isOverlappingOwnStatusItem {
        throw Error.layoutNotSettled
      }
    }

    let candidateVisibleStatusItemsMinX =
      (overflowIndicatorFrames + ownStatusItemFrames).map(\.maxX).max() ?? -CGFloat.infinity
    let candidateVisibleStatusItems =
      nonOverflowingOtherStatusItems
      .filter { $0.frame.minX >= candidateVisibleStatusItemsMinX - 1 }
      // Sort left-to-right so scanning stops at the first visible status item without extra AX IPC on items further to
      // the right.
      .sorted { $0.frame.minX < $1.frame.minX }
    // If all own status items overflow or are dropped, a hidden-section privacy indicator can still be positioned to
    // the right of `candidateVisibleStatusItemsMinX` and skew `visibleStatusItemsMinX`. Only exclude it if stored in
    // the hidden section, so one intentionally placed in the visible section is still included.
    let shouldExcludePrivacyIndicatorInHiddenSection =
      nonOverflowingOwnStatusItemFrames.isEmpty && isPrivacyIndicatorInHiddenSection

    let visibleStatusItemsMinX =
      candidateVisibleStatusItems.first { statusItem in
        !(shouldExcludePrivacyIndicatorInHiddenSection && isPrivacyIndicatorElement(statusItem.child))
      }?.frame.minX ?? menuBarWindowFrame.maxX

    return WindowMeasurement(
      visibleStatusItemsMinX: visibleStatusItemsMinX - menuBarWindowFrame.minX,
      hasOwnStatusItemsInOverflow: nonOverflowingOwnStatusItemFrames.count < ownStatusItemFrames.count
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

  // Overflowing status items collapse behind the `«` indicator with their right edge inside the indicator's horizontal
  // bounds.
  private static func isOverflowing(_ frame: CGRect, overflowIndicatorFrames: [CGRect]) -> Bool {
    // Allow 1pt beyond the right edge to account for rounding differences.
    return overflowIndicatorFrames.contains { frame.maxX > $0.minX && frame.maxX <= $0.maxX + 1 }
  }

  private static func isPrivacyIndicatorElement(_ child: AXUIElement?) -> Bool {
    guard let grandchildren = try? child?.children() else {
      return false
    }

    return grandchildren.contains { element in
      (try? element.value(for: .identifier, as: String.self)) == privacyIndicatorAXIdentifier
    }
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

// Chooses status item lengths that hide status items without showing MenuBarAgent's overflow indicator (`«`): on each
// display, the first status item that doesn't fit must also exceed the width of the overflow area (spanning from the
// right edge of the app name menu to where the overflow indicator would appear), causing MenuBarAgent to drop that
// status item and every menu bar item to its left.
private enum SpacerStatusItemLengthSolver {
  struct DisplayConstraints: Sendable {
    let width: Int
    let visibleStatusItemsMinX: Int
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
      notchXRange: ClosedRange<Int>?,
      appNameMaxX: CGFloat? = nil,
      isPrioritized: Bool
    ) {
      self.width = Int(width)
      self.visibleStatusItemsMinX = Int(visibleStatusItemsMinX.rounded(.down))
      self.overflowAreaMinX =
        appNameMaxX.map { min(SpacerStatusItemLengthSolver.defaultOverflowAreaMinX, Int($0.rounded(.down))) }
        ?? SpacerStatusItemLengthSolver.defaultOverflowAreaMinX
      self.notchXRange = notchXRange
      self.isPrioritized = isPrioritized
      self.visibleStatusItemsShiftTolerance = SpacerStatusItemLengthSolver.defaultVisibleStatusItemsShiftTolerance
    }
  }

  // Ordered from worst to best for synthesized `Comparable` conformance.
  enum DisplayOutcome: Sendable, Comparable {
    case unsatisfied
    case satisfiedForAppMenusUpTo(maxX: Int)
    case satisfiedForAllAppMenus
  }

  struct Solution: Sendable {
    let boundaryLength: Int
    let spacerLengths: [Int]
    let displayOutcomes: [DisplayOutcome]

    var statusItemLengths: [Int] { [boundaryLength] + spacerLengths }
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
  // space before wide app menus reach the spacers and trigger `«` (forcing a fallback to a lower tolerance).
  private static let defaultVisibleStatusItemsShiftTolerance = 60
  private static let fallbackShiftTolerances = [40, 10, 0]
  // AppKit adds ~16pt of button padding to each status item window; staying above that prevents padding compensation
  // from pushing `NSStatusItem.length` to 0 or negative sentinel values (`variableLength` / `squareLength`).
  private static let minimumStatusItemLength = 20
  // Clearance beyond a fitting spacer's width between `notchXRange.upperBound` and visible status items: ~44.5pt when
  // items follow (~20.5pt notch margin + ~24pt reserved for `«`), plus up to ~14pt beside a system module such as a
  // privacy indicator.
  private static let rightOfNotchClearance = 59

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

    // Reduce shift tolerance proactively whenever the menu bar owner's menus extend past the default-tolerance
    // limit—even if `«` isn't currently visible—so unrelated updates don't revert to a narrower limit and flash `«`.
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
        let boundaryLength = lengths.first
      else {
        continue
      }

      // Lengths are ordered right to left, so the first length applies to the rightmost (boundary) status item.
      return Solution(
        boundaryLength: boundaryLength,
        spacerLengths: Array(lengths.dropFirst()),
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

  // Appends additional spacers so hidden items still cannot fit even if all visible status items disappear.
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

    // Total effective spacer width must cover the entire placeable region (right of the notch on notched displays, or
    // right of `overflowAreaMinX` otherwise).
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
      return max(notchXRange.upperBound + rightOfNotchClearance, displayConstraints.overflowAreaMinX) + safetyMargin
    }

    return displayConstraints.overflowAreaMinX + safetyMargin
  }

  // Deliberately omits `rightOfNotchClearance`: assuming zero clearance is conservative when forcing an item to drop.
  private static func minimumRightOfNotchDroppedLength(
    placedStatusItemsMinX: Int,
    shiftTolerance: Int,
    notchXRange: ClosedRange<Int>
  ) -> Int {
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

  private enum State {
    case menuBarItemsVisible
    case menuBarItemsHidden
  }

  private enum LayoutUpdateTrigger {
    case unconditional
    case ownStatusItemOverflow
  }

  private struct LayoutUpdateRequest {
    let measureAt: ContinuousClock.Instant
    let maxWaitForAllMenuBarLayouts: Duration
    let trigger: LayoutUpdateTrigger

    var isConditional: Bool { trigger == .ownStatusItemOverflow }

    func merged(with other: Self) -> Self {
      return LayoutUpdateRequest(
        measureAt: max(measureAt, other.measureAt),
        maxWaitForAllMenuBarLayouts: max(maxWaitForAllMenuBarLayouts, other.maxWaitForAllMenuBarLayouts),
        trigger: trigger == .unconditional || other.trigger == .unconditional
          ? .unconditional
          : .ownStatusItemOverflow
      )
    }
  }

  private struct AppliedLayout {
    struct Display {
      let name: String
      let isPrioritized: Bool
      let visibleStatusItemsMinX: Int
      let outcome: SpacerStatusItemLengthSolver.DisplayOutcome
    }

    let statusItemLengths: [Int]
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

        return
          "\(display.name)\(priorityMarker): visible status items start at x=\(display.visibleStatusItemsMinX), \(outcomeDescription)"
      }
    }
  }

  private static let boundaryStatusItemAutosaveName = "Boundary"
  private static let boundaryMenuBarItem = MenuBarAgentPositionStore.MenuBarItem.statusItem(
    autosaveName: boundaryStatusItemAutosaveName
  )
  private static let spacerStatusItemAutosaveNamePrefix = "Spacer-"
  private static let maximumPositionIncrement = 0.01
  private static let widthMatchTolerance: CGFloat = 0.5
  private static let displayResetMeasurementDelay: Duration = .milliseconds(500)
  private static let positionRepairMeasurementDelay: Duration = .milliseconds(200)
  private static let overflowMeasurementDelay: Duration = .milliseconds(50)
  private static let maxWaitForAllMenuBarLayouts: Duration = .milliseconds(500)
  private static let maxWaitForOwnStatusItemOverflow: Duration = .milliseconds(300)
  private static let layoutSettleRetryDelays: [Duration] = [.seconds(2), .seconds(5)]

  private let startDate = Date.now
  private let skyLightFramework: SkyLightFramework
  private let overflowMonitor: MenuBarAgentOverflowMonitor
  private let boundaryStatusItem: NSStatusItem
  private var spacerStatusItems: [NSStatusItem] = []
  private var state: State = .menuBarItemsVisible
  private var appliedLayout: AppliedLayout?
  // Invariant: `pendingLayoutUpdate` is only active while `state == .menuBarItemsHidden`. Leaving that state must
  // cancel it, so update tasks rely on `!Task.isCancelled` rather than re-checking `state`.
  private var pendingLayoutUpdate: (task: Task<Void, Never>, request: LayoutUpdateRequest)?
  private var observationTask: Task<Void, Never>?

  private var statusItems: [NSStatusItem] { [boundaryStatusItem] + spacerStatusItems }

  init() throws {
    guard
      NSApplication.shared.userInterfaceLayoutDirection == .leftToRight,
      Locale.preferredLanguages.first.map({
        Locale.Language(identifier: $0).characterDirection != .rightToLeft
      }) ?? true
    else {
      throw Error.rightToLeftLayoutUnsupported
    }

    try AccessibilityPermission.ensureGranted()
    try MenuBarAgentPositionStore.ensureAccessible()

    let skyLightFramework = try SkyLightFramework()
    let positionStoreChanges = try MenuBarAgentPositionStore.changes()
    let overflowMonitor = MenuBarAgentOverflowMonitor()

    self.skyLightFramework = skyLightFramework
    self.overflowMonitor = overflowMonitor

    let boundaryStatusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    boundaryStatusItem.autosaveName = Self.boundaryStatusItemAutosaveName
    boundaryStatusItem.behavior = .terminationOnRemoval
    boundaryStatusItem.button?.alphaValue = 0.5

    self.boundaryStatusItem = boundaryStatusItem

    boundaryStatusItem.button?.target = self
    boundaryStatusItem.button?.action = #selector(hideMenuBarItems)

    self.observationTask = Task { [weak self] in
      await withDiscardingTaskGroup { group in
        group.addTask {
          for await _ in overflowMonitor.events {
            await self?.scheduleLayoutUpdateIfOverflowing()
          }
        }

        group.addTask {
          for await _ in positionStoreChanges {
            await self?.handlePositionStoreChange()
          }
        }

        group.addTask {
          for await _ in NotificationCenter.default.notifications(
            named: NSApplication.didChangeScreenParametersNotification
          ) {
            await self?.handleDisplayReset()
          }
        }

        group.addTask {
          // Private AppKit notification posted when the active display changes (e.g. focus moves to another monitor).
          // Only trigger a conditional update so switching displays does not rebuild spacers unless `«` appears.
          for await _ in NSWorkspace.shared.notificationCenter.notifications(
            named: Notification.Name("NSWorkspaceActiveDisplayDidChangeNotification")
          ) {
            await self?.scheduleLayoutUpdateIfOverflowing()
          }
        }

        for wakeNotification in [
          (center: NSWorkspace.shared.notificationCenter, name: NSWorkspace.didWakeNotification),
          (center: NSWorkspace.shared.notificationCenter, name: NSWorkspace.screensDidWakeNotification),
          (center: DistributedNotificationCenter.default(), name: Notification.Name("com.apple.screenIsUnlocked"))
        ] {
          group.addTask {
            for await _ in wakeNotification.center.notifications(named: wakeNotification.name) {
              await self?.handleDisplayReset()
            }
          }
        }
      }
    }

    // Leave items visible on first run so the boundary status item can be positioned before hiding.
    if MenuBarAgentPositionStore.position(of: Self.boundaryMenuBarItem) != nil {
      hideMenuBarItems()
    } else {
      showMenuBarItems()
    }
  }

  isolated deinit {
    invalidate()
  }

  func showMenuBarItems() {
    pendingLayoutUpdate?.task.cancel()
    removeSpacerStatusItems()

    boundaryStatusItem.length = NSStatusItem.variableLength
    boundaryStatusItem.button?.title = "􂉏"
    boundaryStatusItem.button?.isEnabled = true

    self.state = .menuBarItemsVisible
    self.appliedLayout = nil
    self.pendingLayoutUpdate = nil
  }

  @objc func hideMenuBarItems() {
    guard state == .menuBarItemsVisible else {
      return
    }

    self.state = .menuBarItemsHidden

    boundaryStatusItem.button?.title = ""
    boundaryStatusItem.button?.isEnabled = false

    scheduleLayoutUpdate()
  }

  func toggleMenuBarItemVisibility() {
    switch state {
    case .menuBarItemsVisible: hideMenuBarItems()
    case .menuBarItemsHidden: showMenuBarItems()
    }
  }

  func invalidate() {
    guard let observationTask else {
      return
    }

    observationTask.cancel()
    overflowMonitor.terminate()
    pendingLayoutUpdate?.task.cancel()
    removeSpacerStatusItems()
    NSStatusBar.system.removeStatusItem(boundaryStatusItem)

    self.appliedLayout = nil
    self.pendingLayoutUpdate = nil
    self.observationTask = nil
  }

  func logDiagnosticReport() {
    let targetLengths = appliedLayout?.statusItemLengths ?? []
    let menuBarItems = statusItems.compactMap { $0.autosaveName.map(MenuBarAgentPositionStore.MenuBarItem.statusItem) }
    let positions = MenuBarAgentPositionStore.positions(of: menuBarItems)

    var lines = [
      "Diagnostic report:",
      "  Started: \(startDate.formatted(.dateTime))",
      "  Screens have separate spaces: \(NSScreen.screensHaveSeparateSpaces)",
      "  Menu bar items hidden: \(state == .menuBarItemsHidden)",
      "  Status items:"
    ]

    for (index, statusItem) in statusItems.enumerated() {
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

      let position =
        statusItem.autosaveName.flatMap { positions[.statusItem(autosaveName: $0)]?.description } ?? "<unavailable>"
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
    guard state == .menuBarItemsHidden else {
      return
    }

    guard appliedLayout != nil else {
      scheduleLayoutUpdate()
      return
    }

    let result = setMenuBarItemPositions(spacerCount: spacerStatusItems.count)

    switch result {
    case .unchanged:
      // Our own writes trigger the file watcher; ignore unchanged tables to avoid a feedback loop.
      return

    case .updated:
      scheduleLayoutUpdate(after: Self.positionRepairMeasurementDelay)

    case .missingReferencePosition:
      showMenuBarItemsForMissingBoundaryStatusItemPosition()

    case .failed:
      scheduleLayoutUpdate()
    }
  }

  private func handleDisplayReset() {
    guard state == .menuBarItemsHidden else {
      return
    }

    scheduleLayoutUpdate(
      after: Self.displayResetMeasurementDelay,
      maxWaitForAllMenuBarLayouts: Self.maxWaitForAllMenuBarLayouts
    )
  }

  private func scheduleLayoutUpdate(
    after delay: Duration = .zero,
    maxWaitForAllMenuBarLayouts: Duration = .zero,
    trigger: LayoutUpdateTrigger = .unconditional
  ) {
    let requestedUpdate = LayoutUpdateRequest(
      measureAt: ContinuousClock.now + delay,
      maxWaitForAllMenuBarLayouts: maxWaitForAllMenuBarLayouts,
      trigger: trigger
    )
    // Preserve the stricter delay, display-layout wait, and unconditional trigger of any superseded update so a brief
    // overflow event cannot cut short a pending display-reset measurement.
    let effectiveRequest = pendingLayoutUpdate?.request.merged(with: requestedUpdate) ?? requestedUpdate

    pendingLayoutUpdate?.task.cancel()
    self.pendingLayoutUpdate = (
      task: Task { [weak self] in
        await self?.performLayoutUpdate(for: effectiveRequest)
      },
      request: effectiveRequest
    )
  }

  private func scheduleLayoutUpdateIfOverflowing() {
    guard state == .menuBarItemsHidden else {
      return
    }

    scheduleLayoutUpdate(after: Self.overflowMeasurementDelay, trigger: .ownStatusItemOverflow)
  }

  private func performLayoutUpdate(for request: LayoutUpdateRequest) async {
    defer {
      // A superseded update is cancelled before its replacement is stored; do not clear the replacement.
      if !Task.isCancelled {
        self.pendingLayoutUpdate = nil
      }
    }

    guard
      let menuBarLayouts = await settledMenuBarLayouts(for: request),
      !menuBarLayouts.isEmpty,
      !request.isConditional || menuBarLayouts.contains(where: \.hasOwnStatusItemsInOverflow)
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
      return SpacerStatusItemLengthSolver.DisplayConstraints(
        width: menuBarLayout.screen.frame.width,
        visibleStatusItemsMinX: menuBarLayout.visibleStatusItemsMinX,
        notchXRange: menuBarLayout.screen.notchXRange,
        appNameMaxX: isPrioritized ? menuBarOwnerMetrics?.appNameMaxX : nil,
        isPrioritized: isPrioritized
      )
    }

    let solution = await SpacerStatusItemLengthSolver.solve(
      for: displayConstraints,
      prioritizedAppMenusMaxX: menuBarOwnerMetrics?.menusMaxX
    )

    guard !Task.isCancelled else {
      return
    }

    guard let solution else {
      Log.info("Unable to find status item lengths that hide items on any display.")
      return
    }

    applyHiddenLayout(solution, menuBarLayouts: menuBarLayouts, prioritizedScreen: prioritizedScreen)
  }

  private func settledMenuBarLayouts(
    for request: LayoutUpdateRequest
  ) async -> [MenuBarAgentLayoutInspector.MenuBarLayout]? {
    var measureAt = request.measureAt
    var maxWaitForOwnStatusItemOverflow = request.isConditional ? Self.maxWaitForOwnStatusItemOverflow : .zero
    var remainingRetryDelays = Self.layoutSettleRetryDelays[...]

    while !Task.isCancelled {
      do {
        try await Task.sleep(until: measureAt, clock: .continuous)

        let isPrivacyIndicatorInHiddenSection = MenuBarAgentPositionStore.isMenuBarItem(
          .privacyIndicator,
          positionedLeftOf: Self.boundaryMenuBarItem
        )
        let layouts = try await MenuBarAgentLayoutInspector.settledMenuBarLayouts(
          ownStatusItemWidthCounts: ownStatusItemWidthCounts,
          isPrivacyIndicatorInHiddenSection: isPrivacyIndicatorInHiddenSection,
          maxWaitForAllMenuBarLayouts: request.maxWaitForAllMenuBarLayouts,
          maxWaitForOwnStatusItemOverflow: maxWaitForOwnStatusItemOverflow,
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
        maxWaitForOwnStatusItemOverflow = .zero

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
    return MenuBarAgentLayoutInspector.widthCounts(from: statusItems.compactMap { $0.button?.window?.frame.width })
  }

  private func applyHiddenLayout(
    _ solution: SpacerStatusItemLengthSolver.Solution,
    menuBarLayouts: [MenuBarAgentLayoutInspector.MenuBarLayout],
    prioritizedScreen: NSScreen?
  ) {
    // Write positions before creating the spacer status items as MenuBarAgent places each new item using the saved
    // position for its autosave name.
    switch setMenuBarItemPositions(spacerCount: solution.spacerLengths.count) {
    case .unchanged, .updated:
      break

    case .missingReferencePosition:
      showMenuBarItemsForMissingBoundaryStatusItemPosition()
      return

    case .failed:
      Log.error("Failed to place spacer status items (unable to write MenuBarAgent positions).")
      removeSpacerStatusItems()

      boundaryStatusItem.length = NSStatusItem.variableLength
      self.appliedLayout = nil

      return
    }

    placeSpacerStatusItems(lengths: solution.spacerLengths)

    self.appliedLayout = AppliedLayout(
      statusItemLengths: solution.statusItemLengths,
      displays: zip(menuBarLayouts, solution.displayOutcomes).map { menuBarLayout, outcome in
        AppliedLayout.Display(
          name: menuBarLayout.screen.localizedName,
          isPrioritized: menuBarLayout.screen == prioritizedScreen,
          visibleStatusItemsMinX: Int(menuBarLayout.visibleStatusItemsMinX),
          outcome: outcome
        )
      }
    )

    for (statusItem, length) in zip(statusItems, solution.statusItemLengths) {
      setLength(of: statusItem, to: CGFloat(length))
    }
  }

  private func showMenuBarItemsForMissingBoundaryStatusItemPosition() {
    Log.error(
      "MenuBarAgent has no saved position for the boundary status item. Showing menu bar items to allow repositioning."
    )
    showMenuBarItems()
  }

  private func placeSpacerStatusItems(lengths: [Int]) {
    let count = lengths.count

    while spacerStatusItems.count > count, let spacerStatusItem = spacerStatusItems.popLast() {
      NSStatusBar.system.removeStatusItem(spacerStatusItem)
    }

    while spacerStatusItems.count < count {
      let index = spacerStatusItems.count

      let spacerStatusItem = NSStatusBar.system.statusItem(withLength: CGFloat(lengths[index]))
      spacerStatusItem.autosaveName = Self.spacerStatusItemAutosaveName(index: index)
      spacerStatusItem.behavior = .terminationOnRemoval
      spacerStatusItem.button?.isEnabled = false

      self.spacerStatusItems.append(spacerStatusItem)
    }
  }

  private func setMenuBarItemPositions(spacerCount: Int) -> MenuBarAgentPositionStore.PositionUpdateResult {
    return MenuBarAgentPositionStore.setPositions(
      of: (0..<spacerCount).map { .statusItem(autosaveName: Self.spacerStatusItemAutosaveName(index: $0)) },
      leftOf: Self.boundaryMenuBarItem,
      replacingStatusItemsWithAutosaveNamePrefix: Self.spacerStatusItemAutosaveNamePrefix,
      keepingRightOfReference: [.privacyIndicator],
      maximumIncrement: Self.maximumPositionIncrement
    )
  }

  private func setLength(of statusItem: NSStatusItem, to length: CGFloat) {
    // Avoid unnecessary length changes, as each one triggers MenuBarAgent to re-lay out the menu bar windows.
    if let currentWidth = statusItem.button?.window?.frame.width,
      abs(currentWidth - length) < Self.widthMatchTolerance
    {
      return
    }

    statusItem.length = length

    // Compensate for button padding so the window is exactly as wide as requested.
    if let windowWidth = statusItem.button?.window?.frame.width, windowWidth > length {
      statusItem.length -= windowWidth - length
    }
  }

  private func removeSpacerStatusItems() {
    for spacerStatusItem in spacerStatusItems {
      NSStatusBar.system.removeStatusItem(spacerStatusItem)
    }

    self.spacerStatusItems.removeAll()
  }

  private static func spacerStatusItemAutosaveName(index: Int) -> String {
    return "\(spacerStatusItemAutosaveNamePrefix)\(index)"
  }
}

@MainActor
private final class AppDelegate: NSObject, AgentDelegate {
  private var menuBarItemVisibilityController: MenuBarItemVisibilityController?

  func applicationDidFinishLaunching(_ notification: Notification) {
    AXUIElement.setGlobalMessagingTimeout(seconds: 0.5)

    do {
      self.menuBarItemVisibilityController = try MenuBarItemVisibilityController()
    } catch {
      Log.error(error.localizedDescription)
      exit(EXIT_FAILURE)
    }
  }

  func applicationWillTerminate(_ notification: Notification) {
    // Tear down synchronously before exit; an in-flight layout update can retain the controller past `= nil` and defer
    // `deinit`, which would orphan the `log stream` child process.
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
