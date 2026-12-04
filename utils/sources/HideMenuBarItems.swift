// Shared: Agent FixedPointFormatStyle Log NSStatusItem

import AppKit
import System

enum Configuration {
  static let subsystem = "industries.britown.HideMenuBarItems"
}

enum MenuBarAgentPreferences {
  enum Error: Swift.Error, LocalizedError {
    case permissionDenied(path: String)
    case notReadable(path: String, underlyingError: any Swift.Error)

    var errorDescription: String? {
      switch self {
      case .permissionDenied(let path):
        "MenuBarAgent preferences not readable (Full Disk Access not granted): \(path)"

      case .notReadable(let path, let underlyingError):
        "Failed to read MenuBarAgent preferences at '\(path)': \(underlyingError)"
      }
    }
  }

  private static let url = URL.homeDirectory.appending(
    path: "Library/Group Containers/com.apple.MenuBar/Library/Preferences/com.apple.MenuBar.plist"
  )

  static func ensureReadable() throws(Error) {
    let path = url.path(percentEncoded: false)

    do {
      try FileDescriptor.open(FilePath(path), .readOnly).close()

    } catch Errno.noSuchFileOrDirectory {
      // MenuBarAgent may not have written the file yet; `position(of:)` handles its absence gracefully.
      return

    } catch Errno.notPermitted, Errno.permissionDenied {
      throw .permissionDenied(path: path)

    } catch {
      throw .notReadable(path: path, underlyingError: error)
    }
  }

  static func position(of statusItem: NSStatusItem) -> Double? {
    // Read from the file directly, as CFPreferences caches a domain as missing if MenuBarAgent hasn't written it yet.
    guard
      let autosaveName = statusItem.autosaveName,
      let data = try? Data(contentsOf: url),
      let preferences = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
      let positions = preferences["TrailingItemPreferredPositions"] as? [String: Double]
    else {
      return nil
    }

    return positions["status:\(ProcessInfo.processInfo.processName)::\(autosaveName)"]
  }
}

@MainActor
final class MenuBarItemManager {
  var hasSavedBoundaryPosition: Bool { MenuBarAgentPreferences.position(of: boundaryStatusItem) != nil }

  private static let positionIncrement = 0.1

  private let startDate = Date.now
  private let boundaryStatusItem: NSStatusItem
  private var spacerStatusItems: [NSStatusItem] = []
  private var screenParametersObservationTask: Task<Void, Never>?
  private var isHidingItems = false

  private var hidingStatusItemLength: CGFloat? {
    // MenuBarAgent ignores a status item whose window is wider than half the display width.
    let length = ((NSScreen.screens.map(\.frame.width).min() ?? 0) / 2).rounded(.down)
    return length > 0 ? length : nil
  }

  init() throws {
    try MenuBarAgentPreferences.ensureReadable()

    let boundaryStatusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    boundaryStatusItem.behavior = .terminationOnRemoval
    boundaryStatusItem.button?.alphaValue = 0.5

    self.boundaryStatusItem = boundaryStatusItem

    boundaryStatusItem.button?.target = self
    boundaryStatusItem.button?.action = #selector(hideItems)

    showItems()

    self.screenParametersObservationTask = Task { [weak self] in
      for await _ in NotificationCenter.default.notifications(
        named: NSApplication.didChangeScreenParametersNotification
      ) {
        guard let self else {
          break
        }

        guard isHidingItems else {
          continue
        }

        hideItems()
      }
    }
  }

  isolated deinit {
    screenParametersObservationTask?.cancel()
    removeSpacerStatusItems()
    NSStatusBar.system.removeStatusItem(boundaryStatusItem)
  }

  func showItems() {
    self.isHidingItems = false

    removeSpacerStatusItems()

    boundaryStatusItem.length = NSStatusItem.variableLength
    boundaryStatusItem.button?.title = "􂉏"
    boundaryStatusItem.button?.isEnabled = true
  }

  @objc func hideItems() {
    self.isHidingItems = true

    guard let hidingStatusItemLength else {
      return
    }

    boundaryStatusItem.button?.title = ""
    boundaryStatusItem.button?.isEnabled = false

    let spacerStatusItemCount = spacerStatusItemCount(forLength: hidingStatusItemLength)

    guard spacerStatusItems.count != spacerStatusItemCount else {
      widenStatusItems(to: hidingStatusItemLength)
      return
    }

    removeSpacerStatusItems()

    // MenuBarAgent only saves a position for the boundary item once it has been placed, so it may be missing at first.
    if let boundaryStatusItemPosition = MenuBarAgentPreferences.position(of: boundaryStatusItem) {
      addSpacerStatusItems(count: spacerStatusItemCount, besideBoundaryAt: boundaryStatusItemPosition)
    } else {
      Log.error("Failed to add spacer status items (no MenuBarAgent position for the boundary status item).")
    }

    widenStatusItems(to: hidingStatusItemLength)
  }

