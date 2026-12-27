import AppKit
import SwiftUI
import SaumCore

private struct NotchUSBMotionKey: EnvironmentKey {
    static let defaultValue: Bool? = nil
}

// The card publishes its resolved override. Standalone renderers inherit the system setting.
extension EnvironmentValues {
    var notchUSBReduceMotion: Bool {
        get { self[NotchUSBMotionKey.self] ?? accessibilityReduceMotion }
        set { self[NotchUSBMotionKey.self] = newValue }
    }
}

/// Architecture: Renders one USB connection notice with a shared glyph, status indicator, and optional usage meter.
/// Geometry invariant: Wing content subtracts earRadius before deciding whether localized status text fits.
/// Lifecycle invariant: The card observes model data and performs only explicit Finder activation on tap.
/// Troubleshooting: Check device kind, usbLayout, and usableWing before changing caption thresholds.

struct NotchUSBConnectionCardView: View {
    @Environment(\.self) private var environment
    let device: USBConnectionNotice
    let appState: AppState
    let model: NotchIslandModel
    let reduceMotion: Bool
    let previewMusic: Bool
    let earRadius: CGFloat
    var body: some View {
        usbConnectionCard(device)
            .environment(\.notchUSBReduceMotion, reduceMotion)
    }

    @ViewBuilder
    private func usageMeter(text: String, fraction: Double) -> some View {
        if fraction.isFinite, fraction > 0 {
            NotchUSBUsageMeter(text: text, fraction: min(1, fraction))
        } else {
            // The shared meter gives positive readings a minimum width. An empty drive needs a bare track.
            Text(text)
                .font(NotchType.captionRegular)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.bottom, 7)
                .overlay(alignment: .bottom) {
                    Capsule()
                        .fill(Color.white.opacity(SaumSeam.trackOpacity))
                        .frame(height: SaumSeam.compactHeight)
                        .accessibilityHidden(true)
                }
        }
    }

    func usbConnectionCard(_ device: USBConnectionNotice) -> some View {
        let title = device.name.isEmpty ? appState.t(device.kind == .storageConnected ? "notch.usb.storage" : "notch.usb.unnamed") : device.name
        let status: String = switch device.kind {
        case .accessory, .storageConnected, .displayConnected: appState.t("notch.usb.state.connected")
        case .volumeReady: appState.t("notch.usb.state.ready")
        case .disconnected, .displayDisconnected: appState.t("notch.usb.state.disconnected")
        case .ejected: appState.t("notch.usb.state.ejected")
        case .unsafeRemoval: appState.t("notch.usb.state.unsafe")
        }
        // Unified hardware glyph across all states of the same device (USB drive, USB-C cable, or display).
        let glyph = NotchUSBConnectionGlyph(notice: device)
        let indicator = Group {
            if device.kind == .storageConnected || device.isVolume {
                NotchUSBConfirmationGlyph(ready: device.isVolume)
            } else {
                let isAppleMobileConnected = device.kind == .accessory && device.category.isAppleMobileDevice
                let symbol = switch device.kind {
                case .accessory, .displayConnected: "link"
                case .ejected: "eject.circle.fill"
                case .unsafeRemoval: "exclamationmark.triangle.fill"
                default: "minus.circle"
                }
                let indicatorTint: Color = switch device.kind {
                case .unsafeRemoval: SaumPalette.warning
                case .displayConnected: SaumPalette.info
                case .accessory where isAppleMobileConnected: SaumPalette.info
                case .ejected: NotchInk.secondary
                default: NotchInk.tertiary
                }
                let image = Image(systemName: symbol).foregroundStyle(indicatorTint.gradient)
                if reduceMotion {
                    image
                } else {
                    image
                        .symbolEffect(.bounce.up, options: .nonRepeating, value: device.kind == .ejected)
                        .symbolEffect(.bounce, options: .nonRepeating, value: device.kind == .displayConnected || isAppleMobileConnected)
                }
            }
        }
        .font(NotchType.headline)
        let captionTint: Color = switch device.kind {
        case .unsafeRemoval: SaumPalette.warning
        case .volumeReady: NotchInk.primary
        default: NotchInk.secondary
        }
        let statusTransition: AnyTransition = reduceMotion ? .opacity : .asymmetric(
            insertion: .opacity.combined(with: .offset(y: 3)).animation(SaumMotion.Notch.content.delay(SaumChoreography.wingDelay)),
            removal: .opacity.animation(SaumMotion.Notch.exit)
        )
        let reservesStorageWidth = device.kind == .storageConnected || device.kind == .volumeReady
        let caption = ZStack(alignment: .leading) {
            if reservesStorageWidth {
                // Reserve both localized widths so the confirmation stays anchored as the word changes.
                Text(appState.t("notch.usb.state.connected")).hidden()
                Text(appState.t("notch.usb.state.ready")).hidden()
            }
            Text(status)
                .id(status)
                .transition(statusTransition)
        }
        .font(NotchType.caption)
        .foregroundStyle(captionTint)
        .lineLimit(1)
        .truncationMode(.tail)
        let nameTransition: AnyTransition = reduceMotion ? .opacity : .asymmetric(
            insertion: .opacity.combined(with: .offset(y: 3)).animation(SaumMotion.Notch.content.delay(SaumChoreography.wingDelay)),
            removal: .opacity.animation(SaumMotion.Notch.exit)
        )
        let name = Text(title)
            .font(NotchType.headline(for: appState.language))
            .foregroundStyle(NotchInk.primary)
            .lineLimit(1)
            .truncationMode(.middle)
            .id(title)
            .transition(nameTransition)
        let usage = device.usage.map { usage in
            let locale = Locale(identifier: L10n.resolvedLanguageCode(for: appState.language))
            let format = ByteCountFormatStyle(style: .file, locale: locale)
            return appState.f("notch.usb.usage", usage.used.formatted(format), usage.total.formatted(format))
        }
        let detail = VStack(spacing: 4) {
            ZStack { name }.frame(maxWidth: .infinity, minHeight: 17, alignment: .center)
            if let usage, let fraction = device.usage?.fraction {
                usageMeter(text: usage, fraction: fraction)
                    .foregroundStyle(NotchInk.primary, NotchInk.secondary)
                    .overlay(alignment: .bottom) {
                        NotchTopLitBorder(shape: Capsule(), topOpacity: 0.10, bottomOpacity: 0.02)
                            .frame(height: SaumSeam.compactHeight)
                    }
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .opacity.combined(with: .offset(y: 4))
                                .animation(SaumMotion.Notch.content.delay(SaumChoreography.contentDelay))
                    )
            } else if device.kind == .unsafeRemoval {
                Text(appState.t("notch.usb.eject_first"))
                    .font(NotchType.caption)
                    .foregroundStyle(NotchInk.secondary)
                    .lineLimit(1)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -2)))
            }
        }
        let isClickable = (device.kind == .volumeReady && !previewMusic)
        return VStack(spacing: 0) {
            if let layout = model.usbLayout, layout.usesWings {
                let usableWing = max(0, layout.wing - earRadius)
                let badgeStrings = reservesStorageWidth ? [status, appState.t("notch.usb.state.connected"), appState.t("notch.usb.state.ready")] : [status]
                let captionFont = NotchType.appKitCaption(in: environment)
                let maxCaptionWidth = badgeStrings.map { ($0 as NSString).size(withAttributes: [.font: captionFont]).width }.max() ?? 0
                let showsWingCaption = device.kind != .ejected
                    && usableWing >= (16 + 4.5 + maxCaptionWidth * 0.85 + 12)
                let glyphScale = min(1, max(0.55, (usableWing - 10) / 42))
                NotchWingLayout(wing: usableWing, cutout: model.notchWidth, height: model.notchHeight) {
                    glyph
                        .frame(width: 42, height: device.category.isAppleMobileDevice ? 24 : 22)
                        .scaleEffect(glyphScale)
                } trailing: {
                    if showsWingCaption {
                        HStack(spacing: 4.5) {
                            indicator
                            caption
                        }
                        .padding(.horizontal, 6)
                    } else {
                        indicator
                    }
                }
                .padding(.horizontal, earRadius)
                detail
                    .padding(.horizontal, earRadius + 14)
                    .padding(.top, 5)
                    .padding(.bottom, 10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else {
                VStack(spacing: 4) {
                    HStack(spacing: 5) {
                        glyph
                        indicator
                        caption
                    }
                    detail
                }
                .padding(.horizontal, earRadius + 12)
                .padding(.top, model.notchHeight + 4)
                .padding(.bottom, 10)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .foregroundStyle(.white)
        .contentShape(Rectangle())
        .onTapGesture {
            guard isClickable, let url = device.volumeURL else { return }
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text([status, usage, device.kind == .unsafeRemoval ? appState.t("notch.usb.eject_first") : nil]
            .compactMap { $0 }.joined(separator: ", ")))
        .accessibilityAddTraits(isClickable ? .isButton : [])
        .accessibilityAction {
            guard isClickable, let url = device.volumeURL else { return }
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }
}
