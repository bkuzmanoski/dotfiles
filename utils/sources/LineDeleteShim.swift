// Shared: Accessibility Agent CGEvent EventTap Log Permission

import AppKit
import Carbon.HIToolbox

private enum Configuration {
  static let subsystem = "industries.britown.LineDeleteShim"
  static let targetBundleIdentifiers: Set<String> = ["com.raycast.macos"]
}

@MainActor
private final class LineDeleteManager {
  private static let synthesizedEventMarker: Int64 = 0x4c44_4744

  private let startDate = Date.now
  private let targetBundleIdentifiers: Set<String>
  private let eventTap: EventTap
  private var isHandlingDeletePress = false

  private var isTargetApplicationFocused: Bool {
    do {
      guard
        let bundleIdentifier = try AXUIElement.focusedApplicationBundleIdentifier()
          ?? NSWorkspace.shared.frontmostApplication?.bundleIdentifier
      else {
        return false
      }

      return targetBundleIdentifiers.contains(bundleIdentifier)
    } catch {
      Log.error("Failed to retrieve focused application bundle identifier: \(error.localizedDescription)")
      return false
    }
  }

  init(targetBundleIdentifiers: Set<String>) throws {
    self.targetBundleIdentifiers = targetBundleIdentifiers
    self.eventTap = try EventTap(location: .cgSessionEventTap, filtering: [.keyDown, .keyUp])

    eventTap.eventHandler = { [weak self] event in
      self?.handleEvent(event) ?? false
    }

    // The release of the current press may have been missed while the tap was disabled.
    eventTap.interruptionHandler = { [weak self] in
      self?.isHandlingDeletePress = false
    }

    eventTap.isEnabled = true
  }

  func logDiagnosticReport() {
    Log.info(
      """
      Diagnostic report:
        Started: \(startDate.formatted(.dateTime))
        \(Permission.systemAndAppProtectionOverride.diagnosticLine)
        Event tap active: \(eventTap.isActive)
        Event tap Mach port valid: \(eventTap.isMachPortValid)
        Target app focused: \(isTargetApplicationFocused)
        Handling Delete press: \(isHandlingDeletePress)
        Target bundle IDs: \(targetBundleIdentifiers.sorted().joined(separator: ", "))
      """
    )
  }

  private func handleEvent(_ event: CGEvent) -> Bool {
    guard
      event.eventSourceUserData != Self.synthesizedEventMarker,
      event.keyboardEventKeycode == CGKeyCode(kVK_Delete)
    else {
      return false
    }

    guard event.type == .keyDown else {
      defer {
        self.isHandlingDeletePress = false
      }

      return isHandlingDeletePress
    }

    guard event.flags.intersection(.modifierFlagsMask) == .maskCommand else {
      self.isHandlingDeletePress = false
      return false
    }

    if !event.keyboardEventAutorepeat {
      self.isHandlingDeletePress = isTargetApplicationFocused
    }

    guard isHandlingDeletePress else {
      return false
    }

    guard Self.performKeySequence() else {
      self.isHandlingDeletePress = false
      return false
    }

    return true
  }

  private static func performKeySequence() -> Bool {
    guard postEvent(virtualKey: CGKeyCode(kVK_LeftArrow), flags: [.maskCommand, .maskShift]) else {
      Log.error("Failed to synthesize selection event.")
      return false
    }

    guard postEvent(virtualKey: CGKeyCode(kVK_Delete), flags: []) else {
      Log.error("Failed to synthesize delete event.")
      return false
    }

    return true
  }

  private static func postEvent(virtualKey: CGKeyCode, flags: CGEventFlags) -> Bool {
    let events = [true, false].compactMap { isKeyDown in
      CGEvent(keyboardEventSource: nil, virtualKey: virtualKey, keyDown: isKeyDown)
    }

    guard events.count == 2 else {
      return false
    }

    for event in events {
      event.flags = flags
      event.eventSourceUserData = synthesizedEventMarker
      event.post(tap: .cghidEventTap)
    }

    return true
  }
}

@MainActor
private final class AppDelegate: NSObject, AgentDelegate {
  private var lineDeleteManager: LineDeleteManager?

  func applicationDidFinishLaunching(_ notification: Notification) {
    AXUIElement.setGlobalMessagingTimeout(seconds: 0.05)

    do {
      self.lineDeleteManager = try LineDeleteManager(targetBundleIdentifiers: Configuration.targetBundleIdentifiers)
    } catch {
      Log.error(error.localizedDescription)
      exit(EXIT_FAILURE)
    }
  }

  func applicationWillTerminate(_ notification: Notification) {
    self.lineDeleteManager = nil
  }

  func handleIPCCommand(_ ipcCommand: IPCCommand) {
    switch ipcCommand {
    case .printLog: lineDeleteManager?.logDiagnosticReport()
    case .quit: NSApplication.shared.terminate(nil)
    }
  }
}

private enum IPCCommand: String, AgentIPCCommand {
  case printLog = "print-log"
  case quit
}

@main
enum LineDeleteShim {
  static func main() {
    Agent.run(subsystem: Configuration.subsystem, activationPolicy: .prohibited) {
      AppDelegate()
    }
  }
}
