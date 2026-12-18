// Shared: CGPoint CommandLineOptions Comparable DisplaySpaces DistributedIPC EventTap Log NotificationCenter
// Shared: NSAttributedString NSScreen Permission SingleInstanceLock SkyLightFramework

import ScreenCaptureKit

private enum Configuration {
  static let subsystem = "industries.britown.MeasurePixels"
  static let singleModeScreenOverlayColor: NSColor = .black.withAlphaComponent(0.1)
  static let measurementLineColor: NSColor = .systemRed
  static let regionMeasurementAreaColor: NSColor = .systemRed.withAlphaComponent(0.15)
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

    return NSCursor(image: image, hotSpot: CGPoint(x: hotSpotX, y: hotSpotY))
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

  // `rect` rounds outward to integral points, so a mouse press without dragging at a fractional coordinate yields 1 × 1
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

        let leadingPixelX = lastPixelPositionBeforeEdge(
          in: pixelBuffer,
          baseIndex: rowStartBufferIndex,
          from: clampedPixelX,
          through: 0,
          step: -1,
          positionStride: 1,
          comparisonLength: pixelsPerPoint,
          comparisonStride: screenCapture.pixelsPerRow,
          rgbDifferenceThreshold: rgbDifferenceThreshold
        )
        let trailingPixelX = lastPixelPositionBeforeEdge(
          in: pixelBuffer,
          baseIndex: rowStartBufferIndex,
          from: clampedPixelX,
          through: screenCapture.width - 1,
          step: 1,
          positionStride: 1,
          comparisonLength: pixelsPerPoint,
          comparisonStride: screenCapture.pixelsPerRow,
          rgbDifferenceThreshold: rgbDifferenceThreshold
        )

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

        let topPixelY = lastPixelPositionBeforeEdge(
          in: pixelBuffer,
          baseIndex: columnStartBufferIndex,
          from: clampedPixelY,
          through: 0,
          step: -1,
          positionStride: screenCapture.pixelsPerRow,
          comparisonLength: pixelsPerPoint,
          comparisonStride: 1,
          rgbDifferenceThreshold: rgbDifferenceThreshold
        )
        let bottomPixelY = lastPixelPositionBeforeEdge(
          in: pixelBuffer,
          baseIndex: columnStartBufferIndex,
          from: clampedPixelY,
          through: screenCapture.height - 1,
          step: 1,
          positionStride: screenCapture.pixelsPerRow,
          comparisonLength: pixelsPerPoint,
          comparisonStride: 1,
          rgbDifferenceThreshold: rgbDifferenceThreshold
        )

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

  private static func lastPixelPositionBeforeEdge(
    in pixelBuffer: UnsafeBufferPointer<BGRAPixel>,
    baseIndex: Int,
    from startPosition: Int,
    through limitPosition: Int,
    step: Int,
    positionStride: Int,
    comparisonLength: Int,
    comparisonStride: Int,
    rgbDifferenceThreshold: Int
  ) -> Int {
    var lastPosition = startPosition

    for searchPosition in stride(from: startPosition + step, through: limitPosition, by: step) {
      if pixelBuffer.hasRGBDifference(
        startingAt: baseIndex + lastPosition * positionStride,
        and: baseIndex + searchPosition * positionStride,
        length: comparisonLength,
        stride: comparisonStride,
        exceeding: rgbDifferenceThreshold
      ) {
        break
      }

      lastPosition = searchPosition
    }

    return lastPosition
  }
}

private enum ScreenCaptureService {
  enum Error: Swift.Error, LocalizedError {
    case displayNotFound(CGDirectDisplayID)
    case missingSDRImage

