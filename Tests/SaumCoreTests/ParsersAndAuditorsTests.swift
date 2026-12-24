import XCTest
@testable import SaumCore

final class ParsersAndAuditorsTests: XCTestCase {
    func testScanCacheCandidatesDeduplicatesHardlinksOnly() throws {
        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory
            .appendingPathComponent("saum-hardlink-audit-\(UUID().uuidString)")
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: directory) }

        let original = directory.appendingPathComponent("original.bin")
        let hardlink = directory.appendingPathComponent("hardlink.bin")
        let independent = directory.appendingPathComponent("independent.bin")
        let payload = Data(repeating: 0x5A, count: 64 * 1024)
        try payload.write(to: original)
        try fileManager.linkItem(at: original, to: hardlink)
        try payload.write(to: independent)

        let originalValues = try original.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .linkCountKey])
        XCTAssertGreaterThan(originalValues.linkCount ?? 1, 1, "Fixture must be a real hardlink")
        let independentValues = try independent.resourceValues(forKeys: [.totalFileAllocatedSizeKey])
        let expectedSize = UInt64(try XCTUnwrap(originalValues.totalFileAllocatedSize))
            + UInt64(try XCTUnwrap(independentValues.totalFileAllocatedSize))

        let result = NetworkLogAuditor.scanCacheCandidates(
            [("hardlinks", directory)],
            minSizeBytes: 1
        )

        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.first?.sizeBytes, expectedSize)
    }

    func testRedactedDiagnosticReportOmitsListeningAndLogIdentifiers() {
        let listener = ListeningPort(
            id: "fixture", command: "private-listener", pid: 42, user: "private-user",
            protocolVersion: "IPv4", address: "192.0.2.41", port: 12345,
            isExpectedSystemService: false
        )
        let log = LargeLogEntry(
            path: "/private-user/private-log.log", name: "private-log.log",
            sizeBytes: 100 * 1024 * 1024, modifiedAt: nil
        )
        for redacted in [false, true] {
            let report = SystemActions.buildDiagnosticReport(
                vitals: nil, healthLevel: .warning, anomalies: [], topProcesses: [],
                startupItems: [], listeningPorts: [listener], largeLogs: [log], fans: [],
                language: .en, redacted: redacted
            )
            for field in [listener.command, listener.address, log.path] {
                XCTAssertEqual(report.contains(field), !redacted)
            }
            if redacted {
                XCTAssertTrue(report.contains("Non-loopback listeners: 1"))
                XCTAssertTrue(report.contains("Large logs: 1"))
            }
        }
    }
    func testParseLaunchctlList() {
        let sample = """
        PID\tStatus\tLabel
        817\t0\tai.outlookmanager.local
        -\t0\tcom.adobe.ccxprocess
        -\t1\tcom.bernard.hymt2-translator
        -\t-9\tcom.sogou.SogouTaskManager
        """

        let parsed = LaunchdAuditor.parseLaunchctlList(sample)
        XCTAssertEqual(parsed["ai.outlookmanager.local"], LaunchctlListEntry(pid: 817, exitCode: 0, label: "ai.outlookmanager.local"))
        XCTAssertEqual(parsed["com.adobe.ccxprocess"], LaunchctlListEntry(pid: nil, exitCode: 0, label: "com.adobe.ccxprocess"))
        XCTAssertEqual(parsed["com.bernard.hymt2-translator"], LaunchctlListEntry(pid: nil, exitCode: 1, label: "com.bernard.hymt2-translator"))
        XCTAssertEqual(parsed["com.sogou.SogouTaskManager"], LaunchctlListEntry(pid: nil, exitCode: -9, label: "com.sogou.SogouTaskManager"))
    }

    func testParseLaunchctlPrintSummaryAndDisabled() {
        let printSample = """
        gui/501/com.bernard.hymt2-translator = {
            active count = 0
            state = spawn scheduled
            program = /opt/homebrew/bin/llama-server
            runs = 157
            last exit code = 1
        }
        """
        let summary = LaunchdAuditor.parseLaunchctlPrintSummary(printSample)
        XCTAssertEqual(summary.state, "spawn scheduled")
        XCTAssertEqual(summary.runs, 157)
        XCTAssertEqual(summary.lastExitCode, 1)
        XCTAssertEqual(LaunchdAuditor.parseLaunchctlPrintSummary("last terminating signal = Broken pipe: 13").lastExitCode, -13)
        XCTAssertNil(LaunchdAuditor.parseLaunchctlPrintSummary("last terminating signal = unknown").lastExitCode)
        XCTAssertNil(LaunchdAuditor.parseLaunchctlPrintSummary("last terminating signal = 0").lastExitCode)

        let disabledSample = """
        disabled services = {
            "com.adobe.ccxprocess" => disabled
            "netdisk_service" => disabled
            "com.scu.autoresolve" => enabled
        }
        """
        let disabledMap = LaunchdAuditor.parseDisabledServices(disabledSample)
        XCTAssertEqual(disabledMap["com.adobe.ccxprocess"], true)
        XCTAssertEqual(disabledMap["netdisk_service"], true)
        XCTAssertEqual(disabledMap["com.scu.autoresolve"], false)
    }

    @MainActor
    func testLaunchdAuditUsesDomainIdentityAndKeepsPolicySeparateFromRuntime() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let directories: [(path: String, scope: StartupScope)] = [
            (root.appendingPathComponent("gui").path, .userAgent),
            (root.appendingPathComponent("system").path, .globalDaemon)
        ]
        for (path, scope) in directories {
            let dir = URL(fileURLWithPath: path)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var labels = ["com.example.shared", "com.example.details", "com.example.unloaded"]
            if scope == .globalDaemon { labels.append("com.example.system-only") }
            for label in labels {
                let data = try PropertyListSerialization.data(
                    fromPropertyList: ["Label": label, "Program": "/usr/bin/true"],
                    format: .xml, options: 0
                )
                try data.write(to: dir.appendingPathComponent(label + ".plist"))
            }
        }

        let replies: [[String]: String] = [
            ["print", "gui/501"]: """
                gui/501 = {
                    services = {
                        0      0 \tcom.example.shared
                        0      2 \tcom.example.details
                    }
                }
                """,
            ["print", "system"]: """
                system = {
                    services = {
                        123   (pe) \tcom.example.shared
                        0        1 \tcom.example.details
                        456      - \tcom.example.system-only
                    }
                }
                """,
            ["print-disabled", "gui/501"]: """
                disabled services = {
                }
                """,
            ["print-disabled", "system"]: """
                disabled services = {
                    "com.example.shared" => disabled
                }
                """,
            ["print", "gui/501/com.example.details"]: "state = waiting\nruns = 2",
            ["print", "system/com.example.details"]: "state = spawn scheduled\nruns = 8"
        ]
        for unavailableSource in [nil, ["print", "system"], ["print-disabled", "system"]] as [[String]?] {
            let audit = await LaunchdAuditor.auditSnapshot(userID: 501, directories: directories) { args, timeout, cap in
                if let stdout = replies[args], args != unavailableSource {
                    return CommandResult(exitCode: 0, stdout: stdout, stderr: "", timedOut: false)
                }
                return CommandResult(exitCode: 1, stdout: "", stderr: "", timedOut: true)
            }
            let runtimeUnavailable = unavailableSource == ["print", "system"]
            let policyUnavailable = unavailableSource == ["print-disabled", "system"]
            func item(_ domain: StartupDomain, _ suffix: String) throws -> StartupItem {
                try XCTUnwrap(audit.entries.first {
                    $0.domain == domain && $0.label == "com.example." + suffix
                })
            }
            let sharedGUI = try item(.gui, "shared")
            let sharedSystem = try item(.system, "shared")
            XCTAssertEqual(sharedGUI.runtimeState, .loaded)
            XCTAssertEqual(sharedGUI.enablement, .enabled)
            XCTAssertEqual(sharedSystem.runtimeState, runtimeUnavailable ? .unknown : .running)
            XCTAssertEqual(sharedSystem.enablement, policyUnavailable ? .unknown : .disabled)
            XCTAssertEqual(sharedSystem.pid, runtimeUnavailable ? nil : 123)
            XCTAssertEqual(try item(.system, "system-only").runtimeState, runtimeUnavailable ? .unknown : .running)
            XCTAssertEqual(try item(.system, "unloaded").runtimeState, runtimeUnavailable ? .unknown : .notLoaded)
            XCTAssertEqual(try item(.gui, "unloaded").runtimeState, .notLoaded)
            XCTAssertEqual(try item(.gui, "details").issue, .nonZeroExit(code: 2))
            XCTAssertEqual(try item(.system, "details").issue, runtimeUnavailable ? .none : .crashLoop(runs: 8, exitCode: 1))
            XCTAssertEqual(audit.isComplete, unavailableSource == nil)
            if unavailableSource != nil {
                for redacted in [false, true] {
                    let report = SystemActions.buildDiagnosticReport(
                        vitals: nil, healthLevel: .warning, anomalies: [], topProcesses: [],
                        startupItems: audit.entries, listeningPorts: [], largeLogs: [], fans: [],
                        language: .en, redacted: redacted
                    )
                    let state = runtimeUnavailable ? "Runtime unknown · Disabled" : "Running · Enablement unknown"
                    XCTAssertTrue(report.contains(redacted ? "Unknown startup states: 4" : "System Daemon · " + state))
                    XCTAssertEqual(report.contains(sharedSystem.label), !redacted)
                }
            }
        }
    }

    func testLaunchdRejectsUnrecognizedDomainInventory() {
        XCTAssertNil(LaunchdAuditor.parseDomainServices("gui/501 = {\n services = {\n }\n}", target: "system"))
        XCTAssertNil(LaunchdAuditor.parseDomainServices("system = {\n services = {\n 0 - example", target: "system"))
        XCTAssertNil(LaunchdAuditor.parseDomainServices("system = {\n services = {\n bogus - example\n }\n}", target: "system"))
        XCTAssertNil(LaunchdAuditor.parseDomainServices("system = {\n services = {\n 0 - example\n 1 - example\n }\n}", target: "system"))
        XCTAssertEqual(LaunchdAuditor.parseDomainServices("system = {\n services = {\n }\n}", target: "system"), [:])
    }

    func testParsePlistVariants() throws {
        // 1. Valid plist with existing binary
        let validXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
            <key>Label</key><string>ai.outlookmanager.local</string>
            <key>ProgramArguments</key><array><string>/usr/bin/python3</string><string>/app/server.py</string></array>
            <key>KeepAlive</key><true/>
            <key>RunAtLoad</key><true/>
        </dict></plist>
        """
        let validParsed = LaunchdAuditor.parsePlistData(
            Data(validXML.utf8),
            path: "/Users/test/Library/LaunchAgents/ai.outlookmanager.local.plist",
            scope: .userAgent,
            fileExists: { $0 == "/usr/bin/python3" }
        )
        XCTAssertEqual(
            validParsed,
            .valid(
                label: "ai.outlookmanager.local",
                executablePath: "/usr/bin/python3",
                executableExists: true,
                keepAlive: true,
                runAtLoad: true,
                plistDisabled: false
            )
        )

        // 2. Empty `{}` keystone placeholder plist
        let emptyXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict/></plist>
        """
        let emptyParsed = LaunchdAuditor.parsePlistData(
            Data(emptyXML.utf8),
            path: "/Users/test/Library/LaunchAgents/com.google.keystone.agent.plist",
            scope: .userAgent,
            fileExists: { _ in false }
        )
        XCTAssertEqual(emptyParsed, .emptyPlaceholder(label: "com.google.keystone.agent"))

        // 3. Truncated corrupt XML (like jetbrains.vmoptions.plist)
        let brokenXML = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><plist version=\"1.0\"><dict><key>Label</key>" +
            "<string>jetbrains.vmoptions</string><key>ProgramArguments</key><array><string>sh</string><string>-c</string><string>\n"
        let brokenParsed = LaunchdAuditor.parsePlistData(
            Data(brokenXML.utf8),
            path: "/Users/test/Library/LaunchAgents/jetbrains.vmoptions.plist",
            scope: .userAgent,
            fileExists: { _ in true }
        )
        if case .broken(let label, _) = brokenParsed {
            XCTAssertEqual(label, "jetbrains.vmoptions")
        } else {
            XCTFail("Expected broken plist result, got \(brokenParsed)")
        }

        // 4. Valid plist with missing binary / wrapped script
        let missingXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict>
            <key>Label</key><string>com.bernard.hymt2-translator</string>
            <key>ProgramArguments</key><array><string>/opt/homebrew/bin/llama-server</string></array>
            <key>KeepAlive</key><true/>
        </dict></plist>
        """
        let missingParsed = LaunchdAuditor.parsePlistData(
            Data(missingXML.utf8),
            path: "/Users/test/Library/LaunchAgents/com.bernard.hymt2-translator.plist",
            scope: .userAgent,
            fileExists: { _ in false }
        )
        XCTAssertEqual(
            missingParsed,
            .valid(
                label: "com.bernard.hymt2-translator",
                executablePath: "/opt/homebrew/bin/llama-server",
                executableExists: false,
                keepAlive: true,
                runAtLoad: false,
                plistDisabled: false
            )
        )
    }

    func testParseLsofListening() {
        let lsofSample = """
        COMMAND     PID    USER   FD   TYPE             DEVICE SIZE/OFF NODE NAME
        ControlCe   634 bernard   10u  IPv4 0x46dd4c3c67e62393      0t0  TCP *:7000 (LISTEN)
        Python      812 bernard    3u  IPv4  0x3cb45e3561f9bf0      0t0  TCP *:5001 (LISTEN)
        Python      817 bernard    3u  IPv4 0xf71a46ab411b1b73      0t0  TCP 127.0.0.1:8000 (LISTEN)
        My\\x20App   900 bernard    5u  IPv6 0x3f81007a6b500e6d      0t0  TCP [::1]:8080 (LISTEN)
        Atoll       854 bernard   18u  IPv6 0x3f81007a6b500e6d      0t0  TCP *:9020 (LISTEN)
        """

        let ports = NetworkLogAuditor.parseLsofListening(lsofSample)
        XCTAssertEqual(ports.count, 5)

        let p5001 = ports.first { $0.port == 5001 }
        XCTAssertEqual(p5001?.address, "*")
        XCTAssertEqual(p5001?.isExposedToNetwork, true)
        XCTAssertEqual(p5001?.isExpectedSystemService, false)

        let p7000 = ports.first { $0.port == 7000 }
        XCTAssertEqual(p7000?.isExposedToNetwork, true)
        XCTAssertEqual(p7000?.isExpectedSystemService, false)

        let p8000 = ports.first { $0.port == 8000 }
        XCTAssertEqual(p8000?.address, "127.0.0.1")
        XCTAssertEqual(p8000?.isExposedToNetwork, false)

        let p8080 = ports.first { $0.port == 8080 }
        XCTAssertEqual(p8080?.command, "My App")
        XCTAssertEqual(p8080?.protocolVersion, "IPv6")
        XCTAssertEqual(p8080?.isExposedToNetwork, false)

        let p9020 = ports.first { $0.port == 9020 }
        XCTAssertEqual(p9020?.protocolVersion, "IPv6")
        XCTAssertEqual(p9020?.isExposedToNetwork, true)
    }

    func testListenerBindingScopesAgreeAcrossWarningsAndReports() {
        let cases: [(String, TCPListenerBindingScope)] = [
            ("127.0.0.1", .loopback), ("127.23.10.8", .loopback), ("[::1]", .loopback),
            ("*", .wildcard), ("0.0.0.0", .wildcard), ("[::]", .wildcard),
            ("192.0.2.10", .interface), ("[2001:db8::10]", .interface), ("[fe80::21%en0]", .interface),
            ("[::ffff:127.0.0.1]", .loopback), ("[::ffff:c000:20a]", .interface),
            ("[::ffff:0.0.0.0]", .wildcard), ("unavailable", .unknown), ("[fe80::1%]", .unknown)
        ]
        let rows = cases.enumerated().map { index, entry in
            let proto = entry.0.hasPrefix("[") ? "IPv6" : "IPv4"
            return "Demo 4321 demo 8u \(proto) 0x1 0t0 TCP \(entry.0):\(8_000 + index) (LISTEN)"
        }
        let listeners = NetworkLogAuditor.parseLsofListening(rows.joined(separator: "\n"))
        let alerts = AnomalyEngine.evaluateAuditAnomalies(startupItems: [], listeningPorts: listeners, largeLogs: [], language: .en)
        let report = SystemActions.buildDiagnosticReport(
            vitals: nil, healthLevel: .warning, anomalies: [], topProcesses: [],
            startupItems: [], listeningPorts: listeners, largeLogs: [], fans: [],
            language: .en, redacted: false
        )
        XCTAssertEqual(listeners.count, cases.count)
        for (index, (address, scope)) in cases.enumerated() {
            let port = 8_000 + index
            let listener = listeners.first { $0.port == port }
            let alert = alerts.first { $0.id == listener.map { "port-" + $0.id } }
            let endpoint = "\(address):\(port)"
            XCTAssertEqual(listener?.bindingScope, scope, endpoint)
            XCTAssertEqual(listener?.needsNetworkWarning, scope.includesNonLoopback, endpoint)
            XCTAssertEqual(alert != nil, scope.includesNonLoopback, endpoint)
            XCTAssertEqual(report.contains(endpoint), scope != .loopback, endpoint)
            if let alert {
                XCTAssertTrue(alert.detail.contains(scope.localizedLabel(language: .en)))
                XCTAssertTrue(alert.advice.contains("routing and firewall"))
            }
        }
    }

    func testExpectedSystemListenerRequiresVerifiedSourceEvenWithMatchingNames() {
        let sample = """
        ControlCe 100 demo 8u IPv4 0x1 0t0 TCP *:8000 (LISTEN)
        ControlCe 200 demo 8u IPv4 0x1 0t0 TCP *:8001 (LISTEN)
        ControlCe 300 demo 8u IPv4 0x1 0t0 TCP *:8002 (LISTEN)
        ControlCe 400 demo 8u IPv4 0x1 0t0 TCP *:8003 (LISTEN)
        demo 500 demo 8u IPv4 0x1 0t0 TCP *:8004 (LISTEN)
        """
        let applePath = "/System/Library/CoreServices/ControlCenter.app/Contents/MacOS/ControlCenter"
        let copy = "/Users/demo/ControlCenter.app/Contents/MacOS/ControlCenter"
        let observed: [Int32: (String, String?)] = [
            100: (applePath, applePath),
            200: (applePath, nil),
            300: (copy, copy),
            500: (applePath, applePath)
        ]
        let listeners = NetworkLogAuditor.parseLsofListening(sample, resolvePIDName: { _ in "ControlCenter" }) { pid in
            guard let (path, verifiedApplePath) = observed[pid] else { return false }
            return NetworkLogAuditor.isExpectedSystemExecutable(runningPath: path, verifiedApplePath: verifiedApplePath)
        }
        XCTAssertFalse(NetworkLogAuditor.isExpectedSystemExecutable(runningPath: applePath, verifiedApplePath: "/usr/libexec/rapportd"))
        XCTAssertEqual(listeners.filter(\.isExpectedSystemService).map(\.pid), [100, 500])
        XCTAssertEqual(listeners.filter(\.needsNetworkWarning).map(\.pid), [200, 300, 400])
        let alerts = AnomalyEngine.evaluateAuditAnomalies(startupItems: [], listeningPorts: listeners, largeLogs: [])
        XCTAssertEqual(alerts.count, 3)
    }

    func testParseLsofDecodesUTF8EscapesAndFallsBackCleanlyOnMojibake() {
        let sample = """
        COMMAND     PID    USER   FD   TYPE             DEVICE SIZE/OFF NODE NAME
        \\xe5\\x93\\x94\\xe5\\x93\\xa9  6182 bernard   22u  IPv4 0x46dd4c3c67e62393      0t0  TCP *:63339 (LISTEN)
        \\x93\\x94       6183 bernard   23u  IPv4 0x46dd4c3c67e62394      0t0  TCP *:63340 (LISTEN)
        \\xe5\\x93       6184 bernard   24u  IPv4 0x46dd4c3c67e62395      0t0  TCP *:63341 (LISTEN)
        """

        // Without Darwin PID resolver: valid UTF-8 decodes, truncated/garbled bytes fall back to "进程 <PID>"
        let fallbackPorts = NetworkLogAuditor.parseLsofListening(sample)
        XCTAssertEqual(fallbackPorts.count, 3)

        let p63339 = fallbackPorts.first { $0.port == 63339 }
        XCTAssertEqual(p63339?.hasReliableName, true)
        XCTAssertEqual(p63339?.displayName(language: .zhHans), "哔哩")

        let p63340 = fallbackPorts.first { $0.port == 63340 }
        XCTAssertEqual(p63340?.hasReliableName, false)
        XCTAssertEqual(p63340?.rawCommand, "\\x93\\x94")
        XCTAssertEqual(p63340?.displayName(language: .zhHans), "进程 6183")
        XCTAssertEqual(p63340?.displayName(language: .en), "Process 6183")
        XCTAssertEqual(p63340?.muteIdentifier, "pid-6183")

        let p63341 = fallbackPorts.first { $0.port == 63341 }
        XCTAssertEqual(p63341?.hasReliableName, false)
        XCTAssertEqual(p63341?.displayName(language: .zhHans), "进程 6184")

        // With Darwin PID resolver: resolves canonical .app bundle name ("哔哩哔哩") even when lsof truncated bytes!
        let resolvedPorts = NetworkLogAuditor.parseLsofListening(sample) { pid in
            pid == 6183 ? "哔哩哔哩" : nil
        }
        let resolvedBili = resolvedPorts.first { $0.pid == 6183 }
        XCTAssertEqual(resolvedBili?.hasReliableName, true)
        XCTAssertEqual(resolvedBili?.displayName(language: .zhHans), "哔哩哔哩")
        XCTAssertEqual(resolvedBili?.muteIdentifier, "哔哩哔哩")

        // Anomaly title uses resolved human-readable app name and plain-language warning detail
        let eval = AnomalyEngine.evaluate(
            vitals: nil,
            processes: [],
            startupItems: [],
            listeningPorts: [resolvedBili!],
            largeLogs: [],
            language: .zhHans
        )
        XCTAssertEqual(eval.anomalies.first?.title, "哔哩哔哩 正在监听端口 63339".replacingOccurrences(of: "63339", with: "63340"))
        XCTAssertTrue(eval.anomalies.first?.detail.contains("所有接口") == true)
    }

    func testParsePSOutput() {
        let psSample = """
          415     1     0  46.0 326400 26:29 /System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer
         5659  5657   501  99.6  35552 14:10 /opt/homebrew/Cellar/node/23.11.0/bin/node
        """

        let entries = ProcessMonitor.parsePSOutput(psSample, currentUID: 501, sustainedByPID: [5659: 900])
        XCTAssertEqual(entries.count, 2)

        XCTAssertEqual(entries[0].pid, 415)
        XCTAssertEqual(entries[0].isOwnedByCurrentUser, false)
        XCTAssertEqual(entries[0].name, "WindowServer")
        XCTAssertEqual(entries[0].rssBytes, 326400 * 1024)

        XCTAssertEqual(entries[1].pid, 5659)
        XCTAssertEqual(entries[1].isOwnedByCurrentUser, true)
        XCTAssertEqual(entries[1].cpuPercent, 99.6, accuracy: 0.01)
        XCTAssertEqual(entries[1].sustainedHighCPUSeconds, 900)
    }

    func testClassifyLaunchdIssueDistinguishesOnDemandExitsFromRespawningServices() {
        // On-demand MachService (like com.sogou.SogouTaskManager): KeepAlive=false, not running,
        // accumulated 15 runs over uptime, last signal SIGKILL (-9) -> NOT a crash loop or alert problem.
        let onDemandSigkill = LaunchdAuditor.classifyIssue(
            brokenReason: nil,
            isEmptyPlaceholder: false,
            isDisabled: false,
            executablePath: "/Library/Input Methods/SogouInput.app/Contents/SogouTaskManager.app/Contents/MacOS/SogouTaskManager",
            executableExists: true,
            keepAlive: false,
            isRunning: false,
            runs: 15,
            exitCode: -9,
            state: "not running"
        )
        XCTAssertEqual(onDemandSigkill, .nonZeroExit(code: -9))
        XCTAssertFalse(onDemandSigkill.hasProblem)
        XCTAssertEqual(onDemandSigkill.severity, .healthy)

        // Genuine KeepAlive daemon killed repeatedly -> IS a crash loop.
        let keepAliveLoop = LaunchdAuditor.classifyIssue(
            brokenReason: nil,
            isEmptyPlaceholder: false,
            isDisabled: false,
            executablePath: "/usr/local/bin/daemon",
            executableExists: true,
            keepAlive: true,
            isRunning: false,
            runs: 8,
            exitCode: -9,
            state: "not running"
        )
        XCTAssertEqual(keepAliveLoop, .crashLoop(runs: 8, exitCode: -9))
        XCTAssertTrue(keepAliveLoop.hasProblem)
        XCTAssertEqual(keepAliveLoop.severity, .critical)

        // Actively scheduled respawn loop (`state == "spawn scheduled"`) -> IS a crash loop even with -9.
        let scheduledLoop = LaunchdAuditor.classifyIssue(
            brokenReason: nil,
            isEmptyPlaceholder: false,
            isDisabled: false,
            executablePath: "/usr/local/bin/helper",
            executableExists: true,
            keepAlive: false,
            isRunning: false,
            runs: 4,
            exitCode: -9,
            state: "spawn scheduled"
        )
        XCTAssertEqual(scheduledLoop, .crashLoop(runs: 4, exitCode: -9))

        // The launch count includes successful activations. Only the latest exit status is known.
        let onDemandError = LaunchdAuditor.classifyIssue(
            brokenReason: nil,
            isEmptyPlaceholder: false,
            isDisabled: false,
            executablePath: "/usr/local/bin/helper",
            executableExists: true,
            keepAlive: false,
            isRunning: false,
            runs: 6,
            exitCode: 1,
            state: "not running"
        )
        XCTAssertEqual(onDemandError, .nonZeroExit(code: 1))
        XCTAssertEqual(onDemandError.severity, .warning)
    }

    func testLaunchdLifetimeRunsAreNotAFailureCount() {
        func classify(_ code: Int?, state: String = "not running", running: Bool = false, missing: Bool = false) -> StartupIssue {
            LaunchdAuditor.classifyIssue(
                brokenReason: nil, isEmptyPlaceholder: false, isDisabled: false,
                executablePath: "/bin/example", executableExists: !missing,
                keepAlive: false, isRunning: running, runs: 488, exitCode: code, state: state
            )
        }
        XCTAssertEqual(classify(-13), .nonZeroExit(code: -13))
        XCTAssertEqual(classify(-13).severity, .warning)
        XCTAssertEqual(classify(-13, state: "spawn scheduled"), .crashLoop(runs: 488, exitCode: -13))
        XCTAssertEqual(classify(-13, state: "running"), .none)
        XCTAssertEqual(classify(-13, running: true), .none)
        XCTAssertEqual(classify(0), .none)
        XCTAssertEqual(classify(0, state: "spawn scheduled"), .none)
        XCTAssertEqual(classify(nil, state: "spawn scheduled"), .none)
        XCTAssertEqual(classify(nil, missing: true), .missingExecutable(path: "/bin/example"))
        XCTAssertEqual(StartupIssue.exitDescription(-15, language: .zhHans), "信号 15")
        XCTAssertEqual(StartupIssue.exitDescription(78, language: .en), "Exit 78")
    }

    func testConditionalKeepAliveDoesNotRequireConstantActivity() throws {
        let data = try PropertyListSerialization.data(
            fromPropertyList: ["Label": "com.example.conditional", "Program": "/usr/bin/true", "KeepAlive": ["SuccessfulExit": true]],
            format: .xml, options: 0
        )
        let parsed = LaunchdAuditor.parsePlistData(data, path: "agent.plist", scope: .userAgent, fileExists: { _ in true })
        guard case .valid(_, _, _, let unconditional, _, _) = parsed else { return XCTFail("Expected valid plist") }
        XCTAssertFalse(unconditional)
    }

    @MainActor
    func testSocketActivatedHelperExitAndRecovery() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let label = SMCHelperProtocol.helperLabel
        let plist = try PropertyListSerialization.data(
            fromPropertyList: ["Label": label, "Program": "/usr/bin/true", "Sockets": ["Listeners": ["SockType": "stream"]]],
            format: .xml, options: 0
        )
        try plist.write(to: root.appendingPathComponent(label + ".plist"))
        for recovered in [false, true] {
            let detail = recovered ? "runs = 489\nlast exit code = 0" : "runs = 488\nlast terminating signal = Broken pipe: 13"
            let replies: [[String]: String] = [
                ["print", "gui/501"]: "gui/501 = {\n services = {\n }\n}",
                ["print", "system"]: "system = {\n services = {\n  0 \(recovered ? -13 : 1) \(label)\n }\n}",
                ["print-disabled", "gui/501"]: "disabled services = {\n}",
                ["print-disabled", "system"]: "disabled services = {\n}",
                ["print", "system/\(label)"]: "state = not running\n\(detail)"
            ]
            let audit = await LaunchdAuditor.auditSnapshot(userID: 501, directories: [(root.path, .globalDaemon)]) { args, _, _ in
                CommandResult(exitCode: 0, stdout: replies[args] ?? "", stderr: "", timedOut: false)
            }
            XCTAssertTrue(audit.isComplete)
            let item = try XCTUnwrap(audit.entries.first)
            XCTAssertTrue(item.isSMCHelper)
            XCTAssertEqual(item.hasSMCHelperExitIssue, !recovered)
            XCTAssertFalse(item.canToggleInUserDomain)
            XCTAssertEqual(item.runs, recovered ? 489 : 488)
            XCTAssertEqual(item.lastExitCode, recovered ? 0 : -13)
            XCTAssertEqual(item.issue, recovered ? .none : .nonZeroExit(code: -13))
            for language in [AppLanguage.zhHans, .en] {
                let alerts = AnomalyEngine.evaluateAuditAnomalies(startupItems: [item], listeningPorts: [], largeLogs: [], language: language)
                if recovered {
                    XCTAssertTrue(alerts.isEmpty)
                } else {
                    let alert = try XCTUnwrap(alerts.first)
                    let identity = try XCTUnwrap(StartupItem.resolvedDisplayIdentities(for: [item], language: language)[item.id])
                    XCTAssertEqual(identity.identifier, label)
                    XCTAssertEqual(identity.title, language == .en ? "Saum SMC Helper" : "Saum SMC 助手")
                    XCTAssertTrue(alert.title.contains(identity.title))
                    XCTAssertEqual(alert.severity, .warning)
                    XCTAssertTrue(alert.detail.contains("SIGPIPE"))
                    XCTAssertFalse(alert.detail.contains("488"))
                    XCTAssertFalse(alert.advice.lowercased().contains("disable"))
                    XCTAssertFalse(alert.advice.contains("禁用"))
                }
            }
        }
    }

    func testStartupDisplayIdentityDisambiguatesDuplicateAppNamesOnlyWhenNeeded() {
        let items = [
            StartupItem(
                id: "awesun-agent",
                label: "com.oray.sunlogin.desktopagent",
                scope: .globalAgent,
                plistPath: "/Library/LaunchAgents/com.oray.sunlogin.desktopagent.plist",
                executablePath: "/Applications/AweSun.app/Contents/MacOS/AweSun",
                isLoaded: true,
                isRunning: true,
                pid: 100,
                isDisabled: false,
                lastExitCode: 0,
                runs: 1,
                keepAlive: true,
                runAtLoad: true,
                issue: .none,
                isThirdParty: true
            ),
            StartupItem(
                id: "awesun-service",
                label: "com.oray.sunlogin.service",
                scope: .globalDaemon,
                plistPath: "/Library/LaunchDaemons/com.oray.sunlogin.service.plist",
                executablePath: "/Applications/AweSun.app/Contents/Helpers/SunloginService",
                isLoaded: true,
                isRunning: true,
                pid: 101,
                isDisabled: false,
                lastExitCode: 0,
                runs: 1,
                keepAlive: true,
                runAtLoad: true,
                issue: .none,
                isThirdParty: true
            ),
            StartupItem(
                id: "single-app",
                label: "com.openai.codex.agent",
                scope: .userAgent,
                plistPath: "~/Library/LaunchAgents/com.openai.codex.agent.plist",
                executablePath: "/Applications/Codex.app/Contents/MacOS/Codex",
                isLoaded: false,
                isRunning: false,
                pid: nil,
                isDisabled: false,
                lastExitCode: 0,
                runs: 1,
                keepAlive: false,
                runAtLoad: true,
                issue: .none,
                isThirdParty: true
            ),
            StartupItem(
                id: "same-label-user",
                label: "com.vendor.same",
                scope: .userAgent,
                plistPath: "~/Library/LaunchAgents/com.vendor.same.plist",
                executablePath: "/Applications/SameApp.app/Contents/MacOS/SameApp",
                isLoaded: true,
                isRunning: false,
                pid: nil,
                isDisabled: false,
                lastExitCode: 0,
                runs: 1,
                keepAlive: false,
                runAtLoad: true,
                issue: .none,
                isThirdParty: true
            ),
            StartupItem(
                id: "same-label-daemon",
                label: "com.vendor.same",
                scope: .globalDaemon,
                plistPath: "/Library/LaunchDaemons/com.vendor.same.plist",
                executablePath: "/Applications/SameApp.app/Contents/MacOS/SameApp",
                isLoaded: true,
                isRunning: false,
                pid: nil,
                isDisabled: false,
                lastExitCode: 0,
                runs: 1,
                keepAlive: false,
                runAtLoad: true,
                issue: .none,
                isThirdParty: true
            )
        ]

        let resolved = StartupItem.resolvedDisplayIdentities(for: items)
        XCTAssertEqual(resolved["awesun-agent"]?.title, "AweSun")
        XCTAssertEqual(resolved["awesun-agent"]?.disambiguator, "desktopagent")
        XCTAssertEqual(resolved["awesun-service"]?.title, "AweSun")
        XCTAssertEqual(resolved["awesun-service"]?.disambiguator, "service")

        // Single-instance app gets no redundant disambiguator
        XCTAssertEqual(resolved["single-app"]?.title, "Codex")
        XCTAssertNil(resolved["single-app"]?.disambiguator)

        // Identical labels across different scopes rely on scope text rather than repeating the label
        XCTAssertEqual(resolved["same-label-user"]?.title, "SameApp")
        XCTAssertNil(resolved["same-label-user"]?.disambiguator)
        XCTAssertNil(resolved["same-label-daemon"]?.disambiguator)
    }
}
