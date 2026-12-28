// Shared: Comparable NSScreen ProcessSignals SingleInstanceLock Thread

import AppKit
import System

private enum BinaryPropertyList {
  static func encode(_ value: Any) throws -> Data {
    return try PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0)
  }

  static func decode(_ data: Data) -> Any? {
    return try? PropertyListSerialization.propertyList(from: data, format: nil)
  }

  static func decodeDictionary(_ value: Any?) -> [String: Any]? {
    return (value as? Data).flatMap(decode) as? [String: Any]
  }
}

// A wallpaper selection for one space on one display, as persisted by `WallpaperAgent`.
struct WallpaperContent: Sendable, Codable, CustomStringConvertible {
  enum Appearance: String, Codable {
    case light
    case dark
  }

  struct Image: Hashable, Codable {
    enum Placement: String, Codable {
      case fill = "Crop"
      case fit = "SizeToFit"
      case stretch = "FillScreen"
      case center = "Centered"
    }

    let url: URL
    let placement: Placement
    let fillColor: Color? // `nil` when using the system default.
    let fixedAppearance: Appearance? // Non-nil when a dynamic light/dark wallpaper is pinned to one appearance.
  }

  struct Color: Hashable, Codable {
    let components: [Double]
    let colorSpacePropertyList: Data

    var cgColor: CGColor? {
      guard
        let propertyList = BinaryPropertyList.decode(colorSpacePropertyList),
        let colorSpace = CGColorSpace(propertyListPlist: propertyList as CFPropertyList),
        components.count == colorSpace.numberOfComponents + 1
      else {
        return nil
      }

      return CGColor(colorSpace: colorSpace, components: components.map { CGFloat($0) })
    }

    // Generic RGB components expected by legacy HIServices desktop picture APIs.
    var genericRGBComponents: [Double]? {
      guard
        let genericRGBColorSpace = CGColorSpace(name: Self.genericRGBColorSpaceName as CFString),
        let color = cgColor?.converted(to: genericRGBColorSpace, intent: .relativeColorimetric, options: nil)
      else {
        return nil
      }

      return color.components?.prefix(3).map { Double($0).clamped(to: 0...1) }
    }

    var convertedToGenericRGB: Color? { genericRGBComponents.flatMap { Color(genericRGBComponents: $0) } }

    // `CGColorSpace.genericRGB` is unavailable in Swift, but `WallpaperAgent` still stores its name.
    private static let genericRGBColorSpaceName = "kCGColorSpaceGenericRGB"

    // Matches the color space `WallpaperAgent` persists for colors set via legacy desktop picture APIs.
    init?(genericRGBComponents: [Double]) {
      guard
        genericRGBComponents.count >= 3,
        let colorSpacePropertyList = try? BinaryPropertyList.encode(Self.genericRGBColorSpaceName)
      else {
        return nil
      }

      self.components = genericRGBComponents.prefix(3) + [1]
      self.colorSpacePropertyList = colorSpacePropertyList
    }

    fileprivate init?(_ propertyList: Any?) {
      guard
        let propertyList = propertyList as? [String: Any],
        let components = propertyList["components"] as? [Double],
        let colorSpacePropertyList = propertyList["colorSpace"] as? Data
      else {
        return nil
      }

      self.components = components
      self.colorSpacePropertyList = colorSpacePropertyList
    }
  }

  enum Selection: Equatable {
    case image(Image)
    case color(Color, isCustom: Bool)
    case systemColor(imageURL: URL)
    case systemDefault
    case unsupported(description: String)
  }

  enum Option: String {
    case placement
    case fillColor = "color"
    case fixedAppearance = "style"
  }

  private enum Provider {
    static let prefix = "com.apple.wallpaper.choice."
    static let image = prefix + "image"
    static let dynamicSystemImage = prefix + "dynamic"
    static let imageFolder = prefix + "image-folder"
    static let color = prefix + "color"
    static let video = prefix + "aerials"
    static let systemDefault = "default"
  }

  let encodedPropertyList: Data
  let selection: Selection

  var description: String {
    switch selection {
    case .image(let image): image.url.path(percentEncoded: false)
    case .systemColor(let imageURL): "\(imageURL.deletingPathExtension().lastPathComponent) (system color)"
    case .color(let color, _): "Color \(color.components)"
    case .systemDefault: "System default"
    case .unsupported(let description): description
    }
  }

