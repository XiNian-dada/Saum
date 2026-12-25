import SaumCore
import SwiftUI

struct DiskDetailView: View {
    let state: AppState
    let volume: DiskVolume
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var health: DiskHealth?
    @State private var request = 0
    @State private var reading = false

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
        .task(id: request) {
            reading = true
            let result = await state.disks.inventory.health(for: volume)
            guard !Task.isCancelled, state.disks.selection?.id == volume.id else { return }
            health = result
            reading = false
        }
    }

    private func close() {
        state.disks.selection = nil
    }

    private var header: some View {
        HStack {
            Button(action: close) {
                Label(state.t("tab.overview"), systemImage: "chevron.left")
            }
            .keyboardShortcut(.cancelAction)
            Spacer()
            Button {
                state.disks.revision &+= 1
                request &+= 1
            } label: {
                Label(state.t("header.refresh.help"), systemImage: "arrow.clockwise")
                    .labelStyle(.iconOnly)
            }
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
                    let free = Text(state.f("overview.free_fmt", DiskVolume.capacity(volume.freeBytes)))
                        .font(.body.weight(.semibold))
                        .monospacedDigit()
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            volumeIdentity
                            Spacer(minLength: 0)
                            free.fixedSize()
                        }
                        VStack(alignment: .leading, spacing: SaumSpace.sm) {
                            volumeIdentity
                            free
                        }
                    }
                    AnimatedGaugeBar(progress: volume.usedPercent / 100, tint: volume.usedPercent > 90 ? SaumPalette.warning : .accentColor)
                        .accessibilityHidden(true)
                    let used = Text(state.f("disk.used_fmt", DiskVolume.capacity(volume.usedBytes), volume.usedPercent))
                    let total = Text(state.f("disk.total_fmt", DiskVolume.capacity(volume.totalBytes)))
                    ViewThatFits(in: .horizontal) {
                        HStack {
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
                            StatusBadge(text: state.t(warning ? "disk.warning" : "disk.passed"), color: warning ? SaumPalette.critical : SaumPalette.normal)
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
                        Divider()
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
        Grid(alignment: .topLeading, horizontalSpacing: SaumSpace.content, verticalSpacing: 9) {
            GridRow {
                item("disk.temp", log.temperatureC.map { state.f("disk.temp_fmt", $0) })
                item("disk.wear", "\(log.percentageUsed)%")
            }
            GridRow {
                item("disk.spare", log.sparePercent.map { "\($0)%" })
                item("disk.errors", log.mediaErrors.map(String.init))
            }
            GridRow {
                item("disk.read", log.bytesRead.map(DiskVolume.capacity))
                item("disk.written", log.bytesWritten.map(DiskVolume.capacity))
            }
            GridRow {
                item("disk.hours", log.powerOnHours.map { state.f("disk.hours_fmt", String($0)) })
                item("disk.cycles", log.powerCycles.map(String.init))
            }
            GridRow {
                item("disk.unsafe", log.unsafeShutdowns.map(String.init))
                item("disk.warning_bits", String(format: "0x%02X", log.criticalWarning))
            }
        }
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
