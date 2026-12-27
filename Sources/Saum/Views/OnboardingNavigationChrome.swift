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
                .fixedSize(horizontal: false, vertical: true)
            content
            Divider()
            bottomNavigationBar
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var topProgressBar: some View {
        ZStack {
            HStack(spacing: SaumSpace.md) {
                ForEach(steps) { step in
                    stepMark(step)
                }
            }
            .frame(height: 18)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: state.f("onboarding.progress.step_fmt", currentStepIndex + 1, steps.count, stepTitle)))
            .animation(SaumMotion.adaptive(SaumMotion.gentle, reduceMotion: reduceMotion), value: model.currentStep)

            HStack {
                Spacer()
                // Reserve the same title bar height on Ready without leaving a focusable action.
                Button(state.t("onboarding.action.skip")) { onSkip() }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .fixedSize()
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

    private func stepMark(_ step: OnboardingStep) -> some View {
        let active = step == model.currentStep
        let passed = (steps.firstIndex(of: step) ?? 0) < currentStepIndex
        let highContrast = colorSchemeContrast == .increased
        let ink = highContrast ? Color.primary : Color.accentColor
        let future = Color.primary.opacity(highContrast ? 0 : 0.46)
        let inactive = passed ? ink.opacity(highContrast ? 1 : 0.85) : future
        let pill = Capsule(style: .continuous)
        return pill
            .fill(active ? ink : inactive)
            .overlay {
                if highContrast {
                    pill.strokeBorder(Color.primary, lineWidth: SaumStroke.regular)
                }
            }
            .frame(width: active ? 26 : 8, height: 8)
    }

    private var bottomNavigationBar: some View {
        HStack(spacing: 12) {
            ZStack(alignment: .leading) {
                if let prev = OnboardingStepPlanner.previousStep(before: model.currentStep, in: steps) {
                    Button {
                        go(to: prev)
                    } label: {
                        HStack(spacing: SaumSpace.sm) {
                            Image(systemName: "chevron.backward")
                                .font(.caption.weight(.semibold))
                                .accessibilityHidden(true)
                            Text(state.t("onboarding.action.back"))
                        }
                        .frame(minWidth: 64)
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
                    .fixedSize()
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
            .animation(SaumMotion.adaptive(SaumMotion.quickFade, reduceMotion: reduceMotion), value: currentStepIndex == 0)

            Spacer(minLength: 16)

            let next = OnboardingStepPlanner.nextStep(after: model.currentStep, in: steps)
            let actionTitle = state.t(next == nil ? "onboarding.action.finish" : "onboarding.action.next")
            Button {
                if let next {
                    go(to: next)
                } else {
                    onComplete()
                }
            } label: {
                HStack(spacing: SaumSpace.sm) {
                    Text(actionTitle)
                    Image(systemName: next == nil ? "checkmark" : "chevron.forward")
                        .font(.caption.weight(.semibold))
                        .accessibilityHidden(true)
                }
                // Keep the default button and its focus ring stationary when the title changes.
                .frame(minWidth: 132)
                .contentTransition(.identity)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .fixedSize()
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 32)
        .padding(.top, 14)
        .padding(.bottom, 18)
    }

    private func go(to step: OnboardingStep) {
        guard model.select(step) else { return }
        if step == .permissions { model.refreshStatus(state) }
    }
}
