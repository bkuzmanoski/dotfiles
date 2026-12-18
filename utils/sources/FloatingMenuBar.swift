// Shared: Accessibility Agent CGEvent EventTap Log Permission

import AppKit

private enum Configuration {
  static let subsystem = "industries.britown.FloatingMenuBar"
  static let modifierKey = CGEventFlags.maskCommand
  static let submenuImageTopLevelTitles: [String: Set<String>] = [
    "com.google.Chrome": ["Bookmarks"]
  ]
  static let minimumMenuWidth: CGFloat = 160.0
}

@MainActor
private final class ApplicationMenu {
  enum Error: Swift.Error, LocalizedError {
    case failedToRetrieveMenuBarElement(application: NSRunningApplication, underlyingError: any Swift.Error)
    case failedToBuildMenu(application: NSRunningApplication, underlyingError: any Swift.Error)

    var errorDescription: String? {
      switch self {
      case .failedToRetrieveMenuBarElement(let application, let underlyingError):
        "Failed to retrieve menu bar element for \(application.localizedName.map { "'\($0)'" } ?? "active application"): \(underlyingError.localizedDescription)"

      case .failedToBuildMenu(let application, let underlyingError):
        "Failed to build menu for \(application.localizedName.map { "'\($0)'" } ?? "active application"): \(underlyingError.localizedDescription)"
      }
    }
  }

  private struct MenuItemAttributes {
    let title: String
    let isEnabled: Bool
    let commandCharacter: String?
    let commandModifiers: UInt32?
    let markCharacter: String?
    let children: [AXUIElement]?
  }

  private static let mainApplicationMenuItemFont = NSFont.boldSystemFont(ofSize: NSFont.systemFontSize)

  static func popUp(at location: NSPoint, minimumWidth: CGFloat? = nil) throws {
    try Permission.systemAndAppProtectionOverride.ensureGranted()

    guard let application = NSWorkspace.shared.menuBarOwningApplication else {
      return
    }

    let menuBarElement: AXUIElement?

    do {
      menuBarElement = try AXUIElement.element(for: application.processIdentifier).value(for: .menuBar) as AXUIElement
    } catch {
      throw Error.failedToRetrieveMenuBarElement(application: application, underlyingError: error)
    }

    do {
      guard
        let menuBarElement,
        let applicationMenu = try buildMenu(
          from: menuBarElement,
          shouldSkipFirstChild: true,
          submenuImageTopLevelTitles: Configuration.submenuImageTopLevelTitles[
            application.bundleIdentifier ?? "",
            default: []
          ],
          shouldShowSubmenuImages: false,
          minimumWidth: minimumWidth
        ),
        let mainApplicationMenuItem = applicationMenu.items.first
      else {
        return
      }

      mainApplicationMenuItem.attributedTitle = NSAttributedString(
        string: mainApplicationMenuItem.title,
        attributes: [.font: mainApplicationMenuItemFont]
      )
      applicationMenu.popUp(positioning: nil, at: location, in: nil)
    } catch {
      throw Error.failedToBuildMenu(application: application, underlyingError: error)
    }
  }

  private static func buildMenu(
    from element: AXUIElement,
    shouldSkipFirstChild: Bool = false,
    submenuImageTopLevelTitles: Set<String>,
    shouldShowSubmenuImages: Bool,
    minimumWidth: CGFloat?
  ) throws -> NSMenu? {
    var menuItemElements = try element.children()

    guard !menuItemElements.isEmpty else {
      return nil
    }

    if shouldSkipFirstChild {
      menuItemElements.removeFirst()
    }

    var menuItems: [NSMenuItem] = []
    menuItems.reserveCapacity(menuItemElements.count)

    for menuItemElement in menuItemElements {
      guard
        let menuItemAttributes = try extractMenuItemAttributes(from: menuItemElement),
        let menuItem = try buildMenuItem(
          from: menuItemAttributes,
          element: menuItemElement,
          previousMenuItem: menuItems.last,
          submenuImageTopLevelTitles: submenuImageTopLevelTitles,
          shouldShowSubmenuImages: shouldShowSubmenuImages,
          minimumWidth: minimumWidth
        )
      else {
        continue
      }

      menuItems.append(menuItem)
    }

    let menu = NSMenu()
    menu.autoenablesItems = false
    menu.items = menuItems

    if let minimumWidth {
      menu.minimumWidth = minimumWidth
    }

    return menu
  }

  private static func extractMenuItemAttributes(from element: AXUIElement) throws -> MenuItemAttributes? {
    guard
      let attributeValues = try element.values(for: [
        .title,
        .role,
        .enabled,
        .menuItemMarkCharacter,
        .menuItemCommandCharacter,
        .menuItemCommandModifiers,
        .children
      ]),
      let title = attributeValues[.title] as? String,
      let role = attributeValues[.role] as? String,
      role == NSAccessibility.Role.menuBarItem.rawValue || role == NSAccessibility.Role.menuItem.rawValue
    else {
      return nil
    }

    return MenuItemAttributes(
      title: title,
      isEnabled: attributeValues[.enabled] as? Bool ?? true,
      commandCharacter: attributeValues[.menuItemCommandCharacter] as? String,
      commandModifiers: attributeValues[.menuItemCommandModifiers] as? UInt32,
      markCharacter: attributeValues[.menuItemMarkCharacter] as? String,
      children: attributeValues[.children] as? [AXUIElement]
    )
  }

