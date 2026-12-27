import AppKit
import SaumCore

/// Coordinates V1 interactive screenshot capture, annotation overlay, and fly-in stowing into Notch Drop Shelf.
/// Architecture: owns active capture controllers and pinned panels while feature implementations own their UI.
/// Troubleshooting: tearDown detaches callbacks before cancelling capture sessions to prevent stale UI re-entry.
@MainActor
final class ScreenshotCoordinator {
    private var activeOverlay: ScreenshotOverlayWindowController?
    private var activeRecordingHUD: ScreenRecordingHUDController?
    private var activeScrollingHUD: ScrollingCaptureHUDController?
    private var isCapturing = false
    private var captureTask: Task<Void, Never>?
    private var pinnedPanels: [UUID: ScreenshotPinWindowController] = [:]
    private var ocrResultPanel: ScreenshotOCRResultPanel?

    func canTerminate() -> Bool {
        activeRecordingHUD?.canTerminate() ?? true
    }

    @MainActor
    func cleanupRecordingForTermination() async {
        guard let recorder = activeRecordingHUD else { return }
        await recorder.discardRecordingForTermination()
        if activeRecordingHUD === recorder {
            activeRecordingHUD = nil
        }
    }

    func makeRecordingHUD() -> ScreenRecordingHUDController {
        let hud = ScreenRecordingHUDController()
        hud.onFinished = { [weak self, weak hud] in
            if self?.activeRecordingHUD === hud { self?.activeRecordingHUD = nil }
        }
        return hud
    }

    func makeScrollingHUD() -> ScrollingCaptureHUDController {
        let hud = ScrollingCaptureHUDController()
        hud.onFinished = { [weak self, weak hud] in
            if self?.activeScrollingHUD === hud { self?.activeScrollingHUD = nil }
        }
        return hud
    }

    func tearDown() {
        let pins = Array(pinnedPanels.values)
        for pin in pins { pin.close() }
        pinnedPanels.removeAll()
        ocrResultPanel?.close()
        ocrResultPanel = nil
        captureTask?.cancel()
        captureTask = nil
        activeOverlay?.dismiss()
        activeOverlay = nil
        activeRecordingHUD?.onFinished = nil
        activeRecordingHUD?.cancelRecording()
        activeRecordingHUD = nil
        activeScrollingHUD?.onFinished = nil
        activeScrollingHUD?.cancel()
        activeScrollingHUD = nil
        isCapturing = false
    }

    func startCapture(
        language: AppLanguage,
        notchController: NotchIslandController?,
        capturesSystemAudio: Bool? = nil,
        onSystemAudioPreferenceChanged: ((Bool) -> Void)? = nil,
        onPermissionDenied: @escaping @MainActor () -> Void,
        onColorPicked: ((String, PickedPixelColor) -> Void)? = nil,
        onOCRRecognized: ((String) -> Void)? = nil
    ) {
        if let recorder = activeRecordingHUD, recorder.isActive {
            recorder.stopRecording()
            return
        }
        if let scroller = activeScrollingHUD, scroller.isActive {
            scroller.finishAndCopy()
            return
        }
        guard !isCapturing else {
            return
        }

        if let existing = activeOverlay {
            guard !existing.isSaving else {
                return
            }
            let activeDisplayID = existing.capturedDisplayID
            let targetScreen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
                ?? NSScreen.main
                ?? NSScreen.screens.first
            let targetDisplayID = targetScreen.flatMap(ScreenshotCaptureSession.displayID(for:))
            let shouldRecaptureOnOtherDisplay = activeDisplayID != nil
                && targetDisplayID != nil
                && activeDisplayID != targetDisplayID

            existing.dismiss()
            activeOverlay = nil
            if !shouldRecaptureOnOtherDisplay {
                return
            }
        }

        isCapturing = true

        captureTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isCapturing = false }

