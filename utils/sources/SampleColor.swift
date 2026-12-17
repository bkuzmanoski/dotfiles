// Shared: CommandLineOptions Comparable Duration FixedPointFormatStyle Log NSScreen Permission SkyLightFramework
// Shared: WindowInfo

import AppKit

private enum Configuration {
  static let labelForegroundColor: NSColor = .white
  static let labelBackgroundColor: NSColor = .systemRed
  static let labelMargin: CGFloat = 6.0
  static let labelCornerRadius: CGFloat = 4.0
  static let labelPadding: (horizontal: CGFloat, vertical: CGFloat) = (4.0, 2.0)
  static let labelOffset: CGFloat = 8.0
}

private extension NSColorSpace {
  static let extendedDisplayP3 =
    CGColorSpace(name: CGColorSpace.extendedDisplayP3).flatMap(NSColorSpace.init(cgColorSpace:)) ?? .displayP3
}

private extension NSColor {
  func formatted<S: FormatStyle>(_ style: S) -> S.FormatOutput where S.FormatInput == NSColor {
    return style.format(self)
  }
}

private extension NSFont {
  func widestString(in candidates: [String]) -> String? {
    let attributes: [NSAttributedString.Key: Any] = [.font: self]

    var widestString: String?
    var maximumWidth: CGFloat = -.infinity

    for candidate in candidates {
      let width = (candidate as NSString).size(withAttributes: attributes).width

      if width > maximumWidth {
        widestString = candidate
        maximumWidth = width
      }
    }

    return widestString
  }
}

private struct HexIntegerFormatStyle<Value: UnsignedInteger>: FormatStyle {
  typealias FormatInput = Value
  typealias FormatOutput = String

  var padToLength: Int
  var uppercase: Bool

  func format(_ value: Value) -> String {
    let string = String(value, radix: 16, uppercase: uppercase)
    return String(repeating: "0", count: max(0, padToLength - string.count)) + string
  }
}

private extension FormatStyle {
  static func hex<Value>(padTo length: Int = 2, uppercase: Bool = false) -> Self
  where Self == HexIntegerFormatStyle<Value> {
    return HexIntegerFormatStyle(padToLength: length, uppercase: uppercase)
  }
}

private struct RGBFormatStyle: FormatStyle {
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

  private static let decimalDigits = "0123456789".map(String.init)
  private static let hexDigits = "0123456789abcdef".map(String.init)
  private static let colorFractionLength = 4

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
      return assemble(
        red: red.formatted(.hex()),
        green: green.formatted(.hex()),
        blue: blue.formatted(.hex()),
        isWideGamut: isWideGamut
      )

    case .rgb:
      let (red, green, blue) = Self.bytes(of: color)
      return assemble(red: "\(red)", green: "\(green)", blue: "\(blue)", isWideGamut: isWideGamut)

