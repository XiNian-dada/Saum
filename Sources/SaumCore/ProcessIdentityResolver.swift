import Foundation

/// Resolves process identity and protects cached rows against PID reuse using kernel start times.
enum ProcessIdentityResolver {
    static func isSameProcessInstance(
        _ cached: ProcessMonitor.CachedIdentity,
        uid: UInt32,
        startAbstime: UInt64,
        startTimeSec: Int64,
        startTimeUsec: Int32,
        knownPath: String?
    ) -> Bool {
        guard cached.uid == uid else { return false }
        if cached.startAbstime != 0 && startAbstime != 0 && cached.startAbstime != startAbstime {
            return false
        }
        if cached.startTimeSec != 0 && startTimeSec != 0
            && (cached.startTimeSec != startTimeSec || cached.startTimeUsec != startTimeUsec) {
            return false
        }
        if let knownPath, !knownPath.isEmpty, !cached.executablePath.isEmpty, cached.executablePath != knownPath {
            return false
        }
        return true
    }

    /// Extracts display name, executable path, enclosing `.app` bundle group, and runtime/helper context from full `args=`.
    static func extractIdentity(
        fromCommandLine commandLine: String,
        knownExecutablePath: String? = nil
    ) -> (name: String, executablePath: String, appGroupName: String?, contextDetail: String?) {
        let trimmed = commandLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return ("unknown", "", nil, nil)
        }

        let (execPath, argsString) = splitExecutableAndArgs(commandLine: trimmed, knownExecutablePath: knownExecutablePath)
        let name: String
        if execPath.hasPrefix("/") {
            let trimmedSlashes = execPath.drop { _ in false }
            if let slashIdx = trimmedSlashes.lastIndex(of: "/") {
                let after = trimmedSlashes[trimmedSlashes.index(after: slashIdx)...]
                name = after.isEmpty ? execPath : String(after)
            } else {
                name = execPath
            }
        } else {
            name = execPath
        }

        let appGroupName = extractAppGroupName(from: execPath)
        let contextDetail = extractContextDetail(
            name: name,
            execPath: execPath,
            argsString: argsString
        )

