// Shared: CGError DisplaySpaces NSScreen PrivateFramework

import AppKit

struct SLSWindowTags: OptionSet {
  let rawValue: UInt64

  static let document = SLSWindowTags(rawValue: 1 << 0)
  static let floating = SLSWindowTags(rawValue: 1 << 1)
  static let modal = SLSWindowTags(rawValue: 1 << 31)
}

struct SLSSpaceMask: OptionSet {
  let rawValue: CInt

  static let includesCurrent = SLSSpaceMask(rawValue: 1 << 0)
  static let includesOthers = SLSSpaceMask(rawValue: 1 << 1)
  static let includesUser = SLSSpaceMask(rawValue: 1 << 2)
  static let visible = SLSSpaceMask(rawValue: 1 << 16)

  static let currentSpace: SLSSpaceMask = [.includesUser, .includesCurrent]
  static let otherSpaces: SLSSpaceMask = [.includesOthers, .includesCurrent]
  static let allSpaces: SLSSpaceMask = [.includesUser, .includesOthers, .includesCurrent]
  static let allVisibleSpaces: SLSSpaceMask = [.visible, .allSpaces]
}

private enum SLSSpaceType: Int {
  case user = 0
}

enum SLSMenuAppearanceTheme: UInt32 {
  case light = 0 // Dark menu bar text.
  case dark = 1 // White menu bar text.
}

struct CPSSetFrontProcessOptions: OptionSet {
  let rawValue: UInt32

  static let allWindows = CPSSetFrontProcessOptions(rawValue: 0x100)
  static let userGenerated = CPSSetFrontProcessOptions(rawValue: 0x200)
  static let noWindows = CPSSetFrontProcessOptions(rawValue: 0x400)
}

struct SLPSEventRecord {
  private enum Offset {
    static let recordLength = 0x04
    static let eventType = 0x08
    static let mask = 0x20
    static let activationFlag = 0x3a
    static let windowID = 0x3c
    static let focusTransitionType = 0x8a
  }

  enum EventType: UInt8 {
    case leftMouseDown = 0x01
    case leftMouseUp = 0x02
    case focusTransition = 0x0d
  }

  enum SimulatedClickType {
    case leftMouseDown
    case leftMouseUp

    var eventType: EventType {
      switch self {
      case .leftMouseDown: .leftMouseDown
      case .leftMouseUp: .leftMouseUp
      }
    }
  }

  enum FocusTransitionType: UInt8 {
    case becomeKey = 0x01
    case resignKey = 0x02

    var eventType: EventType { .focusTransition }
  }

  var bytes: [UInt8]

  private static let size = 0xf8

  private init() {
    self.bytes = [UInt8](repeating: 0, count: Self.size)
    self.bytes[Offset.recordLength] = UInt8(Self.size)
  }

  static func focusTransition(windowID: CGWindowID, type: FocusTransitionType) -> SLPSEventRecord {
    var eventRecord = SLPSEventRecord()
    eventRecord.bytes[Offset.eventType] = type.eventType.rawValue
    eventRecord.bytes[Offset.focusTransitionType] = type.rawValue
    eventRecord.setWindowID(windowID)

    return eventRecord
  }

  static func simulatedClick(windowID: CGWindowID, type: SimulatedClickType) -> SLPSEventRecord {
    var eventRecord = SLPSEventRecord()
    eventRecord.bytes[Offset.eventType] = type.eventType.rawValue

    for index in 0..<0x10 {
      eventRecord.bytes[Offset.mask + index] = 0xff
    }

    eventRecord.bytes[Offset.activationFlag] = 0x10
    eventRecord.setWindowID(windowID)

    return eventRecord
  }

  private mutating func setWindowID(_ windowID: CGWindowID) {
    bytes.withUnsafeMutableBytes {
      $0.storeBytes(of: windowID.littleEndian, toByteOffset: Offset.windowID, as: CGWindowID.self)
    }
  }
}

