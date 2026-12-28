// Shared: Agent Comparable DisplaySpaces FileWatcher Log NotificationCenter NSScreen Permission SkyLightEventMonitor
// Shared: SkyLightFramework Thread WallpaperStore

import AppKit
import CryptoKit
import UniformTypeIdentifiers

private enum Configuration {
  static let subsystem = "industries.britown.MenuBarMask"
  static let displayScope: DisplayScope = .allDisplays
}

// The HIServices functions behind `NSWorkspace`'s desktop image methods. Unlike `NSWorkspace`, which only accesses the
// current space, they accept any space. Changes take effect without relaunching `WallpaperAgent`.
// swift-format-ignore: AlwaysUseLowerCamelCase
@_silgen_name("DesktopPictureSetDisplayForSpace")
private func DesktopPictureSetDisplayForSpace(
  _ displayID: CGDirectDisplayID,
  _ settings: CFDictionary,
  _ reserved1: CInt,
  _ reserved2: CInt,
  _ spaceUUID: CFString
)

// swift-format-ignore: AlwaysUseLowerCamelCase
@_silgen_name("DesktopPictureCopyDisplayForSpace")
private func DesktopPictureCopyDisplayForSpace(
  _ displayID: CGDirectDisplayID,
  _ reserved: CInt,
  _ spaceUUID: CFString
) -> Unmanaged<CFDictionary>?

private enum DisplayScope: CustomStringConvertible {
  case builtInOnly
  case allDisplays

  struct Display {
    let screen: NSScreen
    let id: CGDirectDisplayID
    let identifier: DisplayIdentifier
  }

  var description: String {
    switch self {
    case .builtInOnly: "Built-in display only"
    case .allDisplays: "All displays"
    }
  }

  @MainActor
  var displays: [Display] {
    NSScreen.screens.compactMap { screen in
      guard
        let displayID = screen.cgDirectDisplayID,
        let displayIdentifier = screen.displayIdentifier,
        includes(displayID: displayID)
      else {
        return nil
      }

      return Display(screen: screen, id: displayID, identifier: displayIdentifier)
    }
  }

  private func includes(displayID: CGDirectDisplayID) -> Bool {
    switch self {
    case .builtInOnly: CGDisplayIsBuiltin(displayID) != 0
    case .allDisplays: true
    }
  }
}

private enum MaskCorner: CaseIterable {
  case topLeft
  case topRight
  case bottomLeft
  case bottomRight

  var isLeft: Bool { self == .topLeft || self == .bottomLeft }
  var isBottom: Bool { self == .bottomLeft || self == .bottomRight }
  var maskTransform: CATransform3D { CATransform3DMakeScale(isLeft ? 1 : -1, isBottom ? 1 : -1, 1) }
}

private extension UserDefaults {
  // Matches the preference key so KVO on `UserDefaults.standard` observes changes.
  @objc(SLSMenuBarUseBlurredAppearance)
  dynamic var isMenuBarBackgroundVisible: Bool { bool(forKey: "SLSMenuBarUseBlurredAppearance") }
}

// System settings that make macOS draw its own menu bar background, which covers the mask.
private enum MenuBarBackgroundSetting: CaseIterable, CustomStringConvertible {
  case showMenuBarBackground
  case reduceTransparency

  static var enabledSettings: Set<MenuBarBackgroundSetting> { Set(allCases.filter(\.isEnabled)) }

  var description: String {
    switch self {
    case .showMenuBarBackground: "Show menu bar background"
    case .reduceTransparency: "Reduce transparency"
    }
  }

  private var isEnabled: Bool {
    switch self {
    case .showMenuBarBackground: UserDefaults.standard.isMenuBarBackgroundVisible
    case .reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    }
  }
}

private struct MenuBarMaskLayout: Equatable {
  let screenFrame: CGRect
  let menuBarHeight: CGFloat
  let cornerRadius: CGFloat
  let cornerTileSize: CGFloat
  let backingScaleFactor: CGFloat
  let isMenuBarMasked: Bool

  var desktopHeight: CGFloat { screenFrame.height - menuBarHeight }
  var hasVisibleMenuBarMask: Bool { isMenuBarMasked && menuBarHeight > 0 }
  var hasVisibleContent: Bool { hasVisibleMenuBarMask || cornerTileSize > 0 }

  var menuBarFrame: CGRect { CGRect(x: 0, y: desktopHeight, width: screenFrame.width, height: menuBarHeight) }

  var cornerMaskImageKey: MaskCornerImageCache.Key? {
    guard cornerTileSize > 0 else {
      return nil
    }

    return MaskCornerImageCache.Key(
      cornerRadius: cornerRadius,
      tileSize: cornerTileSize,
      backingScaleFactor: backingScaleFactor
    )
  }

  @MainActor
  init(screen: NSScreen, windowCornerRadius: CGFloat, isMenuBarMasked: Bool) {
    let screenFrame = screen.frame
    let menuBarHeight = screen.menuBarHeight
    let desktopHeight = max(0, screenFrame.height - menuBarHeight)
    let clampedCornerRadius = min(windowCornerRadius, screenFrame.width / 2, desktopHeight / 2)
    // Apple's continuous corner curve eases into the straight edge at ~1.53 × radius, so a 2 × radius tile contains
    // the entire corner curve without clipping while staying small in memory.
    let cornerTileSize: CGFloat =
      clampedCornerRadius > 0
      ? min(ceil(clampedCornerRadius * 2), floor(screenFrame.width / 2), floor(desktopHeight / 2))
      : 0

    self.screenFrame = screenFrame
    self.menuBarHeight = menuBarHeight
    self.cornerRadius = cornerTileSize > 0 ? clampedCornerRadius : 0
    self.cornerTileSize = cornerTileSize
    self.backingScaleFactor = max(1, screen.backingScaleFactor)
    self.isMenuBarMasked = isMenuBarMasked
  }

  func cornerFrame(for corner: MaskCorner) -> CGRect {
    let originX: CGFloat = corner.isLeft ? 0 : screenFrame.width - cornerTileSize
    let originY: CGFloat = corner.isBottom ? 0 : desktopHeight - cornerTileSize

    return CGRect(x: originX, y: originY, width: cornerTileSize, height: cornerTileSize)
  }
}

private struct MaskCornerImageCache {
  struct Key: Hashable {
    let cornerRadius: CGFloat
    let tileSize: CGFloat
    let backingScaleFactor: CGFloat
  }

  private var images: [Key: CGImage] = [:]

  mutating func image(for key: Key) -> CGImage? {
    if let cachedImage = images[key] {
      return cachedImage
    }

    guard let image = Self.makeBottomLeftCornerMaskImage(for: key) else {
      return nil
    }

    self.images[key] = image

    return image
  }

  mutating func prune(keeping activeKeys: Set<Key>) {
    self.images = images.filter { activeKeys.contains($0.key) }
  }

  private static func makeBottomLeftCornerMaskImage(for key: Key) -> CGImage? {
    let tilePixels = Int(ceil(key.tileSize * key.backingScaleFactor))

    guard
      tilePixels > 0,
      let context = CGContext(
        data: nil,
        width: tilePixels,
        height: tilePixels,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      )
    else {
      return nil
    }

    let roundedLayerSize = max(key.tileSize * 4, key.cornerRadius * 4)
    let pixelScale = CGFloat(tilePixels) / key.tileSize

    let roundedLayer = CALayer()
    roundedLayer.bounds = CGRect(origin: .zero, size: CGSize(width: roundedLayerSize, height: roundedLayerSize))
    roundedLayer.position = CGPoint(x: roundedLayerSize / 2, y: roundedLayerSize / 2)
    roundedLayer.backgroundColor = CGColor(gray: 1, alpha: 1)
    roundedLayer.cornerRadius = key.cornerRadius
    roundedLayer.cornerCurve = .continuous
    roundedLayer.contentsScale = key.backingScaleFactor

    context.setFillColor(.black)
    context.fill(CGRect(x: 0, y: 0, width: tilePixels, height: tilePixels))
    context.scaleBy(x: pixelScale, y: pixelScale)
    context.setBlendMode(.destinationOut)
    roundedLayer.render(in: context)

    return context.makeImage()
  }
}

// Identifies the desktop picture of one space on one display.
private struct DesktopPictureTarget: Hashable {
  // Dynamic appearance wallpapers cannot be pinned to light or dark through HIServices.
  struct Options {
    let placement: WallpaperContent.Image.Placement
    let fillColor: WallpaperContent.Color? // `nil` to use the system default.
  }

  private enum SettingsKey {
    static let imageFilePath = "ImageFilePath"
    static let placement = "Placement"
    static let backgroundColor = "BackgroundColor"
  }

  let displayID: CGDirectDisplayID
  let spaceUUID: String

  // Includes the system default when no fill color has been selected. `nil` if the wallpaper isn't an image.
  var fillColor: WallpaperContent.Color? {
    let settings =
      DesktopPictureCopyDisplayForSpace(displayID, 0, spaceUUID as CFString)?.takeRetainedValue() as? [String: Any]

    return (settings?[SettingsKey.backgroundColor] as? [Double]).flatMap {
      WallpaperContent.Color(genericRGBComponents: $0)
    }
  }

  func setImage(at url: URL, options: Options) {
    var settings: [String: Any] = [
      SettingsKey.imageFilePath: url.path(percentEncoded: false),
      SettingsKey.placement: options.placement.rawValue
    ]
    settings[SettingsKey.backgroundColor] = options.fillColor?.genericRGBComponents

    DesktopPictureSetDisplayForSpace(displayID, settings as CFDictionary, 0, 0, spaceUUID as CFString)
  }
}

// "Your Photos" in System Settings. macOS adds every image applied through an API and keeps a copy to use if the
// original file is removed. Requires `Permission.fullDiskAccess`.
private enum WallpaperPhotoList {
  enum Error: Swift.Error, LocalizedError {
    case failedToSave

    var errorDescription: String? {
      switch self {
      case .failedToSave: "Failed to update \"Your Photos\" in System Settings."
      }
    }
  }

  private struct Photo: Decodable {
    let originalURL: URL
    let copyURL: URL?
  }

