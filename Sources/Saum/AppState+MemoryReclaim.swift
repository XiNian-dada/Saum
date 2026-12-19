import AppKit
import Darwin
import Foundation
import SaumCore

/// Architecture: Keeps reclaim selection, prepared quit identities, and outcomes with AppState.
/// Performance: Cache release is deferred until closed-UI idle. The natural 12-second reclaim window remains intact.
/// Troubleshooting: Verify process identity and reclaim outcome before interpreting a missing memory drop.
public struct PreparedMemoryQuitTarget: Identifiable, Sendable, Equatable {
    public var id: Int32 { candidate.pid }
    public let candidate: MemoryReclaimCandidate
    public let terminationTarget: SystemActions.ProcessTerminationTarget
}

public struct MemoryReclaimUIState: Equatable {
    public var isPresented = false
    public var isPurgingFileCache = false
    public var isQuittingBatch = false
    public var excludedFrontmostPID: Int32?
    public var selectedPIDs: Set<Int32> = []
    public var lastOutcome: MemoryReclaimOutcome?
    public var lastErrorMessage: String?

    mutating func resetForPopoverClose() {
        isPresented = false
        excludedFrontmostPID = nil
        selectedPIDs.removeAll()
        lastErrorMessage = nil
    }

    mutating func releaseClosedCaches() {
        resetForPopoverClose()
        lastOutcome = nil
    }
}

extension AppState {
    public func openMemoryReclaim(excludingFrontmostPID: Int32? = nil) {
        let currentPID = getpid()
        let resolvedFrontmost: Int32? = {
            if let excludingFrontmostPID, excludingFrontmostPID != currentPID {
                return excludingFrontmostPID
            }
            if let live = NSWorkspace.shared.frontmostApplication?.processIdentifier, live != currentPID {
                return live
            }
            return memoryReclaim.excludedFrontmostPID
        }()
        showSettings = false
        memoryReclaim.excludedFrontmostPID = resolvedFrontmost
        memoryReclaim.lastErrorMessage = nil
        memoryReclaim.isPresented = true
        scheduleFullProcessRefreshIfStale(delayMs: 0)
        triggerForegroundVitalsRefreshIfNeeded(delayMs: 0)
    }

    public func closeMemoryReclaim() {
        memoryReclaim.isPresented = false
        memoryReclaim.excludedFrontmostPID = nil
        memoryReclaim.selectedPIDs.removeAll()
    }

    public func memoryReclaimCandidates() -> [MemoryReclaimCandidate] {
        var appContextByPID: [Int32: MemoryReclaimAppContext] = [:]
        for app in NSWorkspace.shared.runningApplications {
            appContextByPID[app.processIdentifier] = MemoryReclaimAppContext(
                isRegularApp: app.activationPolicy == .regular,
                bundleIdentifier: app.bundleIdentifier
            )
        }
        let currentPID = getpid()
        let liveFrontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let effectiveFrontmost = (liveFrontmost != nil && liveFrontmost != currentPID)
            ? liveFrontmost
            : memoryReclaim.excludedFrontmostPID
        return MemoryReclaimPlanner.candidates(
            from: processTreeRoots,
            currentPID: currentPID,
            frontmostPID: effectiveFrontmost,
            appContextByPID: appContextByPID
        )
    }

    public func toggleMemoryReclaimSelection(pid: Int32) {
        if memoryReclaim.selectedPIDs.contains(pid) {
            memoryReclaim.selectedPIDs.remove(pid)
        } else {
            memoryReclaim.selectedPIDs.insert(pid)
        }
    }

    public func clearMemoryReclaimSelection() {
        memoryReclaim.selectedPIDs.removeAll()
    }

    /// Seals each selected candidate's live kernel identity `(pid, uid, startTime)` before confirmation
    /// so a PID reused while the confirmation dialog is open can never be terminated by mistake.
    public func prepareMemoryQuitTargets(for candidates: [MemoryReclaimCandidate]) -> [PreparedMemoryQuitTarget] {
        var prepared: [PreparedMemoryQuitTarget] = []
        var seenPIDs: Set<Int32> = []
        var missingCount = 0
        for candidate in candidates {
            guard !seenPIDs.contains(candidate.pid), !terminatingPIDs.contains(candidate.pid) else { continue }
            seenPIDs.insert(candidate.pid)
            if let target = SystemActions.processTerminationTarget(pid: candidate.pid, name: candidate.displayName) {
                prepared.append(PreparedMemoryQuitTarget(candidate: candidate, terminationTarget: target))
            } else {
                missingCount += 1
                memoryReclaim.selectedPIDs.remove(candidate.pid)
            }
        }
        if prepared.isEmpty && missingCount > 0 {
            reportMemoryReclaimError(t("error.process.identity_changed"))
        }
        return prepared
    }

