import Foundation

enum DistributedIPC {
  private static let commandUserInfoKey = "command"

  static func send(_ command: String, subsystem: String) {
    DistributedNotificationCenter.default().postNotificationName(
      notificationName(forSubsystem: subsystem),
      object: nil,
      userInfo: [commandUserInfoKey: command],
      deliverImmediately: true
    )
  }

  // Registers synchronously on the main actor via `Task.immediate` so commands arriving on the first main-queue turn
  // after launch are not missed.
  @MainActor
  @discardableResult
  static func observe(subsystem: String, handler: @escaping @MainActor (String) -> Void) -> Task<Void, Never> {
    return Task.immediate {
      for await notification in DistributedNotificationCenter.default().notifications(
        named: notificationName(forSubsystem: subsystem)
      ) {
        guard let command = notification.userInfo?[commandUserInfoKey] as? String else {
          continue
        }

        handler(command)
      }
    }
  }

  private static func notificationName(forSubsystem subsystem: String) -> Notification.Name {
    return Notification.Name("\(subsystem).IPCCommand")
  }
}