        return (name, execPath, appGroupName, contextDetail)
    }

    static func splitExecutableAndArgs(
        commandLine: String,
        knownExecutablePath: String?
    ) -> (executablePath: String, argsString: String) {
        if let known = knownExecutablePath, !known.isEmpty, commandLine.hasPrefix(known) {
            let nextIdx = commandLine.index(commandLine.startIndex, offsetBy: known.count)
            if nextIdx == commandLine.endIndex || commandLine[nextIdx].isWhitespace {
                let rest = String(commandLine[nextIdx...]).trimmingCharacters(in: .whitespaces)
                return (known, rest)
            }
        }

        guard commandLine.hasPrefix("/") else {
            if let wsIdx = commandLine.firstIndex(where: \.isWhitespace) {
                let exec = String(commandLine[..<wsIdx])
                let rest = String(commandLine[wsIdx...]).trimmingCharacters(in: .whitespaces)
                return (exec, rest)
            }
            return (commandLine, "")
        }

        // Check for `.app/` or `.framework/` or `.appex/` paths that commonly contain spaces.
        let bundleMarkers = [
            ".app/Contents/MacOS/", ".app/Contents/Helpers/", ".app/Contents/SharedSupport/",
            ".app/Contents/PlugIns/", ".app/Contents/Resources/", ".appex/Contents/MacOS/",
            ".bundle/Contents/MacOS/"
        ]
        var anchorEnd: String.Index?
        for marker in bundleMarkers {
            if let range = commandLine.range(of: marker, options: .backwards) {
                if anchorEnd == nil || range.upperBound > anchorEnd! {
                    anchorEnd = range.upperBound
                }
            }
        }

        if let afterAnchor = anchorEnd {
            let boundaryTokens = [" --", " -", " /", " Run "]
            var splitIdx = commandLine.endIndex
            for token in boundaryTokens {
                if let range = commandLine.range(of: token, range: afterAnchor..<commandLine.endIndex),
                   range.lowerBound < splitIdx {
                    splitIdx = range.lowerBound
                }
            }
            let exec = String(commandLine[..<splitIdx]).trimmingCharacters(in: .whitespaces)
            let rest = splitIdx < commandLine.endIndex
                ? String(commandLine[splitIdx...]).trimmingCharacters(in: .whitespaces)
                : ""
            return (exec, rest)
        }

        // Fallback: check `" -"` or `" /"` when path has `Application Support`, else split on first whitespace.
        if commandLine.contains("Application Support/") {
            var splitIdx = commandLine.endIndex
            for token in [" --", " -", " /"] {
                if let range = commandLine.range(of: token), range.lowerBound < splitIdx {
                    splitIdx = range.lowerBound
                }
            }
            let exec = String(commandLine[..<splitIdx]).trimmingCharacters(in: .whitespaces)
            let rest = splitIdx < commandLine.endIndex
                ? String(commandLine[splitIdx...]).trimmingCharacters(in: .whitespaces)
                : ""
            return (exec, rest)
        }

        if let wsIdx = commandLine.firstIndex(where: \.isWhitespace) {
            let exec = String(commandLine[..<wsIdx])
            let rest = String(commandLine[wsIdx...]).trimmingCharacters(in: .whitespaces)
            return (exec, rest)
        }
        return (commandLine, "")
    }

    static func extractAppGroupName(from path: String) -> String? {
        guard path.hasPrefix("/") else { return nil }
        for component in path.split(separator: "/") where component.hasSuffix(".app") {
            let raw = String(component.dropLast(4))
            if !raw.isEmpty {
                return raw
            }
        }
        return nil
    }

    static func extractContextDetail(
        name: String,
        execPath: String,
        argsString: String
    ) -> String? {
        // 1. Electron / Chromium / CEF helper roles
        if argsString.contains("--type=renderer") {
            return argsString.contains("--extension-process") ? "Extension Renderer" : "Renderer"
        }
        if argsString.contains("--type=gpu-process") {
            return "GPU Process"
        }
        if let range = argsString.range(of: "--utility-sub-type=") {
            let tail = argsString[range.upperBound...].prefix(while: { !$0.isWhitespace })
            let short = tail.split(separator: ".").last.map(String.init) ?? String(tail)
            if !short.isEmpty {
                return short
            }
        }
        if argsString.contains("ptype=crashpad-handler") {
            return "Crashpad"
        }

        // 2. App extension (.appex)
        for component in execPath.split(separator: "/") where component.hasSuffix(".appex") {
            return String(component.dropLast(6))
        }

        // 3. Generic interpreters & shells
        let lowerName = name.lowercased()
        let isInterpreter = lowerName == "node"
            || lowerName.hasPrefix("python")
            || lowerName == "ruby"
            || lowerName == "perl"
            || lowerName == "java"
            || lowerName == "zsh"
            || lowerName == "bash"
            || lowerName == "sh"

        if isInterpreter && !argsString.isEmpty {
            let tokens = argsString.split(whereSeparator: \.isWhitespace).map(String.init)
            var idx = 0
            let flagsWithValues = Set(["--config", "--host", "--port", "--upstream", "-d", "-f", "--style", "--predicate", "--level", "-r", "--require", "--import"])
            while idx < tokens.count {
                let tok = tokens[idx]
                if tok == "-c", idx + 1 < tokens.count {
                    let snippet = tokens[(idx + 1)...].joined(separator: " ")
                    return String(snippet.prefix(54))
                }
                if tok == "-m", idx + 1 < tokens.count {
                    return "-m \(tokens[idx + 1])"
                }
                if flagsWithValues.contains(tok) {
                    idx += 2
                    continue
                }
                if tok.hasPrefix("-") {
                    idx += 1
                    continue
                }
                return compactTargetToken(tok)
            }
        }

        // 4. Special known tools (gunicorn / uvicorn / llama-server)
        if lowerName == "gunicorn" && !argsString.isEmpty {
            if let lastToken = argsString.split(whereSeparator: \.isWhitespace).last {
                return String(lastToken)
            }
        }

        return nil
    }

    static func compactTargetToken(_ token: String) -> String {
        for marker in ["/Code/", "/scratch/"] {
            if let range = token.range(of: marker) {
                let rel = String(token[range.upperBound...])
                if !rel.isEmpty {
                    return rel
                }
            }
        }
        if token.contains("/") {
            let parts = token.split(separator: "/").map(String.init)
            if parts.count >= 2 {
                return parts.suffix(2).joined(separator: "/")
            }
            return URL(fileURLWithPath: token).lastPathComponent
        }
        return token
    }

    static func enriched(
        _ identity: ProcessMonitor.CachedIdentity,
        startAbstime: UInt64,
        startTimeSec: Int64,
        startTimeUsec: Int32
    ) -> ProcessMonitor.CachedIdentity {
        ProcessMonitor.CachedIdentity(
            uid: identity.uid,
            startAbstime: identity.startAbstime != 0 ? identity.startAbstime : startAbstime,
            startTimeSec: identity.startTimeSec != 0 ? identity.startTimeSec : startTimeSec,
            startTimeUsec: identity.startTimeSec != 0 ? identity.startTimeUsec : startTimeUsec,
            hasFullArgs: identity.hasFullArgs,
            commandLine: identity.commandLine,
            name: identity.name,
            executablePath: identity.executablePath,
            appGroupName: identity.appGroupName,
            contextDetail: identity.contextDetail
        )
    }

    static func makeCachedIdentity(
        uid: UInt32,
        startAbstime: UInt64,
        startTimeSec: Int64,
        startTimeUsec: Int32,
        hasFullArgs: Bool,
        commandLine: String,
        knownExecutablePath: String? = nil,
        fallbackName: String? = nil,
        fallbackExecutablePath: String = ""
    ) -> ProcessMonitor.CachedIdentity {
        let parsed = extractIdentity(fromCommandLine: commandLine, knownExecutablePath: knownExecutablePath)
        return ProcessMonitor.CachedIdentity(
            uid: uid,
            startAbstime: startAbstime,
            startTimeSec: startTimeSec,
            startTimeUsec: startTimeUsec,
            hasFullArgs: hasFullArgs,
            commandLine: commandLine,
            name: parsed.name.isEmpty ? (fallbackName ?? parsed.name) : parsed.name,
            executablePath: parsed.executablePath.isEmpty ? fallbackExecutablePath : parsed.executablePath,
            appGroupName: parsed.appGroupName,
            contextDetail: parsed.contextDetail
        )
    }

    static func lightweightIdentity(
        pid: Int32,
        currentUID: UInt32,
        startAbstime: UInt64,
        path: String,
        reused: Bool,
        cached: ProcessMonitor.CachedIdentity?
    ) -> ProcessMonitor.CachedIdentity {
        if !reused, let cached,
           isSameProcessInstance(
               cached,
               uid: currentUID,
               startAbstime: startAbstime,
               startTimeSec: 0,
               startTimeUsec: 0,
               knownPath: path
           ) {
            guard cached.startAbstime == 0 && startAbstime != 0 else { return cached }
            return enriched(cached, startAbstime: startAbstime, startTimeSec: 0, startTimeUsec: 0)
        }
        return makeCachedIdentity(
            uid: currentUID,
            startAbstime: startAbstime,
            startTimeSec: 0,
            startTimeUsec: 0,
            hasFullArgs: false,
            commandLine: path,
            knownExecutablePath: path
        )
    }

    static func cachedIdentity(from entry: ProcessEntry) -> ProcessMonitor.CachedIdentity {
        ProcessMonitor.CachedIdentity(
            uid: entry.uid,
            startAbstime: 0,
            startTimeSec: 0,
            startTimeUsec: 0,
            hasFullArgs: false,
            commandLine: entry.commandLine,
            name: entry.name,
            executablePath: entry.executablePath,
            appGroupName: entry.appGroupName,
            contextDetail: entry.contextDetail
        )
    }

    static func trimmed(_ identity: ProcessMonitor.CachedIdentity) -> ProcessMonitor.CachedIdentity {
        let minimalCommand = identity.executablePath.isEmpty ? identity.name : identity.executablePath
        guard !minimalCommand.isEmpty, identity.commandLine.utf8.count > minimalCommand.utf8.count else {
            return identity
        }
        return ProcessMonitor.CachedIdentity(
            uid: identity.uid,
            startAbstime: identity.startAbstime,
            startTimeSec: identity.startTimeSec,
            startTimeUsec: identity.startTimeUsec,
            hasFullArgs: false,
            commandLine: minimalCommand,
            name: identity.name,
            executablePath: identity.executablePath,
            appGroupName: identity.appGroupName,
            contextDetail: identity.contextDetail
        )
    }
}

