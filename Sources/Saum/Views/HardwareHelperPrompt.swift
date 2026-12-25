import SwiftUI
import SaumCore

struct HardwareHelperPrompt: View {
    let state: AppState
    let missingHint: String

    var body: some View {
        let upgrade = state.helperNeedsUpgrade
        SurfaceCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: upgrade ? "bolt.shield.fill" : "lock.shield.fill")
                        .foregroundStyle(upgrade ? SaumPalette.info : Color.readableSecondary)
                        .padding(.top, 2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(state.t(upgrade ? "fans.helper.upgrade_title" : "fans.helper.missing_title"))
                            .font(.callout.weight(.semibold))
                        Text(state.t(upgrade ? "fans.helper.upgrade_subtitle" : missingHint))
                            .font(.subheadline)
                            .foregroundStyle(Color.readableSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                HStack(spacing: 8) {
                    if state.isManagingHelper {
                        HardwareHelperProgress(state: state)
                    } else {
                        Spacer(minLength: 0)
                        if upgrade { HardwareHelperMenu(state: state) }
                        Button(state.t(upgrade ? "fans.helper.upgrade" : "fans.helper.install")) {
                            state.installSMCHelper()
                        }
                        .compactPillButton(.prominent)
                        .fixedSize()
                        .disabled(state.systemProfileBusy)
                    }
                }
            }
        }
    }
}

private struct HardwareHelperProgress: View {
    let state: AppState

    var body: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
                .accessibilityHidden(true)
            Text(state.t("fans.helper.managing"))
                .font(.subheadline)
                .foregroundStyle(Color.readableSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct HardwareHelperReadyRow: View {
    let state: AppState

    var body: some View {
        if state.isManagingHelper {
            HardwareHelperProgress(state: state)
        } else {
            HStack(spacing: 6) {
                Image(systemName: "bolt.shield.fill")
                    .font(.caption)
                    .foregroundStyle(SaumPalette.normal)
                    .accessibilityHidden(true)
                Text(state.t("fans.helper.installed_title"))
                    .font(.subheadline)
                    .foregroundStyle(Color.readableSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                HardwareHelperMenu(state: state)
            }
        }
    }
}

private struct HardwareHelperMenu: View {
    let state: AppState
    private enum Action { case reinstall, remove }
    @State private var pending: Action?

    var body: some View {
        Menu {
            if state.helperIsReady {
                Button(state.t("fans.helper.reinstall_menu")) { pending = .reinstall }
                Divider()
            }
            Button(state.t("fans.helper.uninstall"), role: .destructive) { pending = .remove }
        } label: {
            Label(state.t("fans.helper.options"), systemImage: "ellipsis.circle")
                .labelStyle(.iconOnly)
                .font(.body)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(state.systemProfileBusy)
        .accessibilityIdentifier("smc.helper.options")
        .accessibilityLabel(state.t("fans.helper.options"))
        .help(state.t("fans.helper.options"))
        .confirmationDialog(
            state.t(pending == .reinstall ? "fans.helper.reinstall_title" : "fans.helper.remove_title"),
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
            titleVisibility: .visible, presenting: pending
        ) { action in
            switch action {
            case .reinstall:
                Button(state.t("fans.helper.reinstall")) { state.installSMCHelper() }
                    .disabled(state.systemProfileBusy || !state.helperIsReady)
            case .remove:
                Button(state.t("fans.helper.uninstall"), role: .destructive) { state.uninstallSMCHelper() }
                    .disabled(state.systemProfileBusy)
            }
            Button(state.t("common.cancel"), role: .cancel) {}
        } message: { action in
            Text(state.t(action == .reinstall ? "fans.helper.reinstall_message" : "fans.helper.remove_message"))
        }
    }
}
