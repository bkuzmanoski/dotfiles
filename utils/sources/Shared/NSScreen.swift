import AppKit

typealias DisplayIdentifier = String

extension NSScreen {
  static var screenContainingMouse: NSScreen? { screen(containing: NSEvent.mouseLocation) }

  var displayIdentifier: DisplayIdentifier? {
    guard
      let cgDirectDisplayID,
      let uuid = CGDisplayCreateUUIDFromDisplayID(cgDirectDisplayID)?.takeRetainedValue()
    else {
      return nil
    }

    return CFUUIDCreateString(nil, uuid) as DisplayIdentifier
  }

  // Zero when the menu bar auto-hides.
  var menuBarHeight: CGFloat { (frame.maxY - visibleFrame.maxY).clamped(to: 0...frame.height) }

  // Cocoa coordinates (bottom-left origin)  relative to `frame.origin` (independent of whether auxiliary areas use
  // global or local coordinates).
  var localNotchFrame: CGRect? {
    guard
      let leftArea = auxiliaryTopLeftArea,
      let rightArea = auxiliaryTopRightArea,
      leftArea.maxX < rightArea.minX
    else {
      return nil
    }

    return CGRect(
      x: leftArea.width,
      y: frame.height - leftArea.height,
      width: rightArea.minX - leftArea.maxX,
      height: leftArea.height
    )
  }

  // Cocoa coordinates (bottom-left origin) relative to `frame.origin`.
  var localVisibleFrame: CGRect { visibleFrame.offsetBy(dx: -frame.minX, dy: -frame.minY) }

  static func screen(containing point: CGPoint) -> NSScreen? {
    return screens.first { NSMouseInRect(point, $0.frame, false) }
  }

  static func screen(for displayID: CGDirectDisplayID) -> NSScreen? {
    return screens.first { $0.cgDirectDisplayID == displayID }
  }

  static func cocoaPoint(fromQuartz point: CGPoint) -> CGPoint {
    return flipY(point)
  }

  static func quartzPoint(fromCocoa point: CGPoint) -> CGPoint {
    return flipY(point)
  }

  private static func flipY(_ point: CGPoint) -> CGPoint {
    return CGPoint(x: point.x, y: (screens.first?.frame.height ?? 0) - point.y)
  }
}
