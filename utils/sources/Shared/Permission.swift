import ApplicationServices
import Foundation

enum Permission {
  case inputMonitoring
  case screenAndSystemAudioRecording
  case systemAndAppProtectionOverride

  struct NotGrantedError: Error, LocalizedError {
    let permission: Permission

    var errorDescription: String? {
      switch permission {
      case .inputMonitoring, .screenAndSystemAudioRecording: "\(permission.name) permission not granted."
      case .systemAndAppProtectionOverride: "\(permission.name) permission not granted for all apps."
      }
    }
  }

  var name: String {
    switch self {
    case .inputMonitoring: "Input Monitoring"
    case .screenAndSystemAudioRecording: "Screen & System Audio Recording"
    case .systemAndAppProtectionOverride: "System & App Protection Override"
    }
  }

  var isGranted: Bool {
    switch self {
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

  func ensureGranted() throws(NotGrantedError) {
    if !isGranted {
      throw NotGrantedError(permission: self)
    }
  }
}
