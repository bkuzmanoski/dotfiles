// Shared: CommandLineOptions Comparable FixedPointFormatStyle Log NSScreen ScreenCapturePermission SkyLightFramework
// Shared: WindowInfo

import AppKit

enum Configuration {
  static let labelForegroundColor: NSColor = .white
  static let labelBackgroundColor: NSColor = .systemRed
  static let labelMargin: CGFloat = 6.0
  static let labelCornerRadius: CGFloat = 4.0
  static let labelPadding: (horizontal: CGFloat, vertical: CGFloat) = (4.0, 2.0)
  static let labelOffset: CGFloat = 8.0
  static let idleCaptureInterval: Duration = .milliseconds(100)
  static let captureSettleDuration: Duration = .milliseconds(100)
}

extension NSColorSpace {
  static let extendedDisplayP3 =
    CGColorSpace(name: CGColorSpace.extendedDisplayP3).flatMap(NSColorSpace.init(cgColorSpace:)) ?? .displayP3
}

extension NSColor {
  func formatted<S: FormatStyle>(_ style: S) -> S.FormatOutput where S.FormatInput == NSColor {
    return style.format(self)
  }
}

struct HexIntegerFormatStyle<Value: UnsignedInteger>: FormatStyle {
  typealias FormatInput = Value
  typealias FormatOutput = String

  var padToLength: Int
  var uppercase: Bool

  func format(_ value: Value) -> String {
    let string = String(value, radix: 16, uppercase: uppercase)
    return String(repeating: "0", count: max(0, padToLength - string.count)) + string
  }
}

extension FormatStyle {
  static func hex<Value>(padTo length: Int = 2, uppercase: Bool = false) -> Self
  where Self == HexIntegerFormatStyle<Value> {
    return HexIntegerFormatStyle(padToLength: length, uppercase: uppercase)
  }
}

struct RGBFormatStyle: FormatStyle {
  typealias FormatInput = NSColor
  typealias FormatOutput = String

  enum Representation: Hashable, Codable {
    case hex
    case rgb
    case color
  }

  enum Gamut: Hashable, Codable {
    case sRGB
    case native
  }

  var representation: Representation
  var gamut: Gamut = .sRGB

  func format(_ value: NSColor) -> String {
    // Accessing `colorSpace` on a color that isn't component-based raises an exception.
    // `isWideGamutRGB` is true for all extended-range spaces (including extended sRGB), so check the standard-range
    // equivalent.
    let isWideGamut =
      gamut == .native
      && value.type == .componentBased
      && value.colorSpace.cgColorSpace.map { CGColorSpaceCreateCopyWithStandardRange($0).isWideGamutRGB } == true

    // Only pattern colors have no RGB equivalent.
    guard let color = value.usingColorSpace(colorSpace(isWideGamut: isWideGamut)) else {
      return ""
    }

    switch representation {
    case .hex:
      let (red, green, blue) = Self.bytes(of: color)
      return "#\(red.formatted(.hex()))\(green.formatted(.hex()))\(blue.formatted(.hex()))"

    case .rgb:
      let (red, green, blue) = Self.bytes(of: color)
      return "rgb(\(red), \(green), \(blue))"

    case .color:
      let components = [color.redComponent, color.greenComponent, color.blueComponent].map {
        Double($0).formatted(.fixedPoint(fractionLength: 4))
      }

      return "color(\(isWideGamut ? "display-p3" : "srgb") \(components.joined(separator: " ")))"
    }
  }

  private func colorSpace(isWideGamut: Bool) -> NSColorSpace {
    switch (isWideGamut, representation == .color) {
    case (true, true): return .extendedDisplayP3
    case (true, false): return .displayP3
    case (false, true): return .extendedSRGB
    case (false, false): return .sRGB
    }
  }

  private static func bytes(of color: NSColor) -> (red: UInt8, green: UInt8, blue: UInt8) {
    return (byte(color.redComponent), byte(color.greenComponent), byte(color.blueComponent))
  }

  private static func byte(_ component: CGFloat) -> UInt8 {
    return UInt8(Int((component * CGFloat(UInt8.max)).rounded()).clamped(to: Int(UInt8.min)...Int(UInt8.max)))
  }
}

