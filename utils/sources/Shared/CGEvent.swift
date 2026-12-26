import AppKit

extension CGEventFlags {
  static let modifierFlagsMask: CGEventFlags = [.maskControl, .maskAlternate, .maskShift, .maskCommand]
  static let maskLeftCommand = CGEventFlags(rawValue: 0x08)
  static let maskRightCommand = CGEventFlags(rawValue: 0x10)

  // Ordered as macOS displays modifiers in menus.
  private static let modifierKeySymbolTable: [(flag: CGEventFlags, symbol: String)] = [
    (.maskSecondaryFn, "fn"),
    (.maskControl, "⌃"),
    (.maskAlternate, "⌥"),
    (.maskShift, "⇧"),
    (.maskCommand, "⌘")
  ]

  var modifierKeySymbols: String { Self.modifierKeySymbolTable.filter { contains($0.flag) }.map(\.symbol).joined() }
}

extension CGEventType {
  static let systemDefined = CGEventType(rawValue: 14)!
  static let gesture = CGEventType(rawValue: 29)!
  static let dockControl = CGEventType(rawValue: 30)!
}

private extension CGEventField {
  static let cgsEventType = CGEventField(rawValue: 55)!
  static let gestureHIDType = CGEventField(rawValue: 110)!
  static let gestureZoomValue = CGEventField(rawValue: 113)!
  static let gesturePhase = CGEventField(rawValue: 132)!
}

enum IOHIDEventType: UInt32 {
  case zoom = 8
  case velocity = 9
  case dockSwipe = 23
}

enum IOHIDGestureMotion: UInt16 {
  case horizontal = 1
}

extension CGEvent {
  var eventSourceUserData: Int64 {
    get { getIntegerValueField(.eventSourceUserData) }
    set { self.setIntegerValueField(.eventSourceUserData, value: newValue) }
  }

  var keyboardEventKeycode: CGKeyCode {
    get { CGKeyCode(getIntegerValueField(.keyboardEventKeycode)) }
    set { self.setIntegerValueField(.keyboardEventKeycode, value: Int64(newValue)) }
  }

  var keyboardEventAutorepeat: Bool {
    get { getIntegerValueField(.keyboardEventAutorepeat) != 0 }
    set { self.setIntegerValueField(.keyboardEventAutorepeat, value: newValue ? 1 : 0) }
  }

  var mouseEventSubtype: NSEvent.EventSubtype? {
    guard let mouseEventSubtypeRawValue = Int16(exactly: getIntegerValueField(.mouseEventSubtype)) else {
      return nil
    }

    return NSEvent.EventSubtype(rawValue: mouseEventSubtypeRawValue)
  }

  var scrollPhase: CGScrollPhase? {
    get {
      guard let scrollPhaseRawValue = UInt32(exactly: getIntegerValueField(.scrollWheelEventScrollPhase)) else {
        return nil
      }

      return CGScrollPhase(rawValue: scrollPhaseRawValue)
    }

    set {
      if let newValue {
        self.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(newValue.rawValue))
      }
    }
  }

  var scrollWheelEventPointDeltaAxis1: Int64 {
    get { getIntegerValueField(.scrollWheelEventPointDeltaAxis1) }
    set { self.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: newValue) }
  }

  var cgsEventType: CGEventType? {
    get {
      guard let rawValue = UInt32(exactly: getIntegerValueField(.cgsEventType)) else {
        return nil
      }

      return CGEventType(rawValue: rawValue)
    }

    set {
      if let newValue {
        self.setIntegerValueField(.cgsEventType, value: Int64(newValue.rawValue))
      }
    }
  }

  var gestureHIDType: IOHIDEventType? {
    get {
      guard let rawValue = UInt32(exactly: getIntegerValueField(.gestureHIDType)) else {
        return nil
      }

      return IOHIDEventType(rawValue: rawValue)
    }

    set {
      if let newValue {
        self.setIntegerValueField(.gestureHIDType, value: Int64(newValue.rawValue))
      }
    }
  }

  var gesturePhase: CGGesturePhase? {
    get {
      guard let rawValue = UInt32(exactly: getIntegerValueField(.gesturePhase)) else {
        return nil
      }

      return CGGesturePhase(rawValue: rawValue)
    }

    set {
      if let newValue {
        self.setIntegerValueField(.gesturePhase, value: Int64(newValue.rawValue))
      }
    }
  }

  var gestureZoomValue: Double {
    get { getDoubleValueField(.gestureZoomValue) }
    set { self.setDoubleValueField(.gestureZoomValue, value: newValue) }
  }
}

struct KeyStroke {
  private let keyDownEvent: CGEvent
  private let keyUpEvent: CGEvent

  init?(keyCode: CGKeyCode, modifierFlags: CGEventFlags) {
    guard
      let keyDownEvent = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true),
      let keyUpEvent = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: false)
    else {
      return nil
    }

    keyDownEvent.flags = modifierFlags
    keyUpEvent.flags = modifierFlags

    self.keyDownEvent = keyDownEvent
    self.keyUpEvent = keyUpEvent
  }

  func post(tap tapLocation: CGEventTapLocation) {
    keyDownEvent.post(tap: tapLocation)
    keyUpEvent.post(tap: tapLocation)
  }
}
