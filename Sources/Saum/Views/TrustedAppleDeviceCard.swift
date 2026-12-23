import SwiftUI
import SaumCore

struct TrustedAppleDeviceCard: View {
    let state: AppState
    let monitor: TrustedAppleDeviceMonitor
    let device: TrustedAppleDeviceTelemetry
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isExpanded: Bool { monitor.expandedDeviceIDs.contains(device.id) }

    var body: some View {
        VStack(spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : SaumMotion.gentle) { monitor.setExpanded(device.id, expanded: !isExpanded) }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: rowSymbol)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 34, height: 34)
                        .background(
                            Color.accentColor.opacity(0.12),
                            in: RoundedRectangle(cornerRadius: SaumRadius.control, style: .continuous)
                        )
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(device.name)
                            .font(.body.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                        Text(rowDetail)
                            .font(.subheadline)
                            .monospacedDigit()
                            .foregroundStyle(Color.readableSecondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 8)

                    if device.chargePercent != nil || device.cycleCount != nil {
                        VStack(alignment: .trailing, spacing: 3) {
                            if device.chargePercent != nil { Text(chargeText).font(.body.weight(.semibold)) }
                            if device.cycleCount != nil { Text(cycleText).font(.subheadline).foregroundStyle(Color.readableSecondary) }
                        }
                        .monospacedDigit()
                        .fixedSize()
                    }

                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.readableSecondary)
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .interactiveRow(cornerRadius: SaumRadius.subcard)
            }
            .buttonStyle(OverviewMetricButtonStyle())
            .accessibilityValue(Text(state.t(isExpanded ? "common.expanded" : "common.collapsed")))
            .help(state.t(isExpanded ? "trusted_device.collapse" : "trusted_device.expand"))

            if isExpanded {
                details
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            SaumHairlineDivider()
            detailRow("trusted_device.model", value: device.productType)
            if device.chargePercent == nil { detailRow("settings.overview.battery", value: chargeText) }
            if device.cycleCount == nil { detailRow("trusted_device.cycles", value: cycleText) }
            if let version = device.operatingSystem {
                detailRow("trusted_device.os", value: version)
            }
            if let temperature = device.temperatureC {
                detailRow("trusted_device.temperature", value: state.f("trusted_device.temperature_fmt", temperature))
            }
            if let raw = device.rawMaximumCapacityMAh, let design = device.designCapacityMAh {
                detailRow("trusted_device.capacity", value: state.f("trusted_device.capacity_fmt", raw, design))
            }
            if let total = device.storageCapacityBytes {
                detailRow("trusted_device.storage", value: storageText(total: total, available: device.storageAvailableBytes))
            }
            if device.healthEstimatePercent != nil {
                Text(state.t("trusted_device.health_note"))
                    .font(.caption)
                    .foregroundStyle(Color.readableSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
            }
        }
    }

    private var rowDetail: String {
        let health = device.healthEstimatePercent.map { state.f("trusted_device.health_fmt", $0) }
            ?? state.t("trusted_device.health_unavailable")
        let powerKey = device.isCharging == true ? "trusted_device.charging"
            : device.isExternallyConnected == true ? "trusted_device.on_power"
            : device.isExternallyConnected == false ? "trusted_device.on_battery" : nil
        return [health, powerKey.map { state.t($0) }].compactMap { $0 }.joined(separator: " · ")
    }

    private var chargeText: String {
        device.chargePercent.map { state.f("trusted_device.charge_fmt", $0) }
            ?? state.t("trusted_device.charge_unavailable")
    }

    private var cycleText: String {
        device.cycleCount.map { state.f("trusted_device.cycles_fmt", $0) }
            ?? state.t("trusted_device.cycles_unavailable")
    }

    private var rowSymbol: String {
        device.productType.hasPrefix("iPhone") ? "iphone" : "ipad.landscape"
    }

    private func detailRow(_ key: String, value: String) -> some View {
        HStack(spacing: 12) {
            Text(state.t(key)).foregroundStyle(Color.readableSecondary)
            Spacer(minLength: 4)
            Text(value).multilineTextAlignment(.trailing)
        }
        .font(.caption)
        .monospacedDigit()
        .lineLimit(2)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func storageText(total: UInt64, available: UInt64?) -> String {
        guard let available else { return DiskVolume.capacity(total) }
        return state.f("trusted_device.storage_fmt", DiskVolume.capacity(total), DiskVolume.capacity(available))
    }
}
