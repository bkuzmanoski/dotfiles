// Shared: AudioDevice Log

import Foundation

private extension Task where Success == Void, Failure == Never {
  static func retrying(
    initialDelay: Duration,
    fallbackDelays: [Duration] = [],
    operation: @escaping @MainActor () async throws -> Void
  ) -> Task<Void, Never> {
    return Task { @MainActor in
      var delay = initialDelay
      var remainingFallbackDelays = fallbackDelays[...]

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
          try await Task<Never, Never>.sleep(for: delay)
        } catch {
          return
        }

        if let nextDelay = remainingFallbackDelays.popFirst() {
          delay = nextDelay
        }
      }
    }
  }
}

@MainActor
final class DefaultAudioDeviceObserver {
  private static let initialRetryDelay: Duration = .seconds(1)
  private static let fallbackRetryDelays: [Duration] = [.seconds(2), .seconds(5)]

  private let kind: AudioDevice.DefaultDeviceKind
  private let onServiceRestart: (@MainActor () -> Void)?
  private let onFailure: (@MainActor () -> Void)?
  private let onChange: @MainActor (AudioDevice?) throws -> Void
  private var changeObservationTask: Task<Void, Never>?
  private var serviceRestartObservationTask: Task<Void, Never>?
  private var deviceResolutionTask: Task<Void, Never>?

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
    cancelTasks()
  }

  private func startObserving() {
    cancelTasks()

    self.changeObservationTask = Task.retrying(
      initialDelay: Self.initialRetryDelay,
      fallbackDelays: Self.fallbackRetryDelays
    ) { [weak self, kind] in
      for await _ in try AudioDevice.defaultDeviceChanges(for: kind) {
        guard let self, !Task.isCancelled else {
          return
        }

        resolveDefaultDevice()
      }
    }

    self.serviceRestartObservationTask = Task.retrying(
      initialDelay: Self.initialRetryDelay,
      fallbackDelays: Self.fallbackRetryDelays
    ) { [weak self] in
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
    deviceResolutionTask?.cancel()
    self.deviceResolutionTask = Task.retrying(
      initialDelay: Self.initialRetryDelay,
      fallbackDelays: Self.fallbackRetryDelays
    ) { [weak self] in
      guard let self else {
        return
      }

      do {
        try onChange(try AudioDevice.defaultDevice(kind))
      } catch {
        onFailure?()
        throw error
      }
    }
  }

  private func cancelTasks() {
    changeObservationTask?.cancel()
    serviceRestartObservationTask?.cancel()
    deviceResolutionTask?.cancel()

    self.changeObservationTask = nil
    self.serviceRestartObservationTask = nil
    self.deviceResolutionTask = nil
  }
}
