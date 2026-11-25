import XCTest
@testable import SysPulseCore

final class ParsersAndAuditorsTests: XCTestCase {
    func testRedactedDiagnosticReportOmitsListeningAndLogIdentifiers() {
        let listener = ListeningPort(
            id: "fixture", command: "private-listener", pid: 42, user: "private-user",
            protocolVersion: "IPv4", address: "192.0.2.41", port: 12345,
            isExposedToNetwork: true, isExpectedSystemService: false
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
                XCTAssertTrue(report.contains("Public listeners: 1"))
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
        let brokenXML = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><plist version=\"1.0\"><dict><key>Label</key><string>jetbrains.vmoptions</string><key>ProgramArguments</key><array><string>sh</string><string>-c</string><string>\n"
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
        XCTAssertEqual(p7000?.isExpectedSystemService, true)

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
        XCTAssertTrue(eval.anomalies.first?.detail.contains("局域网") == true)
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

    func testClassifyLaunchdIssueDistinguishesOnDemandSIGKILLFromCrashLoops() {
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

        // On-demand service failing repeatedly with real non-zero exit code (e.g. 1) -> IS a crash loop.
        let repeatedError = LaunchdAuditor.classifyIssue(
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
        XCTAssertEqual(repeatedError, .crashLoop(runs: 6, exitCode: 1))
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