    var errorDescription: String? {
      switch self {
      case .displayNotFound(let displayID): "Display \(displayID) not found in shareable content."
      case .missingSDRImage: "Captured screenshot is missing SDR image representation."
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
      throw Error.missingSDRImage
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
  func measurementView(_ view: MeasurementView, didChangeModifierFlags modifierFlags: NSEvent.ModifierFlags)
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

    init(text: String, anchor: CGPoint, preferredPosition: Position, style: MeasurementStyle) {
      let attributedString = NSAttributedString(string: text, attributes: style.labelAttributes)

      self.attributedString = attributedString
      self.size = attributedString.size(withPadding: style.labelPadding)
      self.anchor = anchor
      self.preferredPosition = preferredPosition
      self.margin = style.labelMargin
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

  override var acceptsFirstResponder: Bool { true }

  private let measurementStyle: MeasurementStyle
  private var trackingArea: NSTrackingArea?
  private var committedMeasurements: [Measurement] = []
  private var activeMeasurement: Measurement?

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

    for measurement in committedMeasurements {
      drawMeasurement(measurement, in: context)
    }

    if let activeMeasurement {
      drawMeasurement(activeMeasurement, in: context)
    }
  }

  func updateMeasurements(committed: [Measurement], active: Measurement?) {
    guard active != activeMeasurement || committed != committedMeasurements else {
      return
    }

    self.committedMeasurements = committed
    self.activeMeasurement = active
    self.needsDisplay = true
  }

  private func drawMeasurement(_ measurement: Measurement, in context: CGContext) {
    switch measurement {
    case .region(let measurement): drawRegionMeasurement(measurement, in: context)
    case .span(let measurement): drawSpanMeasurement(measurement, in: context)
    }
  }

  private func drawRegionMeasurement(_ measurement: RegionMeasurement, in context: CGContext) {
    let measurementRect = measurement.rect
    // Insetting a zero-width or zero-height rect by more than half its size returns a null (infinite) rect.
    let insetMeasurementRect = measurementRect.insetBy(
      dx: min(0.5, measurementRect.width / 2),
      dy: min(0.5, measurementRect.height / 2)
    )
    let cornerPoint = CGPoint(
      x: measurement.horizontalDirection == .trailing ? insetMeasurementRect.minX : insetMeasurementRect.maxX,
      y: measurement.verticalDirection == .downward ? insetMeasurementRect.maxY : insetMeasurementRect.minY
    )
    let horizontalLineEndPoint = CGPoint(
      x: measurement.horizontalDirection == .trailing ? measurementRect.maxX : measurementRect.minX,
      y: cornerPoint.y
    )
    let verticalLineEndPoint = CGPoint(
      x: cornerPoint.x,
      y: measurement.verticalDirection == .downward ? measurementRect.minY : measurementRect.maxY
    )
    let horizontalLineMaskEndPoint = CGPoint(
      x: horizontalLineEndPoint.x + (measurement.horizontalDirection == .trailing ? -0.5 : 0.5),
      y: horizontalLineEndPoint.y
    )
    let verticalLineMaskEndPoint = CGPoint(
      x: verticalLineEndPoint.x,
      y: verticalLineEndPoint.y + (measurement.verticalDirection == .downward ? 0.5 : -0.5)
    )

    let maskPath = NSBezierPath()

    measurementStyle.regionMeasurementAreaColor.setFill()
    measurementRect.fill()

    maskPath.move(to: verticalLineMaskEndPoint)
    maskPath.line(to: cornerPoint)
    maskPath.line(to: horizontalLineMaskEndPoint)

    let linePath = NSBezierPath()
    linePath.move(to: horizontalLineEndPoint)
    linePath.line(to: cornerPoint)
    linePath.line(to: verticalLineEndPoint)

    strokeMeasurementPath(linePath, mask: maskPath, in: context)

    drawLabel(
      Label(
        text: measurementRect.width.compactString,
        anchor: CGPoint(x: insetMeasurementRect.midX, y: cornerPoint.y),
        preferredPosition: measurement.verticalDirection == .downward ? .top : .bottom,
        style: measurementStyle
      ),
      in: context
    )
    drawLabel(
      Label(
        text: measurementRect.height.compactString,
        anchor: CGPoint(x: cornerPoint.x, y: insetMeasurementRect.midY),
        preferredPosition: measurement.horizontalDirection == .trailing ? .leading : .trailing,
        style: measurementStyle
      ),
      in: context
    )
  }

  private func drawSpanMeasurement(_ measurement: SpanMeasurement, in context: CGContext) {
    let startPoint = CGPoint(
      x: measurement.axis == .vertical ? measurement.startLocation.x + 0.5 : measurement.startLocation.x,
      y: measurement.axis == .horizontal ? measurement.startLocation.y + 0.5 : measurement.startLocation.y
    )
    let endPoint = CGPoint(
      x: measurement.axis == .vertical ? measurement.endLocation.x + 0.5 : measurement.endLocation.x,
      y: measurement.axis == .horizontal ? measurement.endLocation.y + 0.5 : measurement.endLocation.y
    )
    let maskStartPoint = CGPoint(
      x: startPoint.x + (measurement.axis == .horizontal ? 0.5 : 0.0),
      y: startPoint.y + (measurement.axis == .vertical ? 0.5 : 0.0)
    )
    let maskEndPoint = CGPoint(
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

        maskPath.move(to: CGPoint(x: leadingEndCapX, y: maskEndCapMinY))
        maskPath.line(to: CGPoint(x: leadingEndCapX, y: maskEndCapMaxY))
        maskPath.move(to: CGPoint(x: trailingEndCapX, y: maskEndCapMinY))
        maskPath.line(to: CGPoint(x: trailingEndCapX, y: maskEndCapMaxY))

        linePath.move(to: CGPoint(x: leadingEndCapX, y: endCapMinY))
        linePath.line(to: CGPoint(x: leadingEndCapX, y: endCapMaxY))
        linePath.move(to: CGPoint(x: trailingEndCapX, y: endCapMinY))
        linePath.line(to: CGPoint(x: trailingEndCapX, y: endCapMaxY))

      case .vertical:
        let topEndCapY = endPoint.y - 0.5
        let bottomEndCapY = startPoint.y + 0.5
        let endCapMinX = startPoint.x - endCapLength
        let endCapMaxX = startPoint.x + endCapLength
        let maskEndCapMinX = endCapMinX + 0.5
        let maskEndCapMaxX = endCapMaxX - 0.5

        maskPath.move(to: CGPoint(x: maskEndCapMinX, y: bottomEndCapY))
        maskPath.line(to: CGPoint(x: maskEndCapMaxX, y: bottomEndCapY))
        maskPath.move(to: CGPoint(x: maskEndCapMinX, y: topEndCapY))
        maskPath.line(to: CGPoint(x: maskEndCapMaxX, y: topEndCapY))

        linePath.move(to: CGPoint(x: endCapMinX, y: bottomEndCapY))
        linePath.line(to: CGPoint(x: endCapMaxX, y: bottomEndCapY))
        linePath.move(to: CGPoint(x: endCapMinX, y: topEndCapY))
        linePath.line(to: CGPoint(x: endCapMaxX, y: topEndCapY))
      }
    }

    strokeMeasurementPath(linePath, mask: maskPath, in: context)

    drawLabel(
      Label(
        text: measurement.length.compactString,
        anchor: CGPoint(x: floor((startPoint.x + endPoint.x) / 2), y: floor((startPoint.y + endPoint.y) / 2)),
        preferredPosition: measurement.axis == .horizontal ? .bottom : .trailing,
        style: measurementStyle
      ),
      in: context
    )
  }

  private func strokeMeasurementPath(_ linePath: NSBezierPath, mask maskPath: NSBezierPath, in context: CGContext) {
    context.withBlendMode(.destinationOut) {
      NSColor.black.setStroke()
      maskPath.lineWidth = 3.0
      maskPath.lineCapStyle = .square
      maskPath.lineJoinStyle = .miter
      maskPath.stroke()
    }

    measurementStyle.measurementLineColor.setStroke()
    linePath.lineWidth = 1.0
    linePath.stroke()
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

    label.attributedString.drawPill(
      in: labelRect,
      backgroundColor: measurementStyle.labelBackgroundColor,
      cornerRadius: measurementStyle.labelCornerRadius,
      padding: measurementStyle.labelPadding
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
  let regionMeasurementAreaColor: NSColor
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

private struct MeasurementState {
  private struct SpanSelection {
    let axis: Axis
    var measurement: SpanMeasurement?
  }

  var appMode: AppMode {
    didSet {
      if appMode == .single {
        self.committedMeasurements.removeAll()
        self.undoneMeasurements.removeAll()
      }
    }
  }

  private(set) var committedMeasurements: [Measurement] = []

  var spanAxis: Axis? { spanSelection?.axis }
  var shouldTerminateOnCancel: Bool { spanSelection == nil && regionMeasurement == nil }

  var activeMeasurement: Measurement? {
    if let spanSelection {
      return spanSelection.measurement.map(Measurement.span)
    }

    return regionMeasurement.map(Measurement.region)
  }

  private var regionMeasurement: RegionMeasurement?
  private var spanSelection: SpanSelection?
  private var shouldCommitRegionMeasurementOnMouseRelease = false
  private var undoneMeasurements: [Measurement] = []

  init(appMode: AppMode) {
    self.appMode = appMode
  }

  mutating func resetForDisplayChange() {
    self.regionMeasurement = nil
    self.spanSelection?.measurement = nil
    self.shouldCommitRegionMeasurementOnMouseRelease = false
    self.committedMeasurements.removeAll()
    self.undoneMeasurements.removeAll()
  }

  mutating func transition(toSpanAxis spanAxis: Axis?, at mouseLocation: CGPoint?) {
    if let spanAxis {
      self.spanSelection = SpanSelection(axis: spanAxis, measurement: spanSelection?.measurement)
    } else {
      self.spanSelection = nil

      // Resume the region measurement suspended while measuring a span, using the mouse's current location.
      self.regionMeasurement = mouseLocation.flatMap { regionMeasurement?.extended(to: $0) }
    }
  }

  mutating func updateSpanMeasurement(_ measurement: SpanMeasurement?) {
    self.spanSelection?.measurement = measurement
  }

  mutating func extendRegionMeasurement(to location: CGPoint) {
    self.regionMeasurement = regionMeasurement?.extended(to: location)
  }

  mutating func handleMousePressed(at location: CGPoint) -> Measurement? {
    self.shouldCommitRegionMeasurementOnMouseRelease = false

    if spanSelection != nil || regionMeasurement?.isSinglePoint == false {
      return commitActiveMeasurement()
    }

    // Start or restart a region measurement so dragging extends it.
    self.regionMeasurement = RegionMeasurement(startLocation: location, endLocation: location)
    self.shouldCommitRegionMeasurementOnMouseRelease = true

    return nil
  }

  mutating func handleMouseReleased(isPassthroughModeEnabled: Bool) -> Measurement? {
    defer {
      self.shouldCommitRegionMeasurementOnMouseRelease = false
    }

    // Only the mouse press that started the drag can commit the region measurement. Releasing it while in pass-through
    // mode leaves the region measurement active.
    guard shouldCommitRegionMeasurementOnMouseRelease, !isPassthroughModeEnabled, spanSelection == nil else {
      return nil
    }

    return commitActiveMeasurement()
  }

  mutating func cancelRegionMeasurement() {
    // A suspended region measurement is hidden while measuring a span, so cancelling it would have no visible effect.
    if spanSelection == nil {
      self.regionMeasurement = nil
      self.shouldCommitRegionMeasurementOnMouseRelease = false
    }
  }

  mutating func undo() {
    guard appMode == .continuous, let measurement = committedMeasurements.popLast() else {
      return
    }

    self.undoneMeasurements.append(measurement)
  }

  mutating func redo() {
    guard appMode == .continuous, let measurement = undoneMeasurements.popLast() else {
      return
    }

    self.committedMeasurements.append(measurement)
  }

  mutating func offsetMeasurements(dy: CGFloat) {
    self.regionMeasurement = regionMeasurement?.offsetBy(dy: dy)
    updateSpanMeasurement(spanSelection?.measurement?.offsetBy(dy: dy))
    self.committedMeasurements = committedMeasurements.map { $0.offsetBy(dy: dy) }
    self.undoneMeasurements = undoneMeasurements.map { $0.offsetBy(dy: dy) }
  }

  private mutating func commitActiveMeasurement() -> Measurement? {
    guard let activeMeasurement else {
      return nil
    }

    // A mouse press without dragging keeps the region measurement active for click-move-click measurements.
    if case .region(let measurement) = activeMeasurement, measurement.isSinglePoint {
      return nil
    }

    if appMode == .single {
      return activeMeasurement
    }

    guard !committedMeasurements.contains(activeMeasurement) else {
      return nil
    }

    self.committedMeasurements.append(activeMeasurement)
    self.undoneMeasurements.removeAll()

    if spanSelection == nil {
      self.regionMeasurement = nil
    }

    return nil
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

  private enum ScreenCaptureState {
    case capturing(Task<Void, Never>)
    case captured(ScreenCapture)
  }

  private let measurementStyle: MeasurementStyle
  private let spanMeasurementRGBDifferenceThreshold: Int
  private let measurementView: MeasurementView
  private let overlayWindow: OverlayWindow
  private let skyLightFramework: SkyLightFramework
  private let eventTap: EventTap
  private var displayID: CGDirectDisplayID
  private var currentSpaceID: SpaceID
  // In overlay window coordinates (Cocoa, bottom-left origin); matches `screen.localVisibleFrame` because the overlay
  // window fills `screen.frame`.
  private var localVisibleFrameMaxY: CGFloat
  private var observationTasks: [Task<Void, Never>] = []
  private var otherApplicationMouseEventMonitor: Any?
  private var isPassthroughModeEnabled = false
  private var lastMouseLocation: CGPoint?
  private var screenCaptureState: ScreenCaptureState?

  private var measurementState: MeasurementState {
    didSet {
      measurementView.updateMeasurements(
        committed: measurementState.committedMeasurements,
        active: measurementState.activeMeasurement
      )
    }
  }

  private var mouseLocation: CGPoint? { lastMouseLocation ?? currentMouseLocationInOverlayWindow }

  // `NSEvent.mouseLocation` uses global Cocoa coordinates, whereas measurements use overlay window coordinates; the two
  // only coincide on the primary display.
  private var currentMouseLocationInOverlayWindow: CGPoint? {
    let mouseLocationInScreen = NSEvent.mouseLocation

    guard NSMouseInRect(mouseLocationInScreen, overlayWindow.frame, false) else {
      return nil
    }

    return overlayWindow.convertPoint(fromScreen: mouseLocationInScreen)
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
    self.measurementState = MeasurementState(appMode: appMode)
    self.displayID = displayID
    self.currentSpaceID = currentSpaceID
    self.localVisibleFrameMaxY = screen.localVisibleFrame.maxY

    self.observationTasks =
      [
        NotificationCenter.default.observe(
          NSApplication.didChangeScreenParametersNotification,
          for: self
        ) { measurementSession in
          measurementSession.handleScreenParametersChanged()
        }
      ]
      + [
        NSWorkspace.activeSpaceDidChangeNotification,
        NSWorkspace.didLaunchApplicationNotification,
        NSWorkspace.didActivateApplicationNotification
      ].map { notificationName in
        NSWorkspace.shared.notificationCenter.observe(notificationName, for: self) { measurementSession in
          if notificationName == NSWorkspace.activeSpaceDidChangeNotification {
            measurementSession.reactivateAppIfNeeded()
            measurementSession.handleSpaceChanged()
          } else {
            measurementSession.reactivateAppIfNeeded(withDelay: true)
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
      self?.handleEventTapEvent(event) ?? false
    }

    eventTap.isEnabled = true

    overlayWindow.makeKeyAndOrderFront(nil)
    reactivateAppIfNeeded()
  }

  isolated deinit {
    clearScreenCapture()
    overlayWindow.close()

    for task in observationTasks {
      task.cancel()
    }

    if let otherApplicationMouseEventMonitor {
      NSEvent.removeMonitor(otherApplicationMouseEventMonitor)
    }
  }

  func setAppMode(_ appMode: AppMode) {
    guard measurementState.appMode != appMode else {
      return
    }

    self.measurementState.appMode = appMode

    overlayWindow.backgroundColor = measurementStyle.screenOverlayColor(for: appMode)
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
    self.measurementState.resetForDisplayChange()

    overlayWindow.setFrame(screen.frame, display: true)
    reactivateAppIfNeeded()
    recaptureScreenIfMeasuringSpan()
  }

  private func handleEventTapEvent(_ event: CGEvent) -> Bool {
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
      clearScreenCapture()

      // Sync modifier changes that occurred while the app was hidden in pass-through mode.
      if let modifierFlags = NSEvent(cgEvent: event)?.modifierFlags {
        handleModifierFlagsChanged(modifierFlags)
      }

      // Recapture screen if span selection stayed active across pass-through mode; one just started above is already
      // capturing.
      if screenCaptureState == nil {
        recaptureScreenIfMeasuringSpan()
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
      self.lastMouseLocation = nil
      self.measurementState.offsetMeasurements(dy: verticalOffset)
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
    let clampedLocation = CGPoint(
      x: location.x.clamped(to: bounds.minX...bounds.maxX),
      y: location.y.clamped(to: bounds.minY...bounds.maxY)
    )

    self.lastMouseLocation = clampedLocation

    if measurementState.spanAxis != nil {
      measureSpan()
    } else if case .region(let regionMeasurement) = measurementState.activeMeasurement,
      regionMeasurement.endLocation != clampedLocation
    {
      self.measurementState.extendRegionMeasurement(to: clampedLocation)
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

  private func handleMousePressed(at location: CGPoint) {
    // A mouse press can arrive without a preceding mouse move at the same location.
    handleMouseMoved(to: location)

    if let measurement = measurementState.handleMousePressed(at: location) {
      finish(with: measurement)
    }
  }

  private func handleMouseReleased(at location: CGPoint) {
    // A resumed region measurement still follows the release location even when this mouse press did not start a drag.
    handleMouseMoved(to: location)

    if let measurement = measurementState.handleMouseReleased(isPassthroughModeEnabled: isPassthroughModeEnabled) {
      finish(with: measurement)
    }
  }

  private func finish(with measurement: Measurement) {
    let formattedMeasurement = measurement.formattedString

    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(formattedMeasurement, forType: .string)

    print(formattedMeasurement)

    NSApplication.shared.terminate(nil)
  }

  private func handleModifierFlagsChanged(_ modifierFlags: NSEvent.ModifierFlags) {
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

    let previousSpanAxis = measurementState.spanAxis

    guard spanAxis != previousSpanAxis else {
      return
    }

    self.measurementState.transition(toSpanAxis: spanAxis, at: mouseLocation)

    if spanAxis == nil {
      clearScreenCapture()

    } else if previousSpanAxis == nil {
      recaptureScreenIfMeasuringSpan()

    } else {
      measureSpan()
    }
  }

  private func clearScreenCapture() {
    if case .capturing(let task) = screenCaptureState {
      task.cancel()
    }

    self.screenCaptureState = nil
  }

  private func recaptureScreenIfMeasuringSpan() {
    guard measurementState.spanAxis != nil else {
      return
    }

    clearScreenCapture()
    self.measurementState.updateSpanMeasurement(nil)

    guard let scaleFactor = NSScreen.screen(for: displayID)?.backingScaleFactor else {
      Log.error("Failed to capture screen: Screen for display ID \(displayID) not found.")
      NSApplication.shared.terminate(nil)

      return
    }

    self.screenCaptureState = .capturing(
      Task { [weak self, displayID] in
        do {
          let screenCapture = try await ScreenCaptureService.capture(displayID: displayID, scaleFactor: scaleFactor)

          guard let self, !Task.isCancelled else {
            return
          }

          self.screenCaptureState = .captured(screenCapture)

          measureSpan()
        } catch {
          guard !Task.isCancelled else {
            return
          }

          Log.error("Failed to capture screen: \(error.localizedDescription)")
          NSApplication.shared.terminate(nil)
        }
      }
    )
  }

  private func measureSpan() {
    guard
      let spanAxis = measurementState.spanAxis,
      case .captured(let screenCapture)? = screenCaptureState,
      let mouseLocation
    else {
      return
    }

    self.measurementState.updateSpanMeasurement(
      EdgeDetector.spanMeasurement(
        in: screenCapture,
        from: mouseLocation,
        alongAxis: spanAxis,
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
}

extension MeasurementSession: MeasurementViewDelegate {
  func measurementView(_ view: MeasurementView, didMoveMouseTo locationInWindow: CGPoint) {
    handleMouseMoved(to: locationInWindow)
  }

  func measurementView(_ view: MeasurementView, didPressMouseAt locationInWindow: CGPoint) {
    handleMousePressed(at: locationInWindow)
  }

  func measurementView(_ view: MeasurementView, didReleaseMouseAt locationInWindow: CGPoint) {
    handleMouseReleased(at: locationInWindow)
  }

  func measurementView(_ view: MeasurementView, didChangeModifierFlags modifierFlags: NSEvent.ModifierFlags) {
    handleModifierFlagsChanged(modifierFlags)
  }

  func measurementViewDidCancel(_ view: MeasurementView) {
    if measurementState.shouldTerminateOnCancel {
      NSApplication.shared.terminate(nil)
    } else {
      self.measurementState.cancelRegionMeasurement()
    }
  }

  func measurementViewDidRequestUndo(_ view: MeasurementView) {
    self.measurementState.undo()
  }

  func measurementViewDidRequestRedo(_ view: MeasurementView) {
    self.measurementState.redo()
  }
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate {
  private let appMode: AppMode
  private var measurementSession: MeasurementSession?
  private var ipcObservationTask: Task<Void, Never>?

  init(appMode: AppMode) {
    self.appMode = appMode
    super.init()
  }

  isolated deinit {
    ipcObservationTask?.cancel()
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
          regionMeasurementAreaColor: Configuration.regionMeasurementAreaColor,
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

      self.ipcObservationTask = DistributedIPC.observe(subsystem: Configuration.subsystem) { [weak self] rawCommand in
        guard let command = IPCCommand(rawValue: rawCommand) else {
          return
        }

        self?.handleIPCCommand(command)
      }
    } catch {
      Log.error(error.localizedDescription)
      exit(EXIT_FAILURE)
    }
  }

  func applicationWillTerminate(_ notification: Notification) {
    ipcObservationTask?.cancel()

    self.ipcObservationTask = nil
    self.measurementSession = nil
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

  var rawValue: String {
    switch self {
    case .activate(let appMode): appMode.rawValue
    }
  }

  init?(rawValue: String) {
    guard let appMode = AppMode(rawValue: rawValue) else {
      return nil
    }

    self = .activate(appMode: appMode)
  }

  func send() {
    DistributedIPC.send(rawValue, subsystem: Configuration.subsystem)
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
      singleInstanceLock = try SingleInstanceLock(subsystem: Configuration.subsystem)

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

    withExtendedLifetime(singleInstanceLock) {
      withExtendedLifetime(delegate) {
        application.run()
      }
    }
  }
}
