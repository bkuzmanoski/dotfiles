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
  private enum State {
    case active(ActiveState)
    case invalidated
  }

  @MainActor
  private final class ActiveState {
    let onServiceRestart: (@MainActor () -> Void)?
    let onFailure: (@MainActor () -> Void)?
    let onChange: @MainActor (AudioDevice?) throws -> Void
    var changeObservationTask: Task<Void, Never>?
    var serviceRestartObservationTask: Task<Void, Never>?
    var deviceResolutionTask: Task<Void, Never>?

    init(
      onServiceRestart: (@MainActor () -> Void)?,
      onFailure: (@MainActor () -> Void)?,
      onChange: @escaping @MainActor (AudioDevice?) throws -> Void
    ) {
      self.onServiceRestart = onServiceRestart
      self.onFailure = onFailure
      self.onChange = onChange
    }

    isolated deinit {
      cancelTasks()
    }

    func cancelTasks() {
      changeObservationTask?.cancel()
      serviceRestartObservationTask?.cancel()
      deviceResolutionTask?.cancel()

      self.changeObservationTask = nil
      self.serviceRestartObservationTask = nil
      self.deviceResolutionTask = nil
    }
  }

  private static let initialRetryDelay: Duration = .seconds(1)
  private static let fallbackRetryDelays: [Duration] = [.seconds(2), .seconds(5)]

  private let kind: AudioDevice.DefaultDeviceKind
  private var state: State

  init(
    kind: AudioDevice.DefaultDeviceKind,
    onServiceRestart: (@MainActor () -> Void)? = nil,
    onFailure: (@MainActor () -> Void)? = nil,
    onChange: @escaping @MainActor (AudioDevice?) throws -> Void
  ) {
    self.kind = kind

    let activeState = ActiveState(
      onServiceRestart: onServiceRestart,
      onFailure: onFailure,
      onChange: onChange
    )
    self.state = .active(activeState)

    startObserving(in: activeState)
  }

  isolated deinit {
    invalidate()
  }

  func invalidate() {
    guard case .active(let activeState) = state else {
      return
    }

    activeState.cancelTasks()

    self.state = .invalidated
  }

  private func startObserving(in activeState: ActiveState) {
    activeState.cancelTasks()

    activeState.changeObservationTask = Task.retrying(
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

    activeState.serviceRestartObservationTask = Task.retrying(
      initialDelay: Self.initialRetryDelay,
      fallbackDelays: Self.fallbackRetryDelays
    ) { [weak self] in
      for await _ in try AudioDevice.serviceRestarts() {
        guard let self, !Task.isCancelled, case .active(let initialState) = state else {
          return
        }

        initialState.onServiceRestart?()

        guard case .active(let activeState) = state else {
          return
        }

        startObserving(in: activeState)

        return
      }
    }
  }

  private func resolveDefaultDevice() {
    guard case .active(let activeState) = state else {
      return
    }

    activeState.deviceResolutionTask?.cancel()
    activeState.deviceResolutionTask = Task.retrying(
      initialDelay: Self.initialRetryDelay,
      fallbackDelays: Self.fallbackRetryDelays
    ) { [weak self] in
      guard let self, case .active(let activeState) = state else {
        return
      }

      do {
        try activeState.onChange(try AudioDevice.defaultDevice(kind))
      } catch {
        activeState.onFailure?()
        throw error
      }
    }
  }
}
