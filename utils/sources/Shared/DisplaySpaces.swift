// Shared: NSScreen

typealias SpaceID = UInt64

struct DisplaySpaces {
  let displayIdentifier: DisplayIdentifier
  let spaceIDs: [SpaceID]
  var currentSpaceID: SpaceID?

  var currentSpaceIndex: Int? { currentSpaceID.flatMap { spaceIDs.firstIndex(of: $0) } }
}
