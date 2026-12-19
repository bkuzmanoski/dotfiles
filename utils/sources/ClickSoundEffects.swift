// Shared: Agent AudioDevice CGEvent Comparable DefaultAudioDeviceObserver EventTap Log MachTimebase OSStatus
// Shared: Permission QueueTimer

import AVFAudio
import AppKit
import Synchronization

private enum Configuration {
  static let subsystem = "industries.britown.ClickSoundEffects"
  static let soundFileDirectoryPath = "~/.dotfiles/utils/assets"
  static let idleStopDelay: Duration = .seconds(20)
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
    case failedToAllocateBuffer
    case unsupportedFormat
    case unsupportedSampleRate(Double)
    case unsupportedChannelCount(AVAudioChannelCount)
    case durationTooShort(Duration)
    case durationTooLong
    case nonFiniteSamples
    case failedToCreateConverter(fromSampleRate: Double, toSampleRate: Double)
    case failedToConvert(underlyingError: any Swift.Error?)

    var errorDescription: String? {
      switch self {
      case .emptyFile:
        "Audio file is empty."

      case .failedToAllocateBuffer:
        "Failed to allocate audio buffer."

      case .unsupportedFormat:
        "Unsupported audio buffer format."

      case .unsupportedSampleRate(let sampleRate):
        "Audio file sample rate (\((sampleRate / 1000).formatted()) kHz) is outside the supported range (\((AudioSourceBuffer.supportedSampleRateRange.lowerBound / 1000).formatted())–\((AudioSourceBuffer.supportedSampleRateRange.upperBound / 1000).formatted()) kHz)."

      case .unsupportedChannelCount(let channelCount):
        "Audio file has \(channelCount) channels (only mono and stereo are supported)."

      case .durationTooShort(let duration):
        "Audio file duration (\(duration.formatted(Self.durationFormatStyle))) is shorter than the minimum (\(AudioSourceBuffer.supportedDurationRange.lowerBound.formatted(Self.durationFormatStyle)))."

      case .durationTooLong:
        "Audio file duration exceeds the maximum (\(AudioSourceBuffer.supportedDurationRange.upperBound.formatted(Self.durationFormatStyle)))."

      case .nonFiniteSamples:
        "Audio file contains non-finite samples."

      case .failedToCreateConverter(let fromSampleRate, let toSampleRate):
        "Failed to create audio converter from \(fromSampleRate) Hz to \(toSampleRate) Hz."

      case .failedToConvert(let underlyingError):
        "Failed to convert audio buffer\(underlyingError.map { ": \($0.localizedDescription)" } ?? ".")"
      }
    }

    private static let durationFormatStyle = Duration.UnitsFormatStyle(
      allowedUnits: [.milliseconds],
      width: .abbreviated,
      fractionalPart: .init(lengthLimits: 0...3, roundingRule: .towardZero)
    )
  }

  let sampleRate: Double
  let frameCount: Int
  let leftChannel: [Float]
  let rightChannel: [Float]

  private static let supportedDurationRange: ClosedRange<Duration> = .milliseconds(1) ... .seconds(1)
  private static let supportedSampleRateRange: ClosedRange<Double> = 8000...384_000
  private static let minimumConverterChunkFrameCount: AVAudioFrameCount = 1024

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

    // Reading from an empty file throws an opaque error (`eofErr` for WAV, `kExtAudioFileError_MaxPacketSizeUnknown`
    // for AAC) rather than returning zero frames.
    guard audioFile.length > 0 else {
      throw Error.emptyFile
    }

    guard supportedSampleRateRange.contains(processingFormat.sampleRate) else {
      throw Error.unsupportedSampleRate(processingFormat.sampleRate)
    }

    guard (1...2).contains(processingFormat.channelCount) else {
      throw Error.unsupportedChannelCount(processingFormat.channelCount)
    }

    // `AVAudioFile.length` is only an estimate for some compressed formats, so read one frame past the maximum instead
    // of trusting it: decoding stays bounded, a full buffer proves the file is too long, and an underestimated length
    // cannot truncate the sound.
    let maximumFrameCount = AVAudioFrameCount(
      (processingFormat.sampleRate * (supportedDurationRange.upperBound / .seconds(1))).rounded(.down)
    )

    guard let pcmBuffer = AVAudioPCMBuffer(pcmFormat: processingFormat, frameCapacity: maximumFrameCount + 1) else {
      throw Error.failedToAllocateBuffer
    }

    try audioFile.read(into: pcmBuffer)

    guard pcmBuffer.frameLength > 0 else {
      throw Error.emptyFile
    }

    guard pcmBuffer.frameLength <= maximumFrameCount else {
      throw Error.durationTooLong
    }

    let duration = Duration.seconds(Double(pcmBuffer.frameLength) / processingFormat.sampleRate)

    guard duration >= supportedDurationRange.lowerBound else {
      throw Error.durationTooShort(duration)
    }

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

    // Use normal priming for zero-latency output at frame 0.
    audioConverter.primeMethod = .normal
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

    var hasProvidedInputData = false

    while true {
      outputBuffer.frameLength = 0

      var conversionError: NSError?

      let conversionStatus = audioConverter.convert(to: outputBuffer, error: &conversionError) { _, inputStatus in
        guard !hasProvidedInputData else {
          inputStatus.pointee = .endOfStream
          return nil
        }

        hasProvidedInputData = true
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
    let channelCount = pcmBuffer.format.channelCount

    precondition(frameCount > 0)
    precondition((1...2).contains(channelCount))

    guard let channelData = pcmBuffer.floatChannelData else {
      throw .unsupportedFormat
    }

    let leftSamples = UnsafeBufferPointer(start: channelData[0], count: frameCount)
    let rightSamples = channelCount == 2 ? UnsafeBufferPointer(start: channelData[1], count: frameCount) : nil

    // Non-finite samples would survive output clamping (NaN fails every comparison, and ±inf × zero gain is NaN) and
    // smear when resampled.
    guard leftSamples.allSatisfy(\.isFinite), rightSamples?.allSatisfy(\.isFinite) ?? true else {
      throw .nonFiniteSamples
    }

    let leftChannel = Array(leftSamples)

    return AudioSourceBuffer(
      sampleRate: pcmBuffer.format.sampleRate,
      leftChannel: leftChannel,
      rightChannel: rightSamples.map(Array.init) ?? leftChannel
    )
  }
}