            do {
                let session = try await ScreenshotCaptureSession.captureAllDisplays()
                guard !Task.isCancelled else { return }
                let overlay = ScreenshotOverlayWindowController()
                self.activeOverlay = overlay

                overlay.onConfirmStow = { [weak self, weak notchController] pngData, image, sourceRect in
                    self?.activeOverlay = nil
                    if let notchController {
                        let sourceScreen = NSScreen.screens.first(where: { $0.frame.intersects(sourceRect) })
                            ?? NSScreen.main
                            ?? NSScreen.screens.first
                        let targetRect = notchController.screenshotFlyInTargetRect(forScreen: sourceScreen)
                        ScreenshotFlyInAnimator.animateFlyIn(
                            image: image,
                            from: sourceRect,
                            to: targetRect
                        ) { [weak notchController] in
                            notchController?.ingestScreenshotData(pngData, image: image)
                        }
                    }
                }
                overlay.onCopyOnly = { [weak self] _, image, sourceRect in
                    self?.activeOverlay = nil
                    ScreenshotFlyInAnimator.animateFlyInToLiveCursor(image: image, from: sourceRect)
                }
                overlay.onSaveComplete = { [weak self] in
                    self?.activeOverlay = nil
                }
                overlay.onCancel = { [weak self] in
                    self?.activeOverlay = nil
                }
                overlay.onColorPicked = { [weak self] formatted, color in
                    self?.activeOverlay = nil
                    onColorPicked?(formatted, color)
                }
                overlay.onPin = { [weak self] image, rect in
                    guard let self else { return }
                    self.activeOverlay = nil
                    let identifier = UUID()
                    let pin = ScreenshotPinWindowController()
                    pin.onClose = { [weak self] in self?.pinnedPanels[identifier] = nil }
                    self.pinnedPanels[identifier] = pin
                    pin.present(image: image, at: rect, language: language)
                }
                overlay.onOCRResult = { [weak self] result, rect in
                    guard let self else { return }
                    self.activeOverlay = nil
                    self.ocrResultPanel?.close()
                    let card = ScreenshotOCRResultPanel()
                    card.onClose = { [weak self, weak card] in
                        if self?.ocrResultPanel === card { self?.ocrResultPanel = nil }
                    }
                    self.ocrResultPanel = card
                    card.present(result: result, near: rect, language: language)
                }
                overlay.onStartRecording = { [weak self] region in
                    guard let self else { return }
                    self.activeOverlay = nil
                    let hud = self.makeRecordingHUD()
                    if let notchController, notchController.isSurfaceActive,
                       notchController.appState.hasHardwareNotchScreen,
                       notchController.appState.prefs.notchDropShelfEnabled {
                        hud.onStowRecording = { [weak notchController] url in
                            guard let notchController else { return }
                            notchController.handleDroppedFiles([url], fromDragDrop: false)
                        }
                    }
                    self.activeRecordingHUD = hud
                    let initialAudio = capturesSystemAudio
                        ?? notchController?.appState.prefs.screenRecordingCapturesSystemAudio
                        ?? true
                    if let onSystemAudioPreferenceChanged {
                        hud.onSystemAudioPreferenceChanged = onSystemAudioPreferenceChanged
                    } else if let notchController {
                        hud.onSystemAudioPreferenceChanged = { [weak notchController] enabled in
                            notchController?.appState.prefs.screenRecordingCapturesSystemAudio = enabled
                        }
                    } else {
                        hud.onSystemAudioPreferenceChanged = nil
                    }
                    hud.start(region: region, language: language, capturesSystemAudio: initialAudio)
                }
                overlay.onStartScrollingCapture = { [weak self] region in
                    guard let self else { return }
                    self.activeOverlay = nil
                    let hud = self.makeScrollingHUD()
                    hud.onCompleteStow = { _, image, sourceRect in
                        ScreenshotFlyInAnimator.animateFlyInToLiveCursor(image: image, from: sourceRect)
                    }
                    self.activeScrollingHUD = hud
                    hud.start(region: region, language: language)
                }

                let canStow = notchController?.isSurfaceActive == true
                    && notchController?.appState.hasHardwareNotchScreen == true
                    && notchController?.appState.prefs.notchDropShelfEnabled == true
                overlay.present(session: session, language: language, isStowEnabled: canStow)
            } catch ScreenshotCaptureError.permissionDenied {
                guard !Task.isCancelled else { return }
                let hasRequestedPermission = UserDefaults.standard.bool(forKey: "screenshot.permission.requested")
                let alert = NSAlert()
                alert.messageText = L10n.string("screenshot.permission.required", language: language)
                alert.addButton(withTitle: L10n.string(
                    hasRequestedPermission ? "screenshot.action.open_settings" : "screenshot.permission.continue",
                    language: language
                ))
                alert.addButton(withTitle: L10n.string("common.cancel", language: language))
                if alert.runModal() == .alertFirstButtonReturn {
                    if hasRequestedPermission {
                        SystemActions.openScreenRecordingSettings()
                    } else {
                        UserDefaults.standard.set(true, forKey: "screenshot.permission.requested")
                        if CGRequestScreenCaptureAccess() {
                            Task { @MainActor [weak self] in
                                await Task.yield()
                                self?.startCapture(
                                    language: language,
                                    notchController: notchController,
                                    capturesSystemAudio: capturesSystemAudio,
                                    onSystemAudioPreferenceChanged: onSystemAudioPreferenceChanged,
                                    onPermissionDenied: onPermissionDenied,
                                    onColorPicked: onColorPicked,
                                    onOCRRecognized: onOCRRecognized
                                )
                            }
                        } else {
                            SystemActions.openScreenRecordingSettings()
                        }
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                let alert = NSAlert()
                alert.messageText = error.localizedDescription
                alert.addButton(withTitle: L10n.string("common.ok", language: language))
                alert.runModal()
            }
        }
    }
}