enum SLSEventType: UInt32 {
  case menuBarAppearanceChanged = 828
  case packagesStatusBarSpaceChanged = 1308
  case spaceWindowCreated = 1325
  case spaceWindowDestroyed = 1326
  case spaceCreated = 1327
  case spaceDestroyed = 1328
  case spaceCurrentChanged = 1329
}

typealias SLSNotifyProc =
  @convention(c) (
    _ eventType: UInt32,
    _ data: UnsafeMutableRawPointer?,
    _ dataLength: UInt32,
    _ context: UnsafeMutableRawPointer?
  ) -> Void

struct SkyLightFramework: Sendable {
  enum ConnectionError: Swift.Error, LocalizedError {
    case failedToCreateConnection(CGError)

    var errorDescription: String? {
      switch self {
      case .failedToCreateConnection(let error):
        "Failed to create window server connection: \(error.localizedDescription)"
      }
    }
  }

  enum ScreenCaptureError: Swift.Error, LocalizedError {
    case failedToCountWindows(CGError)
    case failedToListWindows(CGError)
    case noWindowsToCapture
    case failedToCaptureScreen

    var errorDescription: String? {
      switch self {
      case .failedToCountWindows(let error):
        "Failed to count windows: \(error.localizedDescription)"

      case .failedToListWindows(let error):
        "Failed to list on-screen windows: \(error.localizedDescription)"

      case .noWindowsToCapture:
        "No on-screen windows available to capture."

      case .failedToCaptureScreen:
        "Screen capture failed."
      }
    }
  }

  fileprivate typealias ConnectionID = UInt32
  fileprivate typealias SLSReleaseConnection = @Sendable @convention(c) (_ connectionID: ConnectionID) -> CGError

  // A separate window server connection for off-main-thread calls, released on deinit. Some SkyLight calls hold their
  // connection's lock while waiting for pending window changes to be applied; called off the main thread on the main
  // connection, they can stall the main thread's next commit for ~500 ms. Only off-main-thread calls that synchronize
  // the connection they're given benefit from a separate `Connection`.
  //
  // Synchronization behavior traced through SkyLight's internal call graphs on macOS 27:
  // - Never synchronizes (safe on the main connection from any thread): `SLSFindWindowByGeometry`,
  //   `SLSConnectionGetPID`, `SLSGetWindowLevel`, `SLSCopyAssociatedWindows`, `SLSCopyManagedDisplaySpaces`,
  //   `SLSCopyManagedDisplayForWindow`, `SLSCopySpacesForWindows`, `SLSGetWindowCount`, `SLSGetWindowListWithTags`,
  //   `_SLPSGetFrontProcess`, `_SLPSSetFrontProcessWithOptions`, `SLPSPostEventRecordTo`, `SLSRegisterNotifyProc`,
  //   `SLSRemoveNotifyProc`, `SLSSpaceSetFrontPSN`, `SLSGetMenuAppearanceThemeOnSpace`.
  // - Synchronizes the given connection: `SLSWindowQueryWindows` (`windowTags(for:using:)`,
  //   `parentWindowIDs(for:using:)`) and
  //   `SLSHWCaptureWindowListInRect` (`captureScreen(in:excludingWindows:using:)`), which also synchronizes the main
  //   connection if passed an empty window list.
  // - Synchronizes the main connection: `SLSGetOnScreenWindowCount`, `SLSGetOnScreenWindowList`,
  //   `SLSCopyWindowsWithOptionsAndTags`, and `CGWindowListCopyWindowInfo` (a re-export of `SLWindowListCopyWindowInfo`,
  //   used by `WindowInfo.list`).
  // - Main-thread-only window calls: `SLSGetWindowBounds` (`windowBounds(for:)`) and `SLSMoveWindow`
  //   (`moveWindow(_:to:)`) operate on the main connection (and `SLSMoveWindow` requires the owning connection of an
  //   AppKit window), so they are `@MainActor`-isolated to avoid off-main-thread contention on the main connection.
  final class Connection: Sendable {
    fileprivate let id: ConnectionID

    private let slsReleaseConnection: SLSReleaseConnection

