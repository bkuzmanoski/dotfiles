// Shared: Agent NSStatusItem

import AppKit
import IOKit.ps
import notify

private enum Configuration {
  static let subsystem = "industries.britown.BatteryWarning"
  static let warningThresholdChargePercentage = 10
  static let urgentWarningThresholdMinutesRemaining = 15
  static let urgentWarningSoundFilePath = "~/.dotfiles/utils/assets/low-battery-warning.wav"
}

private struct BatteryStatus: Equatable {
  enum Error: Swift.Error, LocalizedError {
    case failedToRegisterForNotifications(status: UInt32)

    var errorDescription: String? {
      switch self {
      case .failedToRegisterForNotifications(let status):
        "Failed to register for power source notifications (status: \(status))."
      }
    }
  }

  enum Severity {
    case warning
    case urgent
  }

  struct SeverityThresholds {
    let warningThresholdChargePercentage: Int
    let urgentWarningThresholdMinutesRemaining: Int
  }

  let isOnBatteryPower: Bool
  let chargePercentage: Int
  let minutesRemaining: Int?

  init?(powerSourceDescription description: [String: Any]) {
    guard
      description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
      let currentCapacity = description[kIOPSCurrentCapacityKey] as? Int,
      let maximumCapacity = description[kIOPSMaxCapacityKey] as? Int,
      maximumCapacity > 0
    else {
      return nil
    }

    let isOnBatteryPower = description[kIOPSPowerSourceStateKey] as? String == kIOPSBatteryPowerValue
    let timeToEmpty = description[kIOPSTimeToEmptyKey] as? Int

    self.isOnBatteryPower = isOnBatteryPower
    self.chargePercentage = currentCapacity * 100 / maximumCapacity
    self.minutesRemaining = isOnBatteryPower ? timeToEmpty.flatMap { $0 >= 0 ? $0 : nil } : nil
  }

  func severity(using thresholds: SeverityThresholds) -> Severity? {
    guard isOnBatteryPower else {
      return nil
    }

    if let minutesRemaining, minutesRemaining <= thresholds.urgentWarningThresholdMinutesRemaining {
      return .urgent
    }

    return chargePercentage <= thresholds.warningThresholdChargePercentage ? .warning : nil
  }

  static func current() -> BatteryStatus? {
    guard
      let powerSourcesInfo = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
      let powerSources = IOPSCopyPowerSourcesList(powerSourcesInfo)?.takeRetainedValue() as? [CFTypeRef]
    else {
      return nil
    }

    return powerSources
      .lazy
      .compactMap { IOPSGetPowerSourceDescription(powerSourcesInfo, $0)?.takeUnretainedValue() as? [String: Any] }
      .compactMap(BatteryStatus.init(powerSourceDescription:))
      .first
  }

  static func updates() throws -> AsyncStream<BatteryStatus?> {
    let (stream, continuation) = AsyncStream.makeStream(of: BatteryStatus?.self, bufferingPolicy: .bufferingNewest(1))

    var notifyToken = NOTIFY_TOKEN_INVALID

    let status = notify_register_dispatch(kIOPSNotifyAnyPowerSource, &notifyToken, .main) { _ in
      continuation.yield(current())
    }

    guard status == NOTIFY_STATUS_OK else {
      throw Error.failedToRegisterForNotifications(status: status)
    }

    continuation.onTermination = { [notifyToken] _ in
      notify_cancel(notifyToken)
    }

    continuation.yield(current())

    return stream
  }
}

@MainActor
private final class StatusItemManager: AgentController {
  enum Command: String, AgentCommand {
    case toggle

    var launchBehavior: AgentCommandLaunchBehavior { .performAfterLaunch }
  }

  enum Error: Swift.Error, LocalizedError {
    case urgentWarningSoundFileNotFound(path: String)
    case failedToLoadUrgentWarningSoundFile(path: String)

    var errorDescription: String? {
      switch self {
      case .urgentWarningSoundFileNotFound(let path): "Urgent warning sound file not found at path: \(path)"
      case .failedToLoadUrgentWarningSoundFile(let path): "Failed to load urgent warning sound file at path: \(path)"
      }
    }
  }

  private static let autosaveName = "BatteryWarning"
  private static let pulseAnimationKey = "pulse"
  private static let pulseAnimation: CABasicAnimation = {
    let animation = CABasicAnimation(keyPath: #keyPath(CALayer.opacity))
    animation.fromValue = 1
    animation.toValue = 0.5
    animation.duration = 0.75
    animation.autoreverses = true
    animation.repeatCount = .infinity
    animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)

    return animation
  }()

  private let severityThresholds: BatteryStatus.SeverityThresholds
  private let urgentWarningSound: NSSound
  private let statusItem: NSStatusItem
  private var isAlwaysVisible = false
  private var batteryStatus: BatteryStatus?
  private var batteryStatusObservationTask: Task<Void, Never>?

