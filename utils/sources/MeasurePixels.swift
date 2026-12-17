// Shared: CGPoint CommandLineOptions Comparable DisplaySpaces EventTap Log NSAttributedString NSScreen Permission
// Shared: SingleInstanceLock SkyLightFramework

import ScreenCaptureKit
import System

private enum Configuration {
  static let subsystem = "industries.britown.MeasurePixels"
  static let singleModeScreenOverlayColor: NSColor = .black.withAlphaComponent(0.1)
  static let measurementLineColor: NSColor = .systemRed
  static let measurementAreaColor: NSColor = .systemRed.withAlphaComponent(0.15)
  static let spanMeasurementLineEndCapLength: CGFloat? = 3.0
  static let labelForegroundColor: NSColor = .white
  static let labelBackgroundColor: NSColor = .systemRed
  static let labelMargin: CGFloat = 6.0
  static let labelCornerRadius: CGFloat = 4.0
  static let labelPadding: (horizontal: CGFloat, vertical: CGFloat) = (4.0, 2.0)
  static let spanMeasurementRGBDifferenceThreshold = 20
}

private extension NSCursor {
  @MainActor static let screenshotSelection: NSCursor? = named("screenshotselection")

  static func named(_ name: String) -> NSCursor? {
    let cursorDirectory = URL(
      filePath:
        "/System/Library/Frameworks/ApplicationServices.framework/Versions/A/Frameworks/HIServices.framework/Versions/A/Resources/cursors/\(name)"
    )
    let imageURL = cursorDirectory.appending(path: "cursor.pdf")
    let plistURL = cursorDirectory.appending(path: "info.plist")

    guard
      let image = NSImage(contentsOf: imageURL),
      let plist = NSDictionary(contentsOf: plistURL),
      let hotSpotX = plist["hotx"] as? Double,
      let hotSpotY = plist["hoty"] as? Double
    else {
      return nil
    }

    return NSCursor(image: image, hotSpot: NSPoint(x: hotSpotX, y: hotSpotY))
  }
}

private extension CGContext {
  func withBlendMode(_ blendMode: CGBlendMode, _ body: () -> Void) {
    saveGState()
    setBlendMode(blendMode)
    body()
    restoreGState()
  }
}

private extension CGFloat {
  var compactString: String { Double(self).formatted(.number.precision(.fractionLength(0...2)).grouping(.never)) }
}

private enum HorizontalDirection {
  case leading
  case trailing
}

private enum VerticalDirection {
  case upward
  case downward
}

private enum Axis {
  case horizontal
  case vertical
}

private enum Measurement: Equatable {
  case region(RegionMeasurement)
  case span(SpanMeasurement)

  var formattedString: String {
    switch self {
    case .region(let measurement): measurement.formattedString
    case .span(let measurement): measurement.formattedString
    }
  }

  func offsetBy(dx: CGFloat = 0, dy: CGFloat = 0) -> Measurement {
    switch self {
    case .region(let measurement): return .region(measurement.offsetBy(dx: dx, dy: dy))
    case .span(let measurement): return .span(measurement.offsetBy(dx: dx, dy: dy))
    }
  }
}

private struct RegionMeasurement: Equatable {
  let startLocation: CGPoint
  let endLocation: CGPoint

  var horizontalDirection: HorizontalDirection { endLocation.x >= startLocation.x ? .trailing : .leading }
  var verticalDirection: VerticalDirection { endLocation.y < startLocation.y ? .downward : .upward }

  var rect: CGRect {
    CGRect(
      x: startLocation.x,
      y: startLocation.y,
      width: endLocation.x - startLocation.x,
      height: endLocation.y - startLocation.y
    ).integral
  }

  // `rect` rounds outward to integral points, so a click without dragging at a fractional coordinate yields 1 × 1
  // rather than 0 × 0.
  var isSinglePoint: Bool { rect.width <= 1 && rect.height <= 1 }
  var formattedString: String { "\(rect.width.compactString) × \(rect.height.compactString)" }

  func extended(to endLocation: CGPoint) -> RegionMeasurement {
    return RegionMeasurement(startLocation: self.startLocation, endLocation: endLocation)
  }

  func offsetBy(dx: CGFloat = 0, dy: CGFloat = 0) -> RegionMeasurement {
    return RegionMeasurement(
      startLocation: startLocation.offsetBy(dx: dx, dy: dy),
      endLocation: endLocation.offsetBy(dx: dx, dy: dy)
    )
  }
}

private struct SpanMeasurement: Equatable {
  let axis: Axis
  let startLocation: CGPoint
  let length: CGFloat

  var endLocation: CGPoint {
    switch axis {
    case .horizontal: CGPoint(x: startLocation.x + length, y: startLocation.y)
    case .vertical: CGPoint(x: startLocation.x, y: startLocation.y + length)
    }
  }

  var formattedString: String { "\(length.compactString)" }

  func offsetBy(dx: CGFloat = 0, dy: CGFloat = 0) -> SpanMeasurement {
    return SpanMeasurement(axis: axis, startLocation: startLocation.offsetBy(dx: dx, dy: dy), length: length)
  }
}

private typealias BGRAPixel = UInt32

private extension BGRAPixel {
  var blueComponent: UInt8 { UInt8(self & 0xff) }
  var greenComponent: UInt8 { UInt8((self >> 8) & 0xff) }
  var redComponent: UInt8 { UInt8((self >> 16) & 0xff) }
  var alphaComponent: UInt8 { UInt8((self >> 24) & 0xff) }
}

private struct ScreenCapture {
  enum Error: Swift.Error, LocalizedError {
    case unsupportedPixelFormat(
      byteOrder: CGImageByteOrderInfo,
      alphaInfo: CGImageAlphaInfo,
      bitsPerPixel: Int,
      bitsPerComponent: Int
    )
    case missingPixelData

    var errorDescription: String? {
      switch self {
      case .unsupportedPixelFormat(let byteOrder, let alphaInfo, let bitsPerPixel, let bitsPerComponent):
        "Unsupported pixel format: \(byteOrder), \(alphaInfo), \(bitsPerPixel) bits per pixel, \(bitsPerComponent) bits per component."

      case .missingPixelData:
        "Captured image is missing pixel data."
      }
    }
  }

  let width: Int
  let height: Int
  let scaleFactor: CGFloat
  let pixelsPerRow: Int

  private let pixelData: CFData
  private let pixelDataPointer: UnsafePointer<UInt8>

  init(image: CGImage, scaleFactor: CGFloat) throws {
    guard
      image.byteOrderInfo == .order32Little,
      image.alphaInfo == .premultipliedFirst,
      image.bitsPerPixel == 32,
      image.bitsPerComponent == 8
    else {
      throw Error.unsupportedPixelFormat(
        byteOrder: image.byteOrderInfo,
        alphaInfo: image.alphaInfo,
        bitsPerPixel: image.bitsPerPixel,
        bitsPerComponent: image.bitsPerComponent
      )
    }

    guard
      let pixelData = image.dataProvider?.data,
      let pixelDataPointer = CFDataGetBytePtr(pixelData)
    else {
      throw Error.missingPixelData
    }

    self.width = image.width
    self.height = image.height
    self.scaleFactor = scaleFactor
    self.pixelsPerRow = image.bytesPerRow / (image.bitsPerPixel / 8)
    self.pixelData = pixelData
    self.pixelDataPointer = pixelDataPointer
  }

