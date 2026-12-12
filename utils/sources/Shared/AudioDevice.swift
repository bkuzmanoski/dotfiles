// Shared: Log OSStatus

import CoreAudio
import Foundation

struct AudioDevice: Equatable, Sendable {
  enum DefaultDeviceKind: CustomStringConvertible {
    case input
    case output
    case systemOutput

    var description: String {
      switch self {
      case .input: "Input"
      case .output: "Output"
      case .systemOutput: "System Output"
      }
    }

    fileprivate var selector: AudioObjectPropertySelector {
      switch self {
      case .input: kAudioHardwarePropertyDefaultInputDevice
      case .output: kAudioHardwarePropertyDefaultOutputDevice
      case .systemOutput: kAudioHardwarePropertyDefaultSystemOutputDevice
      }
    }
  }

  struct TransportType: RawRepresentable {
    static let unknown = TransportType(rawValue: kAudioDeviceTransportTypeUnknown)

    let rawValue: UInt32

    var isBluetooth: Bool {
      rawValue == kAudioDeviceTransportTypeBluetooth || rawValue == kAudioDeviceTransportTypeBluetoothLE
    }
  }

  enum Error: Swift.Error, LocalizedError {
    case failedToDetermineDefaultDevice(DefaultDeviceKind, status: OSStatus)
    case missingPropertyValue(String, deviceID: AudioDeviceID)
    case invalidPropertyValue(String, deviceID: AudioDeviceID)
    case failedToReadProperty(String, deviceID: AudioDeviceID, status: OSStatus)
    case failedToWriteProperty(String, deviceID: AudioDeviceID, status: OSStatus)
    case failedToObservePropertyChanges(String, deviceID: AudioDeviceID?, status: OSStatus)
    case failedToRemovePropertyListener(String, deviceID: AudioDeviceID?, status: OSStatus)

    var errorDescription: String? {
      switch self {
      case .failedToDetermineDefaultDevice(let defaultDeviceKind, let status):
        "Failed to determine the default \(defaultDeviceKind) device: \(status.statusDescription)"

      case .missingPropertyValue(let propertyName, let deviceID):
        "Device '\(deviceID)' did not return a value for \(propertyName)."

      case .invalidPropertyValue(let propertyName, let deviceID):
        "Device '\(deviceID)' returned an invalid value for \(propertyName)."

      case .failedToReadProperty(let propertyName, let deviceID, let status):
        "Failed to read \(propertyName) for device '\(deviceID)': \(status.statusDescription)"

      case .failedToWriteProperty(let propertyName, let deviceID, let status):
        "Failed to write \(propertyName) for device '\(deviceID)': \(status.statusDescription)"

      case .failedToObservePropertyChanges(let propertyName, let deviceID, let status):
        "Failed to observe \(propertyName) changes\(Self.deviceSuffix(for: deviceID)): \(status.statusDescription)"

      case .failedToRemovePropertyListener(let propertyName, let deviceID, let status):
        "Failed to remove property listener for \(propertyName) changes\(Self.deviceSuffix(for: deviceID)): \(status.statusDescription)"
      }
    }

    private static func deviceSuffix(for deviceID: AudioDeviceID?) -> String {
      return deviceID.map { " for device '\($0)'" } ?? ""
    }
  }

  private static let systemObjectID = AudioObjectID(kAudioObjectSystemObject)

  let id: AudioDeviceID

  var name: String {
    get throws(Error) {
      let name: Unmanaged<CFString>? = try readProperty(kAudioObjectPropertyName, named: "name", initialValue: nil)

      guard let name else {
        throw Error.missingPropertyValue("name", deviceID: id)
      }

      return name.takeRetainedValue() as String
    }
  }

  var transportType: TransportType {
    get throws(Error) {
      guard Self.hasProperty(kAudioDevicePropertyTransportType, of: id) else {
        return .unknown
      }

      let rawValue = try readProperty(
        kAudioDevicePropertyTransportType,
        named: "transport type",
        initialValue: kAudioDeviceTransportTypeUnknown
      )

      return TransportType(rawValue: rawValue)
    }
  }

  var nominalSampleRate: Double {
    get throws(Error) {
      let sampleRate = try readProperty(
        kAudioDevicePropertyNominalSampleRate,
        named: "nominal sample rate",
        initialValue: 0.0
      )

      guard sampleRate.isFinite, sampleRate > 0 else {
        throw Error.invalidPropertyValue("nominal sample rate", deviceID: id)
      }

      return sampleRate
    }
  }

