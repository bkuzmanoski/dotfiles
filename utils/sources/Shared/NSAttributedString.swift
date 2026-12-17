import AppKit

extension NSAttributedString {
  func size(withPadding padding: (horizontal: CGFloat, vertical: CGFloat)) -> CGSize {
    let textSize = size()
    return CGSize(
      width: ceil(textSize.width) + padding.horizontal * 2,
      height: ceil(textSize.height) + padding.vertical * 2
    )
  }
}
