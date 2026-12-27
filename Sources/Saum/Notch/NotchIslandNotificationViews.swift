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
        let hardPrivacy = model.notificationPrivacyMode
        let hoverHidden = model.hideNotificationPreview && !model.isNotificationStackHovered
        let allowWallFade = !reduceMotion
        let headerBellColor = NotchInk.secondary

        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                HStack(spacing: 5) {
                    NotchBellGlyph(
                        symbolName: "bell.badge.fill",
                        color: headerBellColor,
                        triggerID: items.first?.id ?? "",
                        shouldSwing: !reduceMotion && !items.isEmpty
                    )
                    if totalCount >= 2 {
                        Text("\(totalCount)")
                            .font(NotchType.micro)
                            .monospacedDigit()
                            .foregroundStyle(NotchInk.secondary)
                            .appleNumericRoll(value: Double(totalCount))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .notchGlassInset(in: Capsule(), fill: NotchSurface.tileFill)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, earRadius + NotchLayout.cardInset)

                Spacer()
                    .frame(width: model.hasHardwareNotch ? model.notchWidth + 12 : 0)

                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    NotchCircleIconButton(
                        systemName: "xmark",
                        fontSize: 10,
                        fontWeight: .semibold,
                        hitSize: 28,
                        pressScale: 0.95,
                        helpText: appState.t(totalCount == 1 ? "notch.notif.dismiss_one" : "notch.notif.clear_all"),
                        action: actions.handler(.dismissAllNotifications)
                    )
                    .notchInsetFocus(in: Circle())
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.trailing, earRadius + NotchLayout.cardInset)
            }
            .frame(height: topBarHeight)

            VStack(spacing: 0) {
                ForEach(items) { row in
                    NotchNotificationRowView(
                        reduceMotion: reduceMotion,
                        item: row.item,
                        icon: row.icon,
                        justNowLabel: appState.t("notch.notif.just_now"),
                        hiddenPreviewLabel: appState.t(hardPrivacy ? "notch.notif.private_body" : "notch.notif.hidden_preview"),
                        dismissLabel: appState.t("notch.notif.dismiss_one"),
                        hardPrivacy: hardPrivacy,
                        hoverHidden: hoverHidden,
                        privateTitle: hardPrivacy ? appState.t("notch.notif.private_title") : nil,
                        language: appState.language,
                        showDismiss: items.count >= 2,
                        hapticsEnabled: !previewMusic && !appState.suppressPreferencesPersistence,
                        isCopyAllowedNow: {
                            !model.notificationPrivacyMode && !(model.hideNotificationPreview && !model.isNotificationStackHovered)
                        },
                        onOpen: { actions.send(.openNotification(row.item)) },
                        onDismiss: { actions.send(.dismissNotification(row.id)) }
                    )
                    // Only the rows can compress when the stack hits the canvas height cap.
                    .frame(minHeight: 0, maxHeight: model.estimatedNotificationRowHeight(row.item))
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .notchMorph(offsetY: 6, scale: 0.95)
                    )
                    .visualEffect { content, proxy in
                        let room = proxy.bounds(of: .named("notch.surface")).map { $0.maxY - proxy.size.height } ?? 12
                        return content.opacity(allowWallFade ? max(0, min(1, room / 6)) : 1)
                    }

                    if row.id != items.last?.id {
                        Rectangle()
                            .fill(Color.white.opacity(0.12))
                            .frame(height: SaumStroke.hairline)
                            .padding(.leading, 52)
                            .padding(.trailing, 8)
                            .frame(height: 5)
                    }
                }

                if model.notificationOverflowCount > 0 {
                    Button(action: actions.handler(.cycleNotifications)) {
                        HStack(spacing: 4) {
                            Text(appState.f("notch.notif.more_fmt", model.notificationOverflowCount))
                                .lineLimit(1)
                            Image(systemName: "chevron.right")
                                .font(NotchType.micro)
                        }
                        .font(NotchType.caption)
                        .foregroundStyle(NotchInk.secondary)
                        .monospacedDigit()
                        .padding(.horizontal, 8)
                        .frame(height: 22)
                        .background(HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.12))
                        .notchGlassInset(in: Capsule())
                        .clipShape(Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(NotchTactileButtonStyle())
                    .notchInsetFocus(in: Capsule())
                    .frame(maxWidth: .infinity, alignment: .center)
                    .layoutPriority(1)
                    .visualEffect { content, proxy in
                        let room = proxy.bounds(of: .named("notch.surface")).map { $0.maxY - proxy.size.height } ?? 12
                        return content.opacity(allowWallFade ? max(0, min(1, room / 6)) : 1)
                    }
                }
            }
            // The model reserves 14 pt around the rows. Keep 10 below the last fade gate.
            .padding(.top, 4)
            .padding(.horizontal, earRadius + NotchLayout.compactCardInset)
            .padding(.bottom, 10)
        }
    }

}

