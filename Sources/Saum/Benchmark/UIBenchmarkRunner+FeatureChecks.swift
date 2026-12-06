import AppKit
import Darwin
import Foundation
import QuartzCore
import ScreenCaptureKit
import SwiftUI
import SaumCore

extension UIBenchmarkRunner {
    func verifyResidentAudioConnection(_ controller: NotchIslandController) async -> Bool {
        guard let view = controller.panelContentViewForBench, let window = view.window,
              let screen = window.screen, let left = screen.auxiliaryTopLeftArea,
              let right = screen.auxiliaryTopRightArea else { return false }
        let model = controller.model
        let savedReduceMotion = model.reduceAudioPreviewMotion
        defer {
            controller.previewCollapse()
            model.reduceAudioPreviewMotion = savedReduceMotion
        }
        model.reduceAudioPreviewMotion = false
        let systemReduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        let bar = CGRect(x: 0, y: 0, width: 1200, height: 32)
        let cutout = CGRect(x: 510, y: 0, width: 180, height: 32)
        let clearWing = NotchAudioConnectionCard.wingWidth(cutout: cutout, bar: bar, statusFrames: [])
        let leftBlocked = CGRect(x: cutout.minX - 28, y: 0, width: 24, height: bar.height)
        let rightBlocked = CGRect(x: cutout.maxX + 4, y: 0, width: 24, height: bar.height)
        let leftCrowded = NotchAudioConnectionCard.wingWidth(cutout: cutout, bar: bar, statusFrames: [leftBlocked])
        let rightCrowded = NotchAudioConnectionCard.wingWidth(cutout: cutout, bar: bar, statusFrames: [rightBlocked])
        guard let clearWing, leftCrowded == nil, rightCrowded == nil else {
            log("AUDIO_WING_GEOMETRY clear=\(String(describing: clearWing)) left=\(String(describing: leftCrowded)) right=\(String(describing: rightCrowded))")
            return false
        }

        var filter: SCContentFilter?
        if CGPreflightScreenCaptureAccess(),
           let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true),
           let target = content.windows.first(where: { $0.windowID == UInt32(window.windowNumber) }) {
            filter = SCContentFilter(desktopIndependentWindow: target)
        }
        @discardableResult
        func capture(_ name: String, sample: Bool = false) async -> (bitmap: NSBitmapImageRep, windowServer: Bool)? {
            guard captureDirectory != nil || sample else { return nil }
            let filename = "audio_resident_\(name).png"
            let bitmap: NSBitmapImageRep
            let windowServer: Bool
            var windowImage: CGImage?
            if let filter {
                let configuration = SCStreamConfiguration()
                configuration.width = Int((window.frame.width * window.backingScaleFactor).rounded())
                configuration.height = Int((window.frame.height * window.backingScaleFactor).rounded())
                configuration.ignoreShadowsSingleWindow = true
                configuration.showsCursor = false
                windowImage = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
            }
            if let windowImage {
                bitmap = NSBitmapImageRep(cgImage: windowImage)
                windowServer = true
            } else {
                view.layoutSubtreeIfNeeded()
                guard let hosted = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
                view.cacheDisplay(in: view.bounds, to: hosted)
                bitmap = hosted
                windowServer = false
            }
            if let dir = captureDirectory,
               let png = bitmap.representation(using: .png, properties: [:]) {
                do {
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    let path = dir.appendingPathComponent(filename)
                    try png.write(to: path)
                    let event = windowServer ? "CAPTURE_SAVED_WINDOW_SERVER" : "CAPTURE_SAVED"
                    log("\(event) \(path.path) size=\(bitmap.pixelsWide)x\(bitmap.pixelsHigh)")
                } catch {
                    log("CAPTURE_WRITE_FAILED \(filename)")
                }
            }
            return (bitmap, windowServer)
        }
        func verifyPlacement(
            _ name: String, leftLifted: Bool?, rightLifted: Bool?, lidOpen: Bool
        ) async -> Bool {
            guard let frame = await capture(name, sample: true) else {
                log("AUDIO_PLACEMENT \(name) missing panel image")
                return false
            }
            let bitmap = frame.bitmap
            let scaleX = CGFloat(bitmap.pixelsWide) / view.bounds.width
            let scaleY = CGFloat(bitmap.pixelsHigh) / view.bounds.height
            let artworkScale = min(1, max(0.60, (clearWing - 10) / 54))
            let glyphX = view.bounds.midX + model.currentHorizontalOffset - (model.notchWidth + clearWing) / 2
            let glyphTop = (model.notchHeight - 28 * artworkScale) / 2

            func brightFraction(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) -> Double {
                let region = CGRect(x: glyphX + x * artworkScale, y: glyphTop + y * artworkScale,
                                    width: width * artworkScale, height: height * artworkScale)
                    .applying(CGAffineTransform(scaleX: scaleX, y: scaleY)).integral
                var bright = 0
                for pixelY in Int(region.minY)..<Int(region.maxY) {
                    for pixelX in Int(region.minX)..<Int(region.maxX) {
                        guard let color = bitmap.colorAt(x: pixelX, y: pixelY)?.usingColorSpace(.sRGB),
                              color.alphaComponent >= 0.9,
                              min(color.redComponent, color.greenComponent, color.blueComponent) >= 0.70 else { continue }
                        bright += 1
                    }
                }
                return Double(bright) / (region.width * region.height)
            }
            // The raised vector earbud heads occupy opposite upper corners flanking the open case;
            // lid center is bright only when shut; lower case body stays bright across both states.
            let leftLight = brightFraction(x: -19.0, y: 3.2, width: 6.2, height: 6.2)
            let rightLight = brightFraction(x: 12.8, y: 3.2, width: 6.2, height: 6.2)
            let lidLight = brightFraction(x: -1.8, y: 9.6, width: 3.6, height: 2.6)
            let bodyLight = brightFraction(x: -6.0, y: 18.0, width: 4.0, height: 3.5)
            let actualLeft = leftLight >= 0.25
            let actualRight = rightLight >= 0.25
            let actualLidOpen = lidLight < 0.50
            let verified = (leftLifted == nil || actualLeft == leftLifted) && (rightLifted == nil || actualRight == rightLifted)
                && actualLidOpen == lidOpen && bodyLight >= 0.60
            let source = frame.windowServer ? "window-server" : "hosted-view"
            log(String(format: "AUDIO_PLACEMENT %@ source=%@ left=%@ (%.2f) right=%@ (%.2f) lidOpen=%@ (%.2f) body=%.2f verified=%@",
                       name, source, String(actualLeft), leftLight, String(actualRight), rightLight,
                       String(actualLidOpen), lidLight, bodyLight, String(verified)))
            return verified
        }
        let accessibleApp = AXUIElementCreateApplication(getpid())
        func findReadout(_ element: AXUIElement, depth: Int = 0) -> AXUIElement? {
            var value: CFTypeRef?
            AXUIElementCopyAttributeValue(element, kAXIdentifierAttribute as CFString, &value)
            if value as? String == "notch.audio.connection" { return element }
            guard depth < 18 else { return nil }
            value = nil
            AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value)
            for child in (value as? [AXUIElement] ?? []) {
                if let readout = findReadout(child, depth: depth + 1) { return readout }
            }
            return nil
        }
        func verifyReadout(_ frame: String, title: String, readings: [(String, Int)]) -> Bool {
            view.layoutSubtreeIfNeeded()
            var windows: CFTypeRef?
            AXUIElementCopyAttributeValue(accessibleApp, kAXWindowsAttribute as CFString, &windows)
            guard let readout = (windows as? [AXUIElement] ?? []).lazy.compactMap({ findReadout($0) }).first else {
                log("AUDIO_READOUT \(frame) missing accessibility element")
                return false
            }
            var description: CFTypeRef?
            var label: CFTypeRef?
            AXUIElementCopyAttributeValue(readout, kAXDescriptionAttribute as CFString, &description)
            AXUIElementCopyAttributeValue(readout, kAXTitleAttribute as CFString, &label)
            let expected = ([title, appState.t("notch.audio.connected")] + readings.map { field, percent in
                L10n.format("notch.audio.battery.\(field)", language: appState.language, percent)
            }).joined(separator: appState.t("notch.audio.battery.separator"))
            let actualLabel = (description as? String ?? label as? String) ?? ""
            let verified = description as? String == expected || label as? String == expected
            log("AUDIO_READOUT \(frame) verified=\(verified) label=\(actualLabel)")
            return verified
        }

        controller.previewCollapse()
        try? await Task.sleep(for: .milliseconds(350))
        let beganCollapsed = model.phase == .collapsed && model.audioNotice == nil && controller.isPanelVisibleForBench
        await capture("01_collapsed")
        let notice = NotchAudioNotice(id: "bench-resident-audio", kind: .airPods, displayName: "AirPods Pro",
                                      battery: .init(leftPercent: 82, casePercent: 94),
                                      placement: .init(left: true, right: false))
        let start = ContinuousClock.now
        controller.receiveAudioEvent(notice)
        model.audioWingWidth = clearWing
        let beganWithExpectedReveal = model.phase == .audioConnection && model.audioNotice == notice
            && model.audioDetailsRevealed == systemReduceMotion
        let shownAt = controller.audioShownAt
        for (ms, name) in [(75, "02_early"), (175, "03_opening"), (305, "04_reveal")] {
            try? await Task.sleep(until: start.advanced(by: .milliseconds(ms)), clock: .continuous)
            log("AUDIO_FRAME \(name) elapsed=\(start.duration(to: .now)) revealed=\(model.audioDetailsRevealed)")
            await capture(name)
        }
        try? await Task.sleep(until: start.advanced(by: .milliseconds(720)), clock: .continuous)
        let leftOnly = await verifyPlacement("05_left_ear_only", leftLifted: true, rightLifted: false, lidOpen: true)
        let singleEarReadout = verifyReadout("05_left_ear_only", title: "AirPods Pro", readings: [("left", 82), ("case", 94)])
        let wide = model.audioDetailsRevealed && controller.audioShownAt == shownAt
            && model.currentWidth == model.notchWidth + 2 * (clearWing + model.currentEarRadius)
            && model.currentHeight == model.notchHeight + NotchAudioConnectionCard.wideDetailsHeight
            && model.audioNotice == notice && singleEarReadout

        view.layoutSubtreeIfNeeded()
        var centered = false
        if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            let scale = CGFloat(rep.pixelsWide) / view.bounds.width
            let row = Int(left.height * scale / 2)
            let opaquePixels = (0..<rep.pixelsWide).filter { (rep.colorAt(x: $0, y: row)?.alphaComponent ?? 0) >= 0.9 }
            if let first = opaquePixels.first, let last = opaquePixels.last {
                let leftPixels = (left.maxX - window.frame.minX) * scale - CGFloat(first)
                let rightPixels = CGFloat(last + 1) - (right.minX - window.frame.minX) * scale
                centered = min(leftPixels, rightPixels) > 0 && abs(leftPixels - rightPixels) <= 2
                log("AUDIO_WINGS leftPx=\(leftPixels) rightPx=\(rightPixels) verified=\(centered)")
            }
        }
        let wideWidth = model.currentWidth
        let wideHeight = model.currentHeight

        let updatedTitle = "Bernard’s AirPods Pro"
        let updated = NotchAudioNotice(id: notice.id, kind: .airPods, displayName: updatedTitle,
                                       battery: .init(leftPercent: 82, rightPercent: 59, casePercent: 94),
                                       placement: .init(left: true, right: true), previousPlacement: notice.placement)
        let leftUpdate = ContinuousClock.now
        controller.updateAudioEvent(updated)
        let updatedInPlace = model.audioNotice == updated && model.audioDetailsRevealed && shownAt != nil
            && controller.audioShownAt == shownAt && model.currentHeight == wideHeight
        try? await Task.sleep(until: leftUpdate.advanced(by: .milliseconds(45)), clock: .continuous)
        let leftStayedUp = await verifyPlacement("17_left_stays_lifted", leftLifted: true, rightLifted: nil, lidOpen: true)
        try? await Task.sleep(until: leftUpdate.advanced(by: .milliseconds(440)), clock: .continuous)
        let updatedReadout = verifyReadout("06_updated", title: updatedTitle, readings: [("left", 82), ("right", 59), ("case", 94)])
        let bothFromLeft = await verifyPlacement("06_updated", leftLifted: true, rightLifted: true, lidOpen: true)

        let returned = NotchAudioNotice(id: notice.id, kind: .airPods, displayName: updatedTitle, battery: updated.battery,
                                        placement: .init(left: false, right: false), previousPlacement: updated.placement)
        let returnUpdate = ContinuousClock.now
        controller.updateAudioEvent(returned)
        try? await Task.sleep(until: returnUpdate.advanced(by: .milliseconds(90)), clock: .continuous)
        let lidWaitedForReturn = await verifyPlacement("18_earbuds_returning",
                                                        leftLifted: systemReduceMotion ? false : nil,
                                                        rightLifted: systemReduceMotion ? false : nil,
                                                        lidOpen: !systemReduceMotion)
        try? await Task.sleep(until: returnUpdate.advanced(by: .milliseconds(680)), clock: .continuous)
        let bothReturned = await verifyPlacement("19_both_back_in_case", leftLifted: false, rightLifted: false, lidOpen: false)
        try? await Task.sleep(until: start.advanced(by: .milliseconds(2450)), clock: .continuous)
        let retained = model.phase == .audioConnection && model.audioNotice == returned && controller.audioShownAt == shownAt
        try? await Task.sleep(until: start.advanced(by: .milliseconds(3150)), clock: .continuous)
        let keptDeadline = retained && model.phase == .collapsed && model.audioNotice == nil
        await capture("07_closed")

        let crowdedTitle = "AirPods Pro — a deliberately long Bluetooth device name"
        let crowded = NotchAudioNotice(id: "bench-crowded-audio", kind: .airPods, displayName: crowdedTitle,
                                      battery: .init(leftPercent: 56, rightPercent: 82, casePercent: 90),
                                      placement: .init(left: true, right: true))
        controller.receiveAudioEvent(crowded)
        model.audioWingWidth = rightCrowded
        try? await Task.sleep(for: .milliseconds(600))
        let crowdedReadout = verifyReadout("08_crowded_long_name", title: crowdedTitle,
                                          readings: [("left", 56), ("right", 82), ("case", 90)])
        let belowNotch = model.phase == .audioConnection && model.audioNotice == crowded
            && model.audioDetailsRevealed && model.currentWidth < wideWidth
            && model.currentHeight == model.notchHeight + NotchAudioConnectionCard.crowdedEarDetailsHeight
            && crowdedReadout
        await capture("08_crowded_long_name")
        controller.removeAudioEvent(id: crowded.id)
        controller.updateAudioEvent(crowded)
        let lateUpdateIgnored = model.phase == .collapsed && model.audioNotice == nil

        let variants: [(file: String, title: String, battery: NotchAudioNotice.Battery?, reducedMotion: Bool, readings: [(String, Int)])] = [
            ("09_no_battery", "AirPods Pro", nil, false, []),
            ("10_case_only", "AirPods Pro", .init(casePercent: 87), false, [("case", 87)]),
            ("11_reduce_motion", "AirPods Pro", updated.battery, true, [("left", 82), ("right", 59), ("case", 94)]),
            ("12_right_ear_only", "AirPods Pro", .init(rightPercent: 67, mainPercent: 24), true, [("right", 67)]),
            ("13_ear_battery_endpoints", "AirPods Pro", .init(leftPercent: 0, rightPercent: 100), false, [("left", 0), ("right", 100)]),
            ("14_main_only", "AirPods", .init(mainPercent: 71), true, [("main", 71)]),
            ("15_freeclip_readings_replay", "华为 FreeClip", .init(leftPercent: 100, rightPercent: 100, casePercent: 41),
             false, [("left", 100), ("right", 100), ("case", 41)]),
            ("16_main_and_case", "AirPods", .init(casePercent: 92, mainPercent: 16), true, [("main", 16), ("case", 92)])
        ]
        var variantsVerified = true
        var reducedPose = false
        var unknownPose = false
        for (file, title, battery, reducedMotion, readings) in variants {
            try? await Task.sleep(for: .milliseconds(350))
            model.reduceAudioPreviewMotion = reducedMotion
            let placement: NotchAudioNotice.Placement = file == "11_reduce_motion" ? .init(left: false, right: true) : .init()
            let variant = NotchAudioNotice(id: file, kind: .airPods, displayName: title, battery: battery, placement: placement)
            controller.receiveAudioEvent(variant)
            model.audioWingWidth = clearWing
            let began = model.audioDetailsRevealed == (reducedMotion || systemReduceMotion)
            try? await Task.sleep(for: .milliseconds(reducedMotion || systemReduceMotion ? 200 : 600))
            let shown = model.phase == .audioConnection && model.audioNotice == variant && model.audioDetailsRevealed
                && model.currentWidth == wideWidth && model.currentHeight == wideHeight
            let readout = verifyReadout(file, title: title, readings: readings)
            variantsVerified = variantsVerified && began && shown && readout
            log("AUDIO_VARIANT \(file) started=\(began) shown=\(shown)")
            if file == "11_reduce_motion" {
                reducedPose = await verifyPlacement(file, leftLifted: false, rightLifted: true, lidOpen: true)
                let reducedUpdate = NotchAudioNotice(id: file, kind: .airPods, displayName: title, battery: battery,
                                                     placement: .init(left: true, right: true), previousPlacement: placement)
                controller.updateAudioEvent(reducedUpdate)
                try? await Task.sleep(for: .milliseconds(65))
                let reducedBoth = await verifyPlacement("20_reduce_motion_both", leftLifted: true, rightLifted: true, lidOpen: true)
                reducedPose = reducedPose && reducedBoth
            } else if file == "13_ear_battery_endpoints" {
                unknownPose = await verifyPlacement(file, leftLifted: false, rightLifted: false, lidOpen: false)
            } else {
                await capture(file)
            }
            controller.removeAudioEvent(id: variant.id)
        }

        try? await Task.sleep(for: .milliseconds(350))
        model.reduceAudioPreviewMotion = false
        let rightNotice = NotchAudioNotice(id: "bench-right-ear", kind: .airPods, displayName: "AirPods Pro",
                                           placement: .init(left: nil, right: true))
        let rightStart = ContinuousClock.now
        controller.receiveAudioEvent(rightNotice)
        model.audioWingWidth = clearWing
        let rightShownAt = controller.audioShownAt
        try? await Task.sleep(until: rightStart.advanced(by: .milliseconds(245)), clock: .continuous)
        controller.updateAudioEvent(NotchAudioNotice(id: rightNotice.id, kind: .airPods, displayName: rightNotice.displayName,
                                                     placement: .init(left: false, right: true)))
        try? await Task.sleep(until: rightStart.advanced(by: .milliseconds(620)), clock: .continuous)
        let rightOnly = await verifyPlacement("21_right_lifted_without_battery", leftLifted: false, rightLifted: true, lidOpen: true)
        let rightUpdate = ContinuousClock.now
        let bothOutside = NotchAudioNotice(id: rightNotice.id, kind: .airPods, displayName: rightNotice.displayName,
                                           placement: .init(left: true, right: true),
                                           previousPlacement: .init(left: false, right: true))
        controller.updateAudioEvent(bothOutside)
        try? await Task.sleep(until: rightUpdate.advanced(by: .milliseconds(45)), clock: .continuous)
        let rightStayedUp = await verifyPlacement("22_right_stays_lifted", leftLifted: nil, rightLifted: true, lidOpen: true)
        try? await Task.sleep(until: rightUpdate.advanced(by: .milliseconds(440)), clock: .continuous)
        let bothFromRight = await verifyPlacement("23_both_lifted_from_right", leftLifted: true, rightLifted: true, lidOpen: true)
        let rightKeptStart = rightShownAt != nil && controller.audioShownAt == rightShownAt && model.audioDetailsRevealed

        func waitForAudioDismissal() async -> Bool {
            let deadline = ContinuousClock.now.advanced(by: .milliseconds(3200))
            while model.phase == .audioConnection, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(40))
            }
            return model.phase == .collapsed && model.audioNotice == nil
        }

        var lateReturnsVerified = false
        let originalDismissed = await waitForAudioDismissal()
        let metadata = NotchAudioNotice(id: bothOutside.id, kind: .airPods, displayName: bothOutside.displayName,
                                        battery: .init(leftPercent: 64, rightPercent: 57), placement: bothOutside.placement)
        if originalDismissed,
           let leftReturn = metadata.confirmingInsertion(.init(left: false)),
           let rightReturn = leftReturn.confirmingInsertion(.init(right: false)) {
            controller.updateAudioEvent(metadata)
            try? await Task.sleep(for: .milliseconds(350))
            let metadataStayedClosed = model.phase == .collapsed && model.audioNotice == nil
            await capture("24_metadata_stays_closed")

            let leftReturnAt = ContinuousClock.now
            controller.updateAudioEvent(leftReturn)
            model.audioWingWidth = clearWing
            let leftReturnShownAt = controller.audioShownAt
            let leftReopened = model.phase == .audioConnection && model.audioNotice == leftReturn
                && leftReturnShownAt != nil && leftReturnShownAt != rightShownAt
            try? await Task.sleep(until: leftReturnAt.advanced(by: .milliseconds(520)), clock: .continuous)
            let reopenedLeftPose = await verifyPlacement("25_left_returns_after_dismissal", leftLifted: false,
                                                         rightLifted: true, lidOpen: true)
            try? await Task.sleep(until: leftReturnAt.advanced(by: .milliseconds(660)), clock: .continuous)
            let firstHeld = model.phase == .audioConnection && model.audioNotice == leftReturn
                && controller.audioShownAt == leftReturnShownAt
            let firstDismissed = await waitForAudioDismissal()
            // Let the second return occur beyond the ordinary 2.8-second connection window.
            try? await Task.sleep(until: leftReturnAt.advanced(by: .milliseconds(3200)), clock: .continuous)

            let rightReturnAt = ContinuousClock.now
            controller.updateAudioEvent(rightReturn)
            model.audioWingWidth = clearWing
            let rightReturnShownAt = controller.audioShownAt
            let rightReopened = model.phase == .audioConnection && model.audioNotice == rightReturn
                && rightReturnShownAt != nil && rightReturnShownAt != leftReturnShownAt
            controller.removeAudioEvent(id: rightReturn.id)
            let survivedRemoval = model.phase == .audioConnection && model.audioNotice == rightReturn
            try? await Task.sleep(until: rightReturnAt.advanced(by: .milliseconds(720)), clock: .continuous)
            let secondHeld = model.phase == .audioConnection && model.audioNotice == rightReturn
                && controller.audioShownAt == rightReturnShownAt
            let reopenedRightPose = await verifyPlacement("26_right_returns_then_disconnects", leftLifted: false,
                                                          rightLifted: false, lidOpen: false)
            let secondDismissed = await waitForAudioDismissal()

            // Verify rapid left-then-right return plays continuously in sequence without interrupting left.
            let rapidBase = NotchAudioNotice(id: "bench-rapid-return", kind: .airPods, displayName: "AirPods Pro",
                                             battery: .init(leftPercent: 80, rightPercent: 84, casePercent: 52),
                                             placement: .init(left: true, right: true))
            var rapidSequentialVerified = false
            var midDisconnectContinuousVerified = false
            if let rapidLeft = rapidBase.confirmingInsertion(.init(left: false)),
               let rapidRight = rapidLeft.confirmingInsertion(.init(right: false)) {
                let rapidStart = ContinuousClock.now
                controller.updateAudioEvent(rapidLeft)
                model.audioWingWidth = clearWing
                let rapidShownAt = controller.audioShownAt
                try? await Task.sleep(until: rapidStart.advanced(by: .milliseconds(60)), clock: .continuous)
                controller.updateAudioEvent(rapidRight)
                let rapidKeptCard = model.phase == .audioConnection && controller.audioShownAt == rapidShownAt
                // At 340ms: left has descended into the case while right is still visibly lifted (not interrupted).
                try? await Task.sleep(until: rapidStart.advanced(by: .milliseconds(340)), clock: .continuous)
                let midSequentialPose = await verifyPlacement(
                    "27_rapid_return_left_first",
                    leftLifted: systemReduceMotion ? false : false,
                    rightLifted: systemReduceMotion ? false : true,
                    lidOpen: !systemReduceMotion
                )
                // After right descends and lid shuts (~1060ms), both ears are seated with lid closed.
                try? await Task.sleep(until: rapidStart.advanced(by: .milliseconds(1060)), clock: .continuous)
                let rapidFinalPose = await verifyPlacement(
                    "28_rapid_return_both_closed",
                    leftLifted: false,
                    rightLifted: false,
                    lidOpen: false
                )
                let rapidDismissed = await waitForAudioDismissal()
                rapidSequentialVerified = rapidKeptCard && midSequentialPose && rapidFinalPose && rapidDismissed
                log("AUDIO_RAPID_RETURN keptCard=\(rapidKeptCard) leftFirst=\(midSequentialPose) bothClosed=\(rapidFinalPose) dismissed=\(rapidDismissed)")

                // Verify HAL disconnect after left returns (>750ms) does not collapse the card before right arrives.
                let graceBase = NotchAudioNotice(id: "bench-grace-return", kind: .airPods, displayName: "AirPods Pro",
                                                 battery: rapidBase.battery, placement: .init(left: true, right: true))
                if let graceLeft = graceBase.confirmingInsertion(.init(left: false)),
                   let graceRight = graceLeft.confirmingInsertion(.init(right: false)) {
                    let graceStart = ContinuousClock.now
                    controller.updateAudioEvent(graceLeft)
                    model.audioWingWidth = clearWing
                    let graceShownAt = controller.audioShownAt
                    try? await Task.sleep(until: graceStart.advanced(by: .milliseconds(850)), clock: .continuous)
                    controller.removeAudioEvent(id: graceLeft.id)
                    let survivedMidReturnDisconnect = model.phase == .audioConnection && controller.audioShownAt == graceShownAt
                    try? await Task.sleep(until: graceStart.advanced(by: .milliseconds(1050)), clock: .continuous)
                    controller.updateAudioEvent(graceRight)
                    let sameCardReceivedRight = model.phase == .audioConnection && controller.audioShownAt == graceShownAt
                        && model.audioNotice == graceRight
                    try? await Task.sleep(until: graceStart.advanced(by: .milliseconds(1760)), clock: .continuous)
                    let graceFinalPose = await verifyPlacement(
                        "29_grace_return_both_closed",
                        leftLifted: false,
                        rightLifted: false,
                        lidOpen: false
                    )
                    let graceDismissed = await waitForAudioDismissal()
                    midDisconnectContinuousVerified = survivedMidReturnDisconnect && sameCardReceivedRight
                        && graceFinalPose && graceDismissed
                    log("AUDIO_GRACE_RETURN survivedDisconnect=\(survivedMidReturnDisconnect) sameCard=\(sameCardReceivedRight) bothClosed=\(graceFinalPose) dismissed=\(graceDismissed)")
                }
            }

            lateReturnsVerified = [metadataStayedClosed, leftReopened, reopenedLeftPose, firstHeld, firstDismissed,
                                   rightReopened, survivedRemoval, reopenedRightPose, secondHeld, secondDismissed,
                                   rapidSequentialVerified, midDisconnectContinuousVerified].allSatisfy { $0 }
            log("AUDIO_CASE_RETURN metadataStayedClosed=\(metadataStayedClosed) leftReopened=\(leftReopened) leftPose=\(reopenedLeftPose) firstHeld=\(firstHeld) firstDismissed=\(firstDismissed) rightReopened=\(rightReopened) survivedRemoval=\(survivedRemoval) rightPose=\(reopenedRightPose) secondHeld=\(secondHeld) secondDismissed=\(secondDismissed) rapidSequential=\(rapidSequentialVerified) graceContinuous=\(midDisconnectContinuousVerified)")
        } else {
            log("AUDIO_CASE_RETURN originalDismissed=\(originalDismissed) missing return transition")
        }

        let placementVerified = [leftOnly, leftStayedUp, bothFromLeft, lidWaitedForReturn, bothReturned, unknownPose,
                                 reducedPose, rightOnly, rightStayedUp, bothFromRight, rightKeptStart,
                                 lateReturnsVerified].allSatisfy { $0 }
        let checks = [beganCollapsed, beganWithExpectedReveal, wide, centered, updatedInPlace, updatedReadout, keptDeadline,
                      belowNotch, lateUpdateIgnored, variantsVerified, placementVerified]
        log("AUDIO_RESIDENT collapsed=\(beganCollapsed) reveal=\(beganWithExpectedReveal) wide=\(wide) centered=\(centered) metadata=\(updatedInPlace && updatedReadout) originalDeadline=\(keptDeadline) crowded=\(belowNotch) lateUpdateIgnored=\(lateUpdateIgnored) variants=\(variantsVerified) placement=\(placementVerified) systemReducedMotion=\(systemReduceMotion)")
        return !checks.contains(false)
    }

    func verifyRestingNotch(_ controller: NotchIslandController) async -> Bool {
        guard let view = controller.panelContentViewForBench, let window = view.window, let screen = window.screen,
              let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea else { return false }
        let savedCapsLock = controller.model.isCapsLockActive
        defer { controller.model.isCapsLockActive = savedCapsLock }
        let now = Date()
        let event = CalendarEventSummary(id: "bench-symmetry", title: "Test", startDate: now.addingTimeInterval(-600),
                                         endDate: now.addingTimeInterval(3600), isAllDay: false, calendarTitle: "Test",
                                         colorRed: 0.24, colorGreen: 0.58, colorBlue: 0.98)
        let cases = [("idle", false, false, false), ("countdown", true, false, false), ("focus", false, true, false),
                     ("caps", false, false, true), ("both", true, true, false)]
        var verified = true
        for (name, schedule, focus, caps) in cases {
            controller.injectBenchSampleData(focusActive: focus, sampleEvents: schedule ? [event] : [])
            controller.model.isCapsLockActive = caps
            for hover in [false, true] {
                if hover { controller.previewHoverPeek() } else { controller.previewCollapse() }
                try? await Task.sleep(for: .milliseconds(450))
                let state = name + (hover ? "_hover" : "_collapsed")
                view.layoutSubtreeIfNeeded()
                guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return false }
                view.cacheDisplay(in: view.bounds, to: rep)
                let scale = CGFloat(rep.pixelsWide) / view.bounds.width
                // Halfway down the hardware menu bar the peninsula has two straight walls.
                let row = Int(left.height * scale / 2)
                let xs = (0..<rep.pixelsWide).filter { (rep.colorAt(x: $0, y: row)?.alphaComponent ?? 0) >= 0.9 }
                guard let first = xs.first, let last = xs.last else {
                    log("NOTCH_WINGS \(state) missing rendered body")
                    return false
                }
                let leftPixels = (left.maxX - window.frame.minX) * scale - CGFloat(first)
                let rightPixels = CGFloat(last + 1) - (right.minX - window.frame.minX) * scale
                let phase: NotchIslandPhase = hover ? .hoverPeek : .collapsed
                let ok = controller.model.phase == phase && controller.model.hasLeftEarContent == schedule
                    && controller.model.hasRightEarContent == (focus || caps)
                    && min(leftPixels, rightPixels) >= -1 && abs(leftPixels - rightPixels) <= 1
                verified = verified && ok
                log("NOTCH_WINGS \(state) leftPx=\(leftPixels) rightPx=\(rightPixels) verified=\(ok)")
                captureViewSnapshot(view, filename: "notch_symmetry_\(state).png")
            }
        }
        return verified
    }

    func verifyMenuBarReadouts(_ hooks: FeatureHooks) async -> (Bool, String) {
        let previousVitals = appState.vitals
        let previousPrefs = appState.prefs
        let previousSettings = appState.showSettings
        let previousSection = appState.selectedSettingsSection
        defer {
            appState.vitals = previousVitals
            appState.prefs = previousPrefs
            appState.selectedSettingsSection = previousSection
            appState.showSettings = previousSettings
        }
        var prefs = previousPrefs
        prefs.menuBarDotOnly = false
        prefs.showMenuBarCPU = true
        prefs.showMenuBarMemory = true
        prefs.showMenuBarGPU = false
        prefs.showMenuBarBattery = true
        prefs.showMenuBarPowerWatts = false
        prefs.showMenuBarTemp = false
        prefs.showMenuBarFanRPM = false
        appState.prefs = prefs
        appState.showSettings = true
        appState.selectedSettingsSection = .menuBar
        try? await Task.sleep(for: .milliseconds(400))
        guard let button = hooks.statusBarButton(),
              let window = hooks.settingsWindowProvider() else {
            return (false, "missing menu bar button or settings window")
        }

        var widths: [CGFloat] = []
        var positions: [CGFloat] = []
        for n in [9, 10, 99, 100, 9] {
            let sample = SystemVitals(
                timestamp: .now, cpuTotalPercent: Double(n), cpuUserPercent: Double(n), cpuSystemPercent: 0,
                load1: 0, load5: 0, load15: 0, logicalCores: 8,
                memoryTotalBytes: 100, memoryUsedBytes: UInt64(n), memoryAppBytes: 0,
                memoryWiredBytes: 0, memoryCompressedBytes: 0, memoryCachedBytes: 0, swapUsedBytes: 0,
                swapTotalBytes: 0, memoryPressure: n == 100 ? .critical : .normal,
                diskTotalBytes: 100, diskFreeBytes: 50, diskImportantFreeBytes: 50, diskMountPath: "/",
                netRxBytesPerSec: 0, netTxBytesPerSec: 0, uptimeSeconds: 600
            )
            let cpu = "\(appState.t("settings.menubar.cpu")) \(n)%"
            let memory = "\(appState.t("settings.menubar.memory")) \(n)%"
            // A live sampler may publish between frames. Measure frames displaying the requested sample.
            var frames = 0
            for _ in 0..<24 {
                if appState.vitals != sample { appState.vitals = sample }
                try? await Task.sleep(for: .milliseconds(15))
                guard let help = button.accessibilityHelp(), help.contains(cpu), help.contains(memory) else { continue }
                guard appState.showSettings, window.isVisible,
                      let width = button.image?.size.width, width > 0 else { return (false, "settings closed or missing readout") }
                widths.append(width)
                positions.append(window.frame.minX)
                frames += 1
                if frames == 8 { break }
            }
            guard frames == 8 else { return (false, "readouts did not update to \(n)%") }
            if n == 100, captureDirectory != nil {
                captureViewSnapshot(button, filename: "02c_menubar_readouts.png")
                await captureWindowSnapshot(window, filename: "02d_menubar_settings.png")
            }
        }
        let widthDelta = widths.max()! - widths.min()!
        let xDelta = positions.max()! - positions.min()!
        let passed = widthDelta == 0 && xDelta <= 1 / window.backingScaleFactor
        return (passed, "samples=9,10,99,100,9 frames=\(widths.count) imageWidth=\(widths[0]) widthDelta=\(widthDelta) settingsXDelta=\(xDelta) verified=\(passed)")
    }

    func waitForShelfScan(_ hooks: FeatureHooks) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(6))
        while !hooks.shelfScanFinished(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(25))
        }
        return hooks.shelfScanFinished()
    }

    func waitForShelfRelease(_ hooks: FeatureHooks) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        while hooks.overflowPanelViewProvider() != nil, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(12))
        }
        return hooks.overflowPanelViewProvider() == nil
    }

    func sampleShelfDismissal(_ view: NSView, timeout: Duration = .milliseconds(350)) async -> (Float, CGFloat)? {
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline, view.window != nil {
            if let live = view.layer?.presentation(), live.opacity > 0.2, live.opacity < 0.9,
               reduced || live.transform.m11 < 0.998 {
                return (live.opacity, live.transform.m11)
            }
            try? await Task.sleep(for: .milliseconds(8))
        }
        return nil
    }

    func verifyShelfMotion(_ hooks: FeatureHooks) async -> (Bool, String) {
        let saved = appState.prefs
        defer { appState.prefs = saved }
        appState.prefs.menuBarShelfMode = .bartenderBar
        // The previous scenario may have initiated a close during cleanup.
        if hooks.overflowPanelViewProvider() != nil, !(await waitForShelfRelease(hooks)) {
            hooks.toggleOverflowBar()
            guard await waitForShelfRelease(hooks) else { return (false, "previous shelf still visible") }
        }
        appState.prefs.menuBarOverflowIdleSeconds = 0
        hooks.toggleOverflowBar()
        try? await Task.sleep(for: .milliseconds(500))
        guard await waitForShelfScan(hooks), let view = hooks.overflowPanelViewProvider(), let window = view.window else { return (false, "missing shelf or unfinished scan") }

        var filter: SCContentFilter?
        if captureDirectory != nil, CGPreflightScreenCaptureAccess(),
           let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true),
           let target = content.windows.first(where: { $0.windowID == UInt32(window.windowNumber) }) {
            filter = SCContentFilter(desktopIndependentWindow: target)
        }
        func captureFrame(_ name: String) async {
            guard let filter, let dir = captureDirectory else { return }
            let config = SCStreamConfiguration()
            config.width = Int((window.frame.width * window.backingScaleFactor).rounded())
            config.height = Int((window.frame.height * window.backingScaleFactor).rounded())
            config.ignoreShadowsSingleWindow = true
            config.showsCursor = false
            guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config),
                  let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return }
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? png.write(to: dir.appendingPathComponent(name + ".png"))
        }
        hooks.toggleOverflowBar()
        guard let (alpha, scale) = await sampleShelfDismissal(view) else { return (false, "toggle skipped visible exit") }
        hooks.toggleOverflowBar()
        try? await Task.sleep(for: .milliseconds(350))
        guard hooks.overflowPanelViewProvider() === view, view.window === window, !window.ignoresMouseEvents,
              (view.layer?.presentation()?.opacity ?? 0) >= 0.99 else { return (false, "reopening lost the live shelf") }

        guard await waitForShelfScan(hooks) else { return (false, "reopened shelf did not finish scanning") }
        await captureFrame("shelf_open")
        window.cancelOperation(nil)
        guard await sampleShelfDismissal(view) != nil else { return (false, "Escape skipped visible exit") }
        await captureFrame("shelf_closing")
        guard await waitForShelfRelease(hooks) else { return (false, "Escape did not release") }
        hooks.toggleOverflowBar()
        try? await Task.sleep(for: .milliseconds(400))
        guard await waitForShelfScan(hooks), let next = hooks.overflowPanelViewProvider(), let nextWindow = next.window else {
            return (false, "missing reopened shelf")
        }
        guard nextWindow.contentView != nil else { return (false, "missing shelf content") }
        let app = AXUIElementCreateApplication(getpid())
        func findButton(_ element: AXUIElement, depth: Int) -> AXUIElement? {
            var value: CFTypeRef?
            AXUIElementCopyAttributeValue(element, kAXIdentifierAttribute as CFString, &value)
            if value as? String == "SaumOverflowClose" { return element }
            guard depth < 18, AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success,
                  let children = value as? [AXUIElement] else { return nil }
            for child in children { if let button = findButton(child, depth: depth + 1) { return button } }
            return nil
        }
        var windows: CFTypeRef?
        AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windows)
        let button = (windows as? [AXUIElement] ?? []).compactMap { window -> AXUIElement? in
            var identifier: CFTypeRef?
            AXUIElementCopyAttributeValue(window, kAXIdentifierAttribute as CFString, &identifier)
            return identifier as? String == "SaumOverflowBar" ? findButton(window, depth: 0) : nil
        }.first
        guard let button, AXUIElementPerformAction(button, kAXPressAction as CFString) == .success else {
            return (false, "edge button missing or refused accessibility press")
        }
        guard await sampleShelfDismissal(next) != nil, await waitForShelfRelease(hooks) else { return (false, "edge button skipped visible exit") }
        return (true, "toggleAlpha=\(alpha) toggleScale=\(scale) reversalSameWindow=true escape=true edgeButton=true")
    }

    func verifyShelfIdle(_ hooks: FeatureHooks) async -> (Bool, String) {
        let saved = appState.prefs
        if hooks.overflowPanelViewProvider() != nil { hooks.toggleOverflowBar() }
        defer {
            hooks.setShelfBenchPointer(nil)
            if hooks.overflowPanelViewProvider() != nil { hooks.toggleOverflowBar() }
            appState.prefs = saved
        }
        appState.prefs.menuBarShelfMode = .bartenderBar
        appState.prefs.menuBarOverflowIdleSeconds = 0
        hooks.toggleOverflowBar()
        try? await Task.sleep(for: .milliseconds(500))
        guard await waitForShelfScan(hooks), let window = hooks.overflowPanelViewProvider()?.window else {
            return (false, "missing shelf or unfinished scan")
        }
        let anchoredFrame = window.frame
        let inside = NSPoint(x: anchoredFrame.midX, y: anchoredFrame.midY)
        let outside = NSPoint(x: anchoredFrame.midX, y: anchoredFrame.minY - 10)
        hooks.setShelfBenchPointer(outside)
        appState.prefs.menuBarOverflowIdleSeconds = 0.65
        try? await Task.sleep(for: .milliseconds(100))
        hooks.setShelfBenchPointer(inside)
        try? await Task.sleep(for: .milliseconds(900))
        guard hooks.overflowPanelViewProvider()?.window === window, window.frame == anchoredFrame else { return (false, "closed or moved under stationary pointer") }
        hooks.setShelfBenchPointer(outside)
        try? await Task.sleep(for: .milliseconds(150))
        guard hooks.overflowPanelViewProvider()?.window === window, window.frame == anchoredFrame else { return (false, "closed or moved before grace period") }
        guard let idleView = hooks.overflowPanelViewProvider(), await sampleShelfDismissal(idleView, timeout: .seconds(1)) != nil,
              await waitForShelfRelease(hooks) else { return (false, "idle exit skipped animation or release") }
        appState.prefs.menuBarOverflowIdleSeconds = 0
        hooks.toggleOverflowBar()
        try? await Task.sleep(for: .milliseconds(900))
        return (hooks.overflowPanelViewProvider() != nil, "hoverHeld=true exitDelay=true manualReopen=true")
    }

    func verifyMenuBarAppearance(_ hooks: FeatureHooks) async -> (Bool, String) {
        let savedPrefs = appState.prefs
        let savedSection = appState.selectedSettingsSection
        let savedSettings = appState.showSettings
        let savedLang = appState.language
        defer {
            appState.prefs = savedPrefs
            appState.selectedSettingsSection = savedSection
            appState.showSettings = savedSettings
            appState.language = savedLang
        }
        var prefs = savedPrefs
        prefs.showMenuBarCPU = true
        prefs.showMenuBarMemory = true
        prefs.showMenuBarGPU = true
        prefs.showMenuBarBattery = false
        prefs.showMenuBarPowerWatts = false
        prefs.showMenuBarTemp = false
        prefs.showMenuBarFanRPM = false
        prefs.menuBarDotOnly = false
        prefs.menuBarIcons = .init()
        appState.prefs = prefs
        appState.language = .zhHans
        appState.showSettings = true
        appState.selectedSettingsSection = .appearance
        try? await Task.sleep(for: .milliseconds(450))
        guard let button = hooks.statusBarButton(),
              let window = hooks.settingsWindowProvider(),
              let root = window.contentView else {
            return (false, "missing appearance window")
        }
        func findPickers(in view: NSView) -> [NSControl] {
            if let control = view as? NSControl, control.accessibilityIdentifier().hasPrefix("appearance.") { return [control] }
            return view.subviews.flatMap { findPickers(in: $0) }
        }
        // Enable the optional GPU reading through its normal sampling path before measuring geometry.
        let gpuDeadline = ContinuousClock.now.advanced(by: .seconds(6))
        while appState.vitals?.gpuUtilizationPercent == nil, ContinuousClock.now < gpuDeadline {
            try? await Task.sleep(for: .milliseconds(150))
        }
        let gpuSample = appState.vitals?.gpuUtilizationPercent
        let controls = findPickers(in: root)
        var selected = 0
        // Changing the visible readings on entry can reposition a window.
        // Measure style changes after the new status item's anchor has settled.
        var previousFrame = window.frame
        var previousWidth = button.image?.size.width
        var stableFrames = 0
        for _ in 0..<35 {
            try? await Task.sleep(for: .milliseconds(50))
            let width = button.image?.size.width
            if window.frame == previousFrame, width == previousWidth { stableFrames += 1 } else { stableFrames = 0 }
            previousFrame = window.frame
            previousWidth = width
            if stableFrames >= 8 { break }
        }
        guard stableFrames >= 8 else { return (false, "initial status item anchor did not settle") }
        let originalX = window.frame.minX
        for metric in MenuBarMetric.allCases {
            guard let control = controls.first(where: { $0.accessibilityIdentifier() == "appearance." + metric.rawValue }) else {
                return (false, "missing title or icon in picker for \(metric)")
            }
            let sample = MenuBarReading.example(for: metric)
            for scale: CGFloat in [1, 2] {
                let images = metric.icons.compactMap {
                    MenuBarRenderer.specimen(sample.item(icon: $0), scale: scale).tiffRepresentation
                }
                guard Set(images).count == metric.icons.count else { return (false, "indistinct \(metric) at \(scale)x") }
            }
            for index in metric.icons.indices {
                let prior = button.image
                if let menu = control as? NSPopUpButton, let item = menu.item(at: index), item.image != nil, !item.title.isEmpty {
                    menu.selectItem(at: index)
                } else if let segments = control as? NSSegmentedControl, segments.image(forSegment: index) != nil, segments.label(forSegment: index) != nil {
                    segments.selectedSegment = index
                } else {
                    return (false, "missing artwork or label: \(metric) at \(index)")
                }
                _ = control.sendAction(control.action, to: control.target)
                try? await Task.sleep(for: .milliseconds(50))
                guard appState.prefs.menuBarIcons[metric] == metric.icons[index], window.isVisible,
                      abs(window.frame.minX - originalX) <= 1 / window.backingScaleFactor else {
                    return (false, "metric=\(metric) index=\(index) stored=\(appState.prefs.menuBarIcons[metric]) visible=\(window.isVisible) xDelta=\(window.frame.minX - originalX)")
                }
                if index > 0, metric == .cpu || metric == .memory || (metric == .gpu && gpuSample != nil), button.image === prior {
                    return (false, "status item did not update for \(metric)")
                }
                selected += 1
            }
        }
        if captureDirectory != nil {
            let priorWindowAppearance = window.appearance
            defer {
                window.appearance = priorWindowAppearance
            }
            appState.prefs.menuBarIcons[.cpu] = .cpuLabel
            appState.prefs.menuBarIcons[.memory] = .ramLabel
            appState.prefs.menuBarIcons[.gpu] = .gpuLabel
            window.appearance = NSAppearance(named: .aqua)
            try? await Task.sleep(for: .milliseconds(200))
            await captureWindowSnapshot(window, filename: "appearance_zh.png")
            appState.prefs.menuBarIcons[.cpu] = .cpuBadge
            appState.prefs.menuBarIcons[.memory] = .ramBadge
            appState.language = .en
            window.appearance = NSAppearance(named: .darkAqua)
            try? await Task.sleep(for: .milliseconds(250))
            await captureWindowSnapshot(window, filename: "appearance_en.png")
        }
        return (true, "pickers=\(MenuBarMetric.allCases.count) gpu=\(gpuSample.map { String(format: "%.0f%%", $0) } ?? "unavailable") selections=\(selected) distinctAt1xAnd2x=true fixedWindow=true")
    }

}
