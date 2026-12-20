import SaumCore
import SwiftUI

struct DiskDetailView: View {
    let state: AppState
    let volume: DiskVolume
    @State private var health: DiskHealth?
    @State private var request = 0
    @State private var reading = false

    var body: some View {
        VStack(spacing: 0) {
            header
            SaumHairlineDivider(prominent: true)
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
        .overlay { Text(state.t("disk.title")).font(.title3.weight(.semibold)) }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var capacity: some View {
        SurfaceCard {
            VStack(spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: volume.isSystem ? "internaldrive.fill" : "externaldrive.fill")
                        .font(.system(size: 23))
                        .foregroundStyle(Color.accentColor)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(volume.name)
                            .font(.title3.weight(.semibold))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(volume.name)
                        Text([volume.connection, volume.fileSystem, state.t(volume.isReadOnly ? "disk.read_only" : "disk.writable")]
                            .filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.subheadline)
                            .foregroundStyle(Color.readableSecondary)
                    }
                    Spacer(minLength: 0)
                    Text(state.f("overview.free_fmt", DiskVolume.capacity(volume.freeBytes)))
                        .font(.body.weight(.semibold))
                        .fixedSize()
                }
                AnimatedGaugeBar(progress: volume.usedPercent / 100, tint: volume.usedPercent > 90 ? SaumPalette.warning : .accentColor)
                    .accessibilityHidden(true)
                HStack {
                    Text(state.f("disk.used_fmt", DiskVolume.capacity(volume.usedBytes), volume.usedPercent))
                    Spacer()
                    Text(state.f("disk.total_fmt", DiskVolume.capacity(volume.totalBytes)))
                }
                .font(.subheadline)
                .foregroundStyle(Color.readableSecondary)
            }
        }
    }

    private var smart: some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label(state.t("disk.smart"), systemImage: "heart.text.square")
                        .font(.body.weight(.semibold))
                    Spacer()
                    if reading {
                        ProgressView().controlSize(.small)
                    } else if let health {
                        if let warning = health.hasWarning {
                            StatusBadge(text: state.t(warning ? "disk.warning" : "disk.passed"), color: warning ? SaumPalette.critical : SaumPalette.normal)
                        } else {
                            Text(state.t(health == .unsupported ? "disk.unsupported" : "disk.unavailable"))
                                .foregroundStyle(Color.readableSecondary)
                        }
                    }
                }
                if let health {
                    if health.hasWarning == true {
                        note("disk.warning_help")
                    }
                    switch health {
                    case .nvme(let log):
                        SaumHairlineDivider()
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
        Grid(alignment: .leading, horizontalSpacing: 22, verticalSpacing: 9) {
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
                SaumHairlineDivider()
                if !volume.model.isEmpty { item("disk.model", volume.model) }
                if let size = volume.deviceBytes { item("disk.device_size", DiskVolume.capacity(size)) }
                if let revision = volume.revision { item("disk.firmware", revision) }
                item("disk.id", volume.bsdName)
                item("disk.path", volume.path)
                if let rate = volume.rate(in: state.vitals) {
                    item("disk.activity", state.f("overview.disk_io_fmt", SaumFormat.rate(rate.readPerSec), SaumFormat.rate(rate.writePerSec)))
                }
            }
        }
    }

    private func item(_ key: String, _ value: String?) -> some View {
        HStack(spacing: 4) {
            Text(state.t(key)).foregroundStyle(Color.readableSecondary)
            Spacer(minLength: 0)
            Text(value ?? "—")
                .fontWeight(.medium)
                .truncationMode(.middle)
                .help(value ?? "—")
        }
        .font(.subheadline)
        .lineLimit(1)
        .minimumScaleFactor(0.86)
        .accessibilityElement(children: .combine)
    }

    private func note(_ key: String) -> some View {
        Text(state.t(key))
            .font(.callout)
            .foregroundStyle(Color.readableSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
