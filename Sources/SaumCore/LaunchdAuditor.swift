import Darwin
import Foundation

/// Architecture: merges launchctl runtime state with parsed launchd plist metadata into startup audit records.
/// Invariants: plist values remain typed, malformed fields stay unknown, and filesystem probes never follow symlinks.
/// Troubleshooting: inspect launchctl domains and plist ownership, then check symlink and special-file edge cases.
/// Runtime fields for a service listed by launchctl.
public struct LaunchctlListEntry: Sendable, Equatable {
    public let pid: Int32?
    public let exitCode: Int?
    public let label: String

    public init(pid: Int32?, exitCode: Int?, label: String) {
        self.pid = pid
        self.exitCode = exitCode
        self.label = label
    }
}

/// Parsed summary fields from `launchctl print <domain>/<label>`.
public struct LaunchctlPrintSummary: Sendable, Equatable {
    public let state: String?
    public let runs: Int?
    public let lastExitCode: Int?

    public init(state: String?, runs: Int?, lastExitCode: Int?) {
        self.state = state
        self.runs = runs
        self.lastExitCode = lastExitCode
    }
}

/// Result of parsing a single LaunchAgent / LaunchDaemon `.plist`.
public enum ParsedPlist: Sendable, Equatable {
    case valid(
        label: String,
        executablePath: String?,
        executableExists: Bool,
        keepAlive: Bool,
        runAtLoad: Bool,
        plistDisabled: Bool
    )
    case emptyPlaceholder(label: String)
    case broken(label: String, reason: String)
}

/// Audits LaunchAgents and LaunchDaemons across user and system directories.
public enum LaunchdAuditor {
    public static func audit(printBudgetSeconds: TimeInterval = 3.5) async -> [StartupItem] {
        await auditSnapshot(printBudgetSeconds: printBudgetSeconds).entries
    }

    public static func auditSnapshot(printBudgetSeconds: TimeInterval = 3.5) async -> AuditSnapshot<StartupItem> {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let directories: [(path: String, scope: StartupScope)] = [
            ("\(home)/Library/LaunchAgents", .userAgent),
            ("/Library/LaunchAgents", .globalAgent),
            ("/Library/LaunchDaemons", .globalDaemon)
        ]
        return await auditSnapshot(
            printBudgetSeconds: printBudgetSeconds, userID: getuid(), directories: directories
        ) { arguments, timeout, maxOutputBytes in
            await CommandRunner.run(
                executable: "/bin/launchctl", arguments: arguments,
                timeout: timeout, maxOutputBytes: maxOutputBytes
            )
        }
    }

    private struct ServiceID: Hashable {
        let domain: StartupDomain
        let label: String
    }

