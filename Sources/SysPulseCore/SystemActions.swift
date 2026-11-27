import AppKit
import Darwin
import Foundation

public enum ActionError: Error, LocalizedError, Sendable {
    case permissionDenied(String)
    case processError(String)
    case helperNotFound(String)
    case userCancelled
    case executionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .permissionDenied(let msg),
             .processError(let msg),
             .helperNotFound(let msg),
             .executionFailed(let msg):
            return msg
        case .userCancelled:
            return L10n.string("error.helper.cancelled")
        }
    }
}

/// Safe user-space actions, socket-helper lifecycle, and privileged fan invocation.
public enum SystemActions {
    @MainActor
    public static func revealInFinder(path: String) {
        let url = URL(fileURLWithPath: path)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    @MainActor
    public static func copyToClipboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    @MainActor
    public static func openStorageSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.settings.Storage") {
            NSWorkspace.shared.open(url)
        }
    }

    @MainActor
    public static func openScreenRecordingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    @MainActor
    public static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @MainActor
    public static func openCalendarPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
            NSWorkspace.shared.open(url)
        }
    }

    @MainActor
    public static func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    @MainActor
    public static func openCalendarApp() {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    @MainActor
    public static func openURLString(_ raw: String) {
        if let url = URL(string: raw) {
            NSWorkspace.shared.open(url)
        }
    }

    public struct ProcessTerminationTarget: Sendable {
        public let pid: Int32
        public let name: String
        fileprivate let uid: UInt32
        fileprivate let startedAtSeconds: Int
        fileprivate let startedAtMicroseconds: Int32
    }

    public static func processTerminationTarget(pid: Int32, name: String) -> ProcessTerminationTarget? {
        guard pid > 1, pid != getpid() else { return nil }
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var process = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        guard sysctl(&mib, UInt32(mib.count), &process, &size, nil, 0) == 0,
              size == MemoryLayout<kinfo_proc>.size, process.kp_proc.p_pid == pid,
              process.kp_eproc.e_ucred.cr_uid == getuid(),
              process.kp_proc.p_starttime.tv_sec > 0 else { return nil }
        return ProcessTerminationTarget(
            pid: pid, name: name, uid: process.kp_eproc.e_ucred.cr_uid,
            startedAtSeconds: process.kp_proc.p_starttime.tv_sec,
            startedAtMicroseconds: process.kp_proc.p_starttime.tv_usec
        )
    }

    /// Revalidate the live process identity immediately before sending SIGTERM.
    public static func terminateUserProcess(
        _ target: ProcessTerminationTarget,
        language: AppLanguage = .system
    ) -> Result<Void, ActionError> {
        guard let current = processTerminationTarget(pid: target.pid, name: target.name),
              current.uid == target.uid, current.startedAtSeconds == target.startedAtSeconds,
              current.startedAtMicroseconds == target.startedAtMicroseconds else {
            return .failure(.processError(L10n.string("error.process.identity_changed", language: language)))
        }
        if kill(target.pid, SIGTERM) == 0 {
            return .success(())
        }
        return .failure(.processError(L10n.format(
            "error.process.kill_failed_fmt", language: language, target.pid, String(cString: strerror(errno))
        )))
    }

    /// Enables or disables a user-domain LaunchAgent (`userAgent` or `globalAgent` per-user override).
    public static func setUserLaunchAgentEnabled(
        item: StartupItem,
        enabled: Bool,
        language: AppLanguage = .system
    ) async -> Result<Void, ActionError> {
        guard item.domain == .gui else {
            return .failure(.permissionDenied(L10n.string("error.permission.daemon_readonly", language: language)))
        }
        guard item.canToggleInUserDomain else {
            return .failure(.executionFailed(L10n.string("startup.badge.enablement_unknown", language: language)))
        }

        let domainTarget = item.domain.target(userID: getuid())
        let serviceTarget = "\(domainTarget)/\(item.label)"

        if enabled {
            let enableRes = await CommandRunner.run(
                executable: "/bin/launchctl",
                arguments: ["enable", serviceTarget],
                timeout: 4.0,
                qos: .userInitiated
            )
            if enableRes.exitCode != 0 {
                let msg = enableRes.stderr.isEmpty
                    ? L10n.string("error.launchctl.enable_failed", language: language)
                    : enableRes.stderr
                return .failure(.executionFailed(msg))
            }
            let load = await CommandRunner.run(
                executable: "/bin/launchctl",
                arguments: ["bootstrap", domainTarget, item.plistPath],
                timeout: 4.0,
                qos: .userInitiated
            )
            if load.exitCode != 0 || load.timedOut || load.truncated || load.cancelled {
                let current = await CommandRunner.run(executable: "/bin/launchctl", arguments: ["print", serviceTarget], timeout: 4.0)
                guard current.exitCode == 0 && !current.timedOut && !current.cancelled else {
                    return .failure(.executionFailed(L10n.string("error.launchctl.enabled_not_loaded", language: language)))
                }
            }
            return .success(())
        } else {
            let disableRes = await CommandRunner.run(
                executable: "/bin/launchctl",
                arguments: ["disable", serviceTarget],
                timeout: 4.0,
                qos: .userInitiated
            )
            if disableRes.exitCode != 0 {
                let msg = disableRes.stderr.isEmpty
                    ? L10n.string("error.launchctl.disable_failed", language: language)
                    : disableRes.stderr
                return .failure(.executionFailed(msg))
            }
            let unload = await CommandRunner.run(
                executable: "/bin/launchctl",
                arguments: ["bootout", serviceTarget],
                timeout: 4.0,
                qos: .userInitiated
            )
            if unload.exitCode != 0 || unload.timedOut || unload.truncated || unload.cancelled {
                let current = await CommandRunner.run(executable: "/bin/launchctl", arguments: ["print", serviceTarget], timeout: 4.0)
                // launchctl print on current macOS uses 113 for a service missing from a valid domain.
                guard current.exitCode == 113 && !current.timedOut && !current.cancelled else {
                    return .failure(.executionFailed(L10n.string("error.launchctl.disabled_not_unloaded", language: language)))
                }
            }
            return .success(())
        }
    }

    /// Resolves the bundled or sibling `syspulse-smc` executable path.
    public static func resolveSMCHelperPath() -> String? {
        let fm = FileManager.default
        if let mainExec = Bundle.main.executableURL {
            let sibling = mainExec.deletingLastPathComponent().appendingPathComponent("syspulse-smc").path
            if fm.isExecutableFile(atPath: sibling) {
                return sibling
            }
        }
        if let arg0 = CommandLine.arguments.first {
            let execURL = URL(fileURLWithPath: arg0).resolvingSymlinksInPath()
            let sibling = execURL.deletingLastPathComponent().appendingPathComponent("syspulse-smc").path
            if fm.isExecutableFile(atPath: sibling) {
                return sibling
            }
        }
        return nil
    }

    public static func isSMCHelperInstalled() -> Bool {
        let fm = FileManager.default
        return fm.isExecutableFile(atPath: SMCHelperProtocol.helperBinaryPath)
            && fm.fileExists(atPath: SMCHelperProtocol.helperPlistPath)
    }

    /// Probes the installed helper socket and returns `"PONG v3"` / `"PONG v2"` / `"PONG"` if reachable.
    public static func checkHelperVersion() -> String? {
        guard isSMCHelperInstalled() else { return nil }
        switch SMCHelperClient.send(.ping, timeoutSeconds: 1.5) {
        case .success(let payload):
            return payload
        case .failure:
            return nil
        }
    }

    /// Installs the on-demand socket-activated root LaunchDaemon via a single administrator authorization prompt.
    public static func installSMCHelper(language: AppLanguage = .system) async -> Result<Void, ActionError> {
        guard let bundledHelper = resolveSMCHelperPath() else {
            return .failure(.helperNotFound(L10n.string("error.helper.not_found", language: language)))
        }

        let plistContent = SMCHelperProtocol.generateLaunchDaemonPlist(allowedUID: getuid())
        let tempPlist = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("syspulse-smc-helper-\(UUID().uuidString).plist")

        do {
            try plistContent.write(to: tempPlist, atomically: true, encoding: .utf8)
        } catch {
            return .failure(.executionFailed(error.localizedDescription))
        }
        defer { try? FileManager.default.removeItem(at: tempPlist) }

        let shellCmd = [
            "mkdir -p /Library/PrivilegedHelperTools",
            "install -m 755 -o root -g wheel \(shellQuote(bundledHelper)) \(shellQuote(SMCHelperProtocol.helperBinaryPath))",
            "install -m 644 -o root -g wheel \(shellQuote(tempPlist.path)) \(shellQuote(SMCHelperProtocol.helperPlistPath))",
            "launchctl bootout system/\(SMCHelperProtocol.helperLabel) 2>/dev/null || true",
            "launchctl bootstrap system \(shellQuote(SMCHelperProtocol.helperPlistPath))"
        ].joined(separator: " && ")

        let authResult = await runPrivilegedShell(shellCmd, language: language)
        if case .failure(let err) = authResult {
            return .failure(err)
        }

        // Verify socket activation works immediately.
        switch await SMCHelperClient.sendAsync(.ping, timeoutSeconds: 3.0) {
        case .success:
            return .success(())
        case .failure:
            try? await Task.sleep(for: .milliseconds(250))
            switch await SMCHelperClient.sendAsync(.ping, timeoutSeconds: 3.0) {
            case .success:
                return .success(())
            case .failure(let err):
                return .failure(err)
            }
        }
    }

    /// Uninstalls the socket-activated SMC LaunchDaemon and binary via one administrator authorization prompt.
    public static func uninstallSMCHelper(language: AppLanguage = .system) async -> Result<Void, ActionError> {
        let shellCmd = [
            "launchctl bootout system/\(SMCHelperProtocol.helperLabel) 2>/dev/null || true",
            "rm -f \(shellQuote(SMCHelperProtocol.helperPlistPath)) \(shellQuote(SMCHelperProtocol.helperBinaryPath)) \(shellQuote(SMCHelperProtocol.helperSocketPath))"
        ].joined(separator: " && ")

        switch await runPrivilegedShell(shellCmd, language: language) {
        case .success:
            return .success(())
        case .failure(let err):
            return .failure(err)
        }
    }

    /// Applies manual or auto fan control, routing passwordlessly through the socket helper when installed.
    public static func applyFanControl(
        request: FanControlRequest,
        language: AppLanguage = .system
    ) async -> Result<String, ActionError> {
        if isSMCHelperInstalled() {
            let cmd: SMCHelperProtocol.Command
            switch request {
            case .restoreAuto(let fanIndex):
                cmd = .auto(fanIndex: fanIndex)
            case .setTargetRPM(let fanIndex, let rpm):
                cmd = .set(fanIndex: fanIndex, rpm: max(1, Int(rpm.rounded())))
            }
            return await SMCHelperClient.sendAsync(cmd, timeoutSeconds: 4.0)
        }

        switch request {
        case .restoreAuto(let fanIndex):
            let target = fanIndex.map { String($0) } ?? "all"
            return await runPrivilegedSMCShellCommands([["auto", target]], language: language)
        case .setTargetRPM(let fanIndex, let rpm):
            let target = fanIndex.map { String($0) } ?? "all"
            let intRPM = max(1, Int(rpm.rounded()))
            return await runPrivilegedSMCShellCommands([["set", target, String(intRPM)]], language: language)
        }
    }

    /// Applies multiple per-fan RPM targets inside one socket request or one administrator prompt.
    public static func applyFanBatch(
        _ targets: [(fanIndex: Int, rpm: Double)],
        language: AppLanguage = .system
    ) async -> Result<String, ActionError> {
        let validPairs = targets.compactMap { entry -> (fanIndex: Int, rpm: Int)? in
            guard entry.fanIndex >= 0 else { return nil }
            return (fanIndex: entry.fanIndex, rpm: max(1, Int(entry.rpm.rounded())))
        }
        guard !validPairs.isEmpty else {
            return .failure(.executionFailed("No valid fan targets specified."))
        }

        if isSMCHelperInstalled() {
            return await sendFanBatchToHelper(validPairs)
        }

        let commands = validPairs.map { ["set", String($0.fanIndex), String($0.rpm)] }
        return await runPrivilegedSMCShellCommands(commands, language: language)
    }

    static func sendFanBatchToHelper(
        _ validPairs: [(fanIndex: Int, rpm: Int)],
        socketPath: String = SMCHelperProtocol.helperSocketPath,
        timeoutSeconds: Double = 4.0
    ) async -> Result<String, ActionError> {
        let batchResult = await SMCHelperClient.sendAsync(
            .batch(validPairs),
            socketPath: socketPath,
            timeoutSeconds: timeoutSeconds
        )
        if case .failure(.executionFailed(let message)) = batchResult,
           message.localizedCaseInsensitiveContains("invalid command") {
            // Backward compatibility for an already-installed v2 helper before the user clicks Upgrade:
            // fall back to sequential `SET` commands over the existing socket.
            var lastReply = ""
            for pair in validPairs {
                let step = await SMCHelperClient.sendAsync(
                    .set(fanIndex: pair.fanIndex, rpm: pair.rpm),
                    socketPath: socketPath,
                    timeoutSeconds: timeoutSeconds
                )
                switch step {
                case .success(let reply):
                    lastReply = reply
                case .failure(let err):
                    return .failure(err)
                }
            }
            return .success(lastReply)
        }
        return batchResult
    }

    /// Enables or pauses battery charging. Automated loops pass `allowInteractiveFallback = false` to never interrupt with password prompts.
    public static func applyBatteryChargeAllowed(
        _ allowed: Bool,
        allowInteractiveFallback: Bool = true,
        language: AppLanguage = .system
    ) async -> Result<String, ActionError> {
        if isSMCHelperInstalled() {
            return await SMCHelperClient.sendAsync(.charge(allowed: allowed), timeoutSeconds: 4.0)
        }
        guard allowInteractiveFallback else {
            return .failure(.helperNotFound(L10n.string("error.helper.not_found", language: language)))
        }
        return await runPrivilegedSMCShellCommands([["charge", allowed ? "allow" : "pause"]], language: language)
    }

    /// Enables or disables adapter discharge mode while plugged in.
    public static func applyBatteryDischarge(
        _ enabled: Bool,
        allowInteractiveFallback: Bool = true,
        language: AppLanguage = .system
    ) async -> Result<String, ActionError> {
        if isSMCHelperInstalled() {
            return await SMCHelperClient.sendAsync(.discharge(enabled: enabled), timeoutSeconds: 4.0)
        }
        guard allowInteractiveFallback else {
            return .failure(.helperNotFound(L10n.string("error.helper.not_found", language: language)))
        }
        return await runPrivilegedSMCShellCommands([["discharge", enabled ? "on" : "off"]], language: language)
    }

    private static func runPrivilegedSMCShellCommands(
        _ invocations: [[String]],
        language: AppLanguage
    ) async -> Result<String, ActionError> {
        guard let helperPath = resolveSMCHelperPath() else {
            return .failure(.helperNotFound(L10n.string("error.helper.not_found", language: language)))
        }

        let quotedHelper = shellQuote(helperPath)
        let joinedShell = invocations.map { args in
            ([quotedHelper] + args.map(shellQuote)).joined(separator: " ")
        }.joined(separator: " && ")

        return await runPrivilegedShell(joinedShell, language: language)
    }

    private static func runPrivilegedShell(
        _ shellCommand: String,
        language: AppLanguage
    ) async -> Result<String, ActionError> {
        let escapedForAppleScript = shellCommand
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")

        let script = "do shell script \"\(escapedForAppleScript)\" with administrator privileges"
        let res = await CommandRunner.run(
            executable: "/usr/bin/osascript",
            arguments: ["-e", script],
            timeout: 45.0,
            qos: .userInitiated
        )

        if res.timedOut {
            return .failure(.executionFailed(L10n.string("error.helper.timeout", language: language)))
        }
        if res.exitCode == 0 {
            return .success(res.stdout.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let err = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if err.contains("-128") || err.localizedCaseInsensitiveContains("cancelled") || err.localizedCaseInsensitiveContains("canceled") {
            return .failure(.userCancelled)
        }
        return .failure(.executionFailed(err.isEmpty ? L10n.format("error.helper.osascript_exit_fmt", language: language, res.exitCode) : err))
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Formats a clean Markdown diagnostic snapshot for clipboard sharing.
    public static func buildDiagnosticReport(
        vitals: SystemVitals?,
        healthLevel: HealthLevel,
        anomalies: [Anomaly],
        topProcesses: [ProcessEntry],
        startupItems: [StartupItem],
        listeningPorts: [ListeningPort],
        largeLogs: [LargeLogEntry],
        fans: [FanInfo],
        battery: BatteryTelemetry? = nil,
        language: AppLanguage = .system,
        redacted: Bool = false
    ) -> String {
        var lines: [String] = []
        let formatter = ISO8601DateFormatter()
        lines.append(L10n.string("report.title", language: language))
        lines.append(L10n.format("report.timestamp", language: language, formatter.string(from: Date())))
        lines.append(L10n.format("report.health_fmt", language: language, healthLevel.localizedLabel(language: language), anomalies.count))

        if let v = vitals {
            lines.append(L10n.format(
                "report.cpu_fmt",
                language: language,
                v.cpuTotalPercent, v.load1, v.load5, v.load15, v.logicalCores
            ))
            lines.append(L10n.format(
                "report.memory_fmt",
                language: language,
                SysPulseFormat.bytes(v.memoryUsedBytes),
                SysPulseFormat.bytes(v.memoryTotalBytes),
                v.memoryPressure.localizedLabel(language: language),
                SysPulseFormat.bytes(v.swapUsedBytes)
            ))
            lines.append(L10n.format(
                "report.disk_fmt",
                language: language,
                redacted ? L10n.string("report.redacted_path", language: language) : v.diskMountPath,
                SysPulseFormat.bytes(v.diskFreeBytes),
                SysPulseFormat.bytes(v.diskTotalBytes)
            ))
            if let temp = v.socPeakTempC, let power = v.systemPowerW {
                lines.append(L10n.format("report.thermal_power_fmt", language: language, temp, power))
            }
            lines.append(L10n.format(
                "report.uptime",
                language: language,
                SysPulseFormat.duration(v.uptimeSeconds, language: language)
            ))
        }

        if let bat = battery {
            lines.append(L10n.format(
                "report.battery_fmt",
                language: language,
                bat.chargePercent,
                bat.rawHealthPercent,
                bat.cycleCount,
                bat.isChargingInhibitedSMC ? L10n.string("battery.status.paused", language: language) : L10n.string("battery.status.normal", language: language)
            ))
        }

        if !fans.isEmpty {
            lines.append("\n" + L10n.string("report.section.fans", language: language))
            for fan in fans {
                lines.append(L10n.format(
                    "report.fan_fmt",
                    language: language,
                    fan.localizedName(totalFans: fans.count, language: language),
                    fan.actualRPM,
                    fan.targetRPM,
                    fan.minRPM,
                    fan.maxRPM,
                    fan.mode.localizedLabel(language: language)
                ))
            }
        }

        if redacted {
            let issueCount = startupItems.filter { $0.issue.hasProblem }.count
            let exposedCount = listeningPorts.filter(\.isExposedToNetwork).count
            let unknownBindings = listeningPorts.filter { $0.bindingScope == .unknown }.count
            let unknownStartupStates = startupItems.filter { $0.runtimeState == .unknown || $0.enablement == .unknown }.count
            lines.append(L10n.format(
                "report.redacted_summary_fmt", language: language, issueCount, exposedCount, largeLogs.count
            ))
            if unknownBindings > 0 || unknownStartupStates > 0 {
                lines.append(L10n.format("report.unknown_summary_fmt", language: language, unknownStartupStates, unknownBindings))
            }
            return lines.joined(separator: "\n")
        }

        if !anomalies.isEmpty {
            lines.append("\n" + L10n.string("report.section.anomalies", language: language))
            for a in anomalies {
                lines.append("- [\(a.severity.localizedLabel(language: language))] \(a.title) — \(a.detail)")
            }
        }

        if !topProcesses.isEmpty {
            lines.append("\n" + L10n.string("report.section.processes", language: language))
            for p in topProcesses.sorted(by: { $0.cpuPercent > $1.cpuPercent }).prefix(8) {
                let context = p.contextDetail.map { " [\($0)]" } ?? ""
                lines.append(L10n.format(
                    "report.proc_fmt",
                    language: language,
                    p.name + context,
                    p.pid,
                    p.cpuPercent,
                    SysPulseFormat.bytes(p.rssBytes)
                ))
            }
        }

        let issueItems = startupItems.filter { $0.issue.hasProblem || $0.runtimeState == .unknown || $0.enablement == .unknown }
        if !issueItems.isEmpty {
            lines.append("\n" + L10n.string("report.section.startup", language: language))
            for item in issueItems {
                let runtime = item.runtimeState.localizedLabel(language: language)
                let scope = item.scope.localizedDisplayName(language: language)
                let policy = item.enablement.localizedLabel(language: language)
                let status = [scope, runtime, policy].compactMap { $0 }.joined(separator: " · ")
                lines.append("- \(item.label) [\(status)]: \(item.plistPath)")
            }
        }

        let exposedPorts = listeningPorts.filter { $0.isExposedToNetwork || $0.bindingScope == .unknown }
        if !exposedPorts.isEmpty {
            lines.append("\n" + L10n.string("report.section.ports", language: language))
            for port in exposedPorts {
                let endpoint = SysPulseFormat.endpoint(address: port.address, port: port.port)
                let binding = port.bindingScope.localizedLabel(language: language)
                lines.append("- \(port.displayName(language: language)) (PID \(port.pid)) -> \(endpoint) [\(port.protocolVersion) · \(binding)]")
            }
        }

        if !largeLogs.isEmpty {
            lines.append("\n" + L10n.string("report.section.logs", language: language))
            for log in largeLogs {
                lines.append("- \(SysPulseFormat.bytes(log.sizeBytes)): \(log.path)")
            }
        }

        return lines.joined(separator: "\n")
    }
}