  var imageURL: URL? {
    guard case .image(let image) = selection else {
      return nil
    }

    return image.url
  }

  fileprivate static var systemDefaultPropertyList: [String: Any] {
    propertyList(provider: Provider.systemDefault, configuration: Data())
  }

  private static let optionsKey = "EncodedOptionValues"
  private static let optionValuesKey = "values"
  private static let absentValue = "$null"
  private static let systemColorsDirectoryURL = URL(
    filePath: "/System/Library/Desktop Pictures/Solid Colors",
    directoryHint: .isDirectory
  )

  init(imageURL: URL) throws {
    let configuration: [String: Any] = ["type": "imageFile", "url": ["relative": imageURL.absoluteString]]
    let propertyList = Self.propertyList(
      provider: Provider.image,
      configuration: try BinaryPropertyList.encode(configuration)
    )

    self.encodedPropertyList = try BinaryPropertyList.encode(propertyList)
    self.selection = Self.selection(from: propertyList)
  }

  init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()

    guard let content = Self(encodedPropertyList: try container.decode(Data.self)) else {
      throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid property list")
    }

    self = content
  }

  init?(encodedPropertyList: Data) {
    guard let propertyList = BinaryPropertyList.decodeDictionary(encodedPropertyList) else {
      return nil
    }

    self.init(propertyList)
  }

  fileprivate init?(_ propertyList: [String: Any]) {
    guard let encodedPropertyList = try? BinaryPropertyList.encode(propertyList) else {
      return nil
    }

    self.encodedPropertyList = encodedPropertyList
    self.selection = Self.selection(from: propertyList)
  }

  func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(encodedPropertyList)
  }

  // Treats a `nil` fill color as equal to `defaultFillColor`, as `WallpaperAgent` only persists the default fill color
  // after reapplying.
  func isEquivalent(to other: WallpaperContent, defaultFillColor: Color?) -> Bool {
    guard case .image(let image) = selection, case .image(let otherImage) = other.selection else {
      return selection == other.selection
    }

    return image.url == otherImage.url
      && image.placement == otherImage.placement
      && image.fixedAppearance == otherImage.fixedAppearance
      && (image.fillColor ?? defaultFillColor) == (otherImage.fillColor ?? defaultFillColor)
  }

  // Copies raw serialized entries for `options` from `other` without decoding their private schema, leaving all other
  // fields intact.
  func replacingOptions(_ options: some Collection<Option>, with other: WallpaperContent) -> WallpaperContent {
    guard !options.isEmpty, var propertyList = BinaryPropertyList.decodeDictionary(encodedPropertyList) else {
      return self
    }

    let otherPropertyList = BinaryPropertyList.decodeDictionary(other.encodedPropertyList) ?? [:]
    let otherOptionValues = Self.optionValues(in: otherPropertyList)

    var optionsPropertyList = BinaryPropertyList.decodeDictionary(propertyList[Self.optionsKey]) ?? [:]
    var optionValues = Self.optionValues(in: propertyList)

    for option in options {
      optionValues[option.rawValue] = otherOptionValues[option.rawValue]
    }

    optionsPropertyList[Self.optionValuesKey] = optionValues

    guard let encodedOptions = try? BinaryPropertyList.encode(optionsPropertyList) else {
      return self
    }

    propertyList[Self.optionsKey] = encodedOptions

    return WallpaperContent(propertyList) ?? self
  }

  private static func propertyList(provider: String, configuration: Data) -> [String: Any] {
    return [
      "Choices": [["Provider": provider, "Files": [Any](), "Configuration": configuration]],
      optionsKey: absentValue,
      "Shuffle": absentValue
    ]
  }

  private static func selection(from propertyList: [String: Any]) -> Selection {
    guard
      let choices = propertyList["Choices"] as? [[String: Any]],
      let choice = choices.first,
      let provider = choice["Provider"] as? String
    else {
      return .unsupported(description: "unrecognized wallpaper")
    }

    // Non-shuffle entries store `absentValue` ("$null") for `Shuffle`.
    guard choices.count == 1, !(propertyList["Shuffle"] is Data), provider != Provider.imageFolder else {
      return .unsupported(description: "photo shuffle")
    }

    let configuration = BinaryPropertyList.decodeDictionary(choice["Configuration"]) ?? [:]
    let options = optionValues(in: propertyList)

    switch provider {
    case Provider.image, Provider.dynamicSystemImage:
      return imageSelection(configuration: configuration, options: options)

    case Provider.color:
      return colorSelection(configuration: configuration, options: options)

    case Provider.systemDefault:
      return .systemDefault

    case Provider.video:
      return .unsupported(description: "video wallpaper")

    default:
      return .unsupported(description: "\(provider.replacing(Provider.prefix, with: "")) wallpaper")
    }
  }

  private static func imageSelection(configuration: [String: Any], options: [String: Any]) -> Selection {
    guard
      let urlString = (configuration["url"] as? [String: Any])?["relative"] as? String,
      let url = URL(string: urlString),
      url.isFileURL
    else {
      return .unsupported(description: "unrecognized image wallpaper")
    }

    return .image(
      Image(
        url: url,
        placement: pickerValue(options[Option.placement.rawValue]).flatMap(Image.Placement.init) ?? .fill,
        fillColor: colorValue(options[Option.fillColor.rawValue]),
        fixedAppearance: pickerValue(options[Option.fixedAppearance.rawValue]).flatMap(Appearance.init)
      )
    )
  }

  private static func colorSelection(configuration: [String: Any], options: [String: Any]) -> Selection {
    let gradientToggle = optionValue(options["shouldGenerateGradient"], kind: "toggle")

    guard gradientToggle?["isOn"] as? Bool != true else {
      return .unsupported(description: "gradient wallpaper")
    }

    switch configuration["type"] as? String {
    case "solidColor":
      if let color = Color(configuration["color"]) {
        return .color(color, isCustom: false)
      }

    case "customColor":
      if let color = colorValue(options["customColor"]) {
        return .color(color, isCustom: true)
      }

    case "systemColor":
      if let name = (configuration["systemColor"] as? [String: Any])?.keys.first {
        return .systemColor(imageURL: systemColorImageURL(named: name))
      }

    case "shuffle":
      return .unsupported(description: "color shuffle")

    default:
      break
    }

    return .unsupported(description: "unrecognized color wallpaper")
  }

  // Maps camelCase system color names to their bundled image filenames (e.g. `turquoiseGreen` -> "Turquoise Green.png").
  private static func systemColorImageURL(named name: String) -> URL {
    let title = name.replacing(/[A-Z0-9]/) { " \($0.output)" }
    return systemColorsDirectoryURL.appending(path: "\(title.prefix(1).uppercased())\(title.dropFirst()).png")
  }

  private static func optionValues(in propertyList: [String: Any]) -> [String: Any] {
    return BinaryPropertyList.decodeDictionary(propertyList[optionsKey])?[optionValuesKey] as? [String: Any] ?? [:]
  }

  private static func pickerValue(_ option: Any?) -> String? {
    return optionValue(option, kind: "picker")?["id"] as? String
  }

  private static func colorValue(_ option: Any?) -> Color? {
    return Color(optionValue(option, kind: "color")?["color"])
  }

  private static func optionValue(_ option: Any?, kind: String) -> [String: Any]? {
    return ((option as? [String: Any])?[kind] as? [String: Any])?["_0"] as? [String: Any]
  }
}

