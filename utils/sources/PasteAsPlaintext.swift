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
      let pasteKeyDown = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
      let pasteKeyUp = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false)
    else {
      Log.error("Failed to create CGEvent for paste action.")
      exit(EXIT_FAILURE)
    }

    pasteKeyDown.flags = .maskCommand
    pasteKeyUp.flags = .maskCommand

    let preservedItems = pasteboardItems.map { item -> NSPasteboardItem in
      let preservedItem = NSPasteboardItem()

      for itemType in item.types {
        if let data = item.data(forType: itemType) {
          preservedItem.setData(data, forType: itemType)
        }
      }

      return preservedItem
    }

    pasteboard.clearContents()
    pasteboard.setString(plaintext, forType: .string)

    pasteKeyDown.post(tap: .cghidEventTap)
    pasteKeyUp.post(tap: .cghidEventTap)

    let isPermissionGranted = Permission.systemAndAppProtectionOverride.isGranted

    if isPermissionGranted {
      Thread.sleep(forTimeInterval: 0.1)
    }

    pasteboard.clearContents()
    pasteboard.writeObjects(preservedItems)

    guard isPermissionGranted else {
      Log.error(Permission.NotGrantedError(permission: .systemAndAppProtectionOverride).localizedDescription)
      exit(EXIT_FAILURE)
    }
  }
}