    case .color:
      return assemble(
        red: Double(color.redComponent).formatted(.fixedPoint(fractionLength: Self.colorFractionLength)),
        green: Double(color.greenComponent).formatted(.fixedPoint(fractionLength: Self.colorFractionLength)),
        blue: Double(color.blueComponent).formatted(.fixedPoint(fractionLength: Self.colorFractionLength)),
        isWideGamut: isWideGamut
      )
    }
  }

  func widestOutput(choosingWidestOf widestString: ([String]) -> String) -> String {
    let channel: String

    switch representation {
    case .hex:
      let digit = widestString(Self.hexDigits)
      channel = String(repeating: digit, count: 2)

    case .rgb:
      let digit = widestString(Self.decimalDigits)
      channel = String(repeating: digit, count: 3)

    case .color:
      let digit = widestString(Self.decimalDigits)
      let integerPart = widestString(["-\(digit)", "\(digit)\(digit)"])
      let fractionPart = String(repeating: digit, count: Self.colorFractionLength)

      channel = "\(integerPart).\(fractionPart)"
    }

    return assemble(red: channel, green: channel, blue: channel, isWideGamut: gamut == .native)
  }

  private func assemble(red: String, green: String, blue: String, isWideGamut: Bool) -> String {
    switch representation {
    case .hex: "#\(red)\(green)\(blue)"
    case .rgb: "rgb(\(red), \(green), \(blue))"
    case .color: "color(\(isWideGamut ? "display-p3" : "srgb") \(red) \(green) \(blue))"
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

private enum PixelCapture {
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

private final class LabelView: NSView {
  private static let labelFont: NSFont = .systemFont(ofSize: NSFont.labelFontSize, weight: .regular)
  private static let textAttributes: [NSAttributedString.Key: Any] = [
    .font: labelFont,
    .foregroundColor: Configuration.labelForegroundColor
  ]

  private(set) var text = ""
  private(set) var labelSize: CGSize = .zero

  private var attributedString = NSAttributedString()

  static func pillInsetX(forLabelWidth labelWidth: CGFloat, inWidth containerWidth: CGFloat) -> CGFloat {
    return max(0, floor((containerWidth - labelWidth) / 2))
  }

  static func maximumLabelSize(for format: RGBFormatStyle) -> CGSize {
    return labelSize(for: format.widestOutput { labelFont.widestString(in: $0) ?? $0[0] })
  }

  func setText(_ text: String) {
    guard text != self.text else {
      return
    }

    let attributedString = NSAttributedString(string: text, attributes: Self.textAttributes)

    self.text = text
    self.attributedString = attributedString
    self.labelSize = text.isEmpty ? .zero : Self.labelSize(for: attributedString)
    self.needsDisplay = true
  }

  override func draw(_ dirtyRect: NSRect) {
    guard !text.isEmpty else {
      return
    }

    let pillRect = CGRect(
      x: Self.pillInsetX(forLabelWidth: labelSize.width, inWidth: bounds.width),
      y: 0,
      width: labelSize.width,
      height: labelSize.height
    )

    Configuration.labelBackgroundColor.setFill()
    NSBezierPath(
      roundedRect: pillRect,
      xRadius: Configuration.labelCornerRadius,
      yRadius: Configuration.labelCornerRadius
    ).fill()
    attributedString.draw(
      at: CGPoint(
        x: pillRect.minX + Configuration.labelPadding.horizontal,
        y: pillRect.minY + Configuration.labelPadding.vertical
      )
    )
  }

  private static func labelSize(for text: String) -> CGSize {
    return labelSize(for: NSAttributedString(string: text, attributes: textAttributes))
  }

  private static func labelSize(for attributedString: NSAttributedString) -> CGSize {
    let textSize = attributedString.size()
    return CGSize(
      width: ceil(textSize.width) + Configuration.labelPadding.horizontal * 2,
      height: ceil(textSize.height) + Configuration.labelPadding.vertical * 2
    )
  }
}

@MainActor
private final class LiveColorPreview {
  enum Error: Swift.Error, LocalizedError {
    case alreadyRunning

    var errorDescription: String? {
      switch self {
      case .alreadyRunning: "Live color preview is already running."
      }
    }
  }

  private enum PollSchedule: Equatable {
    case active(interval: Duration)
    case idle

    private static let maximumActiveInterval: Duration = .milliseconds(4)
    private static let activePollsPerFrame = 3
    private static let activeLeeway: Duration = .microseconds(500)
    private static let idleInterval: Duration = .milliseconds(16)
    private static let idleLeeway: Duration = .milliseconds(4)

    var interval: Duration {
      switch self {
      case .active(let interval): interval
      case .idle: Self.idleInterval
      }
    }

    var leeway: Duration {
      switch self {
      case .active: Self.activeLeeway
      case .idle: Self.idleLeeway
      }
    }

    var isActive: Bool {
      if case .active = self {
        return true
      }

      return false
    }

    static func active(for screen: NSScreen) -> Self {
      let fps = max(1, screen.maximumFramesPerSecond)
      let subFrameInterval = Duration.seconds(1.0 / Double(fps * activePollsPerFrame))

      return .active(interval: min(maximumActiveInterval, subFrameInterval))
    }

    func apply(to timer: any DispatchSourceTimer, fireImmediately: Bool = false) {
      let repeating = interval.dispatchTimeInterval
      let deadline: DispatchTime = fireImmediately ? .now() : .now() + repeating
      timer.schedule(deadline: deadline, repeating: repeating, leeway: leeway.dispatchTimeInterval)
    }
  }

  private struct Loupe {
    let center: CGPoint
    let screen: NSScreen
  }

  @MainActor
  private final class Session {
    let captureConnection: SkyLightFramework.Connection
    var pollSchedule: PollSchedule = .idle
    var lastDisplayID: CGDirectDisplayID?
    var loupeWindowID: CGWindowID?
    var excludedWindowIDs: Set<CGWindowID>?
    var lastMouseLocation: CGPoint?
    var lastLoupeCenter: CGPoint?
    var lastLabelSize: CGSize = .zero
    var lastMoveTime: ContinuousClock.Instant?
    var lastCapture: (location: PixelCapture.Location, time: ContinuousClock.Instant)?

    private static let minimumCaptureInterval: Duration = .milliseconds(25)
    private static let idleCaptureInterval: Duration = .milliseconds(100)

    private let pollTimer: any DispatchSourceTimer
    private let screenParametersObservationTask: Task<Void, Never>
    private let activity: any NSObjectProtocol

    init(
      pollTimer: any DispatchSourceTimer,
      captureConnection: SkyLightFramework.Connection,
      screenParametersObservationTask: Task<Void, Never>,
      activity: any NSObjectProtocol
    ) {
      self.pollTimer = pollTimer
      self.captureConnection = captureConnection
      self.screenParametersObservationTask = screenParametersObservationTask
      self.activity = activity
    }

    isolated deinit {
      pollTimer.cancel()
      screenParametersObservationTask.cancel()
      ProcessInfo.processInfo.endActivity(activity)
    }

    func updatePollSchedule(_ desiredSchedule: PollSchedule) {
      guard desiredSchedule != pollSchedule else {
        return
      }

      desiredSchedule.apply(to: pollTimer)

      self.pollSchedule = desiredSchedule
    }

    func needsCapture(at location: PixelCapture.Location, now: ContinuousClock.Instant) -> Bool {
      guard let lastCapture else {
        return true
      }

      // Moving within the same pixel doesn't need a new capture until the idle interval picks up content changes.
      if lastCapture.location == location {
        return now - lastCapture.time >= Self.idleCaptureInterval
      }

      return now - lastCapture.time >= Self.minimumCaptureInterval
    }
  }

  private static let colorSamplerProcessName = "ColorSampler"
  private static let colorSamplerLoupeRadius: CGFloat = 60.5
  private static let idleThreshold: Duration = .milliseconds(100)
  private static let captureSettleDuration: Duration = .milliseconds(100)

  private let format: RGBFormatStyle
  private let window: NSWindow
  private let labelView = LabelView()
  private var skyLightFramework: SkyLightFramework?
  private var session: Session?
  private var hasUnsyncedAppKitFrame = false
  private var captureTask: Task<Void, Never>?
  private var lastCaptureEndTime: ContinuousClock.Instant?

  init(format: RGBFormatStyle) {
    let window = NSWindow(
      contentRect: CGRect(origin: .zero, size: LabelView.maximumLabelSize(for: format)),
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

    // Poll on an adaptive timer. NSColorSampler renders its loupe asynchronously behind NSEvent.mouseLocation, so we
    // track the loupe window's live bounds directly via SLSGetWindowBounds and mirror its moves with SLSMoveWindow.
    let pollTimer = DispatchSource.makeTimerSource(queue: .main)

    pollTimer.setEventHandler { [weak self] in
      self?.pollTimerDidFire()
    }

    PollSchedule.idle.apply(to: pollTimer, fireImmediately: true)

    let screenParametersObservationTask = Task { [weak self] in
      for await _ in NotificationCenter.default.notifications(
        named: NSApplication.didChangeScreenParametersNotification
      ) {
        guard let self else {
          break
        }

        // Route the next move through AppKit to refresh the window's screen and backing scale factor.
        self.session?.lastDisplayID = nil
      }
    }

    // Prevent App Nap, timer coalescing, and background QoS throttling while NSColorSampler holds foreground focus.
    let activity = ProcessInfo.processInfo.beginActivity(
      options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
      reason: "Track NSColorSampler loupe"
    )

    self.session = Session(
      pollTimer: pollTimer,
      captureConnection: captureConnection,
      screenParametersObservationTask: screenParametersObservationTask,
      activity: activity
    )

    pollTimer.resume()
  }

  func stop() async {
    endSession()

    // Exiting while a capture is in progress, or immediately after one, causes macOS to show an erroneous prompt asking
    // to let the responsible app "bypass the system private window picker".
    await captureTask?.value

    if let lastCaptureEndTime {
      try? await Task.sleep(until: lastCaptureEndTime + Self.captureSettleDuration)
    }
  }

  private func endSession() {
    window.orderOut(nil)
    self.session = nil
  }

  private func pollTimerDidFire() {
    guard session != nil else {
      return
    }

    let now = ContinuousClock.now
    let mouseLocation = NSEvent.mouseLocation

    if session?.excludedWindowIDs == nil {
      // NSColorSampler sometimes keeps its loupe hidden until the pointer moves.
      guard let colorSamplerWindows = Self.colorSamplerWindows(withLoupeNear: mouseLocation) else {
        return
      }

      self.session?.loupeWindowID = colorSamplerWindows.loupeWindowID
      self.session?.excludedWindowIDs = colorSamplerWindows.windowIDs.union([CGWindowID(window.windowNumber)])
    }

    guard let loupe = currentLoupe() else {
      handleMissingLoupe()
      return
    }

    handlePointer(at: mouseLocation, loupe: loupe, now: now)
  }

  private func handleMissingLoupe() {
    self.session?.loupeWindowID = nil
    self.session?.excludedWindowIDs = nil
    self.session?.lastLoupeCenter = nil
    self.session?.lastCapture = nil

    labelView.setText("")
    window.alphaValue = 0

    updatePollSchedule(.idle)
  }

  private func handlePointer(at mouseLocation: CGPoint, loupe: Loupe, now: ContinuousClock.Instant) {
    guard let currentSession = session else {
      return
    }

    let didPointerMove = mouseLocation != currentSession.lastMouseLocation
    let didLoupeMove = loupe.center != currentSession.lastLoupeCenter
    let didResizeLabel = labelView.labelSize != .zero && labelView.labelSize != currentSession.lastLabelSize
    let needsDisplayResync = currentSession.lastDisplayID == nil && labelView.labelSize != .zero
    let shouldSyncAppKitFrame: Bool

    if didPointerMove || didLoupeMove {
      self.session?.lastMoveTime = now

      updatePollSchedule(.active(for: loupe.screen))

      shouldSyncAppKitFrame = false

    } else if let lastMoveTime = currentSession.lastMoveTime, now - lastMoveTime >= Self.idleThreshold {
      updatePollSchedule(.idle)
      shouldSyncAppKitFrame = hasUnsyncedAppKitFrame

    } else {
      if currentSession.pollSchedule.isActive {
        // Keep the active cadence matched if the loupe crossed onto a display with a different refresh rate.
        updatePollSchedule(.active(for: loupe.screen))
      }

      shouldSyncAppKitFrame = false
    }

    if didPointerMove {
      self.session?.lastMouseLocation = mouseLocation
    }

    if shouldSyncAppKitFrame || didLoupeMove || didResizeLabel || needsDisplayResync {
      repositionLabel(for: loupe, syncingAppKitFrame: shouldSyncAppKitFrame)
    }

    let captureScreen = NSScreen.screen(containing: mouseLocation) ?? loupe.screen

    captureIfNeeded(at: mouseLocation, on: captureScreen, now: now)
  }

  private func updatePollSchedule(_ desiredSchedule: PollSchedule) {
    session?.updatePollSchedule(desiredSchedule)
  }

  private func repositionLabel(for loupe: Loupe, syncingAppKitFrame: Bool = false) {
    self.session?.lastLoupeCenter = loupe.center
    self.session?.lastLabelSize = labelView.labelSize

    positionWindow(at: loupe.center, on: loupe.screen, syncingAppKitFrame: syncingAppKitFrame)
  }

  private func positionWindow(at loupeCenter: CGPoint, on screen: NSScreen, syncingAppKitFrame: Bool = false) {
    let labelSize = labelView.labelSize

    guard labelSize != .zero else {
      return
    }

    let screenFrame = screen.frame
    let offset = Self.colorSamplerLoupeRadius + Configuration.labelOffset

    var originY = loupeCenter.y - offset - labelSize.height

    if originY < screenFrame.minY + Configuration.labelMargin {
      originY = loupeCenter.y + offset
    }

    let pillOriginX = (loupeCenter.x - labelSize.width / 2).clamped(
      to: (screenFrame.minX + Configuration.labelMargin)...max(
        screenFrame.minX + Configuration.labelMargin,
        screenFrame.maxX - labelSize.width - Configuration.labelMargin
      )
    )
    let targetSize = CGSize(
      width: max(window.frame.width, labelSize.width),
      height: max(window.frame.height, labelSize.height)
    )
    let pillInsetX = LabelView.pillInsetX(forLabelWidth: labelSize.width, inWidth: targetSize.width)
    let targetOrigin = CGPoint(x: round(pillOriginX) - pillInsetX, y: round(originY))
    let quartzOrigin = NSScreen.quartzPoint(
      fromCocoa: CGPoint(x: targetOrigin.x, y: targetOrigin.y + targetSize.height)
    )

    let displayID = screen.cgDirectDisplayID
    let displayChanged = displayID != nil && displayID != session?.lastDisplayID
    let needsResize = targetSize != window.frame.size

    self.session?.lastDisplayID = displayID

    // Use the window server for same-screen tracking; use AppKit on reveal, resize, idle resync, or display changes
    // to keep the window's screen, backing scale factor, and cached frame current.
    if !syncingAppKitFrame,
      !displayChanged,
      !needsResize,
      skyLightFramework?.moveWindow(CGWindowID(window.windowNumber), to: quartzOrigin) == .success
    {
      self.hasUnsyncedAppKitFrame = true
      return
    }

    let cachedOriginMatches = window.frame.origin == targetOrigin

    window.setFrame(CGRect(origin: targetOrigin, size: targetSize), display: false)

    // If AppKit's cached origin already matched `targetOrigin`, AppKit may have skipped updating the server-side
    // position after prior `SLSMoveWindow` calls.
    if hasUnsyncedAppKitFrame, cachedOriginMatches {
      skyLightFramework?.moveWindow(CGWindowID(window.windowNumber), to: quartzOrigin)
    }

    self.hasUnsyncedAppKitFrame = false
  }

  private func captureIfNeeded(at mouseLocation: CGPoint, on screen: NSScreen, now: ContinuousClock.Instant) {
    guard
      let skyLightFramework,
      let currentSession = session,
      let excludedWindowIDs = currentSession.excludedWindowIDs,
      captureTask == nil,
      let location = PixelCapture.Location(pointerLocation: mouseLocation, on: screen),
      currentSession.needsCapture(at: location, now: now)
    else {
      return
    }

    self.session?.lastCapture = (location, now)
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

        let alphaValue: CGFloat = labelView.text.isEmpty ? 0 : 1

        if window.alphaValue != alphaValue {
          if alphaValue > 0 {
            guard let loupe = currentLoupe() else {
              handleMissingLoupe()
              return
            }

            repositionLabel(for: loupe, syncingAppKitFrame: true)
          }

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

  private func currentLoupe() -> Loupe? {
    guard
      let loupeWindowID = session?.loupeWindowID,
      let bounds = skyLightFramework?.windowBounds(for: loupeWindowID)
    else {
      return nil
    }

    let center = NSScreen.cocoaPoint(fromQuartz: CGPoint(x: bounds.midX, y: bounds.midY))

    // Ignore off-screen coordinates if ColorSampler parks its loupe while hiding.
    guard let screen = NSScreen.screen(containing: center) else {
      return nil
    }

    return Loupe(center: center, screen: screen)
  }

  private static func colorSamplerWindows(
    withLoupeNear mouseLocation: CGPoint
  ) -> (loupeWindowID: CGWindowID, windowIDs: Set<CGWindowID>)? {
    let colorSamplerWindowInfos = (WindowInfo.list(options: [.optionOnScreenOnly, .excludeDesktopElements]) ?? [])
      .filter { $0.ownerName == Self.colorSamplerProcessName }
    let loupeWindow =
      colorSamplerWindowInfos
      .compactMap { windowInfo -> (id: CGWindowID, distanceSquared: CGFloat)? in
        // The loupe is at cursor level; the sampler's full-screen windows are above it.
        guard windowInfo.level == CGWindowLevelForKey(.cursorWindow) else {
          return nil
        }

        let bounds = windowInfo.bounds
        let center = NSScreen.cocoaPoint(fromQuartz: CGPoint(x: bounds.midX, y: bounds.midY))

        // While hidden, the loupe is parked off-screen.
        guard NSScreen.screen(containing: center) != nil else {
          return nil
        }

        let deltaX = center.x - mouseLocation.x
        let deltaY = center.y - mouseLocation.y

        return (windowInfo.id, deltaX * deltaX + deltaY * deltaY)
      }
      .min { $0.distanceSquared < $1.distanceSquared }

    guard let loupeWindow else {
      return nil
    }

    return (loupeWindow.id, Set(colorSamplerWindowInfos.map(\.id)))
  }
}

private struct CommandLineOptions: ParsableCommandLineOptions {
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

    let liveColorPreview =
      Permission.screenAndSystemAudioRecording.isGranted ? LiveColorPreview(format: options.format) : nil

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