// Noncopyable planar stereo PCM storage for zero-ARC `Span` mixing on the render thread.
private struct RenderSourceBuffer: ~Copyable {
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
    let mixFrameCount = min(requestedFrameCount, frameCount - startFrame)
    let leftChannelSource = leftChannelStorage.span
    let rightChannelSource = rightChannelStorage.span

    for frameIndex in 0..<mixFrameCount {
      let destinationIndex = destinationOffset + frameIndex

      leftChannelDestination[destinationIndex] += leftChannelSource[startFrame + frameIndex]
      rightChannelDestination[destinationIndex] += rightChannelSource[startFrame + frameIndex]
    }

    return mixFrameCount
  }
}

private struct RenderSourceBank: ~Copyable {
  let count: Int

  private let storage: UnsafeMutablePointer<RenderSourceBuffer>

  init(sources: [AudioSourceBuffer]) {
    precondition(!sources.isEmpty)

    let count = sources.count
    let storage = UnsafeMutablePointer<RenderSourceBuffer>.allocate(capacity: count)

    for (index, source) in sources.enumerated() {
      storage.advanced(by: index).initialize(to: RenderSourceBuffer(source: source))
    }

    self.count = count
    self.storage = storage
  }

  deinit {
    storage.deinitialize(count: count)
    storage.deallocate()
  }

  borrowing func frameCount(at sourceIndex: Int) -> Int {
    return storage.advanced(by: sourceIndex).pointee.frameCount
  }

  borrowing func mix(
    sourceIndex: Int,
    fromFrame startFrame: Int,
    destinationOffset: Int = 0,
    frameCount requestedFrameCount: Int,
    intoLeftChannel leftChannelDestination: inout MutableSpan<Float>,
    rightChannel rightChannelDestination: inout MutableSpan<Float>
  ) -> Int {
    return storage.advanced(by: sourceIndex).pointee.mix(
      fromFrame: startFrame,
      destinationOffset: destinationOffset,
      frameCount: requestedFrameCount,
      intoLeftChannel: &leftChannelDestination,
      rightChannel: &rightChannelDestination
    )
  }
}