// The wallpaper and screen saver selections persisted by `WallpaperAgent`.
struct WallpaperStore {
  enum Error: Swift.Error, LocalizedError {
    case failedToLock(underlyingError: any Swift.Error)
    case timedOutWaitingForLock
    case failedToRead(underlyingError: any Swift.Error)
    case unrecognizedFormat
    case failedToWrite(underlyingError: any Swift.Error)
    case failedToSignalAgent(underlyingError: Errno)
    case rejectedByAgent

    var errorDescription: String? {
      switch self {
      case .failedToLock(let underlyingError):
        "Failed to lock wallpaper store: \(underlyingError.localizedDescription)"

      case .timedOutWaitingForLock:
        "Timed out waiting for another process to finish updating the wallpaper store."

      case .failedToRead(let underlyingError):
        "Failed to read wallpaper store: \(underlyingError.localizedDescription)"

      case .unrecognizedFormat:
        "Unrecognized wallpaper store format."

      case .failedToWrite(let underlyingError):
        "Failed to write wallpaper store: \(underlyingError.localizedDescription)"

      case .failedToSignalAgent(let underlyingError):
        "Failed to signal WallpaperAgent: \(underlyingError)"

      case .rejectedByAgent:
        "WallpaperAgent rejected the updated wallpaper store, so the change was undone."
      }
    }
  }