  private static let containerURL = URL.libraryDirectory.appending(
    path: "Containers/com.apple.wallpaper.extension.image/Data/Library",
    directoryHint: .isDirectory
  )
  // Writing through `CFPreferences` notifies `cfprefsd` so System Settings reflects removals immediately.
  private static let preferencesPath =
    containerURL.appending(path: "Preferences/com.apple.wallpaper.extension.image").path(percentEncoded: false)
  private static let photosKey = "ChoiceRequests.ImageFiles"

  // Returns the image URL, or the copy retained by macOS if the original is missing.
  static func availableURL(forImageAt url: URL) -> URL? {
    guard !fileExists(at: url) else {
      return url
    }

    let standardizedPath = url.standardizedFileURL.path(percentEncoded: false)
    let photo = encodedPhotos()
      .lazy
      .compactMap(photo(from:))
      .first { $0.originalURL.standardizedFileURL.path(percentEncoded: false) == standardizedPath }

    return photo?.copyURL.flatMap { fileExists(at: $0) ? $0 : nil }
  }

  static func removePhotos(in directoryURL: URL) throws(Error) {
    let encodedPhotos = encodedPhotos()
    let directoryPath = standardizedDirectoryPath(for: directoryURL)

    var remainingPhotos: [Data] = []
    var copyURLs: [URL] = []

    for encodedPhoto in encodedPhotos {
      if let photo = photo(from: encodedPhoto),
        photo.originalURL.standardizedFileURL.path(percentEncoded: false).hasPrefix(directoryPath)
      {
        if let copyURL = photo.copyURL {
          copyURLs.append(copyURL)
        }
      } else {
        remainingPhotos.append(encodedPhoto)
      }
    }

    guard remainingPhotos.count < encodedPhotos.count else {
      return
    }

    let domain = preferencesPath as CFString

    CFPreferencesSetAppValue(photosKey as CFString, remainingPhotos as CFArray, domain)

    guard CFPreferencesAppSynchronize(domain) else {
      throw .failedToSave
    }

    let containerPath = standardizedDirectoryPath(for: containerURL)

    for copyURL in copyURLs where copyURL.standardizedFileURL.path(percentEncoded: false).hasPrefix(containerPath) {
      try? FileManager.default.removeItem(at: copyURL)
    }
  }

  private static func encodedPhotos() -> [Data] {
    let domain = preferencesPath as CFString

    CFPreferencesAppSynchronize(domain)

    return CFPreferencesCopyAppValue(photosKey as CFString, domain) as? [Data] ?? []
  }

  private static func photo(from encodedPhoto: Data) -> Photo? {
    return try? PropertyListDecoder().decode(Photo.self, from: encodedPhoto)
  }

  private static func fileExists(at url: URL) -> Bool {
    return FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
  }

  private static func standardizedDirectoryPath(for url: URL) -> String {
    let path = url.standardizedFileURL.path(percentEncoded: false)
    return path.hasSuffix("/") ? path : "\(path)/"
  }
}

private extension WallpaperContent {
  var isAvailable: Bool { imageURL.map { WallpaperPhotoList.availableURL(forImageAt: $0) != nil } ?? true }
}

// Display dimensions in device pixels for wallpaper rendering.
private struct WallpaperCanvas: Hashable, Codable {
  let pixelWidth: Int
  let pixelHeight: Int
  let menuBarPixelHeight: Int

  var bounds: CGRect { CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight) }

  // Bottom-left origin.
  var menuBarFrame: CGRect {
    CGRect(x: 0, y: pixelHeight - menuBarPixelHeight, width: pixelWidth, height: menuBarPixelHeight)
  }

  @MainActor
  init?(screen: NSScreen) {
    self.pixelWidth = Int((screen.frame.width * screen.backingScaleFactor).rounded())
    self.pixelHeight = Int((screen.frame.height * screen.backingScaleFactor).rounded())
    self.menuBarPixelHeight = Int((screen.menuBarHeight * screen.backingScaleFactor).rounded())

    guard pixelWidth > 0, pixelHeight > 0, menuBarPixelHeight > 0 else {
      return nil
    }
  }

  func imageFrame(for image: CGImage, placement: WallpaperContent.Image.Placement) -> CGRect {
    let imageWidth = CGFloat(image.width)
    let imageHeight = CGFloat(image.height)
    let widthScale = bounds.width / imageWidth
    let heightScale = bounds.height / imageHeight

    let size =
      switch placement {
      case .fill: scaledSize(of: image, by: max(widthScale, heightScale))
      case .fit: scaledSize(of: image, by: min(widthScale, heightScale))
      case .stretch: bounds.size
      case .center: scaledSize(of: image, by: 1) // macOS ignores the image's DPI and maps it 1:1 to device pixels.
      }

    return CGRect(
      x: ((bounds.width - size.width) / 2).rounded(),
      y: ((bounds.height - size.height) / 2).rounded(),
      width: size.width,
      height: size.height
    )
  }

  private func scaledSize(of image: CGImage, by scale: CGFloat) -> CGSize {
    return CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
  }
}

private struct WallpaperConversionRequest: Hashable, Codable {
  struct ImageFile: Hashable, Codable {
    let url: URL
    let modificationDate: Date
  }

  // Distinguishes selections that render identically but must be restored differently.
  enum Source: Hashable, Codable {
    // Populated only when `selection.fillColor` is `nil`.
    case image(ImageFile, selection: WallpaperContent.Image, defaultFillColor: WallpaperContent.Color?)
    case systemColor(ImageFile)
    case color(WallpaperContent.Color, isCustom: Bool)
  }

  let source: Source
  let canvas: WallpaperCanvas

  var title: String {
    switch source {
    case .image(_, let image, _): image.url.deletingPathExtension().lastPathComponent
    case .systemColor(let file): file.url.deletingPathExtension().lastPathComponent
    case .color: "Color"
    }
  }

  var defaultFillColor: WallpaperContent.Color? {
    guard case .image(_, _, let defaultFillColor) = source else {
      return nil
    }

    return defaultFillColor
  }

  // Every placement renders converted wallpapers identically because they match the canvas, so apply them with the
  // original options. This keeps System Settings accurate and lets option changes be detected.
  var desktopPictureOptions: DesktopPictureTarget.Options {
    guard case .image(_, let image, let defaultFillColor) = source else {
      return DesktopPictureTarget.Options(placement: .fill, fillColor: nil)
    }

    return DesktopPictureTarget.Options(
      placement: image.placement,
      fillColor: (image.fillColor ?? defaultFillColor)?.convertedToGenericRGB
    )
  }

  // Images for `.madesktop` selections are downloaded here on demand.
  private static let systemDesktopPicturesDirectoryURL = URL.applicationSupportDirectory.appending(
    path: "com.apple.mobileAssetDesktop",
    directoryHint: .isDirectory
  )

  init(
    content: WallpaperContent,
    canvas: WallpaperCanvas,
    defaultFillColor: WallpaperContent.Color?
  ) throws(WallpaperConverter.Error) {
    self.canvas = canvas

    switch content.selection {
    case .image(let image):
      self.source = .image(
        try Self.imageFile(at: image.url),
        selection: image,
        defaultFillColor: image.fillColor == nil ? defaultFillColor : nil
      )

    case .systemColor(let imageURL):
      self.source = .systemColor(try Self.imageFile(at: imageURL))

    case .color(let color, let isCustom):
      self.source = .color(color, isCustom: isCustom)

    case .systemDefault:
      throw .unsupportedWallpaper(description: "system default wallpaper")

    case .unsupported(let description):
      throw .unsupportedWallpaper(description: description)
    }
  }

  private static func imageFile(at selectedURL: URL) throws(WallpaperConverter.Error) -> ImageFile {
    guard
      let url = selectedURL.pathExtension == "madesktop"
        ? systemDesktopPicturesDirectoryURL.appending(
          path: "\(selectedURL.deletingPathExtension().lastPathComponent).heic"
        )
        : WallpaperPhotoList.availableURL(forImageAt: selectedURL),
      let resourceValues = try? url.resourceValues(forKeys: [.contentModificationDateKey]),
      let modificationDate = resourceValues.contentModificationDate
    else {
      throw .failedToReadFile(name: selectedURL.lastPathComponent)
    }

    return ImageFile(url: url, modificationDate: modificationDate)
  }
}

// A converted wallpaper that is currently selected.
private struct ConvertedWallpaper {
  struct Record: Codable {
    let request: WallpaperConversionRequest
    let sourceContent: WallpaperContent // As selected when it was converted.
  }

  let content: WallpaperContent
  let record: Record

  // The wallpaper to restore, including any options that were changed in System Settings since it was converted.
  var originalContent: WallpaperContent { record.sourceContent.replacingOptions(changedOptions, with: content) }
  // True when an option change affects rendering. Appearance pinning does not require re-conversion because dynamic
  // converted HEICs already include both appearances (and System Settings hides pinning for single-image copies).
  var hasChangedLayout: Bool { !changedOptions.subtracting([.fixedAppearance]).isEmpty }
  var isRestorable: Bool { record.sourceContent.isAvailable }

  private var changedOptions: Set<WallpaperContent.Option> {
    // Colors don't have any of these options.
    guard case .image(let image) = content.selection, case .image = record.sourceContent.selection else {
      return []
    }

    let appliedOptions = record.request.desktopPictureOptions

    var changedOptions: Set<WallpaperContent.Option> = []

    if image.placement != appliedOptions.placement {
      changedOptions.insert(.placement)
    }

    // Unspecified fill colors are only stored after they're resolved to the system default.
    if let fillColor = image.fillColor, fillColor != appliedOptions.fillColor {
      changedOptions.insert(.fillColor)
    }

    if image.fixedAppearance != nil {
      changedOptions.insert(.fixedAppearance)
    }

    return changedOptions
  }
}

// Converted wallpapers, cached by source, resolution and menu bar height, and the selections they replaced. Disable the
// mask before clearing the cache directory; originals can't be restored without their records.
private struct ConvertedWallpaperCache: Sendable {
  enum Error: Swift.Error, LocalizedError {
    case invalidRecord(name: String)

    var errorDescription: String? {
      switch self {
      case .invalidRecord(let name): "Failed to read the original selection of converted wallpaper: \(name)"
      }
    }
  }

  let imagesDirectoryURL: URL
  let storeBackupURL: URL

  private static let maximumUnusedAge: Duration = .seconds(30 * 24 * 60 * 60)
  private static let maximumEntryTitleLength = 200

