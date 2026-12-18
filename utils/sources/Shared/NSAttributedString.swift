import AppKit

extension NSAttributedString {
  func size(withPadding padding: (horizontal: CGFloat, vertical: CGFloat)) -> CGSize {
    let textSize = size()
    return CGSize(
      width: ceil(textSize.width) + padding.horizontal * 2,
      height: ceil(textSize.height) + padding.vertical * 2
    )
  }

  func drawPill(
    in rect: CGRect,
    backgroundColor: NSColor,
    cornerRadius: CGFloat,
    padding: (horizontal: CGFloat, vertical: CGFloat)
  ) {
    backgroundColor.setFill()
    NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius).fill()
    draw(at: CGPoint(x: rect.minX + padding.horizontal, y: rect.minY + padding.vertical))
  }
}