  // In the order `WallpaperAgent` resolves them. "Show on all Spaces" populates the first, which overrides the rest.
  enum Location: Hashable, Sendable {
    case allSpacesAndDisplays
    case space(uuid: String, displayIdentifier: DisplayIdentifier)
    case spaceDefault(uuid: String)
    case display(DisplayIdentifier)
    case systemDefault

    fileprivate var keyPath: [String] {
      switch self {
      case .allSpacesAndDisplays: [StoreKey.allSpacesAndDisplays]
      case .space(let uuid, let displayIdentifier): [StoreKey.spaces, uuid, StoreKey.displays, displayIdentifier]
      case .spaceDefault(let uuid): [StoreKey.spaces, uuid, StoreKey.spaceDefault]
      case .display(let displayIdentifier): [StoreKey.displays, displayIdentifier]
      case .systemDefault: [StoreKey.systemDefault]
      }
    }
  }

  // Every save replaces the file atomically (new inode), even when contents are unchanged.
  private struct FileVersion: Equatable {
    let fileNumber: Int?
    let modificationDate: Date?
  }

  private enum StoreKey {
    static let allSpacesAndDisplays = "AllSpacesAndDisplays"
    static let displays = "Displays"
    static let spaceDefault = "Default"
    static let spaces = "Spaces"
    static let systemDefault = "SystemDefault"
  }

  // Entries contain separate "Desktop" and "Idle" (screen saver) selections, or a single "Linked" selection for both.
  private enum EntryKey {
    static let desktop = "Desktop"
    static let idle = "Idle"
    static let linked = "Linked"
    static let content = "Content"
    static let type = "Type"
    static let lastSet = "LastSet"
    static let lastUse = "LastUse"
  }

  static let fileURL = URL.applicationSupportDirectory.appending(path: "com.apple.wallpaper/Store/Index.plist")

  // `WallpaperAgent` persists changes asynchronously (~0.2 s from System Settings; API changes are serialized and scale
  // with "Your Photos" size, ~0.6 s at 100 entries) and discards unsaved changes on termination.
  static let maximumSaveDelay: Duration = .seconds(1)

  var desktopContents: [Location: WallpaperContent] {
    Dictionary(
      uniqueKeysWithValues: locations.compactMap { location in
        desktopContent(at: location).map { (location, $0) }
      }
    )
  }

  // Non-nil when "Show on all Spaces" is enabled.
  var sharedDesktopContent: WallpaperContent? { desktopContent(at: .allSpacesAndDisplays) }

  private static let agentBundleIdentifier = "com.apple.wallpaper.agent"
  private static let agentTerminationTimeout: Duration = .seconds(1)
  private static let agentResponseTimeout: Duration = .seconds(1.5)
  private static let pollingInterval: Duration = .milliseconds(10)
  // Shared across utilities; avoids `URL.temporaryDirectory`, which varies per process.
  private static let updateLockURL = URL.homeDirectory.appending(
    path: ".cache/industries.britown.WallpaperStore/Update.lock"
  )
  // Must exceed the worst-case update duration (including agent rejection and rollback).
  private static let updateLockTimeout: Duration = .seconds(10)
  // Serializes updates within the process. `updateLockURL` does the same across processes.
  private static let updateQueue = DispatchQueue(label: "WallpaperStore")

  private static var runningAgentProcessIdentifier: pid_t? {
    // `NSRunningApplication` returns -1 when the PID is unknown, which `kill` treats as all processes.
    NSRunningApplication.runningApplications(withBundleIdentifier: agentBundleIdentifier)
      .map(\.processIdentifier)
      .first { $0 > 0 }
  }

