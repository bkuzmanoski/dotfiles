// Shared: Agent CGError DisplaySpaces Log NSRunningApplication NSScreen NSStatusItem SkyLightFramework WindowInfo

import SwiftUI
import Synchronization
import UniformTypeIdentifiers

private enum Configuration {
  static let subsystem = "industries.britown.SpaceIndicator"
}

private struct Space: Identifiable, Equatable {
  let id: SpaceID
  var isCurrent: Bool
  var trackedApps: [TrackedApp]
}

private struct TrackedApp: Identifiable, Equatable {
  let processIdentifier: pid_t
  let name: String
  let icon: NSImage

  var id: pid_t { processIdentifier }

  init?(processIdentifier: pid_t) {
    guard
      let runningApplication = NSRunningApplication(processIdentifier: processIdentifier),
      !runningApplication.isSystemAgent,
      let name = runningApplication.localizedName
    else {
      return nil
    }

    self.processIdentifier = runningApplication.processIdentifier
    self.name = name
    self.icon = runningApplication.icon ?? NSWorkspace.shared.icon(for: .applicationBundle)
  }

  static func == (lhs: TrackedApp, rhs: TrackedApp) -> Bool {
    return lhs.id == rhs.id
  }
}

private struct TrackedWindow: Hashable {
  let id: CGWindowID
  let processIdentifier: pid_t
  let spaceID: SpaceID
}

private enum SpaceMonitor {
  enum Error: Swift.Error, LocalizedError {
    case failedToRegisterForNotifications(eventType: SLSEventType, underlyingError: CGError)

    var errorDescription: String? {
      switch self {
      case .failedToRegisterForNotifications(let eventType, let underlyingError):
        "Failed to register for '\(eventType)' notifications: \(underlyingError.localizedDescription)"
      }
    }
  }

  enum Event: Sendable {
    case spacesChanged
    case mainScreenChanged
    case currentSpaceChanged(spaceID: SpaceID)
    case windowAdded(windowID: CGWindowID, spaceID: SpaceID)
    case windowRemoved(windowID: CGWindowID, spaceID: SpaceID)
  }

  @MainActor
  final class Subscription {
    private struct Registration {
      let token: Int
      let eventTypes: [SLSEventType]
      let continuation: AsyncStream<Event>.Continuation
      let skyLightFramework: SkyLightFramework
    }

    let events: AsyncStream<Event>

    private var registration: Registration?

    fileprivate init(
      events: AsyncStream<Event>,
      token: Int,
      eventTypes: [SLSEventType],
      continuation: AsyncStream<Event>.Continuation,
      skyLightFramework: SkyLightFramework
    ) {
      self.events = events
      self.registration = Registration(
        token: token,
        eventTypes: eventTypes,
        continuation: continuation,
        skyLightFramework: skyLightFramework
      )
    }

    isolated deinit {
      invalidate()
    }

    func invalidate() {
      guard let registration else {
        return
      }

      self.registration = nil

      continuationRegistry.withLock { $0.continuations[registration.token] = nil }
      unregisterNotifyProc(
        for: registration.eventTypes,
        context: UnsafeMutableRawPointer(bitPattern: registration.token),
        using: registration.skyLightFramework
      )
      registration.continuation.finish()
    }
  }

  private struct ContinuationRegistry {
    var nextToken = 1
    var continuations: [Int: AsyncStream<Event>.Continuation] = [:]
  }

  private static let eventTypes: [SLSEventType] = [
    .packagesStatusBarSpaceChanged,
    .spaceWindowCreated,
    .spaceWindowDestroyed,
    .spaceCreated,
    .spaceDestroyed,
    .spaceCurrentChanged
  ]

  // Pass an integer token instead of a raw heap pointer so an in-flight SkyLight callback on another thread can never
  // dereference freed memory during teardown.
  private static let continuationRegistry = Mutex(ContinuationRegistry())

  private static let notifyProc: SkyLightFramework.NotifyProc = { eventType, data, dataLength, context in
    guard
      let eventType = SLSEventType(rawValue: eventType),
      let context,
      let event = event(for: eventType, data: data, dataLength: dataLength)
    else {
      return
    }

    let continuation = continuationRegistry.withLock { $0.continuations[Int(bitPattern: context)] }
    continuation?.yield(event)
  }

