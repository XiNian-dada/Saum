import AppKit
import SwiftUI
import SaumCore

/// Notification stack keeps privacy filtering and source identity stable across row updates and overflow cycling.
/// Troubleshooting: hidden previews never expose OTP extraction or clipboard actions.
extension NotchIslandSurfaceView {
    // MARK: - Apple-Style Vertically Expanding Notification Stack

    var notificationStackContent: some View {
        let items = model.visibleNotifications
        let totalCount = items.count + model.notificationOverflowCount
        let topBarHeight: CGFloat = max(model.notchHeight, 32)
        let hidePreview = model.notificationPrivacyMode || (model.hideNotificationPreview && !model.isNotificationStackHovered)
        let allowWallFade = !reduceMotion
        let headerBellColor = NotchInk.secondary

        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                HStack(spacing: 5) {
                    NotchBellGlyph(
                        symbolName: "bell.badge.fill",
                        color: headerBellColor,
                        triggerID: items.first?.id ?? "",
                        shouldSwing: !items.isEmpty
                    )
                    if totalCount >= 2 {
                        Text("\(totalCount)")
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white.opacity(0.86))
                            .appleNumericRoll(value: Double(totalCount))
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1.5)
                            .background(Color.white.opacity(0.14), in: Capsule())
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, earRadius + 14)

                Spacer()
                    .frame(width: model.hasHardwareNotch ? model.notchWidth + 12 : 0)

                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    NotchCircleIconButton(
                        systemName: "xmark",
                        fontSize: 10,
                        fontWeight: .semibold,
                        hitSize: 28,
                        pressScale: 0.90,
                        helpText: appState.t(totalCount == 1 ? "notch.notif.dismiss_one" : "notch.notif.clear_all"),
                        action: actions.handler(.dismissAllNotifications)
                    )
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.trailing, earRadius + 11)
            }
            .frame(height: topBarHeight)

            VStack(spacing: 0) {
                ForEach(items) { row in
                    NotchNotificationRowView(
                        item: row.item,
                        icon: row.icon,
                        justNowLabel: appState.t("notch.notif.just_now"),
                        hiddenPreviewLabel: appState.t(model.notificationPrivacyMode ? "notch.notif.private_body" : "notch.notif.hidden_preview"),
                        dismissLabel: appState.t("notch.notif.dismiss_one"),
                        hidePreview: hidePreview,
                        privateTitle: model.notificationPrivacyMode ? appState.t("notch.notif.private_title") : nil,
                        language: appState.language,
                        showDismiss: items.count >= 2,
                        hapticsEnabled: !previewMusic && !appState.suppressPreferencesPersistence,
                        onOpen: { actions.send(.openNotification(row.item)) },
                        onDismiss: { actions.send(.dismissNotification(row.id)) }
                    )
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .notchMorph(offsetY: 6, scale: 0.95, blurRadius: 3)
                    )
                    .visualEffect { content, proxy in
                        let room = proxy.bounds(of: .named("notch.surface")).map { $0.maxY - proxy.size.height } ?? 12
                        return content.opacity(allowWallFade ? max(0, min(1, room / 6)) : 1)
                    }

                    if row.id != items.last?.id {
                        Rectangle()
                            .fill(Color.white.opacity(0.08))
                            .frame(height: 0.6)
                            .padding(.leading, 52)
                            .padding(.trailing, 8)
                            .padding(.vertical, 2)
                    }
                }

                if model.notificationOverflowCount > 0 {
                    Button(action: actions.handler(.cycleNotifications)) {
                        HStack(spacing: 4) {
                            Text(appState.f("notch.notif.more_fmt", model.notificationOverflowCount))
                            Image(systemName: "chevron.right")
                                .font(.system(size: 8.5, weight: .semibold))
                        }
                        .font(NotchType.micro.weight(.medium))
                        .foregroundStyle(NotchInk.tertiary)
                        .monospacedDigit()
                        .padding(.horizontal, 8)
                        .frame(minHeight: 24)
                        .background(HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.12))
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .contentShape(Capsule())
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.top, 4)
                    .visualEffect { content, proxy in
                        let room = proxy.bounds(of: .named("notch.surface")).map { $0.maxY - proxy.size.height } ?? 12
                        return content.opacity(allowWallFade ? max(0, min(1, room / 6)) : 1)
                    }
                }
            }
            .padding(.top, model.hasHardwareNotch ? 2 : 8)
            .padding(.horizontal, earRadius + 6)
            .padding(.bottom, 10)
        }
    }

}