  private let formatVersion: Int
  private let recordsDirectoryURL: URL
  private let sharedContentURL: URL

  init(subsystem: String, formatVersion: Int) {
    let directoryURL = URL.homeDirectory.appending(path: ".cache/\(subsystem)", directoryHint: .isDirectory)

    self.formatVersion = formatVersion
    self.imagesDirectoryURL = directoryURL.appending(path: "Converted Wallpapers", directoryHint: .isDirectory)
    self.recordsDirectoryURL = directoryURL.appending(path: "Original Wallpapers", directoryHint: .isDirectory)
    self.sharedContentURL = directoryURL.appending(path: "Shared Wallpaper.plist")
    self.storeBackupURL = WallpaperStore.backupURL(forSubsystem: subsystem)
  }

  func imageURL(for request: WallpaperConversionRequest) -> URL? {
    guard let name = try? entryName(for: request), (try? record(named: name)) != nil else {
      return nil
    }

    let imageURL = imageURL(named: name)

    return FileManager.default.fileExists(atPath: imageURL.path(percentEncoded: false)) ? imageURL : nil
  }

  func store(
    _ imageData: Data,
    sourceContent: WallpaperContent,
    for request: WallpaperConversionRequest
  ) throws -> URL {
    let name = try entryName(for: request)
    let record = ConvertedWallpaper.Record(request: request, sourceContent: sourceContent)

    // Write the record first so that an interruption never leaves a converted wallpaper without one.
    try write(PropertyListEncoder().encode(record), to: recordURL(named: name))
    try write(imageData, to: imageURL(named: name))

    return imageURL(named: name)
  }

  func convertedWallpaper(for content: WallpaperContent) throws(Error) -> ConvertedWallpaper? {
    guard let imageURL = content.imageURL, isConvertedImageURL(imageURL) else {
      return nil
    }

    return ConvertedWallpaper(content: content, record: try record(named: Self.name(of: imageURL)))
  }

  // The wallpaper that was used for every display and space before conversion turned off "Show on all Spaces".
  func sharedContent() -> WallpaperContent? {
    return (try? Data(contentsOf: sharedContentURL)).flatMap { WallpaperContent(encodedPropertyList: $0) }
  }

  func storeSharedContent(_ content: WallpaperContent) throws {
    try write(content.encodedPropertyList, to: sharedContentURL)
  }

  func removeSharedContent() {
    try? FileManager.default.removeItem(at: sharedContentURL)
  }

  // Updates modification time so `removeUnusedWallpapers(keeping:)` retains recently used entries.
  func markAsUsed(_ imageURL: URL) {
    try? FileManager.default.setAttributes(
      [.modificationDate: Date.now],
      ofItemAtPath: imageURL.path(percentEncoded: false)
    )
  }

  // Keeps wallpapers that are selected anywhere, including on disconnected displays.
  func removeUnusedWallpapers(keeping contents: some Sequence<WallpaperContent>) throws {
    let selectedNames = Set(contents.compactMap(\.imageURL).filter(isConvertedImageURL).map(Self.name))
    let cutoffDate = Date.now.addingTimeInterval(-(Self.maximumUnusedAge / .seconds(1)))

    for name in selectedNames {
      markAsUsed(imageURL(named: name))
    }

    let fileURLs = [imagesDirectoryURL, recordsDirectoryURL].flatMap { directoryURL in
      (try? FileManager.default.contentsOfDirectory(
        at: directoryURL,
        includingPropertiesForKeys: [.contentModificationDateKey],
        options: .skipsHiddenFiles
      )) ?? []
    }

    // Only images are marked as used, so records share the age of their image.
    for (name, fileURLs) in Dictionary(grouping: fileURLs, by: Self.name) where !selectedNames.contains(name) {
      let modificationDates = try fileURLs.compactMap {
        try $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
      }

      if let lastUseDate = modificationDates.max(), lastUseDate < cutoffDate {
        for fileURL in fileURLs {
          try FileManager.default.removeItem(at: fileURL)
        }
      }
    }
  }

  // The digest uniquely identifies the request; the title is truncated to stay within the 255-byte APFS filename limit.
  private func entryName(for request: WallpaperConversionRequest) throws -> String {
    var shortenedTitle = request.title

    while shortenedTitle.utf8.count > Self.maximumEntryTitleLength {
      shortenedTitle.removeLast()
    }

    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys

    // Stable across launches, unlike `hashValue`.
    let data = try Data("\(formatVersion)".utf8) + encoder.encode(request)
    let digest = SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined()

    return "\(shortenedTitle) \(digest)"
  }

  private func isConvertedImageURL(_ url: URL) -> Bool {
    return url.deletingLastPathComponent().standardizedFileURL == imagesDirectoryURL.standardizedFileURL
  }

  private func imageURL(named name: String) -> URL {
    return imagesDirectoryURL.appending(path: "\(name).heic")
  }

  private func recordURL(named name: String) -> URL {
    return recordsDirectoryURL.appending(path: "\(name).plist")
  }

  private func record(named name: String) throws(Error) -> ConvertedWallpaper.Record {
    guard
      let data = try? Data(contentsOf: recordURL(named: name)),
      let record = try? PropertyListDecoder().decode(ConvertedWallpaper.Record.self, from: data)
    else {
      throw .invalidRecord(name: name)
    }

    return record
  }

  private func write(_ data: Data, to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url, options: .atomic)
  }

  private static func name(of url: URL) -> String {
    return url.deletingPathExtension().lastPathComponent
  }
}

// Renders canvas-sized HEIC wallpaper copies with a black menu bar strip so WindowServer selects white menu bar text.
private enum WallpaperConverter {
  enum Error: Swift.Error, LocalizedError {
    case unsupportedWallpaper(description: String)
    case failedToReadFile(name: String)
    case failedToDecodeImage(name: String)
    case failedToRender
    case failedToEncodeImage

    var errorDescription: String? {
      switch self {
      case .unsupportedWallpaper(let description): "Unsupported wallpaper type: \(description)"
      case .failedToReadFile(let name): "Failed to read wallpaper file: \(name)"
      case .failedToDecodeImage(let name): "Failed to decode wallpaper image: \(name)"
      case .failedToRender: "Failed to render wallpaper."
      case .failedToEncodeImage: "Failed to encode converted wallpaper."
      }
    }
  }

  enum ConversionResult {
    case unnecessary // The menu bar text is already white.
    case converted(imageURL: URL)
    case failed(description: String)
  }

  private enum DynamicMetadata {
    static let namespace = "http://ns.apple.com/namespace/1.0/"
    static let prefix = "apple_desktop"
    static let appearancePath = "apple_desktop:apr"
    static let solarPath = "apple_desktop:solar"
    static let timePath = "apple_desktop:h24"
  }

  private struct AppearanceImageIndexes: Codable {
    let light: Int
    let dark: Int

    private enum CodingKeys: String, CodingKey {
      case light = "l"
      case dark = "d"
    }
  }

  // Increment when the output changes to replace previously converted wallpapers.
  static let formatVersion = 1

  // WindowServer draws white menu bar text over wallpapers with a relative luminance below 0.334. Leave a margin for
  // color conversion differences.
  private static let maximumWhiteTextLuminance = 0.3
  private static let encodingQuality = 0.95

  @concurrent
  static func convert(
    _ request: WallpaperConversionRequest,
    sourceContent: WallpaperContent,
    cache: ConvertedWallpaperCache
  ) async throws(CancellationError) -> ConversionResult {
    do {
      if let imageURL = cache.imageURL(for: request) {
        cache.markAsUsed(imageURL)
        return .converted(imageURL: imageURL)
      }

      let contexts = try renderedContexts(for: request)

      guard
        try contexts.contains(where: {
          try menuBarLuminance(in: $0, canvas: request.canvas) > maximumWhiteTextLuminance
        })
      else {
        return .unnecessary
      }

      try Task.checkCancellation()

      for context in contexts {
        context.setFillColor(.black)
        context.fill(request.canvas.menuBarFrame)
      }

      let imageData = try encodedImage(from: contexts)

      try Task.checkCancellation()

      return .converted(imageURL: try cache.store(imageData, sourceContent: sourceContent, for: request))

    } catch let error as CancellationError {
      throw error

    } catch {
      return .failed(description: error.localizedDescription)
    }
  }

  // One context, or a light and a dark context for wallpapers that follow the system appearance.
  private static func renderedContexts(for request: WallpaperConversionRequest) throws(Error) -> [CGContext] {
    switch request.source {
    case .color(let color, _):
      guard let color = color.cgColor else {
        throw .failedToRender
      }

      let context = try makeContext(canvas: request.canvas, colorSpace: color.colorSpace)
      context.setFillColor(color)
      context.fill(request.canvas.bounds)

      return [context]

    case .systemColor(let file):
      return try renderedContexts(
        for: file,
        placement: .fill,
        fillColor: nil,
        fixedAppearance: nil,
        canvas: request.canvas
      )

    case .image(let file, let image, let defaultFillColor):
      return try renderedContexts(
        for: file,
        placement: image.placement,
        fillColor: (image.fillColor ?? defaultFillColor)?.cgColor,
        fixedAppearance: image.fixedAppearance,
        canvas: request.canvas
      )
    }
  }

  private static func renderedContexts(
    for file: WallpaperConversionRequest.ImageFile,
    placement: WallpaperContent.Image.Placement,
    fillColor: CGColor?,
    fixedAppearance: WallpaperContent.Appearance?,
    canvas: WallpaperCanvas
  ) throws(Error) -> [CGContext] {
    guard let imageSource = CGImageSourceCreateWithURL(file.url as CFURL, nil) else {
      throw .failedToDecodeImage(name: file.url.lastPathComponent)
    }

    let imageIndexes: [Int]
    let effectivePlacement: WallpaperContent.Image.Placement

    if let appearanceImageIndexes = try appearanceImageIndexes(in: imageSource) {
      // Pinned wallpapers are converted as single-image HEICs so HIServices can apply them without relaunching
      // `WallpaperAgent` (at the cost of hiding "Automatic" in System Settings until the mask is disabled).
      imageIndexes =
        switch fixedAppearance {
        case .light: [appearanceImageIndexes.light]
        case .dark: [appearanceImageIndexes.dark]
        case nil: [appearanceImageIndexes.light, appearanceImageIndexes.dark]
        }
      effectivePlacement = .fill // macOS ignores the placement of dynamic wallpapers.
    } else {
      imageIndexes = [CGImageSourceGetPrimaryImageIndex(imageSource)]
      effectivePlacement = placement
    }

    var contexts: [CGContext] = []

    for imageIndex in imageIndexes {
      guard let image = orientedImage(at: imageIndex, in: imageSource) else {
        throw .failedToDecodeImage(name: file.url.lastPathComponent)
      }

      let context = try makeContext(canvas: canvas, colorSpace: image.colorSpace)
      context.setFillColor(fillColor ?? .black)
      context.fill(canvas.bounds)
      context.interpolationQuality = .high
      context.draw(image, in: canvas.imageFrame(for: image, placement: effectivePlacement))

      contexts.append(context)
    }

    return contexts
  }