    public func runFileCachePurge() {
        guard !memoryReclaim.isPurgingFileCache, !memoryReclaim.isQuittingBatch else { return }
        let before = VitalsSampler.sampleMemorySnapshot()
        memoryReclaim.isPurgingFileCache = true
        memoryReclaim.lastOutcome = nil
        memoryReclaim.lastErrorMessage = nil
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.memoryReclaim.isPurgingFileCache = false }
            let result = await SystemActions.purgeDiskCache(language: self.language)
            switch result {
            case .success:
                try? await Task.sleep(for: .milliseconds(350))
                let after = VitalsSampler.sampleMemorySnapshot()
                await self.refreshVitalsOnce()
                self.memoryReclaim.lastOutcome = MemoryReclaimOutcome(
                    kind: .fileCachePurge,
                    before: before,
                    after: after
                )
                self.setActionFeedback(self.t("memory.reclaim.purge.completed"), isError: false)
            case .failure(.userCancelled):
                self.memoryReclaim.lastErrorMessage = nil
            case .failure(let error):
                self.reportMemoryReclaimError(error.localizedDescription)
            }
        }
    }

    public func gracefullyQuitPreparedMemoryTargets(_ preparedTargets: [PreparedMemoryQuitTarget]) {
        guard !preparedTargets.isEmpty, !memoryReclaim.isQuittingBatch, !memoryReclaim.isPurgingFileCache else { return }
        let before = VitalsSampler.sampleMemorySnapshot()
        memoryReclaim.isQuittingBatch = true
        memoryReclaim.lastOutcome = nil
        memoryReclaim.lastErrorMessage = nil
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.memoryReclaim.isQuittingBatch = false }
            SystemActions.trimOwnMemory()
            var requestedTargets: [SystemActions.ProcessTerminationTarget] = []
            var requestedPIDs: Set<Int32> = []
            var errors: [String] = []
            for item in preparedTargets {
                let target = item.terminationTarget
                guard !self.terminatingPIDs.contains(target.pid), !requestedPIDs.contains(target.pid) else { continue }
                switch SystemActions.requestGracefulTermination(target, language: self.language) {
                case .success:
                    requestedTargets.append(target)
                    requestedPIDs.insert(target.pid)
                    self.terminatingPIDs.insert(target.pid)
                    self.forceKillEligibleTargetsByPID.removeValue(forKey: target.pid)
                    self.memoryReclaim.selectedPIDs.remove(target.pid)
                case .failure(let error):
                    self.memoryReclaim.selectedPIDs.remove(target.pid)
                    errors.append(error.localizedDescription)
                }
            }
            if !errors.isEmpty { self.reportMemoryReclaimError(errors.prefix(3).joined(separator: "\n")) }
            guard !requestedTargets.isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(900))
            await self.requestFullProcessRefresh(force: true)
            await self.refreshVitalsOnce()
            try? await Task.sleep(for: .milliseconds(1800))
            await self.requestFullProcessRefresh(force: true)
            let after = VitalsSampler.sampleMemorySnapshot()
            await self.refreshVitalsOnce()
            var exitedCount = 0
            for target in requestedTargets {
                self.terminatingPIDs.remove(target.pid)
                if SystemActions.isProcessStillRunning(target) {
                    self.forceKillEligibleTargetsByPID[target.pid] = target
                } else {
                    exitedCount += 1
                    self.forceKillEligibleTargetsByPID.removeValue(forKey: target.pid)
                }
            }
            self.memoryReclaim.lastOutcome = MemoryReclaimOutcome(
                kind: .gracefulQuit(requestedCount: requestedTargets.count, exitedCount: exitedCount),
                before: before,
                after: after
            )
            if errors.isEmpty {
                self.setActionFeedback(self.f("memory.reclaim.outcome.quit_count_fmt", exitedCount, requestedTargets.count), isError: false)
            }
        }
    }

    private func reportMemoryReclaimError(_ message: String) {
        memoryReclaim.lastErrorMessage = message
        setActionFeedback(message, isError: true)
    }
}
