// Shared: NSScreen

typealias SpaceID = UInt64

struct ManagedSpace {
  let id: SpaceID
  let uuid: String? // Empty string (`""`) for the initial space macOS creates; `nil` if omitted by SkyLight.
  let isUserSpace: Bool // False for full-screen spaces and any non-user space types.
}

struct DisplaySpaces {
  let displayIdentifier: DisplayIdentifier
  let spaces: [ManagedSpace]
  var currentSpaceID: SpaceID?

  var currentSpace: ManagedSpace? { currentSpaceID.flatMap { id in spaces.first { $0.id == id } } }
  var spaceIDs: [SpaceID] { spaces.map(\.id) }
  var userSpaceIDs: [SpaceID] { spaces.filter(\.isUserSpace).map(\.id) }
  var isSharedAcrossDisplays: Bool { displayIdentifier == Self.sharedDisplayIdentifier }

  // Sentinel identifier SkyLight uses for the single shared entry when "Displays have separate Spaces" is off.
  private static let sharedDisplayIdentifier: DisplayIdentifier = "Main"

  func applies(to displayIdentifier: DisplayIdentifier) -> Bool {
    return self.displayIdentifier == displayIdentifier || isSharedAcrossDisplays
  }
}

extension Collection where Element == DisplaySpaces {
  func displaySpaces(for displayIdentifier: DisplayIdentifier) -> DisplaySpaces? {
    return first { $0.displayIdentifier == displayIdentifier } ?? first(where: \.isSharedAcrossDisplays)
  }
}