enum PixelCapture {
  enum Error: Swift.Error, LocalizedError {
    case captureFailed
    case unsupportedColorSpace
    case pixelOutOfBounds
    case failedToCreateBitmapContext
    case invalidPixel
    case pixelFullyTransparent

    var errorDescription: String? {
      switch self {
      case .captureFailed: "Screen capture failed."
      case .unsupportedColorSpace: "Captured pixels have an unsupported color space."
      case .pixelOutOfBounds: "Pixel is outside the captured area."
      case .failedToCreateBitmapContext: "Failed to create bitmap context to read the captured pixel."
      case .invalidPixel: "Captured pixel has non-finite components."
      case .pixelFullyTransparent: "Captured pixel is fully transparent."
      }
    }
  }

  struct Location: Equatable {
    let displayID: CGDirectDisplayID
    // Display-local pixel coordinates, top-left origin.
    let x: Int
    let y: Int
    let pixelsPerPoint: Int

    init?(pointerLocation location: CGPoint, on screen: NSScreen) {
      guard let displayID = screen.cgDirectDisplayID else {
        return nil
      }

      let pixelsPerPoint = max(1, Int(screen.backingScaleFactor.rounded()))
      let displayWidth = Int(screen.frame.width) * pixelsPerPoint
      let displayHeight = Int(screen.frame.height) * pixelsPerPoint
      // NSColorSampler picks the pixel at the rounded (not floored) pixel coordinate of the pointer.
      let pixelX = Int(((location.x - screen.frame.minX) * CGFloat(pixelsPerPoint)).rounded())
      let pixelYFromBottom = Int(((location.y - screen.frame.minY) * CGFloat(pixelsPerPoint)).rounded())

      self.displayID = displayID
      self.x = pixelX.clamped(to: 0...max(0, displayWidth - 1))
      self.y = (displayHeight - 1 - pixelYFromBottom).clamped(to: 0...max(0, displayHeight - 1))
      self.pixelsPerPoint = pixelsPerPoint
    }
  }

  @concurrent
  static func color(
    at location: Location,
    excludingWindows excludedWindowIDs: Set<CGWindowID>,
    using skyLightFramework: SkyLightFramework,
    connection: SkyLightFramework.Connection
  ) async throws -> NSColor {
    // Capture rects are in points, so capture the whole point containing the target pixel.
    let displayOrigin = CGDisplayBounds(location.displayID).origin
    let rect = CGRect(
      x: displayOrigin.x + CGFloat(location.x / location.pixelsPerPoint),
      y: displayOrigin.y + CGFloat(location.y / location.pixelsPerPoint),
      width: 1,
      height: 1
    )

    guard
      let image = skyLightFramework.captureScreen(in: rect, excludingWindows: excludedWindowIDs, using: connection)
    else {
      throw Error.captureFailed
    }

    // The capture can be at a higher scale than the display (e.g. 2x for a 1x display when another display is 2x), so
    // locate the pixel relative to the captured image's size.
    let coordinates = (
      x: (location.x % location.pixelsPerPoint) * image.width / location.pixelsPerPoint,
      y: (location.y % location.pixelsPerPoint) * image.height / location.pixelsPerPoint
    )

    return try color(ofPixelAt: coordinates, in: image)
  }

  private static func color(ofPixelAt pixel: (x: Int, y: Int), in image: CGImage) throws -> NSColor {
    guard let imageColorSpace = image.colorSpace, imageColorSpace.model == .rgb else {
      throw Error.unsupportedColorSpace
    }

    // Read in the extended variant of the capture's color space so HDR components above 1 aren't clamped.
    let cgColorSpace = CGColorSpaceCreateExtended(imageColorSpace) ?? imageColorSpace

    guard let colorSpace = NSColorSpace(cgColorSpace: cgColorSpace) else {
      throw Error.unsupportedColorSpace
    }

    guard let pixelImage = image.cropping(to: CGRect(x: pixel.x, y: pixel.y, width: 1, height: 1)) else {
      throw Error.pixelOutOfBounds
    }

    var rgba: [Float] = [0, 0, 0, 0]

    let didDraw = rgba.withUnsafeMutableBytes { buffer in
      guard
        let context = CGContext(
          data: buffer.baseAddress,
          width: 1,
          height: 1,
          bitsPerComponent: 32,
          bytesPerRow: 16,
          space: cgColorSpace,
          bitmapInfo: CGBitmapInfo(alpha: .premultipliedLast, component: .float, byteOrder: .order32Host).rawValue
        )
      else {
        return false
      }

      context.draw(pixelImage, in: CGRect(x: 0, y: 0, width: 1, height: 1))

      return true
    }

    guard didDraw else {
      throw Error.failedToCreateBitmapContext
    }

    guard rgba.allSatisfy(\.isFinite) else {
      throw Error.invalidPixel
    }

    guard rgba[3] > 0 else {
      throw Error.pixelFullyTransparent
    }

    let components = rgba.prefix(3).map { CGFloat($0) / CGFloat(rgba[3]) } + [1.0]

    return NSColor(colorSpace: colorSpace, components: components, count: components.count)
  }
}

