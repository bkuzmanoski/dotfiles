// Shared: Accessibility Agent CGEvent EventTap Log Permission

import AppKit
import Carbon.HIToolbox

private enum Configuration {
  static let subsystem = "industries.britown.LineDeleteShim"
  static let targetBundleIdentifiers: Set<String> = ["com.raycast.macos"]
}

@MainActor
private final class LineDeleteManager: AgentController {
  private static let synthesizedEventMarker: Int64 = 0x4c44_4744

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

  func diagnosticLines() -> [String] {
    return
      [Permission.systemAndAppProtectionOverride.diagnosticLine]
      + eventTap.diagnosticLines
      + [
        "Target application focused: \(isTargetApplicationFocused)",
        "Handling Delete press: \(isHandlingDeletePress)",
        "Target bundle identifiers: \(targetBundleIdentifiers.sorted().joined(separator: ", "))"
      ]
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
    guard postKeyPress(virtualKey: CGKeyCode(kVK_LeftArrow), modifierFlags: [.maskCommand, .maskShift]) else {
      Log.error("Failed to synthesize selection key press.")
      return false
    }

    guard postKeyPress(virtualKey: CGKeyCode(kVK_Delete), modifierFlags: []) else {
      Log.error("Failed to synthesize delete key press.")
      return false
    }

    return true
  }

  private static func postKeyPress(virtualKey: CGKeyCode, modifierFlags: CGEventFlags) -> Bool {
    let events = [true, false].compactMap { isKeyDown in
      CGEvent(keyboardEventSource: nil, virtualKey: virtualKey, keyDown: isKeyDown)
    }

    guard events.count == 2 else {
      return false
    }

    for event in events {
      event.flags = modifierFlags
      event.eventSourceUserData = synthesizedEventMarker
      event.post(tap: .cghidEventTap)
    }

    return true
  }
}

@main
enum LineDeleteShim {
  static func main() {
    Agent.run(subsystem: Configuration.subsystem, activationPolicy: .prohibited) {
      AXUIElement.setGlobalMessagingTimeout(seconds: 0.05)
      return try LineDeleteManager(targetBundleIdentifiers: Configuration.targetBundleIdentifiers)
    }
  }
}