  private static func appearanceImageIndexes(in imageSource: CGImageSource) throws(Error) -> AppearanceImageIndexes? {
    guard
      CGImageSourceGetCount(imageSource) > 1,
      let metadata = CGImageSourceCopyMetadataAtIndex(imageSource, 0, nil)
    else {
      return nil
    }

    if CGImageMetadataCopyTagWithPath(metadata, nil, DynamicMetadata.solarPath as CFString) != nil {
      throw .unsupportedWallpaper(description: "solar dynamic wallpaper")
    }

    if CGImageMetadataCopyTagWithPath(metadata, nil, DynamicMetadata.timePath as CFString) != nil {
      throw .unsupportedWallpaper(description: "time-based dynamic wallpaper")
    }

    guard
      let value = CGImageMetadataCopyStringValueWithPath(
        metadata,
        nil,
        DynamicMetadata.appearancePath as CFString
      ) as String?
    else {
      return nil
    }

    guard
      let data = Data(base64Encoded: value),
      let imageIndexes = try? PropertyListDecoder().decode(AppearanceImageIndexes.self, from: data),
      (0..<CGImageSourceGetCount(imageSource)).contains(imageIndexes.light),
      (0..<CGImageSourceGetCount(imageSource)).contains(imageIndexes.dark)
    else {
      throw .unsupportedWallpaper(description: "dynamic wallpaper with unrecognized metadata")
    }

    return imageIndexes
  }

  private static func orientedImage(at index: Int, in imageSource: CGImageSource) -> CGImage? {
    guard
      let properties = CGImageSourceCopyPropertiesAtIndex(imageSource, index, nil) as? [CFString: Any],
      let pixelWidth = properties[kCGImagePropertyPixelWidth] as? Int,
      let pixelHeight = properties[kCGImagePropertyPixelHeight] as? Int
    else {
      return nil
    }

    let orientation = (properties[kCGImagePropertyOrientation] as? UInt32).flatMap(CGImagePropertyOrientation.init)

    guard let orientation, orientation != .up else {
      return CGImageSourceCreateImageAtIndex(imageSource, index, nil)
    }

    // `CGImageSourceCreateImageAtIndex` ignores EXIF orientation; generating a full-size thumbnail applies it.
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: max(pixelWidth, pixelHeight)
    ]

    return CGImageSourceCreateThumbnailAtIndex(imageSource, index, options as CFDictionary)
  }

  private static func makeContext(canvas: WallpaperCanvas, colorSpace: CGColorSpace?) throws(Error) -> CGContext {
    // 8-bpc `CGContext` rejects extended-range and HDR transfer-function color spaces (e.g. color picker selections).
    let outputColorSpace = colorSpace.map(CGColorSpaceCreateCopyWithStandardRange).flatMap { colorSpace in
      colorSpace.model == .rgb && colorSpace.supportsOutput && !CGColorSpaceUsesITUR_2100TF(colorSpace)
        ? colorSpace
        : nil
    }

    guard
      let outputColorSpace = outputColorSpace ?? CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(
        data: nil,
        width: canvas.pixelWidth,
        height: canvas.pixelHeight,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: outputColorSpace,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
      )
    else {
      throw .failedToRender
    }

    return context
  }

  // Mirrors WindowServer, which averages sRGB values behind the menu bar before linearizing to relative luminance.
  private static func menuBarLuminance(in context: CGContext, canvas: WallpaperCanvas) throws(Error) -> Double {
    let sampleWidth = 64
    let sampleHeight = 4
    let bytesPerPixel = 4
    // `cropping(to:)` uses a top-left origin.
    let menuBarFrame = CGRect(x: 0, y: 0, width: canvas.pixelWidth, height: canvas.menuBarPixelHeight)

    guard
      let image = context.makeImage()?.cropping(to: menuBarFrame),
      let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
      let sampleContext = CGContext(
        data: nil,
        width: sampleWidth,
        height: sampleHeight,
        bitsPerComponent: 8,
        bytesPerRow: sampleWidth * bytesPerPixel,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
      )
    else {
      throw .failedToRender
    }

    sampleContext.interpolationQuality = .high
    sampleContext.draw(image, in: CGRect(x: 0, y: 0, width: sampleWidth, height: sampleHeight))

    guard let data = sampleContext.data else {
      throw .failedToRender
    }

    let pixelCount = sampleWidth * sampleHeight
    let bytes = UnsafeRawBufferPointer(start: data, count: pixelCount * bytesPerPixel)

    var totals = SIMD3<Double>.zero

    for offset in stride(from: 0, to: bytes.count, by: bytesPerPixel) {
      totals += SIMD3(Double(bytes[offset]), Double(bytes[offset + 1]), Double(bytes[offset + 2]))
    }

    let average = totals / Double(pixelCount * Int(UInt8.max))

    return 0.2126 * linearized(average.x) + 0.7152 * linearized(average.y) + 0.0722 * linearized(average.z)
  }

  private static func linearized(_ component: Double) -> Double {
    return component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
  }

  private static func encodedImage(from contexts: [CGContext]) throws(Error) -> Data {
    let data = NSMutableData()

    guard
      let destination = CGImageDestinationCreateWithData(
        data,
        UTType.heic.identifier as CFString,
        contexts.count,
        nil
      )
    else {
      throw .failedToEncodeImage
    }

    let options = [kCGImageDestinationLossyCompressionQuality: encodingQuality] as CFDictionary
    let metadata = contexts.count > 1 ? try appearanceMetadata() : nil

    for (index, context) in contexts.enumerated() {
      guard let image = context.makeImage() else {
        throw .failedToRender
      }

      CGImageDestinationAddImageAndMetadata(destination, image, index == 0 ? metadata : nil, options)
    }

    guard CGImageDestinationFinalize(destination) else {
      throw .failedToEncodeImage
    }

    return data as Data
  }

  private static func appearanceMetadata() throws(Error) -> CGImageMetadata {
    let encoder = PropertyListEncoder()
    encoder.outputFormat = .binary

    let value: String

    do {
      value = try encoder.encode(AppearanceImageIndexes(light: 0, dark: 1)).base64EncodedString()
    } catch {
      throw .failedToEncodeImage
    }

    let metadata = CGImageMetadataCreateMutable()

    guard
      CGImageMetadataRegisterNamespaceForPrefix(
        metadata,
        DynamicMetadata.namespace as CFString,
        DynamicMetadata.prefix as CFString,
        nil
      ),
      CGImageMetadataSetValueWithPath(metadata, nil, DynamicMetadata.appearancePath as CFString, value as CFString)
    else {
      throw .failedToEncodeImage
    }

    return metadata
  }
}

// Converted wallpapers that have been applied but not saved. `WallpaperAgent` saves them after a delay, unless it is
// relaunched in the meantime.
private struct PendingWallpaperAssignments {
  enum NextStep: Equatable {
    case attempt(number: Int)
    case wait
    case giveUp
  }

  private struct PendingAssignment {
    let request: WallpaperConversionRequest
    let attemptNumber: Int
    var expirationTime: ContinuousClock.Instant

    var isExpired: Bool { expirationTime <= .now }
  }

  // Earliest expiration among unexpired pending assignments; already-expired entries do not schedule another wake-up.
  var nextExpirationTime: ContinuousClock.Instant? {
    assignments.values.filter { !$0.isExpired }.map(\.expirationTime).min()
  }

  var hasPendingAssignments: Bool { nextExpirationTime != nil }

  private static let timeout: Duration = .seconds(3)
  private static let maximumAttempts = 3

  private var assignments: [DesktopPictureTarget: PendingAssignment] = [:]

  func nextStep(for request: WallpaperConversionRequest, on target: DesktopPictureTarget) -> NextStep {
    guard let assignment = assignments[target], assignment.request == request else {
      return .attempt(number: 1)
    }

    // Until the agent saves an applied wallpaper, the store contains the previous one.
    guard assignment.isExpired else {
      return .wait
    }

    return assignment.attemptNumber < Self.maximumAttempts ? .attempt(number: assignment.attemptNumber + 1) : .giveUp
  }

  mutating func recordAttempt(
    number attemptNumber: Int,
    for request: WallpaperConversionRequest,
    on target: DesktopPictureTarget
  ) {
    self.assignments[target] = PendingAssignment(
      request: request,
      attemptNumber: attemptNumber,
      expirationTime: .now + Self.timeout
    )
  }

  mutating func settle(
    savedRequests: [DesktopPictureTarget: WallpaperConversionRequest],
    existingTargets: Set<DesktopPictureTarget>
  ) {
    let unsettledAssignments = assignments.filter { savedRequests[$0.key] != $0.value.request }
    let hasSettledAssignments = unsettledAssignments.count < assignments.count

    self.assignments = unsettledAssignments.filter { !$0.value.isExpired || existingTargets.contains($0.key) }

    // The agent processes assignments one at a time, so the others may still be waiting for their turn.
    if hasSettledAssignments {
      for target in assignments.keys {
        self.assignments[target]?.expirationTime = .now + Self.timeout
      }
    }
  }

  mutating func remove(for target: DesktopPictureTarget) {
    self.assignments[target] = nil
  }

  mutating func removeAll() {
    self.assignments.removeAll()
  }
}

// Keeps the menu bar text white by swapping wallpapers for converted copies. WindowServer picks the text color from
// the wallpaper alone, so the mask's own windows cannot influence it.
@MainActor
private final class MenuBarWallpaperReconciler {
  enum UpdateStatus {
    case preparedConversion
    case upToDate
  }