  func withUnsafeBGRAPixelBuffer<Result>(_ body: (UnsafeBufferPointer<BGRAPixel>) throws -> Result) rethrows -> Result {
    let pixelCount = height * pixelsPerRow

    return try pixelDataPointer.withMemoryRebound(to: BGRAPixel.self, capacity: pixelCount) { pointer in
      let buffer = UnsafeBufferPointer(start: pointer, count: pixelCount)
      return try body(buffer)
    }
  }
}

private extension UnsafeBufferPointer where Element == BGRAPixel {
  func hasRGBDifference(
    startingAt startIndex1: Int,
    and startIndex2: Int,
    length: Int,
    stride: Int,
    exceeding threshold: Int
  ) -> Bool {
    var offset1 = startIndex1
    var offset2 = startIndex2

    for _ in 0..<length {
      if rgbDifference(at: offset1, and: offset2) > threshold {
        return true
      }

      offset1 += stride
      offset2 += stride
    }

    return false
  }

  private func rgbDifference(at index1: Int, and index2: Int) -> Int {
    let pixel1 = self[index1]
    let pixel2 = self[index2]

    return
      abs(Int(pixel1.redComponent) - Int(pixel2.redComponent))
      + abs(Int(pixel1.greenComponent) - Int(pixel2.greenComponent))
      + abs(Int(pixel1.blueComponent) - Int(pixel2.blueComponent))
  }
}

private enum EdgeDetector {
  static func spanMeasurement(
    in screenCapture: ScreenCapture,
    from location: CGPoint,
    alongAxis axis: Axis,
    rgbDifferenceThreshold: Int
  ) -> SpanMeasurement {
    let pixelsPerPoint = Int(screenCapture.scaleFactor)
    return screenCapture.withUnsafeBGRAPixelBuffer { pixelBuffer in
      switch axis {
      case .horizontal:
        let heightInPoints = CGFloat(screenCapture.height) / screenCapture.scaleFactor
        let orthogonalPointY = floor(location.y).clamped(to: 0...max(0, heightInPoints - 1))
        let measurementPointX = location.x
        let targetPixelX = Int(floor(measurementPointX * screenCapture.scaleFactor))
        let targetPixelY = Int(CGFloat(screenCapture.height) - (orthogonalPointY + 1) * screenCapture.scaleFactor)
        let clampedPixelX = targetPixelX.clamped(to: 0...max(0, screenCapture.width - 1))
        let clampedPixelY = targetPixelY.clamped(to: 0...max(0, screenCapture.height - pixelsPerPoint))
        let rowStartBufferIndex = clampedPixelY * screenCapture.pixelsPerRow

        var leadingPixelX = clampedPixelX
        var previousPixelX = clampedPixelX

        for searchPixelX in stride(from: clampedPixelX - 1, through: 0, by: -1) {
          if pixelBuffer.hasRGBDifference(
            startingAt: rowStartBufferIndex + previousPixelX,
            and: rowStartBufferIndex + searchPixelX,
            length: pixelsPerPoint,
            stride: screenCapture.pixelsPerRow,
            exceeding: rgbDifferenceThreshold
          ) {
            break
          }

          previousPixelX = searchPixelX
          leadingPixelX = searchPixelX
        }

        previousPixelX = clampedPixelX

        var trailingPixelX = clampedPixelX

        for searchPixelX in stride(from: clampedPixelX + 1, to: screenCapture.width, by: 1) {
          if pixelBuffer.hasRGBDifference(
            startingAt: rowStartBufferIndex + previousPixelX,
            and: rowStartBufferIndex + searchPixelX,
            length: pixelsPerPoint,
            stride: screenCapture.pixelsPerRow,
            exceeding: rgbDifferenceThreshold
          ) {
            break
          }

          previousPixelX = searchPixelX
          trailingPixelX = searchPixelX
        }

        let leadingPointX = CGFloat(leadingPixelX) / screenCapture.scaleFactor
        let trailingPointX = CGFloat(trailingPixelX + 1) / screenCapture.scaleFactor

        return SpanMeasurement(
          axis: axis,
          startLocation: CGPoint(x: leadingPointX, y: orthogonalPointY),
          length: trailingPointX - leadingPointX
        )

      case .vertical:
        let widthInPoints = CGFloat(screenCapture.width) / screenCapture.scaleFactor
        let orthogonalPointX = floor(location.x).clamped(to: 0...max(0, widthInPoints - 1))
        let measurementPointY = location.y
        let targetPixelX = Int(orthogonalPointX * screenCapture.scaleFactor)
        let targetPixelY = Int(CGFloat(screenCapture.height) - floor(measurementPointY * screenCapture.scaleFactor) - 1)
        let clampedPixelX = targetPixelX.clamped(to: 0...max(0, screenCapture.width - pixelsPerPoint))
        let clampedPixelY = targetPixelY.clamped(to: 0...max(0, screenCapture.height - 1))
        let columnStartBufferIndex = clampedPixelX

        var topPixelY = clampedPixelY
        var previousPixelY = clampedPixelY

        for searchPixelY in stride(from: clampedPixelY - 1, through: 0, by: -1) {
          if pixelBuffer.hasRGBDifference(
            startingAt: previousPixelY * screenCapture.pixelsPerRow + columnStartBufferIndex,
            and: searchPixelY * screenCapture.pixelsPerRow + columnStartBufferIndex,
            length: pixelsPerPoint,
            stride: 1,
            exceeding: rgbDifferenceThreshold
          ) {
            break
          }

          previousPixelY = searchPixelY
          topPixelY = searchPixelY
        }

        previousPixelY = clampedPixelY

        var bottomPixelY = clampedPixelY

        for searchPixelY in stride(from: clampedPixelY + 1, to: screenCapture.height, by: 1) {
          if pixelBuffer.hasRGBDifference(
            startingAt: previousPixelY * screenCapture.pixelsPerRow + columnStartBufferIndex,
            and: searchPixelY * screenCapture.pixelsPerRow + columnStartBufferIndex,
            length: pixelsPerPoint,
            stride: 1,
            exceeding: rgbDifferenceThreshold
          ) {
            break
          }

          previousPixelY = searchPixelY
          bottomPixelY = searchPixelY
        }

        let topPointY = CGFloat(screenCapture.height - topPixelY) / screenCapture.scaleFactor
        let bottomPointY = CGFloat(screenCapture.height - bottomPixelY - 1) / screenCapture.scaleFactor

        return SpanMeasurement(
          axis: axis,
          startLocation: CGPoint(x: orthogonalPointX, y: bottomPointY),
          length: topPointY - bottomPointY
        )
      }
    }
  }
}

private enum ScreenCaptureService {
  enum Error: Swift.Error, LocalizedError {
    case displayNotFound(CGDirectDisplayID)
    case missingSdrImage

    var errorDescription: String? {
      switch self {
      case .displayNotFound(let displayID): "Display \(displayID) not found in shareable content."
      case .missingSdrImage: "Captured screenshot is missing SDR image representation."
      }
    }
  }

