import SwiftUI
import SaumCore

struct TrustedAppleDeviceCard: View {
    let state: AppState
    let monitor: TrustedAppleDeviceMonitor
    let device: TrustedAppleDeviceTelemetry
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    private var isExpanded: Bool { monitor.expandedDeviceIDs.contains(device.id) }
    private var secondary: Color { .overviewSecondary(contrast) }

    private var displayName: String {
        let name = device.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? model : name
    }

    private var model: String {
        let type = device.productType.trimmingCharacters(in: .whitespacesAndNewlines)
        return type.isEmpty ? "—" : type
    }

    var body: some View {
        VStack(spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : SaumMotion.panel) { monitor.setExpanded(device.id, expanded: !isExpanded) }
            } label: {
                HStack(spacing: SaumSpace.md) {
                    OverviewSymbolTile(symbol: rowSymbol, tint: .accentColor, size: 34, radius: SaumRadius.tile)
                        .font(.title3.weight(.medium))
                        .padding(.trailing, SaumSpace.xs)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(displayName)
                            .font(.body.weight(.semibold))
                            .lineLimit(isExpanded ? nil : 2)
                            .truncationMode(.middle)
                        rowDetail
                            .font(.subheadline)
                            .foregroundStyle(secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)

                    batteryReadings

                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(secondary)
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                        .accessibilityHidden(true)
                }
                .monospacedDigit()
                .padding(.horizontal, SaumSpace.section)
                .padding(.vertical, 9)
                .interactiveRow(cornerRadius: SaumRadius.subcard)
            }
            .buttonStyle(OverviewMetricButtonStyle())
            .modifier(OverviewButtonFocus(radius: SaumRadius.subcard))
            .accessibilityValue(Text(state.t(isExpanded ? "common.expanded" : "common.collapsed")))
            .accessibilityHint(Text(state.t(isExpanded ? "trusted_device.collapse" : "trusted_device.expand")))
            .help(state.t(isExpanded ? "trusted_device.collapse" : "trusted_device.expand"))

            if isExpanded {
                details
                    .padding(.horizontal, SaumSpace.section)
                    .padding(.bottom, 10)
                    .transition(reduceMotion ? .opacity : .appleReveal)
            }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: SaumSpace.sm) {
            Divider()
            detailRow("trusted_device.model", value: model)
            if device.chargePercent == nil { detailRow("settings.overview.battery", value: chargeText) }
            if device.cycleCount == nil { detailRow("trusted_device.cycles", value: cycleText) }
            if let version = device.operatingSystem?.trimmingCharacters(in: .whitespacesAndNewlines), !version.isEmpty {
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
                    .foregroundStyle(secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, SaumSpace.xxs)
            }
        }
    }

    @ViewBuilder
    private var rowDetail: some View {
        let health = device.healthEstimatePercent.map { state.f("trusted_device.health_fmt", $0) }
            ?? state.t("trusted_device.health_unavailable")
        let powerKey = device.isCharging == true ? "trusted_device.charging"
            : device.isExternallyConnected == true ? "trusted_device.on_power"
            : device.isExternallyConnected == false ? "trusted_device.on_battery" : nil
        if let powerKey {
            let power = state.t(powerKey)
            ViewThatFits(in: .horizontal) {
                Text(verbatim: "\(health) · \(power)").fixedSize()
                VStack(alignment: .leading, spacing: SaumSpace.xxs) {
                    Text(health)
                    Text(power)
                }
            }
        } else {
            Text(health)
        }
    }

    @ViewBuilder
    private var batteryReadings: some View {
        if device.chargePercent != nil || device.cycleCount != nil {
            VStack(alignment: .trailing, spacing: 3) {
                if device.chargePercent != nil {
                    HStack(spacing: SaumSpace.xxs) {
                        if device.isCharging == true {
                            Image(systemName: "bolt.fill")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(OverviewGlyphInk(tint: SaumPalette.normal))
                                .accessibilityHidden(true)
                        }
                        Text(chargeText)
                            .font(.body.weight(.semibold))
                            .fontDesign(.rounded)
                    }
                }
                if device.cycleCount != nil {
                    Text(cycleText)
                        .font(.subheadline)
                        .foregroundStyle(secondary)
                }
            }
            .fixedSize()
        }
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
        let label = Text(state.t(key)).foregroundStyle(secondary)
        let reading = Text(value).fontWeight(.medium)
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                label.fixedSize()
                Spacer(minLength: SaumSpace.section)
                reading.fixedSize()
            }
            VStack(alignment: .leading, spacing: SaumSpace.xxs) {
                label
                reading
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.subheadline)
        .monospacedDigit()
        .fixedSize(horizontal: false, vertical: true)
    }

    private func storageText(total: UInt64, available: UInt64?) -> String {
        guard total > 0 else { return "—" }
        guard let available else { return DiskVolume.capacity(total) }
        return state.f("trusted_device.storage_fmt", DiskVolume.capacity(total), DiskVolume.capacity(available))
    }
}