  private struct SpaceWallpaper {
    let desktopPictureTarget: DesktopPictureTarget
    let spaceID: SpaceID
    let isVisible: Bool
    let location: WallpaperStore.Location
    let content: WallpaperContent
    let convertedWallpaperResult: Result<ConvertedWallpaper?, ConvertedWallpaperCache.Error>
    let canvas: WallpaperCanvas?

    var convertedWallpaper: ConvertedWallpaper? { try? convertedWallpaperResult.get() }
  }

  private struct Assessment {
    enum Action: Equatable {
      case none
      case restore
      case convert
      case apply(imageURL: URL)
      case fail(description: String)
    }

    let spaceWallpaper: SpaceWallpaper
    let sourceContent: WallpaperContent?
    let request: WallpaperConversionRequest?
    let action: Action

    init(
      spaceWallpaper: SpaceWallpaper,
      sourceContent: WallpaperContent? = nil,
      request: WallpaperConversionRequest? = nil,
      action: Action
    ) {
      self.spaceWallpaper = spaceWallpaper
      self.sourceContent = sourceContent
      self.request = request
      self.action = action
    }
  }

  private struct WallpaperAssignment {
    let request: WallpaperConversionRequest
    let imageURL: URL
    let spaceWallpaper: SpaceWallpaper
  }

  private enum RestorationScope: Sendable {
    case all
    case locations(Set<WallpaperStore.Location>)

    func contains(_ location: WallpaperStore.Location) -> Bool {
      switch self {
      case .all: true
      case .locations(let locations): locations.contains(location)
      }
    }
  }

  private(set) var originalFileURLs: Set<URL> = []

  var nextPendingAssignmentExpirationTime: ContinuousClock.Instant? { pendingAssignments.nextExpirationTime }
  var hasPendingAssignments: Bool { pendingAssignments.hasPendingAssignments }
  var hasRestorableWallpapers: Bool { (try? WallpaperStore()).map(hasRestorableWallpapers) ?? false }

  private let displayScope: DisplayScope
  private let skyLightFramework: SkyLightFramework
  private let cache = ConvertedWallpaperCache(
    subsystem: Configuration.subsystem,
    formatVersion: WallpaperConverter.formatVersion
  )
  private var conversions: [WallpaperConversionRequest: WallpaperConverter.ConversionResult] = [:]
  private var pendingAssignments = PendingWallpaperAssignments()
  private var failureDescriptions: [DesktopPictureTarget: String] = [:]
  private var hasFailedStoreUpdate = false

  init(displayScope: DisplayScope, skyLightFramework: SkyLightFramework) {
    self.displayScope = displayScope
    self.skyLightFramework = skyLightFramework
  }

  // Never mask over dark menu bar text; conversely, dark wallpapers that already produce white text do not require
  // conversion.
  func maskVisibilitiesByDisplayID() -> [CGDirectDisplayID: MenuBarWallpaperController.MaskVisibility] {
    let allDisplaySpaces = skyLightFramework.displaySpaces()
    return Dictionary(
      uniqueKeysWithValues: displayScope.displays.compactMap { display in
        guard let space = allDisplaySpaces.displaySpaces(for: display.identifier)?.currentSpace else {
          return nil
        }

        let failureDescription = space.uuid.flatMap {
          failureDescriptions[DesktopPictureTarget(displayID: display.id, spaceUUID: $0)]
        }

        let visibility: MenuBarWallpaperController.MaskVisibility =
          if usesWhiteMenuBarText(onSpace: space.id) {
            .full

          } else if let failureDescription {
            .hidden(reason: failureDescription)

          } else {
            .cornersOnly
          }

        return (display.id, visibility)
      }
    )
  }

  // Applies all available conversions, then prepares the next missing one, prioritizing visible spaces.
  func update() async throws -> UpdateStatus {
    let store = try WallpaperStore()
    let spaceWallpapers = spaceWallpapers(in: store)

    pendingAssignments.settle(
      savedRequests: Dictionary(
        spaceWallpapers.compactMap { spaceWallpaper in
          spaceWallpaper.convertedWallpaper.map { (spaceWallpaper.desktopPictureTarget, $0.record.request) }
        },
        uniquingKeysWith: { _, latest in latest }
      ),
      existingTargets: Set(spaceWallpapers.map(\.desktopPictureTarget))
    )

    let assessments = spaceWallpapers.map(assessment)
    let requests = Set(assessments.compactMap(\.request))

    self.conversions = conversions.filter { requests.contains($0.key) }
    self.failureDescriptions = Dictionary(
      assessments.compactMap { assessment in
        guard case .fail(let description) = assessment.action else {
          return nil
        }

        return (assessment.spaceWallpaper.desktopPictureTarget, description)
      },
      uniquingKeysWith: { first, _ in first }
    )
    // Images shipped with macOS do not change.
    self.originalFileURLs = Set(
      assessments.compactMap(\.sourceContent?.imageURL).filter { !$0.path(percentEncoded: false).hasPrefix("/System/") }
    )

    await applyChanges(for: assessments, in: store)
    try Task.checkCancellation()

    let missingConversions = assessments.filter { $0.action == .convert }

    guard
      let assessment = missingConversions.first(where: \.spaceWallpaper.isVisible) ?? missingConversions.first,
      let request = assessment.request,
      let sourceContent = assessment.sourceContent
    else {
      return .upToDate
    }

    let conversion = try await WallpaperConverter.convert(request, sourceContent: sourceContent, cache: cache)

    try Task.checkCancellation()

    switch conversion {
    case .converted(let imageURL): Log.info("Using converted wallpaper: \(imageURL.lastPathComponent)")
    case .failed(let description): Log.error(description)
    case .unnecessary: break
    }

    self.conversions[request] = conversion

    return .preparedConversion
  }

  // Failed operations are not retried otherwise, because changing the desktop long after user action is unexpected.
  func retryFailedOperations() {
    self.conversions = conversions.filter { _, conversion in
      guard case .failed = conversion else {
        return true
      }

      return false
    }
    self.hasFailedStoreUpdate = false
  }

  // Restores every converted wallpaper, including those on disconnected displays and displays without a menu bar.
  func restoreOriginals() async {
    self.failureDescriptions.removeAll()

    if hasRestorableWallpapers {
      _ = await restoreOriginals(in: .all)
    }
  }

  // Synchronous restoration for process termination (`invalidate()`), where the app exits before async work can run.
  func restoreOriginalsOnTermination() {
    WallpaperStore.waitForPendingUpdates() // `WallpaperStore.update` runs to completion even after task cancellation.
    retryFailedOperations()

    if hasRestorableWallpapers {
      // Allow `WallpaperAgent` to flush pending changes before relaunching it.
      Thread.sleep(for: WallpaperStore.maximumSaveDelay)
    }

    restoreOriginalsSynchronously()
    removeConvertedPhotos()
    logMissingOriginals()
  }

  // Converted wallpapers stay selected when their original file or record is missing.
  func logMissingOriginals() {
    guard let store = try? WallpaperStore() else {
      return
    }

    var names: Set<String> = []

    for content in store.desktopContents.values {
      do {
        if let convertedWallpaper = try cache.convertedWallpaper(for: content), !convertedWallpaper.isRestorable {
          names.insert(content.description)
        }
      } catch {
        names.insert(content.description)
      }
    }

    for name in names.sorted() {
      Log.error("Failed to find the original of converted wallpaper: \(name)")
    }
  }

  // Converted wallpapers would otherwise accumulate in "Your Photos", slowing down subsequent changes.
  func removeConvertedPhotos() {
    guard !hasPendingAssignments else {
      return
    }

    do {
      try WallpaperPhotoList.removePhotos(in: cache.imagesDirectoryURL)
    } catch {
      Log.error(error.localizedDescription)
    }
  }

  func removeUnusedWallpapers() throws {
    try cache.removeUnusedWallpapers(keeping: WallpaperStore().desktopContents.values)
  }

  func diagnosticLines() -> [String] {
    guard let store = try? WallpaperStore() else {
      return ["Wallpaper store: <unavailable>"]
    }

    let wallpaperLines = spaceWallpapers(in: store).flatMap { spaceWallpaper in
      let desktopPictureTarget = spaceWallpaper.desktopPictureTarget
      let spaceID = spaceWallpaper.spaceID
      let original: String
      let convertedDescription: String

      switch spaceWallpaper.convertedWallpaperResult {
      case .success(let convertedWallpaper):
        original = (convertedWallpaper?.originalContent ?? spaceWallpaper.content).description
        convertedDescription = "\(convertedWallpaper != nil)"

      case .failure(let error):
        original = error.localizedDescription
        convertedDescription = "true (missing record)"
      }

      return [
        "Display \(desktopPictureTarget.displayID), space \(spaceID)\(spaceWallpaper.isVisible ? " (visible)" : ""):",
        "  White menu bar text: \(usesWhiteMenuBarText(onSpace: spaceID))",
        "  Wallpaper: \(original)",
        "  Converted: \(convertedDescription)",
        "  Failure: \(failureDescriptions[desktopPictureTarget] ?? "<none>")"
      ]
    }

    return ["\"Show on all Spaces\" is restored when disabled: \(cache.sharedContent() != nil)"] + wallpaperLines
  }

  private func usesWhiteMenuBarText(onSpace spaceID: SpaceID) -> Bool {
    return skyLightFramework.menuBarAppearanceTheme(onSpace: spaceID) == .dark
  }

  private func spaceWallpapers(in store: WallpaperStore) -> [SpaceWallpaper] {
    let allDisplaySpaces = skyLightFramework.displaySpaces()
    return displayScope.displays.flatMap { display in
      let displaySpaces = allDisplaySpaces.displaySpaces(for: display.identifier)
      let canvas = WallpaperCanvas(screen: display.screen)

      return (displaySpaces?.spaces ?? []).filter(\.isUserSpace).compactMap { space -> SpaceWallpaper? in
        guard
          let spaceUUID = space.uuid,
          let (location, content) = store.resolvedDesktopContent(for: display.identifier, spaceUUID: spaceUUID)
        else {
          return nil
        }

        return SpaceWallpaper(
          desktopPictureTarget: DesktopPictureTarget(displayID: display.id, spaceUUID: spaceUUID),
          spaceID: space.id,
          isVisible: space.id == displaySpaces?.currentSpaceID,
          location: location,
          content: content,
          convertedWallpaperResult: Result { () throws(ConvertedWallpaperCache.Error) in
            try cache.convertedWallpaper(for: content)
          },
          canvas: canvas
        )
      }
    }
  }

