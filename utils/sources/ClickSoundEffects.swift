// Shared: Accessibility Agent AudioDevice CGEvent Comparable DefaultAudioDeviceObserver Duration EventTap Log OSStatus

import AVFAudio
import AppKit
import Synchronization

private enum Configuration {
  static let subsystem = "industries.britown.ClickSoundEffects"
  static let soundFileDirectoryPath = "~/.dotfiles/utils/assets"
}

private enum SoundEffect: UInt8, CaseIterable, CustomStringConvertible, Sendable {
  case leftClickDown
  case leftClickUp
  case rightClickDown
  case rightClickUp

  var fileName: String {
    switch self {
    case .leftClickDown: return "left-click-down.wav"
    case .leftClickUp: return "left-click-up.wav"
    case .rightClickDown: return "right-click-down.wav"
    case .rightClickUp: return "right-click-up.wav"
    }
  }

  var description: String {
    switch self {
    case .leftClickDown: return "Left Click Down"
    case .leftClickUp: return "Left Click Up"
    case .rightClickDown: return "Right Click Down"
    case .rightClickUp: return "Right Click Up"
    }
  }
}

private enum AlertVolume {
  static let settingsChangedNotificationName = Notification.Name("com.apple.sound.settingsChangedNotification")

  private static let beepVolumePreferenceKey = "com.apple.sound.beep.volume"
  private static let uiAudioEnabledPreferenceKey = "com.apple.sound.uiaudio.enabled"

  static func currentLinearGain() -> Float {
    if let enabledPreference = CFPreferencesCopyAppValue(
      uiAudioEnabledPreferenceKey as CFString,
      kCFPreferencesAnyApplication
    ) as? NSNumber,
      enabledPreference.intValue == 0
    {
      return 0
    }

    let beepVolume: Double

    if let volumePreference = CFPreferencesCopyAppValue(
      beepVolumePreferenceKey as CFString,
      kCFPreferencesAnyApplication
    ) as? NSNumber {
      beepVolume = volumePreference.doubleValue.clamped(to: 0...1)
    } else {
      beepVolume = 1
    }

    guard beepVolume > 0 else {
      return 0
    }

    // macOS stores `com.apple.sound.beep.volume` as `exp(slider - 1)` for non-zero slider positions.
    // Cubing yields ~-6.5 dB per 25% slider step, matching system alert attenuation.
    return Float(beepVolume * beepVolume * beepVolume)
  }
}

// Sendable planar stereo PCM data decoded or resampled outside the real-time render thread.
private struct AudioSourceBuffer: Sendable {
  enum Error: Swift.Error, LocalizedError {
    case emptyFile
    case invalidFileLength(AVAudioFramePosition)
    case failedToAllocateBuffer
    case unsupportedFormat
    case failedToCreateConverter(fromSampleRate: Double, toSampleRate: Double)
    case failedToConvert(underlyingError: any Swift.Error?)

    var errorDescription: String? {
      switch self {
      case .emptyFile:
        "Audio file is empty."

      case .invalidFileLength(let length):
        "Audio file has invalid frame length: \(length)"

      case .failedToAllocateBuffer:
        "Failed to allocate audio buffer."

      case .unsupportedFormat:
        "Unsupported audio buffer format."

      case .failedToCreateConverter(let fromSampleRate, let toSampleRate):
        "Failed to create audio converter from \(fromSampleRate) Hz to \(toSampleRate) Hz."

      case .failedToConvert(let underlyingError):
        "Failed to convert audio buffer\(underlyingError.map { ": \($0.localizedDescription)" } ?? ".")"
      }
    }
  }

  private static let minimumConverterChunkFrameCount: AVAudioFrameCount = 1024

  let sampleRate: Double
  let frameCount: Int
  let leftChannel: [Float]
  let rightChannel: [Float]

  private init(sampleRate: Double, leftChannel: [Float], rightChannel: [Float]) {
    precondition(sampleRate.isFinite && sampleRate > 0)
    precondition(leftChannel.count == rightChannel.count)

    self.sampleRate = sampleRate
    self.frameCount = leftChannel.count
    self.leftChannel = leftChannel
    self.rightChannel = rightChannel
  }

  static func load(from url: URL) throws -> AudioSourceBuffer {
    let audioFile = try AVAudioFile(forReading: url)
    let processingFormat = audioFile.processingFormat
    let fileLength = audioFile.length

    guard fileLength > 0 else {
      throw Error.emptyFile
    }

    guard let frameCount = AVAudioFrameCount(exactly: fileLength) else {
      throw Error.invalidFileLength(fileLength)
    }

    guard processingFormat.sampleRate.isFinite, processingFormat.sampleRate > 0 else {
      throw Error.unsupportedFormat
    }

    guard let pcmBuffer = AVAudioPCMBuffer(pcmFormat: processingFormat, frameCapacity: frameCount) else {
      throw Error.failedToAllocateBuffer
    }

    try audioFile.read(into: pcmBuffer, frameCount: frameCount)

    return try fromPCMBuffer(pcmBuffer)
  }

  func resampled(to targetSampleRate: Double) throws(Error) -> AudioSourceBuffer {
    guard targetSampleRate.isFinite, targetSampleRate > 0 else {
      throw .failedToCreateConverter(fromSampleRate: sampleRate, toSampleRate: targetSampleRate)
    }

    guard targetSampleRate != sampleRate else {
      return self
    }

    guard
      let sourceFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2),
      let targetFormat = AVAudioFormat(standardFormatWithSampleRate: targetSampleRate, channels: 2),
      let audioConverter = AVAudioConverter(from: sourceFormat, to: targetFormat),
      let inputFrameCount = AVAudioFrameCount(exactly: frameCount),
      let inputBuffer = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: inputFrameCount),
      let inputChannelData = inputBuffer.floatChannelData
    else {
      throw .failedToCreateConverter(fromSampleRate: sampleRate, toSampleRate: targetSampleRate)
    }

    audioConverter.primeMethod = .normal // `.normal` priming for zero-latency output at frame 0.
    inputBuffer.frameLength = inputFrameCount

    leftChannel.withUnsafeBufferPointer { sourceBuffer in
      if let baseAddress = sourceBuffer.baseAddress {
        inputChannelData[0].update(from: baseAddress, count: frameCount)
      }
    }

    rightChannel.withUnsafeBufferPointer { sourceBuffer in
      if let baseAddress = sourceBuffer.baseAddress {
        inputChannelData[1].update(from: baseAddress, count: frameCount)
      }
    }

    let sampleRateRatio = targetSampleRate / sampleRate
    let estimatedFrameCount = (Double(frameCount) * sampleRateRatio).rounded(.up)
    let chunkCapacity = max(
      Self.minimumConverterChunkFrameCount,
      AVAudioFrameCount(min(estimatedFrameCount, Double(AVAudioFrameCount.max)))
    )

    guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: chunkCapacity) else {
      throw .failedToAllocateBuffer
    }

    var leftChannelSamples: [Float] = []
    var rightChannelSamples: [Float] = []

    if let reserveCount = Int(exactly: estimatedFrameCount) {
      leftChannelSamples.reserveCapacity(reserveCount)
      rightChannelSamples.reserveCapacity(reserveCount)
    }

    var didProvideInputData = false

    while true {
      outputBuffer.frameLength = 0

      var conversionError: NSError?

      let conversionStatus = audioConverter.convert(to: outputBuffer, error: &conversionError) { _, inputStatus in
        guard !didProvideInputData else {
          inputStatus.pointee = .endOfStream
          return nil
        }

        didProvideInputData = true
        inputStatus.pointee = .haveData

        return inputBuffer
      }

      guard conversionStatus != .error, conversionError == nil else {
        throw .failedToConvert(underlyingError: conversionError)
      }

      let producedFrameCount = Int(outputBuffer.frameLength)

      if producedFrameCount > 0 {
        guard let outputChannelData = outputBuffer.floatChannelData else {
          throw .unsupportedFormat
        }

        leftChannelSamples.append(
          contentsOf: UnsafeBufferPointer(start: outputChannelData[0], count: producedFrameCount)
        )
        rightChannelSamples.append(
          contentsOf: UnsafeBufferPointer(start: outputChannelData[1], count: producedFrameCount)
        )
      }

      if conversionStatus == .endOfStream || producedFrameCount == 0 {
        break
      }
    }

    guard !leftChannelSamples.isEmpty else {
      throw .failedToConvert(underlyingError: nil)
    }

    return AudioSourceBuffer(
      sampleRate: targetSampleRate,
      leftChannel: leftChannelSamples,
      rightChannel: rightChannelSamples
    )
  }

  private static func fromPCMBuffer(_ pcmBuffer: AVAudioPCMBuffer) throws(Error) -> AudioSourceBuffer {
    let frameCount = Int(pcmBuffer.frameLength)

    guard
      frameCount > 0,
      let channelData = pcmBuffer.floatChannelData,
      pcmBuffer.format.channelCount >= 1
    else {
      throw .unsupportedFormat
    }

    let leftChannel = Array(UnsafeBufferPointer(start: channelData[0], count: frameCount))
    let rightChannel =
      pcmBuffer.format.channelCount >= 2
      ? Array(UnsafeBufferPointer(start: channelData[1], count: frameCount))
      : leftChannel

    return AudioSourceBuffer(
      sampleRate: pcmBuffer.format.sampleRate,
      leftChannel: leftChannel,
      rightChannel: rightChannel
    )
  }
}

