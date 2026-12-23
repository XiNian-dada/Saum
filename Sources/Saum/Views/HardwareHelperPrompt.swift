import SwiftUI
import SaumCore

struct HardwareHelperPrompt: View {
    let state: AppState
    let missingHint: String

    var body: some View {
        let upgrade = state.helperNeedsUpgrade
        SurfaceCard(padding: 14) {
            HStack(spacing: 10) {
                Image(systemName: upgrade ? "bolt.shield.fill" : "lock.shield.fill")
                    .foregroundStyle(SaumPalette.warning)
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.t(upgrade ? "fans.helper.upgrade_title" : "fans.helper.missing_title"))
                        .font(.callout.weight(.semibold))
                    Text(state.t(upgrade ? "fans.helper.upgrade_subtitle" : missingHint))
                        .font(.subheadline)
                        .foregroundStyle(Color.readableSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if state.isManagingHelper {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel(state.t("fans.helper.managing"))
                } else {
                    Button(state.t(upgrade ? "fans.helper.upgrade" : "fans.helper.install")) {
                        state.installSMCHelper()
                    }
                    .compactPillButton(.prominent)
                    .fixedSize()
                    if upgrade { HardwareHelperMenu(state: state) }
                }
            }
        }
    }
}

struct HardwareHelperMenu: View {
    let state: AppState
    @State private var confirmingRemoval = false

    var body: some View {
        Menu {
            Button(state.t("fans.helper.uninstall"), role: .destructive) { confirmingRemoval = true }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.body)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(state.systemProfileBusy)
        .accessibilityLabel(state.t("fans.helper.options"))
        .help(state.t("fans.helper.options"))
        .confirmationDialog(state.t("fans.helper.remove_title"), isPresented: $confirmingRemoval) {
            Button(state.t("fans.helper.uninstall"), role: .destructive) { state.uninstallSMCHelper() }
            Button(state.t("common.cancel"), role: .cancel) {}
        } message: {
            Text(state.t("fans.helper.remove_message"))
        }
    }
}
