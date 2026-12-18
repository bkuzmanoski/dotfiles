// Shared: Agent CGEvent EventTap Log Permission

import AppKit

private enum Configuration {
  static let subsystem = "industries.britown.ScrollToZoom"
  static let modifierFlags: CGEventFlags = .maskAlternate
  static let zoomSensitivity = 0.005
}

@MainActor
private final class ZoomManager: AgentController {
  private let modifierFlagsMask = CGEventFlags.modifierFlagsMask.union(.maskSecondaryFn)
  private let modifierFlags: CGEventFlags
  private let zoomSensitivity: Double
  private let eventTap: EventTap
  private var isZooming = false

  init(modifierFlags: CGEventFlags, zoomSensitivity: Double) throws {
    self.modifierFlags = modifierFlags
    self.zoomSensitivity = zoomSensitivity
    self.eventTap = try EventTap(location: .cgSessionEventTap, filtering: [.scrollWheel])

    eventTap.eventHandler = { [weak self] event in
      self?.handleEvent(event) ?? false
    }

    eventTap.interruptionHandler = { [weak self] in
      guard let self, isZooming else {
        return
      }

      self.isZooming = false

      postZoomGestureEvent(withPhase: .cancelled)
    }

    eventTap.isEnabled = true
  }

  isolated deinit {
    if isZooming {
      postZoomGestureEvent(withPhase: .cancelled)
    }
  }

  func diagnosticLines() -> [String] {
    return
      [Permission.systemAndAppProtectionOverride.diagnosticLine]
      + eventTap.diagnosticLines
      + [
        "Zooming: \(isZooming)",
        "Modifier flags: \(modifierFlags.modifierKeySymbols)",
        "Zoom sensitivity: \(zoomSensitivity)"
      ]
  }

  private func handleEvent(_ event: CGEvent) -> Bool {
    guard event.type == .scrollWheel else {
      return false
    }

    guard event.flags.intersection(modifierFlagsMask) == modifierFlags else {
      if isZooming {
        self.isZooming = false
        postZoomGestureEvent(withPhase: .cancelled)

        if event.scrollPhase == .changed {
          event.scrollPhase = .began
        }
      }

      return false
    }

    guard let scrollPhase = event.scrollPhase else {
      return false
    }

    switch scrollPhase {
    case .began where !isZooming:
      self.isZooming = true
      postZoomGestureEvent(withPhase: .began)

    case .changed:
      let wasZooming = isZooming

      if !isZooming {
        self.isZooming = true

        event.scrollPhase = .cancelled
        postZoomGestureEvent(withPhase: .began)
      }

      postZoomGestureEvent(
        withPhase: .changed,
        zoomValue: -(Double(event.scrollWheelEventPointDeltaAxis1) * zoomSensitivity)
      )

      return wasZooming

    case .cancelled where isZooming:
      self.isZooming = false
      postZoomGestureEvent(withPhase: .cancelled)

    case .ended where isZooming:
      self.isZooming = false
      postZoomGestureEvent(withPhase: .ended)

    default:
      break
    }

    return true
  }

  private func postZoomGestureEvent(withPhase phase: CGGesturePhase, zoomValue: Double = 0.0) {
    guard let event = CGEvent(source: nil) else {
      Log.error("Failed to create CGEvent for zoom gesture.")
      return
    }

    event.type = .gesture
    event.gestureHIDType = .zoom
    event.gesturePhase = phase
    event.gestureZoomValue = zoomValue
    event.post(tap: .cghidEventTap)
  }
}

@main
enum ScrollToZoom {
  static func main() {
    Agent.run(subsystem: Configuration.subsystem, activationPolicy: .prohibited) {
      return try ZoomManager(modifierFlags: Configuration.modifierFlags, zoomSensitivity: Configuration.zoomSensitivity)
    }
  }
}
