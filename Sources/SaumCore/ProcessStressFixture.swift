import Foundation

/// Deterministic UI stress data, independent of the host's current process count and identities.
public enum ProcessStressFixture {
    public static func makeEntries(count: Int = 1_000) -> [ProcessEntry] {
        guard count > 0 else { return [] }
        precondition(count <= Int(Int32.max) - 20_000)
        let daemonCount = count >= 25 ? max(1, count / 25) : 0
        let appProcessCount = count - daemonCount
        let appCount = min(12, appProcessCount)
        var entries: [ProcessEntry] = []
        entries.reserveCapacity(count)

        for appIndex in 0..<appCount {
            let groupCount = appProcessCount / appCount + (appIndex < appProcessCount % appCount ? 1 : 0)
            let appName = String(format: "SaumStressApp%02d", appIndex + 1)
            let rootPID = Int32(20_000 + entries.count)
            let directChildren = min(24, groupCount - 1)
            for localIndex in 0..<groupCount {
                let pid = Int32(20_000 + entries.count)
                let ppid: Int32
                let name: String
                let executablePath: String
                if localIndex == 0 {
                    ppid = 1
                    name = appName
                    executablePath = "/Applications/\(appName).app/Contents/MacOS/\(appName)"
                } else {
                    if localIndex <= directChildren {
                        ppid = localIndex.isMultiple(of: 6) ? 1 : rootPID
                    } else {
                        ppid = rootPID + Int32(1 + (localIndex - directChildren - 1) % directChildren)
                    }
                    let role = localIndex <= directChildren ? "Helper" : "Worker"
                    name = "\(appName) \(role) \(localIndex)"
                    executablePath = "/Applications/\(appName).app/Contents/Frameworks/\(role).app/Contents/MacOS/\(name)"
                }
                entries.append(ProcessEntry(
                    pid: pid, ppid: ppid, uid: 501,
                    cpuPercent: localIndex == 0 ? 4 : Double(localIndex % 11) * 0.05,
                    rssBytes: UInt64(8 + localIndex % 32) * 1_048_576,
                    elapsedText: "01:00:00", name: name, executablePath: executablePath,
                    commandLine: "\(executablePath) --saum-stress-coalition=\(appIndex + 1) --worker=\(localIndex)",
                    appGroupName: appName, contextDetail: localIndex == 0 ? nil : "Synthetic helper",
                    isOwnedByCurrentUser: true, sustainedHighCPUSeconds: 0
                ))
            }
        }

        let daemonStartPID = Int32(20_000 + entries.count)
        for daemonIndex in 0..<daemonCount {
            let pid = daemonStartPID + Int32(daemonIndex)
            let name = String(format: "saum-stress-daemon-%02d", daemonIndex + 1)
            entries.append(ProcessEntry(
                pid: pid, ppid: daemonIndex.isMultiple(of: 2) ? 1 : pid - 1, uid: 0, cpuPercent: 0.02,
                rssBytes: 2_097_152, elapsedText: "12:00:00", name: name, executablePath: "/usr/libexec/\(name)",
                isOwnedByCurrentUser: false, sustainedHighCPUSeconds: 0
            ))
        }
        return entries
    }
}
