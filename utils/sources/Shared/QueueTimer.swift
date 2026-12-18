// Shared: Duration

import Dispatch

// Reusable one-shot `DispatchSourceTimer` confined to a single serial queue.
struct QueueTimer: ~Copyable {
  private let dispatchQueue: DispatchQueue
  private let handler: () -> Void
  private var timer: any DispatchSourceTimer?

  init(dispatchQueue: DispatchQueue = .main, handler: @escaping () -> Void) {
    precondition(dispatchQueue is DispatchSerialQueue, "dispatchQueue must be a serial queue")

    self.dispatchQueue = dispatchQueue
    self.handler = handler
  }

  deinit {
    timer?.cancel()
  }

  mutating func schedule(after delay: Duration, leeway: Duration = .zero) {
    let deadline: DispatchTime = .now() + delay.dispatchTimeInterval
    let leewayInterval = leeway.dispatchTimeInterval

    if let timer {
      timer.schedule(deadline: deadline, leeway: leewayInterval)

      return
    }

    let timer = DispatchSource.makeTimerSource(queue: dispatchQueue)
    timer.setEventHandler(handler: handler)
    timer.schedule(deadline: deadline, leeway: leewayInterval)
    timer.resume()

    self.timer = timer
  }

  mutating func cancel() {
    timer?.cancel()
    self.timer = nil
  }
}
