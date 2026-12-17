import CoreGraphics

extension CGPoint {
  func offsetBy(dx: CGFloat = 0, dy: CGFloat = 0) -> CGPoint {
    return CGPoint(x: x + dx, y: y + dy)
  }

  func squaredDistance(to point: CGPoint) -> CGFloat {
    let deltaX = x - point.x
    let deltaY = y - point.y

    return deltaX * deltaX + deltaY * deltaY
  }
}