  @concurrent
  static func capture(displayID: CGDirectDisplayID, scaleFactor: CGFloat) async throws -> ScreenCapture {
    let shareableContent = try await SCShareableContent.current

    guard let display = shareableContent.displays.first(where: { $0.displayID == displayID }) else {
      throw Error.displayNotFound(displayID)
    }

    let currentProcessIdentifier = NSRunningApplication.current.processIdentifier
    let contentFilter = SCContentFilter(
      display: display,
      excludingApplications: shareableContent.applications.filter { $0.processID == currentProcessIdentifier },
      exceptingWindows: []
    )

    let configuration = SCScreenshotConfiguration()
    configuration.dynamicRange = .sdr
    configuration.ignoreShadows = false
    configuration.showsCursor = false

    let screenshot: SCScreenshotOutput = try await SCScreenshotManager.captureScreenshot(
      contentFilter: contentFilter,
      configuration: configuration
    )

    guard let image = screenshot.sdrImage else {
      throw Error.missingSdrImage
    }

    return try ScreenCapture(image: image, scaleFactor: scaleFactor)
  }
}

private final class OverlayWindow: NSWindow {
  override var canBecomeKey: Bool { true }
}

@MainActor
private protocol MeasurementViewDelegate: AnyObject {
  func measurementView(_ view: MeasurementView, didMoveMouseTo locationInWindow: CGPoint)
  func measurementView(_ view: MeasurementView, didPressMouseAt locationInWindow: CGPoint)
  func measurementView(_ view: MeasurementView, didReleaseMouseAt locationInWindow: CGPoint)
  func measurementView(_ view: MeasurementView, didChangeModifierFlags flags: NSEvent.ModifierFlags)
  func measurementViewDidCancel(_ view: MeasurementView)
  func measurementViewDidRequestUndo(_ view: MeasurementView)
  func measurementViewDidRequestRedo(_ view: MeasurementView)
}

private final class MeasurementView: NSView {
  private struct Label {
    enum Position {
      case leading
      case trailing
      case top
      case bottom
    }

    let attributedString: NSAttributedString

    private let size: CGSize
    private let anchor: CGPoint
    private let preferredPosition: Position
    private let margin: CGFloat

    init(
      text: String,
      anchor: CGPoint,
      preferredPosition: Position,
      margin: CGFloat,
      padding: (horizontal: CGFloat, vertical: CGFloat),
      attributes: [NSAttributedString.Key: Any]
    ) {
      let attributedString = NSAttributedString(string: text, attributes: attributes)

      self.attributedString = attributedString
      self.size = attributedString.size(withPadding: padding)
      self.anchor = anchor
      self.preferredPosition = preferredPosition
      self.margin = margin
    }

    func rect(within bounds: CGRect) -> CGRect {
      var originX: CGFloat
      var originY: CGFloat

      switch preferredPosition {
      case .leading:
        originX = anchor.x - size.width - margin

        if originX < bounds.minX {
          originX = anchor.x + margin
        }

        originY = anchor.y - size.height / 2

      case .trailing:
        originX = anchor.x + margin

        if originX + size.width > bounds.maxX {
          originX = anchor.x - size.width - margin
        }

        originY = anchor.y - size.height / 2

      case .top:
        originX = anchor.x - size.width / 2
        originY = anchor.y + margin

        if originY + size.height > bounds.maxY {
          originY = anchor.y - size.height - margin
        }

      case .bottom:
        originX = anchor.x - size.width / 2
        originY = anchor.y - size.height - margin

        if originY < bounds.minY {
          originY = anchor.y + margin
        }
      }

      let minX = bounds.minX + margin
      let minY = bounds.minY + margin

      return CGRect(
        x: originX.clamped(to: minX...max(minX, bounds.maxX - size.width - margin)),
        y: originY.clamped(to: minY...max(minY, bounds.maxY - size.height - margin)),
        width: size.width,
        height: size.height
      )
    }
  }

  weak var delegate: any MeasurementViewDelegate?

  var measurements: [Measurement] = [] {
    didSet {
      self.needsDisplay = true
    }
  }

  override var acceptsFirstResponder: Bool { true }

  private let measurementStyle: MeasurementStyle
  private var trackingArea: NSTrackingArea?

  init(style measurementStyle: MeasurementStyle, frame frameRect: CGRect = .zero) {
    self.measurementStyle = measurementStyle
    super.init(frame: frameRect)
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
    return true
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()

    if let trackingArea {
      removeTrackingArea(trackingArea)
    }

    let trackingArea = NSTrackingArea(
      rect: .zero,
      options: [.activeAlways, .inVisibleRect, .mouseMoved, .cursorUpdate],
      owner: self,
      userInfo: nil
    )

    addTrackingArea(trackingArea)

    self.trackingArea = trackingArea
  }

  override func resetCursorRects() {
    super.resetCursorRects()

    if let cursor = NSCursor.screenshotSelection {
      addCursorRect(bounds, cursor: cursor)
    }
  }

  override func cursorUpdate(with event: NSEvent) {
    NSCursor.screenshotSelection?.set()
  }

  override func mouseMoved(with event: NSEvent) {
    delegate?.measurementView(self, didMoveMouseTo: event.locationInWindow)
  }

  override func mouseDragged(with event: NSEvent) {
    delegate?.measurementView(self, didMoveMouseTo: event.locationInWindow)
  }

  override func mouseDown(with event: NSEvent) {
    delegate?.measurementView(self, didPressMouseAt: event.locationInWindow)
  }

  override func mouseUp(with event: NSEvent) {
    delegate?.measurementView(self, didReleaseMouseAt: event.locationInWindow)
  }

  override func flagsChanged(with event: NSEvent) {
    delegate?.measurementView(self, didChangeModifierFlags: event.modifierFlags)
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    let modifierFlags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

    if modifierFlags.contains(.command) {
      switch event.charactersIgnoringModifiers?.lowercased() {
      case "q":
        NSApplication.shared.terminate(nil)
        return true

      case "z":
        if modifierFlags.contains(.shift) {
          delegate?.measurementViewDidRequestRedo(self)
        } else {
          delegate?.measurementViewDidRequestUndo(self)
        }

        return true

      default:
        break
      }
    }

    return super.performKeyEquivalent(with: event)
  }

  override func cancelOperation(_ sender: Any?) {
    delegate?.measurementViewDidCancel(self)
  }

  override func draw(_ dirtyRect: NSRect) {
    guard let context = NSGraphicsContext.current?.cgContext else {
      return
    }

    for measurement in measurements {
      switch measurement {
      case .region(let measurement): drawRegionMeasurement(measurement, in: context)
      case .span(let measurement): drawSpanMeasurement(measurement, in: context)
      }
    }
  }