// Noncopyable planar stereo sample storage for zero-ARC `Span` mixing on the render thread.
private struct RenderSampleBuffer: ~Copyable {
  let frameCount: Int

  private let leftChannelStorage: UnsafeMutableBufferPointer<Float>
  private let rightChannelStorage: UnsafeMutableBufferPointer<Float>

  init(source: AudioSourceBuffer) {
    let frameCount = source.frameCount
    let leftChannelStorage = UnsafeMutableBufferPointer<Float>.allocate(capacity: frameCount)
    let rightChannelStorage = UnsafeMutableBufferPointer<Float>.allocate(capacity: frameCount)

    _ = leftChannelStorage.initialize(fromContentsOf: source.leftChannel)
    _ = rightChannelStorage.initialize(fromContentsOf: source.rightChannel)

    self.frameCount = frameCount
    self.leftChannelStorage = leftChannelStorage
    self.rightChannelStorage = rightChannelStorage
  }

  deinit {
    leftChannelStorage.deallocate()
    rightChannelStorage.deallocate()
  }

  borrowing func mix(
    fromFrame startFrame: Int,
    destinationOffset: Int = 0,
    frameCount requestedFrameCount: Int,
    intoLeftChannel leftChannelDestination: inout MutableSpan<Float>,
    rightChannel rightChannelDestination: inout MutableSpan<Float>
  ) -> Int {
    let framesToMix = min(requestedFrameCount, frameCount - startFrame)
    let leftChannelSource = leftChannelStorage.span
    let rightChannelSource = rightChannelStorage.span

    for frameIndex in 0..<framesToMix {
      let destinationIndex = destinationOffset + frameIndex

      leftChannelDestination[destinationIndex] += leftChannelSource[startFrame + frameIndex]
      rightChannelDestination[destinationIndex] += rightChannelSource[startFrame + frameIndex]
    }

    return framesToMix
  }
}

private struct RenderSampleBank: ~Copyable {
  let count: Int

  private let storage: UnsafeMutablePointer<RenderSampleBuffer>

  init(sources: [AudioSourceBuffer]) {
    precondition(!sources.isEmpty)

    let count = sources.count
    let storage = UnsafeMutablePointer<RenderSampleBuffer>.allocate(capacity: count)

    for (index, source) in sources.enumerated() {
      storage.advanced(by: index).initialize(to: RenderSampleBuffer(source: source))
    }

    self.count = count
    self.storage = storage
  }

  deinit {
    storage.deinitialize(count: count)
    storage.deallocate()
  }

  borrowing func frameCount(at index: Int) -> Int {
    return storage.advanced(by: index).pointee.frameCount
  }

  borrowing func mix(
    sampleIndex: Int,
    fromFrame startFrame: Int,
    destinationOffset: Int = 0,
    frameCount requestedFrameCount: Int,
    intoLeftChannel leftChannelDestination: inout MutableSpan<Float>,
    rightChannel rightChannelDestination: inout MutableSpan<Float>
  ) -> Int {
    return storage.advanced(by: sampleIndex).pointee.mix(
      fromFrame: startFrame,
      destinationOffset: destinationOffset,
      frameCount: requestedFrameCount,
      intoLeftChannel: &leftChannelDestination,
      rightChannel: &rightChannelDestination
    )
  }
}

private struct PlaybackTrigger: BitwiseCopyable {
  let sampleIndex: UInt8
  let eventTimestampNanoseconds: UInt64
}

// Lock-free SPSC playback trigger ring buffer with independently allocated storage and nonmutating (`borrowing`)
// producer/consumer operations so concurrent access obeys Swift exclusivity rules (SE-0282).
private struct PlaybackTriggerQueue: ~Copyable {
  private let storage: UnsafeMutableBufferPointer<PlaybackTrigger>
  private let indexMask: UInt32
  private let writeIndex = Atomic<UInt32>(0)
  private let readIndex = Atomic<UInt32>(0)

  init(capacity: Int) {
    precondition(
      capacity > 0 && (capacity & (capacity - 1)) == 0,
      "PlaybackTriggerQueue capacity must be a power of two"
    )

    let storage = UnsafeMutableBufferPointer<PlaybackTrigger>.allocate(capacity: capacity)
    storage.initialize(repeating: PlaybackTrigger(sampleIndex: 0, eventTimestampNanoseconds: 0))

    self.storage = storage
    self.indexMask = UInt32(capacity - 1)
  }

  deinit {
    storage.deallocate()
  }

  borrowing func enqueue(_ trigger: PlaybackTrigger) {
    let currentWriteIndex = writeIndex.load(ordering: .relaxed)
    let currentReadIndex = readIndex.load(ordering: .acquiring)

    guard currentWriteIndex &- currentReadIndex < UInt32(storage.count) else {
      return
    }

    storage[Int(currentWriteIndex & indexMask)] = trigger
    writeIndex.store(currentWriteIndex &+ 1, ordering: .releasing)
  }

  borrowing func dequeuePending(_ body: (PlaybackTrigger) -> Void) {
    // Bound dequeues per call to the queue capacity for deterministic real-time execution.
    for _ in 0..<storage.count {
      guard let pendingTrigger = dequeue() else {
        break
      }

      body(pendingTrigger)
    }
  }

  // Must only be called while the output unit is confirmed stopped.
  borrowing func drainAll() -> [PlaybackTrigger] {
    var drainedTriggers: [PlaybackTrigger] = []

    dequeuePending { pendingTrigger in
      drainedTriggers.append(pendingTrigger)
    }

    reset()

    return drainedTriggers
  }

  // Must only be called while the output unit is confirmed stopped.
  borrowing func reset() {
    writeIndex.store(0, ordering: .relaxed)
    readIndex.store(0, ordering: .relaxed)
  }

  private borrowing func dequeue() -> PlaybackTrigger? {
    let currentReadIndex = readIndex.load(ordering: .relaxed)
    let currentWriteIndex = writeIndex.load(ordering: .acquiring)

    guard currentReadIndex != currentWriteIndex else {
      return nil
    }

    let nextTrigger = storage[Int(currentReadIndex & indexMask)]
    readIndex.store(currentReadIndex &+ 1, ordering: .releasing)

    return nextTrigger
  }
}

// Concurrently shared lock-free control state with exclusively nonmutating operations.
private struct RenderControl: ~Copyable {
  let playbackTriggerQueue = PlaybackTriggerQueue(capacity: RenderThreadState.voiceCapacity)

  private let targetGain: Atomic<Float>