    static func auditSnapshot(
        printBudgetSeconds: TimeInterval = 3.5,
        userID: UInt32,
        directories: [(path: String, scope: StartupScope)],
        runLaunchctl: @Sendable ([String], TimeInterval, Int) async -> CommandResult
    ) async -> AuditSnapshot<StartupItem> {
        let guiTarget = StartupDomain.gui.target(userID: userID)
        let systemTarget = StartupDomain.system.target(userID: userID)
        let domainOutputLimit = 2 * 1024 * 1024
        async let guiPrint = runLaunchctl(["print", guiTarget], 4, domainOutputLimit)
        async let systemPrint = runLaunchctl(["print", systemTarget], 4, domainOutputLimit)
        async let guiDisabled = runLaunchctl(["print-disabled", guiTarget], 4, domainOutputLimit)
        async let systemDisabled = runLaunchctl(["print-disabled", systemTarget], 4, domainOutputLimit)

        @Sendable func succeeded(_ result: CommandResult) -> Bool {
            result.exitCode == 0 && !result.timedOut && !result.cancelled && !result.truncated
        }
        @Sendable func runtime(_ result: CommandResult, target: String) -> [String: LaunchctlListEntry]? {
            guard succeeded(result) else { return nil }
            return parseDomainServices(result.stdout, target: target)
        }
        @Sendable func disabled(_ result: CommandResult) -> [String: Bool]? {
            guard succeeded(result),
                  let rows = sectionRows(named: "disabled services", in: result.stdout) else { return nil }
            let entries = parseDisabledServices(rows.joined(separator: "\n"))
            return entries.count == rows.count ? entries : nil
        }

        let runtimeByDomain: [StartupDomain: [String: LaunchctlListEntry]] = [
            .gui: runtime(await guiPrint, target: guiTarget),
            .system: runtime(await systemPrint, target: systemTarget)
        ].compactMapValues { $0 }
        let disabledByDomain: [StartupDomain: [String: Bool]] = [
            .gui: disabled(await guiDisabled),
            .system: disabled(await systemDisabled)
        ].compactMapValues { $0 }
        var complete = runtimeByDomain.count == 2 && disabledByDomain.count == 2

        let fm = FileManager.default
        let fileExists: (String) -> Bool = { path in
            fm.fileExists(atPath: path)
        }

        struct Preliminary {
            let label: String
            let scope: StartupScope
            var serviceID: ServiceID { ServiceID(domain: scope.domain, label: label) }
            let plistPath: String
            let executablePath: String?
            let executableExists: Bool
            let keepAlive: Bool
            let runAtLoad: Bool
            let runtimeState: StartupRuntimeState
            let pid: Int32?
            let enablement: StartupEnablement
            let lastExitCode: Int?
            let brokenReason: String?
            let isEmptyPlaceholder: Bool
        }

        var prelims: [Preliminary] = []

        for dir in directories {
            let files: [String]
            do {
                files = try fm.contentsOfDirectory(atPath: dir.path)
            } catch let error as NSError {
                if error.domain != NSCocoaErrorDomain || error.code != NSFileReadNoSuchFileError {
                    complete = false
                }
                continue
            }
            let domain = dir.scope.domain
            let services = runtimeByDomain[domain]
            let disabledServices = disabledByDomain[domain]

            for file in files.sorted() where file.hasSuffix(".plist") {
                let fullPath = "\(dir.path)/\(file)"
                guard let data = readPlistData(path: fullPath) else {
                    complete = false
                    continue
                }
                let parsed = parsePlistData(data, path: fullPath, scope: dir.scope, fileExists: fileExists)

                let label: String
                let execPath: String?
                let execExists: Bool
                let keepAlive: Bool
                let runAtLoad: Bool
                let plistDisabled: Bool
                let brokenReason: String?
                let isEmptyPlaceholder: Bool

                switch parsed {
                case .emptyPlaceholder(let fallback):
                    (label, execPath, execExists, keepAlive, runAtLoad, plistDisabled) = (fallback, nil, true, false, false, false)
                    (brokenReason, isEmptyPlaceholder) = (nil, true)
                case .broken(let fallback, let reason):
                    (label, execPath, execExists, keepAlive, runAtLoad, plistDisabled) = (fallback, nil, false, false, false, false)
                    (brokenReason, isEmptyPlaceholder) = (reason, false)
                case .valid(let parsedLabel, let program, let exists, let keep, let load, let disabledByPlist):
                    (label, execPath, execExists, keepAlive, runAtLoad, plistDisabled) = (parsedLabel, program, exists, keep, load, disabledByPlist)
                    (brokenReason, isEmptyPlaceholder) = (nil, false)
                }
                guard !label.hasPrefix("com.apple.") else { continue }

                let service = services?[label]
                let runtimeState: StartupRuntimeState
                if services == nil {
                    runtimeState = .unknown
                } else if let service {
                    runtimeState = service.pid == nil ? .loaded : .running
                } else {
                    runtimeState = .notLoaded
                }

                let enablement: StartupEnablement
                if let disabledServices {
                    enablement = (disabledServices[label] ?? plistDisabled) ? .disabled : .enabled
                } else {
                    enablement = .unknown
                }

                prelims.append(Preliminary(
                    label: label, scope: dir.scope, plistPath: fullPath, executablePath: execPath,
                    executableExists: execExists, keepAlive: keepAlive, runAtLoad: runAtLoad,
                    runtimeState: runtimeState, pid: service?.pid, enablement: enablement,
                    lastExitCode: service?.exitCode, brokenReason: brokenReason, isEmptyPlaceholder: isEmptyPlaceholder
                ))
            }
        }

        // Fetch details for loaded, non-running services showing failures or unexpected KeepAlive gaps,
        // bounded by a shared monotonic round budget so multiple broken services cannot stall the audit indefinitely.
        var printSummaries: [ServiceID: LaunchctlPrintSummary] = [:]
        var inspected = Set<ServiceID>()
        let printDeadline = MonotonicDeadline.after(seconds: max(0.25, printBudgetSeconds))
        for item in prelims {
            let shouldInspect = item.runtimeState == .loaded
                && ((item.lastExitCode ?? 0) != 0 || (item.keepAlive && item.enablement == .enabled))
            guard shouldInspect, inspected.insert(item.serviceID).inserted else { continue }

            let remaining = printDeadline.remainingSeconds()
            guard !Task.isCancelled, remaining > 0.15 else {
                complete = false
                break
            }
            let domainTarget = item.scope.domain.target(userID: userID)
            let res = await runLaunchctl(["print", "\(domainTarget)/\(item.label)"], min(2, remaining), 256 * 1024)
            if succeeded(res) {
                printSummaries[item.serviceID] = parseLaunchctlPrintSummary(res.stdout)
            } else {
                complete = false
            }
        }

        var items: [StartupItem] = []
        for item in prelims {
            let summary = printSummaries[item.serviceID]
            let runs = summary?.runs
            // The later service snapshot can already describe a successful subsequent run.
            let exitCode = summary?.lastExitCode ?? item.lastExitCode

            let runtimeState: StartupRuntimeState = summary?.state == "running" ? .running : item.runtimeState
            let issue = classifyIssue(
                brokenReason: item.brokenReason,
                isEmptyPlaceholder: item.isEmptyPlaceholder,
                isDisabled: item.enablement != .enabled,
                executablePath: item.executablePath,
                executableExists: item.executableExists,
                keepAlive: item.keepAlive,
                isRunning: runtimeState == .running,
                runs: runs,
                exitCode: exitCode,
                state: summary?.state
            )

            items.append(
                StartupItem(
                    id: "\(item.scope.rawValue)::\(item.plistPath)",
                    label: item.label,
                    scope: item.scope,
                    plistPath: item.plistPath,
                    executablePath: item.executablePath,
                    runtimeState: runtimeState,
                    pid: item.pid,
                    enablement: item.enablement,
                    lastExitCode: exitCode,
                    runs: runs,
                    keepAlive: item.keepAlive,
                    runAtLoad: item.runAtLoad,
                    issue: issue,
                    isThirdParty: true
                )
            )
        }

        let sorted = items.sorted { lhs, rhs in
            let lRank = sortRank(lhs)
            let rRank = sortRank(rhs)
            if lRank != rRank { return lRank < rRank }
            return lhs.label.localizedCaseInsensitiveCompare(rhs.label) == .orderedAscending
        }
        return AuditSnapshot(entries: sorted, isComplete: complete)
    }

