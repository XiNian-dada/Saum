import Darwin
import Foundation

/// Parsed row from `launchctl list`.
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
        let uid = getuid()
        let home = FileManager.default.homeDirectoryForCurrentUser.path

        let directories: [(path: String, scope: StartupScope)] = [
            ("\(home)/Library/LaunchAgents", .userAgent),
            ("/Library/LaunchAgents", .globalAgent),
            ("/Library/LaunchDaemons", .globalDaemon)
        ]

        async let listResult = CommandRunner.run(executable: "/bin/launchctl", arguments: ["list"], timeout: 4.0)
        async let guiDisabledResult = CommandRunner.run(
            executable: "/bin/launchctl",
            arguments: ["print-disabled", "gui/\(uid)"],
            timeout: 4.0
        )
        async let sysDisabledResult = CommandRunner.run(
            executable: "/bin/launchctl",
            arguments: ["print-disabled", "system"],
            timeout: 4.0
        )

        let listRes = await listResult
        let guiRes = await guiDisabledResult
        let sysRes = await sysDisabledResult
        func succeeded(_ result: CommandResult) -> Bool {
            result.exitCode == 0 && !result.timedOut && !result.cancelled && !result.truncated
        }
        let listOK = succeeded(listRes)
        let guiOK = succeeded(guiRes)
        let systemOK = succeeded(sysRes)
        var complete = listOK && guiOK && systemOK
        let listMap = listOK ? parseLaunchctlList(listRes.stdout) : [:]
        let guiDisabled = guiOK ? parseDisabledServices(guiRes.stdout) : [:]
        let sysDisabled = systemOK ? parseDisabledServices(sysRes.stdout) : [:]

        let fm = FileManager.default
        let fileExists: (String) -> Bool = { path in
            fm.fileExists(atPath: path)
        }

        struct Preliminary {
            let label: String
            let scope: StartupScope
            let plistPath: String
            let executablePath: String?
            let executableExists: Bool
            let keepAlive: Bool
            let runAtLoad: Bool
            let isLoaded: Bool
            let isRunning: Bool
            let pid: Int32?
            let isDisabled: Bool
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
            for file in files.sorted() where file.hasSuffix(".plist") {
                let fullPath = "\(dir.path)/\(file)"
                guard let data = try? Data(contentsOf: URL(fileURLWithPath: fullPath)) else {
                    complete = false
                    continue
                }
                let parsed = parsePlistData(data, path: fullPath, scope: dir.scope, fileExists: fileExists)

                switch parsed {
                case .emptyPlaceholder(let label):
                    prelims.append(
                        Preliminary(
                            label: label,
                            scope: dir.scope,
                            plistPath: fullPath,
                            executablePath: nil,
                            executableExists: true,
                            keepAlive: false,
                            runAtLoad: false,
                            isLoaded: false,
                            isRunning: false,
                            pid: nil,
                            isDisabled: false,
                            lastExitCode: nil,
                            brokenReason: nil,
                            isEmptyPlaceholder: true
                        )
                    )
                case .broken(let label, let reason):
                    prelims.append(
                        Preliminary(
                            label: label,
                            scope: dir.scope,
                            plistPath: fullPath,
                            executablePath: nil,
                            executableExists: false,
                            keepAlive: false,
                            runAtLoad: false,
                            isLoaded: false,
                            isRunning: false,
                            pid: nil,
                            isDisabled: false,
                            lastExitCode: nil,
                            brokenReason: reason,
                            isEmptyPlaceholder: false
                        )
                    )
                case .valid(let label, let execPath, let execExists, let keepAlive, let runAtLoad, let plistDisabled):
                    let listEntry = listMap[label]
                    let isLoaded = listEntry != nil
                    let pid = listEntry?.pid
                    let isRunning = pid != nil
                    let overrideDisabled: Bool? = (dir.scope == .globalDaemon) ? sysDisabled[label] : guiDisabled[label]
                    let isDisabled = overrideDisabled ?? plistDisabled

                    prelims.append(
                        Preliminary(
                            label: label,
                            scope: dir.scope,
                            plistPath: fullPath,
                            executablePath: execPath,
                            executableExists: execExists,
                            keepAlive: keepAlive,
                            runAtLoad: runAtLoad,
                            isLoaded: isLoaded,
                            isRunning: isRunning,
                            pid: pid,
                            isDisabled: isDisabled,
                            lastExitCode: listEntry?.exitCode,
                            brokenReason: nil,
                            isEmptyPlaceholder: false
                        )
                    )
                }
            }
        }

        // Fetch `launchctl print` only for loaded, non-running user/global agents showing failures or unexpected KeepAlive gaps,
        // bounded by a shared monotonic round budget so multiple broken services cannot stall the audit indefinitely.
        var printSummaries: [String: LaunchctlPrintSummary] = [:]
        let printDeadline = MonotonicDeadline.after(seconds: max(0.25, printBudgetSeconds))
        for item in prelims {
            if Task.isCancelled { break }
            let remaining = printDeadline.remainingSeconds()
            if remaining <= 0.15 { break }

            let shouldInspect = !item.label.hasPrefix("com.apple.")
                && item.isLoaded
                && !item.isRunning
                && (item.scope == .userAgent || item.scope == .globalAgent)
                && (((item.lastExitCode ?? 0) != 0) || (item.keepAlive && !item.isDisabled))
            guard shouldInspect else { continue }

            let res = await CommandRunner.run(
                executable: "/bin/launchctl",
                arguments: ["print", "gui/\(uid)/\(item.label)"],
                timeout: min(2.0, remaining)
            )
            if succeeded(res) {
                printSummaries[item.label] = parseLaunchctlPrintSummary(res.stdout)
            } else {
                complete = false
            }
        }

        var items: [StartupItem] = []
        for item in prelims {
            let summary = printSummaries[item.label]
            let runs = summary?.runs
            let exitCode = item.lastExitCode ?? summary?.lastExitCode

            let issue = classifyIssue(
                brokenReason: item.brokenReason,
                isEmptyPlaceholder: item.isEmptyPlaceholder,
                isDisabled: item.isDisabled,
                executablePath: item.executablePath,
                executableExists: item.executableExists,
                keepAlive: item.keepAlive,
                isRunning: item.isRunning,
                runs: runs,
                exitCode: exitCode,
                state: summary?.state
            )

            let isThirdParty = !item.label.hasPrefix("com.apple.")
            guard isThirdParty else { continue }

            items.append(
                StartupItem(
                    id: "\(item.scope.rawValue)::\(item.plistPath)",
                    label: item.label,
                    scope: item.scope,
                    plistPath: item.plistPath,
                    executablePath: item.executablePath,
                    isLoaded: item.isLoaded,
                    isRunning: item.isRunning,
                    pid: item.pid,
                    isDisabled: item.isDisabled,
                    lastExitCode: exitCode,
                    runs: runs,
                    keepAlive: item.keepAlive,
                    runAtLoad: item.runAtLoad,
                    issue: issue,
                    isThirdParty: isThirdParty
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
    /// Distinguishes genuine crash loops (`spawn scheduled`, `KeepAlive` respawn loops, or repeated non-SIGKILL errors)
    /// from on-demand MachServices that accumulated runs over uptime and were reclaimed with `SIGKILL` (`-9`).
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
            if let r = runs, r >= 3 {
                return .crashLoop(runs: r, exitCode: exitCode ?? 1)
            }
            return .missingExecutable(path: execPath)
        }
        if let r = runs {
            let isSpawnScheduled = (state == "spawn scheduled")
            let code = exitCode ?? 0
            let isRealCrashLoop =
                (isSpawnScheduled && r >= 3)
                || (r >= 5 && code != 0 && (keepAlive || code != -9))
            if isRealCrashLoop {
                return .crashLoop(runs: r, exitCode: exitCode ?? 1)
            }
        }
        if let code = exitCode, code != 0, !isRunning {
            return .nonZeroExit(code: code)
        }
        return .none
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

    /// Parses `launchctl list` tabular output.
    public static func parseLaunchctlList(_ output: String) -> [String: LaunchctlListEntry] {
        var result: [String: LaunchctlListEntry] = [:]
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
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
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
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

    /// Extracts `state`, `runs`, and `last exit code` from `launchctl print` output.
    public static func parseLaunchctlPrintSummary(_ output: String) -> LaunchctlPrintSummary {
        var state: String?
        var runs: Int?
        var lastExitCode: Int?

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if state == nil, line.hasPrefix("state = ") {
                state = String(line.dropFirst("state = ".count))
            } else if runs == nil, line.hasPrefix("runs = ") {
                runs = Int(line.dropFirst("runs = ".count))
            } else if lastExitCode == nil, line.hasPrefix("last exit code = ") {
                let rawVal = String(line.dropFirst("last exit code = ".count))
                lastExitCode = Int(rawVal)
            }
        }
        return LaunchctlPrintSummary(state: state, runs: runs, lastExitCode: lastExitCode)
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

            let keepAlive: Bool
            if let boolVal = dict["KeepAlive"] as? Bool {
                keepAlive = boolVal
            } else if dict["KeepAlive"] is [String: Any] {
                keepAlive = true
            } else {
                keepAlive = false
            }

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