  private func drawRegionMeasurement(_ measurement: RegionMeasurement, in context: CGContext) {
    let measurementRect = measurement.rect
    // Insetting a zero-width or zero-height rect by more than half its size returns a null (infinite) rect.
    let insetMeasurementRect = measurementRect.insetBy(
      dx: min(0.5, measurementRect.width / 2),
      dy: min(0.5, measurementRect.height / 2)
    )
    let cornerPoint = NSPoint(
      x: measurement.horizontalDirection == .trailing ? insetMeasurementRect.minX : insetMeasurementRect.maxX,
      y: measurement.verticalDirection == .downward ? insetMeasurementRect.maxY : insetMeasurementRect.minY
    )
    let horizontalLineEndPoint = NSPoint(
      x: measurement.horizontalDirection == .trailing ? measurementRect.maxX : measurementRect.minX,
      y: cornerPoint.y
    )
    let verticalLineEndPoint = NSPoint(
      x: cornerPoint.x,
      y: measurement.verticalDirection == .downward ? measurementRect.minY : measurementRect.maxY
    )
    let horizontalLineMaskEndPoint = NSPoint(
      x: horizontalLineEndPoint.x + (measurement.horizontalDirection == .trailing ? -0.5 : 0.5),
      y: horizontalLineEndPoint.y
    )
    let verticalLineMaskEndPoint = NSPoint(
      x: verticalLineEndPoint.x,
      y: verticalLineEndPoint.y + (measurement.verticalDirection == .downward ? 0.5 : -0.5)
    )

    let maskPath = NSBezierPath()

    measurementStyle.measurementAreaColor.setFill()
    measurementRect.fill()

    maskPath.move(to: verticalLineMaskEndPoint)
    maskPath.line(to: cornerPoint)
    maskPath.line(to: horizontalLineMaskEndPoint)

    context.withBlendMode(.destinationOut) {
      NSColor.black.setStroke()
      maskPath.lineWidth = 3.0
      maskPath.lineCapStyle = .square
      maskPath.lineJoinStyle = .miter
      maskPath.stroke()
    }

    let linePath = NSBezierPath()
    linePath.move(to: horizontalLineEndPoint)
    linePath.line(to: cornerPoint)
    linePath.line(to: verticalLineEndPoint)

    measurementStyle.measurementLineColor.setStroke()
    linePath.lineWidth = 1.0
    linePath.stroke()

    drawLabel(
      Label(
        text: measurementRect.width.compactString,
        anchor: CGPoint(x: insetMeasurementRect.midX, y: cornerPoint.y),
        preferredPosition: measurement.verticalDirection == .downward ? .top : .bottom,
        margin: measurementStyle.labelMargin,
        padding: measurementStyle.labelPadding,
        attributes: measurementStyle.labelAttributes
      ),
      in: context
    )
    drawLabel(
      Label(
        text: measurementRect.height.compactString,
        anchor: CGPoint(x: cornerPoint.x, y: insetMeasurementRect.midY),
        preferredPosition: measurement.horizontalDirection == .trailing ? .leading : .trailing,
        margin: measurementStyle.labelMargin,
        padding: measurementStyle.labelPadding,
        attributes: measurementStyle.labelAttributes
      ),
      in: context
    )
  }

  private func drawSpanMeasurement(_ measurement: SpanMeasurement, in context: CGContext) {
    let startPoint = NSPoint(
      x: measurement.axis == .vertical ? measurement.startLocation.x + 0.5 : measurement.startLocation.x,
      y: measurement.axis == .horizontal ? measurement.startLocation.y + 0.5 : measurement.startLocation.y
    )
    let endPoint = NSPoint(
      x: measurement.axis == .vertical ? measurement.endLocation.x + 0.5 : measurement.endLocation.x,
      y: measurement.axis == .horizontal ? measurement.endLocation.y + 0.5 : measurement.endLocation.y
    )
    let maskStartPoint = NSPoint(
      x: startPoint.x + (measurement.axis == .horizontal ? 0.5 : 0.0),
      y: startPoint.y + (measurement.axis == .vertical ? 0.5 : 0.0)
    )
    let maskEndPoint = NSPoint(
      x: endPoint.x + (measurement.axis == .horizontal ? -0.5 : 0.0),
      y: endPoint.y + (measurement.axis == .vertical ? -0.5 : 0.0)
    )

    let maskPath = NSBezierPath()
    maskPath.move(to: maskStartPoint)
    maskPath.line(to: maskEndPoint)

    let linePath = NSBezierPath()
    linePath.move(to: startPoint)
    linePath.line(to: endPoint)

    if let endCapLength = measurementStyle.spanMeasurementLineEndCapLength, measurement.length > endCapLength * 2 {
      switch measurement.axis {
      case .horizontal:
        let leadingEndCapX = startPoint.x + 0.5
        let trailingEndCapX = endPoint.x - 0.5
        let endCapMinY = startPoint.y - endCapLength
        let endCapMaxY = startPoint.y + endCapLength
        let maskEndCapMinY = endCapMinY + 0.5
        let maskEndCapMaxY = endCapMaxY - 0.5

        maskPath.move(to: NSPoint(x: leadingEndCapX, y: maskEndCapMinY))
        maskPath.line(to: NSPoint(x: leadingEndCapX, y: maskEndCapMaxY))
        maskPath.move(to: NSPoint(x: trailingEndCapX, y: maskEndCapMinY))
        maskPath.line(to: NSPoint(x: trailingEndCapX, y: maskEndCapMaxY))

        linePath.move(to: NSPoint(x: leadingEndCapX, y: endCapMinY))
        linePath.line(to: NSPoint(x: leadingEndCapX, y: endCapMaxY))
        linePath.move(to: NSPoint(x: trailingEndCapX, y: endCapMinY))
        linePath.line(to: NSPoint(x: trailingEndCapX, y: endCapMaxY))

      case .vertical:
        let topEndCapY = endPoint.y - 0.5
        let bottomEndCapY = startPoint.y + 0.5
        let endCapMinX = startPoint.x - endCapLength
        let endCapMaxX = startPoint.x + endCapLength
        let maskEndCapMinX = endCapMinX + 0.5
        let maskEndCapMaxX = endCapMaxX - 0.5

        maskPath.move(to: NSPoint(x: maskEndCapMinX, y: bottomEndCapY))
        maskPath.line(to: NSPoint(x: maskEndCapMaxX, y: bottomEndCapY))
        maskPath.move(to: NSPoint(x: maskEndCapMinX, y: topEndCapY))
        maskPath.line(to: NSPoint(x: maskEndCapMaxX, y: topEndCapY))

        linePath.move(to: NSPoint(x: endCapMinX, y: bottomEndCapY))
        linePath.line(to: NSPoint(x: endCapMaxX, y: bottomEndCapY))
        linePath.move(to: NSPoint(x: endCapMinX, y: topEndCapY))
        linePath.line(to: NSPoint(x: endCapMaxX, y: topEndCapY))
      }
    }

    context.withBlendMode(.destinationOut) {
      NSColor.black.setStroke()
      maskPath.lineWidth = 3.0
      maskPath.lineCapStyle = .square
      maskPath.stroke()
    }

    measurementStyle.measurementLineColor.setStroke()
    linePath.lineWidth = 1.0
    linePath.stroke()

    drawLabel(
      Label(
        text: measurement.length.compactString,
        anchor: CGPoint(x: floor((startPoint.x + endPoint.x) / 2), y: floor((startPoint.y + endPoint.y) / 2)),
        preferredPosition: measurement.axis == .horizontal ? .bottom : .trailing,
        margin: measurementStyle.labelMargin,
        padding: measurementStyle.labelPadding,
        attributes: measurementStyle.labelAttributes
      ),
      in: context
    )
  }

