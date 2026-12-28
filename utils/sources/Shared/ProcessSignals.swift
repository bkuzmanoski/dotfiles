import Foundation
import Synchronization

enum ProcessSignals {
  private static let isDeferringSignals = Atomic(false)
  private static let deferredSignals = Atomic<UInt32>(0)

  private static let deferSignal: @convention(c) (Int32) -> Void = { signal in
    deferredSignals.bitwiseOr(1 << UInt32(signal), ordering: .sequentiallyConsistent)
  }

  static func signals(_ signals: Int32...) -> AsyncStream<Int32> {
    let (stream, continuation) = AsyncStream.makeStream(of: Int32.self)

    var sources: [any DispatchSourceSignal] = []
    sources.reserveCapacity(signals.count)

    for signal in signals {
      Darwin.signal(signal, SIG_IGN)

      let source = DispatchSource.makeSignalSource(signal: signal, queue: .main)

      source.setEventHandler {
        continuation.yield(signal)
      }

      source.setCancelHandler {
        Darwin.signal(signal, SIG_DFL)
      }

      source.resume()
      sources.append(source)
    }

    continuation.onTermination = { [sources] _ in
      for source in sources {
        source.cancel()
      }
    }

    return stream
  }

  // Defers default-handled signals until `body` returns, then re-raises them. Ignored or custom-handled signals are
  // untouched. Calls must not overlap because signal dispositions are process-wide.
  static func withDeferredDelivery<Output, Failure: Error>(
    of signals: Int32...,
    perform body: () throws(Failure) -> Output
  ) throws(Failure) -> Output {
    precondition(
      signals.allSatisfy { (1..<UInt32.bitWidth).contains(Int($0)) },
      "Signal numbers must be in 1..<\(UInt32.bitWidth)"
    )

    let (exchanged, _) = isDeferringSignals.compareExchange(
      expected: false,
      desired: true,
      ordering: .acquiringAndReleasing
    )

    precondition(exchanged, "ProcessSignals.withDeferredDelivery cannot be called concurrently or recursively.")

    // Also completes lazy initialization before installing the handler, since initialization is not async-signal-safe.
    deferredSignals.store(0, ordering: .sequentiallyConsistent)

    var seenSignals: Set<Int32> = []

    let deferredSignalList = signals.filter { seenSignals.insert($0).inserted && hasDefaultHandler(for: $0) }

    for signal in deferredSignalList {
      Darwin.signal(signal, deferSignal)
    }

    defer {
      for signal in deferredSignalList {
        Darwin.signal(signal, SIG_DFL)
      }

      let receivedSignals = deferredSignals.exchange(0, ordering: .sequentiallyConsistent)

      isDeferringSignals.store(false, ordering: .releasing)

      for signal in deferredSignalList where receivedSignals & (1 << UInt32(signal)) != 0 {
        kill(getpid(), signal)
      }
    }

    return try body()
  }

  private static func hasDefaultHandler(for signal: Int32) -> Bool {
    var action = sigaction()
    return sigaction(signal, nil, &action) == 0
      && (action.sa_flags & SA_SIGINFO) == 0
      && action.__sigaction_u.__sa_handler == nil // `SIG_DFL` is imported as `nil`.
  }
}
