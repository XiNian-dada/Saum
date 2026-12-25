import SwiftUI
import SaumCore

struct HardwareHelperPrompt: View {
    let state: AppState
    let missingHint: String
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let upgrade = state.helperNeedsUpgrade
        SurfaceCard {
            HStack(alignment: .top, spacing: SaumSpace.section) {
                shieldBadge(upgrade: upgrade)
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: SaumSpace.xs) {
                        Text(state.t(upgrade ? "fans.helper.upgrade_title" : "fans.helper.missing_title"))
                            .font(.headline)
                            .accessibilityAddTraits(.isHeader)
                        Text(state.t(upgrade ? "fans.helper.upgrade_subtitle" : missingHint))
                            .font(.callout)
                            .foregroundStyle(BatteryInk.caption)
                    }
                    .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 10) {
                        if state.isManagingHelper {
                            HardwareHelperProgress(state: state)
                        } else {
                            Spacer(minLength: 0)
                            if upgrade { HardwareHelperMenu(state: state) }
                            Button(state.t(upgrade ? "fans.helper.upgrade" : "fans.helper.install")) {
                                state.installSMCHelper()
                            }
                            .compactPillButton(.prominent)
                            .buttonBorderShape(.capsule)
                            .fixedSize()
                            .disabled(state.systemProfileBusy)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
                }
            }
        }
    }

    private func shieldBadge(upgrade: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: SaumRadius.tile, style: .continuous)
        let tint = upgrade ? SaumPalette.info : BatteryInk.caption
        let increased = contrast == .increased
        return Image(systemName: upgrade ? "bolt.shield.fill" : "lock.shield.fill")
            .font(.title.weight(.medium))
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(BatteryInk(tint: increased ? Color.primary : tint))
            .frame(width: 36, height: 36)
            .background {
                shape.fill(LinearGradient(colors: [tint.opacity(0.16), tint.opacity(0.05)], startPoint: .top, endPoint: .bottom))
            }
            .overlay {
                shape.strokeBorder(Color.primary.opacity(increased ? 0.76 : 0.14), lineWidth: increased ? SaumStroke.increased : SaumStroke.hairline)
            }
            .accessibilityHidden(true)
    }
}

private struct HardwareHelperProgress: View {
    let state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 8) {
            if reduceMotion {
                Image(systemName: "hourglass").accessibilityHidden(true)
            } else {
                ProgressView().controlSize(.small).accessibilityHidden(true)
            }
            Text(state.t("fans.helper.managing"))
                .font(.subheadline)
                .foregroundStyle(BatteryInk.caption)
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
                Image(systemName: "checkmark.shield.fill")
                    .font(.body.weight(.medium))
                    .foregroundStyle(BatteryInk(tint: SaumPalette.normal))
                    .frame(width: 18, height: 18)
                    .accessibilityHidden(true)
                Text(state.t("fans.helper.installed_title"))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(BatteryInk.caption)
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
