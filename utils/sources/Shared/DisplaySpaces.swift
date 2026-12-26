// Shared: NSScreen

typealias SpaceID = UInt64

struct ManagedSpace {
  let id: SpaceID
  let isUserSpace: Bool // False for full-screen spaces and any type that macOS may introduce.
}

struct DisplaySpaces {
  let displayIdentifier: DisplayIdentifier
  let spaces: [ManagedSpace]
  var currentSpaceID: SpaceID?

  var spaceIDs: [SpaceID] { spaces.map(\.id) }
  var userSpaceIDs: [SpaceID] { spaces.filter(\.isUserSpace).map(\.id) }
}
