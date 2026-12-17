// Shared: String

import Darwin
import System

// swift-format-ignore: AlwaysUseLowerCamelCase
@_silgen_name("responsibility_get_pid_responsible_for_pid")
private func responsibility_get_pid_responsible_for_pid(_ processIdentifier: pid_t) -> pid_t

struct RunningProcess: Sendable {
  struct BSDInfo: Equatable, Sendable {
    let commandName: String
    let parentProcessIdentifier: pid_t?
    let userIdentifier: uid_t
  }

  let processIdentifier: pid_t

  var executablePath: FilePath? {
    withUnsafeTemporaryAllocation(
      of: CChar.self,
      capacity: 4 * Int(MAXPATHLEN) // PROC_PIDPATHINFO_MAXSIZE
    ) { buffer in
      guard
        let baseAddress = buffer.baseAddress,
        proc_pidpath(processIdentifier, baseAddress, UInt32(buffer.count)) > 0
      else {
        return nil
      }

      return FilePath(platformString: baseAddress)
    }
  }

  var bsdInfo: BSDInfo? {
    var shortInfo = proc_bsdshortinfo()

    let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)

    guard proc_pidinfo(processIdentifier, PROC_PIDT_SHORTBSDINFO, 0, &shortInfo, size) == size else {
      return nil
    }

    let commandName = String(nulTerminatedBytesOf: shortInfo.pbsi_comm)
    let parentProcessIdentifier = pid_t(shortInfo.pbsi_ppid)

    return BSDInfo(
      commandName: commandName,
      parentProcessIdentifier: parentProcessIdentifier == processIdentifier ? nil : parentProcessIdentifier,
      userIdentifier: shortInfo.pbsi_uid
    )
  }

  var parentProcess: RunningProcess? { bsdInfo?.parentProcessIdentifier.map(RunningProcess.init(processIdentifier:)) }

  var responsibleProcess: RunningProcess? {
    let responsibleProcessIdentifier = responsibility_get_pid_responsible_for_pid(processIdentifier)

    guard responsibleProcessIdentifier > 0, responsibleProcessIdentifier != processIdentifier else {
      return nil
    }

    return RunningProcess(processIdentifier: responsibleProcessIdentifier)
  }

  var arguments: [String]? {
    var managementInformationBase = [CTL_KERN, KERN_PROCARGS2, processIdentifier]
    let managementInformationBaseLength = UInt32(managementInformationBase.count)
    var size = 0

    // Rejecting undersized results also guarantees a non-nil buffer below; a nil buffer would make the second call
    // another size probe.
    guard
      sysctl(&managementInformationBase, managementInformationBaseLength, nil, &size, nil, 0) == 0,
      size >= MemoryLayout<Int32>.size
    else {
      return nil
    }

    guard
      let bytes = try? [UInt8](
        unsafeUninitializedCapacity: size,
        initializingWith: { buffer, initializedCount in
          guard
            sysctl(&managementInformationBase, managementInformationBaseLength, buffer.baseAddress, &size, nil, 0) == 0
          else {
            throw Errno(rawValue: errno)
          }

          initializedCount = size
        }
      ),
      bytes.count >= MemoryLayout<Int32>.size
    else {
      return nil
    }

    // `KERN_PROCARGS2` layout: `argc` (`Int32`), NUL-terminated executable path, NUL padding, then `argc`
    // NUL-terminated argument strings followed by environment strings.
    let argumentCount = Int(bytes.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })

    guard argumentCount >= 0, let executablePathEnd = bytes[MemoryLayout<Int32>.size...].firstIndex(of: 0) else {
      return nil
    }

    guard argumentCount > 0 else {
      return []
    }

    guard let argumentsStart = bytes[executablePathEnd...].firstIndex(where: { $0 != 0 }) else {
      return nil
    }

    let fields = bytes[argumentsStart...].split(
      separator: 0,
      maxSplits: argumentCount,
      omittingEmptySubsequences: false
    )

    // Every argument is NUL-terminated, so a complete list splits into `argumentCount` fields plus the remainder.
    guard fields.count > argumentCount else {
      return nil
    }

    return fields.prefix(argumentCount).map { String(decoding: $0, as: UTF8.self) }
  }

  var childProcesses: [RunningProcess] {
    var buffer = [pid_t](repeating: 0, count: 512)
    let count = Self.readProcessIdentifiers(into: &buffer) { baseAddress, byteCount in
      proc_listchildpids(processIdentifier, baseAddress, byteCount)
    }

    return buffer.prefix(count).map(RunningProcess.init(processIdentifier:))
  }

  static func readAllProcessIdentifiers(into buffer: inout [pid_t]) -> Int {
    return readProcessIdentifiers(into: &buffer) { baseAddress, byteCount in
      proc_listallpids(baseAddress, byteCount)
    }
  }

  private static func readProcessIdentifiers(
    into buffer: inout [pid_t],
    using list: (UnsafeMutableRawPointer?, Int32) -> Int32
  ) -> Int {
    while true {
      let count = Int(buffer.withUnsafeMutableBytes { list($0.baseAddress, Int32($0.count)) })

      guard count >= buffer.count else {
        return max(count, 0)
      }

      buffer = [pid_t](repeating: 0, count: buffer.count * 2)
    }
  }
}