  private func assessment(of spaceWallpaper: SpaceWallpaper) -> Assessment {
    let convertedWallpaper = spaceWallpaper.convertedWallpaper
    let unconvertedAction: Assessment.Action = convertedWallpaper?.isRestorable == true ? .restore : .none

    guard let canvas = spaceWallpaper.canvas else {
      return Assessment(spaceWallpaper: spaceWallpaper, action: unconvertedAction)
    }

    if case .failure(let error) = spaceWallpaper.convertedWallpaperResult {
      return Assessment(spaceWallpaper: spaceWallpaper, action: .fail(description: error.localizedDescription))
    }

    let sourceContent = convertedWallpaper?.originalContent ?? spaceWallpaper.content
    let defaultFillColor: WallpaperContent.Color?

    if case .image(let image) = sourceContent.selection, image.fillColor == nil {
      defaultFillColor = spaceWallpaper.desktopPictureTarget.fillColor
    } else {
      defaultFillColor = nil
    }

    if let convertedWallpaper, !convertedWallpaper.hasChangedLayout {
      let recordedSourceContent = convertedWallpaper.record.sourceContent
      let request = try? WallpaperConversionRequest(
        content: recordedSourceContent,
        canvas: canvas,
        defaultFillColor: defaultFillColor
      )

      if let request, request == convertedWallpaper.record.request, cache.imageURL(for: request) != nil {
        return Assessment(
          spaceWallpaper: spaceWallpaper,
          sourceContent: recordedSourceContent,
          request: request,
          action: .none
        )
      }
    }

    do {
      let request = try WallpaperConversionRequest(
        content: sourceContent,
        canvas: canvas,
        defaultFillColor: defaultFillColor
      )
      let action: Assessment.Action

      switch conversions[request] {
      case .converted: action = cache.imageURL(for: request).map { .apply(imageURL: $0) } ?? .convert
      case .unnecessary: action = unconvertedAction
      case .failed(let description): action = .fail(description: description)
      case nil: action = .convert
      }

      return Assessment(spaceWallpaper: spaceWallpaper, sourceContent: sourceContent, request: request, action: action)
    } catch {
      // A converted wallpaper remains usable without its original, unless the resolution changes.
      return Assessment(
        spaceWallpaper: spaceWallpaper,
        sourceContent: sourceContent,
        action: convertedWallpaper?.record.request.canvas == canvas
          ? .none
          : .fail(description: error.localizedDescription)
      )
    }
  }

  private func applyChanges(for assessments: [Assessment], in store: WallpaperStore) async {
    let restorations = assessments.filter { $0.action == .restore }

    let assignments = assessments.compactMap { assessment -> WallpaperAssignment? in
      guard case .apply(let imageURL) = assessment.action, let request = assessment.request else {
        return nil
      }

      return WallpaperAssignment(request: request, imageURL: imageURL, spaceWallpaper: assessment.spaceWallpaper)
    }

    if !restorations.isEmpty {
      let convertedCount = assessments.count { $0.spaceWallpaper.convertedWallpaper != nil }
      let isLastConversion = assignments.isEmpty && convertedCount == restorations.count
      let scope: RestorationScope =
        isLastConversion ? .all : .locations(Set(restorations.map(\.spaceWallpaper.location)))

      // Restoring relaunches `WallpaperAgent`; the resulting store change triggers another update.
      let isRestored = await restoreOriginals(in: scope)

      guard !isRestored, !Task.isCancelled else {
        return
      }
    }

    do {
      try updateSharedContent(in: store, isConverting: !assignments.isEmpty)
    } catch {
      // Abort rather than applying conversions without a saved shared wallpaper, which would permanently disable "Show
      // on all Spaces".
      fail(assignments, description: error.localizedDescription)
      return
    }

    for assignment in assignments {
      apply(assignment)
    }
  }

  private func apply(_ assignment: WallpaperAssignment) {
    let request = assignment.request
    let desktopPictureTarget = assignment.spaceWallpaper.desktopPictureTarget

    switch pendingAssignments.nextStep(for: request, on: desktopPictureTarget) {
    case .attempt(let number):
      desktopPictureTarget.setImage(at: assignment.imageURL, options: request.desktopPictureOptions)
      pendingAssignments.recordAttempt(number: number, for: request, on: desktopPictureTarget)

    case .wait:
      break

    case .giveUp:
      pendingAssignments.remove(for: desktopPictureTarget)
      fail([assignment], description: "Failed to apply converted wallpaper: \(assignment.imageURL.lastPathComponent)")
    }
  }

  private func fail(_ assignments: [WallpaperAssignment], description: String) {
    Log.error(description)

    for assignment in assignments {
      self.conversions[assignment.request] = .failed(description: description)
      self.failureDescriptions[assignment.spaceWallpaper.desktopPictureTarget] = description
    }
  }

  private func restoreOriginals(in scope: RestorationScope) async -> Bool {
    guard !hasFailedStoreUpdate else {
      return false
    }

    let mutation = Self.makeRestorationMutation(in: scope, cache: cache)
    let result: Result<Void, WallpaperStore.Error>

    do {
      try await WallpaperStore.update(backingUpTo: cache.storeBackupURL, mutation)
      result = .success(())
    } catch {
      result = .failure(error)
    }

    return finishRestoration(result, in: scope)
  }

  private func restoreOriginalsSynchronously() {
    self.failureDescriptions.removeAll()

    if hasRestorableWallpapers {
      guard !hasFailedStoreUpdate else {
        return
      }

      let mutation = Self.makeRestorationMutation(in: .all, cache: cache)

      let result = Result { () throws(WallpaperStore.Error) in
        try WallpaperStore.update(backingUpTo: cache.storeBackupURL, mutation)
      }

      _ = finishRestoration(result, in: .all)
    } else if (try? WallpaperStore())?.sharedDesktopContent != nil {
      // A cancelled async restoration may have updated the store before clearing the cached shared wallpaper.
      cache.removeSharedContent()
    }
  }

  // Each attempt can blank the desktop and change the store, which triggers another update, so stop after a failure.
  private func finishRestoration(_ result: Result<Void, WallpaperStore.Error>, in scope: RestorationScope) -> Bool {
    switch result {
    case .success:
      pendingAssignments.removeAll()

      if case .all = scope {
        cache.removeSharedContent()
      }

      return true

    case .failure(let error):
      Log.error(error.localizedDescription)
      self.hasFailedStoreUpdate = true

      return false
    }
  }

  // Relaunching `WallpaperAgent` also discards converted wallpapers that it has not saved yet.
  private func hasRestorableWallpapers(in store: WallpaperStore) -> Bool {
    return hasPendingAssignments
      || store.desktopContents.values.contains { (try? cache.convertedWallpaper(for: $0))?.isRestorable == true }
      || Self.restorableSharedContent(in: store, cache: cache) != nil
  }

  // Remembers whether "Show on all Spaces" was on, which applying converted wallpapers turns off.
  private func updateSharedContent(in store: WallpaperStore, isConverting: Bool) throws {
    if let sharedContent = store.sharedDesktopContent {
      if isConverting {
        let convertedWallpaper = try cache.convertedWallpaper(for: sharedContent)
        try cache.storeSharedContent(convertedWallpaper?.originalContent ?? sharedContent)
      }
    } else if let sharedContent = cache.sharedContent(),
      !Self.isSharedContent(sharedContent, usedIn: store, cache: cache)
    {
      // The user has since selected a different wallpaper for some of the spaces.
      cache.removeSharedContent()
    }
  }

  private static func makeRestorationMutation(
    in scope: RestorationScope,
    cache: ConvertedWallpaperCache
  ) -> @Sendable (inout WallpaperStore) -> Void {
    return { store in
      if case .all = scope, let sharedContent = restorableSharedContent(in: store, cache: cache) {
        store.setSharedDesktopContent(sharedContent)
        return
      }

      for (location, content) in store.desktopContents where scope.contains(location) {
        if let convertedWallpaper = try? cache.convertedWallpaper(for: content), convertedWallpaper.isRestorable {
          store.setDesktopContent(convertedWallpaper.originalContent, at: location)
        }
      }
    }
  }

  private nonisolated static func restorableSharedContent(
    in store: WallpaperStore,
    cache: ConvertedWallpaperCache
  ) -> WallpaperContent? {
    guard
      store.sharedDesktopContent == nil,
      let sharedContent = cache.sharedContent(),
      sharedContent.isAvailable,
      isSharedContent(sharedContent, usedIn: store, cache: cache)
    else {
      return nil
    }

    return sharedContent
  }

  private nonisolated static func isSharedContent(
    _ sharedContent: WallpaperContent,
    usedIn store: WallpaperStore,
    cache: ConvertedWallpaperCache
  ) -> Bool {
    let wallpapers = store.desktopContents.values.map { content in
      (content: content, convertedWallpaper: try? cache.convertedWallpaper(for: content))
    }

    let defaultFillColor = wallpapers.compactMap(\.convertedWallpaper?.record.request.defaultFillColor).first

    return wallpapers.allSatisfy { content, convertedWallpaper in
      (convertedWallpaper?.originalContent ?? content).isEquivalent(
        to: sharedContent,
        defaultFillColor: defaultFillColor
      )
    }
  }
}

@MainActor
private final class MenuBarWallpaperController {
  enum MaskVisibility {
    case full
    case cornersOnly
    case hidden(reason: String)
  }

  private enum Mode {
    case active
    case inactive(restorationTime: ContinuousClock.Instant)

    var isActive: Bool {
      guard case .active = self else {
        return false
      }

      return true
    }
  }

  private struct ActiveState: ~Copyable {
    let updateTasks: [Task<Void, Never>]
    let updateContinuation: AsyncStream<Void>.Continuation
    let requestContinuation: AsyncStream<Void>.Continuation
    var activeUpdateTask: Task<Void, Never>?
    var pendingAssignmentsTask: Task<Void, Never>?
    var originalFileObservationTasks: [URL: Task<Void, Never>] = [:]