/// Builds one consistent public process row from identity and effective sampled metrics.
enum ProcessEntryBuilder {
    static func make(
        entry: ProcessEntry,
        cpuPercent: Double,
        energyImpact: Double,
        rssBytes: UInt64,
        sustainedHighCPUSeconds: TimeInterval
    ) -> ProcessEntry {
        make(
            pid: entry.pid,
            ppid: entry.ppid,
            uid: entry.uid,
            identity: ProcessIdentityResolver.cachedIdentity(from: entry),
            cpuPercent: cpuPercent,
            energyImpact: energyImpact,
            rssBytes: rssBytes,
            elapsedText: entry.elapsedText,
            isOwnedByCurrentUser: entry.isOwnedByCurrentUser,
            sustainedHighCPUSeconds: sustainedHighCPUSeconds
        )
    }


    static func make(
        pid: Int32,
        ppid: Int32,
        uid: UInt32,
        identity: ProcessMonitor.CachedIdentity,
        cpuPercent: Double,
        energyImpact: Double? = nil,
        rssBytes: UInt64,
        elapsedText: String,
        isOwnedByCurrentUser: Bool,
        sustainedHighCPUSeconds: TimeInterval
    ) -> ProcessEntry {
        ProcessEntry(
            pid: pid,
            ppid: ppid,
            uid: uid,
            cpuPercent: cpuPercent,
            energyImpact: energyImpact,
            rssBytes: rssBytes,
            elapsedText: elapsedText,
            name: identity.name,
            executablePath: identity.executablePath,
            commandLine: identity.commandLine,
            appGroupName: identity.appGroupName,
            contextDetail: identity.contextDetail,
            isOwnedByCurrentUser: isOwnedByCurrentUser,
            sustainedHighCPUSeconds: sustainedHighCPUSeconds
        )
    }
}

