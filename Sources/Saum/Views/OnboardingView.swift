import AppKit
import SwiftUI
import SaumCore

// MARK: - Onboarding Root View

/// The selected page and its icon transition together for both navigation and audit selections.
struct OnboardingView: View {
    @Bindable var state: AppState
    @Bindable var model: OnboardingModel
    let onSkip: () -> Void
    let onComplete: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var pageTransition: AnyTransition {
        let movingForward = model.slideDirection > 0
        return reduceMotion ? .opacity : .push(from: movingForward ? .trailing : .leading)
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
                ZStack {
                    Group {
                        switch model.currentStep {
                        case .welcome: welcomeStep
                        case .permissions: permissionsStep
                        case .ready: readyStep
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .id(model.currentStep)
                    .transition(pageTransition)
                }
                .animation(SaumMotion.adaptive(SaumMotion.panel, reduceMotion: reduceMotion), value: model.currentStep)
                .clipped()
            }
            .ignoresSafeArea(.container, edges: .top)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    var onboardingWindowSurface: some View {
        Color(nsColor: .windowBackgroundColor)
            .opacity(reduceTransparency ? 1.0 : (colorScheme == .dark ? 0.88 : 0.92))
            .ignoresSafeArea()
    }

    // MARK: - Step 1: Welcome

    var welcomeStep: some View {
        VStack(spacing: 18) {
            Spacer(minLength: 0)
            appIcon(size: 82)
            VStack(spacing: 6) {
                Text(state.t("welcome.title")).font(.largeTitle.bold())
                Text(state.t("welcome.subtitle")).foregroundStyle(.secondary)
            }
            WelcomeExperienceView(state: state, model: model)
                .padding(.top, 6)
            Spacer(minLength: 0)
        }
    }

    // MARK: - Step 2: Optional Permissions

    var permissionsStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Spacer(minLength: 10)

            stepHeader(
                title: state.t("onboarding.permissions.title"),
                subtitle: state.t("onboarding.permissions.subtitle")
            )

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
                VStack(spacing: 13) {
                    ForEach(rows.indices.filter { model.permissions.contains(rows[$0].permission) }, id: \.self) { index in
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
                secondaryText(state.t("onboarding.permissions.reassurance"))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 2)

            Spacer(minLength: 10)
        }
        .padding(.horizontal, 32)
    }

    var accessibilityReason: String {
        var reasons: [String] = []
        if state.prefs.menuBarShelfMode == .bartenderBar { reasons.append(state.t("settings.shelf.perm.accessibility.subtitle")) }
        if state.prefs.clipboardHistoryEnabled && state.prefs.clipboardAutoPaste { reasons.append(state.t("settings.clipboard.auto_paste.subtitle")) }
        if state.prefs.notchIslandEnabled && state.prefs.notchNotificationMode == .accessibilityBanner {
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
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(granted ? SaumPalette.normal : Color.accentColor)
                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                .frame(width: 30, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: SaumRadius.row, style: .continuous)
                        .fill((granted ? SaumPalette.normal : Color.accentColor).opacity(0.12))
                )

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.headline)
                secondaryText(reason)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            Group {
                if granted {
                    Label(state.t("settings.shelf.perm.granted"), systemImage: "checkmark.circle.fill")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(SaumPalette.normal)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(SaumPalette.normal.opacity(0.12), in: Capsule())
                } else {
                    Button(actionTitle, action: action)
                        .buttonStyle(.bordered)
                        .fixedSize()
                        .accessibilityLabel("\(title), \(actionTitle)")
                }
            }
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94)))
            .animation(reduceMotion ? nil : SaumMotion.snappy, value: granted)
        }
    }

    // MARK: - Step 3: Ready

    var readyStep: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 14)

            appIcon(size: 84, ready: model.readyBadgePopped)

            VStack(spacing: 6) {
                Text(state.t("onboarding.ready.title"))
                    .font(.largeTitle.bold())
                secondaryText(state.t("onboarding.ready.subtitle"), font: .body)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 460)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 8)

            Spacer(minLength: 20)

            SurfaceCard(padding: 16) {
                VStack(alignment: .leading, spacing: 13) {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(state.t("settings.launch_at_login"))
                                .font(.headline)
                            if let message = state.launchAtLoginMessage {
                                Text(message)
                                    .font(.subheadline)
                                    .foregroundStyle(SaumPalette.warning)
                                    .fixedSize(horizontal: false, vertical: true)
                            } else {
                                secondaryText(state.t("onboarding.ready.login_hint"))
                            }
                        }
                        Spacer(minLength: 10)
                        Toggle(state.t("settings.launch_at_login"), isOn: Binding(
                            get: { state.launchAtLogin },
                            set: { state.setLaunchAtLogin($0) }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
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

    func readyGestureRow(symbol: String, title: String, detail: String) -> some View {
        LabeledContent {
            Text(detail)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
        } label: {
            Label(title, systemImage: symbol)
                .font(.body)
        }
    }

    private func secondaryText(_ text: String, font: Font = .subheadline) -> some View {
        Text(text)
            .readableSecondaryText(font: font)
    }

    func stepHeader(title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.largeTitle.bold())
            secondaryText(subtitle, font: .body)
                .fixedSize(horizontal: false, vertical: true)
        }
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
            .overlay(alignment: .bottomTrailing) {
                if ready {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.white, SaumPalette.normal)
                        .offset(x: 5, y: 3)
                }
            }
            .accessibilityHidden(true)
    }
}
