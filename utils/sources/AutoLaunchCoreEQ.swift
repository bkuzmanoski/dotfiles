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
private final class ApplicationManager {
  private enum Action {
    case launch
    case quit
  }

  private struct PendingAction {
    let action: Action
    let task: Task<Void, Never>
  }

  private enum State {
    case active(defaultAudioDeviceObserver: DefaultAudioDeviceObserver)
    case invalidated
  }

  private static var isApplicationRunning: Bool {
    !NSRunningApplication.runningApplications(withBundleIdentifier: Configuration.applicationBundleIdentifier).isEmpty
  }

  private let startDate = Date.now
  private var state: State = .invalidated
  private var defaultOutputDevice: AudioDevice?
  private var defaultOutputDeviceName: String?
  private var isTargetDeviceDefaultOutput = false
  private var pendingAction: PendingAction?

  init() {
    let defaultAudioDeviceObserver = DefaultAudioDeviceObserver(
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

    self.state = .active(defaultAudioDeviceObserver: defaultAudioDeviceObserver)
  }

  isolated deinit {
    invalidate()
  }

  func invalidate() {
    guard case .active(let defaultAudioDeviceObserver) = state else {
      return
    }

    defaultAudioDeviceObserver.invalidate()
    cancelPendingAction()

    self.state = .invalidated
  }

  func logDiagnosticReport() {
    Log.info(
      """
      Diagnostic report:
        Started: \(startDate.formatted(.dateTime))
        Default output device: \(defaultOutputDevice.map { "\(defaultOutputDeviceName ?? "<unknown>") (\($0.id))" } ?? "<none>")
        Target device is default output: \(isTargetDeviceDefaultOutput)
        Application running: \(Self.isApplicationRunning)
        Pending action: \(pendingAction.map { "\($0.action)" } ?? "<none>")
      """
    )
  }

  private func handleDefaultOutputDeviceChange(_ defaultOutputDevice: AudioDevice?) throws(AudioDevice.Error) {
    let defaultOutputDeviceName = try defaultOutputDevice?.name

    self.defaultOutputDevice = defaultOutputDevice
    self.defaultOutputDeviceName = defaultOutputDeviceName

    let isTargetDeviceDefaultOutput =
      defaultOutputDeviceName?.localizedCaseInsensitiveContains(Configuration.targetDeviceNameSubstring) == true

    guard isTargetDeviceDefaultOutput != self.isTargetDeviceDefaultOutput else {
      return
    }

    self.isTargetDeviceDefaultOutput = isTargetDeviceDefaultOutput

    cancelPendingAction()

    if isTargetDeviceDefaultOutput {
      scheduleAction(.launch, after: Configuration.launchDelay)
    } else {
      scheduleAction(.quit, after: Configuration.quitDelay)
    }
  }

  private func scheduleAction(_ action: Action, after delay: Duration) {
    self.pendingAction = PendingAction(
      action: action,
      task: Task { [weak self] in
        do {
          try await Task.sleep(for: delay)
        } catch {
          return
        }

        guard !Task.isCancelled, self != nil else {
          return
        }

        self?.pendingAction = nil

        await Self.perform(action)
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

  private static func perform(_ action: Action) async {
    switch action {
    case .launch: await launchApplication()
    case .quit: quitApplication()
    }
  }

  private static func launchApplication() async {
    guard !isApplicationRunning else {
      return
    }

    guard
      let applicationURL = NSWorkspace.shared.urlForApplication(
        withBundleIdentifier: Configuration.applicationBundleIdentifier
      )
    else {
      Log.error("Application with bundle identifier \(Configuration.applicationBundleIdentifier) not found.")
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

  private static func quitApplication() {
    for application in NSRunningApplication.runningApplications(
      withBundleIdentifier: Configuration.applicationBundleIdentifier
    ) where !application.terminate() {
      Log.error("Failed to quit application.")
    }
  }
}

@MainActor
private final class AppDelegate: NSObject, AgentDelegate {
  private var applicationManager: ApplicationManager?

  func applicationDidFinishLaunching(_ notification: Notification) {
    self.applicationManager = ApplicationManager()
  }

  func applicationWillTerminate(_ notification: Notification) {
    // Tear down synchronously before exit as an in-flight observation task can retain the manager past `= nil` and
    // defer `deinit`.
    applicationManager?.invalidate()
    self.applicationManager = nil
  }

  func handleIPCCommand(_ ipcCommand: IPCCommand) {
    switch ipcCommand {
    case .printLog: applicationManager?.logDiagnosticReport()
    case .quit: NSApplication.shared.terminate(nil)
    }
  }
}

private enum IPCCommand: String, AgentIPCCommand {
  case printLog = "print-log"
  case quit
}

@main
enum AutoLaunchCoreEQ {
  static func main() {
    Agent.run(subsystem: Configuration.subsystem, activationPolicy: .prohibited) {
      AppDelegate()
    }
  }
}
