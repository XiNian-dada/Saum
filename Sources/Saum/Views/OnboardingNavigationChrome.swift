import SwiftUI
import SaumCore

/// Owns onboarding's step progress indicator, navigation footer, and animated step changes.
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

    private var stepTitle: String {
        switch model.currentStep {
        case .welcome: state.t("onboarding.step.welcome")
        case .permissions: state.t("onboarding.step.permissions")
        case .ready: state.t("onboarding.step.ready")
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            topProgressBar
            content
            Divider()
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
                    let currentColor = isHighContrast ? Color.primary : Color.accentColor
                    let inactive = passed
                        ? Color.accentColor.opacity(isHighContrast ? 1 : 0.75)
                        : Color.primary.opacity(isHighContrast ? 0.70 : 0.52)
                    Capsule(style: .continuous)
                        .fill(active ? currentColor : inactive)
                        .frame(width: active ? 26 : 6, height: 6)
                        .padding(.vertical, 6)
                        .padding(.horizontal, SaumSpace.xxs)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: state.f("onboarding.progress.step_fmt", currentStepIndex + 1, steps.count, stepTitle)))
            .animation(reduceMotion ? nil : SaumMotion.panel, value: model.currentStep)

            HStack {
                Spacer()
                // Reserve the same title bar height on Ready without leaving a focusable action.
                Button(state.t("onboarding.action.skip")) { onSkip() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isLastStep)
                    .allowsHitTesting(!isLastStep)
                    .accessibilityHidden(isLastStep)
                    .opacity(isLastStep ? 0 : 1)
            }
            .animation(SaumMotion.adaptive(SaumMotion.quickFade, reduceMotion: reduceMotion), value: isLastStep)
        }
        .padding(.horizontal, 32)
        .padding(.top, 14)
        .padding(.bottom, 8)
    }

    private var bottomNavigationBar: some View {
        HStack(spacing: 12) {
            ZStack(alignment: .leading) {
                if let prev = OnboardingStepPlanner.previousStep(before: model.currentStep, in: steps) {
                    Button(state.t("onboarding.action.back")) {
                        go(to: prev)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .keyboardShortcut("[", modifiers: .command)
                    .transition(.opacity)
                } else {
                    Picker(state.t("settings.language"), selection: $state.language) {
                        Text(state.t("settings.language.system")).tag(AppLanguage.system)
                        Text(state.t("settings.language.zhHans")).tag(AppLanguage.zhHans)
                        Text(state.t("settings.language.en")).tag(AppLanguage.en)
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .controlSize(.regular)
                    .fixedSize()
                    .transition(.opacity)
                }
            }

            Spacer()

            let next = OnboardingStepPlanner.nextStep(after: model.currentStep, in: steps)
            let actionTitle = state.t(next == nil ? "onboarding.action.finish" : "onboarding.action.next")
            Button {
                if let next {
                    go(to: next)
                } else {
                    onComplete()
                }
            } label: {
                HStack(spacing: 5) {
                    Text(actionTitle)
                    Image(systemName: next == nil ? "checkmark" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .accessibilityHidden(true)
                }
                .fixedSize()
                .padding(.horizontal, SaumSpace.sm)
                .id(model.currentStep == .ready)
                .transition(.identity)
                .transaction { $0.animation = nil }
                .contentTransition(.identity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
        }
        .animation(reduceMotion ? nil : SaumMotion.panel, value: model.currentStep)
        .padding(.horizontal, 32)
        .padding(.vertical, 16)
    }

    private func go(to step: OnboardingStep) {
        guard model.select(step) else { return }
        if step == .permissions { model.refreshStatus(state) }
    }
}