  init(
    batteryStatusUpdates: AsyncStream<BatteryStatus?>,
    severityThresholds: BatteryStatus.SeverityThresholds,
    urgentWarningSoundFileURL: URL
  ) throws(Error) {
    let urgentWarningSoundFilePath = urgentWarningSoundFileURL.path(percentEncoded: false)

    guard FileManager.default.fileExists(atPath: urgentWarningSoundFilePath) else {
      throw .urgentWarningSoundFileNotFound(path: urgentWarningSoundFilePath)
    }

    guard let urgentWarningSound = NSSound(contentsOf: urgentWarningSoundFileURL, byReference: true) else {
      throw .failedToLoadUrgentWarningSoundFile(path: urgentWarningSoundFilePath)
    }

    self.severityThresholds = severityThresholds
    self.urgentWarningSound = urgentWarningSound
    self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

    statusItem.autosaveName = Self.autosaveName
    statusItem.behavior = .terminationOnRemoval
    statusItem.isVisiblePreservingPosition = false
    statusItem.button?.font = .preferredFont(forTextStyle: .subheadline)
    statusItem.button?.wantsLayer = true

    self.batteryStatusObservationTask = Task { [weak self] in
      for await batteryStatus in batteryStatusUpdates {
        guard let self else {
          break
        }

        let previousSeverity = self.batteryStatus?.severity(using: severityThresholds)

        self.batteryStatus = batteryStatus

        if batteryStatus?.severity(using: severityThresholds) == .urgent, previousSeverity != .urgent {
          urgentWarningSound.play()
        }

        updateStatusItem()
      }
    }
  }

  isolated deinit {
    batteryStatusObservationTask?.cancel()
  }

  func handleCommand(_ command: Command) {
    switch command {
    case .toggle: toggleAlwaysVisible()
    }
  }

  func diagnosticLines() -> [String] {
    return [
      "Status item visible: \(statusItem.isVisible)",
      "Status item always visible: \(isAlwaysVisible)",
      "Status item title: \(statusItem.button?.title ?? "<none>")",
      "On battery power: \(batteryStatus.map { "\($0.isOnBatteryPower)" } ?? "<no battery>")",
      "Charge: \(batteryStatus.map { $0.chargePercentage.formatted(.percent) } ?? "<no battery>")",
      "Minutes remaining: \(batteryStatus?.minutesRemaining.map(String.init) ?? "<unknown>")",
      "Severity: \(batteryStatus?.severity(using: severityThresholds).map { "\($0)" } ?? "<none>")"
    ]
  }

  private func toggleAlwaysVisible() {
    self.isAlwaysVisible.toggle()
    updateStatusItem()
  }

  private func updateStatusItem() {
    let severity = batteryStatus?.severity(using: severityThresholds)

    statusItem.isVisiblePreservingPosition = batteryStatus != nil && (isAlwaysVisible || severity != nil)

    guard statusItem.isVisible, let batteryStatus, let button = statusItem.button else {
      return
    }

    let title = title(for: batteryStatus)

    switch severity {
    case .warning, nil:
      button.title = title

    case .urgent:
      button.attributedTitle = NSAttributedString(
        string: title,
        attributes: [.font: button.font as Any, .foregroundColor: NSColor.systemRed]
      )
    }

    setPulsing(severity == .urgent)
  }

  private func title(for batteryStatus: BatteryStatus) -> String {
    guard let minutesRemaining = batteryStatus.minutesRemaining else {
      return batteryStatus.chargePercentage.formatted(.percent)
    }

    return Duration.seconds(minutesRemaining * 60).formatted(.time(pattern: .hourMinute))
  }

  private func setPulsing(_ isPulsing: Bool) {
    guard let layer = statusItem.button?.layer else {
      return
    }

    guard isPulsing else {
      layer.removeAnimation(forKey: Self.pulseAnimationKey)
      return
    }

    if layer.animation(forKey: Self.pulseAnimationKey) == nil {
      layer.add(Self.pulseAnimation, forKey: Self.pulseAnimationKey)
    }
  }
}

@main
enum BatteryWarning {
  static func main() {
    Agent.run(subsystem: Configuration.subsystem, activationPolicy: .accessory) {
      return try StatusItemManager(
        batteryStatusUpdates: try BatteryStatus.updates(),
        severityThresholds: BatteryStatus.SeverityThresholds(
          warningThresholdChargePercentage: Configuration.warningThresholdChargePercentage,
          urgentWarningThresholdMinutesRemaining: Configuration.urgentWarningThresholdMinutesRemaining
        ),
        urgentWarningSoundFileURL: URL(filePath: Configuration.urgentWarningSoundFilePath)
      )
    }
  }
}