final class LabelView: NSView {
  private static let labelFont: NSFont = .systemFont(ofSize: NSFont.labelFontSize, weight: .regular)

  private(set) var text = ""
  private(set) var labelSize: CGSize = .zero

  private var attributedString = NSAttributedString()

  func setText(_ text: String) {
    guard text != self.text else {
      return
    }

    let attributedString = NSAttributedString(
      string: text,
      attributes: [.font: Self.labelFont, .foregroundColor: Configuration.labelForegroundColor]
    )
    let textSize = attributedString.size()

    self.text = text
    self.attributedString = attributedString
    self.labelSize = CGSize(
      width: ceil(textSize.width) + Configuration.labelPadding.horizontal * 2,
      height: ceil(textSize.height) + Configuration.labelPadding.vertical * 2
    )
    self.needsDisplay = true
  }

  override func draw(_ dirtyRect: NSRect) {
    Configuration.labelBackgroundColor.setFill()
    NSBezierPath(
      roundedRect: bounds,
      xRadius: Configuration.labelCornerRadius,
      yRadius: Configuration.labelCornerRadius
    ).fill()
    attributedString.draw(at: CGPoint(x: Configuration.labelPadding.horizontal, y: Configuration.labelPadding.vertical))
  }
}

@MainActor
final class LiveColorPreview: NSObject {
  enum Error: Swift.Error, LocalizedError {
    case alreadyRunning

    var errorDescription: String? {
      switch self {
      case .alreadyRunning: "Live color preview is already running."
      }
    }
  }

  private struct Session {
    let displayLink: CADisplayLink
    let captureConnection: SkyLightFramework.Connection
    var excludedWindowIDs: Set<CGWindowID>?
    var lastMouseLocation: CGPoint?
    var lastCapture: (location: PixelCapture.Location, time: ContinuousClock.Instant)?

    func needsCapture(at location: PixelCapture.Location) -> Bool {
      // Moving within the same pixel doesn't need a new capture until the idle interval picks up content changes.
      guard let lastCapture, lastCapture.location == location else {
        return true
      }

      return ContinuousClock.now - lastCapture.time >= Configuration.idleCaptureInterval
    }
  }

  private static let colorSamplerProcessName = "ColorSampler"
  private static let colorSamplerLoupeRadius: CGFloat = 60.5

  private let format: RGBFormatStyle
  private let window: NSWindow
  private let labelView = LabelView()
  private var skyLightFramework: SkyLightFramework?
  private var session: Session?
  private var captureTask: Task<Void, Never>?
  private var lastCaptureEndTime: ContinuousClock.Instant?

  init(format: RGBFormatStyle) {
    let window = NSWindow(
      // A window without a size isn't placed on a screen, so its display link never fires.
      contentRect: CGRect(x: 0, y: 0, width: 1, height: 1),
      styleMask: .borderless,
      backing: .buffered,
      defer: false
    )
    window.collectionBehavior = [.ignoresCycle, .stationary, .canJoinAllSpaces, .fullScreenAuxiliary]
    window.level = .screenSaver
    window.isOpaque = false
    window.backgroundColor = .clear
    window.hasShadow = false
    window.ignoresMouseEvents = true
    window.alphaValue = 0
    window.contentView = labelView

    self.format = format
    self.window = window

    super.init()
  }