  @MainActor
  static func subscribe(using skyLightFramework: SkyLightFramework) throws(Error) -> Subscription {
    let (stream, continuation) = AsyncStream.makeStream(of: Event.self)
    let token = continuationRegistry.withLock { registry in
      let token = registry.nextToken
      registry.nextToken += 1
      registry.continuations[token] = continuation

      return token
    }
    let contextPointer = UnsafeMutableRawPointer(bitPattern: token)

    var registeredEventTypes: [SLSEventType] = []

    for eventType in eventTypes {
      let result = skyLightFramework.registerNotifyProc(notifyProc, for: eventType, context: contextPointer)

      guard result == .success else {
        continuationRegistry.withLock { $0.continuations[token] = nil }
        unregisterNotifyProc(for: registeredEventTypes, context: contextPointer, using: skyLightFramework)
        throw .failedToRegisterForNotifications(eventType: eventType, underlyingError: result)
      }

      registeredEventTypes.append(eventType)
    }

    return Subscription(
      events: stream,
      token: token,
      eventTypes: registeredEventTypes,
      continuation: continuation,
      skyLightFramework: skyLightFramework
    )
  }

  private static func unregisterNotifyProc(
    for eventTypes: [SLSEventType],
    context: UnsafeMutableRawPointer?,
    using skyLightFramework: SkyLightFramework
  ) {
    for eventType in eventTypes {
      skyLightFramework.removeNotifyProc(notifyProc, for: eventType, context: context)
    }
  }

  private static func event(
    for eventType: SLSEventType,
    data: UnsafeMutableRawPointer?,
    dataLength: UInt32
  ) -> Event? {
    switch eventType {
    case .packagesStatusBarSpaceChanged:
      return .mainScreenChanged

    case .spaceWindowCreated, .spaceWindowDestroyed:
      guard let data, dataLength >= MemoryLayout<SpaceID>.size + MemoryLayout<CGWindowID>.size else {
        return nil
      }

      let spaceID = data.load(as: SpaceID.self)
      let windowID = data.load(fromByteOffset: MemoryLayout<SpaceID>.size, as: CGWindowID.self)

      return eventType == .spaceWindowCreated
        ? .windowAdded(windowID: windowID, spaceID: spaceID)
        : .windowRemoved(windowID: windowID, spaceID: spaceID)

    case .spaceCreated, .spaceDestroyed:
      return .spacesChanged

    case .spaceCurrentChanged:
      guard
        let data,
        dataLength >= MemoryLayout<SpaceID>.size + MemoryLayout<UInt8>.size,
        data.load(fromByteOffset: MemoryLayout<SpaceID>.size, as: UInt8.self) != 0
      else {
        return nil
      }

      return .currentSpaceChanged(spaceID: data.load(as: SpaceID.self))
    }
  }
}

@MainActor
@Observable
private final class SpaceIndicatorModel {
  private enum State {
    case active(observationTasks: [Task<Void, Never>], spaceMonitorSubscription: SpaceMonitor.Subscription)
    case invalidated
  }

  private(set) var mainScreenDisplayIdentifier = NSScreen.main?.displayIdentifier
  private(set) var displaySpaces: [DisplayIdentifier: DisplaySpaces] = [:]
  private(set) var spaceTrackedWindows: [SpaceID: Set<TrackedWindow>] = [:]
  private(set) var trackedApps: [pid_t: TrackedApp] = [:]
  private(set) var isRefreshPending = true

  var mainScreenSpaces: [Space] {
    guard
      let mainScreenDisplayIdentifier,
      let mainScreenDisplaySpaces = displaySpaces[mainScreenDisplayIdentifier]
    else {
      return []
    }

    return mainScreenDisplaySpaces.spaceIDs.map { spaceID in
      let isCurrent = spaceID == mainScreenDisplaySpaces.currentSpaceID
      let trackedWindowsOnSpace = spaceTrackedWindows[spaceID] ?? []
      let trackedAppsOnSpace =
        Set(trackedWindowsOnSpace.map(\.processIdentifier))
        .compactMap { trackedApps[$0] }
        .sorted { $0.name.lexicographicallyPrecedes($1.name) }

      return Space(id: spaceID, isCurrent: isCurrent, trackedApps: trackedAppsOnSpace)
    }
  }

  private let skyLightFramework: SkyLightFramework
  @ObservationIgnored private var state: State = .invalidated
  @ObservationIgnored private var refreshTask: Task<Void, Never>?