  var bufferFrameSize: UInt32 {
    get throws(Error) {
      let bufferFrameSize = try readProperty(
        kAudioDevicePropertyBufferFrameSize,
        named: "buffer frame size",
        initialValue: UInt32(0)
      )

      guard bufferFrameSize > 0 else {
        throw Error.invalidPropertyValue("buffer frame size", deviceID: id)
      }

      return bufferFrameSize
    }
  }

  var bufferFrameSizeRange: ClosedRange<UInt32>? {
    get throws(Error) {
      guard Self.hasProperty(kAudioDevicePropertyBufferFrameSizeRange, of: id) else {
        return nil
      }

      let frameSizeRange = try readProperty(
        kAudioDevicePropertyBufferFrameSizeRange,
        named: "buffer frame size range",
        initialValue: AudioValueRange()
      )

      guard
        frameSizeRange.mMinimum.isFinite,
        frameSizeRange.mMaximum.isFinite,
        frameSizeRange.mMinimum >= 1,
        frameSizeRange.mMaximum >= frameSizeRange.mMinimum,
        frameSizeRange.mMaximum <= Double(UInt32.max)
      else {
        throw Error.invalidPropertyValue("buffer frame size range", deviceID: id)
      }

      let minimumFrameSize = UInt32(frameSizeRange.mMinimum.rounded(.up))
      let maximumFrameSize = UInt32(frameSizeRange.mMaximum.rounded(.down))

      guard minimumFrameSize <= maximumFrameSize else {
        throw Error.invalidPropertyValue("buffer frame size range", deviceID: id)
      }

      return minimumFrameSize...maximumFrameSize
    }
  }

  var isRunningSomewhere: Bool {
    get throws(Error) {
      let isRunningSomewhere = try readProperty(
        kAudioDevicePropertyDeviceIsRunningSomewhere,
        named: "running state",
        initialValue: UInt32(0)
      )
      return isRunningSomewhere != 0
    }
  }

  static func defaultDevice(_ kind: DefaultDeviceKind) throws(Error) -> AudioDevice? {
    var deviceID = kAudioDeviceUnknown

    let status = readProperty(kind.selector, of: systemObjectID, into: &deviceID)

    guard status == kAudioHardwareNoError else {
      throw Error.failedToDetermineDefaultDevice(kind, status: status)
    }

    return deviceID != kAudioDeviceUnknown ? AudioDevice(id: deviceID) : nil
  }

  static func defaultDeviceChanges(
    for kind: DefaultDeviceKind,
    dispatchQueue: DispatchQueue = .main
  ) throws(Error) -> AsyncStream<Void> {
    return try observeProperty(
      for: kind.selector,
      propertyName: "default \(kind) device",
      dispatchQueue: dispatchQueue,
      readValue: {}
    )
  }

  static func serviceRestarts(dispatchQueue: DispatchQueue = .main) throws(Error) -> AsyncStream<Void> {
    return try observeProperty(
      for: kAudioHardwarePropertyServiceRestarted,
      propertyName: "audio service restart",
      dispatchQueue: dispatchQueue,
      emitInitialValue: false,
      readValue: {}
    )
  }

  func setBufferFrameSize(_ frameSize: UInt32) throws(Error) {
    try writeProperty(kAudioDevicePropertyBufferFrameSize, named: "buffer frame size", value: frameSize)
  }

  func nominalSampleRateUpdates(dispatchQueue: DispatchQueue = .main) throws(Error) -> AsyncStream<Double> {
    return try Self.observeProperty(
      for: kAudioDevicePropertyNominalSampleRate,
      of: id,
      propertyName: "nominal sample rate",
      dispatchQueue: dispatchQueue,
      readValue: { try self.nominalSampleRate }
    )
  }

  func bufferFrameSizeUpdates(dispatchQueue: DispatchQueue = .main) throws(Error) -> AsyncStream<UInt32> {
    return try Self.observeProperty(
      for: kAudioDevicePropertyBufferFrameSize,
      of: id,
      propertyName: "buffer frame size",
      dispatchQueue: dispatchQueue,
      readValue: { try self.bufferFrameSize }
    )
  }