  private func drawLabel(_ label: Label, in context: CGContext) {
    let labelRect = label.rect(within: self.frame)
    let maskPath = NSBezierPath(
      roundedRect: labelRect.insetBy(dx: -1.0, dy: -1.0),
      xRadius: measurementStyle.labelCornerRadius > 0 ? measurementStyle.labelCornerRadius + 1.0 : 0.0,
      yRadius: measurementStyle.labelCornerRadius > 0 ? measurementStyle.labelCornerRadius + 1.0 : 0.0
    )

    context.withBlendMode(.destinationOut) {
      NSColor.black.set()
      maskPath.fill()
    }

    let backgroundPath = NSBezierPath(
      roundedRect: labelRect,
      xRadius: measurementStyle.labelCornerRadius,
      yRadius: measurementStyle.labelCornerRadius
    )

    measurementStyle.labelBackgroundColor.setFill()
    backgroundPath.fill()

    label.attributedString.draw(
      at: CGPoint(
        x: labelRect.minX + measurementStyle.labelPadding.horizontal,
        y: labelRect.minY + measurementStyle.labelPadding.vertical
      )
    )
  }
}

private enum AppMode: String {
  case single
  case continuous
}

private struct MeasurementStyle {
  let singleModeScreenOverlayColor: NSColor
  let measurementLineColor: NSColor
  let measurementAreaColor: NSColor
  let spanMeasurementLineEndCapLength: CGFloat?
  let labelBackgroundColor: NSColor
  let labelMargin: CGFloat
  let labelCornerRadius: CGFloat
  let labelPadding: (horizontal: CGFloat, vertical: CGFloat)
  let labelAttributes: [NSAttributedString.Key: Any]

  func screenOverlayColor(for appMode: AppMode) -> NSColor {
    return appMode == .single ? singleModeScreenOverlayColor : .clear
  }
}

@MainActor
private final class MeasurementSession {
  enum Error: Swift.Error, LocalizedError {
    case failedToDetermineDisplayID
    case failedToDetermineSpaceID

    var errorDescription: String? {
      switch self {
      case .failedToDetermineDisplayID: "Failed to determine display ID for the specified screen."
      case .failedToDetermineSpaceID: "Failed to determine current space ID for the specified screen."
      }
    }
  }

  private enum MeasurementMode {
    case region
    case span(SpanMeasurementSession, suspendedRegionStartLocation: CGPoint?)
  }

  @MainActor
  private final class SpanMeasurementSession {
    enum ScreenCaptureState {
      case capturing(Task<Void, Never>)
      case captured(ScreenCapture)
    }

    var axis: Axis
    private(set) var screenCaptureState: ScreenCaptureState?

    init(axis: Axis) {
      self.axis = axis
    }

    isolated deinit {
      clearScreenCapture()
    }

    func startScreenCapture(
      displayID: CGDirectDisplayID,
      scaleFactor: CGFloat,
      completionHandler: @escaping @MainActor (Result<Void, any Swift.Error>) -> Void
    ) {
      clearScreenCapture()
      self.screenCaptureState = .capturing(
        Task { [weak self] in
          do {
            let screenCapture = try await ScreenCaptureService.capture(displayID: displayID, scaleFactor: scaleFactor)

            guard let self, !Task.isCancelled else {
              return
            }

            self.screenCaptureState = .captured(screenCapture)

            completionHandler(.success(()))
          } catch {
            guard !Task.isCancelled else {
              return
            }

            completionHandler(.failure(error))
          }
        }
      )
    }

    func clearScreenCapture() {
      if case .capturing(let task) = screenCaptureState {
        task.cancel()
      }

      self.screenCaptureState = nil
    }
  }

  private let measurementStyle: MeasurementStyle
  private let spanMeasurementRGBDifferenceThreshold: Int
  private let measurementView: MeasurementView
  private let overlayWindow: OverlayWindow
  private let skyLightFramework: SkyLightFramework
  private let eventTap: EventTap
  private var appMode: AppMode
  private var displayID: CGDirectDisplayID
  private var currentSpaceID: SpaceID
  // In overlay window coordinates (Cocoa, bottom-left origin); matches `screen.localVisibleFrame` because the overlay
  // window fills `screen.frame`.
  private var localVisibleFrameMaxY: CGFloat
  private var observationTasks: [Task<Void, Never>] = []
  private var otherApplicationMouseEventMonitor: Any?
  private var measurementMode: MeasurementMode = .region
  private var isPassthroughModeEnabled = false
  private var shouldCommitRegionMeasurementOnMouseUp = false
  private var lastMouseLocation: CGPoint?

  private var activeMeasurement: Measurement? {
    didSet {
      updateMeasurementView()
    }
  }

  private var committedMeasurements: [Measurement] = [] {
    didSet {
      updateMeasurementView()
    }
  }

  private var undoneMeasurements: [Measurement] = []
  private var mouseLocation: CGPoint? { lastMouseLocation ?? currentMouseLocationInOverlayWindow }

  // `NSEvent.mouseLocation` uses global Cocoa coordinates, whereas measurements use overlay window coordinates; the two
  // only coincide on the primary display.
  private var currentMouseLocationInOverlayWindow: CGPoint? {
    let currentMouseLocation = NSEvent.mouseLocation

    guard NSMouseInRect(currentMouseLocation, overlayWindow.frame, false) else {
      return nil
    }

    return overlayWindow.convertPoint(fromScreen: currentMouseLocation)
  }

