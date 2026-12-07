import AppKit
import SaumCore

/// Coordinates V1 interactive screenshot capture, annotation overlay, and fly-in stowing into Notch Drop Shelf.
@MainActor
final class ScreenshotCoordinator {
    private var activeOverlay: ScreenshotOverlayWindowController?
    private var activeRecordingHUD: ScreenRecordingHUDController?
    private var activeScrollingHUD: ScrollingCaptureHUDController?
    private var isCapturing = false

    func startCapture(
        language: AppLanguage,
        notchController: NotchIslandController?,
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
            let targetDisplayID = targetScreen.flatMap(Self.displayID(for:))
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

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isCapturing = false }

            do {
                let capture = try await ScreenshotCaptureSession.captureActiveDisplay()
                let overlay = ScreenshotOverlayWindowController()
                self.activeOverlay = overlay

                overlay.onConfirmStow = { [weak self, weak notchController] pngData, image, sourceRect in
                    self?.activeOverlay = nil
                    if let notchController {
                        let targetRect = notchController.screenshotFlyInTargetRect(forScreen: capture.screen)
                        ScreenshotFlyInAnimator.animateFlyIn(
                            image: image,
                            from: sourceRect,
                            to: targetRect
                        ) { [weak notchController] in
                            notchController?.ingestScreenshotData(pngData, image: image)
                        }
                    }
                }
                overlay.onCopyOnly = { [weak self] _, _ in
                    self?.activeOverlay = nil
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
                overlay.onOCRRecognized = { [weak self] text in
                    self?.activeOverlay = nil
                    onOCRRecognized?(text)
                }
                overlay.onStartRecording = { [weak self, weak notchController] region in
                    guard let self else { return }
                    self.activeOverlay = nil
                    let hud = ScreenRecordingHUDController()
                    hud.onRecordingSaved = { [weak notchController] url in
                        notchController?.handleDroppedFiles([url], fromDragDrop: false)
                    }
                    hud.onFinished = { [weak self] in
                        if self?.activeRecordingHUD === hud {
                            self?.activeRecordingHUD = nil
                        }
                    }
                    self.activeRecordingHUD = hud
                    hud.start(region: region, language: language)
                }
                overlay.onStartScrollingCapture = { [weak self, weak notchController] region in
                    guard let self else { return }
                    self.activeOverlay = nil
                    let hud = ScrollingCaptureHUDController()
                    hud.onCompleteStow = { [weak notchController] pngData, image, sourceRect in
                        if let notchController {
                            let targetRect = notchController.screenshotFlyInTargetRect(forScreen: capture.screen)
                            ScreenshotFlyInAnimator.animateFlyIn(
                                image: image,
                                from: sourceRect,
                                to: targetRect
                            ) { [weak notchController] in
                                notchController?.ingestScreenshotData(pngData, image: image)
                            }
                        }
                    }
                    hud.onFinished = { [weak self] in
                        if self?.activeScrollingHUD === hud {
                            self?.activeScrollingHUD = nil
                        }
                    }
                    self.activeScrollingHUD = hud
                    hud.start(region: region, language: language)
                }

                overlay.present(capture: capture, language: language)
            } catch ScreenshotCaptureError.permissionDenied {
                onPermissionDenied()
            } catch {
                // Ignore transient capture cancellation/errors cleanly.
            }
        }
    }

    private static func displayID(for screen: NSScreen) -> CGDirectDisplayID? {
        guard let screenNumber = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return nil
        }
        return CGDirectDisplayID(screenNumber.uint32Value)
    }
}
