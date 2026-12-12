import Darwin

enum MachTimebase {
  static let secondsPerTick = nanosecondsPerTick / Double(NSEC_PER_SEC)

  private static let nanosecondsPerTick: Double = {
    var timebase = mach_timebase_info_data_t()

    mach_timebase_info(&timebase)

    return Double(timebase.numer) / Double(timebase.denom)
  }()

  static func nanoseconds(fromTicks ticks: UInt64) -> Double {
    return Double(ticks) * nanosecondsPerTick
  }

  static func seconds(fromTicks ticks: UInt64) -> Double {
    return Double(ticks) * secondsPerTick
  }

  static func duration(fromTicks ticks: UInt64) -> Duration {
    return .seconds(seconds(fromTicks: ticks))
  }
}