  init(
    appMode: AppMode,
    screen: NSScreen,
    style measurementStyle: MeasurementStyle,
    spanMeasurementRGBDifferenceThreshold: Int
  ) throws {
    try Permission.screenAndSystemAudioRecording.ensureGranted()

    let skyLightFramework = try SkyLightFramework()
    let eventTap = try EventTap(location: .cghidEventTap, filtering: [.flagsChanged])

    guard let displayID = screen.cgDirectDisplayID else {
      throw Error.failedToDetermineDisplayID
    }

    guard let currentSpaceID = skyLightFramework.displaySpaces(for: screen)?.currentSpaceID else {
      throw Error.failedToDetermineSpaceID
    }

    let measurementView = MeasurementView(style: measurementStyle)
    let overlayWindow = OverlayWindow(
      contentRect: screen.frame,
      styleMask: .borderless,
      backing: .buffered,
      defer: false
    )
    overlayWindow.collectionBehavior = [.ignoresCycle, .stationary, .auxiliary, .canJoinAllSpaces]
    overlayWindow.level = .screenSaver
    overlayWindow.backgroundColor = measurementStyle.screenOverlayColor(for: appMode)
    overlayWindow.contentView = measurementView
    overlayWindow.ignoresMouseEvents = false
    overlayWindow.isReleasedWhenClosed = false

    self.measurementStyle = measurementStyle
    self.spanMeasurementRGBDifferenceThreshold = spanMeasurementRGBDifferenceThreshold
    self.measurementView = measurementView
    self.overlayWindow = overlayWindow
    self.skyLightFramework = skyLightFramework
    self.eventTap = eventTap
    self.appMode = appMode
    self.displayID = displayID
    self.currentSpaceID = currentSpaceID
    self.localVisibleFrameMaxY = screen.localVisibleFrame.maxY

    // Use separate `@MainActor` tasks instead of `withDiscardingTaskGroup` as nonisolated `group.addTask` bounces every
    // event through the cooperative pool. `group.addTask { @MainActor [weak self] in }` hits a Swift 6.4 `-O -wmo`
    // region-based isolation compiler bug.
    self.observationTasks =
      [
        Task { [weak self] in
          for await _ in NotificationCenter.default.notifications(
            named: NSApplication.didChangeScreenParametersNotification
          ) {
            guard let self else {
              break
            }

            handleScreenParametersChanged()
          }
        }
      ]
      + [
        NSWorkspace.activeSpaceDidChangeNotification,
        NSWorkspace.didLaunchApplicationNotification,
        NSWorkspace.didActivateApplicationNotification
      ].map { notificationName in
        Task { [weak self] in
          for await _ in NSWorkspace.shared.notificationCenter.notifications(named: notificationName) {
            guard let self else {
              break
            }

            if notificationName == NSWorkspace.activeSpaceDidChangeNotification {
              reactivateAppIfNeeded()
              handleSpaceChanged()
            } else {
              reactivateAppIfNeeded(withDelay: true)
            }
          }
        }
      }

    // If a drag started in another app continues after exiting pass-through mode, that app keeps receiving its drag and
    // release events instead of `MeasurementView`.
    self.otherApplicationMouseEventMonitor = NSEvent.addGlobalMonitorForEvents(
      matching: [.leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .leftMouseUp, .rightMouseUp, .otherMouseUp]
    ) { [weak self] event in
      self?.handleOtherApplicationMouseEvent(event)
    }

    measurementView.delegate = self

    eventTap.eventHandler = { [weak self] event in
      self?.handleEvent(event) ?? false
    }

    eventTap.isEnabled = true

    overlayWindow.makeKeyAndOrderFront(nil)
    reactivateAppIfNeeded()
  }

  isolated deinit {
    overlayWindow.close()

    for task in observationTasks {
      task.cancel()
    }

    if let otherApplicationMouseEventMonitor {
      NSEvent.removeMonitor(otherApplicationMouseEventMonitor)
    }
  }

  func setAppMode(_ appMode: AppMode) {
    guard self.appMode != appMode else {
      return
    }

    self.appMode = appMode

    overlayWindow.backgroundColor = measurementStyle.screenOverlayColor(for: appMode)

    if appMode == .single {
      self.committedMeasurements.removeAll()
      self.undoneMeasurements.removeAll()
    }
  }

  func move(to screen: NSScreen) {
    guard
      let displayID = screen.cgDirectDisplayID,
      self.displayID != displayID,
      let spaceID = skyLightFramework.displaySpaces(for: screen)?.currentSpaceID
    else {
      return
    }

    self.displayID = displayID
    self.currentSpaceID = spaceID
    self.localVisibleFrameMaxY = screen.localVisibleFrame.maxY
    self.lastMouseLocation = nil
    self.activeMeasurement = nil
    self.committedMeasurements.removeAll()
    self.undoneMeasurements.removeAll()

    if case .span(let spanMeasurementSession, _) = measurementMode {
      self.measurementMode = .span(spanMeasurementSession, suspendedRegionStartLocation: nil)
    }

    overlayWindow.setFrame(screen.frame, display: true)
    reactivateAppIfNeeded()
    recaptureScreenIfMeasuringSpan()
  }

  private func handleEvent(_ event: CGEvent) -> Bool {
    if event.flags.contains(.maskSecondaryFn) {
      // Only swallow the initial fn press; subsequent modifier changes while fn is held pass through to other apps.
      guard !isPassthroughModeEnabled else {
        return false
      }

      self.isPassthroughModeEnabled = true

      NSApplication.shared.hide(nil)

      return true

    } else if isPassthroughModeEnabled {
      self.isPassthroughModeEnabled = false

      // Unhide on other displays too, where `reactivateAppIfNeeded()` skips activation.
      NSApplication.shared.unhideWithoutActivation()
      reactivateAppIfNeeded()

      // Discard the pre-pass-through capture before syncing modifiers so an axis change doesn't measure stale content.
      if case .span(let spanMeasurementSession, _) = measurementMode {
        spanMeasurementSession.clearScreenCapture()
      }

      // Sync modifier changes that occurred while the app was hidden in pass-through mode.
      if let modifierFlags = NSEvent(cgEvent: event)?.modifierFlags {
        handleFlagsChanged(modifierFlags)
      }

      // Recapture screen if a span session stayed active across pass-through mode; a session just started above is
      // already capturing.
      if case .span(let spanMeasurementSession, _) = measurementMode, spanMeasurementSession.screenCaptureState == nil {
        captureScreenAndMeasureSpan(in: spanMeasurementSession)
      }

      if let currentMouseLocationInOverlayWindow {
        handleMouseMoved(to: currentMouseLocationInOverlayWindow)
      }

      return true

    } else {
      return false
    }
  }

  private func handleScreenParametersChanged() {
    guard let screen = NSScreen.screen(for: displayID) else {
      if let newScreen = NSScreen.screenContainingMouse ?? .main {
        move(to: newScreen)
      } else {
        Log.error("Failed to determine screen after screen parameters changed.")
        NSApplication.shared.terminate(nil)
      }

      return
    }

    guard overlayWindow.frame != screen.frame || localVisibleFrameMaxY != screen.localVisibleFrame.maxY else {
      return
    }

    // Measurements use overlay window coordinates (Cocoa, bottom-left origin), whereas screen content stays anchored to
    // the top of the visible frame (below the menu bar) when the screen or menu bar height changes.
    let verticalOffset = screen.localVisibleFrame.maxY - localVisibleFrameMaxY

    self.localVisibleFrameMaxY = screen.localVisibleFrame.maxY

    overlayWindow.setFrame(screen.frame, display: true)

    if verticalOffset != 0 {
      offsetMeasurements(dy: verticalOffset)
    }

    recaptureScreenIfMeasuringSpan()
  }

  private func handleSpaceChanged() {
    guard
      let screen = NSScreen.screen(for: displayID),
      let spaceID = skyLightFramework.displaySpaces(for: screen)?.currentSpaceID,
      currentSpaceID != spaceID
    else {
      return
    }

    self.currentSpaceID = spaceID

    recaptureScreenIfMeasuringSpan()
  }

  private func handleMouseMoved(to location: CGPoint) {
    // Active drags continue delivering events while the app is hidden in pass-through mode.
    guard !isPassthroughModeEnabled else {
      return
    }

    let bounds = measurementView.bounds

    // Drag events can report locations outside the overlay window; clamp to let measurements reach the screen edges.
    self.lastMouseLocation = CGPoint(
      x: location.x.clamped(to: bounds.minX...bounds.maxX),
      y: location.y.clamped(to: bounds.minY...bounds.maxY)
    )

    switch measurementMode {
    case .region: measureRegion()
    case .span: measureSpan()
    }
  }