  init(initialGain: Float) {
    self.targetGain = Atomic(initialGain)
  }

  borrowing func loadTargetGain() -> Float {
    return targetGain.load(ordering: .relaxed)
  }

  borrowing func storeTargetGain(_ gain: Float) {
    targetGain.store(gain, ordering: .relaxed)
  }
}

// Mutable playback state accessed by the render thread while the output unit is running, or by `playbackQueue` when the
// output unit is confirmed stopped.
private struct RenderThreadState: ~Copyable {
  private struct PlaybackVoice {
    var sampleIndex = 0
    var frameIndex = 0
    var delayFrames = 0
    var eventTimestampNanoseconds: UInt64 = 0
    var sequenceNumber: UInt64 = 0
    var isActive = false
  }

  private typealias VoiceBuffer = InlineArray<8, PlaybackVoice>

  static let voiceCapacity = VoiceBuffer.count

  private static let gainSmoothingDuration = 0.005
  private static let coldWakePreRollDuration = 0.020
  private static let maximumPreservedTriggerSeparationDuration = 0.030

  var currentGain: Float

  private let sampleRate: Double
  private let sampleBank: RenderSampleBank
  private let gainSmoothingStep: Float
  private let coldWakePreRollFrameCount: Int
  private let maximumPreservedTriggerSeparationFrameCount: Int
  private var voices = VoiceBuffer(repeating: PlaybackVoice())
  private var nextVoiceSequenceNumber: UInt64 = 0
  private var streamFramePosition: UInt64 = 0
  private var remainingPreRollFrames = 0
  private var lastScheduledVoiceStartFrame: UInt64?
  private var lastScheduledEventTimestampNanoseconds: UInt64?

  init(sources: [AudioSourceBuffer], sampleRate: Double, initialGain: Float) {
    self.currentGain = initialGain
    self.sampleRate = sampleRate
    self.sampleBank = RenderSampleBank(sources: sources)
    self.gainSmoothingStep = Float(1 / max(1, sampleRate * Self.gainSmoothingDuration))
    self.coldWakePreRollFrameCount = Int((sampleRate * Self.coldWakePreRollDuration).rounded())
    self.maximumPreservedTriggerSeparationFrameCount = Int(
      (sampleRate * Self.maximumPreservedTriggerSeparationDuration).rounded()
    )
  }

  // Must only be called while the output unit is confirmed stopped.
  mutating func prepareForStart(warmUpForColdHardware: Bool) {
    self.streamFramePosition = 0
    self.remainingPreRollFrames = warmUpForColdHardware ? coldWakePreRollFrameCount : 0
    self.lastScheduledVoiceStartFrame = nil
    self.lastScheduledEventTimestampNanoseconds = nil
  }

  // Must only be called while the output unit is confirmed stopped.
  mutating func drainUnstartedVoices() -> [PlaybackTrigger] {
    var unstartedVoices: [PlaybackVoice] = []

    for slotIndex in voices.indices {
      let voice = voices[slotIndex]

      if voice.isActive, voice.frameIndex == 0 {
        unstartedVoices.append(voice)
      }
    }

    unstartedVoices.sort { $0.sequenceNumber < $1.sequenceNumber }

    let triggers = unstartedVoices.map { voice in
      PlaybackTrigger(
        sampleIndex: UInt8(voice.sampleIndex),
        eventTimestampNanoseconds: voice.eventTimestampNanoseconds
      )
    }

    resetVoices()

    return triggers
  }

  // Must only be called while the output unit is confirmed stopped.
  mutating func resetVoices() {
    self.nextVoiceSequenceNumber = 0
    self.streamFramePosition = 0
    self.remainingPreRollFrames = 0
    self.lastScheduledVoiceStartFrame = nil
    self.lastScheduledEventTimestampNanoseconds = nil

    for slotIndex in voices.indices {
      voices[slotIndex] = PlaybackVoice()
    }
  }

  // Real-time audio thread entry point. Returns `true` if active audio (including cold-wake pre-roll) was rendered.
  mutating func render(
    control: borrowing RenderControl,
    leftChannelOutput: inout MutableSpan<Float>,
    rightChannelOutput: inout MutableSpan<Float>
  ) -> Bool {
    drainPendingTriggers(from: control)

    leftChannelOutput.update(repeating: 0)
    rightChannelOutput.update(repeating: 0)

    let frameCount = min(leftChannelOutput.count, rightChannelOutput.count)
    let targetGain = control.loadTargetGain()

    self.streamFramePosition &+= UInt64(frameCount)
    self.remainingPreRollFrames = max(0, remainingPreRollFrames - frameCount)

    var hasActiveVoice = false

    for slotIndex in voices.indices where voices[slotIndex].isActive {
      hasActiveVoice = true
      break
    }

    guard hasActiveVoice else {
      self.currentGain = targetGain
      return false
    }

    for slotIndex in voices.indices where voices[slotIndex].isActive {
      let delayFrames = voices[slotIndex].delayFrames

      if delayFrames >= frameCount {
        voices[slotIndex].delayFrames = delayFrames - frameCount
        continue
      }

      if delayFrames > 0 {
        voices[slotIndex].delayFrames = 0
      }

      let sampleIndex = voices[slotIndex].sampleIndex
      let startFrame = voices[slotIndex].frameIndex
      let mixedFrameCount = sampleBank.mix(
        sampleIndex: sampleIndex,
        fromFrame: startFrame,
        destinationOffset: delayFrames,
        frameCount: frameCount - delayFrames,
        intoLeftChannel: &leftChannelOutput,
        rightChannel: &rightChannelOutput
      )
      let nextFrame = startFrame + mixedFrameCount

      if nextFrame >= sampleBank.frameCount(at: sampleIndex) {
        voices[slotIndex].isActive = false
      } else {
        voices[slotIndex].frameIndex = nextFrame
      }
    }

    var gain = currentGain

    for frameIndex in 0..<frameCount {
      if gain < targetGain {
        gain = min(targetGain, gain + gainSmoothingStep)
      } else if gain > targetGain {
        gain = max(targetGain, gain - gainSmoothingStep)
      }

      leftChannelOutput[frameIndex] = (leftChannelOutput[frameIndex] * gain).clamped(to: -1...1)
      rightChannelOutput[frameIndex] = (rightChannelOutput[frameIndex] * gain).clamped(to: -1...1)
    }

    self.currentGain = gain

    return true
  }

  private mutating func drainPendingTriggers(from control: borrowing RenderControl) {
    control.playbackTriggerQueue.dequeuePending { trigger in
      let sampleIndex = Int(trigger.sampleIndex)

      guard sampleIndex < sampleBank.count else {
        return
      }

      let earliestFrame = streamFramePosition &+ UInt64(remainingPreRollFrames)

      var scheduledStartFrame = earliestFrame

      if let lastStartFrame = lastScheduledVoiceStartFrame,
        let lastTimestamp = lastScheduledEventTimestampNanoseconds
      {
        let elapsedNanoseconds =
          trigger.eventTimestampNanoseconds > lastTimestamp
          ? trigger.eventTimestampNanoseconds - lastTimestamp
          : 0
        let elapsedFrames = UInt64((Double(elapsedNanoseconds) / 1_000_000_000.0 * sampleRate).rounded())
        let separationFrames = min(elapsedFrames, UInt64(maximumPreservedTriggerSeparationFrameCount))

        scheduledStartFrame = max(earliestFrame, lastStartFrame &+ separationFrames)
      }

      let delayFrames = Int(scheduledStartFrame &- streamFramePosition)
      let slotIndex = allocateVoiceSlot()
      let sequenceNumber = nextVoiceSequenceNumber

      self.nextVoiceSequenceNumber &+= 1
      self.lastScheduledVoiceStartFrame = scheduledStartFrame
      self.lastScheduledEventTimestampNanoseconds = trigger.eventTimestampNanoseconds

      voices[slotIndex] = PlaybackVoice(
        sampleIndex: sampleIndex,
        frameIndex: 0,
        delayFrames: delayFrames,
        eventTimestampNanoseconds: trigger.eventTimestampNanoseconds,
        sequenceNumber: sequenceNumber,
        isActive: true
      )
    }
  }