  init(spaceMonitorSubscription: SpaceMonitor.Subscription, skyLightFramework: SkyLightFramework) {
    self.skyLightFramework = skyLightFramework

    let spaceEvents = spaceMonitorSubscription.events

    // Use separate `@MainActor` tasks instead of `withDiscardingTaskGroup` as nonisolated `group.addTask` bounces every
    // event through the cooperative pool. `group.addTask { @MainActor [weak self] in }` hits a Swift 6.4 `-O -wmo`
    // region-based isolation compiler bug.
    let observationTasks = [
      Task { [weak self] in
        for await event in spaceEvents {
          guard let self else {
            break
          }

          handleSpaceEvent(event)
        }
      },
      Task { [weak self] in
        for await notification in NSWorkspace.shared.notificationCenter.notifications(
          named: NSWorkspace.didTerminateApplicationNotification
        ) {
          guard let self else {
            break
          }

          guard
            let processIdentifier =
              (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?
              .processIdentifier
          else {
            continue
          }

          handleAppTerminated(processIdentifier: processIdentifier)
        }
      }
    ]

    self.state = .active(observationTasks: observationTasks, spaceMonitorSubscription: spaceMonitorSubscription)

    scheduleRefresh()
  }

  isolated deinit {
    invalidate()
  }

  func invalidate() {
    guard case .active(let observationTasks, let spaceMonitorSubscription) = state else {
      return
    }

    self.state = .invalidated

    spaceMonitorSubscription.invalidate()

    for task in observationTasks {
      task.cancel()
    }

    refreshTask?.cancel()

    self.refreshTask = nil
  }

  func diagnosticReport() -> [String] {
    let liveDisplaySpaces = displaySpacesByIdentifier()
    let liveWindowIDs = Set((windowsInfo() ?? []).map(\.id))

    var lines = [
      "Tracked windows: \(spaceTrackedWindows.values.reduce(0) { $0 + $1.count })",
      "Tracked apps: \(trackedApps.count)",
      "Refresh pending: \(isRefreshPending)"
    ]

    for displayIdentifier in Set(displaySpaces.keys).union(liveDisplaySpaces.keys).sorted() {
      let cachedSpaceIDs = displaySpaces[displayIdentifier]?.spaceIDs ?? []
      let cachedCurrentSpaceID = displaySpaces[displayIdentifier]?.currentSpaceID.map(String.init) ?? "<none>"
      let liveSpaceIDs = liveDisplaySpaces[displayIdentifier]?.spaceIDs ?? []
      let liveCurrentSpaceID = liveDisplaySpaces[displayIdentifier]?.currentSpaceID.map(String.init) ?? "<none>"
      let mainScreenMarker = displayIdentifier == mainScreenDisplayIdentifier ? " (main)" : ""

      lines.append("Display \(displayIdentifier)\(mainScreenMarker):")
      lines.append("  Cached spaces: \(cachedSpaceIDs), current: \(cachedCurrentSpaceID)")
      lines.append("  Live spaces: \(liveSpaceIDs), current: \(liveCurrentSpaceID)")

      for spaceID in cachedSpaceIDs {
        let trackedWindows = spaceTrackedWindows[spaceID] ?? []
        let trackedAppNames = Set(trackedWindows.map(\.processIdentifier)).compactMap { trackedApps[$0]?.name }.sorted()

        lines.append(
          "  Space \(spaceID): \(trackedWindows.count) window(s)\(trackedAppNames.isEmpty ? "" : " (\(trackedAppNames.joined(separator: ", ")))")"
        )
      }
    }

    let staleWindowsInfo =
      spaceTrackedWindows
      .mapValues { trackedWindows in
        trackedWindows.filter { !liveWindowIDs.contains($0.id) }
          .map {
            "\($0.id) (\(trackedApps[$0.processIdentifier]?.name ?? String($0.processIdentifier)))"
          }
      }

    lines.append("Stale windows: \(staleWindowsInfo.values.reduce(0) { $0 + $1.count })")

    for spaceID in staleWindowsInfo.keys.sorted(by: <) {
      if let windows = staleWindowsInfo[spaceID], !windows.isEmpty {
        lines.append("  Space \(spaceID): \(windows.count) window(s)")

        for window in windows {
          lines.append("   \(window)")
        }
      }
    }

    let trackedProcessIdentifiers = Set(spaceTrackedWindows.values.flatMap { $0 }.map(\.processIdentifier))
    let orphanedAppsInfo =
      trackedApps
      .filter { !trackedProcessIdentifiers.contains($0.key) }
      .map { "\($0.value.name) (PID: \($0.key))" }
      .sorted()

    lines.append("Orphaned apps: \(orphanedAppsInfo.count)")

    for orphanedAppInfo in orphanedAppsInfo {
      lines.append("  \(orphanedAppInfo)")
    }

    return lines
  }

  private func handleSpaceEvent(_ event: SpaceMonitor.Event) {
    guard case .active = state else {
      return
    }

    switch event {
    case .spacesChanged: scheduleRefresh()
    case .mainScreenChanged: self.mainScreenDisplayIdentifier = NSScreen.main?.displayIdentifier
    case .currentSpaceChanged(let spaceID): handleCurrentSpaceChanged(spaceID: spaceID)
    case .windowAdded(let windowID, let spaceID): handleWindowAdded(windowID: windowID, spaceID: spaceID)
    case .windowRemoved(let windowID, let spaceID): handleWindowRemoved(windowID: windowID, spaceID: spaceID)
    }
  }

  private func handleAppTerminated(processIdentifier: pid_t) {
    guard case .active = state, trackedApps[processIdentifier] != nil else {
      return
    }

    self.trackedApps.removeValue(forKey: processIdentifier)

    for (trackedSpaceID, trackedWindows) in spaceTrackedWindows {
      let remainingTrackedWindows = trackedWindows.filter { $0.processIdentifier != processIdentifier }

      guard remainingTrackedWindows.count != trackedWindows.count else {
        continue
      }

      self.spaceTrackedWindows[trackedSpaceID] = remainingTrackedWindows
    }
  }

  private func displaySpacesByIdentifier() -> [DisplayIdentifier: DisplaySpaces] {
    return Dictionary(
      skyLightFramework.displaySpaces().map { ($0.displayIdentifier, $0) },
      uniquingKeysWith: { first, _ in first }
    )
  }

  private func windowsInfo() -> [WindowInfo]? {
    return WindowInfo.list(options: [.optionAll, .excludeDesktopElements])
  }

  private func trackedWindows(from windowsInfo: [WindowInfo]) -> [TrackedWindow] {
    let tagsByWindowID = skyLightFramework.windowTags(for: windowsInfo.map(\.id))

    return windowsInfo.compactMap { windowInfo in
      guard
        windowInfo.level == kCGNormalWindowLevel,
        let tags = tagsByWindowID[windowInfo.id],
        tags.contains(.document) || tags.isSuperset(of: [.floating, .modal]),
        let spaceIDs = skyLightFramework.spaceIDs(forWindow: windowInfo.id, mask: .allSpaces),
        spaceIDs.count == 1,
        let spaceID = spaceIDs.first
      else {
        return nil
      }

      return TrackedWindow(id: windowInfo.id, processIdentifier: windowInfo.ownerProcessIdentifier, spaceID: spaceID)
    }
  }

  private func refreshSpaces() {
    let displaySpaces = displaySpacesByIdentifier()

    guard !displaySpaces.isEmpty else {
      return
    }

    self.displaySpaces = displaySpaces
  }

  private func refreshWindows() {
    guard let windowsInfo = windowsInfo() else {
      return
    }

    self.spaceTrackedWindows.removeAll()

    for trackedWindow in trackedWindows(from: windowsInfo) {
      trackWindow(trackedWindow)
    }
  }

  private func scheduleRefresh() {
    guard case .active = state else {
      return
    }

    self.isRefreshPending = true

    refreshTask?.cancel()
    self.refreshTask = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(100))

      guard !Task.isCancelled, let self else {
        return
      }

      refreshSpaces()
      refreshWindows()

      self.isRefreshPending = false
    }
  }

  private func handleCurrentSpaceChanged(spaceID: SpaceID) {
    guard
      !isRefreshPending,
      let displayIdentifier = displaySpaces.first(where: { $0.value.spaceIDs.contains(spaceID) })?.key
    else {
      return
    }

    self.displaySpaces[displayIdentifier]?.currentSpaceID = spaceID

    guard let windowsInfo = windowsInfo() else {
      return
    }

    let liveWindowIDs = Set(windowsInfo.map(\.id))

    for (trackedSpaceID, trackedWindows) in spaceTrackedWindows {
      let liveTrackedWindows = trackedWindows.filter { liveWindowIDs.contains($0.id) }

      guard liveTrackedWindows.count != trackedWindows.count else {
        continue
      }

      self.spaceTrackedWindows[trackedSpaceID] = liveTrackedWindows
    }
  }

  private func handleWindowAdded(windowID: CGWindowID, spaceID: SpaceID) {
    guard
      !isRefreshPending,
      let windowsInfo = WindowInfo.list(
        options: [.optionIncludingWindow, .excludeDesktopElements],
        relativeTo: windowID
      ),
      let trackedWindow = trackedWindows(from: windowsInfo).first,
      trackedWindow.spaceID == spaceID
    else {
      return
    }

    trackWindow(trackedWindow)
  }

  private func handleWindowRemoved(windowID: CGWindowID, spaceID: SpaceID) {
    guard
      !isRefreshPending,
      let trackedWindowsOnSpace = spaceTrackedWindows[spaceID],
      let trackedWindow = trackedWindowsOnSpace.first(where: { $0.id == windowID })
    else {
      return
    }

    self.spaceTrackedWindows[spaceID]?.remove(trackedWindow)
  }

  private func trackWindow(_ trackedWindow: TrackedWindow) {
    if trackedApps[trackedWindow.processIdentifier] == nil {
      guard let trackedApp = TrackedApp(processIdentifier: trackedWindow.processIdentifier) else {
        return
      }

      self.trackedApps[trackedApp.id] = trackedApp
    }

    self.spaceTrackedWindows[trackedWindow.spaceID, default: []].insert(trackedWindow)
  }
}