    fileprivate init(id: ConnectionID, slsReleaseConnection: SLSReleaseConnection) {
      self.id = id
      self.slsReleaseConnection = slsReleaseConnection
    }

    deinit {
      _ = slsReleaseConnection(id)
    }
  }

  private typealias SLSMainConnectionID = @Sendable @convention(c) () -> ConnectionID
  private typealias SLSNewConnection =
    @Sendable @convention(c) (
      _ reserved: CInt,
      _ outConnectionID: UnsafeMutablePointer<ConnectionID>
    ) -> CGError
  private typealias SLSConnectionGetPID =
    @Sendable @convention(c) (
      _ connectionID: ConnectionID,
      _ outPID: UnsafeMutablePointer<pid_t>
    ) -> CGError
  private typealias SLSFindWindowByGeometry =
    @Sendable @convention(c) (
      _ connectionID: ConnectionID,
      _ filterWindowID: CGWindowID,
      _ flags: Int32,
      _ reserved: Int32,
      _ screenPoint: UnsafePointer<CGPoint>,
      _ outWindowPoint: UnsafeMutablePointer<CGPoint>,
      _ outWindowID: UnsafeMutablePointer<CGWindowID>,
      _ outWindowConnectionID: UnsafeMutablePointer<ConnectionID>
    ) -> CGError
  private typealias SLSGetWindowLevel =
    @Sendable @convention(c) (
      _ connectionID: ConnectionID,
      _ windowID: CGWindowID,
      _ outLevel: UnsafeMutablePointer<CGWindowLevel>
    ) -> CGError
  private typealias SLSGetWindowBounds =
    @Sendable @convention(c) (
      _ connectionID: ConnectionID,
      _ windowID: CGWindowID,
      _ outBounds: UnsafeMutablePointer<CGRect>
    ) -> CGError
  private typealias SLSMoveWindow =
    @Sendable @convention(c) (
      _ connectionID: ConnectionID,
      _ windowID: CGWindowID,
      _ point: UnsafePointer<CGPoint>
    ) -> CGError
  private typealias SLSCopyAssociatedWindows =
    @Sendable @convention(c) (
      _ connectionID: ConnectionID,
      _ windowID: CGWindowID
    ) -> Unmanaged<CFArray>?
  private typealias SLSWindowQueryWindows =
    @Sendable @convention(c) (
      _ connectionID: ConnectionID,
      _ windowIDs: CFArray,
      _ windowCount: CInt
    ) -> Unmanaged<CFTypeRef>?
  private typealias SLSWindowQueryResultCopyWindows =
    @Sendable @convention(c) (_ query: CFTypeRef) -> Unmanaged<CFTypeRef>?
  private typealias SLSWindowIteratorAdvance = @Sendable @convention(c) (_ iterator: CFTypeRef) -> Bool
  private typealias SLSWindowIteratorGetWindowID = @Sendable @convention(c) (_ iterator: CFTypeRef) -> CGWindowID
  private typealias SLSWindowIteratorGetTags = @Sendable @convention(c) (_ iterator: CFTypeRef) -> UInt64
  private typealias SLSWindowIteratorGetParentID = @Sendable @convention(c) (_ iterator: CFTypeRef) -> CGWindowID
  private typealias SLSCopyManagedDisplaySpaces =
    @Sendable @convention(c) (
      _ connectionID: ConnectionID,
      _ displayIdentifier: CFString?
    ) -> Unmanaged<CFArray>?
  private typealias SLSCopyManagedDisplayForWindow =
    @Sendable @convention(c) (
      _ connectionID: ConnectionID,
      _ windowID: CGWindowID
    ) -> Unmanaged<CFString>?
  private typealias SLSCopySpacesForWindows =
    @Sendable @convention(c) (
      _ connectionID: ConnectionID,
      _ spaceMask: CInt,
      _ windowIDs: CFArray
    ) -> Unmanaged<CFArray>?
  private typealias SLSGetMenuAppearanceThemeOnSpace = @Sendable @convention(c) (_ spaceID: SpaceID) -> UInt32
  private typealias SLSSpaceSetFrontPSN =
    @Sendable @convention(c) (
      _ connectionID: ConnectionID,
      _ spaceID: SpaceID,
      _ psn: ProcessSerialNumber
    ) -> CGError
  // swift-format-ignore: NoLeadingUnderscores
  private typealias _SLPSGetFrontProcess = @Sendable @convention(c) (_ psn: UnsafeMutableRawPointer) -> CGError
  // swift-format-ignore: NoLeadingUnderscores
  private typealias _SLPSSetFrontProcessWithOptions =
    @Sendable @convention(c) (
      _ psn: UnsafeMutableRawPointer,
      _ windowID: CGWindowID,
      _ options: CPSSetFrontProcessOptions.RawValue
    ) -> CGError
  private typealias SLPSPostEventRecordTo =
    @Sendable @convention(c) (
      _ psn: UnsafeMutableRawPointer,
      _ bytes: UnsafeMutablePointer<UInt8>
    ) -> CGError
  private typealias SLSRegisterNotifyProc =
    @Sendable @convention(c) (
      _ proc: SLSNotifyProc,
      _ eventType: UInt32,
      _ context: UnsafeMutableRawPointer?
    ) -> CGError
  private typealias SLSRemoveNotifyProc =
    @Sendable @convention(c) (
      _ proc: SLSNotifyProc,
      _ eventType: UInt32,
      _ context: UnsafeMutableRawPointer?
    ) -> CGError
  private typealias SLSGetWindowCount =
    @Sendable @convention(c) (
      _ connectionID: ConnectionID,
      _ ownerConnectionID: ConnectionID,
      _ outCount: UnsafeMutablePointer<CInt>
    ) -> CGError
  private typealias SLSGetWindowListWithTags =
    @Sendable @convention(c) (
      _ connectionID: ConnectionID,
      _ ownerConnectionID: ConnectionID,
      _ capacity: CInt,
      _ outWindowIDs: UnsafeMutablePointer<CGWindowID>,
      _ outCount: UnsafeMutablePointer<CInt>,
      _ onScreenOnly: CInt,
      _ setTags: UnsafeMutablePointer<UInt64>,
      _ clearTags: UnsafeMutablePointer<UInt64>,
      _ tagBitCount: CInt
    ) -> CGError
  private typealias SLSHWCaptureWindowListInRect =
    @Sendable @convention(c) (
      _ connectionID: ConnectionID,
      _ windowIDs: UnsafePointer<CGWindowID>,
      _ windowCount: CInt,
      _ options: UInt32,
      _ rect: CGRect
    ) -> Unmanaged<CFArray>?

