import SwiftUI
import SaumCore

/// Owns onboarding's step progress indicator, navigation footer, and animated step changes.
/// The content closure remains between the two chrome bars so the original layout and anchors stay intact.
/// Troubleshooting: Check the active step and reduced-motion transaction when navigation feels discontinuous.
struct OnboardingNavigationChrome<Content: View>: View {
    @Bindable var state: AppState
    @Bindable var model: OnboardingModel
    let steps: [OnboardingStep]
    let reduceMotion: Bool
    let colorSchemeContrast: ColorSchemeContrast
    let onSkip: () -> Void
    let onComplete: () -> Void
    let content: Content
    @Namespace private var progressNamespace

    init(
        state: AppState,
        model: OnboardingModel,
        steps: [OnboardingStep],
        reduceMotion: Bool,
        colorSchemeContrast: ColorSchemeContrast,
        onSkip: @escaping () -> Void,
        onComplete: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) {
        _state = Bindable(wrappedValue: state)
        _model = Bindable(wrappedValue: model)
        self.steps = steps
        self.reduceMotion = reduceMotion
        self.colorSchemeContrast = colorSchemeContrast
        self.onSkip = onSkip
        self.onComplete = onComplete
        self.content = content()
    }

    private var currentStepIndex: Int {
        steps.firstIndex(of: model.currentStep) ?? 0
    }

    private var isLastStep: Bool {
        model.currentStep == steps.last
    }

    var body: some View {
        VStack(spacing: 0) {
            topProgressBar
            content
            SaumHairlineDivider(prominent: true)
            bottomNavigationBar
        }
    }

    private var topProgressBar: some View {
        let isHighContrast = (colorSchemeContrast == .increased)
        return ZStack {
            HStack(spacing: 6) {
                ForEach(steps) { step in
                    let idx = steps.firstIndex(of: step) ?? 0
                    let active = (step == model.currentStep)
                    let passed = idx < currentStepIndex
                    Button {
                        guard step != model.currentStep else { return }
                        let dir: CGFloat = idx > currentStepIndex ? 1 : -1
                        go(to: step, direction: dir)
                    } label: {
                        ZStack {
                            if active {
                                Capsule(style: .continuous)
                                    .fill(Color.accentColor)
                                    .matchedGeometryEffect(id: "onboardingActiveStepPill", in: progressNamespace)
                            } else {
                                Capsule(style: .continuous)
                                    .fill(passed
                                        ? Color.accentColor.opacity(isHighContrast ? 0.65 : 0.45)
                                        : Color.primary.opacity(isHighContrast ? 0.30 : 0.16)
                                    )
                            }
                        }
                        .frame(width: active ? 26 : 7, height: 6)
                        .padding(.vertical, 6)
                        .padding(.horizontal, 1.5)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(NotchTactileButtonStyle(pressScale: 0.94))
                    .accessibilityLabel(Text(verbatim: "\(idx + 1) / \(steps.count)"))
                }
            }
            .animation(reduceMotion ? nil : SaumMotion.snappy, value: model.currentStep)

            HStack {
                Spacer()
                if !isLastStep {
                    Button(state.t("onboarding.action.skip")) { onSkip() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
                }
            }
            .animation(reduceMotion ? nil : SaumMotion.gentle, value: isLastStep)
        }
        .padding(.horizontal, 28)
        .padding(.top, 14)
        .padding(.bottom, 8)
    }

    private var bottomNavigationBar: some View {
        HStack(spacing: 12) {
            ZStack(alignment: .leading) {
                if let prev = OnboardingStepPlanner.previousStep(before: model.currentStep, in: steps) {
                    Button(state.t("onboarding.action.back")) {
                        go(to: prev, direction: -1)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .transition(bottomLeftTransition)
                } else {
                    Picker(state.t("settings.language"), selection: $state.language) {
                        Text(state.t("settings.language.system")).tag(AppLanguage.system)
                        Text(state.t("settings.language.zhHans")).tag(AppLanguage.zhHans)
                        Text(state.t("settings.language.en")).tag(AppLanguage.en)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .controlSize(.regular)
                    .fixedSize()
                    .transition(bottomLeftTransition)
                }
            }

            Spacer()

            HStack(spacing: 3) {
                Text(verbatim: "\(currentStepIndex + 1)")
                    .monospacedDigit()
                    .contentTransition(.identity)
                Text(verbatim: "/ \(steps.count)")
                    .monospacedDigit()
            }
            .readableSecondaryText(font: .callout.weight(.medium))
            .fixedSize()

            let next = OnboardingStepPlanner.nextStep(after: model.currentStep, in: steps)
            let advanceKey = model.currentStep == .welcome ? "onboarding.action.get_started" : "onboarding.action.next"
            Button {
                if let next {
                    go(to: next, direction: 1)
                } else {
                    onComplete()
                }
            } label: {
                HStack(spacing: 5) {
                    Text(state.t(next == nil ? "onboarding.action.finish" : advanceKey))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Image(systemName: next == nil ? "checkmark" : "chevron.right")
                        .font(.caption.weight(.semibold))
                }
                .frame(width: 132)
                .id(model.currentStep == .ready)
                .transition(.identity)
                .transaction { $0.animation = nil }
                .contentTransition(.identity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
        }
        .animation(reduceMotion ? nil : SaumMotion.snappy, value: model.currentStep)
        .padding(.horizontal, 30)
        .padding(.vertical, 16)
    }

    private var bottomLeftTransition: AnyTransition {
        reduceMotion
            ? .opacity
            : .asymmetric(
                insertion: .opacity.animation(.easeOut(duration: 0.14).delay(0.06)),
                removal: .opacity.animation(.easeIn(duration: 0.07))
            )
    }

    private func go(to step: OnboardingStep, direction: CGFloat) {
        model.slideDirection = direction
        if step != .ready { model.readyBadgePopped = false }
        if reduceMotion {
            model.currentStep = step
        } else {
            withAnimation(SaumMotion.panel) {
                model.currentStep = step
            }
        }
        if step == .permissions { model.refreshStatus(state) }
    }
}