private struct SpaceIndicatorView: View {
  private enum IconMetrics {
    static let size: CGFloat = 17.0
    static let paddingCropScale: CGFloat = 32 / 28
    static let cornerRatio: CGFloat = 7 / 28
    static let overlapGap: CGFloat = 1.0
    static let cutoutMaskSize: CGFloat = size + (overlapGap * 2)
    static let cutoutMaskCornerRadius: CGFloat = (cutoutMaskSize * cornerRatio) + (overlapGap / 2)
  }

  private static let drawingGroupInset: CGFloat = 4.0

  let model: SpaceIndicatorModel
  let onWidthChange: (CGFloat) -> Void

  var body: some View {
    HStack(spacing: 12) {
      ForEach(model.mainScreenSpaces.enumerated(), id: \.element.id) { index, space in
        HStack(spacing: 6) {
          Text("\(index + 1)")
            .font(.subheadline)
            .fontWeight(space.isCurrent ? .medium : .regular)
            .foregroundStyle(Color(.labelColor))
            .frame(width: 8)

          if !space.trackedApps.isEmpty {
            HStack(spacing: -4) {
              ForEach(space.trackedApps) { trackedApp in
                Image(nsImage: trackedApp.icon)
                  .resizable()
                  .scaleEffect(IconMetrics.paddingCropScale)
                  .frame(width: IconMetrics.size, height: IconMetrics.size)
                  .clipShape(.rect(cornerRadius: IconMetrics.size * IconMetrics.cornerRatio))
                  .background {
                    RoundedRectangle(cornerRadius: IconMetrics.cutoutMaskCornerRadius)
                      .fill(.black)
                      .frame(width: IconMetrics.cutoutMaskSize, height: IconMetrics.cutoutMaskSize)
                      .blendMode(.destinationOut)
                  }
              }
            }
            .compositingGroup()
            .shadow(color: .black.opacity(0.3), radius: 1, x: 0, y: 0.5)
          }
        }
        .opacity(space.isCurrent ? 1 : 0.5)
        .animation(.snappy(duration: 0.2), value: space.isCurrent)
      }
    }
    .padding(.horizontal, 14)
    // Render as a single layer so the menu bar's mirrored status item stays in sync during space transitions. Nested
    // opacity, shadow, and blend layers otherwise render incorrectly and prevent opacity animation. Vertical padding
    // leaves room for shadows within the flattened bounds.
    .padding(.vertical, Self.drawingGroupInset)
    .drawingGroup()
    .padding(.vertical, -Self.drawingGroupInset)
    .fixedSize()
    .onGeometryChange(for: CGFloat.self) { proxy in
      proxy.size.width
    } action: { newWidth in
      onWidthChange(newWidth)
    }
  }
}