  var frontProcess: ProcessSerialNumber? {
    var processSerialNumber = ProcessSerialNumber()
    return _slpsGetFrontProcess(&processSerialNumber) == .success ? processSerialNumber : nil
  }

  private let mainConnectionID: ConnectionID
  private let windowCaptureOptions: UInt32
  private let slsNewConnection: SLSNewConnection
  private let slsReleaseConnection: SLSReleaseConnection
  private let slsConnectionGetPID: SLSConnectionGetPID
  private let slsFindWindowByGeometry: SLSFindWindowByGeometry
  private let slsGetWindowLevel: SLSGetWindowLevel
  private let slsGetWindowBounds: SLSGetWindowBounds
  private let slsMoveWindow: SLSMoveWindow
  private let slsCopyAssociatedWindows: SLSCopyAssociatedWindows
  private let slsWindowQueryWindows: SLSWindowQueryWindows
  private let slsWindowQueryResultCopyWindows: SLSWindowQueryResultCopyWindows
  private let slsWindowIteratorAdvance: SLSWindowIteratorAdvance
  private let slsWindowIteratorGetWindowID: SLSWindowIteratorGetWindowID
  private let slsWindowIteratorGetTags: SLSWindowIteratorGetTags
  private let slsWindowIteratorGetParentID: SLSWindowIteratorGetParentID
  private let slsCopyManagedDisplaySpaces: SLSCopyManagedDisplaySpaces
  private let slsCopyManagedDisplayForWindow: SLSCopyManagedDisplayForWindow
  private let slsCopySpacesForWindows: SLSCopySpacesForWindows
  private let slsGetMenuAppearanceThemeOnSpace: SLSGetMenuAppearanceThemeOnSpace
  private let slsSpaceSetFrontPSN: SLSSpaceSetFrontPSN
  // swift-format-ignore: NoLeadingUnderscores
  private let _slpsGetFrontProcess: _SLPSGetFrontProcess
  // swift-format-ignore: NoLeadingUnderscores
  private let _slpsSetFrontProcessWithOptions: _SLPSSetFrontProcessWithOptions
  private let slpsPostEventRecordTo: SLPSPostEventRecordTo
  private let slsRegisterNotifyProc: SLSRegisterNotifyProc
  private let slsRemoveNotifyProc: SLSRemoveNotifyProc
  private let slsGetWindowCount: SLSGetWindowCount
  private let slsGetWindowListWithTags: SLSGetWindowListWithTags
  private let slsHWCaptureWindowListInRect: SLSHWCaptureWindowListInRect