  private func handleOtherApplicationMouseEvent(_ event: NSEvent) {
    guard let currentMouseLocationInOverlayWindow else {
      return
    }

    switch event.type {
    case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
      handleMouseMoved(to: currentMouseLocationInOverlayWindow)

    default:
      // Ending the other app's drag resets the cursor without `MeasurementView` receiving a cursor update.
      if !isPassthroughModeEnabled, NSApplication.shared.isActive {
        NSCursor.screenshotSelection?.set()
      }
    }
  }

  private func handleMouseDown(at location: CGPoint) {
    self.shouldCommitRegionMeasurementOnMouseUp = false

    // A mouse-down event can arrive without a preceding mouse-moved event at the same location.
    handleMouseMoved(to: location)

    // Restart a single-point region measurement rather than letting `commitActiveMeasurement()` ignore it, so this
    // press can start a new region measurement by dragging.
    if case .region(let measurement)? = activeMeasurement, measurement.isSinglePoint {
      self.activeMeasurement = nil
    }

    if activeMeasurement != nil {
      commitActiveMeasurement()
    } else if case .region = measurementMode {
      self.activeMeasurement = .region(RegionMeasurement(startLocation: location, endLocation: location))
      self.shouldCommitRegionMeasurementOnMouseUp = true
    }
  }

  private func handleMouseUp(at location: CGPoint) {
    let shouldCommitRegionMeasurement = shouldCommitRegionMeasurementOnMouseUp

    self.shouldCommitRegionMeasurementOnMouseUp = false

    // Update the measurement to the release location even when not committing (e.g., a region measurement resumed from
    // span mode).
    handleMouseMoved(to: location)

    // Commit on release only for the press that started the drag, and not while hidden in pass-through mode (leaving
    // the region active for click-move-click measurements). A click without dragging leaves a single-point region,
    // which `commitActiveMeasurement()` ignores so it likewise stays active for click-move-click measurement.
    guard shouldCommitRegionMeasurement, !isPassthroughModeEnabled, case .region = activeMeasurement else {
      return
    }

    commitActiveMeasurement()
  }

  private func commitActiveMeasurement() {
    guard let activeMeasurement else {
      return
    }

    if case .region(let measurement) = activeMeasurement, measurement.isSinglePoint {
      return
    }

    switch appMode {
    case .single:
      let result = activeMeasurement.formattedString

      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(result, forType: .string)

      print(result)

      NSApplication.shared.terminate(nil)

    case .continuous:
      guard !committedMeasurements.contains(activeMeasurement) else {
        return
      }

      self.committedMeasurements.append(activeMeasurement)
      self.undoneMeasurements.removeAll()

      if case .region = measurementMode {
        self.activeMeasurement = nil
      }
    }
  }

  private func handleFlagsChanged(_ modifierFlags: NSEvent.ModifierFlags) {
    let isOptionKeyPressed = modifierFlags.contains(.option)
    let isShiftKeyPressed = modifierFlags.contains(.shift)

    let spanAxis: Axis?

    if isOptionKeyPressed, isShiftKeyPressed {
      spanAxis = .vertical

    } else if isOptionKeyPressed {
      spanAxis = .horizontal

    } else {
      spanAxis = nil
    }

    transition(toSpanAxis: spanAxis)
  }

  private func handleCancel() {
    switch measurementMode {
    case .region:
      if activeMeasurement != nil {
        self.activeMeasurement = nil
      } else {
        NSApplication.shared.terminate(nil)
      }

    case .span:
      // A suspended region measurement is hidden in span mode, so cancelling it would have no visible effect.
      break
    }
  }

  private func handleUndo() {
    guard appMode == .continuous, !committedMeasurements.isEmpty else {
      return
    }

    let undoneMeasurement = committedMeasurements.removeLast()

    self.undoneMeasurements.append(undoneMeasurement)
  }

  private func handleRedo() {
    guard appMode == .continuous, !undoneMeasurements.isEmpty else {
      return
    }

    let redoneMeasurement = undoneMeasurements.removeLast()

    self.committedMeasurements.append(redoneMeasurement)
  }

  private func measureRegion() {
    guard
      case .region(let measurement) = activeMeasurement,
      let mouseLocation,
      mouseLocation != measurement.endLocation
    else {
      return
    }

    self.activeMeasurement = .region(measurement.extended(to: mouseLocation))
  }

  private func captureScreenAndMeasureSpan(in spanMeasurementSession: SpanMeasurementSession) {
    self.activeMeasurement = nil

    guard let scaleFactor = NSScreen.screen(for: displayID)?.backingScaleFactor else {
      Log.error("Failed to capture screen: Screen for display ID \(displayID) not found.")
      NSApplication.shared.terminate(nil)

      return
    }

    spanMeasurementSession.startScreenCapture(displayID: displayID, scaleFactor: scaleFactor) { [weak self] result in
      switch result {
      case .success:
        self?.measureSpan()

      case .failure(let error):
        Log.error("Failed to capture screen: \(error.localizedDescription)")
        NSApplication.shared.terminate(nil)
      }
    }
  }

  private func recaptureScreenIfMeasuringSpan() {
    if case .span(let spanMeasurementSession, _) = measurementMode {
      captureScreenAndMeasureSpan(in: spanMeasurementSession)
    }
  }

  private func measureSpan() {
    guard
      case .span(let spanMeasurementSession, _) = measurementMode,
      case .captured(let screenCapture)? = spanMeasurementSession.screenCaptureState,
      let mouseLocation
    else {
      return
    }

    self.activeMeasurement = .span(
      EdgeDetector.spanMeasurement(
        in: screenCapture,
        from: mouseLocation,
        alongAxis: spanMeasurementSession.axis,
        rgbDifferenceThreshold: spanMeasurementRGBDifferenceThreshold
      )
    )
  }

  private func reactivateAppIfNeeded(withDelay shouldDelay: Bool = false) {
    guard !isPassthroughModeEnabled, currentMouseLocationInOverlayWindow != nil else {
      return
    }

    Task { [weak self] in
      if shouldDelay {
        try? await Task.sleep(for: .milliseconds(300))
      }

      guard let self, !isPassthroughModeEnabled, currentMouseLocationInOverlayWindow != nil else {
        return
      }

      NSApplication.shared.activate(ignoringOtherApps: true)
      overlayWindow.invalidateCursorRects(for: measurementView)
    }
  }

  private func transition(toSpanAxis spanAxis: Axis?) {
    switch (measurementMode, spanAxis) {
    case (.region, nil):
      break

    case (.region, let spanAxis?):
      let suspendedRegionStartLocation: CGPoint?

      if case .region(let measurement) = activeMeasurement {
        suspendedRegionStartLocation = measurement.startLocation
      } else {
        suspendedRegionStartLocation = nil
      }

      let spanMeasurementSession = SpanMeasurementSession(axis: spanAxis)

      self.measurementMode = .span(
        spanMeasurementSession,
        suspendedRegionStartLocation: suspendedRegionStartLocation
      )

      captureScreenAndMeasureSpan(in: spanMeasurementSession)

    case (.span(let spanMeasurementSession, _), let spanAxis?):
      guard spanMeasurementSession.axis != spanAxis else {
        return
      }

      spanMeasurementSession.axis = spanAxis

      measureSpan()

    case (.span(_, let suspendedRegionStartLocation), nil):
      self.measurementMode = .region

      if let suspendedRegionStartLocation, let mouseLocation {
        self.activeMeasurement = .region(
          RegionMeasurement(startLocation: suspendedRegionStartLocation, endLocation: mouseLocation)
        )
      } else {
        self.activeMeasurement = nil
      }
    }
  }

