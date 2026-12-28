// Shared: Log PrivateFramework

import ApplicationServices
import Foundation

private struct TCCFramework: Sendable {
  enum Service: CaseIterable, Sendable {
    case systemPolicyAllFiles

    fileprivate var symbolName: String {
      switch self {
      case .systemPolicyAllFiles: "kTCCServiceSystemPolicyAllFiles"
      }
    }
  }

  enum AccessStatus: CInt {
    case granted = 0
    case denied = 1
    case undetermined = 2
  }

  private typealias TCCAccessPreflight =
    @Sendable @convention(c) (_ service: CFString, _ options: CFDictionary?) -> CInt

  private let tccAccessPreflight: TCCAccessPreflight
  private let serviceIdentifiers: [Service: String]

  init() throws(PrivateFramework.Error) {
    let framework = try PrivateFramework(named: "TCC")
    var serviceIdentifiers: [Service: String] = [:]

    for service in Service.allCases {
      let identifier: CFString = try framework.constant(named: service.symbolName)
      serviceIdentifiers[service] = identifier as String
    }

    self.tccAccessPreflight = try framework.symbol(named: "TCCAccessPreflight")
    self.serviceIdentifiers = serviceIdentifiers
  }

  func accessStatus(for service: Service) -> AccessStatus? {
    guard let serviceIdentifier = serviceIdentifiers[service] else {
      return nil
    }

    return AccessStatus(rawValue: tccAccessPreflight(serviceIdentifier as CFString, nil))
  }
}

enum Permission {
  case fullDiskAccess
  case inputMonitoring
  case screenAndSystemAudioRecording
  case systemAndAppProtectionOverride

  struct NotGrantedError: Error, LocalizedError {
    let permission: Permission

    var errorDescription: String? {
      switch permission {
      case .fullDiskAccess, .inputMonitoring, .screenAndSystemAudioRecording:
        "\(permission.name) permission not granted."

      case .systemAndAppProtectionOverride:
        "\(permission.name) permission not granted for all apps."
      }
    }
  }

  var name: String {
    switch self {
    case .fullDiskAccess: "Full Disk Access"
    case .inputMonitoring: "Input Monitoring"
    case .screenAndSystemAudioRecording: "Screen & System Audio Recording"
    case .systemAndAppProtectionOverride: "System & App Protection Override"
    }
  }

  var isGranted: Bool {
    switch self {
    case .fullDiskAccess:
      Self.tccFramework?.accessStatus(for: .systemPolicyAllFiles) == .granted

    case .inputMonitoring:
      CGPreflightListenEventAccess()

    case .screenAndSystemAudioRecording:
      CGPreflightScreenCaptureAccess()

    case .systemAndAppProtectionOverride:
      AXIsProcessTrustedWithOptions(
        [kAXTrustedCheckOptionTargetBundleIdentifier: kAXTrustedCheckTargetAllApplications] as CFDictionary
      )
    }
  }

  var diagnosticLine: String { "\(name) permission: \(isGranted ? "Granted" : "Not granted")" }

  private static let tccFramework: TCCFramework? = {
    do {
      return try TCCFramework()
    } catch {
      Log.error("Failed to load TCC framework: \(error.localizedDescription)")
      return nil
    }
  }()

  func ensureGranted() throws(NotGrantedError) {
    if !isGranted {
      throw NotGrantedError(permission: self)
    }
  }
}