  init() throws(PrivateFramework.Error) {
    let framework = try PrivateFramework(named: "SkyLight")
    let slsMainConnectionID: SLSMainConnectionID = try framework.symbol(named: "SLSMainConnectionID")
    let windowCaptureExtendedRangeOption: UInt32 = try framework.constant(named: "kSLSCaptureExtendedRange")

    self.mainConnectionID = slsMainConnectionID()
    // NSColorSampler's ColorSampler service also passes the undocumented option bits 0x101.
    self.windowCaptureOptions = windowCaptureExtendedRangeOption | 0x101
    self.slsNewConnection = try framework.symbol(named: "SLSNewConnection")
    self.slsReleaseConnection = try framework.symbol(named: "SLSReleaseConnection")
    self.slsConnectionGetPID = try framework.symbol(named: "SLSConnectionGetPID")
    self.slsFindWindowByGeometry = try framework.symbol(named: "SLSFindWindowByGeometry")
    self.slsGetWindowLevel = try framework.symbol(named: "SLSGetWindowLevel")
    self.slsGetWindowBounds = try framework.symbol(named: "SLSGetWindowBounds")
    self.slsMoveWindow = try framework.symbol(named: "SLSMoveWindow")
    self.slsCopyAssociatedWindows = try framework.symbol(named: "SLSCopyAssociatedWindows")
    self.slsWindowQueryWindows = try framework.symbol(named: "SLSWindowQueryWindows")
    self.slsWindowQueryResultCopyWindows = try framework.symbol(named: "SLSWindowQueryResultCopyWindows")
    self.slsWindowIteratorAdvance = try framework.symbol(named: "SLSWindowIteratorAdvance")
    self.slsWindowIteratorGetWindowID = try framework.symbol(named: "SLSWindowIteratorGetWindowID")
    self.slsWindowIteratorGetTags = try framework.symbol(named: "SLSWindowIteratorGetTags")
    self.slsWindowIteratorGetParentID = try framework.symbol(named: "SLSWindowIteratorGetParentID")
    self.slsCopyManagedDisplaySpaces = try framework.symbol(named: "SLSCopyManagedDisplaySpaces")
    self.slsCopyManagedDisplayForWindow = try framework.symbol(named: "SLSCopyManagedDisplayForWindow")
    self.slsCopySpacesForWindows = try framework.symbol(named: "SLSCopySpacesForWindows")
    self.slsGetMenuAppearanceThemeOnSpace = try framework.symbol(named: "SLSGetMenuAppearanceThemeOnSpace")
    self.slsSpaceSetFrontPSN = try framework.symbol(named: "SLSSpaceSetFrontPSN")
    self._slpsGetFrontProcess = try framework.symbol(named: "_SLPSGetFrontProcess")
    self._slpsSetFrontProcessWithOptions = try framework.symbol(named: "_SLPSSetFrontProcessWithOptions")
    self.slpsPostEventRecordTo = try framework.symbol(named: "SLPSPostEventRecordTo")
    self.slsRegisterNotifyProc = try framework.symbol(named: "SLSRegisterNotifyProc")
    self.slsRemoveNotifyProc = try framework.symbol(named: "SLSRemoveNotifyProc")
    self.slsGetWindowCount = try framework.symbol(named: "SLSGetWindowCount")
    self.slsGetWindowListWithTags = try framework.symbol(named: "SLSGetWindowListWithTags")
    self.slsHWCaptureWindowListInRect = try framework.symbol(named: "SLSHWCaptureWindowListInRect")
  }

