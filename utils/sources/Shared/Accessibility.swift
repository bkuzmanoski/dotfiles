import AppKit

// swift-format-ignore: NoLeadingUnderscores
@_silgen_name("_AXUIElementGetWindow")
func _AXUIElementGetWindow(_ element: AXUIElement, _ windowID: UnsafeMutablePointer<CGWindowID>) -> AXError

extension AXUIElement {
  enum Error: Swift.Error, LocalizedError {
    case typeMismatch

    var errorDescription: String? {
      switch self {
      case .typeMismatch: "Returned value type does not match expected type."
      }
    }
  }

  static func setGlobalMessagingTimeout(seconds timeout: Float) {
    AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), timeout)
  }

  static func focusedApplicationBundleIdentifier() throws -> String? {
    var rawValue: CFTypeRef?

    try AXUIElementCopyAttributeValue(
      AXUIElementCreateSystemWide(),
      kAXFocusedApplicationAttribute as CFString,
      &rawValue
    ).throwIfFailed()

    guard let rawValue, CFGetTypeID(rawValue) == AXUIElementGetTypeID() else {
      throw Error.typeMismatch
    }

    let processIdentifier = try (rawValue as! AXUIElement).processIdentifier()

    guard processIdentifier > 0 else {
      return nil
    }

    return NSRunningApplication(processIdentifier: processIdentifier)?.bundleIdentifier
  }

  static func element(for processIdentifier: pid_t) -> AXUIElement {
    return AXUIElementCreateApplication(processIdentifier)
  }

  // Hit-tests the topmost element at `point` (global Quartz coordinates, top-left origin) across all apps.
  static func element(at point: CGPoint) throws -> AXUIElement? {
    var element: AXUIElement?

    try AXUIElementCopyElementAtPosition(
      AXUIElementCreateSystemWide(),
      Float(point.x),
      Float(point.y),
      &element
    ).throwIfFailed()

    return element
  }

  static func frame(from attributeValues: [NSAccessibility.Attribute: Any]) -> CGRect? {
    guard
      let position = attributeValues[.position],
      let size = attributeValues[.size],
      CFGetTypeID(position as CFTypeRef) == AXValueGetTypeID(),
      CFGetTypeID(size as CFTypeRef) == AXValueGetTypeID()
    else {
      return nil
    }

    var origin = CGPoint.zero
    var extent = CGSize.zero

    guard
      AXValueGetValue(position as! AXValue, .cgPoint, &origin),
      AXValueGetValue(size as! AXValue, .cgSize, &extent)
    else {
      return nil
    }

    return CGRect(origin: origin, size: extent)
  }

  func frame() throws -> CGRect {
    guard
      let attributeValues = try values(for: [.position, .size], options: .stopOnError),
      let frame = Self.frame(from: attributeValues)
    else {
      throw Error.typeMismatch
    }

    return frame
  }

  func processIdentifier() throws -> pid_t {
    var processIdentifier: pid_t = -1

    try AXUIElementGetPid(self, &processIdentifier).throwIfFailed()

    return processIdentifier
  }

  func windowID() throws -> CGWindowID {
    var windowID: CGWindowID = kCGNullWindowID

    try _AXUIElementGetWindow(self, &windowID).throwIfFailed()

    return windowID
  }

  func children() throws -> [AXUIElement] {
    var count: CFIndex = 0

    try AXUIElementGetAttributeValueCount(
      self,
      NSAccessibility.Attribute.children.rawValue as CFString,
      &count
    ).throwIfFailed()

    guard count > 0 else {
      return []
    }

    var valuesRef: CFArray?

    try AXUIElementCopyAttributeValues(
      self,
      NSAccessibility.Attribute.children.rawValue as CFString,
      0,
      count,
      &valuesRef
    ).throwIfFailed()

    return valuesRef as? [AXUIElement] ?? []
  }

  func value<T>(for attribute: NSAccessibility.Attribute, as type: T.Type = T.self) throws -> T {
    var rawValue: CFTypeRef?

    try AXUIElementCopyAttributeValue(self, attribute.rawValue as CFString, &rawValue).throwIfFailed()

    guard let value = rawValue as? T else {
      throw Error.typeMismatch
    }

    return value
  }

  func values(
    for attributes: [NSAccessibility.Attribute],
    options: AXCopyMultipleAttributeOptions = []
  ) throws -> [NSAccessibility.Attribute: Any]? {
    var rawValues: CFArray?

    try AXUIElementCopyMultipleAttributeValues(
      self,
      attributes.map { $0.rawValue as CFString } as CFArray,
      options,
      &rawValues
    ).throwIfFailed()

    return (rawValues as? [AnyObject]).map { Dictionary(uniqueKeysWithValues: zip(attributes, $0)) }
  }

  func performAction(_ action: NSAccessibility.Action) throws {
    try AXUIElementPerformAction(self, action.rawValue as CFString).throwIfFailed()
  }
}

extension AXError: @retroactive _BridgedNSError, @retroactive Error, @retroactive LocalizedError {
  public var errorDescription: String? {
    let message: String

    switch self {
    case .success: message = "Success"
    case .failure: message = "Failure"
    case .illegalArgument: message = "Illegal argument"
    case .invalidUIElement: message = "Invalid UI element"
    case .invalidUIElementObserver: message = "Invalid UI element observer"
    case .cannotComplete: message = "Cannot complete"
    case .attributeUnsupported: message = "Attribute unsupported"
    case .actionUnsupported: message = "Action unsupported"
    case .notificationUnsupported: message = "Notification unsupported"
    case .notImplemented: message = "Not implemented"
    case .notificationAlreadyRegistered: message = "Notification already registered"
    case .notificationNotRegistered: message = "Notification not registered"
    case .apiDisabled: message = "API disabled"
    case .noValue: message = "No value"
    case .parameterizedAttributeUnsupported: message = "Parameterized attribute unsupported"
    case .notEnoughPrecision: message = "Not enough precision"
    @unknown default: message = "Unknown error"
    }

    return "AXError: \(message) (\(self.rawValue))"
  }

  init?(attributeValue: Any?) {
    guard let attributeValue, CFGetTypeID(attributeValue as CFTypeRef) == AXValueGetTypeID() else {
      return nil
    }

    var error: AXError = .success

    guard AXValueGetValue(attributeValue as! AXValue, .axError, &error) else {
      return nil
    }

    self = error
  }

  func throwIfFailed() throws {
    if self != .success {
      throw self
    }
  }
}

extension NSAccessibility.Attribute {
  static let menuItemCommandCharacter = NSAccessibility.Attribute(rawValue: kAXMenuItemCmdCharAttribute)
  static let menuItemCommandModifiers = NSAccessibility.Attribute(rawValue: kAXMenuItemCmdModifiersAttribute)
  static let menuItemMarkCharacter = NSAccessibility.Attribute(rawValue: kAXMenuItemMarkCharAttribute)
}

extension NSEvent.ModifierFlags {
  init(axMenuItemModifiers: AXMenuItemModifiers) {
    self.init(
      [
        axMenuItemModifiers.contains(.shift) ? .shift : nil,
        axMenuItemModifiers.contains(.option) ? .option : nil,
        axMenuItemModifiers.contains(.control) ? .control : nil,
        axMenuItemModifiers.contains(.noCommand) ? nil : .command
      ]
      .compactMap { $0 }
    )
  }
}
