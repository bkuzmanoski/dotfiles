import AppKit

extension NotificationCenter {
  // Registers synchronously on `@MainActor` via `Task.immediate` so notifications arriving on the next main-queue turn
  // are not missed, and runs each observer in its own task rather than a `withDiscardingTaskGroup` (nonisolated
  // `group.addTask` bounces every notification through the cooperative pool, and
  // `group.addTask { @MainActor [weak self] in }` hits a Swift 6.4 `-O -wmo` region-based isolation compiler bug).
  @MainActor
  func observe<Target: AnyObject>(
    _ name: Notification.Name,
    for target: Target,
    handler: @escaping @MainActor (Target, Notification) -> Void
  ) -> Task<Void, Never> {
    return Task.immediate { [weak target] in
      for await notification in notifications(named: name) {
        guard let target else {
          break
        }

        handler(target, notification)
      }
    }
  }

  @MainActor
  func observe<Target: AnyObject>(
    _ name: Notification.Name,
    for target: Target,
    handler: @escaping @MainActor (Target) -> Void
  ) -> Task<Void, Never> {
    return observe(name, for: target) { target, _ in
      handler(target)
    }
  }
}

extension DistributedNotificationCenter {
  static let screenIsUnlockedNotification = Notification.Name("com.apple.screenIsUnlocked")
}

extension NSWorkspace {
  static let activeDisplayDidChangeNotification = Notification.Name("NSWorkspaceActiveDisplayDidChangeNotification")
}
