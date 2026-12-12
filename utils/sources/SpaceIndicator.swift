// Shared: Agent CGError Log NSRunningApplication NSStatusItem SkyLightFramework Spaces WindowInfo

import SwiftUI
import UniformTypeIdentifiers

private enum Configuration {
  static let subsystem = "industries.britown.SpaceIndicator"
}

private extension MainActor {
  static func runOrDispatch(_ body: @escaping @Sendable @MainActor () -> Void) {
    if Thread.isMainThread {
      MainActor.assumeIsolated(body)
    } else {
      DispatchQueue.main.async(execute: body)
    }
  }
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

@MainActor
private final class SpaceMonitor {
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

  private let notifyProc: SkyLightFramework.NotifyProc = { eventType, data, dataLength, context in
    guard
      let eventType = SLSEventType(rawValue: eventType),
      let context,
      let event = event(for: eventType, data: data, dataLength: dataLength)
    else {
      return
    }

    let monitor = Unmanaged<SpaceMonitor>.fromOpaque(context).takeUnretainedValue()

    MainActor.runOrDispatch {
      monitor.continuation?.yield(event)
    }
  }

  private let skyLightFramework: SkyLightFramework
  private var registeredEventTypes: [SLSEventType] = []
  private var continuation: AsyncStream<Event>.Continuation?

  init(skyLightFramework: SkyLightFramework) throws {
    self.skyLightFramework = skyLightFramework

    for eventType: SLSEventType in [
      .packagesStatusBarSpaceChanged,
      .spaceWindowCreated,
      .spaceWindowDestroyed,
      .spaceCreated,
      .spaceDestroyed,
      .spaceCurrentChanged
    ] {
      let result = skyLightFramework.registerNotifyProc(
        notifyProc,
        for: eventType,
        context: Unmanaged.passUnretained(self).toOpaque()
      )

      guard result == .success else {
        unregisterNotifyProc()
        throw Error.failedToRegisterForNotifications(eventType: eventType, underlyingError: result)
      }

      self.registeredEventTypes.append(eventType)
    }
  }

  isolated deinit {
    continuation?.finish()
    unregisterNotifyProc()
  }

  func events() -> AsyncStream<Event> {
    continuation?.finish()

    let (stream, continuation) = AsyncStream.makeStream(of: Event.self)

    self.continuation = continuation

    return stream
  }

  private nonisolated static func event(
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

  private func unregisterNotifyProc() {
    for eventType in registeredEventTypes {
      skyLightFramework.removeNotifyProc(notifyProc, for: eventType, context: Unmanaged.passUnretained(self).toOpaque())
    }

    self.registeredEventTypes.removeAll()
    self.continuation = nil
  }
}

@MainActor
@Observable
private final class SpaceIndicatorModel {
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

  private let spaceMonitor: SpaceMonitor
  private let skyLightFramework: SkyLightFramework
  @ObservationIgnored private var monitoringTask: Task<Void, Never>?
  @ObservationIgnored private var refreshTask: Task<Void, Never>?

  init(spaceMonitor: SpaceMonitor, skyLightFramework: SkyLightFramework) {
    self.spaceMonitor = spaceMonitor
    self.skyLightFramework = skyLightFramework
    self.monitoringTask = Task { [weak self] in
      await withDiscardingTaskGroup { group in
        group.addTask {
          guard let events = await self?.spaceMonitor.events() else {
            return
          }

          for await event in events {
            await self?.handleSpaceEvent(event)
          }
        }

        group.addTask {
          for await notification in NSWorkspace.shared.notificationCenter.notifications(
            named: NSWorkspace.didTerminateApplicationNotification
          ) {
            guard
              let processIdentifier =
                (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?
                .processIdentifier
            else {
              continue
            }

            await self?.handleAppTerminated(processIdentifier: processIdentifier)
          }
        }
      }
    }

    scheduleRefresh()
  }

  deinit {
    monitoringTask?.cancel()
    refreshTask?.cancel()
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
    switch event {
    case .spacesChanged: scheduleRefresh()
    case .mainScreenChanged: self.mainScreenDisplayIdentifier = NSScreen.main?.displayIdentifier
    case .currentSpaceChanged(let spaceID): handleCurrentSpaceChanged(spaceID: spaceID)
    case .windowAdded(let windowID, let spaceID): handleWindowAdded(windowID: windowID, spaceID: spaceID)
    case .windowRemoved(let windowID, let spaceID): handleWindowRemoved(windowID: windowID, spaceID: spaceID)
    }
  }

  private func handleAppTerminated(processIdentifier: pid_t) {
    guard trackedApps[processIdentifier] != nil else {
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
  private var hostingView: PassthroughHostingView<SpaceIndicatorView>?
  private var statusItem: NSStatusItem?
  private var lastReportedWidth: CGFloat = .zero

  init(spaceIndicatorModel: SpaceIndicatorModel) {
    self.spaceIndicatorModel = spaceIndicatorModel

    let spaceIndicatorView = SpaceIndicatorView(
      model: spaceIndicatorModel,
      onWidthChange: { [weak self] width in
        self?.setStatusItemWidth(to: width)
      }
    )
    let hostingView = PassthroughHostingView(rootView: spaceIndicatorView)
    let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    statusItem.autosaveName = Self.autosaveName
    statusItem.behavior = .terminationOnRemoval
    statusItem.button?.target = self
    statusItem.button?.action = #selector(openMissionControl)
    statusItem.button?.addSubview(hostingView)

    self.hostingView = hostingView
    self.statusItem = statusItem
  }

  func logDiagnosticReport() {
    Log.info(
      """
      Diagnostic report:
        Started: \(startDate.formatted(.dateTime))
        Status item present: \(statusItem != nil)
        Status item visible: \(statusItem.map { "\($0.isVisible)" } ?? "<none>")
        Last reported width: \(lastReportedWidth)
      \(spaceIndicatorModel.diagnosticReport().map { "  \($0)" }.joined(separator: "\n"))
      """
    )
  }

  func toggleVisibility() {
    statusItem?.isVisiblePreservingPosition.toggle()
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
    guard self.lastReportedWidth != width, let hostingView, let statusItemButton = statusItem?.button else {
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
  private var statusItemManager: StatusItemManager?

  func applicationDidFinishLaunching(_ notification: Notification) {
    do {
      let skyLightFramework = try SkyLightFramework()
      let spaceMonitor = try SpaceMonitor(skyLightFramework: skyLightFramework)
      let spaceIndicatorModel = SpaceIndicatorModel(spaceMonitor: spaceMonitor, skyLightFramework: skyLightFramework)

      self.statusItemManager = StatusItemManager(spaceIndicatorModel: spaceIndicatorModel)
    } catch {
      Log.error(error.localizedDescription)
      exit(EXIT_FAILURE)
    }
  }

  func applicationWillTerminate(_ notification: Notification) {
    self.statusItemManager = nil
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