  private borrowing func allocateVoiceSlot() -> Int {
    var oldestSlotIndex = 0
    var oldestSequenceNumber = UInt64.max

    for slotIndex in voices.indices {
      if !voices[slotIndex].isActive {
        return slotIndex
      }

      if voices[slotIndex].sequenceNumber < oldestSequenceNumber {
        oldestSequenceNumber = voices[slotIndex].sequenceNumber
        oldestSlotIndex = slotIndex
      }
    }

    return oldestSlotIndex
  }
}

// Immutable pointer pair passed as `AURenderCallback` refCon so the render thread and `playbackQueue` never access a
// shared mutable struct.
private struct RenderContext {
  let control: UnsafeMutablePointer<RenderControl>
  let renderState: UnsafeMutablePointer<RenderThreadState>
}

// Owns a HAL output unit and its `RenderContext`. Resets or frees render state only after Core Audio confirms the unit
// has stopped or been disposed, preventing races and use-after-free if shutdown fails.
private final class HALOutputUnit {
  enum Error: Swift.Error, LocalizedError {
    case componentNotFound
    case notStopped
    case audioUnitError(String, status: OSStatus)

    var errorDescription: String? {
      switch self {
      case .componentNotFound:
        "Failed to locate HAL output audio component."

      case .notStopped:
        "Output unit is not in a stopped state."

      case .audioUnitError(let operationName, let status):
        "Audio unit error (\(operationName)): \(status.statusDescription)"
      }
    }
  }

  private enum LifecycleState {
    case stopped
    case running
    case stopFailed
    case disposed
  }

  private static let renderCallback: AURenderCallback = {
    refCon,
    actionFlags,
    _,
    _,
    numberOfFrames,
    outputBufferListPointer in
    guard let outputBufferListPointer else {
      return noErr
    }

    let context = refCon.assumingMemoryBound(to: RenderContext.self).pointee
    let frameCount = Int(numberOfFrames)
    let requiredByteCount = frameCount * MemoryLayout<Float>.stride
    let outputBufferList = UnsafeMutableAudioBufferListPointer(outputBufferListPointer)

    guard
      outputBufferList.count >= 2,
      let leftChannelRawPointer = outputBufferList[0].mData,
      let rightChannelRawPointer = outputBufferList[1].mData,
      Int(outputBufferList[0].mDataByteSize) >= requiredByteCount,
      Int(outputBufferList[1].mDataByteSize) >= requiredByteCount
    else {
      for buffer in outputBufferList {
        if let bufferData = buffer.mData {
          let byteCount = Int(buffer.mDataByteSize)
          bufferData.assumingMemoryBound(to: UInt8.self).update(repeating: 0, count: byteCount)
        }
      }

      actionFlags.pointee.insert(.unitRenderAction_OutputIsSilence)

      return noErr
    }

    var leftChannelOutput = MutableSpan<Float>(
      _unsafeStart: leftChannelRawPointer.assumingMemoryBound(to: Float.self),
      count: frameCount
    )
    var rightChannelOutput = MutableSpan<Float>(
      _unsafeStart: rightChannelRawPointer.assumingMemoryBound(to: Float.self),
      count: frameCount
    )

    if !context.renderState.pointee.render(
      control: context.control.pointee,
      leftChannelOutput: &leftChannelOutput,
      rightChannelOutput: &rightChannelOutput
    ) {
      actionFlags.pointee.insert(.unitRenderAction_OutputIsSilence)
    }

    return noErr
  }

  let sampleRate: Double
  let maximumFramesPerSlice: UInt32

  var isRunning: Bool { lifecycleState == .running }

  private let audioUnit: AudioUnit
  private let renderContext: UnsafeMutablePointer<RenderContext>
  private var lifecycleState: LifecycleState = .stopped

  init(
    device: AudioDevice,
    sampleRate: Double,
    sources: [AudioSourceBuffer],
    initialGain: Float,
    maximumFramesPerSlice: UInt32
  ) throws(Error) {
    var componentDescription = AudioComponentDescription(
      componentType: kAudioUnitType_Output,
      componentSubType: kAudioUnitSubType_HALOutput,
      componentManufacturer: kAudioUnitManufacturer_Apple,
      componentFlags: 0,
      componentFlagsMask: 0
    )

    guard let audioComponent = AudioComponentFindNext(nil, &componentDescription) else {
      throw .componentNotFound
    }

    var audioUnit: AudioUnit?

    let status = AudioComponentInstanceNew(audioComponent, &audioUnit)

    guard status == noErr, let audioUnit else {
      throw .audioUnitError("AudioComponentInstanceNew", status: status)
    }

    let control = UnsafeMutablePointer<RenderControl>.allocate(capacity: 1)
    control.initialize(to: RenderControl(initialGain: initialGain))

    let renderState = UnsafeMutablePointer<RenderThreadState>.allocate(capacity: 1)
    renderState.initialize(to: RenderThreadState(sources: sources, sampleRate: sampleRate, initialGain: initialGain))

    let renderContext = UnsafeMutablePointer<RenderContext>.allocate(capacity: 1)
    renderContext.initialize(to: RenderContext(control: control, renderState: renderState))

    do {
      try Self.setProperty(
        kAudioOutputUnitProperty_CurrentDevice,
        scope: kAudioUnitScope_Global,
        on: audioUnit,
        value: device.id,
        operationName: "AudioUnitSetProperty (CurrentDevice)"
      )
      try Self.setProperty(
        kAudioUnitProperty_MaximumFramesPerSlice,
        scope: kAudioUnitScope_Global,
        on: audioUnit,
        value: maximumFramesPerSlice,
        operationName: "AudioUnitSetProperty (MaximumFramesPerSlice)"
      )

      let streamFormat = AudioStreamBasicDescription(
        mSampleRate: sampleRate,
        mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
        mBytesPerPacket: UInt32(MemoryLayout<Float>.size),
        mFramesPerPacket: 1,
        mBytesPerFrame: UInt32(MemoryLayout<Float>.size),
        mChannelsPerFrame: 2,
        mBitsPerChannel: UInt32(MemoryLayout<Float>.size * 8),
        mReserved: 0
      )

      try Self.setProperty(
        kAudioUnitProperty_StreamFormat,
        scope: kAudioUnitScope_Input,
        on: audioUnit,
        value: streamFormat,
        operationName: "AudioUnitSetProperty (StreamFormat)"
      )

      let callbackStruct = AURenderCallbackStruct(
        inputProc: Self.renderCallback,
        inputProcRefCon: UnsafeMutableRawPointer(renderContext)
      )

      try Self.setProperty(
        kAudioUnitProperty_SetRenderCallback,
        scope: kAudioUnitScope_Input,
        on: audioUnit,
        value: callbackStruct,
        operationName: "AudioUnitSetProperty (SetRenderCallback)"
      )

      try Self.checkStatus(AudioUnitInitialize(audioUnit), operationName: "AudioUnitInitialize")
    } catch {
      AudioComponentInstanceDispose(audioUnit)
      Self.deallocateRenderContext(renderContext)

      throw error
    }

    self.audioUnit = audioUnit
    self.renderContext = renderContext
    self.sampleRate = sampleRate
    self.maximumFramesPerSlice = maximumFramesPerSlice
  }

  deinit {
    if lifecycleState != .disposed {
      // Only free `renderContext` when shutdown and disposal are confirmed; otherwise leak it rather than risking a
      // use-after-free in an unstopped Core Audio render callback.
      dispose()
    }
  }

  func updateTargetGain(_ gain: Float) {
    guard lifecycleState != .disposed else {
      return
    }

    renderContext.pointee.control.pointee.storeTargetGain(gain)

    if lifecycleState == .stopped {
      withStoppedRenderContext { context in
        context.renderState.pointee.currentGain = gain
      }
    }
  }

