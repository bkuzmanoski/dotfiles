// Shared: DistributedIPC FileDescriptor Log ProcessSignals SingleInstanceLock

import AppKit
import System

enum AgentCommandLaunchBehavior: Sendable {
  case launchOnly
  case performAfterLaunch
}

protocol AgentCommand: RawRepresentable<String>, CaseIterable, Equatable, Sendable {
  var launchBehavior: AgentCommandLaunchBehavior { get }
}

extension AgentCommand {
  var launchBehavior: AgentCommandLaunchBehavior { .launchOnly }
}

enum NoAgentCommand: AgentCommand {
  var rawValue: String {
    switch self {}
  }

  init?(rawValue: String) {
    return nil
  }
}

enum ToggleAgentCommand: String, AgentCommand {
  case toggle
}

@MainActor
protocol AgentController: AnyObject {
  associatedtype Command: AgentCommand = NoAgentCommand

  func handleCommand(_ command: Command)
  func invalidate()
  func diagnosticLines() -> [String]
}

extension AgentController {
  func invalidate() {}
}

extension AgentController where Command == NoAgentCommand {
  func handleCommand(_ command: NoAgentCommand) {}
}

@MainActor
enum Agent {
  private enum IPCCommand<Command: AgentCommand>: Equatable {
    case custom(Command)
    case printLog
    case quit

    static var allRawValues: [String] { Command.allCases.map(\.rawValue) + ["print-log", "quit"] }

    var rawValue: String {
      switch self {
      case .custom(let command): command.rawValue
      case .printLog: "print-log"
      case .quit: "quit"
      }
    }

    init?(rawValue: String) {
      let normalized = rawValue.lowercased()

      switch normalized {
      case "print-log":
        self = .printLog

      case "quit":
        self = .quit

      default:
        guard let command = Command(rawValue: normalized) else {
          return nil
        }

        self = .custom(command)
      }
    }
  }

  @MainActor
  private final class AppDelegate<Controller: AgentController>: NSObject, NSApplicationDelegate {
    private let startDate = Date.now
    private let initialCommand: Controller.Command?
    private let makeController: @MainActor () throws -> Controller
    private var controller: Controller?

    init(
      initialCommand: Controller.Command?,
      makeController: @escaping @MainActor () throws -> Controller
    ) {
      self.initialCommand = initialCommand
      self.makeController = makeController

      super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
      let controller: Controller

      do {
        controller = try makeController()
      } catch {
        Log.error(error.localizedDescription)
        exit(EXIT_FAILURE)
      }

      self.controller = controller

      if let initialCommand {
        controller.handleCommand(initialCommand)
      }
    }

    func applicationWillTerminate(_ notification: Notification) {
      controller?.invalidate()
      self.controller = nil
    }

    func handleIPCCommand(_ ipcCommand: IPCCommand<Controller.Command>) {
      switch ipcCommand {
      case .custom(let command):
        controller?.handleCommand(command)

      case .printLog:
        guard let controller else {
          return
        }

        let lines =
          [
            "Diagnostic report:",
            "  Started: \(startDate.formatted(.dateTime))"
          ] + controller.diagnosticLines().map { "  \($0)" }

        Log.info(lines.joined(separator: "\n"))

      case .quit:
        NSApplication.shared.terminate(nil)
      }
    }
  }

  static func run<Controller: AgentController>(
    subsystem: String,
    activationPolicy: NSApplication.ActivationPolicy,
    makeController: @escaping @MainActor () throws -> Controller
  ) -> Never {
    // Validate arguments before taking the lock so a malformed command doesn't launch a new instance.
    let ipcCommand = parseIPCCommand(Controller.Command.self)

    let singleInstanceLock: SingleInstanceLock

    do {
      singleInstanceLock = try SingleInstanceLock(subsystem: subsystem)

    } catch SingleInstanceLock.Error.instanceAlreadyRunning {
      guard let ipcCommand else {
        FileDescriptor.standardError.writeLine("Already running.\n\n\(usageDescription(for: Controller.Command.self))")
        exit(EX_USAGE)
      }

      sendIPCCommand(ipcCommand, subsystem: subsystem)

    } catch {
      FileDescriptor.standardError.writeLine(error.localizedDescription)
      exit(EXIT_FAILURE)
    }

    let initialCommand: Controller.Command?

    switch ipcCommand {
    case .custom(let command):
      switch command.launchBehavior {
      case .launchOnly:
        initialCommand = nil

      case .performAfterLaunch:
        initialCommand = command
      }

    case .printLog:
      printLogFile(subsystem: subsystem, isRunning: false)

    case .quit:
      FileDescriptor.standardError.writeLine("Not running.")
      exit(EXIT_SUCCESS)

    case nil:
      initialCommand = nil
    }

    if isatty(FileDescriptor.standardOutput.rawValue) == 0 {
      do {
        try Log.redirectOutput(to: logFilePath(subsystem: subsystem))
      } catch {
        Log.error("Failed to redirect output: \(error.localizedDescription)")
      }
    }

    let delegate = AppDelegate(initialCommand: initialCommand, makeController: makeController)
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

        DistributedIPC.observe(subsystem: subsystem) { rawCommand in
          guard let ipcCommand = IPCCommand<Controller.Command>(rawValue: rawCommand) else {
            return
          }

          delegate.handleIPCCommand(ipcCommand)
        }
      }
    }

    withExtendedLifetime(singleInstanceLock) {
      withExtendedLifetime(delegate) {
        application.run()
      }
    }

    exit(EXIT_SUCCESS)
  }

  private static func observeProcessSignals() async {
    for await _ in ProcessSignals.signals(SIGINT, SIGTERM, SIGHUP) {
      NSApplication.shared.terminate(nil)
    }
  }

  private static func parseIPCCommand<Command: AgentCommand>(_ commandType: Command.Type) -> IPCCommand<Command>? {
    let arguments = CommandLine.arguments.dropFirst()

    guard let argument = arguments.first else {
      return nil
    }

    guard arguments.dropFirst().isEmpty else {
      FileDescriptor.standardError.writeLine("Too many arguments.\n\n\(usageDescription(for: commandType))")
      exit(EX_USAGE)
    }

    guard let ipcCommand = IPCCommand<Command>(rawValue: argument) else {
      FileDescriptor.standardError.writeLine("Unknown command.\n\n\(usageDescription(for: commandType))")
      exit(EX_USAGE)
    }

    return ipcCommand
  }

  private static func sendIPCCommand<Command: AgentCommand>(
    _ ipcCommand: IPCCommand<Command>,
    subsystem: String
  ) -> Never {
    DistributedIPC.send(ipcCommand.rawValue, subsystem: subsystem)

    if ipcCommand == .printLog {
      Thread.sleep(forTimeInterval: 0.2)
      printLogFile(subsystem: subsystem, isRunning: true)
    }

    exit(EXIT_SUCCESS)
  }

  private static func printLogFile(subsystem: String, isRunning: Bool) -> Never {
    let logFilePath = logFilePath(subsystem: subsystem)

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

  private static func usageDescription<Command: AgentCommand>(for commandType: Command.Type) -> String {
    let ipcCommandNames = IPCCommand<Command>.allRawValues.joined(separator: "|")
    return "Usage: \(ProcessInfo.processInfo.processName) [\(ipcCommandNames)]"
  }

  private static func logFilePath(subsystem: String) -> FilePath {
    return FilePath(URL.temporaryDirectory.appending(path: "\(subsystem).log").path(percentEncoded: false))
  }
}