    /// Classifies a LaunchAgent or LaunchDaemon's operational status.
    /// launchd counts all activations, including successful ones. Escalate a failed exit only
    /// with evidence of a scheduled respawn or an unexpected gap in a KeepAlive service.
    public static func classifyIssue(
        brokenReason: String?,
        isEmptyPlaceholder: Bool,
        isDisabled: Bool,
        executablePath: String?,
        executableExists: Bool,
        keepAlive: Bool,
        isRunning: Bool,
        runs: Int?,
        exitCode: Int?,
        state: String?
    ) -> StartupIssue {
        if let reason = brokenReason {
            return .brokenPlist(reason: reason)
        }
        if isEmptyPlaceholder {
            return .none
        }
        if !isDisabled, let execPath = executablePath, !executableExists {
            return .missingExecutable(path: execPath)
        }
        guard !isRunning, state != "running", let exitCode, exitCode != 0 else { return .none }
        if let runs, (state == "spawn scheduled" && runs >= 3) || (!isDisabled && keepAlive && runs >= 5) {
            return .crashLoop(runs: runs, exitCode: exitCode)
        }
        return .nonZeroExit(code: exitCode)
    }

    private static func sortRank(_ item: StartupItem) -> Int {
        switch item.issue {
        case .crashLoop: return 0
        case .brokenPlist, .missingExecutable: return 1
        case .nonZeroExit(let code): return code == -9 ? 4 : 2
        case .none:
            if item.isRunning { return 3 }
            if item.isLoaded && !item.isDisabled { return 4 }
            return 5
        }
    }