private final class PassthroughHostingView<Content: View>: NSHostingView<Content> {
  override func hitTest(_ point: NSPoint) -> NSView? {
    return nil
  }
}

@MainActor
private final class StatusItemManager {
  private static let missionControlBundleIdentifier = "com.apple.exposelauncher"
  private static let autosaveName = "SpaceIndicator"

  private let startDate = Date.now
  private let spaceIndicatorModel: SpaceIndicatorModel
  private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
  // Lazy so the `onWidthChange` callback can capture `[weak self]`; initialized on first access by `addSubview(_:)` in
  // `init`.
  private lazy var hostingView = PassthroughHostingView(
    rootView: SpaceIndicatorView(
      model: spaceIndicatorModel,
      onWidthChange: { [weak self] width in
        self?.setStatusItemWidth(to: width)
      }
    )
  )
  private var lastReportedWidth: CGFloat = .zero

  init(spaceIndicatorModel: SpaceIndicatorModel) {
    self.spaceIndicatorModel = spaceIndicatorModel

    statusItem.autosaveName = Self.autosaveName
    statusItem.behavior = .terminationOnRemoval
    statusItem.button?.target = self
    statusItem.button?.action = #selector(openMissionControl)
    statusItem.button?.addSubview(hostingView)
  }

  func logDiagnosticReport() {
    Log.info(
      """
      Diagnostic report:
        Started: \(startDate.formatted(.dateTime))
        Status item visible: \(statusItem.isVisible)
        Last reported width: \(lastReportedWidth)
      \(spaceIndicatorModel.diagnosticReport().map { "  \($0)" }.joined(separator: "\n"))
      """
    )
  }

