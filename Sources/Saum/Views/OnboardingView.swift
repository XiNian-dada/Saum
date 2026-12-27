import AppKit
import SwiftUI
import SaumCore

// MARK: - Onboarding Root View

struct OnboardingView: View {
    @Bindable var state: AppState
    @Bindable var model: OnboardingModel
    let onSkip: () -> Void
    let onComplete: () -> Void
    var onBackdropOpacityChanged: (Bool) -> Void = { _ in }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var usesOpaqueBackdrop: Bool {
        reduceTransparency || colorSchemeContrast == .increased
    }

    var steps: [OnboardingStep] { model.steps }

    var body: some View {
        ZStack {
            onboardingWindowSurface

            OnboardingNavigationChrome(
                state: state,
                model: model,
                steps: steps,
                reduceMotion: reduceMotion,
                colorSchemeContrast: colorSchemeContrast,
                onSkip: onSkip,
                onComplete: onComplete
            ) {
                VStack(spacing: 0) {
                    stepEmblem
                    Group {
                        switch model.currentStep {
                        case .welcome: welcomeStep
                        case .permissions: permissionsStep
                        case .ready: readyStep
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .id(model.currentStep)
                    .transition(.opacity)
                }
                .animation(SaumMotion.adaptive(SaumMotion.quickFade, reduceMotion: reduceMotion), value: model.currentStep)
                .clipped()
            }
            .ignoresSafeArea(.container, edges: .top)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { onBackdropOpacityChanged(usesOpaqueBackdrop) }
        .onChange(of: usesOpaqueBackdrop) { _, isOpaque in
            onBackdropOpacityChanged(isOpaque)
        }
    }

    private var stepEmblem: some View {
        let height: CGFloat = 84
        return ZStack {
            if model.currentStep == .permissions {
                permissionsEmblem.transition(.opacity)
            } else {
                appIcon(size: height, ready: model.currentStep == .ready && model.readyBadgePopped)
                    .transition(.opacity)
            }
        }
        .frame(height: height)
    }

    private var onboardingWindowSurface: some View {
        Color(nsColor: .windowBackgroundColor)
            .opacity(usesOpaqueBackdrop ? 1 : (colorScheme == .dark ? 0.88 : 0.92))
            .ignoresSafeArea()
    }

    private func pageHeading(title: String, subtitle: String) -> some View {
        VStack(spacing: 6) {
            Text(title)
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
            secondaryText(subtitle, font: .body)
                .frame(maxWidth: 460)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }

    // A background keeps the emblem's measured size stable on the compact permissions page.
    @ViewBuilder
    private func emblemAura(size: CGFloat) -> some View {
        if !reduceTransparency && colorSchemeContrast != .increased {
            let accent = Color.accentColor
            let peak = colorScheme == .dark ? 0.18 : 0.09
            RadialGradient(
                colors: [accent.opacity(peak), accent.opacity(peak * 0.64), accent.opacity(peak * 0.28), accent.opacity(peak * 0.07), accent.opacity(0)],
                center: .center,
                startRadius: size * 0.24,
                endRadius: size
            )
            .frame(width: size * 2, height: size * 2)
            .scaleEffect(x: 1.32, y: 0.72)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    // MARK: - Step 1: Welcome

    var welcomeStep: some View {
        // Keep one live status button and one set of shortcut recorders as localized text wraps.
        GeometryReader { viewport in
            ScrollView {
                VStack(spacing: 18) {
                    pageHeading(title: state.t("welcome.title"), subtitle: state.t("welcome.subtitle"))
                    WelcomeExperienceView(state: state, model: model)
                        .padding(.top, 6)
                }
                .padding(.vertical, 20)
                .frame(maxWidth: .infinity, minHeight: viewport.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    // MARK: - Step 2: Optional Permissions

    var permissionsStep: some View {
        // The fixed window can show four rows, including up to three reasons for Accessibility.
        ViewThatFits(in: .vertical) {
            permissionsPage(spacing: 16)
            permissionsPage(spacing: 8)
            ScrollView { permissionsPage(spacing: 8) }
        }
    }

    private func permissionsPage(spacing: CGFloat) -> some View {
        VStack(spacing: spacing) {
            Spacer(minLength: 8)

            pageHeading(title: state.t("onboarding.permissions.title"), subtitle: state.t("onboarding.permissions.subtitle"))

            SurfaceCard(padding: 16) {
                let rows: [(permission: OnboardingPermission, symbol: String, titleKey: String, reason: String,
                            granted: Bool, actionTitle: String, action: () -> Void)] = [
                    (.screenRecording, "rectangle.dashed.badge.record", "settings.shelf.perm.screen",
                     state.t("onboarding.permissions.screen.reason"), state.hasScreenRecordingPermission,
                     state.t("settings.shelf.perm.authorize"), { state.onRequestScreenRecordingPermission?() }),
                    (.accessibility, "accessibility", "settings.shelf.perm.accessibility", accessibilityReason,
                     state.hasAccessibilityPermission, state.t("settings.shelf.perm.authorize"), { state.onRequestAccessibilityPermission?() }),
                    (.calendar, "calendar", "settings.notch.perm.calendar", state.t("onboarding.permissions.calendar.reason"),
                     state.calendarAccessStatus == .authorized,
                     state.t(state.calendarAccessStatus == .denied ? "settings.shelf.perm.authorize" : "onboarding.permissions.calendar.connect"),
                     { state.onRequestCalendarAccess?() }),
                    (.location, "location.fill", "settings.notch.weather.perm.title", state.t("onboarding.permissions.location.reason"),
                     state.weatherLocationAccessStatus == .authorized,
                     state.t(state.weatherLocationAccessStatus == .denied ? "settings.shelf.perm.authorize" : "onboarding.permissions.location.use"),
                     { state.onRequestWeatherLocationAccess?() })
                ]
                let visibleIndices = rows.indices.filter { model.permissions.contains(rows[$0].permission) }
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(visibleIndices, id: \.self) { index in
                        if index != visibleIndices.first {
                            Divider()
                        }
                        let row = rows[index]
                        onboardingPermissionRow(symbol: row.symbol, title: state.t(row.titleKey), reason: row.reason,
                                                granted: row.granted, actionTitle: row.actionTitle, action: row.action)
                    }
                }
            }

            HStack(spacing: 8) {
                Image(systemName: "checkmark.shield.fill")
                    .font(.callout)
                    .foregroundStyle(SaumPalette.normal)
                    .accessibilityHidden(true)
                secondaryText(state.t("onboarding.permissions.reassurance"))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 2)

            Spacer(minLength: 8)
        }
        .padding(.horizontal, 32)
    }

    private var permissionsEmblem: some View {
        let size: CGFloat = 64
        let shape = RoundedRectangle(cornerRadius: SaumRadius.card, style: .continuous)
        let highContrast = colorSchemeContrast == .increased
        let ink = highContrast ? Color.primary : Color.accentColor
        return Image(systemName: "hand.raised.fill")
            .font(.largeTitle.weight(.semibold))
            .foregroundStyle(ink)
            .frame(width: size, height: size)
            .background {
                if reduceTransparency || highContrast {
                    shape.fill(Color(nsColor: .controlBackgroundColor))
                } else {
                    shape.fill(LinearGradient(colors: [ink.opacity(0.08), ink.opacity(0.16)], startPoint: .top, endPoint: .bottom))
                }
            }
            .overlay {
                shape.strokeBorder(ink.opacity(highContrast ? 0.65 : 0.22), lineWidth: SaumStroke.regular)
            }
            .background { emblemAura(size: size) }
            .accessibilityHidden(true)
    }

    var accessibilityReason: String {
        var reasons: [String] = []
        if state.prefs.menuBarShelfMode == .bartenderBar { reasons.append(state.t("settings.shelf.perm.accessibility.subtitle")) }
        if state.prefs.clipboardHistoryEnabled && state.prefs.clipboardAutoPaste { reasons.append(state.t("settings.clipboard.auto_paste.subtitle")) }
        if state.hasHardwareNotchScreen && state.prefs.notchIslandEnabled && state.prefs.notchNotificationMode == .accessibilityBanner {
            reasons.append(state.t("settings.notch.perm.notif_ax.missing"))
        }
        return reasons.joined(separator: " ")
    }

    func onboardingPermissionRow(
        symbol: String,
        title: String,
        reason: String,
        granted: Bool,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        let highContrast = colorSchemeContrast == .increased
        let tint = granted ? SaumPalette.normal : Color.accentColor
        return HStack(alignment: .center, spacing: 12) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(highContrast ? Color.primary : tint)
                .frame(width: 30, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous)
                        .fill(tint.opacity(0.12))
                )
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.headline)
                secondaryText(reason)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)

            // Either translation can be wider. Reserve both widths before a grant changes the row.
            ZStack(alignment: .trailing) {
                Button(actionTitle, action: action)
                    .buttonStyle(.bordered)
                    .accessibilityLabel("\(title), \(actionTitle)")
                    .disabled(granted)
                    .allowsHitTesting(!granted)
                    .accessibilityHidden(granted)
                    .opacity(granted ? 0 : 1)
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(highContrast ? Color.primary : SaumPalette.normal)
                        .accessibilityHidden(true)
                    Text(state.t("settings.shelf.perm.granted"))
                        .foregroundStyle(.primary)
                }
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(SaumPalette.normal.opacity(0.12), in: Capsule())
                .allowsHitTesting(false)
                .accessibilityHidden(!granted)
                .scaleEffect(reduceMotion || granted ? 1 : 0.94)
                .opacity(granted ? 1 : 0)
            }
            .fixedSize()
            .animation(SaumMotion.adaptive(SaumMotion.snappy, reduceMotion: reduceMotion), value: granted)
        }
    }

    // MARK: - Step 3: Ready

    var readyStep: some View {
        // Login errors can contain an arbitrarily long system-provided description.
        ViewThatFits(in: .vertical) {
            readyPage
            ScrollView { readyPage }
        }
    }

    private var readyPage: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 20)

            pageHeading(title: state.t("onboarding.ready.title"), subtitle: state.t("onboarding.ready.subtitle"))
                .padding(.top, 12)

            Spacer(minLength: 20)

            SurfaceCard(padding: 16) {
                VStack(alignment: .leading, spacing: 13) {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(state.t("settings.launch_at_login"))
                                .font(.headline)
                                .accessibilityHidden(true)
                            if let message = state.launchAtLoginMessage {
                                Label {
                                    Text(message)
                                } icon: {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .foregroundStyle(SaumPalette.warning)
                                }
                                .font(.subheadline)
                                .fixedSize(horizontal: false, vertical: true)
                            } else {
                                secondaryText(state.t("onboarding.ready.login_hint"))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Toggle(state.t("settings.launch_at_login"), isOn: Binding(
                            get: { state.launchAtLogin },
                            set: { state.setLaunchAtLogin($0) }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .fixedSize()
                    }

                    Divider()

                    readyGestureRow(
                        symbol: "cursorarrow.click",
                        title: state.t("onboarding.ready.gesture.click.badge"),
                        detail: state.t("onboarding.ready.gesture.click.detail")
                    )
                    if state.prefs.menuBarShelfMode != .off {
                        readyGestureRow(
                            symbol: "cursorarrow.click.2",
                            title: state.t("onboarding.ready.gesture.shelf.badge"),
                            detail: state.t(state.prefs.menuBarShelfMode == .bartenderBar ? "onboarding.ready.gesture.shelf.detail" : "onboarding.ready.gesture.yield.detail")
                        )
                    }
                }
            }
            .padding(.horizontal, 32)

            Spacer(minLength: 24)
        }
    }

    private func readyGestureRow(symbol: String, title: String, detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .frame(width: 20)
                .accessibilityHidden(true)
            Text(title)
                .fixedSize()
            secondaryText(detail, font: .body)
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
    }

    private func secondaryText(_ text: String, font: Font = .subheadline) -> some View {
        Text(text)
            .font(font)
            .foregroundStyle(Color.primary.opacity(colorSchemeContrast == .increased ? 1 : 0.76))
    }

    private static let downsampledAppIcon: NSImage = {
        let source: NSImage = NSApp.applicationIconImage
        let pointSize = NSSize(width: 84, height: 84)
        guard let context = CGContext(
            data: nil,
            width: 168,
            height: 168,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else {
            return source
        }
        context.interpolationQuality = .high
        context.scaleBy(x: 2.0, y: 2.0)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        source.draw(in: NSRect(origin: .zero, size: pointSize), from: .zero, operation: .copy, fraction: 1.0)
        NSGraphicsContext.restoreGraphicsState()
        guard let cgImage = context.makeImage() else { return source }
        return NSImage(cgImage: cgImage, size: pointSize)
    }()

    private func appIcon(size: CGFloat, ready: Bool = false) -> some View {
        Image(nsImage: Self.downsampledAppIcon)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .frame(width: size, height: size)
            .background { emblemAura(size: size) }
            .overlay(alignment: .bottomTrailing) {
                if ready {
                    Image(systemName: "checkmark.circle.fill")
                        .resizable()
                        .symbolRenderingMode(.palette)
                        .scaledToFit()
                        .foregroundStyle(.black, SaumPalette.normal)
                        .frame(width: 24, height: 24)
                        .padding(2)
                        .background(Color(nsColor: .windowBackgroundColor), in: Circle())
                }
            }
            .accessibilityHidden(true)
    }
}