    deinit {
      for task in updateTasks {
        task.cancel()
      }

      activeUpdateTask?.cancel()
      pendingAssignmentsTask?.cancel()

      for task in originalFileObservationTasks.values {
        task.cancel()
      }

      requestContinuation.finish()
      updateContinuation.finish()
    }

    mutating func cancelObservationTasks() {
      pendingAssignmentsTask?.cancel()

      self.pendingAssignmentsTask = nil

      for task in originalFileObservationTasks.values {
        task.cancel()
      }

      self.originalFileObservationTasks.removeAll()
    }

    consuming func invalidate() {
      _ = consume self
    }
  }

  // Signals that mask visibility may have changed.
  let updates: AsyncStream<Void>

  private static let cleanupInterval: Duration = .seconds(24 * 60 * 60)

  private let reconciler: MenuBarWallpaperReconciler
  private var mode: Mode = .inactive(restorationTime: .now)
  private var cleanupTime: ContinuousClock.Instant = .now
  private var activeState: ActiveState?

  init(displayScope: DisplayScope, skyLightFramework: SkyLightFramework) throws {
    let storeChanges = try FileWatcher.changes(to: WallpaperStore.fileURL)
    // Coalesces requests made while an update is in progress.
    let (requests, requestContinuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    let (updates, updateContinuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))

    self.reconciler = MenuBarWallpaperReconciler(
      displayScope: displayScope,
      skyLightFramework: skyLightFramework
    )
    self.updates = updates

    self.activeState = ActiveState(
      updateTasks: [
        Task {
          for await _ in storeChanges {
            requestContinuation.yield()
          }
        },
        Task { [weak self] in
          for await _ in requests {
            guard let self else {
              break
            }

            await runUpdate()
          }
        }
      ],
      updateContinuation: updateContinuation,
      requestContinuation: requestContinuation
    )
  }

  isolated deinit {
    invalidate()
  }

  func maskVisibilitiesByDisplayID() -> [CGDirectDisplayID: MaskVisibility] {
    return reconciler.maskVisibilitiesByDisplayID()
  }

  func diagnosticLines() -> [String] {
    return reconciler.diagnosticLines()
  }

  func requestUpdate() {
    activeState?.requestContinuation.yield()
  }

  // Wallpapers are converted while active, and restored otherwise.
  func setActive(_ isActive: Bool) {
    guard activeState != nil else {
      return
    }

    let didChange = mode.isActive != isActive
    // Let `WallpaperAgent` save recent changes, which restoring would discard.
    self.mode = isActive ? .active : .inactive(restorationTime: .now + WallpaperStore.maximumSaveDelay)
    reconciler.retryFailedOperations()

    if didChange {
      activeState?.activeUpdateTask?.cancel()
    }

    if !isActive {
      activeState?.cancelObservationTasks()
      reconciler.logMissingOriginals()
    }

    requestUpdate()
  }

  func invalidate() {
    guard let activeState = activeState.take() else {
      return
    }

    activeState.invalidate()
    reconciler.restoreOriginalsOnTermination()
  }

  private func runUpdate() async {
    guard activeState != nil else {
      return
    }

    let task = Task { [weak self] in
      guard let self else {
        return
      }

      await performUpdate()
    }

    self.activeState?.activeUpdateTask = task

    await task.value

    if activeState?.activeUpdateTask == task {
      self.activeState?.activeUpdateTask = nil
    }
  }

  private func performUpdate() async {
    switch mode {
    case .active: await convertWallpapers()
    case .inactive: await restoreWallpapers()
    }

    if !Task.isCancelled {
      reconciler.removeConvertedPhotos()
    }
  }

  private func convertWallpapers() async {
    do {
      while try await reconciler.update() == .preparedConversion {
        guard !Task.isCancelled, mode.isActive, activeState != nil else {
          return
        }

        activeState?.updateContinuation.yield()
      }

      try removeUnusedWallpapersIfNeeded()

    } catch is CancellationError {
      return

    } catch {
      Log.error(error.localizedDescription)
    }

    guard !Task.isCancelled, mode.isActive, activeState != nil else {
      return
    }

    activeState?.updateContinuation.yield()
    updateOriginalFileObservationTasks()
    schedulePendingAssignmentsUpdate()
  }

  private func restoreWallpapers() async {
    // The mask may be enabled and disabled again in the meantime, which postpones the restoration.
    while case .inactive(let restorationTime) = mode,
      reconciler.hasRestorableWallpapers,
      ContinuousClock.now < restorationTime
    {
      do {
        try await Task.sleep(until: restorationTime, clock: .continuous)
      } catch {
        return
      }

      guard !Task.isCancelled else {
        return
      }
    }

    guard !Task.isCancelled, case .inactive = mode else {
      return
    }

    await reconciler.restoreOriginals()
  }

  private func removeUnusedWallpapersIfNeeded() throws {
    guard ContinuousClock.now >= cleanupTime else {
      return
    }

    self.cleanupTime = .now + Self.cleanupInterval

    try reconciler.removeUnusedWallpapers()
  }

  private func schedulePendingAssignmentsUpdate() {
    guard let requestContinuation = activeState?.requestContinuation else {
      return
    }

    activeState?.pendingAssignmentsTask?.cancel()

    self.activeState?.pendingAssignmentsTask = reconciler.nextPendingAssignmentExpirationTime.map {
      expirationTime in
      Task { [requestContinuation] in
        do {
          try await Task.sleep(until: expirationTime, clock: .continuous)
          requestContinuation.yield()
        } catch {
          // Skip the wake-up when superseded or invalidated.
        }
      }
    }
  }

  // Re-convert wallpapers when their source files are modified in place.
  private func updateOriginalFileObservationTasks() {
    guard let watchedFileURLs = activeState?.originalFileObservationTasks.keys else {
      return
    }

    let fileURLs = reconciler.originalFileURLs

    for fileURL in Set(watchedFileURLs).subtracting(fileURLs) {
      activeState?.originalFileObservationTasks.removeValue(forKey: fileURL)?.cancel()
    }

    for fileURL in fileURLs where activeState?.originalFileObservationTasks[fileURL] == nil {
      do {
        let changes = try FileWatcher.changes(to: fileURL)
        self.activeState?.originalFileObservationTasks[fileURL] = Task { [weak self] in
          for await _ in changes {
            guard let self else {
              break
            }

            reconciler.retryFailedOperations()
            requestUpdate()
          }
        }
      } catch {
        Log.error(error.localizedDescription)
      }
    }
  }
}

@MainActor
private enum AppKitWindowCornerRadius {
  // `NSConvolutionOverride1` stores `Float.leastNonzeroMagnitude` (~1.4e-45) for sharp (0 pt) corners because AppKit
  // treats `0` as unset.
  private static let minimumVisibleCornerRadius: CGFloat = 0.25
  private static let probeWindowDimension: CGFloat = 1_000

  static func current() -> CGFloat {
    // A deferred titled window resolves AppKit's effective corner radius (including any `NSConvolutionOverride1`
    // preference override) without allocating a window-server surface.
    let probeWindow = NSWindow(
      contentRect: CGRect(x: 0, y: 0, width: probeWindowDimension, height: probeWindowDimension),
      styleMask: [.titled],
      backing: .buffered,
      defer: true
    )
    probeWindow.isReleasedWhenClosed = false

    let radius =
      probeWindow.contentView?.effectiveCornerRadii?.bottomLeft
      ?? probeWindow.contentView?.superview?.effectiveCornerRadii?.topLeft
      ?? 0

    return radius >= minimumVisibleCornerRadius ? radius : 0
  }
}

@MainActor
private final class MenuBarMaskWindow: NSWindow {
  private(set) var layout: MenuBarMaskLayout

  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }

  private let rootLayer = CALayer()
  private let menuBarLayer = CALayer()
  private let cornerLayers: [(corner: MaskCorner, layer: CALayer)]

  init(layout: MenuBarMaskLayout, cornerMaskImage: CGImage?) {
    self.layout = layout
    self.cornerLayers = MaskCorner.allCases.map { corner in
      let layer = CALayer()
      layer.transform = corner.maskTransform

      return (corner: corner, layer: layer)
    }

    super.init(contentRect: layout.screenFrame, styleMask: .borderless, backing: .buffered, defer: false)

    // Above desktop icons and WindowServer's contrast-gradient ("underbelly") window behind the menu bar.
    self.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow) + 2))
    self.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
    self.isOpaque = false
    self.backgroundColor = .clear
    self.hasShadow = false
    self.ignoresMouseEvents = true
    self.isReleasedWhenClosed = false
    self.hidesOnDeactivate = false
    self.isExcludedFromWindowsMenu = true
    self.animationBehavior = .none

    // Matches the strip that is drawn on converted wallpapers.
    menuBarLayer.backgroundColor = .black
    rootLayer.addSublayer(menuBarLayer)

    for (_, layer) in cornerLayers {
      rootLayer.addSublayer(layer)
    }

    // Use a layer-hosting view with no drawing so Core Animation composites the solid menu bar layer and small corner
    // layers directly without allocating a full-screen pixel backing store.
    let containerView = NSView(frame: CGRect(origin: .zero, size: layout.screenFrame.size))
    containerView.layer = rootLayer
    containerView.wantsLayer = true
    containerView.layerContentsRedrawPolicy = .never

    self.contentView = containerView

    applyLayers(layout: layout, cornerMaskImage: cornerMaskImage)
  }

  override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
    return frameRect
  }

  func apply(layout: MenuBarMaskLayout, cornerMaskImage: CGImage?) {
    self.layout = layout

    if frame != layout.screenFrame {
      setFrame(layout.screenFrame, display: false)
    }

    applyLayers(layout: layout, cornerMaskImage: cornerMaskImage)
  }

  private func applyLayers(layout: MenuBarMaskLayout, cornerMaskImage: CGImage?) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)

    defer {
      CATransaction.commit()
    }

    rootLayer.frame = CGRect(origin: .zero, size: layout.screenFrame.size)
    rootLayer.contentsScale = layout.backingScaleFactor

    menuBarLayer.isHidden = !layout.hasVisibleMenuBarMask
    menuBarLayer.frame = layout.menuBarFrame
    menuBarLayer.contentsScale = layout.backingScaleFactor

    for (corner, layer) in cornerLayers {
      let frame = layout.cornerFrame(for: corner)

      layer.contents = cornerMaskImage
      layer.contentsScale = layout.backingScaleFactor
      layer.bounds = CGRect(origin: .zero, size: frame.size)
      layer.position = CGPoint(x: frame.midX, y: frame.midY)
    }
  }
}

