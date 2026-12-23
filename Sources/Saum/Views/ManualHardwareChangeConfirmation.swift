import SwiftUI
import SaumCore

struct ManualHardwareChangeConfirmation: ViewModifier {
    @Bindable var state: AppState
    @Binding var request: ManualHardwareChange?
    @State private var hardwareBusy = false
    let onConfirm: (ManualHardwareChange) -> Void

    func body(content: Content) -> some View {
        content.confirmationDialog(
            state.t(request?.confirmationTitleKey ?? "common.confirm"),
            isPresented: Binding(
                get: { request != nil },
                set: { if !$0 { request = nil } }
            ),
            presenting: request
        ) { change in
            Button(state.t(change.confirmationActionTitleKey)) {
                request = nil
                guard !state.systemProfileBusy else {
                    hardwareBusy = true
                    return
                }
                change.performIfConfirmed(true, operation: onConfirm)
            }
            .disabled(state.systemProfileBusy)
            Button(state.t("common.cancel"), role: .cancel) {
                change.performIfConfirmed(false, operation: onConfirm)
                request = nil
            }
        } message: { change in
            Text(state.t(change.confirmationMessageKey))
        }
        .alert(state.t("settings.profiles.busy"), isPresented: $hardwareBusy) {}
    }
}

extension View {
    func manualHardwareChangeConfirmation(
        state: AppState,
        request: Binding<ManualHardwareChange?>,
        onConfirm: @escaping (ManualHardwareChange) -> Void
    ) -> some View {
        modifier(ManualHardwareChangeConfirmation(state: state, request: request, onConfirm: onConfirm))
    }
}
