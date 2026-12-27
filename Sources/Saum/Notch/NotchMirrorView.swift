import AppKit
import SwiftUI
@preconcurrency import AVFoundation
import SaumCore

/// Architecture: Presents camera session state and hosts the AppKit capture preview layer.
/// Geometry invariant: Preview content stays inside the rounded well below the notch header.
/// Lifecycle invariant: View appearance starts the session and disappearance stops it.
/// Troubleshooting: Check controller status, activeSession identity, and preview-layer mirroring in order.

struct NotchMirrorView: View {
    static let previewHeight: CGFloat = 176

    let controller: NotchMirrorSessionController
    let language: AppLanguage
    let notchWidth: CGFloat
    let notchHeight: CGFloat
    let hasHardwareNotch: Bool
    let earRadius: CGFloat
    let reduceMotion: Bool
    let isBenchMode: Bool
    let onOpenAgenda: () -> Void
    let onCollapse: () -> Void

    private var topBarHeight: CGFloat { hasHardwareNotch ? max(notchHeight, 32) : 30 }

    var body: some View {
        let well = RoundedRectangle(cornerRadius: SaumRadius.subcard, style: .continuous)
        VStack(spacing: 8) {
            header
                .frame(height: topBarHeight)
            previewContent
                .frame(maxWidth: .infinity)
                .frame(height: Self.previewHeight)
                .clipShape(well)
                .notchGlassInset(in: well)
        }
        .padding(.horizontal, earRadius + 12)
        .padding(.bottom, 12)
        .onAppear { controller.start(isBenchMode: isBenchMode) }
        .onDisappear { controller.stop() }
    }