  func enqueueTrigger(_ trigger: PlaybackTrigger) {
    guard lifecycleState == .running else {
      return
    }

    renderContext.pointee.control.pointee.playbackTriggerQueue.enqueue(trigger)
  }

  func start(
    initialGain: Float,
    initialTriggers: [PlaybackTrigger] = [],
    warmUpForColdHardware: Bool = false
  ) throws(Error) {
    guard lifecycleState == .stopped else {
      throw .notStopped
    }

    updateTargetGain(initialGain)

    withStoppedRenderContext { context in
      context.renderState.pointee.prepareForStart(warmUpForColdHardware: warmUpForColdHardware)

      for trigger in initialTriggers {
        context.control.pointee.playbackTriggerQueue.enqueue(trigger)
      }
    }

    let status = AudioOutputUnitStart(audioUnit)

    guard status == noErr else {
      withStoppedRenderContext { context in
        context.renderState.pointee.resetVoices()
        context.control.pointee.playbackTriggerQueue.reset()
      }

      throw .audioUnitError("AudioOutputUnitStart", status: status)
    }

    self.lifecycleState = .running
  }

  @discardableResult
  func stop(preservingPendingTriggers: Bool = false) -> (stopped: Bool, pendingTriggers: [PlaybackTrigger]) {
    switch lifecycleState {
    case .stopped, .disposed:
      return (true, [])

    case .running, .stopFailed:
      let status = AudioOutputUnitStop(audioUnit)

      guard status == noErr else {
        self.lifecycleState = .stopFailed
        Self.logStatus(status, operationName: "AudioOutputUnitStop")

        return (false, [])
      }

      self.lifecycleState = .stopped

      let pendingTriggers: [PlaybackTrigger] = withStoppedRenderContext { context in
        guard preservingPendingTriggers else {
          context.renderState.pointee.resetVoices()
          context.control.pointee.playbackTriggerQueue.reset()
          return []
        }
        let unstartedTriggers = context.renderState.pointee.drainUnstartedVoices()
        let queuedTriggers = context.control.pointee.playbackTriggerQueue.drainAll()

        return unstartedTriggers + queuedTriggers
      }

      return (true, pendingTriggers)
    }
  }

  @discardableResult
  func dispose(preservingPendingTriggers: Bool = false) -> (disposed: Bool, pendingTriggers: [PlaybackTrigger]) {
    guard lifecycleState != .disposed else {
      return (true, [])
    }

    let (stopped, pendingTriggers) = stop(preservingPendingTriggers: preservingPendingTriggers)

    guard stopped else {
      return (false, [])
    }

    let uninitializeStatus = AudioUnitUninitialize(audioUnit)

    if uninitializeStatus != noErr {
      Self.logStatus(uninitializeStatus, operationName: "AudioUnitUninitialize")
    }

    let disposeStatus = AudioComponentInstanceDispose(audioUnit)

    guard disposeStatus == noErr else {
      Self.logStatus(disposeStatus, operationName: "AudioComponentInstanceDispose")
      return (false, pendingTriggers)
    }

    self.lifecycleState = .disposed
    Self.deallocateRenderContext(renderContext)

    return (true, pendingTriggers)
  }

  private func withStoppedRenderContext<Result>(_ body: (RenderContext) -> Result) -> Result {
    precondition(lifecycleState == .stopped, "Render state may only be mutated while the output unit is stopped")
    return body(renderContext.pointee)
  }

  private static func checkStatus(_ status: OSStatus, operationName: String) throws(Error) {
    guard status == noErr else {
      throw .audioUnitError(operationName, status: status)
    }
  }

  private static func logStatus(_ status: OSStatus, operationName: String) {
    Log.error(Error.audioUnitError(operationName, status: status).localizedDescription)
  }

  private static func setProperty<Value: BitwiseCopyable>(
    _ propertyID: AudioUnitPropertyID,
    scope: AudioUnitScope,
    on audioUnit: AudioUnit,
    value: Value,
    operationName: String
  ) throws(Error) {
    try checkStatus(
      withUnsafePointer(to: value) { valuePointer in
        AudioUnitSetProperty(
          audioUnit,
          propertyID,
          scope,
          0,
          valuePointer,
          UInt32(MemoryLayout<Value>.size)
        )
      },
      operationName: operationName
    )
  }

  private static func deallocateRenderContext(_ renderContext: UnsafeMutablePointer<RenderContext>) {
    let context = renderContext.pointee

    context.renderState.deinitialize(count: 1)
    context.renderState.deallocate()

    context.control.deinitialize(count: 1)
    context.control.deallocate()

    renderContext.deinitialize(count: 1)
    renderContext.deallocate()
  }
}

// Reusable one-shot `DispatchSourceTimer` confined to a single serial queue.
private final class QueueTimer {
  private let queue: DispatchQueue
  private var timer: any DispatchSourceTimer?

  init(queue: DispatchQueue) {
    self.queue = queue
  }

  deinit {
    cancel()
  }

  func schedule(after delay: Duration, leeway: DispatchTimeInterval, handler: @escaping () -> Void) {
    let deadline: DispatchTime = .now() + delay.dispatchTimeInterval

    if let timer {
      timer.setEventHandler(handler: handler)
      timer.schedule(deadline: deadline, leeway: leeway)

      return
    }

    let timer = DispatchSource.makeTimerSource(queue: queue)
    timer.setEventHandler(handler: handler)
    timer.schedule(deadline: deadline, leeway: leeway)
    timer.resume()

    self.timer = timer
  }

  func cancel() {
    timer?.cancel()
    self.timer = nil
  }
}

private struct CooldownTracker {
  private let interval: Duration
  private var startedAt: ContinuousClock.Instant?

  var isActive: Bool {
    guard let startedAt else {
      return false
    }

    return ContinuousClock.now - startedAt < interval
  }

  init(interval: Duration) {
    self.interval = interval
  }

  mutating func start() {
    self.startedAt = .now
  }

  mutating func reset() {
    self.startedAt = nil
  }
}

private final class SoundEffectManager: @unchecked Sendable {
  struct DiagnosticState: Sendable {
    let outputDeviceName: String?
    let sampleRate: Double?
    let bufferFrameSize: UInt32?
    let isRunning: Bool
    let alertGain: Float
  }

  enum Error: Swift.Error, LocalizedError {
    case soundFileDirectoryNotFound(path: String)
    case invalidSoundFileDirectoryPath(String)
    case soundFileNotFound(soundEffect: SoundEffect, path: String)
    case failedToLoadSoundFile(soundEffect: SoundEffect, path: String, underlyingError: any Swift.Error)
    case outputUnitNotConfigured

    var errorDescription: String? {
      switch self {
      case .soundFileDirectoryNotFound(let path):
        "Sound file directory not found at path: \(path)"

      case .invalidSoundFileDirectoryPath(let path):
        "Invalid sound file directory path (not a directory): \(path)"

      case .soundFileNotFound(let soundEffect, let path):
        "Sound file for '\(soundEffect)' not found at path: \(path)"

      case .failedToLoadSoundFile(let soundEffect, let path, let underlyingError):
        "Failed to load sound file for '\(soundEffect)' at '\(path)': \(underlyingError.localizedDescription)"

      case .outputUnitNotConfigured:
        "Output unit is not configured."
      }
    }
  }

  private struct OrphanedOutputUnit {
    let unit: HALOutputUnit
    var disposalAttempts = 0
  }

  private static let preferredBufferFrameSize: UInt32 = 256
  private static let defaultMaximumFramesPerSlice: UInt32 = 4096
  private static let maximumSupportedFramesPerSlice: UInt32 = 8192
  private static let idleStopDelay: Duration = .seconds(5)
  private static let timerLeeway: DispatchTimeInterval = .milliseconds(250)
  private static let alertVolumeRefreshInterval: Duration = .seconds(1)
  private static let configurationRetryInterval: Duration = .seconds(2)
  private static let observerRetryInterval: Duration = .seconds(2)
  private static let orphanCleanupDelay: Duration = .seconds(2)
  private static let maximumOrphanDisposalAttempts = 5

