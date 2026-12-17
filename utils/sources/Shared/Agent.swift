// Shared: FileDescriptor Log ProcessSignals SingleInstanceLock

import AppKit
import System

protocol AgentIPCCommand: RawRepresentable<String>, CaseIterable, Equatable, Sendable {
  static var printLog: Self { get }
  static var quit: Self { get }
}

@MainActor
protocol AgentDelegate: NSApplicationDelegate, Sendable {
  associatedtype IPCCommand: AgentIPCCommand

  func handleIPCCommand(_ ipcCommand: IPCCommand)
}

@MainActor
enum Agent {
  private static let notificationUserInfoKey = "command"

  static func run<Delegate: AgentDelegate>(
    subsystem: String,
    activationPolicy: NSApplication.ActivationPolicy,
    makeDelegate: () -> Delegate
  ) -> Never {
    // Validate arguments before taking the lock so a malformed command doesn't launch a new instance.
    let ipcCommand = parseIPCCommand(Delegate.IPCCommand.self)

    let singleInstanceLock: SingleInstanceLock

    do {
      singleInstanceLock = try SingleInstanceLock(path: temporaryFilePath(subsystem: subsystem, pathExtension: "lock"))

    } catch SingleInstanceLock.Error.instanceAlreadyRunning {
      guard let ipcCommand else {
        FileDescriptor.standardError.writeLine("Already running.\n\n\(usageDescription(for: Delegate.IPCCommand.self))")
        exit(EX_USAGE)
      }

      sendIPCCommand(ipcCommand, subsystem: subsystem)

    } catch {
      FileDescriptor.standardError.writeLine(error.localizedDescription)
      exit(EXIT_FAILURE)
    }

    switch ipcCommand {
    case .printLog:
      printLogFile(subsystem: subsystem, isRunning: false)

    case .quit:
      FileDescriptor.standardError.writeLine("Not running.")
      exit(EXIT_SUCCESS)

    default:
      // Any other command (e.g. `toggle`) launches a new instance; the Raycast toggle scripts rely on this.
      break
    }

    if isatty(FileDescriptor.standardOutput.rawValue) == 0 {
      do {
        try Log.redirectOutput(to: temporaryFilePath(subsystem: subsystem, pathExtension: "log"))
      } catch {
        Log.error("Failed to redirect output: \(error.localizedDescription)")
      }
    }

    let delegate = makeDelegate()
    let application = NSApplication.shared
    application.delegate = delegate
    application.setActivationPolicy(activationPolicy)

    // Register signal and IPC observers synchronously on launch via `addObserver` + `Task.immediate`; awaiting
    // `NotificationCenter.notifications(named:)` instead hops through the cooperative executor and can miss signals or
    // IPC commands arriving on the first main-queue turn after launch.
    NotificationCenter.default.addObserver(
      forName: NSApplication.didFinishLaunchingNotification,
      object: application,
      queue: nil
    ) { _ in
      MainActor.assumeIsolated {
        Task.immediate {
          await observeProcessSignals()
        }

        Task.immediate {
          await observeIPCCommands(for: delegate, subsystem: subsystem)
        }
      }
    }

    withExtendedLifetime((singleInstanceLock, delegate)) {
      application.run()
    }

    exit(EXIT_SUCCESS)
  }

  private static func observeProcessSignals() async {
    for await _ in ProcessSignals.signals(SIGINT, SIGTERM, SIGHUP) {
      NSApplication.shared.terminate(nil)
    }
  }

  private static func observeIPCCommands<Delegate: AgentDelegate>(for delegate: Delegate, subsystem: String) async {
    for await notification in DistributedNotificationCenter.default().notifications(
      named: notificationName(subsystem: subsystem)
    ) {
      guard
        let userInfo = notification.userInfo,
        let ipcCommandRawValue = userInfo[notificationUserInfoKey] as? String,
        let ipcCommand = Delegate.IPCCommand(rawValue: ipcCommandRawValue.lowercased())
      else {
        continue
      }

      delegate.handleIPCCommand(ipcCommand)
    }
  }

  private static func parseIPCCommand<IPCCommand: AgentIPCCommand>(_ ipcCommandType: IPCCommand.Type) -> IPCCommand? {
    let arguments = CommandLine.arguments.dropFirst()

    guard let argument = arguments.first else {
      return nil
    }

    guard arguments.dropFirst().isEmpty else {
      FileDescriptor.standardError.writeLine("Too many arguments.\n\n\(usageDescription(for: ipcCommandType))")
      exit(EX_USAGE)
    }

    guard let ipcCommand = IPCCommand(rawValue: argument.lowercased()) else {
      FileDescriptor.standardError.writeLine("Unknown command.\n\n\(usageDescription(for: ipcCommandType))")
      exit(EX_USAGE)
    }

    return ipcCommand
  }

  private static func sendIPCCommand<IPCCommand: AgentIPCCommand>(
    _ ipcCommand: IPCCommand,
    subsystem: String
  ) -> Never {
    DistributedNotificationCenter.default().postNotificationName(
      notificationName(subsystem: subsystem),
      object: nil,
      userInfo: [notificationUserInfoKey: ipcCommand.rawValue],
      deliverImmediately: true
    )

    if ipcCommand == .printLog {
      Thread.sleep(forTimeInterval: 0.2)
      printLogFile(subsystem: subsystem, isRunning: true)
    }

    exit(EXIT_SUCCESS)
  }

  private static func printLogFile(subsystem: String, isRunning: Bool) -> Never {
    let logFilePath = temporaryFilePath(subsystem: subsystem, pathExtension: "log")

    guard FileManager.default.fileExists(atPath: logFilePath.string) else {
      FileDescriptor.standardError.writeLine("Log file does not exist.")
      exit(EX_NOINPUT)
    }

    if !isRunning {
      FileDescriptor.standardError.writeLine("Not running. Showing log from the last launch.\n")
    }

    FileDescriptor.standardError.writeLine("Log file path: \(logFilePath)\n")

    do {
      let logContents = try String(contentsOfFile: logFilePath.string, encoding: .utf8)

      if logContents.isEmpty {
        FileDescriptor.standardError.writeLine("<EMPTY>")
      } else {
        _ = try? FileDescriptor.standardOutput.writeAll(logContents.utf8)
      }
    } catch {
      FileDescriptor.standardError.writeLine("Failed to read log file: \(error.localizedDescription)")
      exit(EXIT_FAILURE)
    }

    exit(EXIT_SUCCESS)
  }

  private static func usageDescription<IPCCommand: AgentIPCCommand>(for ipcCommandType: IPCCommand.Type) -> String {
    let ipcCommandNames = ipcCommandType.allCases.map(\.rawValue).joined(separator: "|")
    return "Usage: \(ProcessInfo.processInfo.processName) [\(ipcCommandNames)]"
  }

  private static func notificationName(subsystem: String) -> Notification.Name {
    return Notification.Name("\(subsystem).IPCCommand")
  }

  private static func temporaryFilePath(subsystem: String, pathExtension: String) -> FilePath {
    return FilePath(URL.temporaryDirectory.appending(path: "\(subsystem).\(pathExtension)").path(percentEncoded: false))
  }
}