  private func offsetMeasurements(dy: CGFloat) {
    self.lastMouseLocation = nil

    if case .span(let spanMeasurementSession, let suspendedRegionStartLocation?) = measurementMode {
      self.measurementMode = .span(
        spanMeasurementSession,
        suspendedRegionStartLocation: suspendedRegionStartLocation.offsetBy(dy: dy)
      )
    }

    self.activeMeasurement = activeMeasurement?.offsetBy(dy: dy)
    self.committedMeasurements = committedMeasurements.map { $0.offsetBy(dy: dy) }
    self.undoneMeasurements = undoneMeasurements.map { $0.offsetBy(dy: dy) }
  }

  private func updateMeasurementView() {
    measurementView.measurements = committedMeasurements + (activeMeasurement.map { [$0] } ?? [])
  }
}

extension MeasurementSession: MeasurementViewDelegate {
  func measurementView(_ view: MeasurementView, didMoveMouseTo locationInWindow: CGPoint) {
    handleMouseMoved(to: locationInWindow)
  }

  func measurementView(_ view: MeasurementView, didPressMouseAt locationInWindow: CGPoint) {
    handleMouseDown(at: locationInWindow)
  }

  func measurementView(_ view: MeasurementView, didReleaseMouseAt locationInWindow: CGPoint) {
    handleMouseUp(at: locationInWindow)
  }

  func measurementView(_ view: MeasurementView, didChangeModifierFlags flags: NSEvent.ModifierFlags) {
    handleFlagsChanged(flags)
  }

  func measurementViewDidCancel(_ view: MeasurementView) {
    handleCancel()
  }

  func measurementViewDidRequestUndo(_ view: MeasurementView) {
    handleUndo()
  }

  func measurementViewDidRequestRedo(_ view: MeasurementView) {
    handleRedo()
  }
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate {
  private let appMode: AppMode
  private var measurementSession: MeasurementSession?

  init(appMode: AppMode) {
    self.appMode = appMode
    super.init()
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    guard let screen = NSScreen.screenContainingMouse ?? .main else {
      Log.error("Failed to determine screen for measurement session.")
      exit(EXIT_FAILURE)
    }

    do {
      self.measurementSession = try MeasurementSession(
        appMode: appMode,
        screen: screen,
        style: MeasurementStyle(
          singleModeScreenOverlayColor: Configuration.singleModeScreenOverlayColor,
          measurementLineColor: Configuration.measurementLineColor,
          measurementAreaColor: Configuration.measurementAreaColor,
          spanMeasurementLineEndCapLength: Configuration.spanMeasurementLineEndCapLength,
          labelBackgroundColor: Configuration.labelBackgroundColor,
          labelMargin: Configuration.labelMargin,
          labelCornerRadius: Configuration.labelCornerRadius,
          labelPadding: Configuration.labelPadding,
          labelAttributes: [
            .font: NSFont.systemFont(ofSize: NSFont.labelFontSize, weight: .regular),
            .foregroundColor: Configuration.labelForegroundColor
          ]
        ),
        spanMeasurementRGBDifferenceThreshold: Configuration.spanMeasurementRGBDifferenceThreshold
      )
      observeIPCCommands()
    } catch {
      Log.error(error.localizedDescription)
      exit(EXIT_FAILURE)
    }
  }

  func applicationWillTerminate(_ notification: Notification) {
    self.measurementSession = nil
  }

  private func observeIPCCommands() {
    Task { [weak self] in
      for await notification in DistributedNotificationCenter.default().notifications(
        named: IPCCommand.notificationName
      ) {
        guard let self else {
          break
        }

        guard let command = IPCCommand(userInfo: notification.userInfo) else {
          continue
        }

        handleIPCCommand(command)
      }
    }
  }

  private func handleIPCCommand(_ command: IPCCommand) {
    switch command {
    case .activate(let appMode):
      guard let screen = NSScreen.screenContainingMouse ?? .main else {
        Log.error("Failed to determine screen for measurement session.")
        NSApplication.shared.terminate(nil)

        return
      }

      measurementSession?.setAppMode(appMode)
      measurementSession?.move(to: screen)
    }
  }
}

private enum IPCCommand {
  case activate(appMode: AppMode)

  static let notificationName = Notification.Name("\(Configuration.subsystem).IPCCommand")

  private static let notificationUserInfoKey = "command"

  init?(userInfo: [AnyHashable: Any]?) {
    guard
      let appModeRawValue = userInfo?[Self.notificationUserInfoKey] as? String,
      let appMode = AppMode(rawValue: appModeRawValue)
    else {
      return nil
    }

    self = .activate(appMode: appMode)
  }

  func send() {
    let notificationUserInfoValue: String

    switch self {
    case .activate(let appMode): notificationUserInfoValue = appMode.rawValue
    }

    DistributedNotificationCenter.default().postNotificationName(
      Self.notificationName,
      object: nil,
      userInfo: [Self.notificationUserInfoKey: notificationUserInfoValue],
      deliverImmediately: true
    )
  }
}

private struct CommandLineOptions: ParsableCommandLineOptions {
  static let usageDescription = """
    Usage:
      \(ProcessInfo.processInfo.processName) [options]

    Options:
      -s, --single      Measure once, copy to clipboard, and exit (default)
      -c, --continuous  Measure continuously, keeping results on screen until cleared
      -h, --help        Show this help message
    """

  private(set) var appMode: AppMode = .single

  init(arguments: some Sequence<String>) throws(CommandLineOptionsError) {
    var arguments = arguments.makeIterator()

    guard let argument = arguments.next() else {
      return
    }

    guard arguments.next() == nil else {
      throw .invalidUsage("Too many arguments.")
    }

    switch argument {
    case "-s", "--single": self.appMode = .single
    case "-c", "--continuous": self.appMode = .continuous
    case "-h", "--help": throw .helpRequested
    default: throw .invalidUsage("Unknown argument: \(argument)")
    }
  }
}

@main
enum MeasurePixels {
  static func main() {
    let options = CommandLineOptions.parseOrExit()

    let singleInstanceLock: SingleInstanceLock

    do {
      singleInstanceLock = try SingleInstanceLock(
        path: FilePath(
          URL.temporaryDirectory.appending(path: "\(Configuration.subsystem).lock").path(percentEncoded: false)
        )
      )

    } catch SingleInstanceLock.Error.instanceAlreadyRunning {
      IPCCommand.activate(appMode: options.appMode).send()
      exit(EXIT_SUCCESS)

    } catch {
      Log.error(error.localizedDescription)
      exit(EXIT_FAILURE)
    }

    let delegate = AppDelegate(appMode: options.appMode)
    let application = NSApplication.shared
    application.delegate = delegate
    application.setActivationPolicy(.accessory)

    withExtendedLifetime((singleInstanceLock, delegate)) {
      application.run()
    }
  }
}
