import AppKit
import SwiftUI
import SaumCore

extension NotchIslandController {
    func schedulePeripheralHoverDismiss() {
        let phase = model.phase
        let usbID = model.usbNotice?.id
        let audioID = model.audioCardSessionID
        hudDismissTask?.cancel()
        hudDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1600))
            await self?.allowPointerApproach()
            guard !Task.isCancelled, let self, !isPointerInsideIsland, model.phase == phase,
                  model.usbNotice?.id == usbID, model.audioCardSessionID == audioID else { return }
            if phase == .audioConnection {
                while let deadline = audioHoldUntil, deadline > .now {
                    try? await Task.sleep(until: deadline, clock: .continuous)
                    guard !Task.isCancelled, !isPointerInsideIsland, model.phase == phase,
                          model.audioCardSessionID == audioID else { return }
                }
            }
            collapse()
        }
    }

    func syncUSBMonitor() {
        if appState.prefs.notchShowUSBConnections {
            usbMonitor.start()
        } else {
            usbMonitor.stop()
            clearDeferredEjections()
            pendingUSB.clear(displayEvents: false)
            if model.phase == .usbConnection, model.usbNotice?.kind.isDisplay == false { collapse() }
        }
        if !appState.prefs.notchShowDisplayConnections {
            pendingUSB.clear(displayEvents: true)
            if model.phase == .usbConnection, model.usbNotice?.kind.isDisplay == true { collapse() }
        }
    }

    func syncAudioMonitor() {
        if appState.prefs.notchShowAudioConnections {
            if !appState.suppressPreferencesPersistence { audioMonitor.start() }
        } else {
            audioMonitor.stop()
            pendingAudio = nil
            if model.phase == .audioConnection { collapse() }
        }
        if appState.prefs.notchAirPodsCaseOpenPopup {
            if !appState.suppressPreferencesPersistence { airPodsProximityMonitor.start() }
        } else {
            airPodsProximityMonitor.stop()
            airPodsMorphTask?.cancel()
            airPodsMorphTask = nil
            if model.phase == .airPodsShowcase { collapse() }
        }
    }

    func receiveAudioEvent(_ notice: NotchAudioNotice) {
        guard !presentationPolicy.quiet else { return }
        guard isSurfaceActive, isPreviewSurface || appState.prefs.notchShowAudioConnections,
              model.audioNotice?.id != notice.id else { return }
        if isEmbeddedShowcase {
            pendingAudio = nil
            showAudio(notice, initialPose: notice.previousPlacement, steps: [notice.placement])
        } else if settingsPreview == nil, model.phase == .collapsed || model.phase == .hoverPeek || model.phase == .weatherGreeting {
            showAudio(notice, initialPose: notice.previousPlacement, steps: [notice.placement])
        } else {
            pendingAudio = (notice, notice.previousPlacement, [notice.placement], .now)
        }
    }

    func updateAudioEvent(_ notice: NotchAudioNotice) {
        guard isSurfaceActive, isPreviewSurface || appState.prefs.notchShowAudioConnections else { return }
        if model.phase == .airPodsShowcase,
           model.isAirPodsShowcaseHandingOff,
           let pending = pendingAirPodsHandoffNotice,
           (pending.id == notice.id
            || (pending.id.hasPrefix("proximity-")
                && notice.kind == .airPods
                && (notice.model == nil || pending.model == nil || notice.model == pending.model))) {
            let merged = pending.adoptingHALNotice(notice)
            pendingAirPodsHandoffNotice = merged
            return
        }
        if model.phase == .audioConnection, model.audioNotice?.id == notice.id {
            applyUpdatedNoticeToActiveAudioCard(notice)
        } else if var pending = pendingAudio, pending.notice.id == notice.id {
            pending.steps = boundedPlacementSteps(pending.steps, adding: notice.placement)
            pendingAudio = (notice, pending.initialPose, pending.steps, pending.receivedAt)
        } else if notice.previousPlacement != nil {
            receiveAudioEvent(notice)
        }
    }

    func adoptHALNoticeIntoActiveShowcaseCard(_ incoming: NotchAudioNotice) {
        guard isSurfaceActive,
              model.phase == .audioConnection,
              let current = model.audioNotice,
              current.id.hasPrefix("proximity-") else { return }
        let merged = current.adoptingHALNotice(incoming)
        applyUpdatedNoticeToActiveAudioCard(merged)
    }

    func applyUpdatedNoticeToActiveAudioCard(_ notice: NotchAudioNotice) {
        audioDisconnectGraceTask?.cancel()
        audioDisconnectGraceTask = nil
        let isNewPlacementStep = notice.placement != model.audioPlacementSteps.last
        if notice.previousPlacement != nil || isNewPlacementStep {
            let queuedAfterAppend = model.audioPlacementSteps.count + (isNewPlacementStep ? 1 : 0)
            let minHoldMs = notice.showsCaseReturn && queuedAfterAppend >= 2 ? 1150 : 900
            let candidateHold = ContinuousClock.now.advanced(by: .milliseconds(minHoldMs))
            audioHoldUntil = max(audioHoldUntil ?? candidateHold, candidateHold)
            if notice.previousPlacement != nil {
                audioReturning = notice.showsCaseReturn
            }
        }
        let reduceMotion = model.reduceAudioPreviewMotion || effectiveReduceMotion
        withAnimation(reduceMotion ? nil : SaumMotion.Notch.content) {
            if isNewPlacementStep {
                model.audioPlacementSteps = boundedPlacementSteps(
                    model.audioPlacementSteps,
                    adding: notice.placement
                )
            }
            model.audioNotice = notice
        }
    }

    private func boundedPlacementSteps(
        _ current: [NotchAudioNotice.Placement],
        adding placement: NotchAudioNotice.Placement
    ) -> [NotchAudioNotice.Placement] {
        guard current.last != placement else { return current }
        var steps = current
        steps.append(placement)
        if steps.count > 8 {
            steps.removeFirst(steps.count - 8)
        }
        return steps
    }

    func removeAudioEvent(id: String) {
        if pendingAudio?.notice.id == id, pendingAudio?.notice.showsCaseReturn != true { pendingAudio = nil }
        if model.phase == .audioConnection, model.audioNotice?.id == id {
            if audioReturning {
                if let audioHoldUntil, audioHoldUntil > .now { return }
                // One ear already returned and the other is still tracked outside: Core Audio often
                // drops the HAL endpoint right as the second ear enters the case, ~150-600ms before
                // powerd confirms charging. Briefly hold the live card so the second ear animates
                // continuously on the same surface instead of collapsing and re-opening.
                if model.audioNotice?.placement.hasOutsideEar == true {
                    scheduleAudioDisconnectGraceCollapse(for: id)
                    return
                }
            }
            collapse()
        }
    }

    func scheduleAudioDisconnectGraceCollapse(for id: String) {
        audioDisconnectGraceTask?.cancel()
        audioDisconnectGraceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(950), clock: .continuous)
            guard !Task.isCancelled, let self,
                  model.phase == .audioConnection, model.audioNotice?.id == id else { return }
            audioDisconnectGraceTask = nil
            collapse()
        }
    }

    func showAudio(
        _ notice: NotchAudioNotice,
        initialPose: NotchAudioNotice.Placement? = nil,
        steps: [NotchAudioNotice.Placement]? = nil,
        startDetailsRevealed: Bool = false,
        seamlessFromShowcase: Bool = false
    ) {
        cancelHoverAndDismissTasks()
        audioDisconnectGraceTask?.cancel()
        audioDisconnectGraceTask = nil
        airPodsMorphTask?.cancel()
        airPodsMorphTask = nil
        let start = ContinuousClock.now
        audioShownAt = start
        audioReturning = notice.showsCaseReturn
        let resolvedSteps = steps ?? [notice.placement]
        let initialHoldMs = notice.showsCaseReturn && resolvedSteps.count >= 2 ? 1150 : 900
        audioHoldUntil = notice.previousPlacement != nil ? start.advanced(by: .milliseconds(initialHoldMs)) : nil
        let reduceMotion = model.reduceAudioPreviewMotion || effectiveReduceMotion
        let wingWidth: CGFloat?
        if seamlessFromShowcase {
            wingWidth = model.airPodsShowcaseTargetWingWidth
        } else if let geometry = peripheralMenuBarGeometry() {
            wingWidth = NotchAudioConnectionCard.wingWidth(
                cutout: geometry.cutout, bar: geometry.bar, statusFrames: geometry.statusFrames
            )
        } else {
            wingWidth = nil
        }
        let immediateReveal = reduceMotion || startDetailsRevealed
        let sessionID = notice.id
        let transitionAnim: Animation = reduceMotion ? SaumMotion.Notch.reducedFade : SaumMotion.Notch.morph
        // The showcase has already landed in the target pose. Replace it without a second exit.
        withAnimation(seamlessFromShowcase && !reduceMotion ? nil : transitionAnim) {
            model.clearTransientPayloads([.usb, .weather, .volume, .systemEvent, .focusHUD, .schedulePeek])
            model.clearAirPodsShowcase(preserveTargetGeometry: seamlessFromShowcase)
            model.audioWingWidth = wingWidth
            model.audioDetailsRevealed = immediateReveal
            model.audioSeamlessFromShowcase = seamlessFromShowcase
            model.audioInitialPose = initialPose ?? notice.previousPlacement
            model.audioPlacementSteps = resolvedSteps
            model.audioCardSessionID = sessionID
            model.audioNotice = notice
            model.phase = .audioConnection
        }
        if !notificationQueue.isEmpty { scheduleNotificationsAfterPeripheral() }
        syncPanelMousePassThrough()
        hudDismissTask = Task { [weak self] in
            if !immediateReveal {
                try? await Task.sleep(until: start.advanced(by: .milliseconds(130)), clock: .continuous)
                guard !Task.isCancelled, let self, model.phase == .audioConnection, model.audioCardSessionID == sessionID else { return }
                withAnimation(SaumMotion.Notch.content) {
                    model.audioDetailsRevealed = true
                }
            }
            if self?.isEmbeddedShowcase == true { return }
            try? await Task.sleep(until: start.advanced(by: .milliseconds(2800)), clock: .continuous)
            await self?.allowPointerApproach()
            guard !Task.isCancelled, let self, model.phase == .audioConnection, model.audioCardSessionID == sessionID else { return }
            while let deadline = audioHoldUntil, deadline > .now {
                try? await Task.sleep(until: deadline, clock: .continuous)
                guard !Task.isCancelled, model.phase == .audioConnection, model.audioCardSessionID == sessionID else { return }
            }
            if !isPointerInsideIsland { collapse() }
        }
    }

    // MARK: - AirPods Case-Open Proximity Showcase & Seamless Shrink-to-Wing Handoff

    func presentAirPodsShowcase(_ update: AirPodsProximityMonitor.ShowcaseUpdate, forceImmediate: Bool = false) {
        guard !presentationPolicy.quiet else { return }
        guard isSurfaceActive, isPreviewSurface || forceImmediate || appState.prefs.notchAirPodsCaseOpenPopup else { return }
        guard forceImmediate || model.phase == .collapsed || model.phase == .hoverPeek || model.phase == .airPodsShowcase else { return }
        cancelHoverAndDismissTasks()
        airPodsMorphTask?.cancel()
        airPodsMorphTask = nil
        pendingAirPodsHandoffNotice = nil
        airPodsMorphStartedAt = nil

        let targetWing: CGFloat? = peripheralMenuBarGeometry().flatMap {
            NotchAudioConnectionCard.wingWidth(cutout: $0.cutout, bar: $0.bar, statusFrames: $0.statusFrames)
        }
        withAnimation(notchAnimation(SaumMotion.Notch.expand)) {
            model.clearTransientPayloads([.usb, .audio, .weather, .volume, .systemEvent, .focusHUD, .schedulePeek])
            model.airPodsShowcase = update
            model.airPodsShowcaseStage = .idle
            model.airPodsShowcaseConnecting = false
            model.airPodsShowcaseTargetWingWidth = targetWing
            model.phase = .airPodsShowcase
        }
        syncPanelMousePassThrough()
    }

    func updateAirPodsShowcase(_ update: AirPodsProximityMonitor.ShowcaseUpdate) {
        guard isSurfaceActive, model.phase == .airPodsShowcase, !model.isAirPodsShowcaseHandingOff else { return }
        // The proximity monitor already refreshed lastSeenAt for this packet. RSSI has no visual effect.
        if let current = model.airPodsShowcase, Self.sameShowcasePresentation(current, update) { return }
        model.airPodsShowcase = update
    }

    private static func sameShowcasePresentation(
        _ current: AirPodsProximityMonitor.ShowcaseUpdate,
        _ next: AirPodsProximityMonitor.ShowcaseUpdate
    ) -> Bool {
        let a = current.packet
        let b = next.packet
        return current.displayName == next.displayName && current.isPairedToThisMac == next.isPairedToThisMac
            && a.productID == b.productID && a.model == b.model
            && a.isLidOpen == b.isLidOpen && a.lidOpenCounter == b.lidOpenCounter
            && a.leftInEar == b.leftInEar && a.rightInEar == b.rightInEar
            && a.leftInCase == b.leftInCase && a.rightInCase == b.rightInCase
            && a.leftPercent == b.leftPercent && a.rightPercent == b.rightPercent && a.casePercent == b.casePercent
            && a.leftCharging == b.leftCharging && a.rightCharging == b.rightCharging && a.caseCharging == b.caseCharging
    }

    func handoffAirPodsShowcaseToConnected(
        _ update: AirPodsProximityMonitor.ShowcaseUpdate,
        overrideNotice: NotchAudioNotice? = nil
    ) {
        guard isSurfaceActive, model.phase == .airPodsShowcase else { return }
        let bleNotice = NotchAudioNotice(
            id: "proximity-\(update.packet.model.rawValue)-\(update.packet.lidOpenCounter)",
            kind: .airPods,
            model: update.packet.model,
            productID: update.packet.productID,
            displayName: update.displayName ?? defaultDisplayName(for: update.packet.model),
            battery: update.packet.audioBattery,
            placement: update.packet.audioPlacement
        )
        let incomingNotice = overrideNotice ?? bleNotice

        if model.isAirPodsShowcaseHandingOff, let existing = pendingAirPodsHandoffNotice {
            // Do not restart the in-flight preparation or wing glide when CoreAudio HAL
            // confirms the connection mid-handoff.
            let merged = existing.adoptingHALNotice(incomingNotice)
            pendingAirPodsHandoffNotice = merged
            return
        }

        airPodsMorphTask?.cancel()
        hudDismissTask?.cancel()

        let initialNotice = overrideNotice.map { bleNotice.adoptingHALNotice($0) } ?? bleNotice
        let targetWing: CGFloat? = peripheralMenuBarGeometry().flatMap {
            NotchAudioConnectionCard.wingWidth(cutout: $0.cutout, bar: $0.bar, statusFrames: $0.statusFrames)
        }
        let rm = effectiveReduceMotion

        model.airPodsShowcase = update
        model.airPodsShowcaseTargetWingWidth = targetWing
        pendingAirPodsHandoffNotice = initialNotice
        if rm {
            completeAirPodsShowcaseHandoff()
            return
        }
        // Stage 1 + 2: Keep showcase expanded while 3D model rotates front and smoothly lifts worn earbud(s).
        model.airPodsShowcaseStage = .preparingHero
        syncPanelMousePassThrough()

        airPodsMorphStartedAt = ContinuousClock.now

        airPodsMorphTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1650), clock: .continuous)
            guard !Task.isCancelled, let self else { return }
            self.beginAirPodsShowcaseWingShrink()
        }
    }

    func handleAirPodsShowcaseFrontAligned() {
        beginAirPodsShowcaseWingShrink()
    }

    func beginAirPodsShowcaseWingShrink() {
        guard isSurfaceActive,
              model.phase == .airPodsShowcase,
              model.airPodsShowcaseStage == .preparingHero,
              pendingAirPodsHandoffNotice != nil else { return }
        airPodsMorphTask?.cancel()
        airPodsMorphStartedAt = ContinuousClock.now

        if effectiveReduceMotion {
            completeAirPodsShowcaseHandoff()
            return
        }
        withAnimation(.spring(duration: AirPodsTurntableAlignment.morphFlightDuration, bounce: 0.04)) {
            model.airPodsShowcaseStage = .shrinkingToWing
        }
        syncPanelMousePassThrough()

        airPodsMorphTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(920), clock: .continuous)
            guard !Task.isCancelled, let self else { return }
            self.completeAirPodsShowcaseHandoff()
        }
    }

    func completeAirPodsShowcaseHandoff() {
        guard isSurfaceActive,
              model.phase == .airPodsShowcase,
              let notice = pendingAirPodsHandoffNotice else { return }
        pendingAirPodsHandoffNotice = nil
        airPodsMorphStartedAt = nil
        airPodsMorphTask = nil
        showAudio(
            notice,
            initialPose: notice.placement,
            steps: [notice.placement],
            startDetailsRevealed: true,
            seamlessFromShowcase: true
        )
    }

    func dismissAirPodsShowcase(userInitiated: Bool = false) {
        guard model.phase == .airPodsShowcase else { return }
        pendingAirPodsHandoffNotice = nil
        airPodsMorphStartedAt = nil
        collapse(userInitiated: userInitiated)
        if userInitiated {
            airPodsProximityMonitor.dismissManually()
        }
    }

    func connectAirPodsFromShowcase() {
        guard model.phase == .airPodsShowcase, let showcase = model.airPodsShowcase else { return }
        model.airPodsShowcaseConnecting = true
        if !isPreviewSurface {
            airPodsProximityMonitor.connectPairedDevice(model: showcase.packet.model)
        } else {
            handoffAirPodsShowcaseToConnected(showcase)
        }
    }

    func defaultDisplayName(for model: AirPodsModel) -> String {
        switch model {
        case .airPodsGen1_2: "AirPods"
        case .airPodsGen3: "AirPods (3)"
        case .airPodsGen4: "AirPods 4"
        case .airPodsPro1: "AirPods Pro"
        case .airPodsPro2: "AirPods Pro 2"
        case .airPodsPro3: "AirPods Pro 3"
        case .airPodsMax: "AirPods Max"
        case .powerbeatsPro2: "Powerbeats Pro 2"
        case .powerbeatsFit: "Powerbeats Fit"
        case .beatsSoloBuds: "Beats Solo Buds"
        case .beatsStudioBudsPlus: "Beats Studio Buds +"
        case .beatsStudioPro: "Beats Studio Pro"
        case .beatsSolo4: "Beats Solo 4"
        case .beatsFlex: "Beats Flex"
        case .beatsPill: "Beats Pill"
        case .beatsEarbuds: "Beats"
        case .beatsHeadphones: "Beats"
        }
    }

    @discardableResult
    func showNextPendingUSB() -> Bool {
        guard let entry = pendingUSB.takeNext() else { return false }
        showUSB(entry.first)
        if let ready = entry.ready { presentUSBConnection(ready) }
        return true
    }

    @discardableResult
    func showNextPendingPeripheral() -> Bool {
        guard !presentationPolicy.quiet else { return false }
        if showNextPendingUSB() { return true }
        guard let pendingAudio else { return false }
        self.pendingAudio = nil
        guard isPreviewSurface || appState.prefs.notchShowAudioConnections,
              pendingAudio.receivedAt.duration(to: .now) <= .seconds(5) else { return false }
        showAudio(pendingAudio.notice, initialPose: pendingAudio.initialPose, steps: pendingAudio.steps)
        return true
    }

    func showPendingPeripheralIfPossible() {
        guard settingsPreview == nil, model.phase == .collapsed || model.phase == .hoverPeek else { return }
        showNextPendingPeripheral()
    }

    func clearDeferredEjections() {
        for task in deferredEjections.values { task.cancel() }
        deferredEjections.removeAll()
    }

    func receiveUSBEvent(_ notice: USBConnectionNotice) {
        deferredEjections.removeValue(forKey: notice.id)?.cancel()
        guard notice.kind == .ejected else {
            presentUSBConnection(notice)
            return
        }
        pendingUSB.invalidate(id: notice.id)
        if model.usbNotice?.id == notice.id { usbUpdateTask?.cancel() }
        deferredEjections[notice.id] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self else { return }
            deferredEjections[notice.id] = nil
            presentUSBConnection(notice)
        }
    }

    func presentUSBConnection(_ notice: USBConnectionNotice) {
        guard !presentationPolicy.quiet else { return }
        let enabled = notice.kind.isDisplay ? appState.prefs.notchShowDisplayConnections : appState.prefs.notchShowUSBConnections
        guard isSurfaceActive, isPreviewSurface || enabled else { return }
        if !notice.kind.isDeparture {
            pendingUSB.discardDisconnect(on: notice.port)
            if settingsPreview == nil, model.phase == .usbConnection, let current = model.usbNotice, current.kind.isDeparture {
                let samePort = current.port != nil && current.port == notice.port
                if current.id == notice.id || samePort {
                    pendingUSB.invalidate(id: notice.id)
                    showUSB(notice)
                } else {
                    deferUSBArrival(notice, whileShowing: current)
                }
                return
            }
        }
        if settingsPreview == nil, model.phase == .usbConnection, model.usbNotice?.id == notice.id {
            guard model.usbNotice != notice else { return }
            usbUpdateTask?.cancel()
            if notice.kind.isDeparture {
                pendingUSB.invalidate(id: notice.id)
                showUSB(notice)
                return
            }
            guard notice.isVolume else { return }
            // A volume already mounted during entry can replace the model before it settles.
            let shown = usbShownAt ?? .now
            let earliest = shown.advanced(by: .milliseconds(1000))
            let now = ContinuousClock.now
            if now >= shown.advanced(by: .milliseconds(250)), now < earliest {
                usbUpdateTask = Task { [weak self] in
                    try? await Task.sleep(until: earliest, clock: .continuous)
                    guard !Task.isCancelled, let self else { return }
                    presentUSBConnection(notice)
                }
            } else {
                showUSB(notice)
            }
        } else if settingsPreview == nil, [.collapsed, .hoverPeek, .weatherGreeting].contains(model.phase) {
            showUSB(notice)
        } else {
            pendingUSB.enqueue(notice)
            NotchUSBMonitor.log.notice("Deferred id=\(notice.id) state=\(String(describing: notice.kind), privacy: .public)")
        }
    }

    private func deferUSBArrival(_ notice: USBConnectionNotice, whileShowing departure: USBConnectionNotice) {
        // Preserve the connection and its latest mount update in one queue entry.
        pendingUSB.enqueue(notice)
        let earliest = (usbShownAt ?? .now).advanced(by: .milliseconds(700))
        usbUpdateTask?.cancel()
        if ContinuousClock.now >= earliest {
            showNextPendingUSB()
        } else {
            usbUpdateTask = Task { [weak self] in
                try? await Task.sleep(until: earliest, clock: .continuous)
                guard !Task.isCancelled, let self, isSurfaceActive, settingsPreview == nil, !presentationPolicy.quiet,
                      model.phase == .usbConnection, model.usbNotice == departure else { return }
                showNextPendingUSB()
            }
        }
    }

    func showUSB(_ notice: USBConnectionNotice) {
        cancelHoverAndDismissTasks()
        usbUpdateTask?.cancel()
        usbShownAt = .now
        let reduceMotion = effectiveReduceMotion
        let updating = model.phase == .usbConnection && model.usbNotice?.id == notice.id
        let animation = SaumMotion.Notch.adaptive(updating ? SaumMotion.Notch.morph : SaumMotion.Notch.hud, reduceMotion: reduceMotion)
        // One metadata query per presentation keeps the same geometry for all stages of the attachment.
        let layout = updating ? model.usbLayout : peripheralMenuBarGeometry().map {
            NotchUSBLayout(cutout: $0.cutout, menuBar: $0.bar, statusFrames: $0.statusFrames)
        }
        withAnimation(animation) {
            model.clearTransientPayloads([.audio, .weather, .volume, .systemEvent])
            model.usbLayout = layout
            model.usbNotice = notice
            model.phase = .usbConnection
        }
        if !notificationQueue.isEmpty { scheduleNotificationsAfterPeripheral() }
        NotchUSBMonitor.log.notice("Shown id=\(notice.id) state=\(String(describing: notice.kind), privacy: .public) updated=\(updating)")
        syncPanelMousePassThrough()
        hudDismissTask = Task { [weak self] in
            try? await Task.sleep(for: notice.kind == .unsafeRemoval ? .seconds(6) : .seconds(5))
            await self?.allowPointerApproach()
            guard !Task.isCancelled, let self, model.phase == .usbConnection, model.usbNotice == notice else { return }
            if !isPointerInsideIsland { collapse() }
        }
    }

}