/// Single Apple-style notification row rendered inside the Notch Island vertical stack.
/// Troubleshooting: copy-code auto-dismiss waits for its task and is cancelled when the row disappears.
struct NotchNotificationRowView: View {
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var alertSettled = false
    @State private var copied = false
    let reduceMotion: Bool
    let item: NotchNotificationItem
    let icon: NSImage?
    let justNowLabel: String
    let hiddenPreviewLabel: String
    let dismissLabel: String
    let hardPrivacy: Bool
    let hoverHidden: Bool
    let privateTitle: String?
    let language: AppLanguage
    let showDismiss: Bool
    let hapticsEnabled: Bool
    let isCopyAllowedNow: () -> Bool
    let onOpen: () -> Void
    let onDismiss: () -> Void

    private var alertTint: Color {
        guard let severity = item.severity else { return NotchInk.secondary }
        return SaumPalette.color(for: severity)
    }

    private var alertSymbol: String {
        switch item.severity {
        case .critical: "exclamationmark.octagon.fill"
        case .warning: "exclamationmark.triangle.fill"
        default: "waveform.path.ecg"
        }
    }

    private var fallbackTint: Color {
        if item.severity != nil { return alertTint }
        // Tasteful deterministic Apple palette tint per app name so fallback monograms feel distinct yet calm.
        let palette: [Color] = [
            .blue,
            .pink,
            SaumPalette.normal,
            .purple,
            SaumPalette.warning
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

    private var canCopySensitiveContent: Bool {
        !hardPrivacy && !hoverHidden && privateTitle == nil
    }

    var body: some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 4) {
                Button(action: onOpen) {
                    notificationContent
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                        .padding(.horizontal, 3)
                        .contentShape(Rectangle())
                        .id(hardPrivacy)
                        .transition(.identity)
                }
                .buttonStyle(NotchTactileButtonStyle(pressScale: 0.97))
                .notchInsetFocus(in: RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous))
                if canCopySensitiveContent,
                   let code = NotchOTPExtractor.extract(from: item.displayHeadline + "\n" + item.displayBody) {
                    Button {
                        guard isCopyAllowedNow() else { return }
                        guard !copied else { return }
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(code, forType: .string)
                        performNotchHaptic(.alignment, enabled: hapticsEnabled)
                        copied = true
                    } label: {
                        Label(String(format: L10n.string("notch.notif.copy_code_fmt", language: language), code),
                            systemImage: copied ? "checkmark" : "doc.on.doc")
                            .font(NotchType.captionSemibold)
                            .foregroundStyle(copied ? SaumPalette.normal : NotchInk.primary)
                            .monospacedDigit()
                            .lineLimit(1)
                            .padding(.horizontal, 8)
                            .frame(height: 21)
                            .background(HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.16))
                            .notchGlassInset(in: Capsule(), fill: copied ? SaumPalette.normal.opacity(0.14) : NotchSurface.tileFill)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(NotchTactileButtonStyle())
                    .notchInsetFocus(in: Capsule())
                    .padding(.leading, 47)
                    .layoutPriority(1)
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
                        .foregroundStyle(NotchInk.secondary)
                        .frame(width: 20, height: 20)
                        .background(HoverHighlightBackdrop(isCapsule: true, hoverColor: .white, hoverAlpha: 0.12))
                        .background(NotchSurface.wellFill, in: Circle())
                        .clipShape(Circle())
                        .frame(width: 24, height: 24)
                        .contentShape(Circle())
                }
                .buttonStyle(NotchTactileButtonStyle())
                .notchInsetFocus(in: Circle())
                .accessibilityLabel(dismissLabel)
                .help(dismissLabel)
            }
        }
        .contextMenu {
            if canCopySensitiveContent {
                Button(L10n.string("notch.notif.copy_text", language: language)) {
                    guard isCopyAllowedNow() else { return }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(item.displayHeadline + "\n" + item.displayBody, forType: .string)
                }
            }
            Button(dismissLabel, action: onDismiss)
        }
        .accessibilityAction(named: Text(dismissLabel), onDismiss)
        .padding(.leading, 5)
        .padding(.trailing, showDismiss ? 8 : 5)
        .background(HoverHighlightBackdrop(cornerRadius: SaumRadius.row, hoverColor: .white, hoverAlpha: 0.085))
    }

    private var notificationContent: some View {
        HStack(alignment: .center, spacing: 10) {
            ZStack(alignment: .bottomTrailing) {
                Group {
                    if privateTitle != nil {
                        Image(systemName: "bell.fill")
                            .font(NotchType.iconMedium)
                            .foregroundStyle(NotchInk.secondary)
                            .frame(width: 32, height: 32)
                            .notchGlassInset(in: RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous))
                            .accessibilityHidden(true)
                    } else if item.source == .saum {
                        Image(systemName: alertSymbol)
                            .font(NotchType.iconLarge)
                            .foregroundStyle(alertTint.gradient)
                            .frame(width: 32, height: 32)
                            .notchGlassInset(
                                in: RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous),
                                fill: alertTint.opacity(0.14)
                            )
                            .accessibilityLabel(Text(verbatim: item.severity?.localizedLabel(language: language) ?? item.appName))
                    } else if let icon {
                        // Native macOS `.icns` icons already carry Apple's squircle mask and margin. Render centered
                        // with `.fit` and no conflicting outer border box so icons align cleanly with text baselines.
                        Image(nsImage: icon)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 34, height: 34)
                            .clipShape(RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous))
                    } else {
                        ZStack {
                            RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous)
                                .fill(
                                    LinearGradient(
                                        colors: [fallbackTint.opacity(contrast == .increased ? 0.35 : 0.50), fallbackTint.opacity(0.26)],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                            if let monogram = fallbackMonogram {
                                Text(monogram)
                                    .font(NotchType.numeralCompact)
                                    .foregroundStyle(NotchInk.primary)
                            } else {
                                Image(systemName: "app.badge.fill")
                                    .symbolRenderingMode(.monochrome)
                                    .font(NotchType.iconMedium)
                                    .foregroundStyle(NotchInk.primary)
                            }
                        }
                        .frame(width: 32, height: 32)
                        .overlay(NotchTopLitBorder(shape: RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous), topOpacity: 0.22, bottomOpacity: 0.07))
                    }
                }

                if privateTitle == nil && item.isMirroredFromPhone {
                    ZStack {
                        Circle()
                            .fill(Color(white: 0.24))
                            .frame(width: 14, height: 14)
                        Image(systemName: "iphone")
                            .font(NotchType.micro)
                            .foregroundStyle(NotchInk.primary)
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
                guard !reduceMotion, privateTitle == nil, item.severity == .warning || item.severity == .critical else { return }
                withAnimation(SaumMotion.Notch.micro) {
                    alertSettled = true
                }
            }

            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(privateTitle ?? item.displayHeadline)
                        .font(NotchType.headline(for: language))
                        .foregroundStyle(NotchInk.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Spacer(minLength: 4)

                    if privateTitle == nil {
                        if item.source == .saum {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(L10n.string("notch.notif.view", language: language))
                                    .foregroundStyle(NotchInk.primary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .notchGlassInset(in: Capsule(), fill: alertTint.opacity(0.16))
                                Text(justNowLabel)
                                    .foregroundStyle(NotchInk.tertiary)
                            }
                            .font(NotchType.micro)
                            .lineLimit(1)
                            .fixedSize()
                            .layoutPriority(1)
                        } else {
                            Text(item.secondaryAppTag ?? justNowLabel)
                                .font(NotchType.caption)
                                .foregroundStyle(NotchInk.tertiary)
                                .lineLimit(1)
                                .frame(maxWidth: 96, alignment: .trailing)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                }
                .layoutPriority(1)

                Group {
                    if hardPrivacy {
                        Text(hiddenPreviewLabel)
                            .font(NotchType.caption)
                            .foregroundStyle(NotchInk.tertiary)
                            .lineLimit(1)
                            .transition(.identity)
                    } else if hoverHidden {
                        Text(hiddenPreviewLabel)
                            .font(NotchType.caption)
                            .foregroundStyle(NotchInk.tertiary)
                            .lineLimit(1)
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98, anchor: .leading)))
                    } else if !item.displayBody.isEmpty {
                        // A short CJK body or explicit line break can wrap even in a 47 pt row.
                        ViewThatFits(in: .vertical) {
                            Text(item.displayBody)
                                .font(NotchType.callout)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(item.displayBody)
                                .font(NotchType.captionRegular)
                        }
                        .foregroundStyle(NotchInk.secondary)
                        .lineLimit(2)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98, anchor: .leading)))
                    }
                }
                .id(hardPrivacy)
                .animation(reduceMotion ? nil : SaumMotion.Notch.micro, value: hoverHidden)
            }
        }
    }
}