  func toggleItemVisibility() {
    isHidingItems ? showItems() : hideItems()
  }

  func logDiagnosticReport() {
    Log.info(
      """
      Diagnostic report:
        Started: \(startDate.formatted(.dateTime))
        Menu Bar items hidden: \(isHidingItems)
        Boundary status item visible: \(boundaryStatusItem.isVisible)
        Boundary status item length: \(boundaryStatusItem.length)
        Boundary status item window width: \(boundaryStatusItem.button?.window?.frame.width ?? 0)
        Boundary status item MenuBarAgent position: \(MenuBarAgentPreferences.position(of: boundaryStatusItem).map(\.description) ?? "<unavailable>")
        Spacer status items: \(spacerStatusItems.map { "\($0.autosaveName ?? "<none>") (\($0.button?.window?.frame.width ?? 0))" }.joined(separator: ", "))
      """
    )
  }

  private func spacerStatusItemCount(forLength length: CGFloat) -> Int {
    // Enough spacers to span the widest display alongside the boundary item.
    return max(Int(((NSScreen.screens.map(\.frame.width).max() ?? 0) / length).rounded(.up)) - 1, 1)
  }

  private func makeSpacerStatusItem(autosaveName: String, preferredPosition: Double) -> NSStatusItem {
    // Written before `autosaveName` is set so MenuBarAgent applies it; the name encodes the position because
    // MenuBarAgent ignores preferred positions for names it has already seen.
    UserDefaults.standard.set(preferredPosition, forKey: NSStatusItem.preferredPositionKey(for: autosaveName))

    let spacerStatusItem = NSStatusBar.system.statusItem(withLength: 1)
    spacerStatusItem.autosaveName = autosaveName
    spacerStatusItem.behavior = .terminationOnRemoval
    spacerStatusItem.button?.isEnabled = false

    return spacerStatusItem
  }

  private func addSpacerStatusItems(count: Int, besideBoundaryAt boundaryStatusItemPosition: Double) {
    for index in 0..<count {
      let preferredPosition = boundaryStatusItemPosition + Double(index + 1) * Self.positionIncrement
      let autosaveName = "Spacer-\(preferredPosition.formatted(.fixedPoint(fractionLength: 1)))-\(index)"
      let spacerStatusItem = makeSpacerStatusItem(autosaveName: autosaveName, preferredPosition: preferredPosition)

      self.spacerStatusItems.append(spacerStatusItem)
    }
  }

  private func widenStatusItems(to length: CGFloat) {
    for statusItem in [boundaryStatusItem] + spacerStatusItems {
      setLength(of: statusItem, to: length)
    }
  }

  private func setLength(of statusItem: NSStatusItem, to length: CGFloat) {
    statusItem.length = length

    // Compensate for button padding so the window width doesn't exceed the half-display limit.
    if let windowWidth = statusItem.button?.window?.frame.width, windowWidth > length {
      statusItem.length -= windowWidth - length
    }
  }

  private func removeSpacerStatusItems() {
    for spacerStatusItem in spacerStatusItems {
      NSStatusBar.system.removeStatusItem(spacerStatusItem)

      if let autosaveName = spacerStatusItem.autosaveName {
        UserDefaults.standard.removeObject(forKey: NSStatusItem.preferredPositionKey(for: autosaveName))
      }
    }

    self.spacerStatusItems.removeAll()
  }
}

@MainActor
final class AppDelegate: NSObject, AgentDelegate {
  private var menuBarItemManager: MenuBarItemManager?

  func applicationDidFinishLaunching(_ notification: Notification) {
    do {
      let menuBarItemManager = try MenuBarItemManager()

      // Leave items visible on first run so the boundary item can be positioned before hiding.
      if menuBarItemManager.hasSavedBoundaryPosition {
        menuBarItemManager.hideItems()
      }

      self.menuBarItemManager = menuBarItemManager
    } catch {
      Log.error(error.localizedDescription)
      exit(EXIT_FAILURE)
    }
  }

  func applicationWillTerminate(_ notification: Notification) {
    self.menuBarItemManager = nil
  }

  func handleIPCCommand(_ ipcCommand: IPCCommand) {
    switch ipcCommand {
    case .toggle: menuBarItemManager?.toggleItemVisibility()
    case .printLog: menuBarItemManager?.logDiagnosticReport()
    case .quit: NSApplication.shared.terminate(nil)
    }
  }
}

enum IPCCommand: String, AgentIPCCommand {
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