  private func readProperty<Value: BitwiseCopyable>(
    _ selector: AudioObjectPropertySelector,
    named propertyName: String,
    initialValue: Value
  ) throws(Error) -> Value {
    var value = initialValue

    let status = Self.readProperty(selector, of: id, into: &value)

    guard status == kAudioHardwareNoError else {
      throw Error.failedToReadProperty(propertyName, deviceID: id, status: status)
    }

    return value
  }

  private func writeProperty<Value: BitwiseCopyable>(
    _ selector: AudioObjectPropertySelector,
    named propertyName: String,
    value: Value
  ) throws(Error) {
    let status = Self.writeProperty(selector, of: id, value: value)

    guard status == kAudioHardwareNoError else {
      throw Error.failedToWriteProperty(propertyName, deviceID: id, status: status)
    }
  }

  private static func propertyAddress(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
    return AudioObjectPropertyAddress(
      mSelector: selector,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
  }

  private static func hasProperty(_ selector: AudioObjectPropertySelector, of objectID: AudioObjectID) -> Bool {
    var address = propertyAddress(selector)
    return AudioObjectHasProperty(objectID, &address)
  }

  private static func readProperty<Value: BitwiseCopyable>(
    _ selector: AudioObjectPropertySelector,
    of objectID: AudioObjectID,
    into value: inout Value
  ) -> OSStatus {
    var address = propertyAddress(selector)

    let expectedSize = UInt32(MemoryLayout<Value>.size)

    var size = expectedSize

    let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &value)

    guard status == kAudioHardwareNoError else {
      return status
    }

    return size == expectedSize ? kAudioHardwareNoError : kAudioHardwareBadPropertySizeError
  }

  private static func writeProperty<Value: BitwiseCopyable>(
    _ selector: AudioObjectPropertySelector,
    of objectID: AudioObjectID,
    value: Value
  ) -> OSStatus {
    var address = propertyAddress(selector)

    return withUnsafePointer(to: value) { valuePointer in
      AudioObjectSetPropertyData(objectID, &address, 0, nil, UInt32(MemoryLayout<Value>.size), valuePointer)
    }
  }

  private static func observeProperty<Value: Sendable>(
    for selector: AudioObjectPropertySelector,
    of deviceID: AudioDeviceID? = nil,
    propertyName: String,
    dispatchQueue: DispatchQueue,
    emitInitialValue: Bool = true,
    readValue: @escaping @Sendable () throws -> Value
  ) throws(Error) -> AsyncStream<Value> {
    precondition(dispatchQueue is DispatchSerialQueue, "dispatchQueue must be a serial queue")

    let objectID = deviceID ?? systemObjectID
    let (stream, continuation) = AsyncStream.makeStream(
      of: Value.self,
      bufferingPolicy: .bufferingNewest(1)
    )

    let yieldCurrentValue: @Sendable () -> Void = {
      do {
        continuation.yield(try readValue())

      } catch Error.failedToReadProperty(_, _, let status) where isDisconnectedDevice(status, deviceID: deviceID) {
        return

      } catch {
        Log.error(error.localizedDescription)
      }
    }

    let listener: @Sendable @convention(block) (UInt32, UnsafePointer<AudioObjectPropertyAddress>) -> Void = { _, _ in
      yieldCurrentValue()
    }

    var address = propertyAddress(selector)

    let status = AudioObjectAddPropertyListenerBlock(objectID, &address, dispatchQueue, listener)

    guard status == kAudioHardwareNoError else {
      throw Error.failedToObservePropertyChanges(propertyName, deviceID: deviceID, status: status)
    }

    continuation.onTermination = { [address] _ in
      var address = address

      let status = AudioObjectRemovePropertyListenerBlock(objectID, &address, dispatchQueue, listener)

      if status != kAudioHardwareNoError, !isDisconnectedDevice(status, deviceID: deviceID) {
        Log.error(
          Error.failedToRemovePropertyListener(propertyName, deviceID: deviceID, status: status).localizedDescription
        )
      }
    }

    if emitInitialValue {
      dispatchQueue.async {
        yieldCurrentValue()
      }
    }

    return stream
  }

  private static func isDisconnectedDevice(_ status: OSStatus, deviceID: AudioDeviceID?) -> Bool {
    return deviceID != nil && status == kAudioHardwareBadObjectError
  }
}