  func makeConnection() throws(ConnectionError) -> Connection {
    var id: ConnectionID = 0

    let error = slsNewConnection(0, &id)

    guard error == .success else {
      throw .failedToCreateConnection(error)
    }

    return Connection(id: id, slsReleaseConnection: slsReleaseConnection)
  }

  func window(at point: CGPoint) -> (windowID: CGWindowID, ownerPID: pid_t)? {
    var screenPoint = point
    var windowPoint = CGPoint.zero
    var windowID: CGWindowID = 0
    var windowConnectionID: ConnectionID = 0
    var ownerPID: pid_t = 0

    return
      slsFindWindowByGeometry(
        mainConnectionID,
        0,
        1,
        0,
        &screenPoint,
        &windowPoint,
        &windowID,
        &windowConnectionID
      ) == .success
      && windowID != 0
      && slsConnectionGetPID(windowConnectionID, &ownerPID) == .success
      ? (windowID, ownerPID)
      : nil
  }

  func windowLevel(for windowID: CGWindowID) -> CGWindowLevel? {
    var level: CGWindowLevel = 0
    return slsGetWindowLevel(mainConnectionID, windowID, &level) == .success ? level : nil
  }

  @MainActor
  func windowBounds(for windowID: CGWindowID) -> CGRect? {
    var bounds = CGRect.zero
    return slsGetWindowBounds(mainConnectionID, windowID, &bounds) == .success ? bounds : nil
  }

  // Moves a window owned by the main connection to `point` (global Quartz coordinates, top-left origin) directly in the
  // window server, bypassing AppKit frame/transaction overhead.
  @MainActor
  func moveWindow(_ windowID: CGWindowID, to point: CGPoint) throws(CGError) {
    var point = point
    try slsMoveWindow(mainConnectionID, windowID, &point).throwIfFailed()
  }

  // Makes a window key and its app frontmost without raising the window.
  func focusWindow(_ windowID: CGWindowID, ownedBy processSerialNumber: ProcessSerialNumber) throws(CGError) {
    try setFrontProcess(processSerialNumber, windowID: windowID, options: .userGenerated)
    try postEvent(.simulatedClick(windowID: windowID, type: .leftMouseDown), to: processSerialNumber)
    try postEvent(.simulatedClick(windowID: windowID, type: .leftMouseUp), to: processSerialNumber)
  }

  func associatedWindows(for windowID: CGWindowID) -> [CGWindowID] {
    guard
      let windowIDs = slsCopyAssociatedWindows(mainConnectionID, windowID)?.takeRetainedValue() as? [CGWindowID]
    else {
      return []
    }

    return windowIDs.filter { $0 != windowID }
  }

  func windowTags(for windowIDs: [CGWindowID], using connection: Connection? = nil) -> [CGWindowID: SLSWindowTags] {
    guard let iterator = windowQueryIterator(for: windowIDs, using: connection) else {
      return [:]
    }

    var tagsByWindowID: [CGWindowID: SLSWindowTags] = [:]

    while slsWindowIteratorAdvance(iterator) {
      let windowID = slsWindowIteratorGetWindowID(iterator)
      tagsByWindowID[windowID] = SLSWindowTags(rawValue: slsWindowIteratorGetTags(iterator))
    }

    return tagsByWindowID
  }

