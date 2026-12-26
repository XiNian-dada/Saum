import AppKit
import Darwin
import Foundation

/// Architecture: exposes bounded user actions for AppKit, process control, launchd, and the privileged SMC helper.
/// Invariants: process actions revalidate PID, UID, and start time immediately before signaling.
/// Troubleshooting: check launchctl domain targets and helper signature or socket state when authorization fails.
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
    public static func trimOwnMemory() {
        URLCache.shared.removeAllCachedResponses()
        malloc_zone_pressure_relief(nil, 0)
    }

    public static func purgeDiskCache(language: AppLanguage = .system) async -> Result<Void, ActionError> {
        guard FileManager.default.isExecutableFile(atPath: "/usr/sbin/purge") else {
            return .failure(.helperNotFound(L10n.string("error.memory.purge_unavailable", language: language)))
        }
        trimOwnMemory()
        return await runPrivilegedShell("/usr/sbin/purge", language: language).map { _ in () }
    }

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
        openURL("x-apple.systempreferences:com.apple.settings.Storage")
    }

    @MainActor
    public static func openScreenRecordingSettings() {
        openURL("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
    }

    @MainActor
    public static func openAccessibilitySettings() {
        openURL("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    @MainActor
    public static func openCalendarPrivacySettings() {
        openURL("x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")
    }

    @MainActor
    public static func openLocationPrivacySettings() {
        openURL("x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices")
    }

    @MainActor
    public static func openFullDiskAccessSettings() {
        openURL("x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
    }

    @MainActor
    public static func openCalendarApp() {
        openApplication(bundleIdentifier: "com.apple.iCal")
    }

    @MainActor
    public static func openURLString(_ raw: String) {
        openURL(raw)
    }

    @MainActor
    private static func openURL(_ raw: String) {
        guard let url = URL(string: raw) else { return }
        NSWorkspace.shared.open(url)
    }

    @MainActor
    private static func openApplication(bundleIdentifier: String) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    public struct ProcessTerminationTarget: Sendable, Equatable, Hashable {
        public let pid: Int32
        public let name: String
        public let isGUIApplication: Bool
        fileprivate let uid: UInt32
        fileprivate let startedAtSeconds: Int
        fileprivate let startedAtMicroseconds: Int32
    }

    public enum ProcessTerminationMethod: Sendable, Equatable {
        case gracefulAppQuit
        case sigterm
        case sigkill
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
        let isGUIApp: Bool = {
            guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
            return app.activationPolicy != .prohibited && app.bundleIdentifier != nil
        }()
        return ProcessTerminationTarget(
            pid: pid,
            name: name,
            isGUIApplication: isGUIApp,
            uid: process.kp_eproc.e_ucred.cr_uid,
            startedAtSeconds: process.kp_proc.p_starttime.tv_sec,
            startedAtMicroseconds: process.kp_proc.p_starttime.tv_usec
        )
    }

    /// Revalidates that the exact same user process instance (PID + UID + start time) is still alive.
    public static func isProcessStillRunning(_ target: ProcessTerminationTarget) -> Bool {
        guard let current = processTerminationTarget(pid: target.pid, name: target.name) else {
            return false
        }
        return current.uid == target.uid
            && current.startedAtSeconds == target.startedAtSeconds
            && current.startedAtMicroseconds == target.startedAtMicroseconds
    }

    /// Revalidate the live process identity immediately before sending SIGTERM.
    public static func terminateUserProcess(
        _ target: ProcessTerminationTarget,
        language: AppLanguage = .system
    ) -> Result<Void, ActionError> {
        guard isProcessStillRunning(target) else {
            return .failure(.processError(L10n.string("error.process.identity_changed", language: language)))
        }
        if kill(target.pid, SIGTERM) == 0 {
            return .success(())
        }
        return .failure(.processError(L10n.format(
            "error.process.kill_failed_fmt", language: language, target.pid, String(cString: strerror(errno))
        )))
    }

    /// Requests a GUI `.app` to quit via `NSRunningApplication.terminate()` (so it can save documents),
    /// falling back to `SIGTERM` for CLI/background processes or when `terminate()` declines.
    public static func requestGracefulTermination(
        _ target: ProcessTerminationTarget,
        language: AppLanguage = .system
    ) -> Result<ProcessTerminationMethod, ActionError> {
        guard isProcessStillRunning(target) else {
            return .failure(.processError(L10n.string("error.process.identity_changed", language: language)))
        }
        if target.isGUIApplication,
           let app = NSRunningApplication(processIdentifier: target.pid),
           app.activationPolicy != .prohibited,
           app.bundleIdentifier != nil,
           app.terminate() {
            return .success(.gracefulAppQuit)
        }
        switch terminateUserProcess(target, language: language) {
        case .success:
            return .success(.sigterm)
        case .failure(let error):
            return .failure(error)
        }
    }

    /// Revalidates live process identity immediately before sending `SIGKILL`.
    public static func forceTerminateUserProcess(
        _ target: ProcessTerminationTarget,
        language: AppLanguage = .system
    ) -> Result<Void, ActionError> {
        guard isProcessStillRunning(target) else {
            return .failure(.processError(L10n.string("error.process.identity_changed", language: language)))
        }
        if kill(target.pid, SIGKILL) == 0 {
            return .success(())
        }
        return .failure(.processError(L10n.format(
            "error.process.sigkill_failed_fmt", language: language, target.pid, String(cString: strerror(errno))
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

    /// Includes incomplete and legacy installations so they can be repaired or removed.
    public static func isSMCHelperInstalled() -> Bool {
        let files = FileManager.default
        return [
            SMCHelperProtocol.helperBinaryPath,
            SMCHelperProtocol.helperPlistPath,
            SMCHelperProtocol.helperSocketPath,
            SMCHelperProtocol.legacySocketPath
        ].contains(where: files.fileExists(atPath:))
    }

    /// Reports the current version only when the daemon accepts this running build.
    public static func checkHelperVersion() -> String? {
        // Allow the same cold start and signature verification time as the post-install ping.
        guard isSMCHelperInstalled(),
              case .success(SMCHelperProtocol.currentProtocolVersion) = SMCHelperClient.send(.ping, timeoutSeconds: 3.0)
        else { return nil }
        return SMCHelperProtocol.currentProtocolVersion
    }

    public static func installSMCHelper(language: AppLanguage = .system) async -> Result<Void, ActionError> {
        let uid = getuid()
        guard uid != 0 else { return .failure(.permissionDenied(L10n.string("error.helper.app_signature", language: language))) }
        switch await runVerifiedHelper(SMCHelperInstallation.install, arguments: [String(uid)], language: language) {
        case .failure(let error):
            return .failure(error)
        case .success:
            return await SMCHelperInstallation.verifyVersion(ping: {
                let first = await SMCHelperClient.sendAsync(.ping, timeoutSeconds: 3.0)
                guard case .failure = first, !Task.isCancelled else { return first }
                try? await Task.sleep(for: .milliseconds(250))
                return await SMCHelperClient.sendAsync(.ping, timeoutSeconds: 3.0)
            }, language: language)
        }
    }

    public static func uninstallSMCHelper(language: AppLanguage = .system) async -> Result<Void, ActionError> {
        let shell = SMCHelperInstallation.shellCommand(SMCHelperInstallation.uninstall, arguments: [])
        return await runPrivilegedShell(shell, language: language).map { _ in () }
    }

    public static func applyFanControl(
        request: FanControlRequest,
        allowInteractiveFallback: Bool = true,
        language: AppLanguage = .system
    ) async -> Result<String, ActionError> {
        let command: SMCHelperProtocol.Command
        switch request {
        case .restoreAuto(let index):
            command = .auto(fanIndex: index)
        case .setTargetRPM(let index, let rpm):
            guard let target = validatedRPM(rpm) else { return invalidFanTargets(language: language) }
            command = .set(fanIndex: index, rpm: target)
        }
        return await executeSMC(command, allowInteractiveFallback: allowInteractiveFallback, language: language)
    }

    public static func applyFanBatch(
        _ targets: [(fanIndex: Int, rpm: Double)],
        allowInteractiveFallback: Bool = true,
        language: AppLanguage = .system
    ) async -> Result<String, ActionError> {
        var pairs: [(fanIndex: Int, rpm: Int)] = []
        for target in targets {
            guard let rpm = validatedRPM(target.rpm) else { return invalidFanTargets(language: language) }
            pairs.append((target.fanIndex, rpm))
        }
        return await executeSMC(.batch(pairs), allowInteractiveFallback: allowInteractiveFallback, language: language)
    }

    public static func applyBatteryChargeAllowed(
        _ allowed: Bool,
        allowInteractiveFallback: Bool = true,
        language: AppLanguage = .system
    ) async -> Result<String, ActionError> {
        await executeSMC(.charge(allowed: allowed), allowInteractiveFallback: allowInteractiveFallback, language: language)
    }

    public static var dischargeEnableFailedMarker: String {
        DischargeControlTransaction.enableFailedMarker
    }

    public static var dischargeRollbackFailedMarker: String {
        DischargeControlTransaction.rollbackFailedMarker
    }

    public static func applyBatteryDischarge(
        _ enabled: Bool,
        allowInteractiveFallback: Bool = true,
        language: AppLanguage = .system
    ) async -> Result<String, ActionError> {
        await executeSMC(.discharge(enabled: enabled), allowInteractiveFallback: allowInteractiveFallback, language: language)
    }

    public enum HardwareRestoreStepResult: Sendable, Equatable {
        case notRequested
        case skipped(String)
        case success
        case failure(String)

        public var attempted: Bool {
            switch self {
            case .success, .failure: true
            case .notRequested, .skipped: false
            }
        }

        public var succeeded: Bool {
            self == .success || self == .notRequested
        }

        public var errorDescription: String? {
            switch self {
            case .failure(let reason), .skipped(let reason): reason
            case .notRequested, .success: nil
            }
        }
    }

    public struct TransientHardwareRestoreResult: Sendable, Equatable {
        public let fan: HardwareRestoreStepResult
        public let discharge: HardwareRestoreStepResult
        public let charging: HardwareRestoreStepResult

        public init(
            fan: HardwareRestoreStepResult,
            discharge: HardwareRestoreStepResult,
            charging: HardwareRestoreStepResult
        ) {
            self.fan = fan
            self.discharge = discharge
            self.charging = charging
        }

        public var allRequestedSucceeded: Bool {
            fan.succeeded && discharge.succeeded && charging.succeeded
        }
    }

    /// Explicitly stopping discharge applies the limit immediately, without the normal cycling deadband.
    public static func chargingAllowedAfterDischarge(
        chargePercent: Int?, limitEnabled: Bool, limitPercent: Int, topUp: Bool
    ) -> Bool {
        if topUp || !limitEnabled { return true }
        guard let chargePercent else { return false }
        return chargePercent < min(100, max(20, limitPercent))
    }

    /// Each helper command has its own deadline, so even a battery timeout leaves a fan recovery budget.
    public static func restoreTransientHardwareOverridesSync(
        disableDischarge: Bool,
        restoreFansAuto: Bool,
        restoreChargingAllowed: Bool? = nil,
        timeoutSeconds: Double = 0.75,
        language: AppLanguage = .system,
        batteryBlockReason: String? = nil
    ) -> TransientHardwareRestoreResult {
        let helperReady = isSMCHelperInstalled()
            && FileManager.default.fileExists(atPath: SMCHelperProtocol.helperSocketPath)
        return performTransientHardwareRestore(
            disableDischarge: disableDischarge, restoreFansAuto: restoreFansAuto, restoreChargingAllowed: restoreChargingAllowed
        ) { command in
            if let batteryBlockReason, command != .auto(fanIndex: nil) { return .skipped(batteryBlockReason) }
            guard helperReady else { return .skipped(L10n.string("error.helper.service_required", language: language)) }
            switch SMCHelperClient.send(command, timeoutSeconds: timeoutSeconds) {
            case .success: return .success
            case .failure(let error): return .failure(localizeHelperError(error, language: language).localizedDescription)
            }
        }
    }

    package static func performTransientHardwareRestore(
        disableDischarge: Bool,
        restoreFansAuto: Bool,
        restoreChargingAllowed: Bool?,
        run: (SMCHelperProtocol.Command) -> HardwareRestoreStepResult
    ) -> TransientHardwareRestoreResult {
        let discharge: HardwareRestoreStepResult = disableDischarge ? run(.discharge(enabled: false)) : .notRequested
        let charging: HardwareRestoreStepResult
        if let restoreChargingAllowed {
            if let reason = discharge.errorDescription {
                charging = .skipped(reason)
            } else {
                charging = run(.charge(allowed: restoreChargingAllowed))
            }
        } else {
            charging = .notRequested
        }
        let fan: HardwareRestoreStepResult = restoreFansAuto ? run(.auto(fanIndex: nil)) : .notRequested
        return TransientHardwareRestoreResult(fan: fan, discharge: discharge, charging: charging)
    }

    private static func validatedRPM(_ rpm: Double) -> Int? {
        Int(exactly: rpm.rounded()).flatMap { (1...30_000).contains($0) ? $0 : nil }
    }

    private static func invalidFanTargets(language: AppLanguage) -> Result<String, ActionError> {
        .failure(.executionFailed(L10n.string("error.helper.fan_targets", language: language)))
    }

    private static func executeSMC(
        _ command: SMCHelperProtocol.Command,
        allowInteractiveFallback: Bool,
        language: AppLanguage
    ) async -> Result<String, ActionError> {
        let wireCommand = SMCHelperProtocol.serialize(command)
        guard SMCHelperProtocol.parse(wireCommand) == command else { return invalidFanTargets(language: language) }
        if isSMCHelperInstalled() {
            guard FileManager.default.fileExists(atPath: SMCHelperProtocol.helperSocketPath) else {
                return .failure(.permissionDenied(L10n.string("error.helper.upgrade_required", language: language)))
            }
            let reply = await SMCHelperClient.sendAsync(command, timeoutSeconds: 4.0)
            return reply.mapError { localizeHelperError($0, language: language) }
        }
        guard allowInteractiveFallback else {
            return .failure(.helperNotFound(L10n.string("error.helper.service_required", language: language)))
        }
        let arguments = wireCommand.split(separator: " ").map { $0.lowercased() }
        return await runVerifiedHelper(SMCHelperInstallation.invoke, arguments: arguments, language: language)
    }

    private static func runVerifiedHelper(
        _ script: String,
        arguments: [String],
        language: AppLanguage
    ) async -> Result<String, ActionError> {
        let bundle = Bundle.main
        guard bundle.bundleURL.pathExtension == "app",
              FileManager.default.isExecutableFile(atPath: bundle.bundleURL.appendingPathComponent("Contents/MacOS/saum-smc").path)
        else { return .failure(.helperNotFound(L10n.string("error.helper.not_found", language: language))) }
        guard SMCHelperInstallation.hasEnrolledPublisher() else {
            return .failure(.permissionDenied(L10n.string("error.helper.publisher", language: language)))
        }
        guard let codeHash = SMCHelperIdentity.currentAppCodeHash() else {
            return .failure(.permissionDenied(L10n.string("error.helper.app_signature", language: language)))
        }

        let shell = SMCHelperInstallation.shellCommand(script, arguments: [bundle.bundleURL.path, codeHash] + arguments)
        return await runPrivilegedShell(shell, language: language)
    }

    private static func runPrivilegedShell(
        _ shellCommand: String,
        language: AppLanguage
    ) async -> Result<String, ActionError> {
        let script = """
        on run argv
            do shell script (item 1 of argv) with administrator privileges
        end run
        """
        let res = await CommandRunner.run(
            executable: "/usr/bin/osascript",
            arguments: ["-e", script, "--", shellCommand],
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
        if err.contains("(-128)") {
            return .failure(.userCancelled)
        }
        let detail = err.isEmpty ? L10n.format("error.helper.osascript_exit_fmt", language: language, res.exitCode) : err
        return .failure(localizeHelperError(.executionFailed(detail), language: language))
    }

    private static func localizeHelperError(_ error: ActionError, language: AppLanguage) -> ActionError {
        guard case .executionFailed(let message) = error else { return error }
        let markers = [
            ("SAUM_HELPER_PATH", "error.helper.path"),
            ("SAUM_HELPER_PUBLISHER", "error.helper.publisher"),
            ("SAUM_HELPER_SIGNATURE", "error.helper.app_signature"),
            ("SAUM_HELPER_STAGE", "error.helper.stage"),
            ("SAUM_HELPER_STOP", "error.helper.stop"),
            ("SAUM_HELPER_INSTALL", "error.helper.install"),
            ("SAUM_HELPER_START", "error.helper.start")
        ]
        if let match = markers.first(where: { message.contains($0.0) }) {
            return .executionFailed(L10n.string(match.1, language: language))
        }
        if message == "unauthorized" {
            return .permissionDenied(L10n.string("error.helper.upgrade_required", language: language))
        }
        if message == "service busy" {
            return .executionFailed(L10n.string("error.helper.busy", language: language))
        }
        if let marker = message.range(of: "FAN_RECOVERY_UNVERIFIED ") {
            let keys = message[marker.upperBound...].prefix { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == ",") }
            return .executionFailed(L10n.format("error.helper.fan_recovery_fmt", language: language, String(keys)))
        }
        return error
    }

    /// Formats a Markdown snapshot. Redacted mode returns counts before identifying sections.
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
                SaumFormat.bytes(v.memoryUsedBytes),
                SaumFormat.bytes(v.memoryTotalBytes),
                v.memoryPressure.localizedLabel(language: language),
                SaumFormat.bytes(v.swapUsedBytes)
            ))
            lines.append(L10n.format(
                "report.disk_fmt",
                language: language,
                redacted ? L10n.string("report.redacted_path", language: language) : v.diskMountPath,
                SaumFormat.bytes(v.diskFreeBytes),
                SaumFormat.bytes(v.diskTotalBytes)
            ))
            if let temp = v.socPeakTempC, let power = v.systemPowerW {
                lines.append(L10n.format("report.thermal_power_fmt", language: language, temp, power))
            }
            lines.append(L10n.format(
                "report.uptime",
                language: language,
                SaumFormat.duration(v.uptimeSeconds, language: language)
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

        appendReportSection("report.section.fans", items: fans, language: language, to: &lines) { fan in
            L10n.format(
                "report.fan_fmt",
                language: language,
                fan.localizedName(totalFans: fans.count, language: language),
                fan.actualRPM,
                fan.targetRPM,
                fan.minRPM,
                fan.maxRPM,
                fan.mode.localizedLabel(language: language)
            )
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

        appendReportSection("report.section.anomalies", items: anomalies, language: language, to: &lines) { anomaly in
            "- [\(anomaly.severity.localizedLabel(language: language))] \(anomaly.title) — \(anomaly.detail)"
        }

        let processRows = Array(topProcesses.sorted { $0.cpuPercent > $1.cpuPercent }.prefix(8))
        appendReportSection("report.section.processes", items: processRows, language: language, to: &lines) { process in
            let context = process.contextDetail.map { " [\($0)]" } ?? ""
            return L10n.format(
                "report.proc_fmt",
                language: language,
                process.name + context,
                process.pid,
                process.cpuPercent,
                SaumFormat.bytes(process.rssBytes)
            )
        }

        let issueItems = startupItems.filter { $0.issue.hasProblem || $0.runtimeState == .unknown || $0.enablement == .unknown }
        appendReportSection("report.section.startup", items: issueItems, language: language, to: &lines) { item in
            let runtime = item.runtimeState.localizedLabel(language: language)
            let scope = item.scope.localizedDisplayName(language: language)
            let policy = item.enablement.localizedLabel(language: language)
            let status = [scope, runtime, policy].compactMap { $0 }.joined(separator: " · ")
            return "- \(item.label) [\(status)]: \(item.plistPath)"
        }

        let exposedPorts = listeningPorts.filter { $0.isExposedToNetwork || $0.bindingScope == .unknown }
        appendReportSection("report.section.ports", items: exposedPorts, language: language, to: &lines) { port in
            let endpoint = SaumFormat.endpoint(address: port.address, port: port.port)
            let binding = port.bindingScope.localizedLabel(language: language)
            return "- \(port.displayName(language: language)) (PID \(port.pid)) -> \(endpoint) [\(port.protocolVersion) · \(binding)]"
        }

        appendReportSection("report.section.logs", items: largeLogs, language: language, to: &lines) { log in
            "- \(SaumFormat.bytes(log.sizeBytes)): \(log.path)"
        }

        return lines.joined(separator: "\n")
    }

    private static func appendReportSection<Item>(
        _ titleKey: String,
        items: [Item],
        language: AppLanguage,
        to lines: inout [String],
        render: (Item) -> String
    ) {
        guard !items.isEmpty else { return }
        lines.append("\n" + L10n.string(titleKey, language: language))
        for item in items {
            lines.append(render(item))
        }
    }
}
