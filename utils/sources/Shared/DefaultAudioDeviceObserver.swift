// Shared: AudioDevice Log

import Foundation

private extension Task where Success == Void, Failure == Never {
  static func retrying(
    delays: [Duration],
    operation: @escaping @MainActor () async throws -> Void
  ) -> Task<Void, Never> {
    precondition(!delays.isEmpty, "delays must not be empty")
    return Task { @MainActor in
      var attemptIndex = 0

      while !Task<Never, Never>.isCancelled {
        do {
          try await operation()
          return
        } catch {
          guard !Task<Never, Never>.isCancelled else {
            return
          }

          Log.error(error.localizedDescription)
        }

        do {
          try await Task<Never, Never>.sleep(for: delays[attemptIndex])
        } catch {
          return
        }

        attemptIndex = min(attemptIndex + 1, delays.count - 1)
      }
    }
  }
}

@MainActor
final class DefaultAudioDeviceObserver {
  private static let retryDelays: [Duration] = [.seconds(1), .seconds(2), .seconds(5)]

  private let kind: AudioDevice.DefaultDeviceKind
  private let onServiceRestart: (@MainActor () -> Void)?
  private let onFailure: (@MainActor () -> Void)?
  private let onChange: @MainActor (AudioDevice?) throws -> Void
  private var changeObservationTask: Task<Void, Never>?
  private var serviceRestartObservationTask: Task<Void, Never>?
  private var resolutionTask: Task<Void, Never>?

  init(
    kind: AudioDevice.DefaultDeviceKind,
    onServiceRestart: (@MainActor () -> Void)? = nil,
    onFailure: (@MainActor () -> Void)? = nil,
    onChange: @escaping @MainActor (AudioDevice?) throws -> Void
  ) {
    self.kind = kind
    self.onServiceRestart = onServiceRestart
    self.onFailure = onFailure
    self.onChange = onChange

    startObserving()
  }

  isolated deinit {
    stop()
  }

  private func stop() {
    changeObservationTask?.cancel()
    serviceRestartObservationTask?.cancel()
    resolutionTask?.cancel()

    self.changeObservationTask = nil
    self.serviceRestartObservationTask = nil
    self.resolutionTask = nil
  }

  private func startObserving() {
    stop()

    let kind = kind

    self.changeObservationTask = Task.retrying(delays: Self.retryDelays) { [weak self] in
      for await _ in try AudioDevice.defaultDeviceChanges(for: kind) {
        guard let self, !Task.isCancelled else {
          return
        }

        resolveDefaultDevice()
      }
    }

    self.serviceRestartObservationTask = Task.retrying(delays: Self.retryDelays) { [weak self] in
      for await _ in try AudioDevice.serviceRestarts() {
        guard let self, !Task.isCancelled else {
          return
        }

        onServiceRestart?()
        startObserving()
        return
      }
    }
  }

  private func resolveDefaultDevice() {
    resolutionTask?.cancel()
    self.resolutionTask = Task.retrying(delays: Self.retryDelays) { [weak self] in
      guard let self else {
        return
      }

      do {
        let device = try AudioDevice.defaultDevice(kind)
        try onChange(device)
      } catch {
        onFailure?()
        throw error
      }
    }
  }
}