extension ProcessMonitor {
    @inline(__always)
    static func isSameProcessInstance(
        _ cached: CachedIdentity,
        uid: UInt32,
        startAbstime: UInt64,
        startTimeSec: Int64,
        startTimeUsec: Int32,
        knownPath: String?
    ) -> Bool {
        ProcessIdentityResolver.isSameProcessInstance(
            cached,
            uid: uid,
            startAbstime: startAbstime,
            startTimeSec: startTimeSec,
            startTimeUsec: startTimeUsec,
            knownPath: knownPath
        )
    }

    /// Parses an executable identity while honoring a known live image path.
    public static func extractIdentity(
        fromCommandLine commandLine: String,
        knownExecutablePath: String? = nil
    ) -> (name: String, executablePath: String, appGroupName: String?, contextDetail: String?) {
        ProcessIdentityResolver.extractIdentity(
            fromCommandLine: commandLine,
            knownExecutablePath: knownExecutablePath
        )
    }

    func resolveLightweightIdentity(
        pid: Int32,
        startAbstime: UInt64,
        path: String,
        reused: Bool
    ) -> CachedIdentity {
        ProcessIdentityResolver.lightweightIdentity(
            pid: pid,
            currentUID: currentUID,
            startAbstime: startAbstime,
            path: path,
            reused: reused,
            cached: cachedIdentityByPID[pid]
        )
    }
}