  // Omits windows without a parent. Sheets and `addChildWindow(_:ordered:)` children are parented to the window they're
  // attached to.
  func parentWindowIDs(for windowIDs: [CGWindowID], using connection: Connection? = nil) -> [CGWindowID: CGWindowID] {
    guard let iterator = windowQueryIterator(for: windowIDs, using: connection) else {
      return [:]
    }

    var parentWindowIDsByWindowID: [CGWindowID: CGWindowID] = [:]

    while slsWindowIteratorAdvance(iterator) {
      let parentWindowID = slsWindowIteratorGetParentID(iterator)

      if parentWindowID != 0 {
        parentWindowIDsByWindowID[slsWindowIteratorGetWindowID(iterator)] = parentWindowID
      }
    }

    return parentWindowIDsByWindowID
  }

  func displaySpaces(forDisplay displayIdentifier: DisplayIdentifier? = nil) -> [DisplaySpaces] {
    guard
      let managedDisplaySpaces = slsCopyManagedDisplaySpaces(
        mainConnectionID,
        displayIdentifier as CFString?
      )?.takeRetainedValue() as? [[String: Any]]
    else {
      return []
    }

    return managedDisplaySpaces.compactMap { displayInfo in
      guard
        let displayIdentifier = displayInfo["Display Identifier"] as? DisplayIdentifier,
        let spacesInfo = displayInfo["Spaces"] as? [[String: Any]]
      else {
        return nil
      }

      let currentSpaceInfo = displayInfo["Current Space"] as? [String: Any]

      return DisplaySpaces(
        displayIdentifier: displayIdentifier,
        spaces: spacesInfo.compactMap { spaceInfo in
          (spaceInfo["id64"] as? SpaceID).map {
            ManagedSpace(
              id: $0,
              uuid: spaceInfo["uuid"] as? String,
              isUserSpace: spaceInfo["type"] as? Int == SLSSpaceType.user.rawValue
            )
          }
        },
        currentSpaceID: currentSpaceInfo?["id64"] as? SpaceID
      )
    }
  }

  func displaySpaces(for screen: NSScreen) -> DisplaySpaces? {
    return screen.displayIdentifier.flatMap { displaySpaces(for: $0) }
  }

  func displaySpaces(for displayIdentifier: DisplayIdentifier) -> DisplaySpaces? {
    return displaySpaces(forDisplay: displayIdentifier).displaySpaces(for: displayIdentifier)
  }

  func displayIdentifier(forWindow windowID: CGWindowID) -> DisplayIdentifier? {
    return slsCopyManagedDisplayForWindow(mainConnectionID, windowID)?.takeRetainedValue() as DisplayIdentifier?
  }

  func spaceIDs(forWindow windowID: CGWindowID, mask: SLSSpaceMask) -> [SpaceID]? {
    return slsCopySpacesForWindows(
      mainConnectionID,
      mask.rawValue,
      [windowID] as CFArray
    )?.takeRetainedValue() as? [SpaceID]
  }

  // Updated only while the space is visible. The window server falls back to a global theme if the space does not
  // exist, so only pass spaces returned by `displaySpaces`.
  func menuBarAppearanceTheme(onSpace spaceID: SpaceID) -> SLSMenuAppearanceTheme? {
    return SLSMenuAppearanceTheme(rawValue: slsGetMenuAppearanceThemeOnSpace(spaceID))
  }

  // Sets the process that macOS activates when switching to a space.
  func setFrontProcess(_ processSerialNumber: ProcessSerialNumber, forSpace spaceID: SpaceID) throws(CGError) {
    try slsSpaceSetFrontPSN(mainConnectionID, spaceID, processSerialNumber).throwIfFailed()
  }

  func setFrontProcess(
    _ processSerialNumber: ProcessSerialNumber,
    windowID: CGWindowID,
    options: CPSSetFrontProcessOptions
  ) throws(CGError) {
    var processSerialNumber = processSerialNumber
    try _slpsSetFrontProcessWithOptions(&processSerialNumber, windowID, options.rawValue).throwIfFailed()
  }