  private let sourceBuffers: [AudioSourceBuffer]
  private let playbackQueue = DispatchQueue(label: "\(Configuration.subsystem).playback", qos: .userInteractive)
  private let playbackQueueKey = DispatchSpecificKey<Void>()
  private let idleStopTimer: QueueTimer
  private let orphanOutputUnitCleanupTimer: QueueTimer

  private var outputUnit: HALOutputUnit?
  private var orphanedOutputUnits: [OrphanedOutputUnit] = []
  private var currentDevice: AudioDevice?
  private var hasLoggedBufferSizeError = false
  private var configurationRetryCooldownTracker = CooldownTracker(
    interval: SoundEffectManager.configurationRetryInterval
  )
  private var observerRetryCooldownTracker = CooldownTracker(interval: SoundEffectManager.observerRetryInterval)
  private var alertVolumeRefreshCooldownTracker = CooldownTracker(
    interval: SoundEffectManager.alertVolumeRefreshInterval
  )
  private var cachedAlertGain: Float
  private var sampleRateObservationTask: Task<Void, Never>?
  private var bufferFrameSizeObservationTask: Task<Void, Never>?
  private var alertVolumeObservationTask: Task<Void, Never>?

  init(soundFileDirectoryURL: URL) throws(Error) {
    guard FileManager.default.fileExists(atPath: soundFileDirectoryURL.path(percentEncoded: false)) else {
      throw .soundFileDirectoryNotFound(path: soundFileDirectoryURL.path(percentEncoded: false))
    }

    guard soundFileDirectoryURL.hasDirectoryPath else {
      throw .invalidSoundFileDirectoryPath(soundFileDirectoryURL.path(percentEncoded: false))
    }

    self.sourceBuffers = try SoundEffect.allCases.enumerated().map { index, soundEffect throws(Error) in
      precondition(
        soundEffect.rawValue == UInt8(index),
        "SoundEffect raw values must match SoundEffect.allCases order"
      )

      let soundURL = soundFileDirectoryURL.appending(path: soundEffect.fileName)
      let soundPath = soundURL.path(percentEncoded: false)

      guard FileManager.default.fileExists(atPath: soundPath) else {
        throw .soundFileNotFound(soundEffect: soundEffect, path: soundPath)
      }

      do {
        return try AudioSourceBuffer.load(from: soundURL)
      } catch {
        throw .failedToLoadSoundFile(soundEffect: soundEffect, path: soundPath, underlyingError: error)
      }
    }

    self.idleStopTimer = QueueTimer(queue: playbackQueue)
    self.orphanOutputUnitCleanupTimer = QueueTimer(queue: playbackQueue)

    playbackQueue.setSpecific(key: playbackQueueKey, value: ())

    self.cachedAlertGain = AlertVolume.currentLinearGain()
    self.alertVolumeRefreshCooldownTracker.start()

    self.alertVolumeObservationTask = Task { [weak self] in
      for await _ in DistributedNotificationCenter.default().notifications(
        named: AlertVolume.settingsChangedNotificationName
      ) {
        guard let self else {
          break
        }

        playbackQueue.async { [weak self] in
          self?.refreshAlertVolume(ignoringCooldown: true)
        }
      }
    }
  }

  deinit {
    alertVolumeObservationTask?.cancel()

    performOnPlaybackQueueSync {
      orphanOutputUnitCleanupTimer.cancel()
      teardownOutputDevice()
      reapOrphanedOutputUnits(abandonPersistentFailures: true)
    }
  }

  func setOutputDevice(_ device: AudioDevice?) {
    playbackQueue.async { [weak self] in
      self?.configureOutputDevice(device)
    }
  }

  func play(soundEffect: SoundEffect, eventTimestampNanoseconds: UInt64) {
    let trigger = PlaybackTrigger(
      sampleIndex: soundEffect.rawValue,
      eventTimestampNanoseconds: eventTimestampNanoseconds
    )

    playbackQueue.async { [weak self] in
      self?.play(trigger: trigger)
    }
  }

  func stop() {
    playbackQueue.async { [weak self] in
      self?.stopOutputUnit()
    }
  }

  func handleAudioServiceRestart() {
    playbackQueue.async { [weak self] in
      self?.resetForAudioServiceRestart()
    }
  }

  func diagnosticState() -> DiagnosticState {
    return performOnPlaybackQueueSync {
      let deviceName = currentDevice.flatMap { try? $0.name }
      let sampleRate = currentDevice.flatMap { try? $0.nominalSampleRate }
      let bufferFrameSize = currentDevice.flatMap { try? $0.bufferFrameSize }

      return DiagnosticState(
        outputDeviceName: deviceName,
        sampleRate: sampleRate,
        bufferFrameSize: bufferFrameSize,
        isRunning: outputUnit?.isRunning ?? false,
        alertGain: cachedAlertGain
      )
    }
  }

  private func performOnPlaybackQueueSync<Result>(_ work: () -> Result) -> Result {
    if DispatchQueue.getSpecific(key: playbackQueueKey) != nil {
      return work()
    }

    return playbackQueue.sync(execute: work)
  }

  private func refreshAlertVolume(ignoringCooldown: Bool = false) {
    dispatchPrecondition(condition: .onQueue(playbackQueue))

    guard ignoringCooldown || !alertVolumeRefreshCooldownTracker.isActive else {
      return
    }

    let gain = AlertVolume.currentLinearGain()

    self.cachedAlertGain = gain

    self.alertVolumeRefreshCooldownTracker.start()
    outputUnit?.updateTargetGain(gain)
  }

  private func resetForAudioServiceRestart() {
    dispatchPrecondition(condition: .onQueue(playbackQueue))

    Log.info("Core Audio service restarted. Resetting output unit state.")
    teardownOutputDevice()
    reapOrphanedOutputUnits()
  }

  private func configureOutputDevice(_ device: AudioDevice?) {
    dispatchPrecondition(condition: .onQueue(playbackQueue))

    guard device != currentDevice else {
      return
    }

    teardownOutputDevice()

    guard let device else {
      reapOrphanedOutputUnits()
      return
    }

    self.currentDevice = device

    // Retain `currentDevice` on transient failure so subsequent clicks can retry initialization.
    configureOutputUnitAndObservers(for: device)
  }

  @discardableResult
  private func configureOutputUnitAndObservers(
    for device: AudioDevice,
    requiredFramesPerSlice: UInt32? = nil,
    startWithTriggers initialTriggers: [PlaybackTrigger]? = nil,
    failureContext: String = "configure output device"
  ) -> Bool {
    do {
      try rebuildOutputUnit(
        for: device,
        requiredFramesPerSlice: requiredFramesPerSlice,
        startWithTriggers: initialTriggers
      )
      ensureDevicePropertyObservers(for: device, ignoringCooldown: true)

      return true
    } catch {
      recordConfigurationFailure(error, context: failureContext)
      return false
    }
  }

  private func observeProperty<Value: Sendable>(
    for device: AudioDevice,
    stream: @autoclosure () throws(AudioDevice.Error) -> AsyncStream<Value>,
    onUpdate: @escaping @Sendable (SoundEffectManager, Value) -> Void
  ) -> Task<Void, Never>? {
    do {
      let updates = try stream()
      return Task { [weak self] in
        for await value in updates {
          guard let self else {
            break
          }

          playbackQueue.async { [weak self] in
            guard let self, currentDevice == device else {
              return
            }

            onUpdate(self, value)
          }
        }
      }
    } catch {
      Log.error(error.localizedDescription)
      return nil
    }
  }