    /// Reads the service inventory from an explicit `launchctl print <domain>` result.
    static func parseDomainServices(_ output: String, target: String) -> [String: LaunchctlListEntry]? {
        guard output.split(whereSeparator: \.isNewline).first == "\(target) = {",
              let rows = sectionRows(named: "services", in: output) else { return nil }
        var entries: [String: LaunchctlListEntry] = [:]
        for row in rows {
            let columns = row.split(maxSplits: 2, whereSeparator: \.isWhitespace)
            guard columns.count == 3 else { return nil }
            let pid = columns[0] == "-" ? 0 : Int32(columns[0])
            guard let pid, pid >= 0 else { return nil }
            let rawStatus = columns[1]
            let exitCode = Int(rawStatus)
            guard exitCode != nil || rawStatus == "-" || (rawStatus.hasPrefix("(") && rawStatus.hasSuffix(")")) else {
                return nil
            }
            let label = columns[2].trimmingCharacters(in: .whitespaces)
            guard !label.isEmpty, entries[label] == nil else { return nil }
            entries[label] = LaunchctlListEntry(pid: pid > 0 ? pid : nil, exitCode: exitCode, label: label)
        }
        return entries
    }

    /// Requires a closed section at its original indentation to reject truncated launchctl output.
    private static func sectionRows(named section: String, in output: String) -> [Substring]? {
        var rows: [Substring] = []
        var indentation: Substring?
        let opening = "\(section) = {"
        for line in output.split(whereSeparator: \.isNewline) {
            let body = line.drop(while: \.isWhitespace)
            if let indentation {
                if line == indentation + "}" { return rows }
                guard line.prefix(while: \.isWhitespace).count > indentation.count else { return nil }
                rows.append(body)
            } else if body == opening {
                indentation = line.prefix(while: \.isWhitespace)
            }
        }
        return nil
    }

    /// Parses `launchctl list` tabular output.
    public static func parseLaunchctlList(_ output: String) -> [String: LaunchctlListEntry] {
        var result: [String: LaunchctlListEntry] = [:]
        for line in trimmedLines(in: output) {
            guard !line.isEmpty else { continue }

            let cols = line.split(maxSplits: 2, omittingEmptySubsequences: true, whereSeparator: { $0 == "\t" || $0 == " " })
            guard cols.count == 3 else { continue }
            let pidCol = String(cols[0])
            let statusCol = String(cols[1])
            let labelCol = String(cols[2]).trimmingCharacters(in: .whitespaces)

            if pidCol == "PID" && labelCol == "Label" { continue }

            let pid = pidCol == "-" ? nil : Int32(pidCol)
            let exitCode = statusCol == "-" ? nil : Int(statusCol)
            result[labelCol] = LaunchctlListEntry(pid: pid, exitCode: exitCode, label: labelCol)
        }
        return result
    }

    /// Parses `launchctl print-disabled` output (`"label" => disabled|enabled`).
    public static func parseDisabledServices(_ output: String) -> [String: Bool] {
        var result: [String: Bool] = [:]
        for line in trimmedLines(in: output) {
            guard line.hasPrefix("\""), let arrowRange = line.range(of: "\" => ") else { continue }
            let label = String(line[line.index(after: line.startIndex)..<arrowRange.lowerBound])
            let value = line[arrowRange.upperBound...].trimmingCharacters(in: .whitespaces)
            if value == "disabled" {
                result[label] = true
            } else if value == "enabled" {
                result[label] = false
            }
        }
        return result
    }