  private static var currentFileVersion: FileVersion {
    let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path(percentEncoded: false))
    return FileVersion(
      fileNumber: attributes?[.systemFileNumber] as? Int,
      modificationDate: attributes?[.modificationDate] as? Date
    )
  }

  private static var defaultIdle: [String: Any] {
    [
      EntryKey.content: WallpaperContent.systemDefaultPropertyList,
      EntryKey.lastSet: Date.now,
      EntryKey.lastUse: Date.now
    ]
  }

  private var propertyList: [String: Any]

  private var isSystemDefault: Bool {
    !desktopContents.isEmpty && desktopContents.values.allSatisfy { $0.selection == .systemDefault }
  }

  private var locations: [Location] {
    let spaces = propertyList[StoreKey.spaces] as? [String: Any] ?? [:]
    let displays = propertyList[StoreKey.displays] as? [String: Any] ?? [:]
    let spaceLocations = spaces.flatMap { Self.spaceLocations(for: $0.key, space: $0.value) }

    return [.allSpacesAndDisplays, .systemDefault] + spaceLocations + displays.keys.map { .display($0) }
  }

  init() throws(Error) {
    let data: Data

    do {
      data = try Data(contentsOf: Self.fileURL)
    } catch {
      throw .failedToRead(underlyingError: error)
    }

    try self.init(data: data)
  }

  private init(data: Data) throws(Error) {
    guard let propertyList = BinaryPropertyList.decodeDictionary(data) else {
      throw .unrecognizedFormat
    }

    self.propertyList = propertyList
  }

  private init(propertyList: [String: Any]) {
    self.propertyList = propertyList
  }

  func resolvedDesktopContent(
    for displayIdentifier: DisplayIdentifier,
    spaceUUID: String
  ) -> (location: Location, content: WallpaperContent)? {
    let candidates: [Location] = [
      .allSpacesAndDisplays,
      .space(uuid: spaceUUID, displayIdentifier: displayIdentifier),
      .spaceDefault(uuid: spaceUUID),
      .display(displayIdentifier),
      .systemDefault
    ]

    for location in candidates {
      if let content = desktopContent(at: location) {
        return (location, content)
      }
    }

    return nil
  }

  // Updates an existing entry; no-op if no entry exists at `location`.
  mutating func setDesktopContent(_ content: WallpaperContent, at location: Location) {
    guard
      var entry = entry(at: location),
      let contentPropertyList = BinaryPropertyList.decode(content.encodedPropertyList)
    else {
      return
    }

    let previousDesktop = (entry[EntryKey.desktop] ?? entry[EntryKey.linked]) as? [String: Any]

    var desktop = previousDesktop ?? [EntryKey.lastSet: Date.now, EntryKey.lastUse: Date.now]
    desktop[EntryKey.content] = contentPropertyList

    entry[EntryKey.desktop] = desktop
    entry[EntryKey.idle] = entry[EntryKey.idle] ?? entry[EntryKey.linked]
    entry[EntryKey.linked] = nil
    entry[EntryKey.type] = entry[EntryKey.idle] == nil ? "desktop" : "individual"

    setValue(entry, at: location.keyPath)
  }

  // Enables "Show on all Spaces" with `content` while preserving per-display and per-space screen savers.
  // `WallpaperAgent` discards the store if any non-shared entry lacks a desktop or idle selection, so entries with
  // custom screen savers also receive `content`.
  mutating func setSharedDesktopContent(_ content: WallpaperContent) {
    let sharedIdle = idle(at: .allSpacesAndDisplays)

    for location in [Location.allSpacesAndDisplays, .systemDefault] where entry(at: location) == nil {
      setValue([String: Any](), at: location.keyPath)
    }

    if idle(at: .systemDefault) == nil {
      setValue(sharedIdle ?? Self.defaultIdle, at: Location.systemDefault.keyPath + [EntryKey.idle])
    }

    for location in locations {
      setDesktopContent(content, at: location)
    }

    // The shared screen saver applies everywhere, so entries that merely repeat it are redundant.
    if let sharedIdle {
      removeEntries { Self.isEquivalentIdle($0, sharedIdle) }
    }
  }

  static func backupURL(forSubsystem subsystem: String) -> URL {
    return URL.homeDirectory.appending(path: ".cache/\(subsystem)/Wallpaper Store Backup.plist")
  }

  // Suspends `WallpaperAgent`, writes `Index.plist`, and terminates it so `launchd` reloads the store without
  // overwriting changes. Discards unsaved agent state and briefly blanks the desktop.
  static func update(backingUpTo backupURL: URL, _ body: (inout WallpaperStore) -> Void) throws(Error) {
    try updateQueue.sync {
      Result { () throws(Error) in try performUpdate(backingUpTo: backupURL, body) }
    }.get()
  }

  // Runs to completion even if the calling task is cancelled, so a rejected store is always rolled back.
  static func update(
    backingUpTo backupURL: URL,
    _ body: @escaping @Sendable (inout WallpaperStore) -> Void
  ) async throws(Error) {
    try await withCheckedContinuation { continuation in
      updateQueue.async {
        continuation.resume(
          returning: Result { () throws(Error) in try performUpdate(backingUpTo: backupURL, body) }
        )
      }
    }.get()
  }

  static func waitForPendingUpdates() {
    updateQueue.sync {}
  }

  private func desktopContent(at location: Location) -> WallpaperContent? {
    guard let entry = entry(at: location) else {
      return nil
    }

    let selection = (entry[EntryKey.desktop] ?? entry[EntryKey.linked]) as? [String: Any]

    return (selection?[EntryKey.content] as? [String: Any]).flatMap { WallpaperContent($0) }
  }

  private func idle(at location: Location) -> [String: Any]? {
    let entry = entry(at: location)
    return (entry?[EntryKey.idle] ?? entry?[EntryKey.linked]) as? [String: Any]
  }

  private func entry(at location: Location) -> [String: Any]? {
    return location.keyPath.reduce(propertyList as Any?) { ($0 as? [String: Any])?[$1] } as? [String: Any]
  }

  private mutating func setValue(_ value: [String: Any], at keyPath: [String]) {
    self.propertyList = Self.dictionary(propertyList, settingValue: value, at: keyPath[...])
  }

  private mutating func removeEntries(where shouldRemove: ([String: Any]) -> Bool) {
    var displays = propertyList[StoreKey.displays] as? [String: Any] ?? [:]
    var spaces = propertyList[StoreKey.spaces] as? [String: Any] ?? [:]

    for displayIdentifier in displays.keys where idle(at: .display(displayIdentifier)).map(shouldRemove) ?? true {
      displays[displayIdentifier] = nil
    }

    for (uuid, space) in spaces {
      let hasDistinctIdle = Self.spaceLocations(for: uuid, space: space).contains { location in
        idle(at: location).map { !shouldRemove($0) } ?? false
      }

      if !hasDistinctIdle {
        spaces[uuid] = nil
      }
    }

    self.propertyList[StoreKey.displays] = displays
    self.propertyList[StoreKey.spaces] = spaces
  }

  private static func spaceLocations(for uuid: String, space: Any) -> [Location] {
    let spaceDisplays = (space as? [String: Any])?[StoreKey.displays] as? [String: Any] ?? [:]
    return [.spaceDefault(uuid: uuid)] + spaceDisplays.keys.map { .space(uuid: uuid, displayIdentifier: $0) }
  }

  private static func dictionary(
    _ dictionary: [String: Any],
    settingValue value: [String: Any],
    at keyPath: ArraySlice<String>
  ) -> [String: Any] {
    guard let key = keyPath.first else {
      return value
    }

    var dictionary = dictionary
    dictionary[key] = Self.dictionary(
      dictionary[key] as? [String: Any] ?? [:],
      settingValue: value,
      at: keyPath.dropFirst()
    )

    return dictionary
  }

  private static func isEquivalentIdle(_ idle: [String: Any], _ otherIdle: [String: Any]) -> Bool {
    // Ignores the "LastSet" and "LastUse" dates.
    guard let content = idle[EntryKey.content] as? NSDictionary, let otherContent = otherIdle[EntryKey.content] else {
      return false
    }

    return content.isEqual(otherContent)
  }

  private static func performUpdate(
    backingUpTo backupURL: URL,
    _ body: (inout WallpaperStore) -> Void
  ) throws(Error) {
    // Acquire the lock before deferring signals so a waiting process remains interruptible, then release it inside
    // `withDeferredDelivery` so it is never held across a deferred `SIGTSTP`.
    var updateLock: SingleInstanceLock? = try acquireUpdateLock()

    try ProcessSignals.withDeferredDelivery(of: SIGHUP, SIGINT, SIGQUIT, SIGTERM, SIGTSTP) { () throws(Error) in
      defer { _ = updateLock.take() }

      try performLockedUpdate(backingUpTo: backupURL, body)
    }
  }

  private static func acquireUpdateLock() throws(Error) -> SingleInstanceLock {
    do {
      try createParentDirectory(of: updateLockURL)
    } catch {
      throw .failedToLock(underlyingError: error)
    }

    let lockPath = FilePath(updateLockURL.path(percentEncoded: false))
    let deadline = ContinuousClock.now + updateLockTimeout

    while true {
      do {
        return try SingleInstanceLock(path: lockPath)

      } catch SingleInstanceLock.Error.instanceAlreadyRunning {
        guard ContinuousClock.now < deadline else {
          throw .timedOutWaitingForLock
        }

        Thread.sleep(for: pollingInterval)

      } catch {
        throw .failedToLock(underlyingError: error)
      }
    }
  }

  private static func performLockedUpdate(
    backingUpTo backupURL: URL,
    _ body: (inout WallpaperStore) -> Void
  ) throws(Error) {
    let writeResult = try writeWithSuspendedAgent {
      let previousData = try readExistingData()

      var store =
        try previousData.map { try WallpaperStore(data: $0) }
        ?? WallpaperStore(propertyList: [StoreKey.displays: [String: Any](), StoreKey.spaces: [String: Any]()])

      body(&store)

      if let previousData {
        try createParentDirectory(of: backupURL)
        try previousData.write(to: backupURL, options: .atomic)
      }

      try write(BinaryPropertyList.encode(store.propertyList))

      return (
        previousData: previousData,
        updatedFileVersion: currentFileVersion,
        isSystemDefault: store.isSystemDefault
      )
    }

    guard !writeResult.isSystemDefault, waitForAgentRejection(after: writeResult.updatedFileVersion) else {
      return
    }

    if let previousData = writeResult.previousData {
      try writeWithSuspendedAgent { try write(previousData) }
    }

    throw .rejectedByAgent
  }

  // Suspends `WallpaperAgent` while writing and terminates it so `launchd` relaunches it on demand; resumes the
  // suspended process on any error so it is never left stopped.
  private static func writeWithSuspendedAgent<Output>(_ body: () throws -> Output) throws(Error) -> Output {
    let suspendedProcessIdentifier = try runningAgentProcessIdentifier.flatMap { processIdentifier throws(Error) in
      try signalAgent(processIdentifier, SIGSTOP) ? processIdentifier : nil
    }

    let output: Output
    let killedProcessIdentifier: pid_t?

    do {
      output = try body()

      // If the agent wasn't running, it may have launched in the meantime and read the previous store.
      killedProcessIdentifier = try (suspendedProcessIdentifier ?? runningAgentProcessIdentifier).flatMap {
        try signalAgent($0, SIGKILL) ? $0 : nil
      }
    } catch {
      if let suspendedProcessIdentifier {
        kill(suspendedProcessIdentifier, SIGCONT)
      }

      throw error as? Error ?? .failedToWrite(underlyingError: error)
    }

    if let killedProcessIdentifier {
      waitForProcessExit(killedProcessIdentifier)
    }

    return output
  }

  // `WallpaperAgent` saves the store immediately at launch after replacing an unusable store with the system default.
  // Only treat a system-default rewrite as a rejection, since another process may legitimately change the store in the
  // meantime.
  private static func waitForAgentRejection(after updatedFileVersion: FileVersion) -> Bool {
    let deadline = ContinuousClock.now + agentResponseTimeout

    while ContinuousClock.now < deadline {
      if currentFileVersion != updatedFileVersion, let store = try? WallpaperStore() {
        return store.isSystemDefault
      }

      Thread.sleep(for: pollingInterval)
    }

    return false
  }

  private static func waitForProcessExit(_ processIdentifier: pid_t) {
    let deadline = ContinuousClock.now + agentTerminationTimeout

    while kill(processIdentifier, 0) == 0, ContinuousClock.now < deadline {
      Thread.sleep(for: pollingInterval)
    }
  }

  // Returns `nil` when no store file exists yet; throws if an existing file cannot be read so it is never overwritten.
  private static func readExistingData() throws(Error) -> Data? {
    do {
      return try Data(contentsOf: fileURL)

    } catch CocoaError.fileReadNoSuchFile {
      return nil

    } catch {
      throw .failedToRead(underlyingError: error)
    }
  }

  private static func write(_ data: Data) throws {
    try createParentDirectory(of: fileURL)
    try data.write(to: fileURL, options: .atomic)
  }

  private static func createParentDirectory(of url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
  }

  // Returns `false` if the process has already exited.
  private static func signalAgent(_ processIdentifier: pid_t, _ signalNumber: Int32) throws(Error) -> Bool {
    guard kill(processIdentifier, signalNumber) == 0 else {
      let error = Errno(rawValue: errno)

      guard error == .noSuchProcess else {
        throw .failedToSignalAgent(underlyingError: error)
      }

      return false
    }

    return true
  }
}
