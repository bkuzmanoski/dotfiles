import Foundation

struct FixedPointFormatStyle: FormatStyle {
  typealias FormatInput = Double
  typealias FormatOutput = String

  var fractionLength: Int

  func format(_ value: Double) -> String {
    var multiplier = 1

    for _ in 0..<fractionLength {
      multiplier *= 10
    }

    let scaledValue = Int((value * Double(multiplier)).rounded())

    guard fractionLength > 0 else {
      return String(scaledValue)
    }

    let (integerPart, fractionPart) = scaledValue.magnitude.quotientAndRemainder(dividingBy: UInt(multiplier))
    let sign = scaledValue < 0 ? "-" : ""
    let fractionDigits = String(fractionPart)
    let fractionPadding = String(repeating: "0", count: fractionLength - fractionDigits.count)

    return "\(sign)\(integerPart).\(fractionPadding)\(fractionDigits)"
  }
}

struct HexIntegerFormatStyle<Value: UnsignedInteger>: FormatStyle {
  typealias FormatInput = Value
  typealias FormatOutput = String

  var padToLength: Int
  var usesUppercase: Bool

  func format(_ value: Value) -> String {
    let string = String(value, radix: 16, uppercase: usesUppercase)
    return String(repeating: "0", count: max(0, padToLength - string.count)) + string
  }
}

extension FormatStyle {
  static func fixedPoint(fractionLength: Int) -> Self where Self == FixedPointFormatStyle {
    return Self(fractionLength: fractionLength)
  }

  static func hex<Value>(padTo length: Int = 0, uppercase usesUppercase: Bool = false) -> Self
  where Self == HexIntegerFormatStyle<Value> {
    return Self(padToLength: length, usesUppercase: usesUppercase)
  }
}