    /// Normalizes a terminating signal to the negative status used by the domain listing.
    public static func parseLaunchctlPrintSummary(_ output: String) -> LaunchctlPrintSummary {
        var state: String?
        var runs: Int?
        var lastExitCode: Int?

        for line in trimmedLines(in: output) {
            if state == nil, line.hasPrefix("state = ") {
                state = String(line.dropFirst("state = ".count))
            } else if runs == nil, line.hasPrefix("runs = ") {
                runs = Int(line.dropFirst("runs = ".count))
            } else if lastExitCode == nil, line.hasPrefix("last exit code = ") {
                let rawVal = String(line.dropFirst("last exit code = ".count))
                lastExitCode = Int(rawVal)
            } else if lastExitCode == nil, line.hasPrefix("last terminating signal = "),
                      let value = line.split(whereSeparator: \.isWhitespace).last,
                      let signal = Int(value), (1..<Int(NSIG)).contains(signal) {
                lastExitCode = -signal
            }
        }
        return LaunchctlPrintSummary(state: state, runs: runs, lastExitCode: lastExitCode)
    }

    private static func trimmedLines(in output: String) -> some Sequence<String> {
        output.split(whereSeparator: \.isNewline).lazy.map {
            $0.trimmingCharacters(in: .whitespaces)
        }
    }

    private static let maximumPlistBytes = 1024 * 1024

    /// Opens only regular, non-symlink files and reads at most the configured cap.
    /// O_NONBLOCK prevents special files from stalling the audit. O_NOFOLLOW rejects symlinks.
    static func readPlistData(path: String) -> Data? {
        let fd = open(path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size >= 0, info.st_size <= maximumPlistBytes else { return nil }
        var data = Data()
        data.reserveCapacity(Int(info.st_size))
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            guard !Task.isCancelled else { return nil }
            let count = read(fd, &buffer, buffer.count)
            if count == 0 { return data }
            if count < 0 {
                if errno == EINTR { continue }
                return nil
            }
            guard data.count <= maximumPlistBytes - count else { return nil }
            data.append(contentsOf: buffer[..<count])
        }
    }

    /// Parses a `.plist` payload cleanly, distinguishing empty placeholders (`{}`) from corrupt XML.
    public static func parsePlistData(
        _ data: Data,
        path: String,
        scope: StartupScope,
        fileExists: (String) -> Bool
    ) -> ParsedPlist {
        let fallbackLabel = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        do {
            let raw = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
            guard let dict = raw as? [String: Any] else {
                return .broken(label: fallbackLabel, reason: "Top-level plist object is not a dictionary")
            }
            if dict.isEmpty {
                return .emptyPlaceholder(label: fallbackLabel)
            }

            let label = (dict["Label"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedLabel = (label?.isEmpty == false) ? label! : fallbackLabel

            let args = dict["ProgramArguments"] as? [String]
            let program = (dict["Program"] as? String) ?? args?.first

            // Only unconditional KeepAlive implies that an idle service should be running.
            // A dictionary can depend on network state, previous exits or other conditions.
            let keepAlive = dict["KeepAlive"] as? Bool ?? false

            let runAtLoad = (dict["RunAtLoad"] as? Bool) ?? false
            let plistDisabled = (dict["Disabled"] as? Bool) ?? false

            let execExists: Bool
            if let program {
                let primaryExists = !program.hasPrefix("/") || fileExists(program)
                let shellWrappers = Set(["/bin/bash", "/bin/sh", "/bin/zsh", "/usr/bin/env"])
                if primaryExists, shellWrappers.contains(program),
                   let args, args.count >= 2, args[1].hasPrefix("/") {
                    execExists = fileExists(args[1])
                } else {
                    execExists = primaryExists
                }
            } else {
                execExists = true
            }

            return .valid(
                label: resolvedLabel,
                executablePath: program,
                executableExists: execExists,
                keepAlive: keepAlive,
                runAtLoad: runAtLoad,
                plistDisabled: plistDisabled
            )
        } catch {
            return .broken(label: fallbackLabel, reason: error.localizedDescription)
        }
    }
}
