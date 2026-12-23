import Darwin
import Foundation

/// Architecture: precomputes process search terms for ASCII-fast and Unicode-aware matching.
/// Invariants: pid queries compare exact numeric PIDs, while ordinary terms match names and process context.
/// Troubleshooting: check whitespace and numeric suffix parsing when PID filters return no matches.
struct ProcessSearchQuery {
    private let text: String
    private let pid: Int32?
    private let isPureASCII: Bool
    private let lowerASCIINeedle: [UInt8]
    private let isDigitsOnly: Bool

    init(_ text: String) {
        self.text = text
        let bytes = Array(text.utf8)
        isPureASCII = bytes.allSatisfy { $0 < 128 }
        lowerASCIINeedle = bytes.map { byte in
            (byte &- 65) < 26 ? (byte | 0x20) : byte
        }
        isDigitsOnly = !lowerASCIINeedle.isEmpty && lowerASCIINeedle.allSatisfy { ($0 &- 48) < 10 }
        if bytes.count >= 4,
           lowerASCIINeedle[0] == 112,
           lowerASCIINeedle[1] == 105,
           lowerASCIINeedle[2] == 100,
           lowerASCIINeedle[3] == 58 {
            let suffix = String(decoding: bytes.dropFirst(4), as: UTF8.self)
            pid = Int32(suffix)
        } else {
            pid = nil
        }
    }

    func matches(_ entry: ProcessEntry) -> Bool {
        if let pid { return entry.pid == pid }
        if isPureASCII {
            if Self.asciiCaseInsensitiveContains(entry.name, needle: lowerASCIINeedle) { return true }
            if let app = entry.appGroupName, Self.asciiCaseInsensitiveContains(app, needle: lowerASCIINeedle) { return true }
            if let context = entry.contextDetail, Self.asciiCaseInsensitiveContains(context, needle: lowerASCIINeedle) { return true }
            if Self.asciiCaseInsensitiveContains(entry.commandLine, needle: lowerASCIINeedle) { return true }
            return isDigitsOnly && Self.pidDecimalContains(entry.pid, digitBytes: lowerASCIINeedle)
        }
        if entry.name.range(of: text, options: [.caseInsensitive, .diacriticInsensitive]) != nil { return true }
        if let app = entry.appGroupName, app.range(of: text, options: [.caseInsensitive, .diacriticInsensitive]) != nil { return true }
        if let context = entry.contextDetail, context.range(of: text, options: [.caseInsensitive, .diacriticInsensitive]) != nil { return true }
        if entry.commandLine.range(of: text, options: [.caseInsensitive, .diacriticInsensitive]) != nil { return true }
        return isDigitsOnly && Self.pidDecimalContains(entry.pid, digitBytes: lowerASCIINeedle)
    }

    func matchingPIDs(in entries: [ProcessEntry], shouldCancel: @Sendable () -> Bool = { false }) -> Set<Int32> {
        var pids = Set<Int32>()
        pids.reserveCapacity(entries.count)
        for entry in entries {
            if shouldCancel() { break }
            if matches(entry) { pids.insert(entry.pid) }
        }
        return pids
    }

    private static func asciiCaseInsensitiveContains(_ haystack: String, needle: [UInt8]) -> Bool {
        let needleCount = needle.count
        guard needleCount > 0 else { return true }
        return needle.withUnsafeBufferPointer { needleBuf in
            guard let nBase = needleBuf.baseAddress else { return true }
            func scan(_ hayBuf: UnsafeBufferPointer<UInt8>) -> Bool {
                let hayCount = hayBuf.count
                guard hayCount >= needleCount, let hBase = hayBuf.baseAddress else { return false }
                let first = nBase[0]
                let firstUpper = (first &- 97) < 26 ? (first &- 32) : first
                if needleCount == 1 {
                    if memchr(hBase, Int32(first), hayCount) != nil { return true }
                    return first != firstUpper && memchr(hBase, Int32(firstUpper), hayCount) != nil
                }
                let lastIdx = needleCount - 1
                let last = nBase[lastIdx]
                let lastUpper = (last &- 97) < 26 ? (last &- 32) : last
                let limit = hayCount - needleCount
                var idx = 0
                while idx <= limit {
                    let remaining = limit - idx + 1
                    let hitLower = memchr(hBase + idx, Int32(first), remaining)
                    let hitPtr: UnsafeMutableRawPointer?
                    if first == firstUpper {
                        hitPtr = hitLower
                    } else {
                        let upperSpan = hitLower.map {
                            (hBase + idx).distance(to: $0.assumingMemoryBound(to: UInt8.self))
                        } ?? remaining
                        let hitUpper = upperSpan > 0 ? memchr(hBase + idx, Int32(firstUpper), upperSpan) : nil
                        hitPtr = hitUpper ?? hitLower
                    }
                    guard let hitPtr else { return false }
                    let pos = hBase.distance(to: hitPtr.assumingMemoryBound(to: UInt8.self))
                    let endByte = hBase[pos + lastIdx]
                    if endByte == last || endByte == lastUpper {
                        var offset = 1
                        while offset < lastIdx {
                            let b = hBase[pos + offset]
                            let lower = (b &- 65) < 26 ? (b | 0x20) : b
                            if lower != nBase[offset] { break }
                            offset += 1
                        }
                        if offset == lastIdx { return true }
                    }
                    idx = pos + 1
                }
                return false
            }
            if let result = haystack.utf8.withContiguousStorageIfAvailable(scan) {
                return result
            }
            var copy = haystack
            return copy.withUTF8(scan)
        }
    }

    private static func pidDecimalContains(_ pid: Int32, digitBytes: [UInt8]) -> Bool {
        let needleCount = digitBytes.count
        guard needleCount > 0, needleCount <= 10 else { return needleCount == 0 }
        return digitBytes.withUnsafeBufferPointer { needleBuf in
            guard let nBase = needleBuf.baseAddress else { return false }
            return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 12) { buffer in
                guard let bBase = buffer.baseAddress else { return false }
                var value = UInt32(max(0, pid))
                var count = 0
                repeat {
                    bBase[count] = UInt8(value % 10) &+ 48
                    value /= 10
                    count += 1
                } while value > 0
                guard count >= needleCount else { return false }
                let maxStart = count - needleCount
                var start = 0
                while start <= maxStart {
                    var offset = 0
                    while offset < needleCount {
                        if bBase[count - 1 - start - offset] != nBase[offset] { break }
                        offset += 1
                    }
                    if offset == needleCount { return true }
                    start += 1
                }
                return false
            }
        }
    }
}