  func start() throws {
    guard session == nil else {
      throw Error.alreadyRunning
    }

    let skyLightFramework = try self.skyLightFramework ?? SkyLightFramework()

    self.skyLightFramework = skyLightFramework

    let captureConnection = try skyLightFramework.makeConnection()

    labelView.setText("")
    window.alphaValue = 0
    window.orderFrontRegardless()

    // Poll the pointer once per frame. NSColorSampler consumes pointer events, so event monitors miss them, and an
    // event tap delivers up to ~1,000 events per second from high-polling-rate devices; moving the label window that
    // often floods the window server, stalling captures for ~500 ms at a time.
    let displayLink = labelView.displayLink(target: self, selector: #selector(displayLinkDidFire))
    displayLink.add(to: .main, forMode: .common)

    self.session = Session(displayLink: displayLink, captureConnection: captureConnection)
  }

  func stop() async {
    endSession()

    // Exiting while a capture is in progress, or immediately after one, causes macOS to show an erroneous screen
    // recording permission prompt.
    await captureTask?.value

    if let lastCaptureEndTime {
      try? await Task.sleep(until: lastCaptureEndTime + Configuration.captureSettleDuration)
    }
  }

  private func endSession() {
    session?.displayLink.invalidate()
    window.orderOut(nil)

    self.session = nil
  }

  @objc private func displayLinkDidFire(_ displayLink: CADisplayLink) {
    guard let session else {
      return
    }

    let mouseLocation = NSEvent.mouseLocation

    if session.excludedWindowIDs == nil {
      // NSColorSampler sometimes keeps its loupe hidden until the pointer moves.
      guard let colorSamplerWindowIDs = Self.colorSamplerWindowIDs(withLoupeNear: mouseLocation) else {
        return
      }

      self.session?.excludedWindowIDs = colorSamplerWindowIDs.union([CGWindowID(window.windowNumber)])
    }

    handlePointer(at: mouseLocation)
  }

  private func handlePointer(at mouseLocation: CGPoint) {
    guard let session, let screen = NSScreen.screen(containing: mouseLocation) else {
      return
    }

    if mouseLocation != session.lastMouseLocation
      || (labelView.labelSize != .zero && window.frame.size != labelView.labelSize)
    {
      self.session?.lastMouseLocation = mouseLocation
      positionWindow(at: mouseLocation, on: screen)
    }

    captureIfNeeded(at: mouseLocation, on: screen)
  }

  private func captureIfNeeded(at mouseLocation: CGPoint, on screen: NSScreen) {
    guard
      let skyLightFramework,
      let currentSession = session,
      let excludedWindowIDs = currentSession.excludedWindowIDs,
      captureTask == nil,
      let location = PixelCapture.Location(pointerLocation: mouseLocation, on: screen),
      currentSession.needsCapture(at: location)
    else {
      return
    }

    self.session?.lastCapture = (location, .now)
    self.captureTask = Task { [weak self, captureConnection = currentSession.captureConnection] in
      let result = await Result {
        try await PixelCapture.color(
          at: location,
          excludingWindows: excludedWindowIDs,
          using: skyLightFramework,
          connection: captureConnection
        )
      }

      guard let self else {
        return
      }

      self.captureTask = nil
      self.lastCaptureEndTime = .now

      guard session != nil else {
        return
      }

      switch result {
      case .success(let color):
        labelView.setText(color.formatted(format))
        handlePointer(at: NSEvent.mouseLocation)

        let alphaValue: CGFloat = labelView.text.isEmpty ? 0 : 1

        if window.alphaValue != alphaValue {
          window.alphaValue = alphaValue
        }

      case .failure(PixelCapture.Error.invalidPixel), .failure(PixelCapture.Error.pixelFullyTransparent):
        break

      case .failure(let error):
        Log.error("Live preview unavailable: \(error.localizedDescription)")
        endSession()
      }
    }
  }

  private func positionWindow(at mouseLocation: CGPoint, on screen: NSScreen) {
    let labelSize = labelView.labelSize

    guard labelSize != .zero else {
      return
    }

    let screenFrame = screen.frame
    let offset = Self.colorSamplerLoupeRadius + Configuration.labelOffset
    var originY = mouseLocation.y - offset - labelSize.height

    if originY < screenFrame.minY + Configuration.labelMargin {
      originY = mouseLocation.y + offset
    }

    let originX = (mouseLocation.x - labelSize.width / 2).clamped(
      to: (screenFrame.minX + Configuration.labelMargin)...max(
        screenFrame.minX + Configuration.labelMargin,
        screenFrame.maxX - labelSize.width - Configuration.labelMargin
      )
    )

    let origin = CGPoint(x: round(originX), y: round(originY))

    if window.frame.size == labelSize {
      window.setFrameOrigin(origin)
    } else {
      window.setFrame(CGRect(origin: origin, size: labelSize), display: false)
    }
  }

  // Returns all of ColorSampler's window IDs once its loupe is on screen near the pointer.
  private static func colorSamplerWindowIDs(withLoupeNear mouseLocation: CGPoint) -> Set<CGWindowID>? {
    let colorSamplerWindowInfos = (WindowInfo.list(options: [.optionOnScreenOnly, .excludeDesktopElements]) ?? [])
      .filter { $0.ownerName == Self.colorSamplerProcessName }
    let isLoupeOnScreen = colorSamplerWindowInfos.contains { windowInfo in
      // The loupe is at cursor level; the sampler's full-screen windows are above it.
      guard windowInfo.level == CGWindowLevelForKey(.cursorWindow) else {
        return false
      }

      let bounds = windowInfo.bounds
      let center = NSScreen.cocoaPoint(fromQuartz: CGPoint(x: bounds.midX, y: bounds.midY))

      // While hidden, the loupe is parked off-screen.
      return abs(center.x - mouseLocation.x) <= bounds.width && abs(center.y - mouseLocation.y) <= bounds.height
    }

    return isLoupeOnScreen ? Set(colorSamplerWindowInfos.map(\.id)) : nil
  }
}

struct CommandLineOptions: ParsableCommandLineOptions {
  static let usageDescription = """
    Usage:
      \(ProcessInfo.processInfo.processName) [options]

    Options:
      -f, --format <format>      Output format: 'hex' (default), 'rgb', or 'color' (CSS color(), preserves HDR)
      -c, --color-space <space>  Color space: 'srgb' (default) or 'native'
      -h, --help                 Show this help message
    """