  func postEvent(_ eventRecord: SLPSEventRecord, to processSerialNumber: ProcessSerialNumber) throws(CGError) {
    var eventRecord = eventRecord
    var processSerialNumber = processSerialNumber

    try eventRecord.bytes.withUnsafeMutableBufferPointer { buffer in
      slpsPostEventRecordTo(&processSerialNumber, buffer.baseAddress!)
    }.throwIfFailed()
  }

  func registerNotifyProc(
    _ notifyProc: SLSNotifyProc,
    for eventType: SLSEventType,
    context: UnsafeMutableRawPointer?
  ) throws(CGError) {
    try slsRegisterNotifyProc(notifyProc, eventType.rawValue, context).throwIfFailed()
  }

  func removeNotifyProc(
    _ notifyProc: SLSNotifyProc,
    for eventType: SLSEventType,
    context: UnsafeMutableRawPointer?
  ) throws(CGError) {
    try slsRemoveNotifyProc(notifyProc, eventType.rawValue, context).throwIfFailed()
  }

  // Captures the on-screen windows in `rect` (global Quartz coordinates, top-left origin) except `excludedWindowIDs`,
  // the way NSColorSampler does, preserving extended-range (HDR) values. ColorSampler also passes
  // `kSLSCaptureDisablePrompting`, which only works with its private TCC entitlement; without it the regular Screen &
  // System Audio Recording permission applies. Blocks until the window server responds, so call it off the main thread.
  func captureScreen(
    in rect: CGRect,
    excludingWindows excludedWindowIDs: Set<CGWindowID> = [],
    using connection: Connection
  ) throws(ScreenCaptureError) -> CGImage {
    var windowCount: CInt = 0 // The count of all windows (on screen or not) bounds the on-screen list.

    do {
      try slsGetWindowCount(connection.id, 0, &windowCount).throwIfFailed()
    } catch {
      throw .failedToCountWindows(error)
    }

    guard windowCount > 0 else {
      throw .noWindowsToCapture
    }

    var windowIDs = [CGWindowID](repeating: 0, count: Int(windowCount))
    var listedWindowCount: CInt = 0
    var setTags: UInt64 = 0
    var clearTags: UInt64 = 0

    // Matches `SLSGetOnScreenWindowList` (on-screen only, no tag filter) without synchronizing the main connection
    // (unlike `SLSGetOnScreenWindowList` and `CGWindowListCopyWindowInfo`; see `Connection`).
    do {
      try slsGetWindowListWithTags(
        connection.id,
        0,
        windowCount,
        &windowIDs,
        &listedWindowCount,
        1,
        &setTags,
        &clearTags,
        CInt(UInt64.bitWidth)
      ).throwIfFailed()
    } catch {
      throw .failedToListWindows(error)
    }

    guard listedWindowCount > 0 else {
      throw .noWindowsToCapture
    }

    windowIDs.removeSubrange(Int(min(listedWindowCount, windowCount))...)

    if !excludedWindowIDs.isEmpty {
      windowIDs.removeAll(where: excludedWindowIDs.contains)
    }

    // Avoid passing an empty list: `SLSHWCaptureWindowListInRect` falls back to listing the space's windows, which
    // synchronizes the main connection.
    guard !windowIDs.isEmpty else {
      throw .noWindowsToCapture
    }

    guard
      let images = slsHWCaptureWindowListInRect(
        connection.id,
        windowIDs,
        CInt(windowIDs.count),
        windowCaptureOptions,
        rect
      )?.takeRetainedValue() as? [CGImage],
      let image = images.first
    else {
      throw .failedToCaptureScreen
    }

    return image
  }

  private func windowQueryIterator(for windowIDs: [CGWindowID], using connection: Connection?) -> CFTypeRef? {
    guard
      !windowIDs.isEmpty,
      let query = slsWindowQueryWindows(
        connection?.id ?? mainConnectionID,
        windowIDs as CFArray,
        CInt(windowIDs.count)
      )?.takeRetainedValue()
    else {
      return nil
    }

    return slsWindowQueryResultCopyWindows(query)?.takeRetainedValue()
  }
}
