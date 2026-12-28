// Shared: CommandLineOptions Log WallpaperStore

import Foundation
import ImageIO

private enum Configuration {
  static let subsystem = "industries.britown.SetWallpaper"
}

private struct CommandLineOptions: ParsableCommandLineOptions {
  static let usageDescription = """
    Usage:
      \(ProcessInfo.processInfo.processName) [options] <image-file>

    Sets the wallpaper of every display and space, and turns on "Show on all Spaces". Screen savers are left unchanged.

    Options:
      -h, --help  Show this help message
    """

  let imageURL: URL

  init(arguments: some Sequence<String>) throws(CommandLineOptionsError) {
    var positionalArguments: [String] = []
    var isParsingOptions = true

    for argument in arguments {
      if isParsingOptions {
        switch argument {
        case "-h", "--help":
          throw .helpRequested

        case "--":
          isParsingOptions = false
          continue

        default:
          if argument.hasPrefix("-") {
            throw .invalidUsage("Unknown argument: \(argument)")
          }
        }
      }

      positionalArguments.append(argument)
    }

    guard let imagePath = positionalArguments.first else {
      throw .invalidUsage("No image file specified.")
    }

    guard positionalArguments.count == 1 else {
      throw .invalidUsage("Too many arguments.")
    }

    self.imageURL = URL(filePath: imagePath).resolvingSymlinksInPath()
  }
}

// `NSWorkspace` and AppleScript only update all spaces when "Show on all Spaces" is already enabled, and always turn
// it off.
@main
enum SetWallpaper {
  static func main() {
    let options = CommandLineOptions.parseOrExit()

    guard isDecodableImage(at: options.imageURL) else {
      Log.error("Failed to read image: \(options.imageURL.path(percentEncoded: false))")
      exit(EXIT_FAILURE)
    }

    do {
      let content = try WallpaperContent(imageURL: options.imageURL)

      try WallpaperStore.update(backingUpTo: WallpaperStore.backupURL(forSubsystem: Configuration.subsystem)) { store in
        store.setSharedDesktopContent(content)
      }
    } catch {
      Log.error(error.localizedDescription)
      exit(EXIT_FAILURE)
    }
  }

  private static func isDecodableImage(at url: URL) -> Bool {
    guard
      let imageSource = CGImageSourceCreateWithURL(url as CFURL, nil),
      CGImageSourceGetCount(imageSource) > 0
    else {
      return false
    }

    let primaryImageIndex = CGImageSourceGetPrimaryImageIndex(imageSource)
    // Force full decoding; `CGImageSourceGetCount` and lazy image creation only parse headers and accept corrupt files.
    // Truncated JPEGs still pass because ImageIO decodes partial scans as complete.
    let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary

    return CGImageSourceCreateImageAtIndex(imageSource, primaryImageIndex, options) != nil
  }
}
