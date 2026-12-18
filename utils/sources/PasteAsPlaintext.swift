// Shared: Log Permission

import AppKit
import Carbon.HIToolbox

@main
enum PasteAsPlaintext {
  static func main() {
    let pasteboard = NSPasteboard.general

    guard
      let pasteboardItems = pasteboard.pasteboardItems,
      let plaintext = pasteboard.string(forType: .string)
    else {
      exit(EXIT_SUCCESS)
    }

    guard
      let pasteKeyDownEvent = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
      let pasteKeyUpEvent = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false)
    else {
      Log.error("Failed to create CGEvent for paste action.")
      exit(EXIT_FAILURE)
    }

    pasteKeyDownEvent.flags = .maskCommand
    pasteKeyUpEvent.flags = .maskCommand

    let preservedPasteboardItems = pasteboardItems.map { pasteboardItem -> NSPasteboardItem in
      let preservedPasteboardItem = NSPasteboardItem()

      for pasteboardType in pasteboardItem.types {
        if let pasteboardData = pasteboardItem.data(forType: pasteboardType) {
          preservedPasteboardItem.setData(pasteboardData, forType: pasteboardType)
        }
      }

      return preservedPasteboardItem
    }

    pasteboard.clearContents()
    pasteboard.setString(plaintext, forType: .string)

    pasteKeyDownEvent.post(tap: .cghidEventTap)
    pasteKeyUpEvent.post(tap: .cghidEventTap)

    let isPermissionGranted = Permission.systemAndAppProtectionOverride.isGranted

    if isPermissionGranted {
      Thread.sleep(forTimeInterval: 0.1)
    }

    pasteboard.clearContents()
    pasteboard.writeObjects(preservedPasteboardItems)

    guard isPermissionGranted else {
      Log.error(Permission.NotGrantedError(permission: .systemAndAppProtectionOverride).localizedDescription)
      exit(EXIT_FAILURE)
    }
  }
}
