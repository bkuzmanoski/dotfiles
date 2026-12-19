// Shared: Agent AudioDevice DefaultAudioDeviceObserver Log

import AppKit

private enum Configuration {
  static let subsystem = "industries.britown.AutoLaunchCoreEQ"
  static let targetDeviceNameSubstring = "AirPods Pro"
  static let applicationBundleIdentifier = "com.andreypudov.coreeq"
  static let launchDelay: Duration = .seconds(3)
  static let quitDelay: Duration = .seconds(10)
}

@MainActor
private final class ApplicationManager: AgentController {
  private enum Action {
    case launch
    case quit
  }

  private struct PendingAction {
    let action: Action
    let task: Task<Void, Never>
  }

  private let targetDeviceNameSubstring: String
  private let applicationBundleIdentifier: String
  private let launchDelay: Duration
  private let quitDelay: Duration
  private var defaultOutputDevice: AudioDevice?
  private var defaultOutputDeviceName: String?
  private var isTargetDeviceDefaultOutput = false
  private var pendingAction: PendingAction?
  private var defaultAudioDeviceObserver: DefaultAudioDeviceObserver?

  init(
    targetDeviceNameSubstring: String,
    applicationBundleIdentifier: String,
    launchDelay: Duration,
    quitDelay: Duration
  ) {
    self.targetDeviceNameSubstring = targetDeviceNameSubstring
    self.applicationBundleIdentifier = applicationBundleIdentifier
    self.launchDelay = launchDelay
    self.quitDelay = quitDelay
    self.defaultAudioDeviceObserver = DefaultAudioDeviceObserver(
      kind: .output,
      onServiceRestart: {
        Log.info("Core Audio service restarted. Resetting default output device observation.")
      },
      onFailure: { [weak self] in
        self?.defaultOutputDevice = nil
        self?.defaultOutputDeviceName = nil
      },
      onChange: { [weak self] defaultOutputDevice in
        try self?.handleDefaultOutputDeviceChange(defaultOutputDevice)
      }
    )
  }

  isolated deinit {
    pendingAction?.task.cancel()
  }

  func diagnosticLines() -> [String] {
    return [
      "Default output device: \(defaultOutputDevice.map { "\(defaultOutputDeviceName ?? "<unknown>") (\($0.id))" } ?? "<none>")",
      "Target device is default output: \(isTargetDeviceDefaultOutput)",
      "Application running: \(Self.isApplicationRunning(bundleIdentifier: applicationBundleIdentifier))",
      "Pending action: \(pendingAction.map { "\($0.action)" } ?? "<none>")"
    ]
  }

  private func handleDefaultOutputDeviceChange(_ defaultOutputDevice: AudioDevice?) throws(AudioDevice.Error) {
    let defaultOutputDeviceName = try defaultOutputDevice?.name

    self.defaultOutputDevice = defaultOutputDevice
    self.defaultOutputDeviceName = defaultOutputDeviceName

    let isTargetDeviceDefaultOutput =
      defaultOutputDeviceName?.localizedCaseInsensitiveContains(targetDeviceNameSubstring) == true

    guard isTargetDeviceDefaultOutput != self.isTargetDeviceDefaultOutput else {
      return
    }

    self.isTargetDeviceDefaultOutput = isTargetDeviceDefaultOutput

    cancelPendingAction()

    if isTargetDeviceDefaultOutput {
      scheduleAction(.launch, after: launchDelay)
    } else {
      scheduleAction(.quit, after: quitDelay)
    }
  }

  private func scheduleAction(_ action: Action, after delay: Duration) {
    self.pendingAction = PendingAction(
      action: action,
      task: Task { [weak self, applicationBundleIdentifier] in
        do {
          try await Task.sleep(for: delay)
        } catch {
          return
        }

        guard !Task.isCancelled, self != nil else {
          return
        }

        self?.pendingAction = nil

        await Self.perform(action, applicationBundleIdentifier: applicationBundleIdentifier)
      }
    )
  }

  private func cancelPendingAction() {
    guard let pendingAction else {
      return
    }

    pendingAction.task.cancel()

    self.pendingAction = nil
  }

  private static func perform(_ action: Action, applicationBundleIdentifier: String) async {
    switch action {
    case .launch: await launchApplication(bundleIdentifier: applicationBundleIdentifier)
    case .quit: quitApplication(bundleIdentifier: applicationBundleIdentifier)
    }
  }

  private static func isApplicationRunning(bundleIdentifier: String) -> Bool {
    return !NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).isEmpty
  }

  private static func launchApplication(bundleIdentifier: String) async {
    guard !isApplicationRunning(bundleIdentifier: bundleIdentifier) else {
      return
    }

    guard let applicationURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) else {
      Log.error("Application with bundle identifier \(bundleIdentifier) not found.")
      return
    }

    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = false

    do {
      try await NSWorkspace.shared.openApplication(at: applicationURL, configuration: configuration)
    } catch {
      Log.error("Failed to launch application: \(error.localizedDescription)")
    }
  }

  private static func quitApplication(bundleIdentifier: String) {
    for application in NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
    where !application.terminate() {
      Log.error("Failed to quit application.")
    }
  }
}

@main
enum AutoLaunchCoreEQ {
  static func main() {
    Agent.run(subsystem: Configuration.subsystem, activationPolicy: .prohibited) {
      return ApplicationManager(
        targetDeviceNameSubstring: Configuration.targetDeviceNameSubstring,
        applicationBundleIdentifier: Configuration.applicationBundleIdentifier,
        launchDelay: Configuration.launchDelay,
        quitDelay: Configuration.quitDelay
      )
    }
  }
}
