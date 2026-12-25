import SaumCore
import SwiftUI

struct DiskDetailView: View {
    let state: AppState
    let volume: DiskVolume
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var sample: (volumeID: DiskVolume.ID, health: DiskHealth)?
    @State private var request = 0
    @State private var reading = false

    private struct HealthRequest: Equatable {
        let volumeID: DiskVolume.ID
        let revision: Int
    }

    private var health: DiskHealth? {
        sample?.volumeID == volume.id ? sample?.health : nil
    }

    private var secondaryText: Color {
        contrast == .increased ? .primary : .readableSecondary
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(spacing: 12) {
                    capacity
                    smart
                    device
                }
                .padding(16)
            }
        }
        .monospacedDigit()
        .onExitCommand(perform: close)
        .task(id: HealthRequest(volumeID: volume.id, revision: request)) {
            reading = true
            let result = await state.disks.inventory.health(for: volume)
            guard !Task.isCancelled, state.disks.selection?.id == volume.id else { return }
            sample = (volume.id, result)
            reading = false
        }
    }

    private func close() {
        guard state.disks.selection?.id == volume.id else { return }
        state.disks.selection = nil
    }

    private var header: some View {
        HStack {
            Button(action: close) {
                Label(state.t("tab.overview"), systemImage: "chevron.left")
            }
            .keyboardShortcut(.cancelAction)
            .modifier(InstrumentControlFocus())
            Spacer()
            Button {
                state.disks.revision &+= 1
                request &+= 1
            } label: {
                Label(state.t("header.refresh.help"), systemImage: "arrow.clockwise")
                    .labelStyle(.iconOnly)
            }
            .modifier(InstrumentControlFocus())
            .disabled(reading)
            .help(state.t("header.refresh.help"))
        }
        .buttonStyle(.bordered)
        .overlay {
            Text(state.t("disk.title"))
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
                .allowsHitTesting(false)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var capacity: some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 10) {
                if volume.totalBytes > 0 {
                    let available = min(volume.freeBytes, volume.totalBytes)
                    let free = Text(state.f("overview.free_fmt", DiskVolume.capacity(available)))
                        .font(.title2.weight(.semibold))
                        .fontDesign(.rounded)
                        .appleNumericRoll(value: Double(available))
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            volumeIdentity
                            Spacer(minLength: SaumSpace.sm)
                            free.fixedSize()
                        }
                        VStack(alignment: .leading, spacing: SaumSpace.sm) {
                            volumeIdentity
                            free
                        }
                    }
                    capacityBar
                    let used = Text(state.f("disk.used_fmt", DiskVolume.capacity(volume.usedBytes), volume.usedPercent))
                        .font(.callout.weight(.semibold))
                        .fontDesign(.rounded)
                        .foregroundStyle(Color.primary)
                        .appleNumericRoll(value: Double(volume.usedBytes))
                    let total = Text(state.f("disk.total_fmt", DiskVolume.capacity(volume.totalBytes)))
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline) {
                            used
                            Spacer()
                            total
                        }
                        VStack(alignment: .leading, spacing: SaumSpace.xxs) {
                            used
                            total
                        }
                    }
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(secondaryText)
                } else {
                    volumeIdentity
                    Text(state.t("disk.unavailable"))
                        .foregroundStyle(secondaryText)
                }
            }
        }
    }

    private var capacityBar: some View {
        let fraction = CGFloat(min(1, max(0, volume.usedPercent / 100)))
        let tint = volume.usedPercent > 90 ? SaumPalette.warning : Color.accentColor
        let end = contrast == .increased || reduceTransparency ? tint : tint.opacity(0.78)
        return GeometryReader { geometry in
            Capsule()
                .fill(LinearGradient(colors: [tint, end], startPoint: .leading, endPoint: .trailing))
                .frame(width: geometry.size.width * fraction)
                .animation(reduceMotion ? nil : SaumMotion.metric, value: fraction)
        }
        .modifier(CapacityTrack())
        .accessibilityHidden(true)
    }

    private var volumeIdentity: some View {
        HStack(spacing: 10) {
            Image(systemName: volume.isSystem ? "internaldrive.fill" : "externaldrive.fill")
                .font(.title2)
                .foregroundStyle(contrast == .increased ? Color.primary : Color.accentColor)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                let name = volume.name.isEmpty ? volume.bsdName : volume.name
                Text(name)
                    .font(.title3.weight(.semibold))
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .help(name)
                Text([volume.connection, volume.fileSystem, state.t(volume.isReadOnly ? "disk.read_only" : "disk.writable")]
                    .filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.subheadline)
                    .foregroundStyle(secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var smart: some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label(state.t("disk.smart"), systemImage: "heart.text.square")
                        .font(.body.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    if reading || health == nil {
                        if reduceMotion {
                            Text(state.t("settings.updates.checking"))
                                .foregroundStyle(secondaryText)
                        } else {
                            ProgressView()
                                .controlSize(.small)
                                .accessibilityLabel(state.t("settings.updates.checking"))
                        }
                    } else if let health {
                        if let warning = health.hasWarning {
                            StatusBadge(text: state.t(warning ? "disk.warning" : "disk.passed"), color: warning ? SaumPalette.warning : SaumPalette.normal)
                        } else {
                            Text(state.t(health == .unsupported ? "disk.unsupported" : "disk.unavailable"))
                                .foregroundStyle(secondaryText)
                        }
                    }
                }
                if let health {
                    if health.hasWarning == true {
                        note("disk.warning_help")
                    }
                    switch health {
                    case .nvme(let log):
                        metrics(log)
                    case .ata:
                        note("disk.ata_help")
                    case .unsupported:
                        note(volume.connection == "USB" ? "disk.usb_help" : "disk.unsupported_help")
                    case .unavailable:
                        note("disk.unavailable_help")
                    }
                }
            }
        }
    }

    private func metrics(_ log: NVMeHealth) -> some View {
        Grid(alignment: .topLeading, horizontalSpacing: SaumSpace.md, verticalSpacing: SaumSpace.md) {
            GridRow {
                metricTile("disk.temp", log.temperatureC.map { state.f("disk.temp_fmt", $0) })
                metricTile("disk.wear", "\(log.percentageUsed)%")
            }
            GridRow {
                metricTile("disk.spare", log.sparePercent.map { "\($0)%" })
                metricTile("disk.errors", log.mediaErrors.map(String.init))
            }
            GridRow {
                metricTile("disk.read", log.bytesRead.map(DiskVolume.capacity))
                metricTile("disk.written", log.bytesWritten.map(DiskVolume.capacity))
            }
            GridRow {
                metricTile("disk.hours", log.powerOnHours.map { state.f("disk.hours_fmt", String($0)) })
                metricTile("disk.cycles", log.powerCycles.map(String.init))
            }
            GridRow {
                metricTile("disk.unsafe", log.unsafeShutdowns.map(String.init))
                metricTile("disk.warning_bits", String(format: "0x%02X", log.criticalWarning), warning: log.criticalWarning != 0)
            }
        }
    }

    private func metricTile(_ key: String, _ value: String?, warning: Bool = false) -> some View {
        let title = state.t(key)
        let detail = value ?? state.t("disk.unavailable")
        return VStack(alignment: .leading, spacing: SaumSpace.xs) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(secondaryText)
            Text(verbatim: value ?? "—")
                .font(.title3.weight(.semibold))
                .fontDesign(.rounded)
                .monospacedDigit()
                .foregroundStyle(warning && contrast != .increased ? SaumPalette.warning : Color.primary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, 10)
        .padding(.vertical, SaumSpace.md)
        .background(InstrumentWell(radius: SaumRadius.tile))
        .help(detail)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(detail)
    }

    private var device: some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 9) {
                Label(state.t("disk.hardware"), systemImage: "cpu")
                    .font(.body.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Divider()
                if !volume.model.isEmpty { item("disk.model", volume.model) }
                if let size = volume.deviceBytes, size > 0 { item("disk.device_size", DiskVolume.capacity(size)) }
                if let revision = volume.revision { item("disk.firmware", revision) }
                item("disk.id", volume.bsdName)
                item("disk.path", volume.path)
                item("disk.activity", volume.rate(in: state.vitals).map {
                    state.f("overview.disk_io_fmt", SaumFormat.rate($0.readPerSec), SaumFormat.rate($0.writePerSec))
                })
            }
        }
    }

    private func item(_ key: String, _ value: String?) -> some View {
        let label = Text(state.t(key)).foregroundStyle(secondaryText)
        let available = value.flatMap { $0.isEmpty ? nil : $0 }
        let valueText = Text(available ?? "—").fontWeight(.medium).monospacedDigit()
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) {
                label
                Spacer(minLength: 0)
                valueText
            }
            VStack(alignment: .leading, spacing: SaumSpace.xxs) {
                label
                valueText.fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.subheadline)
        .help(available ?? state.t("disk.unavailable"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.t(key))
        .accessibilityValue(available ?? state.t("disk.unavailable"))
    }

    private func note(_ key: String) -> some View {
        Text(state.t(key))
            .font(.callout)
            .foregroundStyle(secondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }
}