/// Single Apple-style notification row rendered inside the Notch Island vertical stack.
/// Troubleshooting: copy-code auto-dismiss waits for its task and is cancelled when the row disappears.
struct NotchNotificationRowView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var alertSettled = false
    @State private var isHovered = false
    @State private var copied = false
    let item: NotchNotificationItem
    let icon: NSImage?
    let justNowLabel: String
    let hiddenPreviewLabel: String
    let dismissLabel: String
    let hidePreview: Bool
    let privateTitle: String?
    let language: AppLanguage
    let showDismiss: Bool
    let hapticsEnabled: Bool
    let onOpen: () -> Void
    let onDismiss: () -> Void


    private var fallbackTint: Color {
        if let severity = item.severity {
            return severity == .critical ? .red : (severity == .warning ? .orange : .accentColor)
        }
        // Tasteful deterministic Apple palette tint per app name so fallback monograms feel distinct yet calm.
        let palette: [Color] = [
            Color(red: 0.24, green: 0.58, blue: 0.96),
            Color(red: 0.94, green: 0.44, blue: 0.56),
            Color(red: 0.30, green: 0.76, blue: 0.54),
            Color(red: 0.58, green: 0.44, blue: 0.94),
            Color(red: 0.94, green: 0.62, blue: 0.24)
        ]
        let key = item.appName.isEmpty ? item.displayHeadline : item.appName
        let hash = key.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) }
        return palette[Int(hash.magnitude % UInt(palette.count))]
    }

    private var fallbackMonogram: String? {
        guard item.source != .saum else { return nil }
        let sourceText = item.appName.isEmpty ? item.displayHeadline : item.appName
        guard let first = sourceText.trimmingCharacters(in: .whitespacesAndNewlines).first else { return nil }
        return String(first).uppercased()
    }

    private var fallbackGlyph: String {
        if item.source == .saum {
            return item.severity == .critical ? "exclamationmark.octagon.fill" : "waveform.path.ecg"
        }
        return "app.badge.fill"
    }

    var body: some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 4) {
                Button(action: onOpen) {
                    notificationContent
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(NotchTactileButtonStyle(pressScale: 0.97))
                if !hidePreview, privateTitle == nil,
                   let code = NotchOTPExtractor.extract(from: item.displayHeadline + "\n" + item.displayBody) {
                    Button {
                        guard !copied else { return }
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(code, forType: .string)
                        performNotchHaptic(.alignment, enabled: hapticsEnabled)
                        copied = true
                    } label: {
                        Label(String(format: L10n.string("notch.notif.copy_code_fmt", language: language), code),
                            systemImage: copied ? "checkmark" : "doc.on.doc")
                            .font(NotchType.caption)
                            .monospacedDigit()
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.16))
                            .background(.white.opacity(0.10), in: Capsule())
                    }
                    .buttonStyle(NotchTactileButtonStyle())
                    .padding(.leading, 44)
                    .task(id: copied) {
                        guard copied else { return }
                        try? await Task.sleep(for: .milliseconds(850))
                        guard !Task.isCancelled else { return }
                        onDismiss()
                    }
                }
            }
            if showDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(NotchType.micro)
                        .frame(width: 24, height: 24)
                        .contentShape(Circle())
                        .background(HoverHighlightBackdrop(cornerRadius: 10, hoverColor: .white, hoverAlpha: 0.12))
                }
                .buttonStyle(NotchTactileButtonStyle())
                .opacity(isHovered ? 0.8 : 0)
                .allowsHitTesting(isHovered)
                .accessibilityHidden(!isHovered)
                .accessibilityLabel(dismissLabel)
            }
        }
        .onHover { isHovered = $0 }
        .contextMenu {
            if !hidePreview, privateTitle == nil {
                Button(L10n.string("notch.notif.copy_text", language: language)) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(item.displayHeadline + "\n" + item.displayBody, forType: .string)
                }
            }
            Button(dismissLabel, action: onDismiss)
        }
        .accessibilityAction(named: Text(dismissLabel), onDismiss)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(HoverHighlightBackdrop(cornerRadius: 11, hoverColor: .white, hoverAlpha: 0.085))
    }

    private var notificationContent: some View {
        HStack(alignment: .center, spacing: 10) {
            ZStack(alignment: .bottomTrailing) {
                Group {
                    if privateTitle != nil {
                        Image(systemName: "bell.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.85))
                            .frame(width: 34, height: 34)
                    } else if item.source == .saum {
                        Image(systemName: item.severity == .critical ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(item.severity == .critical ? SaumPalette.critical : SaumPalette.warning)
                            .frame(width: 34, height: 34)
                    } else if let icon {
                        // Native macOS `.icns` icons already carry Apple's squircle mask and margin. Render centered
                        // with `.fit` and no conflicting outer border box so icons align cleanly with text baselines.
                        Image(nsImage: icon)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 34, height: 34)
                            .clipShape(RoundedRectangle(cornerRadius: 8.5, style: .continuous))
                    } else {
                        ZStack {
                            RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                                .fill(
                                    LinearGradient(
                                        colors: [fallbackTint.opacity(0.92), fallbackTint.opacity(0.62)],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                            if let monogram = fallbackMonogram {
                                Text(monogram)
                                    .font(.system(size: 15, weight: .bold, design: .rounded))
                                    .foregroundStyle(.white.opacity(0.96))
                            } else {
                                Image(systemName: fallbackGlyph)
                                    .symbolRenderingMode(.monochrome)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.95))
                            }
                        }
                        .frame(width: 32, height: 32)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5)
                        )
                    }
                }

                if privateTitle == nil && item.isMirroredFromPhone {
                    ZStack {
                        Circle()
                            .fill(Color(white: 0.24))
                            .frame(width: 14, height: 14)
                        Image(systemName: "iphone")
                            .font(NotchType.micro)
                            .foregroundStyle(.white.opacity(0.92))
                    }
                    .overlay(
                        Circle()
                            .stroke(Color.black, lineWidth: 1.6)
                    )
                    .offset(x: 3, y: 3)
                }
            }
            .frame(width: 34, height: 34)
            .symbolEffect(.bounce, value: alertSettled && !reduceMotion)
            .onAppear {
                guard !reduceMotion, item.severity == .warning || item.severity == .critical else { return }
                withAnimation(.linear(duration: 0.44).delay(0.11)) {
                    alertSettled = true
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(privateTitle ?? item.displayHeadline)
                        .font(NotchType.headline)
                        .foregroundStyle(NotchInk.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Spacer(minLength: 4)

                    if privateTitle == nil {
                        if item.source == .saum {
                            Text(L10n.string("notch.notif.view", language: language))
                                .font(NotchType.micro.weight(.medium))
                                .foregroundStyle(NotchInk.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(Color.white.opacity(0.12), in: Capsule())
                        }
                        Text(item.source == .saum ? justNowLabel : (item.secondaryAppTag ?? justNowLabel))
                            .font(NotchType.micro.weight(.medium))
                            .foregroundStyle(NotchInk.tertiary)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }

                Group {
                    if hidePreview {
                        Text(hiddenPreviewLabel)
                            .font(NotchType.caption)
                            .foregroundStyle(NotchInk.tertiary)
                            .lineLimit(1)
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98, anchor: .leading)))
                    } else if !item.displayBody.isEmpty {
                        Text(item.displayBody)
                            .font(NotchType.callout)
                            .foregroundStyle(NotchInk.secondary)
                            .lineLimit(2)
                            .truncationMode(.tail)
                            .fixedSize(horizontal: false, vertical: true)
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98, anchor: .leading)))
                    }
                }
                .animation(reduceMotion ? nil : SaumMotion.Notch.micro, value: hidePreview)
            }
        }
    }
}
