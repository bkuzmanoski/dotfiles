// Shared: Agent CGEvent EventTap Permission

import AppKit
import Carbon.HIToolbox

private enum Configuration {
  static let subsystem = "industries.britown.RightCommandHotkeys"
  static let hotkeyMappings = [
    CGKeyCode(kVK_ANSI_L): CGKeyCode(kVK_LeftArrow),
    CGKeyCode(kVK_ANSI_Quote): CGKeyCode(kVK_RightArrow),
    CGKeyCode(kVK_ANSI_P): CGKeyCode(kVK_UpArrow),
    CGKeyCode(kVK_ANSI_Semicolon): CGKeyCode(kVK_DownArrow),
    CGKeyCode(kVK_Return): CGKeyCode(kVK_Return)
  ]
}

@MainActor
private final class HotkeyManager: AgentController {
  private let hotkeyMappings: [CGKeyCode: CGKeyCode]
  private let eventTap: EventTap
  private var activeHotkeys: [CGKeyCode: CGKeyCode] = [:]

  init(hotkeyMappings: [CGKeyCode: CGKeyCode]) throws {
    self.hotkeyMappings = hotkeyMappings
    self.eventTap = try EventTap(location: .cgSessionEventTap, filtering: [.keyDown, .keyUp])

    eventTap.eventHandler = { [weak self] event in
      self?.handleEvent(event) ?? false
    }

    eventTap.interruptionHandler = { [weak self] in
      self?.releaseStaleHotkeys()
    }

    eventTap.isEnabled = true
  }

  isolated deinit {
    releaseHotkeys { _ in true }
  }

  func diagnosticLines() -> [String] {
    return
      [Permission.systemAndAppProtectionOverride.diagnosticLine]
      + eventTap.diagnosticLines
      + [
        "Active hotkeys: \(activeHotkeys.count)",
        "Mapped hotkeys: \(hotkeyMappings.count)"
      ]
  }

  private func handleEvent(_ event: CGEvent) -> Bool {
    let keyCode = event.keyboardEventKeycode
    let isKeyDown = event.type == .keyDown

    let mappedKeyCode: CGKeyCode

    if !isKeyDown, let activeMappedKeyCode = activeHotkeys[keyCode] {
      activeHotkeys[keyCode] = nil
      mappedKeyCode = activeMappedKeyCode

    } else if isKeyDown, event.flags.contains(.maskRightCommand), let configuredMappedKeyCode = hotkeyMappings[keyCode]
    {
      activeHotkeys[keyCode] = configuredMappedKeyCode
      mappedKeyCode = configuredMappedKeyCode

    } else {
      return false
    }

    return postMappedKeyEvent(keyCode: mappedKeyCode, isKeyDown: isKeyDown, modifierFlags: event.flags)
  }

  private func releaseStaleHotkeys() {
    releaseHotkeys { !CGEventSource.keyState(.combinedSessionState, key: $0) }
  }

  private func releaseHotkeys(where shouldRelease: (CGKeyCode) -> Bool) {
    let modifierFlags = CGEventSource.flagsState(.combinedSessionState)

    for (keyCode, mappedKeyCode) in activeHotkeys where shouldRelease(keyCode) {
      activeHotkeys[keyCode] = nil
      postMappedKeyEvent(keyCode: mappedKeyCode, isKeyDown: false, modifierFlags: modifierFlags)
    }
  }

  @discardableResult
  private func postMappedKeyEvent(keyCode: CGKeyCode, isKeyDown: Bool, modifierFlags: CGEventFlags) -> Bool {
    guard let mappedEvent = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: isKeyDown) else {
      return false
    }

    var mappedModifierFlags = modifierFlags

    mappedModifierFlags.remove(.maskRightCommand)

    if !modifierFlags.contains(.maskLeftCommand) {
      mappedModifierFlags.remove(.maskCommand)
    }

    mappedEvent.flags = mappedModifierFlags
    mappedEvent.post(tap: .cghidEventTap)

    return true
  }
}

@main
enum RightCommandHotkeys {
  static func main() {
    Agent.run(subsystem: Configuration.subsystem, activationPolicy: .prohibited) {
      return try HotkeyManager(hotkeyMappings: Configuration.hotkeyMappings)
    }
  }
}