  private func ensureDevicePropertyObservers(for device: AudioDevice, ignoringCooldown: Bool = false) {
    guard
      sampleRateObservationTask == nil || bufferFrameSizeObservationTask == nil,
      ignoringCooldown || !observerRetryCooldownTracker.isActive
    else {
      return
    }

    if sampleRateObservationTask == nil {
      self.sampleRateObservationTask = observeProperty(
        for: device,
        stream: try device.nominalSampleRateUpdates(),
        onUpdate: { manager, sampleRate in
          manager.handleSampleRateChange(sampleRate, for: device)
        }
      )
    }

    if bufferFrameSizeObservationTask == nil {
      self.bufferFrameSizeObservationTask = observeProperty(
        for: device,
        stream: try device.bufferFrameSizeUpdates(),
        onUpdate: { manager, bufferFrameSize in
          manager.ensureOutputUnitFitsBufferFrameSize(bufferFrameSize, for: device)
        }
      )
    }

    if sampleRateObservationTask == nil || bufferFrameSizeObservationTask == nil {
      self.observerRetryCooldownTracker.start()
    } else {
      self.observerRetryCooldownTracker.reset()
    }
  }

  private func cancelDevicePropertyObservations() {
    sampleRateObservationTask?.cancel()
    bufferFrameSizeObservationTask?.cancel()

    self.sampleRateObservationTask = nil
    self.bufferFrameSizeObservationTask = nil
    self.observerRetryCooldownTracker.reset()
  }

  private func handleSampleRateChange(_ sampleRate: Double, for device: AudioDevice) {
    dispatchPrecondition(condition: .onQueue(playbackQueue))

    guard sampleRate != outputUnit?.sampleRate else {
      return
    }

    self.hasLoggedBufferSizeError = false

    reconfigureOutputUnit(for: device, sampleRate: sampleRate, failureContext: "sample rate \(sampleRate) Hz")
  }

  @discardableResult
  private func ensureOutputUnitFitsBufferFrameSize(_ bufferFrameSize: UInt32, for device: AudioDevice) -> Bool {
    dispatchPrecondition(condition: .onQueue(playbackQueue))

    guard let outputUnit, bufferFrameSize > outputUnit.maximumFramesPerSlice else {
      return true
    }

    Log.info(
      "Output device buffer frame size (\(bufferFrameSize)) exceeded output unit slice limit (\(outputUnit.maximumFramesPerSlice)). Rebuilding output unit."
    )

    return reconfigureOutputUnit(
      for: device,
      requiredFramesPerSlice: bufferFrameSize,
      failureContext: "buffer frame size \(bufferFrameSize)"
    )
  }

  @discardableResult
  private func reconfigureOutputUnit(
    for device: AudioDevice,
    sampleRate: Double? = nil,
    requiredFramesPerSlice: UInt32? = nil,
    failureContext: String
  ) -> Bool {
    let wasRunning = outputUnit?.isRunning ?? false
    let pendingTriggers = disposeOutputUnit(preservingPendingTriggers: wasRunning)
    let triggersToStart = wasRunning ? pendingTriggers : nil

    do {
      try rebuildOutputUnit(
        for: device,
        sampleRate: sampleRate,
        requiredFramesPerSlice: requiredFramesPerSlice,
        startWithTriggers: triggersToStart
      )
      return true
    } catch {
      recordConfigurationFailure(error, context: "reconfigure output unit for \(failureContext)")
      return false
    }
  }

  private func rebuildOutputUnit(
    for device: AudioDevice,
    sampleRate: Double? = nil,
    requiredFramesPerSlice: UInt32? = nil,
    startWithTriggers initialTriggers: [PlaybackTrigger]? = nil
  ) throws {
    let resolvedSampleRate = try sampleRate ?? device.nominalSampleRate

    try buildOutputUnit(
      for: device,
      sampleRate: resolvedSampleRate,
      requiredFramesPerSlice: requiredFramesPerSlice
    )

    if let initialTriggers {
      try startOutputUnit(withInitialTriggers: initialTriggers)
    }

    self.configurationRetryCooldownTracker.reset()
  }

  private func buildOutputUnit(
    for device: AudioDevice,
    sampleRate: Double,
    requiredFramesPerSlice: UInt32? = nil
  ) throws {
    reapOrphanedOutputUnits()

    let resampledBuffers = try sourceBuffers.map { try $0.resampled(to: sampleRate) }
    let bufferFrameSizeRange =
      performBufferSizeOperation("read buffer frame size range", try device.bufferFrameSizeRange) ?? nil
    let currentBufferFrameSize =
      performBufferSizeOperation("read buffer frame size", try device.bufferFrameSize) ?? 0
    let targetBufferFrameSize =
      bufferFrameSizeRange.map { Self.preferredBufferFrameSize.clamped(to: $0) }
      ?? Self.preferredBufferFrameSize

    var maximumFramesPerSlice = max(
      Self.defaultMaximumFramesPerSlice,
      requiredFramesPerSlice ?? 0,
      currentBufferFrameSize,
      targetBufferFrameSize
    )

    if let bufferFrameSizeRange {
      maximumFramesPerSlice = max(
        maximumFramesPerSlice,
        min(bufferFrameSizeRange.upperBound, Self.maximumSupportedFramesPerSlice)
      )
    }

    let outputUnit = try HALOutputUnit(
      device: device,
      sampleRate: sampleRate,
      sources: resampledBuffers,
      initialGain: cachedAlertGain,
      maximumFramesPerSlice: maximumFramesPerSlice
    )

    self.outputUnit = outputUnit

    performBufferSizeOperation(
      "set buffer frame size to \(targetBufferFrameSize) frames",
      try device.setBufferFrameSize(targetBufferFrameSize)
    )
  }

  private func recordConfigurationFailure(_ error: any Swift.Error, context: String) {
    self.configurationRetryCooldownTracker.start()

    Log.error("Failed to \(context): \(error.localizedDescription)")
    disposeOutputUnit()
  }

  @discardableResult
  private func performBufferSizeOperation<Result>(
    _ operationDescription: String,
    _ operation: @autoclosure () throws(AudioDevice.Error) -> Result
  ) -> Result? {
    do {
      return try operation()
    } catch {
      logBufferSizeErrorOnce("Failed to \(operationDescription): \(error.localizedDescription)")
      return nil
    }
  }

  private func logBufferSizeErrorOnce(_ message: String) {
    guard !hasLoggedBufferSizeError else {
      return
    }

    self.hasLoggedBufferSizeError = true

    Log.error(message)
  }

  private func play(trigger: PlaybackTrigger) {
    dispatchPrecondition(condition: .onQueue(playbackQueue))

    if let outputUnit, outputUnit.isRunning {
      refreshAlertVolume()

      guard cachedAlertGain > 0 else {
        return
      }

      outputUnit.enqueueTrigger(trigger)
      scheduleIdleStop()

      return
    }

    refreshAlertVolume(ignoringCooldown: true)

    guard cachedAlertGain > 0, let currentDevice else {
      return
    }

    if outputUnit == nil {
      guard !configurationRetryCooldownTracker.isActive else {
        return
      }

      guard configureOutputUnitAndObservers(for: currentDevice) else {
        return
      }
    } else {
      ensureDevicePropertyObservers(for: currentDevice)

      if let currentBufferFrameSize = performBufferSizeOperation(
        "read buffer frame size",
        try currentDevice.bufferFrameSize
      ) {
        guard ensureOutputUnitFitsBufferFrameSize(currentBufferFrameSize, for: currentDevice) else {
          return
        }
      }
    }

    do {
      try startOutputUnit(withInitialTriggers: [trigger])
    } catch {
      // Rebuild the output unit once if it became stale (e.g. after sleep or wake).
      Log.error("\(error.localizedDescription). Rebuilding output unit.")
      disposeOutputUnit()
      configureOutputUnitAndObservers(
        for: currentDevice,
        startWithTriggers: [trigger],
        failureContext: "recover output unit playback"
      )
    }
  }

  private func startOutputUnit(withInitialTriggers initialTriggers: [PlaybackTrigger]) throws {
    guard let outputUnit else {
      throw Error.outputUnitNotConfigured
    }

    let isHardwareAlreadyRunning = currentDevice.flatMap { try? $0.isRunningSomewhere } ?? true

    try outputUnit.start(
      initialGain: cachedAlertGain,
      initialTriggers: initialTriggers,
      warmUpForColdHardware: !isHardwareAlreadyRunning
    )
    scheduleIdleStop()
  }