  private(set) var format = RGBFormatStyle(representation: .hex)

  init(arguments: some Sequence<String>) throws(CommandLineOptionsError) {
    var arguments = arguments.makeIterator()

    while let argument = arguments.next() {
      switch argument.lowercased() {
      case "-f", "--format":
        switch arguments.next()?.lowercased() {
        case "hex": self.format.representation = .hex
        case "rgb": self.format.representation = .rgb
        case "color": self.format.representation = .color
        case .some(let value): throw .invalidUsage("Invalid format '\(value)'. Expected 'hex', 'rgb', or 'color'.")
        case .none: throw .invalidUsage("Missing value for '\(argument)'.")
        }

      case "-c", "--color-space":
        switch arguments.next()?.lowercased() {
        case "srgb": self.format.gamut = .sRGB
        case "native": self.format.gamut = .native
        case .some(let value): throw .invalidUsage("Invalid color space '\(value)'. Expected 'srgb' or 'native'.")
        case .none: throw .invalidUsage("Missing value for '\(argument)'.")
        }

      case "-h", "--help":
        throw .helpRequested

      default:
        throw .invalidUsage("Unknown argument: \(argument)")
      }
    }
  }
}

@main
enum SampleColor {
  static func main() {
    let options = CommandLineOptions.parseOrExit()

    let application = NSApplication.shared
    application.setActivationPolicy(.accessory)

    let liveColorPreview = ScreenCapturePermission.isGranted ? LiveColorPreview(format: options.format) : nil

    NSColorSampler().show { [format = options.format] color in
      let exitCode = output(color, format: format)

      Task { @MainActor in
        await liveColorPreview?.stop()
        exit(exitCode)
      }
    }

    do {
      try liveColorPreview?.start()
    } catch {
      Log.error("Live preview unavailable: \(error.localizedDescription)")
    }

    application.run()
  }

  private static func output(_ color: NSColor?, format: RGBFormatStyle) -> Int32 {
    guard let color else {
      return EXIT_SUCCESS
    }

    let result = color.formatted(format)

    guard !result.isEmpty else {
      Log.error("Sampled color has no RGB equivalent.")
      return EXIT_FAILURE
    }

    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(result, forType: .string)

    print(result)

    return EXIT_SUCCESS
  }
}