@MainActor
private final class MenuBarMaskController: AgentController {
  private struct ObservationState: ~Copyable {
    let menuBarAppearanceSubscription: SkyLightEventMonitor.Subscription
    let tasks: [Task<Void, Never>]
    let menuBarBackgroundObservation: NSKeyValueObservation

    deinit {
      for task in tasks {
        task.cancel()
      }

      menuBarBackgroundObservation.invalidate()
    }

    consuming func invalidate() {
      _ = consume self
    }
  }

  private let displayScope: DisplayScope
  private let windowCornerRadius: CGFloat
  private let wallpaperController: MenuBarWallpaperController
  private var isEnabled = true
  private var enabledMenuBarBackgroundSettings: Set<MenuBarBackgroundSetting> = []
  private var hiddenReasonsByDisplayID: [CGDirectDisplayID: String] = [:]
  private var maskWindowsByDisplayID: [CGDirectDisplayID: MenuBarMaskWindow] = [:]
  private var cornerMaskImageCache = MaskCornerImageCache()
  private var observationState: ObservationState?

  private var isActive: Bool { isEnabled && enabledMenuBarBackgroundSettings.isEmpty }

  init(displayScope: DisplayScope) throws {
    try Permission.fullDiskAccess.ensureGranted()

    let skyLightFramework = try SkyLightFramework()
    let menuBarAppearanceSubscription = try SkyLightEventMonitor.subscribe(
      to: [.menuBarAppearanceChanged],
      using: skyLightFramework
    )

    self.displayScope = displayScope
    self.windowCornerRadius = AppKitWindowCornerRadius.current()
    self.wallpaperController = try MenuBarWallpaperController(
      displayScope: displayScope,
      skyLightFramework: skyLightFramework
    )

    let tasks = [
      NotificationCenter.default.observe(
        NSApplication.didChangeScreenParametersNotification,
        for: self
      ) { menuBarMaskController in
        menuBarMaskController.handleScreenOrSpaceChange()
      },
      NSWorkspace.shared.notificationCenter.observe(
        NSWorkspace.activeSpaceDidChangeNotification,
        for: self
      ) { menuBarMaskController in
        menuBarMaskController.handleScreenOrSpaceChange()
      },
      NSWorkspace.shared.notificationCenter.observe(
        NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
        for: self
      ) { menuBarMaskController in
        menuBarMaskController.handleMenuBarBackgroundSettingsChange()
      },
      Task { [weak self, events = menuBarAppearanceSubscription.events] in
        for await _ in events {
          guard let self else {
            break
          }

          refreshMaskWindows()
        }
      },
      Task { [weak self, updates = wallpaperController.updates] in
        for await _ in updates {
          guard let self else {
            break
          }

          refreshMaskWindows()
        }
      }
    ]

    let menuBarBackgroundObservation = UserDefaults.standard.observe(\.isMenuBarBackgroundVisible) { [weak self] _, _ in
      Task { @MainActor in
        self?.handleMenuBarBackgroundSettingsChange()
      }
    }

    self.observationState = ObservationState(
      menuBarAppearanceSubscription: menuBarAppearanceSubscription,
      tasks: tasks,
      menuBarBackgroundObservation: menuBarBackgroundObservation
    )

    updateMenuBarBackgroundSettings()
    handleActivationChange()
  }

  isolated deinit {
    invalidate()
  }

  func handleCommand(_ command: ToggleAgentCommand) {
    switch command {
    case .toggle: toggleEnabled()
    }
  }

  func invalidate() {
    guard let observationState = observationState.take() else {
      return
    }

    observationState.invalidate()
    wallpaperController.invalidate()
    removeMaskWindows()
  }

  func diagnosticLines() -> [String] {
    let formattedCornerRadius = Double(windowCornerRadius).formatted(.number.precision(.fractionLength(0...2)))

    var lines = [
      Permission.fullDiskAccess.diagnosticLine,
      "Enabled: \(isEnabled)",
      "Conflicting system settings: \(Self.formattedSettings(enabledMenuBarBackgroundSettings) ?? "<none>")",
      "Display scope: \(displayScope)",
      "Window corner radius: \(formattedCornerRadius) pt",
      "Active mask windows: \(maskWindowsByDisplayID.count)"
    ]

    for (displayID, maskWindow) in maskWindowsByDisplayID.sorted(by: { $0.key < $1.key }) {
      let layout = maskWindow.layout
      let displayKind = CGDisplayIsBuiltin(displayID) != 0 ? "built-in" : "external"
      let frameDescription =
        "\(Int(layout.screenFrame.width))×\(Int(layout.screenFrame.height)) at (\(Int(layout.screenFrame.minX)), \(Int(layout.screenFrame.minY)))"

      lines.append(
        "  Display \(displayID) (\(displayKind)): \(frameDescription), menu bar: \(layout.menuBarHeight) pt (\(layout.isMenuBarMasked ? "masked" : "not masked")), corner radius: \(layout.cornerRadius) pt, scale: \(layout.backingScaleFactor)x"
      )
    }

    return lines + wallpaperController.diagnosticLines()
  }

  private func toggleEnabled() {
    self.isEnabled.toggle()
    handleActivationChange()
  }

  private func handleScreenOrSpaceChange() {
    refreshMaskWindows()
    wallpaperController.requestUpdate()
  }

  private func handleMenuBarBackgroundSettingsChange() {
    guard observationState != nil else {
      return
    }

    let wasActive = isActive

    updateMenuBarBackgroundSettings()

    if isActive != wasActive {
      handleActivationChange()
    }
  }

  private func updateMenuBarBackgroundSettings() {
    let enabledSettings = MenuBarBackgroundSetting.enabledSettings

    if let newSettings = Self.formattedSettings(enabledSettings.subtracting(enabledMenuBarBackgroundSettings)) {
      Log.info("Disabling the mask while this is turned on in System Settings: \(newSettings)")
    }

    self.enabledMenuBarBackgroundSettings = enabledSettings
  }

  private func handleActivationChange() {
    refreshMaskWindows()
    wallpaperController.setActive(isActive)
  }

  private func refreshMaskWindows() {
    guard observationState != nil else {
      return
    }

    var layoutsByDisplayID: [CGDirectDisplayID: MenuBarMaskLayout] = [:]

    if isActive {
      let maskVisibilitiesByDisplayID = wallpaperController.maskVisibilitiesByDisplayID()

      updateHiddenReasons(using: maskVisibilitiesByDisplayID)

      layoutsByDisplayID = self.layoutsByDisplayID(using: maskVisibilitiesByDisplayID)
    } else {
      self.hiddenReasonsByDisplayID.removeAll()
    }

    removeMaskWindows { layoutsByDisplayID[$0] == nil }

    for (displayID, layout) in layoutsByDisplayID {
      let cornerMaskImage = layout.cornerMaskImageKey.flatMap { cornerMaskImageCache.image(for: $0) }

      guard let maskWindow = maskWindowsByDisplayID[displayID] else {
        let maskWindow = MenuBarMaskWindow(layout: layout, cornerMaskImage: cornerMaskImage)
        maskWindow.orderFrontRegardless()

        self.maskWindowsByDisplayID[displayID] = maskWindow

        continue
      }

      if maskWindow.layout != layout || maskWindow.frame != layout.screenFrame {
        maskWindow.apply(layout: layout, cornerMaskImage: cornerMaskImage)
      }

      if !maskWindow.isVisible {
        maskWindow.orderFrontRegardless()
      }
    }

    cornerMaskImageCache.prune(keeping: Set(layoutsByDisplayID.values.compactMap(\.cornerMaskImageKey)))
  }

  private func updateHiddenReasons(
    using maskVisibilitiesByDisplayID: [CGDirectDisplayID: MenuBarWallpaperController.MaskVisibility]
  ) {
    let hiddenReasonsByDisplayID = maskVisibilitiesByDisplayID.compactMapValues { maskVisibility -> String? in
      guard case .hidden(let reason) = maskVisibility else {
        return nil
      }

      return reason
    }

    for (displayID, reason) in hiddenReasonsByDisplayID where self.hiddenReasonsByDisplayID[displayID] != reason {
      Log.info("Hiding the mask on display \(displayID) because its menu bar text is dark: \(reason)")
    }

    self.hiddenReasonsByDisplayID = hiddenReasonsByDisplayID
  }

  private func layoutsByDisplayID(
    using maskVisibilitiesByDisplayID: [CGDirectDisplayID: MenuBarWallpaperController.MaskVisibility]
  ) -> [CGDirectDisplayID: MenuBarMaskLayout] {
    var layoutsByDisplayID: [CGDirectDisplayID: MenuBarMaskLayout] = [:]

    for display in displayScope.displays {
      let isMenuBarMasked: Bool

      switch maskVisibilitiesByDisplayID[display.id] {
      case .full: isMenuBarMasked = true
      case .cornersOnly, nil: isMenuBarMasked = false
      case .hidden: continue
      }

      let layout = MenuBarMaskLayout(
        screen: display.screen,
        windowCornerRadius: windowCornerRadius,
        isMenuBarMasked: isMenuBarMasked
      )

      if layout.hasVisibleContent {
        layoutsByDisplayID[display.id] = layout
      }
    }

    return layoutsByDisplayID
  }

  private func removeMaskWindows(where shouldRemove: (CGDirectDisplayID) -> Bool = { _ in true }) {
    for (displayID, maskWindow) in maskWindowsByDisplayID where shouldRemove(displayID) {
      maskWindow.orderOut(nil)
      maskWindow.close()

      self.maskWindowsByDisplayID[displayID] = nil
    }
  }

  private static func formattedSettings(_ settings: Set<MenuBarBackgroundSetting>) -> String? {
    return settings.isEmpty ? nil : settings.map(\.description).sorted().joined(separator: ", ")
  }
}

@main
enum MenuBarMask {
  static func main() {
    Agent.run(subsystem: Configuration.subsystem, activationPolicy: .accessory) {
      return try MenuBarMaskController(displayScope: Configuration.displayScope)
    }
  }
}