  private static func buildMenuItem(
    from menuItemAttributes: MenuItemAttributes,
    element: AXUIElement,
    previousMenuItem: NSMenuItem?,
    submenuImageTopLevelTitles: Set<String>,
    shouldShowSubmenuImages: Bool,
    minimumWidth: CGFloat?
  ) throws -> NSMenuItem? {
    if menuItemAttributes.title.isEmpty {
      return NSMenuItem.separator()
    }

    let keyEquivalent = menuItemAttributes.commandCharacter?.lowercased() ?? ""
    let keyEquivalentModifierMask =
      keyEquivalent.isEmpty
      ? []
      : NSEvent.ModifierFlags(
        axMenuItemModifiers: AXMenuItemModifiers(rawValue: menuItemAttributes.commandModifiers ?? 0)
      )

    if let previousMenuItem,
      previousMenuItem.title == menuItemAttributes.title,
      previousMenuItem.keyEquivalent == keyEquivalent,
      previousMenuItem.keyEquivalentModifierMask == keyEquivalentModifierMask
    {
      return nil
    }

    let (isAlternate, keyEquivalentModifierMaskOverride) = alternateMenuItemConfiguration(
      title: menuItemAttributes.title,
      keyEquivalent: keyEquivalent,
      keyEquivalentModifierMask: keyEquivalentModifierMask,
      previousMenuItem: previousMenuItem
    )
    let menuItem = NSMenuItem(title: menuItemAttributes.title, action: nil, keyEquivalent: "")
    menuItem.representedObject = element
    menuItem.isEnabled = menuItemAttributes.isEnabled
    menuItem.keyEquivalent = keyEquivalent
    menuItem.keyEquivalentModifierMask = keyEquivalentModifierMaskOverride ?? keyEquivalentModifierMask
    menuItem.isAlternate = isAlternate

    switch menuItemAttributes.markCharacter {
    case "✓": menuItem.state = .on
    case "-": menuItem.state = .mixed
    default: menuItem.state = .off
    }

    if let submenuElement = menuItemAttributes.children?.first {
      if shouldShowSubmenuImages {
        menuItem.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        menuItem.preferredImageVisibility = .visible
      }

      menuItem.submenu = try buildMenu(
        from: submenuElement,
        submenuImageTopLevelTitles: submenuImageTopLevelTitles,
        shouldShowSubmenuImages: shouldShowSubmenuImages
          || submenuImageTopLevelTitles.contains(menuItemAttributes.title),
        minimumWidth: minimumWidth
      )
    } else {
      menuItem.target = self
      menuItem.action = #selector(menuItemAction(_:))
    }

    return menuItem
  }

  private static func alternateMenuItemConfiguration(
    title: String,
    keyEquivalent: String,
    keyEquivalentModifierMask: NSEvent.ModifierFlags,
    previousMenuItem: NSMenuItem?
  ) -> (isAlternate: Bool, keyEquivalentModifierMaskOverride: NSEvent.ModifierFlags?) {
    guard
      keyEquivalent == previousMenuItem?.keyEquivalent,
      let previousTitle = previousMenuItem?.title,
      let previousKeyEquivalentModifierMask = previousMenuItem?.keyEquivalentModifierMask
    else {
      return (false, nil)
    }

    if !previousKeyEquivalentModifierMask.isEmpty,
      keyEquivalentModifierMask.isSuperset(of: previousKeyEquivalentModifierMask)
    {
      return (true, nil)
    } else if title.hasPrefix(previousTitle) {
      return (true, .option)
    }

    return (false, nil)
  }

  @objc private static func menuItemAction(_ sender: NSMenuItem) {
    guard
      let representedObject = sender.representedObject,
      CFGetTypeID(representedObject as CFTypeRef) == AXUIElementGetTypeID()
    else {
      return
    }

    DispatchQueue.main.async {
      do {
        try (representedObject as! AXUIElement).performAction(.press)
      } catch {
        Log.error(error.localizedDescription)
      }
    }
  }
}

@MainActor
private final class FloatingMenuBarController: AgentController {
  private let eventTap: EventTap

  init() throws {
    self.eventTap = try EventTap(location: .cgSessionEventTap, filtering: [.rightMouseDown])

    eventTap.eventHandler = { event in
      Self.handleEvent(event)
    }
    eventTap.isEnabled = true
  }

  func diagnosticLines() -> [String] {
    return [Permission.systemAndAppProtectionOverride.diagnosticLine] + eventTap.diagnosticLines
  }

  private static func handleEvent(_ event: CGEvent) -> Bool {
    switch event.type {
    case .rightMouseDown where event.flags.intersection(CGEventFlags.modifierFlagsMask) == Configuration.modifierKey:
      do {
        try ApplicationMenu.popUp(at: NSEvent.mouseLocation, minimumWidth: Configuration.minimumMenuWidth)
      } catch {
        Log.error(error.localizedDescription)
      }

      return true

    default:
      return false
    }
  }
}

@main
enum FloatingMenuBar {
  static func main() {
    Agent.run(subsystem: Configuration.subsystem, activationPolicy: .prohibited) {
      AXUIElement.setGlobalMessagingTimeout(seconds: 1.0)
      return try FloatingMenuBarController()
    }
  }
}