  private func scheduleIdleStop() {
    idleStopTimer.schedule(after: Self.idleStopDelay, leeway: Self.timerLeeway) { [weak self] in
      self?.stopOutputUnit()
    }
  }

  private func stopOutputUnit() {
    dispatchPrecondition(condition: .onQueue(playbackQueue))

    idleStopTimer.cancel()

    guard let outputUnit else {
      return
    }

    let (stopped, _) = outputUnit.stop()

    if !stopped {
      // Shutdown could not be confirmed; detach into `orphanedOutputUnits` so subsequent clicks build an isolated
      // replacement unit instead of mutating or resetting this unit's state.
      trackOrphanedOutputUnit(outputUnit)
      self.outputUnit = nil
    }
  }

  @discardableResult
  private func disposeOutputUnit(preservingPendingTriggers: Bool = false) -> [PlaybackTrigger] {
    idleStopTimer.cancel()

    guard let outputUnit else {
      return []
    }

    self.outputUnit = nil

    let (disposed, pendingTriggers) = outputUnit.dispose(preservingPendingTriggers: preservingPendingTriggers)

    if !disposed {
      trackOrphanedOutputUnit(outputUnit)
    }

    return pendingTriggers
  }

  private func trackOrphanedOutputUnit(_ unit: HALOutputUnit) {
    orphanedOutputUnits.append(OrphanedOutputUnit(unit: unit))
    scheduleOrphanCleanup()
  }

  private func scheduleOrphanCleanup() {
    guard !orphanedOutputUnits.isEmpty else {
      orphanOutputUnitCleanupTimer.cancel()
      return
    }

    orphanOutputUnitCleanupTimer.schedule(after: Self.orphanCleanupDelay, leeway: Self.timerLeeway) { [weak self] in
      self?.reapOrphanedOutputUnits()
    }
  }

  private func reapOrphanedOutputUnits(abandonPersistentFailures: Bool = false) {
    var remaining: [OrphanedOutputUnit] = []

    for var orphan in orphanedOutputUnits {
      let (disposed, _) = orphan.unit.dispose()

      if disposed {
        continue
      }

      orphan.disposalAttempts += 1

      if abandonPersistentFailures || orphan.disposalAttempts >= Self.maximumOrphanDisposalAttempts {
        Log.error("Abandoning orphaned output unit after \(orphan.disposalAttempts) failed disposal attempts.")
        continue
      }

      remaining.append(orphan)
    }

    self.orphanedOutputUnits = remaining

    scheduleOrphanCleanup()
  }

  private func teardownOutputDevice() {
    cancelDevicePropertyObservations()
    disposeOutputUnit()

    self.currentDevice = nil
    self.hasLoggedBufferSizeError = false
    self.configurationRetryCooldownTracker.reset()
  }
}

@MainActor
private final class ClickMonitor {
  private(set) var isEnabled = true
  private(set) var isSuspended = true

  private let startDate = Date.now
  private let soundEffectManager: SoundEffectManager
  private let eventTap: EventTap

  init(soundEffectManager: SoundEffectManager) throws {
    self.soundEffectManager = soundEffectManager
    self.eventTap = try EventTap(
      location: .cghidEventTap,
      observing: [.leftMouseDown, .leftMouseUp, .otherMouseDown, .otherMouseUp, .rightMouseDown, .rightMouseUp]
    )

    eventTap.eventObserver = { [weak self] event in
      self?.handleEvent(event)
    }

    updateEventTapState()
  }

  func toggleEnabled() {
    self.isEnabled.toggle()
    updateEventTapState()
  }

  func setOutputDevice(_ device: AudioDevice?) {
    self.isSuspended = (device == nil)

    updateEventTapState()
    soundEffectManager.setOutputDevice(device)
  }

  func handleAudioServiceRestart() {
    self.isSuspended = true

    updateEventTapState()
    soundEffectManager.handleAudioServiceRestart()
  }

  func logDiagnosticReport() {
    let soundEffectManagerState = soundEffectManager.diagnosticState()
    Log.info(
      """
      Diagnostic report:
        Started: \(startDate.formatted(.dateTime))
        Accessibility permission: \(AccessibilityPermission.isGranted)
        Enabled: \(isEnabled)
        Event tap active: \(eventTap.isActive)
        Event tap Mach port valid: \(eventTap.isMachPortValid)
        Suspended: \(isSuspended)
        Output device: \(soundEffectManagerState.outputDeviceName ?? "<none>")
        Sample rate: \(soundEffectManagerState.sampleRate.map { "\(($0 / 1000).formatted()) kHz" } ?? "<none>")
        Buffer frame size: \(soundEffectManagerState.bufferFrameSize.map(String.init) ?? "<none>")
        Output unit running: \(soundEffectManagerState.isRunning)
        Alert gain: \(soundEffectManagerState.alertGain.formatted(.number.precision(.fractionLength(3))))
      """
    )
  }

  private func updateEventTapState() {
    let shouldBeEnabled = isEnabled && !isSuspended

    eventTap.isEnabled = shouldBeEnabled

    if !shouldBeEnabled {
      soundEffectManager.stop()
    }
  }

  private func handleEvent(_ event: CGEvent) {
    guard event.mouseEventSubtype == .touch else {
      return
    }

    switch event.type {
    case .leftMouseDown:
      soundEffectManager.play(soundEffect: .leftClickDown, eventTimestampNanoseconds: event.timestamp)

    case .leftMouseUp:
      soundEffectManager.play(soundEffect: .leftClickUp, eventTimestampNanoseconds: event.timestamp)

    case .otherMouseDown, .rightMouseDown:
      soundEffectManager.play(soundEffect: .rightClickDown, eventTimestampNanoseconds: event.timestamp)

    case .otherMouseUp, .rightMouseUp:
      soundEffectManager.play(soundEffect: .rightClickUp, eventTimestampNanoseconds: event.timestamp)

    default:
      break
    }
  }
}

@MainActor
private final class AppDelegate: NSObject, AgentDelegate {
  private var clickMonitor: ClickMonitor?
  private var defaultAudioDeviceObserver: DefaultAudioDeviceObserver?

  func applicationDidFinishLaunching(_ notification: Notification) {
    do {
      let soundEffectManager = try SoundEffectManager(
        soundFileDirectoryURL: URL(filePath: Configuration.soundFileDirectoryPath, directoryHint: .isDirectory)
      )
      let clickMonitor = try ClickMonitor(soundEffectManager: soundEffectManager)

      self.clickMonitor = clickMonitor
      self.defaultAudioDeviceObserver = DefaultAudioDeviceObserver(
        kind: .systemOutput,
        onServiceRestart: { [weak self] in
          self?.clickMonitor?.handleAudioServiceRestart()
        },
        onFailure: { [weak self] in
          self?.clickMonitor?.setOutputDevice(nil)
        },
        onChange: { [weak self] device in
          let outputDevice = try device.flatMap { try $0.transportType.isBluetooth ? nil : $0 }
          self?.clickMonitor?.setOutputDevice(outputDevice)
        }
      )
    } catch {
      Log.error(error.localizedDescription)
      exit(EXIT_FAILURE)
    }
  }

  func applicationWillTerminate(_ notification: Notification) {
    self.defaultAudioDeviceObserver = nil
    self.clickMonitor = nil
  }

  func handleIPCCommand(_ ipcCommand: IPCCommand) {
    switch ipcCommand {
    case .toggle: clickMonitor?.toggleEnabled()
    case .printLog: clickMonitor?.logDiagnosticReport()
    case .quit: NSApplication.shared.terminate(nil)
    }
  }
}

private enum IPCCommand: String, AgentIPCCommand {
  case toggle
  case printLog = "print-log"
  case quit
}

@main
enum ClickSoundEffects {
  static func main() {
    Agent.run(subsystem: Configuration.subsystem, activationPolicy: .prohibited) {
      AppDelegate()
    }
  }
}
