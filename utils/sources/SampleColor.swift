// Shared: CGPoint CommandLineOptions Comparable Duration FormatStyle Log NotificationCenter NSAttributedString NSScreen
// Shared: Permission SkyLightFramework WindowInfo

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
        red: red.formatted(.hex(padTo: 2)),
        green: green.formatted(.hex(padTo: 2)),
        blue: blue.formatted(.hex(padTo: 2)),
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
    // Display-local Quartz coordinates (top-left origin).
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

    let hasDrawnPixel = rgba.withUnsafeMutableBytes { buffer in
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

    guard hasDrawnPixel else {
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

  static func labelInsetX(forLabelWidth labelWidth: CGFloat, inContainerWidth containerWidth: CGFloat) -> CGFloat {
    return max(0, floor((containerWidth - labelWidth) / 2))
  }

  static func maximumLabelSize(for format: RGBFormatStyle) -> CGSize {
    let widestText = format.widestOutput { labelFont.widestString(in: $0) ?? $0[0] }
    return NSAttributedString(string: widestText, attributes: textAttributes).size(
      withPadding: Configuration.labelPadding
    )
  }

  func setText(_ text: String) {
    guard text != self.text else {
      return
    }

    let attributedString = NSAttributedString(string: text, attributes: Self.textAttributes)

    self.text = text
    self.attributedString = attributedString
    self.labelSize = text.isEmpty ? .zero : attributedString.size(withPadding: Configuration.labelPadding)
    self.needsDisplay = true
  }

  override func draw(_ dirtyRect: NSRect) {
    guard !text.isEmpty else {
      return
    }

    let labelRect = CGRect(
      x: Self.labelInsetX(forLabelWidth: labelSize.width, inContainerWidth: bounds.width),
      y: 0,
      width: labelSize.width,
      height: labelSize.height
    )

    attributedString.drawPill(
      in: labelRect,
      backgroundColor: Configuration.labelBackgroundColor,
      cornerRadius: Configuration.labelCornerRadius,
      padding: Configuration.labelPadding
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

    static func active(for screen: NSScreen) -> Self {
      let framesPerSecond = max(1, screen.maximumFramesPerSecond)
      let subFrameInterval = Duration.seconds(1.0 / Double(framesPerSecond * activePollsPerFrame))

      return .active(interval: min(maximumActiveInterval, subFrameInterval))
    }

    func apply(to timer: any DispatchSourceTimer, shouldFireImmediately: Bool = false) {
      let repeating = interval.dispatchTimeInterval
      let deadline: DispatchTime = shouldFireImmediately ? .now() : .now() + repeating
      timer.schedule(deadline: deadline, repeating: repeating, leeway: leeway.dispatchTimeInterval)
    }
  }

  private struct Loupe {
    let center: CGPoint
    let screen: NSScreen
  }

  private struct PointerState {
    var lastDisplayID: CGDirectDisplayID?
    var lastLoupeCenter: CGPoint?
    var lastLabelSize: CGSize = .zero

    private static let idleThreshold: Duration = .milliseconds(100)
    private static let minimumCaptureInterval: Duration = .milliseconds(25)
    private static let idleCaptureInterval: Duration = .milliseconds(100)

    private var lastPointerLocation: CGPoint?
    private var lastMoveTime: ContinuousClock.Instant?
    private var lastCapture: (location: PixelCapture.Location, time: ContinuousClock.Instant)?

    mutating func update(
      pointerLocation: CGPoint,
      loupeCenter: CGPoint,
      labelSize: CGSize,
      hasUnsyncedAppKitFrame: Bool,
      now: ContinuousClock.Instant
    ) -> (shouldPollActively: Bool, shouldRepositionPreviewWindow: Bool, shouldSyncAppKitFrame: Bool) {
      let hasLoupeMoved = loupeCenter != lastLoupeCenter

      if pointerLocation != lastPointerLocation || hasLoupeMoved {
        self.lastPointerLocation = pointerLocation
        self.lastMoveTime = now
      }

      let shouldPollActively = lastMoveTime.map { now - $0 < Self.idleThreshold } ?? false
      let shouldSyncAppKitFrame = !shouldPollActively && hasUnsyncedAppKitFrame
      let hasLabelSizeChanged = labelSize != .zero && labelSize != lastLabelSize
      let shouldResyncDisplay = lastDisplayID == nil && labelSize != .zero
      let shouldRepositionPreviewWindow =
        shouldSyncAppKitFrame || hasLoupeMoved || hasLabelSizeChanged || shouldResyncDisplay

      return (shouldPollActively, shouldRepositionPreviewWindow, shouldSyncAppKitFrame)
    }

    mutating func beginCaptureIfNeeded(at location: PixelCapture.Location, now: ContinuousClock.Instant) -> Bool {
      if let lastCapture {
        // Moving within the same pixel doesn't need a new capture until the idle interval picks up content changes.
        let interval = lastCapture.location == location ? Self.idleCaptureInterval : Self.minimumCaptureInterval

        guard now - lastCapture.time >= interval else {
          return false
        }
      }

      self.lastCapture = (location, now)
      return true
    }

    mutating func resetLoupe() {
      self.lastLoupeCenter = nil
      self.lastCapture = nil
    }
  }

  private struct Session: ~Copyable {
    let captureConnection: SkyLightFramework.Connection
    var pointerState = PointerState()
    var loupeWindowID: CGWindowID?
    var excludedWindowIDs: Set<CGWindowID>?

    private let pollTimer: any DispatchSourceTimer
    private let screenParametersObservationTask: Task<Void, Never>
    private let activity: any NSObjectProtocol
    private var pollSchedule: PollSchedule = .idle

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

    deinit {
      pollTimer.cancel()
      screenParametersObservationTask.cancel()
      ProcessInfo.processInfo.endActivity(activity)
    }

    mutating func updatePollSchedule(_ desiredSchedule: PollSchedule) {
      guard desiredSchedule != pollSchedule else {
        return
      }

      desiredSchedule.apply(to: pollTimer)

      self.pollSchedule = desiredSchedule
    }
  }

  private static let colorSamplerProcessName = "ColorSampler"
  private static let colorSamplerLoupeRadius: CGFloat = 60.5
  private static let captureSettleDuration: Duration = .milliseconds(100)

  private let format: RGBFormatStyle
  private let previewWindow: NSWindow
  private let labelView = LabelView()
  private var skyLightFramework: SkyLightFramework?
  private var session: Session?
  private var hasUnsyncedAppKitFrame = false
  private var captureTask: Task<Void, Never>?
  private var lastCaptureEndTime: ContinuousClock.Instant?

  init(format: RGBFormatStyle) {
    let previewWindow = NSWindow(
      contentRect: CGRect(origin: .zero, size: LabelView.maximumLabelSize(for: format)),
      styleMask: .borderless,
      backing: .buffered,
      defer: false
    )
    previewWindow.collectionBehavior = [.ignoresCycle, .stationary, .canJoinAllSpaces, .fullScreenAuxiliary]
    previewWindow.level = .screenSaver
    previewWindow.isOpaque = false
    previewWindow.backgroundColor = .clear
    previewWindow.hasShadow = false
    previewWindow.ignoresMouseEvents = true
    previewWindow.alphaValue = 0
    previewWindow.contentView = labelView

    self.format = format
    self.previewWindow = previewWindow
  }

  func start() throws {
    guard session == nil else {
      throw Error.alreadyRunning
    }

    let skyLightFramework = try self.skyLightFramework ?? SkyLightFramework()

    self.skyLightFramework = skyLightFramework

    let captureConnection = try skyLightFramework.makeConnection()

    labelView.setText("")
    previewWindow.alphaValue = 0
    previewWindow.orderFrontRegardless()

    // Poll on an adaptive timer. NSColorSampler renders its loupe asynchronously behind NSEvent.mouseLocation, so we
    // track the loupe window's live bounds directly via SLSGetWindowBounds and mirror its moves with SLSMoveWindow.
    let pollTimer = DispatchSource.makeTimerSource(queue: .main)

    pollTimer.setEventHandler { [weak self] in
      self?.pollTimerDidFire()
    }

    PollSchedule.idle.apply(to: pollTimer, shouldFireImmediately: true)

    let screenParametersObservationTask = NotificationCenter.default.observe(
      NSApplication.didChangeScreenParametersNotification,
      for: self
    ) { liveColorPreview in
      // Route the next move through AppKit to refresh the window's screen and backing scale factor.
      liveColorPreview.session?.pointerState.lastDisplayID = nil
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
    previewWindow.orderOut(nil)
    self.session = nil
  }

  private func pollTimerDidFire() {
    guard session != nil else {
      return
    }

    let now = ContinuousClock.now
    let pointerLocation = NSEvent.mouseLocation

    if session?.excludedWindowIDs == nil {
      // NSColorSampler sometimes keeps its loupe hidden until the pointer moves.
      guard let colorSamplerWindows = Self.colorSamplerWindows(withLoupeNear: pointerLocation) else {
        return
      }

      self.session?.loupeWindowID = colorSamplerWindows.loupeWindowID
      self.session?.excludedWindowIDs = colorSamplerWindows.windowIDs.union([CGWindowID(previewWindow.windowNumber)])
    }

    guard let loupe = currentLoupe() else {
      handleMissingLoupe()
      return
    }

    handlePointer(at: pointerLocation, loupe: loupe, now: now)
  }

  private func handleMissingLoupe() {
    self.session?.loupeWindowID = nil
    self.session?.excludedWindowIDs = nil
    self.session?.pointerState.resetLoupe()

    labelView.setText("")
    previewWindow.alphaValue = 0

    self.session?.updatePollSchedule(.idle)
  }

  private func handlePointer(at pointerLocation: CGPoint, loupe: Loupe, now: ContinuousClock.Instant) {
    guard
      let update = session?.pointerState.update(
        pointerLocation: pointerLocation,
        loupeCenter: loupe.center,
        labelSize: labelView.labelSize,
        hasUnsyncedAppKitFrame: hasUnsyncedAppKitFrame,
        now: now
      )
    else {
      return
    }

    // Recompute `.active(for:)` while active so the cadence updates if the loupe crosses onto a display with a
    // different refresh rate.
    self.session?.updatePollSchedule(update.shouldPollActively ? .active(for: loupe.screen) : .idle)

    if update.shouldRepositionPreviewWindow {
      repositionPreviewWindow(for: loupe, shouldSyncAppKitFrame: update.shouldSyncAppKitFrame)
    }

    let captureScreen = NSScreen.screen(containing: pointerLocation) ?? loupe.screen

    captureIfNeeded(at: pointerLocation, on: captureScreen, now: now)
  }

  private func repositionPreviewWindow(for loupe: Loupe, shouldSyncAppKitFrame: Bool = false) {
    self.session?.pointerState.lastLoupeCenter = loupe.center
    self.session?.pointerState.lastLabelSize = labelView.labelSize

    positionPreviewWindow(at: loupe.center, on: loupe.screen, shouldSyncAppKitFrame: shouldSyncAppKitFrame)
  }

  private func positionPreviewWindow(
    at loupeCenter: CGPoint,
    on screen: NSScreen,
    shouldSyncAppKitFrame: Bool = false
  ) {
    let labelSize = labelView.labelSize

    guard labelSize != .zero else {
      return
    }

    let screenFrame = screen.frame
    let offset = Self.colorSamplerLoupeRadius + Configuration.labelOffset

    var labelOriginY = loupeCenter.y - offset - labelSize.height

    if labelOriginY < screenFrame.minY + Configuration.labelMargin {
      labelOriginY = loupeCenter.y + offset
    }

    let labelOriginX = (loupeCenter.x - labelSize.width / 2).clamped(
      to: (screenFrame.minX + Configuration.labelMargin)...max(
        screenFrame.minX + Configuration.labelMargin,
        screenFrame.maxX - labelSize.width - Configuration.labelMargin
      )
    )
    let targetSize = CGSize(
      width: max(previewWindow.frame.width, labelSize.width),
      height: max(previewWindow.frame.height, labelSize.height)
    )
    let labelInsetX = LabelView.labelInsetX(forLabelWidth: labelSize.width, inContainerWidth: targetSize.width)
    let targetOrigin = CGPoint(x: round(labelOriginX) - labelInsetX, y: round(labelOriginY))
    let quartzOrigin = NSScreen.quartzPoint(fromCocoa: targetOrigin.offsetBy(dy: targetSize.height))

    let displayID = screen.cgDirectDisplayID
    let hasDisplayChanged = displayID != nil && displayID != session?.pointerState.lastDisplayID
    let shouldResizePreviewWindow = targetSize != previewWindow.frame.size

    self.session?.pointerState.lastDisplayID = displayID

    // Use the window server for same-display tracking; use AppKit on reveal, resize, idle resync, or display changes
    // to keep the window's screen, backing scale factor, and cached frame current.
    if !shouldSyncAppKitFrame,
      !hasDisplayChanged,
      !shouldResizePreviewWindow,
      skyLightFramework?.moveWindow(CGWindowID(previewWindow.windowNumber), to: quartzOrigin) == .success
    {
      self.hasUnsyncedAppKitFrame = true
      return
    }

    let hasMatchingCachedOrigin = previewWindow.frame.origin == targetOrigin

    previewWindow.setFrame(CGRect(origin: targetOrigin, size: targetSize), display: false)

    // If AppKit's cached origin already matched `targetOrigin`, AppKit may have skipped updating the server-side
    // position after prior `SLSMoveWindow` calls.
    if hasUnsyncedAppKitFrame, hasMatchingCachedOrigin {
      skyLightFramework?.moveWindow(CGWindowID(previewWindow.windowNumber), to: quartzOrigin)
    }

    self.hasUnsyncedAppKitFrame = false
  }

  private func captureIfNeeded(at pointerLocation: CGPoint, on screen: NSScreen, now: ContinuousClock.Instant) {
    guard
      let skyLightFramework,
      let excludedWindowIDs = session?.excludedWindowIDs,
      let captureConnection = session?.captureConnection,
      captureTask == nil,
      let pixelLocation = PixelCapture.Location(pointerLocation: pointerLocation, on: screen)
    else {
      return
    }

    guard session?.pointerState.beginCaptureIfNeeded(at: pixelLocation, now: now) == true else {
      return
    }

    self.captureTask = Task { [weak self] in
      let captureResult = await Result {
        try await PixelCapture.color(
          at: pixelLocation,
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

      switch captureResult {
      case .success(let color):
        labelView.setText(color.formatted(format))

        let alphaValue: CGFloat = labelView.text.isEmpty ? 0 : 1

        if previewWindow.alphaValue != alphaValue {
          if alphaValue > 0 {
            guard let loupe = currentLoupe() else {
              handleMissingLoupe()
              return
            }

            repositionPreviewWindow(for: loupe, shouldSyncAppKitFrame: true)
          }

          previewWindow.alphaValue = alphaValue
        }

      case .failure(PixelCapture.Error.invalidPixel), .failure(PixelCapture.Error.pixelFullyTransparent):
        break

      case .failure(let error):
        Log.error("Live color preview unavailable: \(error.localizedDescription)")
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
    withLoupeNear pointerLocation: CGPoint
  ) -> (loupeWindowID: CGWindowID, windowIDs: Set<CGWindowID>)? {
    let colorSamplerWindowInfos = (WindowInfo.list(options: [.optionOnScreenOnly, .excludeDesktopElements]) ?? [])
      .filter { $0.ownerName == Self.colorSamplerProcessName }
    let loupeWindow =
      colorSamplerWindowInfos
      .compactMap { windowInfo -> (windowID: CGWindowID, squaredDistance: CGFloat)? in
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

        return (windowInfo.id, center.squaredDistance(to: pointerLocation))
      }
      .min { $0.squaredDistance < $1.squaredDistance }

    guard let loupeWindow else {
      return nil
    }

    return (loupeWindow.windowID, Set(colorSamplerWindowInfos.map(\.id)))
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
      Log.error("Live color preview unavailable: \(error.localizedDescription)")
    }

    application.run()
  }

  private static func output(_ color: NSColor?, format: RGBFormatStyle) -> Int32 {
    guard let color else {
      return EXIT_SUCCESS
    }

    let formattedColor = color.formatted(format)

    guard !formattedColor.isEmpty else {
      Log.error("Sampled color has no RGB equivalent.")
      return EXIT_FAILURE
    }

    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(formattedColor, forType: .string)

    print(formattedColor)

    return EXIT_SUCCESS
  }
}