private struct PlaybackTrigger: BitwiseCopyable {
  let sourceIndex: UInt8
  let eventTimestampTicks: UInt64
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
    storage.initialize(repeating: PlaybackTrigger(sourceIndex: 0, eventTimestampTicks: 0))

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
  // Match the voice capacity so a single render drain cannot enqueue more triggers than can survive without evicting
  // earlier unplayed voices.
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
    var sourceIndex = 0
    var frameIndex = 0
    var delayFrameCount = 0
    var eventTimestampTicks: UInt64 = 0
    var sequenceNumber: UInt64 = 0
    var isActive = false
  }

  private typealias VoiceBuffer = InlineArray<8, PlaybackVoice>

  static let voiceCapacity = VoiceBuffer.count

  var currentGain: Float
  var earliestVoiceStartFrame: UInt64 = 0

  private static let gainSmoothingDuration: Duration = .milliseconds(5)
  private static let maximumPreservedTriggerSeparationDuration: Duration = .milliseconds(30)

  private let framesPerTick: Double
  private let sourceBank: RenderSourceBank
  private let gainSmoothingStep: Float
  private let maximumPreservedTriggerSeparationFrameCount: Int
  private var voices = VoiceBuffer(repeating: PlaybackVoice())
  private var nextVoiceSequenceNumber: UInt64 = 0
  private var streamFramePosition: UInt64 = 0
  private var lastScheduledVoiceStartFrame: UInt64?
  private var lastScheduledEventTimestampTicks: UInt64?

  init(sources: [AudioSourceBuffer], sampleRate: Double, initialGain: Float) {
    self.currentGain = initialGain
    self.framesPerTick = sampleRate * MachTimebase.secondsPerTick
    self.sourceBank = RenderSourceBank(sources: sources)
    self.gainSmoothingStep = Float(1 / max(1, sampleRate * (Self.gainSmoothingDuration / .seconds(1))))
    self.maximumPreservedTriggerSeparationFrameCount = Int(
      (sampleRate * (Self.maximumPreservedTriggerSeparationDuration / .seconds(1))).rounded()
    )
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
        sourceIndex: UInt8(voice.sourceIndex),
        eventTimestampTicks: voice.eventTimestampTicks
      )
    }

    resetVoices()

    return triggers
  }

  // Must only be called while the output unit is confirmed stopped.
  mutating func resetVoices() {
    self.earliestVoiceStartFrame = 0
    self.nextVoiceSequenceNumber = 0
    self.streamFramePosition = 0
    self.lastScheduledVoiceStartFrame = nil
    self.lastScheduledEventTimestampTicks = nil

    for slotIndex in voices.indices {
      voices[slotIndex] = PlaybackVoice()
    }
  }

  // Real-time audio thread entry point. Returns `true` if any voice is active.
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
      let delayFrameCount = voices[slotIndex].delayFrameCount

      if delayFrameCount >= frameCount {
        voices[slotIndex].delayFrameCount = delayFrameCount - frameCount
        continue
      }

      if delayFrameCount > 0 {
        voices[slotIndex].delayFrameCount = 0
      }

      let sourceIndex = voices[slotIndex].sourceIndex
      let startFrame = voices[slotIndex].frameIndex
      let mixedFrameCount = sourceBank.mix(
        sourceIndex: sourceIndex,
        fromFrame: startFrame,
        destinationOffset: delayFrameCount,
        frameCount: frameCount - delayFrameCount,
        intoLeftChannel: &leftChannelOutput,
        rightChannel: &rightChannelOutput
      )
      let nextFrame = startFrame + mixedFrameCount

      if nextFrame >= sourceBank.frameCount(at: sourceIndex) {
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
      let sourceIndex = Int(trigger.sourceIndex)

      guard sourceIndex < sourceBank.count else {
        return
      }

      let earliestStartFrame = max(streamFramePosition, earliestVoiceStartFrame)

      var scheduledStartFrame = earliestStartFrame

      if let lastStartFrame = lastScheduledVoiceStartFrame,
        let lastTimestamp = lastScheduledEventTimestampTicks
      {
        let elapsedTicks = trigger.eventTimestampTicks > lastTimestamp ? trigger.eventTimestampTicks - lastTimestamp : 0
        let separationFrameCount = UInt64(
          min(Double(elapsedTicks) * framesPerTick, Double(maximumPreservedTriggerSeparationFrameCount)).rounded()
        )

        scheduledStartFrame = max(earliestStartFrame, lastStartFrame &+ separationFrameCount)
      }

      let delayFrameCount = Int(scheduledStartFrame &- streamFramePosition)
      let slotIndex = allocateVoiceSlot()
      let sequenceNumber = nextVoiceSequenceNumber

      self.nextVoiceSequenceNumber &+= 1
      self.lastScheduledVoiceStartFrame = scheduledStartFrame
      self.lastScheduledEventTimestampTicks = trigger.eventTimestampTicks

      voices[slotIndex] = PlaybackVoice(
        sourceIndex: sourceIndex,
        frameIndex: 0,
        delayFrameCount: delayFrameCount,
        eventTimestampTicks: trigger.eventTimestampTicks,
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

// Owns a HAL output unit and its `RenderContext`. Resets or frees render state only after the unit stops or is
// disposed, preventing races and use-after-free if either operation fails.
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

  enum State {
    case stopped
    case running
    case stopFailed
    case disposed
  }

  let device: AudioDevice
  let sampleRate: Double
  let maximumFramesPerSlice: UInt32
  private(set) var state: State = .stopped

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

  private let audioUnit: AudioUnit
  private let renderContext: UnsafeMutablePointer<RenderContext>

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

    self.device = device
    self.sampleRate = sampleRate
    self.maximumFramesPerSlice = maximumFramesPerSlice
    self.audioUnit = audioUnit
    self.renderContext = renderContext
  }

  deinit {
    if state != .disposed {
      // Free `renderContext` only after the output unit is stopped and disposed. Otherwise, leak it rather than risk
      // a use-after-free in an active Core Audio render callback.
      dispose()
    }
  }

  func start(initialGain: Float, preRollDuration: Duration, initialTriggers: [PlaybackTrigger] = []) throws(Error) {
    guard state == .stopped else {
      throw .notStopped
    }

    let earliestVoiceStartFrame = UInt64((sampleRate * (max(.zero, preRollDuration) / .seconds(1))).rounded(.up))

    updateTargetGain(initialGain)

    withStoppedRenderContext { context in
      // `streamFramePosition` resets to 0 on stop, so `earliestVoiceStartFrame` equals the pre-roll frame count.
      context.renderState.pointee.earliestVoiceStartFrame = earliestVoiceStartFrame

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

    self.state = .running
  }

  @discardableResult
  func stop(
    preservingPendingTriggers shouldPreservePendingTriggers: Bool = false
  ) -> (isStopped: Bool, pendingTriggers: [PlaybackTrigger]) {
    switch state {
    case .stopped, .disposed:
      return (true, [])

    case .running, .stopFailed:
      let status = AudioOutputUnitStop(audioUnit)

      guard status == noErr else {
        self.state = .stopFailed
        Self.logStatus(status, operationName: "AudioOutputUnitStop")

        return (false, [])
      }

      self.state = .stopped

      let pendingTriggers: [PlaybackTrigger] = withStoppedRenderContext { context in
        guard shouldPreservePendingTriggers else {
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
  func dispose(
    preservingPendingTriggers shouldPreservePendingTriggers: Bool = false
  ) -> (isDisposed: Bool, pendingTriggers: [PlaybackTrigger]) {
    guard state != .disposed else {
      return (true, [])
    }

    let (isStopped, pendingTriggers) = stop(preservingPendingTriggers: shouldPreservePendingTriggers)

    guard isStopped else {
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

    self.state = .disposed

    Self.deallocateRenderContext(renderContext)

    return (true, pendingTriggers)
  }

  func enqueueTrigger(_ trigger: PlaybackTrigger) {
    guard state == .running else {
      return
    }

    renderContext.pointee.control.pointee.playbackTriggerQueue.enqueue(trigger)
  }

  func updateTargetGain(_ gain: Float) {
    guard state != .disposed else {
      return
    }

    renderContext.pointee.control.pointee.storeTargetGain(gain)

    if state == .stopped {
      withStoppedRenderContext { context in
        context.renderState.pointee.currentGain = gain
      }
    }
  }

  private func withStoppedRenderContext<Result>(_ body: (RenderContext) -> Result) -> Result {
    precondition(state == .stopped, "Render state may only be mutated while the output unit is stopped")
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
    _ propertyIdentifier: AudioUnitPropertyID,
    scope: AudioUnitScope,
    on audioUnit: AudioUnit,
    value: Value,
    operationName: String
  ) throws(Error) {
    try checkStatus(
      withUnsafePointer(to: value) { valuePointer in
        AudioUnitSetProperty(
          audioUnit,
          propertyIdentifier,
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

private struct CooldownTracker {
  var isActive: Bool {
    guard let startedAt else {
      return false
    }

    return ContinuousClock.now - startedAt < interval
  }

  private let interval: Duration
  private var startedAt: ContinuousClock.Instant?

  init(interval: Duration, startedAt: ContinuousClock.Instant? = nil) {
    self.interval = interval
    self.startedAt = startedAt
  }

  mutating func start() {
    self.startedAt = .now
  }

  mutating func reset() {
    self.startedAt = nil
  }
}

// Confines all mutable audio state to `playbackQueue`; queue entry points and teardowns assert
// `dispatchPrecondition(condition: .onQueue(playbackQueue))`.
private final class SoundEffectManager: @unchecked Sendable {
  struct DiagnosticState: Sendable {
    let outputDeviceName: String?
    let sampleRate: Double?
    let bufferFrameSize: UInt32?
    let isOutputUnitRunning: Bool
    let alertGain: Float
    let timeSinceLastOutputUnitStop: Duration?
    let isWarmRestartPreRollArmed: Bool
  }

  enum Error: Swift.Error, LocalizedError {
    case soundFileDirectoryNotFound(path: String)
    case invalidSoundFileDirectoryPath(String)
    case soundFileNotFound(soundEffect: SoundEffect, path: String)
    case failedToLoadSoundFile(soundEffect: SoundEffect, path: String, underlyingError: any Swift.Error)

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
      }
    }
  }

  private final class ActiveState {
    let alertVolumeObservationTask: Task<Void, Never>
    var orphanedOutputUnitCleanupTimer: QueueTimer
    var deviceSession: DeviceSession?
    var orphanedOutputUnits: [OrphanedOutputUnit] = []
    var restartPolicy = OutputUnitRestartPolicy()
    var cachedAlertGain: Float
    var alertVolumeRefreshCooldownTracker = CooldownTracker(
      interval: SoundEffectManager.alertVolumeRefreshInterval,
      startedAt: .now
    )
    var nextDeviceSessionIdentifier: UInt64 = 0

    init(
      initialAlertGain: Float,
      alertVolumeObservationTask: Task<Void, Never>,
      orphanedOutputUnitCleanupTimer: consuming QueueTimer
    ) {
      self.cachedAlertGain = initialAlertGain
      self.alertVolumeObservationTask = alertVolumeObservationTask
      self.orphanedOutputUnitCleanupTimer = orphanedOutputUnitCleanupTimer
    }

    deinit {
      alertVolumeObservationTask.cancel()
    }

    func preRollDuration(for device: AudioDevice) -> Duration {
      let hasFailedStop = orphanedOutputUnits.contains {
        $0.outputUnit.device == device && $0.outputUnit.state == .stopFailed
      }
      return restartPolicy.preRollDuration(for: device, hasFailedStop: hasFailedStop)
    }
  }

  private final class DeviceSession {
    enum OutputUnitState {
      case unconfigured(configurationRetryCooldownTracker: CooldownTracker? = nil)
      case configured(HALOutputUnit)

      mutating func recordConfigurationFailure() {
        self = .unconfigured(
          configurationRetryCooldownTracker: CooldownTracker(
            interval: SoundEffectManager.configurationRetryInterval,
            startedAt: .now
          )
        )
      }
    }

    let identifier: UInt64
    let device: AudioDevice
    var idleStopTimer: QueueTimer
    var outputUnitState: OutputUnitState = .unconfigured()
    var hasLoggedBufferFrameSizeError = false

    var outputUnit: HALOutputUnit? {
      if case .configured(let outputUnit) = outputUnitState {
        outputUnit
      } else {
        nil
      }
    }

    private var propertyObservationRetryCooldownTracker = CooldownTracker(
      interval: SoundEffectManager.propertyObservationRetryInterval
    )
    private var sampleRateObservationTask: Task<Void, Never>?
    private var bufferFrameSizeObservationTask: Task<Void, Never>?

    init(identifier: UInt64, device: AudioDevice, idleStopTimer: consuming QueueTimer) {
      self.identifier = identifier
      self.device = device
      self.idleStopTimer = idleStopTimer
    }

    deinit {
      cancelPropertyObservationTasks()
    }

    func startPropertyObservationTasksIfNeeded(
      ignoringCooldown shouldIgnoreCooldown: Bool = false,
      makeSampleRateTask: () -> Task<Void, Never>?,
      makeBufferFrameSizeTask: () -> Task<Void, Never>?
    ) {
      guard
        sampleRateObservationTask == nil || bufferFrameSizeObservationTask == nil,
        shouldIgnoreCooldown || !propertyObservationRetryCooldownTracker.isActive
      else {
        return
      }

      if sampleRateObservationTask == nil {
        self.sampleRateObservationTask = makeSampleRateTask()
      }

      if bufferFrameSizeObservationTask == nil {
        self.bufferFrameSizeObservationTask = makeBufferFrameSizeTask()
      }

      if sampleRateObservationTask == nil || bufferFrameSizeObservationTask == nil {
        self.propertyObservationRetryCooldownTracker.start()
      } else {
        self.propertyObservationRetryCooldownTracker.reset()
      }
    }

    func cancelPropertyObservationTasks() {
      sampleRateObservationTask?.cancel()
      bufferFrameSizeObservationTask?.cancel()

      self.sampleRateObservationTask = nil
      self.bufferFrameSizeObservationTask = nil
      self.propertyObservationRetryCooldownTracker.reset()
    }
  }

  private struct OutputUnitRestartPolicy {
    // On built-in speakers (macOS 27.3), `AudioOutputUnitStop` mutes output at ~35 ms but postpones hardware shutdown
    // until ~585 ms. Restarting before shutdown completes triggers a 5–7 ms fade-in that masks a click's initial
    // transient. Applying a silent pre-roll on restarts within the warm-restart window holds playback until after the
    // fade-in (with margin on both timings) without adding latency to cold starts.
    private static let warmRestartPreRollWindow: Duration = .seconds(1)
    private static let warmRestartPreRollDuration: Duration = .milliseconds(10)

    private var lastStopTimes: [AudioDevice: ContinuousClock.Instant] = [:]

    func timeSinceLastStop(for device: AudioDevice) -> Duration? {
      return lastStopTimes[device].map { ContinuousClock.now - $0 }
    }

    func preRollDuration(for device: AudioDevice, hasFailedStop: Bool) -> Duration {
      // A failed stop leaves the actual stop time unknown. Treat restarts as warm until cleanup completes.
      if hasFailedStop {
        return Self.warmRestartPreRollDuration
      }

      // Tracking local stops rather than observing `kAudioDevicePropertyDeviceIsRunningSomewhere` avoids an extra Core
      // Audio listener and retry lifecycle, at the cost of missing restarts ~35–585 ms after another process stops
      // audio while this output unit is stopped.
      guard let elapsed = timeSinceLastStop(for: device), elapsed < Self.warmRestartPreRollWindow else {
        return .zero
      }

      return Self.warmRestartPreRollDuration
    }

    mutating func recordStop(for device: AudioDevice) {
      self.lastStopTimes[device] = .now
    }

    mutating func reset() {
      self.lastStopTimes.removeAll()
    }
  }

  private struct OrphanedOutputUnit {
    let outputUnit: HALOutputUnit
    var disposalAttempts = 0
  }

  // At 48 kHz, 128 frames balances median playback latency (~5.6 ms) and CPU usage. Halving the buffer saves another
  // ~2 ms but increases audio stack CPU usage by ~50%.
  private static let preferredBufferFrameSize: UInt32 = 128
  private static let defaultMaximumFramesPerSlice: UInt32 = 4096
  private static let maximumSupportedFramesPerSlice: UInt32 = 8192
  private static let timerLeeway: Duration = .milliseconds(250)
  private static let alertVolumeRefreshInterval: Duration = .seconds(1)
  private static let configurationRetryInterval: Duration = .seconds(2)
  private static let propertyObservationRetryInterval: Duration = .seconds(2)
  private static let orphanedOutputUnitCleanupDelay: Duration = .seconds(2)
  private static let maximumOrphanedOutputUnitDisposalAttempts = 5

  private let sourceBuffers: [AudioSourceBuffer]
  private let idleStopDelay: Duration
  private let playbackQueue = DispatchSerialQueue(label: "\(Configuration.subsystem).playback", qos: .userInteractive)
  private let playbackQueueKey = DispatchSpecificKey<Void>()
  private var activeState: ActiveState?

  init(soundFileDirectoryURL: URL, idleStopDelay: Duration) throws(Error) {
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

      let soundFileURL = soundFileDirectoryURL.appending(path: soundEffect.fileName)
      let soundFilePath = soundFileURL.path(percentEncoded: false)

      guard FileManager.default.fileExists(atPath: soundFilePath) else {
        throw .soundFileNotFound(soundEffect: soundEffect, path: soundFilePath)
      }

      do {
        return try AudioSourceBuffer.load(from: soundFileURL)
      } catch {
        throw .failedToLoadSoundFile(soundEffect: soundEffect, path: soundFilePath, underlyingError: error)
      }
    }

    self.idleStopDelay = idleStopDelay

    playbackQueue.setSpecific(key: playbackQueueKey, value: ())

    playbackQueue.sync {
      let alertVolumeObservationTask = Task { [weak self] in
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

      let orphanedOutputUnitCleanupTimer = QueueTimer(dispatchQueue: playbackQueue) { [weak self] in
        guard let self, let activeState = self.activeState else {
          return
        }

        self.reapOrphanedOutputUnits(in: activeState)
      }

      self.activeState = ActiveState(
        initialAlertGain: AlertVolume.currentLinearGain(),
        alertVolumeObservationTask: alertVolumeObservationTask,
        orphanedOutputUnitCleanupTimer: orphanedOutputUnitCleanupTimer
      )
    }
  }

  deinit {
    invalidate()
  }

  func invalidate() {
    performOnPlaybackQueueSync {
      guard let activeState = activeState.take() else {
        return
      }

      activeState.alertVolumeObservationTask.cancel()
      activeState.orphanedOutputUnitCleanupTimer.cancel()
      clearOutputDevice(in: activeState)
      reapOrphanedOutputUnits(in: activeState, shouldAbandonPersistentFailures: true)
    }
  }

  func setOutputDevice(_ device: AudioDevice?) {
    playbackQueue.async { [weak self] in
      self?.configureOutputDevice(device)
    }
  }

  func play(soundEffect: SoundEffect, eventTimestampTicks: UInt64) {
    let trigger = PlaybackTrigger(
      sourceIndex: soundEffect.rawValue,
      eventTimestampTicks: eventTimestampTicks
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

  func diagnosticState() -> DiagnosticState? {
    return performOnPlaybackQueueSync {
      guard let activeState else {
        return nil
      }

      let currentDevice = activeState.deviceSession?.device
      let isOutputUnitRunning = activeState.deviceSession?.outputUnit?.state == .running
      let timeSinceLastOutputUnitStop = currentDevice.flatMap { activeState.restartPolicy.timeSinceLastStop(for: $0) }
      let isWarmRestartPreRollArmed =
        !isOutputUnitRunning && (currentDevice.map { activeState.preRollDuration(for: $0) != .zero } ?? false)

      return DiagnosticState(
        outputDeviceName: currentDevice.flatMap { try? $0.name },
        sampleRate: currentDevice.flatMap { try? $0.nominalSampleRate },
        bufferFrameSize: currentDevice.flatMap { try? $0.bufferFrameSize },
        isOutputUnitRunning: isOutputUnitRunning,
        alertGain: activeState.cachedAlertGain,
        timeSinceLastOutputUnitStop: timeSinceLastOutputUnitStop,
        isWarmRestartPreRollArmed: isWarmRestartPreRollArmed
      )
    }
  }

  private func performOnPlaybackQueueSync<Result>(_ work: () -> Result) -> Result {
    return DispatchQueue.getSpecific(key: playbackQueueKey) != nil ? work() : playbackQueue.sync(execute: work)
  }

  private func refreshAlertVolume(ignoringCooldown shouldIgnoreCooldown: Bool = false) {
    dispatchPrecondition(condition: .onQueue(playbackQueue))

    guard let activeState else {
      return
    }

    refreshAlertVolume(in: activeState, ignoringCooldown: shouldIgnoreCooldown)
  }

  private func refreshAlertVolume(in activeState: ActiveState, ignoringCooldown shouldIgnoreCooldown: Bool = false) {
    guard shouldIgnoreCooldown || !activeState.alertVolumeRefreshCooldownTracker.isActive else {
      return
    }

    let gain = AlertVolume.currentLinearGain()

    activeState.cachedAlertGain = gain
    activeState.alertVolumeRefreshCooldownTracker.start()
    activeState.deviceSession?.outputUnit?.updateTargetGain(gain)
  }

  private func configureOutputDevice(_ device: AudioDevice?) {
    dispatchPrecondition(condition: .onQueue(playbackQueue))

    guard let activeState, device != activeState.deviceSession?.device else {
      return
    }

    clearOutputDevice(in: activeState)

    guard let device else {
      reapOrphanedOutputUnits(in: activeState)
      return
    }

    let idleStopTimer = QueueTimer(dispatchQueue: playbackQueue) { [weak self] in
      self?.stopOutputUnit()
    }

    let session = DeviceSession(
      identifier: activeState.nextDeviceSessionIdentifier,
      device: device,
      idleStopTimer: idleStopTimer
    )

    activeState.nextDeviceSessionIdentifier &+= 1
    activeState.deviceSession = session

    // Retain `deviceSession` on transient failure so subsequent clicks can retry initialization.
    configureDeviceSession(session, in: activeState)
  }

  private func clearOutputDevice(in activeState: ActiveState) {
    dispatchPrecondition(condition: .onQueue(playbackQueue))

    guard let session = activeState.deviceSession else {
      return
    }

    session.cancelPropertyObservationTasks()
    disposeOutputUnit(in: activeState, for: session)

    activeState.deviceSession = nil
  }

  private func resetForAudioServiceRestart() {
    dispatchPrecondition(condition: .onQueue(playbackQueue))

    guard let activeState else {
      return
    }

    Log.info("Core Audio service restarted. Resetting output unit state.")
    clearOutputDevice(in: activeState)
    reapOrphanedOutputUnits(in: activeState)
    activeState.restartPolicy.reset()
  }

  private func configureDeviceSession(
    _ session: DeviceSession,
    in activeState: ActiveState,
    requiredFramesPerSlice: UInt32? = nil,
    startWithTriggers initialTriggers: [PlaybackTrigger]? = nil,
    failureContext: String = "configure output device"
  ) {
    do {
      try rebuildOutputUnit(
        in: activeState,
        for: session,
        requiredFramesPerSlice: requiredFramesPerSlice,
        startWithTriggers: initialTriggers
      )
      startPropertyObservationTasksIfNeeded(for: session, ignoringCooldown: true)
    } catch {
      recordConfigurationFailure(error, in: activeState, for: session, context: failureContext)
    }
  }

  private func startPropertyObservationTasksIfNeeded(
    for session: DeviceSession,
    ignoringCooldown shouldIgnoreCooldown: Bool = false
  ) {
    session.startPropertyObservationTasksIfNeeded(
      ignoringCooldown: shouldIgnoreCooldown,
      makeSampleRateTask: { observeSampleRate(for: session) },
      makeBufferFrameSizeTask: { observeBufferFrameSize(for: session) }
    )
  }

  private func observeSampleRate(for session: DeviceSession) -> Task<Void, Never>? {
    return observeProperty(
      for: session,
      stream: try session.device.nominalSampleRateUpdates(),
      onUpdate: { manager, activeState, session, sampleRate in
        manager.handleSampleRateChange(sampleRate, in: activeState, for: session)
      }
    )
  }

  private func observeBufferFrameSize(for session: DeviceSession) -> Task<Void, Never>? {
    return observeProperty(
      for: session,
      stream: try session.device.bufferFrameSizeUpdates(),
      onUpdate: { manager, activeState, session, bufferFrameSize in
        manager.reconfigureOutputUnitIfNeeded(
          forBufferFrameSize: bufferFrameSize,
          in: activeState,
          for: session
        )
      }
    )
  }

  private func observeProperty<Value: Sendable>(
    for session: DeviceSession,
    stream: @autoclosure () throws(AudioDevice.Error) -> AsyncStream<Value>,
    onUpdate: @escaping @Sendable (SoundEffectManager, ActiveState, DeviceSession, Value) -> Void
  ) -> Task<Void, Never>? {
    do {
      let updates = try stream()
      return Task { [weak self, sessionIdentifier = session.identifier] in
        for await value in updates {
          guard let self else {
            break
          }

          playbackQueue.async { [weak self] in
            guard
              let self,
              let activeState,
              let session = activeState.deviceSession,
              session.identifier == sessionIdentifier
            else {
              return
            }

            onUpdate(self, activeState, session, value)
          }
        }
      }
    } catch {
      Log.error(error.localizedDescription)
      return nil
    }
  }

  private func handleSampleRateChange(
    _ sampleRate: Double,
    in activeState: ActiveState,
    for session: DeviceSession
  ) {
    dispatchPrecondition(condition: .onQueue(playbackQueue))

    if let outputUnit = session.outputUnit, sampleRate == outputUnit.sampleRate {
      return
    }

    session.hasLoggedBufferFrameSizeError = false

    reconfigureOutputUnit(
      in: activeState,
      for: session,
      sampleRate: sampleRate,
      failureContext: "sample rate \(sampleRate) Hz"
    )
  }

  private func reconfigureOutputUnitIfNeeded(
    forBufferFrameSize bufferFrameSize: UInt32,
    in activeState: ActiveState,
    for session: DeviceSession
  ) {
    dispatchPrecondition(condition: .onQueue(playbackQueue))

    guard let outputUnit = session.outputUnit, bufferFrameSize > outputUnit.maximumFramesPerSlice else {
      return
    }

    Log.info(
      "Output device buffer frame size (\(bufferFrameSize)) exceeded output unit slice limit (\(outputUnit.maximumFramesPerSlice)). Rebuilding output unit."
    )

    reconfigureOutputUnit(
      in: activeState,
      for: session,
      requiredFramesPerSlice: bufferFrameSize,
      failureContext: "buffer frame size \(bufferFrameSize)"
    )
  }

  private func reconfigureOutputUnit(
    in activeState: ActiveState,
    for session: DeviceSession,
    sampleRate: Double? = nil,
    requiredFramesPerSlice: UInt32? = nil,
    failureContext: String
  ) {
    let wasRunning = session.outputUnit?.state == .running
    let pendingTriggers = disposeOutputUnit(
      in: activeState,
      for: session,
      preservingPendingTriggers: wasRunning
    )
    let triggersToStart = wasRunning ? pendingTriggers : nil

    do {
      try rebuildOutputUnit(
        in: activeState,
        for: session,
        sampleRate: sampleRate,
        requiredFramesPerSlice: requiredFramesPerSlice,
        startWithTriggers: triggersToStart
      )
    } catch {
      recordConfigurationFailure(
        error,
        in: activeState,
        for: session,
        context: "reconfigure output unit for \(failureContext)"
      )
    }
  }

  private func rebuildOutputUnit(
    in activeState: ActiveState,
    for session: DeviceSession,
    sampleRate: Double? = nil,
    requiredFramesPerSlice: UInt32? = nil,
    startWithTriggers initialTriggers: [PlaybackTrigger]? = nil
  ) throws {
    precondition(session.outputUnit == nil, "Existing output unit must be disposed before rebuilding.")

    let resolvedSampleRate = try sampleRate ?? session.device.nominalSampleRate

    let outputUnit = try buildOutputUnit(
      in: activeState,
      for: session,
      sampleRate: resolvedSampleRate,
      requiredFramesPerSlice: requiredFramesPerSlice
    )

    session.outputUnitState = .configured(outputUnit)

    if let initialTriggers {
      try startOutputUnit(outputUnit, in: activeState, for: session, withInitialTriggers: initialTriggers)
    }
  }

  private func buildOutputUnit(
    in activeState: ActiveState,
    for session: DeviceSession,
    sampleRate: Double,
    requiredFramesPerSlice: UInt32? = nil
  ) throws -> HALOutputUnit {
    dispatchPrecondition(condition: .onQueue(playbackQueue))

    reapOrphanedOutputUnits(in: activeState)

    let device = session.device
    let resampledBuffers = try sourceBuffers.map { try $0.resampled(to: sampleRate) }
    let bufferFrameSizeRange =
      performBufferFrameSizeOperation(in: session, "read buffer frame size range", try device.bufferFrameSizeRange)
      ?? nil
    let currentBufferFrameSize =
      performBufferFrameSizeOperation(in: session, "read buffer frame size", try device.bufferFrameSize) ?? 0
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
      initialGain: activeState.cachedAlertGain,
      maximumFramesPerSlice: maximumFramesPerSlice
    )

    performBufferFrameSizeOperation(
      in: session,
      "set buffer frame size to \(targetBufferFrameSize) frames",
      try device.setBufferFrameSize(targetBufferFrameSize)
    )

    return outputUnit
  }

  private func recordConfigurationFailure(
    _ error: any Swift.Error,
    in activeState: ActiveState,
    for session: DeviceSession,
    context: String
  ) {
    Log.error("Failed to \(context): \(error.localizedDescription)")

    disposeOutputUnit(in: activeState, for: session)

    session.outputUnitState.recordConfigurationFailure()
  }

  @discardableResult
  private func performBufferFrameSizeOperation<Result>(
    in session: DeviceSession,
    _ operationDescription: String,
    _ operation: @autoclosure () throws(AudioDevice.Error) -> Result
  ) -> Result? {
    do {
      return try operation()
    } catch {
      logBufferFrameSizeErrorOnce(in: session, "Failed to \(operationDescription): \(error.localizedDescription)")
      return nil
    }
  }

  private func logBufferFrameSizeErrorOnce(in session: DeviceSession, _ message: String) {
    guard !session.hasLoggedBufferFrameSizeError else {
      return
    }

    session.hasLoggedBufferFrameSizeError = true

    Log.error(message)
  }

  private func play(trigger: PlaybackTrigger) {
    dispatchPrecondition(condition: .onQueue(playbackQueue))

    guard let activeState, let session = activeState.deviceSession else {
      return
    }

    switch session.outputUnitState {
    case .configured(let outputUnit) where outputUnit.state == .running:
      refreshAlertVolume(in: activeState)

      guard activeState.cachedAlertGain > 0 else {
        return
      }

      outputUnit.enqueueTrigger(trigger)
      scheduleIdleStop(for: session)

    case .unconfigured(let configurationRetryCooldownTracker):
      refreshAlertVolume(in: activeState, ignoringCooldown: true)

      guard activeState.cachedAlertGain > 0, configurationRetryCooldownTracker?.isActive != true else {
        return
      }

      configureDeviceSession(session, in: activeState, startWithTriggers: [trigger])

    case .configured:
      refreshAlertVolume(in: activeState, ignoringCooldown: true)

      guard activeState.cachedAlertGain > 0 else {
        return
      }

      startPropertyObservationTasksIfNeeded(for: session)

      if let currentBufferFrameSize = performBufferFrameSizeOperation(
        in: session,
        "read buffer frame size",
        try session.device.bufferFrameSize
      ) {
        reconfigureOutputUnitIfNeeded(forBufferFrameSize: currentBufferFrameSize, in: activeState, for: session)
      }

      guard let outputUnit = session.outputUnit else {
        return
      }

      do {
        try startOutputUnit(outputUnit, in: activeState, for: session, withInitialTriggers: [trigger])
      } catch {
        // Rebuild the output unit once if it became stale (e.g. after sleep or wake).
        Log.error("\(error.localizedDescription). Rebuilding output unit.")
        disposeOutputUnit(in: activeState, for: session)
        configureDeviceSession(
          session,
          in: activeState,
          startWithTriggers: [trigger],
          failureContext: "recover output unit playback"
        )
      }
    }
  }

  private func startOutputUnit(
    _ outputUnit: HALOutputUnit,
    in activeState: ActiveState,
    for session: DeviceSession,
    withInitialTriggers initialTriggers: [PlaybackTrigger]
  ) throws(HALOutputUnit.Error) {
    dispatchPrecondition(condition: .onQueue(playbackQueue))

    try outputUnit.start(
      initialGain: activeState.cachedAlertGain,
      preRollDuration: activeState.preRollDuration(for: outputUnit.device),
      initialTriggers: initialTriggers
    )
    scheduleIdleStop(for: session)
  }

  private func scheduleIdleStop(for session: DeviceSession) {
    session.idleStopTimer.schedule(after: idleStopDelay, leeway: Self.timerLeeway)
  }

  private func stopOutputUnit() {
    dispatchPrecondition(condition: .onQueue(playbackQueue))

    guard let activeState, let session = activeState.deviceSession else {
      return
    }

    stopOutputUnit(in: activeState, for: session)
  }

  private func stopOutputUnit(in activeState: ActiveState, for session: DeviceSession) {
    session.idleStopTimer.cancel()

    guard let outputUnit = session.outputUnit else {
      return
    }

    let (isStopped, _) = withOutputUnitStopTracking(for: outputUnit, in: activeState) {
      outputUnit.stop()
    }

    if !isStopped {
      // Detach the output unit so subsequent clicks create an isolated replacement instead of mutating or resetting its
      // state.
      trackOrphanedOutputUnit(outputUnit, in: activeState)
      session.outputUnitState = .unconfigured()
    }
  }

  @discardableResult
  private func disposeOutputUnit(
    in activeState: ActiveState,
    for session: DeviceSession,
    preservingPendingTriggers shouldPreservePendingTriggers: Bool = false
  ) -> [PlaybackTrigger] {
    dispatchPrecondition(condition: .onQueue(playbackQueue))

    session.idleStopTimer.cancel()

    guard let outputUnit = session.outputUnit else {
      return []
    }

    session.outputUnitState = .unconfigured()

    let (isDisposed, pendingTriggers) = withOutputUnitStopTracking(for: outputUnit, in: activeState) {
      outputUnit.dispose(preservingPendingTriggers: shouldPreservePendingTriggers)
    }

    if !isDisposed {
      trackOrphanedOutputUnit(outputUnit, in: activeState)
    }

    return pendingTriggers
  }

  private func withOutputUnitStopTracking<Result>(
    for outputUnit: HALOutputUnit,
    in activeState: ActiveState,
    _ operation: () -> Result
  ) -> Result {
    let previousState = outputUnit.state
    let result = operation()

    switch (previousState, outputUnit.state) {
    case (.running, .stopped), (.running, .disposed), (.stopFailed, .stopped), (.stopFailed, .disposed):
      activeState.restartPolicy.recordStop(for: outputUnit.device)

    default:
      break
    }

    return result
  }

  private func trackOrphanedOutputUnit(_ outputUnit: HALOutputUnit, in activeState: ActiveState) {
    activeState.orphanedOutputUnits.append(OrphanedOutputUnit(outputUnit: outputUnit))
    scheduleOrphanedOutputUnitCleanup(in: activeState)
  }

  private func scheduleOrphanedOutputUnitCleanup(in activeState: ActiveState) {
    guard !activeState.orphanedOutputUnits.isEmpty else {
      activeState.orphanedOutputUnitCleanupTimer.cancel()
      return
    }

    activeState.orphanedOutputUnitCleanupTimer.schedule(
      after: Self.orphanedOutputUnitCleanupDelay,
      leeway: Self.timerLeeway
    )
  }

  private func reapOrphanedOutputUnits(in activeState: ActiveState, shouldAbandonPersistentFailures: Bool = false) {
    dispatchPrecondition(condition: .onQueue(playbackQueue))

    var remainingOrphanedOutputUnits: [OrphanedOutputUnit] = []

    for var orphanedOutputUnit in activeState.orphanedOutputUnits {
      let (isDisposed, _) = withOutputUnitStopTracking(for: orphanedOutputUnit.outputUnit, in: activeState) {
        orphanedOutputUnit.outputUnit.dispose()
      }

      if isDisposed {
        continue
      }

      orphanedOutputUnit.disposalAttempts += 1

      if shouldAbandonPersistentFailures
        || orphanedOutputUnit.disposalAttempts >= Self.maximumOrphanedOutputUnitDisposalAttempts
      {
        Log.error(
          "Abandoning orphaned output unit after \(orphanedOutputUnit.disposalAttempts) failed disposal attempts."
        )
        continue
      }

      remainingOrphanedOutputUnits.append(orphanedOutputUnit)
    }

    activeState.orphanedOutputUnits = remainingOrphanedOutputUnits

    scheduleOrphanedOutputUnitCleanup(in: activeState)
  }
}

@MainActor
private final class ClickSoundController: AgentController {
  private let soundEffectManager: SoundEffectManager
  private let eventTap: EventTap
  private var defaultAudioDeviceObserver: DefaultAudioDeviceObserver?
  private var isEnabled = true
  private var isSuspended = true

  init(soundEffectManager: SoundEffectManager) throws {
    self.soundEffectManager = soundEffectManager
    self.eventTap = try EventTap(
      location: .cghidEventTap,
      observing: [.leftMouseDown, .leftMouseUp, .otherMouseDown, .otherMouseUp, .rightMouseDown, .rightMouseUp]
    )

    eventTap.eventObserver = { [weak self] event in
      self?.handleEventTapEvent(event)
    }

    self.defaultAudioDeviceObserver = DefaultAudioDeviceObserver(
      kind: .systemOutput,
      onServiceRestart: { [weak self] in
        self?.handleAudioServiceRestart()
      },
      onFailure: { [weak self] in
        self?.setOutputDevice(nil)
      },
      onChange: { [weak self] device in
        let outputDevice = try device.flatMap { try $0.transportType.isBluetooth ? nil : $0 }
        self?.setOutputDevice(outputDevice)
      }
    )

    updateEventTapState()
  }

  isolated deinit {
    invalidate()
  }

  func handleCommand(_ command: ToggleAgentCommand) {
    switch command {
    case .toggle: toggleEnabled()
    }
  }

  func invalidate() {
    // Invalidate explicitly rather than relying on `soundEffectManager`'s own `deinit` as an in-flight playback-queue
    // closure or observation task can retain it past the controller's deallocation, deferring HAL output unit disposal
    // past exit. `invalidate()` drains the playback queue synchronously.
    soundEffectManager.invalidate()
  }

  func diagnosticLines() -> [String] {
    guard let soundEffectManagerState = soundEffectManager.diagnosticState() else {
      return []
    }

    let lastOutputUnitStopDescription =
      soundEffectManagerState.timeSinceLastOutputUnitStop.map {
        "\($0.formatted(.units(allowed: [.milliseconds], width: .abbreviated))) ago"
      } ?? "<none>"

    return
      [
        Permission.inputMonitoring.diagnosticLine,
        "Enabled: \(isEnabled)"
      ]
      + eventTap.diagnosticLines
      + [
        "Suspended: \(isSuspended)",
        "Output device: \(soundEffectManagerState.outputDeviceName ?? "<none>")",
        "Sample rate: \(soundEffectManagerState.sampleRate.map { "\(($0 / 1000).formatted()) kHz" } ?? "<none>")",
        "Buffer frame size: \(soundEffectManagerState.bufferFrameSize.map(String.init) ?? "<none>")",
        "Output unit running: \(soundEffectManagerState.isOutputUnitRunning)",
        "Last output unit stop: \(lastOutputUnitStopDescription)",
        "Warm restart pre-roll armed: \(soundEffectManagerState.isWarmRestartPreRollArmed)",
        "Alert gain: \(soundEffectManagerState.alertGain.formatted(.number.precision(.fractionLength(3))))"
      ]
  }

  private func toggleEnabled() {
    self.isEnabled.toggle()

    updateEventTapState()
  }

  private func setOutputDevice(_ device: AudioDevice?) {
    self.isSuspended = (device == nil)

    updateEventTapState()
    soundEffectManager.setOutputDevice(device)
  }

  private func handleAudioServiceRestart() {
    self.isSuspended = true

    updateEventTapState()
    soundEffectManager.handleAudioServiceRestart()
  }

  private func updateEventTapState() {
    let shouldBeEnabled = isEnabled && !isSuspended

    eventTap.isEnabled = shouldBeEnabled

    if !shouldBeEnabled {
      soundEffectManager.stop()
    }
  }

  private func handleEventTapEvent(_ event: CGEvent) {
    guard event.mouseEventSubtype == .touch else {
      return
    }

    switch event.type {
    case .leftMouseDown:
      soundEffectManager.play(soundEffect: .leftClickDown, eventTimestampTicks: event.timestamp)

    case .leftMouseUp:
      soundEffectManager.play(soundEffect: .leftClickUp, eventTimestampTicks: event.timestamp)

    case .otherMouseDown, .rightMouseDown:
      soundEffectManager.play(soundEffect: .rightClickDown, eventTimestampTicks: event.timestamp)

    case .otherMouseUp, .rightMouseUp:
      soundEffectManager.play(soundEffect: .rightClickUp, eventTimestampTicks: event.timestamp)

    default:
      break
    }
  }
}

@main
enum ClickSoundEffects {
  static func main() {
    Agent.run(subsystem: Configuration.subsystem, activationPolicy: .prohibited) {
      let soundEffectManager = try SoundEffectManager(
        soundFileDirectoryURL: URL(filePath: Configuration.soundFileDirectoryPath, directoryHint: .isDirectory),
        idleStopDelay: Configuration.idleStopDelay
      )
      return try ClickSoundController(soundEffectManager: soundEffectManager)
    }
  }
}