    private var header: some View {
        HStack(spacing: 0) {
            HStack(spacing: 5) {
                Circle()
                    .fill(SaumPalette.cameraInUse.gradient)
                    .frame(width: 6, height: 6)
                    .opacity(controller.status == .running ? 1 : 0)
                    .accessibilityLabel(L10n.string("notch.privacy.dot.camera", language: language))
                    .accessibilityHidden(controller.status != .running)
                    .animation(
                        SaumMotion.Notch.adaptive(SaumMotion.Notch.micro, reduceMotion: reduceMotion),
                        value: controller.status == .running
                    )
                Image(systemName: "person.crop.rectangle")
                    .font(NotchType.caption)
                    .foregroundStyle(NotchInk.secondary)
                Text(verbatim: L10n.string("notch.mirror.title", language: language))
                    .font(NotchType.calloutTitle(for: language))
                    .foregroundStyle(NotchInk.primary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Spacer()
                .frame(width: hasHardwareNotch ? notchWidth + 16 : 8)

            HStack(spacing: 2) {
                Button(action: controller.toggleMirrored) {
                    Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                        .font(NotchType.caption)
                        .foregroundStyle(controller.isMirrored ? Color.accentColor : NotchInk.secondary)
                        .frame(width: 22, height: 22)
                        .notchControlChrome(in: Circle())
                        .frame(width: 24, height: 24)
                        .contentShape(Circle())
                }
                .buttonStyle(NotchTactileButtonStyle())
                .notchInsetFocus(in: Circle())
                .help(L10n.string("notch.mirror.flip_help", language: language))
                .accessibilityLabel(L10n.string("notch.mirror.flip_help", language: language))
                .accessibilityAddTraits(controller.isMirrored ? .isSelected : [])

                NotchCircleIconButton(
                    systemName: "calendar",
                    hitSize: 26,
                    helpText: L10n.string("notch.music.open_agenda", language: language),
                    action: onOpenAgenda
                )
                .notchInsetFocus(in: Circle())
                NotchCircleIconButton(
                    systemName: "chevron.up",
                    fontSize: 10,
                    hitSize: 26,
                    helpText: L10n.string("notch.action.collapse", language: language),
                    action: onCollapse
                )
                .notchInsetFocus(in: Circle())
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }
    @ViewBuilder
    private var previewContent: some View {
        switch controller.status {
        case .running:
            if let session = controller.activeSession {
                NotchMirrorPreview(controller: controller, session: session, isMirrored: controller.isMirrored)
            } else {
                statusMessage("notch.mirror.failed", symbol: "video.slash")
            }
        case .starting, .requestingPermission:
            VStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                    .tint(NotchInk.secondary)
                Text(verbatim: L10n.string(
                    controller.status == .starting
                        ? "notch.mirror.starting"
                        : "notch.mirror.requesting_permission",
                    language: language
                ))
                .font(NotchType.caption)
                .foregroundStyle(NotchInk.secondary)
            }
        case .permissionDenied:
            VStack(spacing: 7) {
                Image(systemName: "video.slash")
                    .font(NotchType.iconLarge)
                    .foregroundStyle(NotchInk.tertiary)
                Text(verbatim: L10n.string("notch.mirror.permission_denied", language: language))
                    .font(NotchType.caption)
                    .foregroundStyle(NotchInk.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, SaumSpace.content)
                HStack(spacing: SaumSpace.sm) {
                    actionButton("notch.mirror.open_settings", action: controller.openCameraPrivacySettings)
                    actionButton("notch.mirror.retry", action: { controller.start(isBenchMode: isBenchMode) })
                }
            }
        case .noCamera, .failed, .idle:
            VStack(spacing: 7) {
                Image(systemName: "video.slash")
                    .font(NotchType.iconLarge)
                    .foregroundStyle(NotchInk.tertiary)
                statusMessage(
                    controller.status == .failed ? "notch.mirror.failed" : "notch.mirror.no_camera",
                    symbol: nil
                )
                actionButton("notch.mirror.retry", action: { controller.start(isBenchMode: isBenchMode) })
            }
        }
    }

    private func statusMessage(_ key: String, symbol: String?) -> some View {
        HStack(spacing: 6) {
            if let symbol {
                Image(systemName: symbol)
            }
            Text(verbatim: L10n.string(key, language: language))
                .font(NotchType.caption)
                .lineLimit(1)
        }
        .foregroundStyle(NotchInk.secondary)
    }
    private func actionButton(_ key: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: L10n.string(key, language: language))
                .font(NotchType.captionSemibold)
                .foregroundStyle(NotchInk.primary)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.12))
                .notchGlassInset(in: Capsule(), fill: NotchSurface.tileFill)
                .clipShape(Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(NotchTactileButtonStyle())
        .notchInsetFocus(in: Capsule())
    }
}
private struct NotchMirrorPreview: NSViewRepresentable {
    let controller: NotchMirrorSessionController
    let session: AVCaptureSession
    let isMirrored: Bool

    func makeCoordinator() -> NotchMirrorSessionController { controller }

    func makeNSView(context: Context) -> NotchMirrorPreviewView {
        let view = NotchMirrorPreviewView()
        controller.bindPreviewLayer(view.previewLayer, to: session)
        view.isMirrored = isMirrored
        return view
    }
    func updateNSView(_ nsView: NotchMirrorPreviewView, context: Context) {
        controller.bindPreviewLayer(nsView.previewLayer, to: session)
        nsView.isMirrored = isMirrored
        nsView.updateMirroring()
    }

    static func dismantleNSView(_ nsView: NotchMirrorPreviewView, coordinator: NotchMirrorSessionController) {
        coordinator.unbindPreviewLayer(nsView.previewLayer)
    }
}
@MainActor
private final class NotchMirrorPreviewView: NSView {
    let previewLayer = AVCaptureVideoPreviewLayer()
    var isMirrored = true

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        previewLayer.videoGravity = .resizeAspectFill
        layer?.addSublayer(previewLayer)
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        previewLayer.frame = bounds
        CATransaction.commit()
        updateMirroring()
    }

    func updateMirroring() {
        guard let connection = previewLayer.connection else { return }
        connection.automaticallyAdjustsVideoMirroring = false
        if connection.isVideoMirroringSupported {
            connection.isVideoMirrored = isMirrored
        }
    }
}