  func toggleVisibility() {
    statusItem.isVisiblePreservingPosition.toggle()
  }

  @objc private func openMissionControl() {
    guard
      let missionControlURL = NSWorkspace.shared.urlForApplication(
        withBundleIdentifier: Self.missionControlBundleIdentifier
      )
    else {
      Log.error("Failed to locate Mission Control.")
      return
    }

    let configuration = NSWorkspace.OpenConfiguration()
    configuration.addsToRecentItems = false

    NSWorkspace.shared.openApplication(at: missionControlURL, configuration: configuration) { _, error in
      if let error {
        Log.error("Failed to open Mission Control: \(error.localizedDescription)")
      }
    }
  }

  private func setStatusItemWidth(to width: CGFloat) {
    guard self.lastReportedWidth != width, let statusItemButton = statusItem.button else {
      return
    }

    let newSize = NSSize(width: width, height: 22)

    hostingView.setFrameSize(newSize)
    statusItemButton.setFrameSize(newSize)

    self.lastReportedWidth = width
  }
}

@MainActor
private final class AppDelegate: NSObject, AgentDelegate {
  private var spaceIndicatorModel: SpaceIndicatorModel?
  private var statusItemManager: StatusItemManager?

  func applicationDidFinishLaunching(_ notification: Notification) {
    do {
      let skyLightFramework = try SkyLightFramework()
      let spaceIndicatorModel = SpaceIndicatorModel(
        spaceMonitorSubscription: try SpaceMonitor.subscribe(using: skyLightFramework),
        skyLightFramework: skyLightFramework
      )
      let statusItemManager = StatusItemManager(spaceIndicatorModel: spaceIndicatorModel)

      self.spaceIndicatorModel = spaceIndicatorModel
      self.statusItemManager = statusItemManager
    } catch {
      Log.error(error.localizedDescription)
      exit(EXIT_FAILURE)
    }
  }

  func applicationWillTerminate(_ notification: Notification) {
    // Tear down synchronously before exit as SwiftUI's hosting view can retain the model past `= nil` and defer
    // `deinit`, skipping SkyLight callback unregistration.
    spaceIndicatorModel?.invalidate()

    self.statusItemManager = nil
    self.spaceIndicatorModel = nil
  }

  func handleIPCCommand(_ ipcCommand: IPCCommand) {
    switch ipcCommand {
    case .toggle: statusItemManager?.toggleVisibility()
    case .printLog: statusItemManager?.logDiagnosticReport()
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
enum SpaceIndicator {
  static func main() {
    Agent.run(subsystem: Configuration.subsystem, activationPolicy: .accessory) {
      AppDelegate()
    }
  }
}
