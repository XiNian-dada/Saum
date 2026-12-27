import AppKit
import SwiftUI
import UniformTypeIdentifiers
import SaumCore

struct SettingsClipboardSection: View {
    static let clearActionsID = "clipboardClearActions"
    private static let excludedAppBatchSize = 12
    private static let excludedAppRetryDelay: Duration = .seconds(30)

    @Bindable var state: AppState
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var confirmsClearAll = false
    @State private var confirmsClearUnpinned = false
    @State private var excludedAppDetails: [String: ExcludedAppDetails] = [:]
    @State private var excludedAppRetryAfter: [String: ContinuousClock.Instant] = [:]
    @State private var excludedAppWorker: Task<Void, Never>?
    @State private var excludedAppRetryWait: Task<Void, Never>?
    @State private var excludedAppsVisible = false

    private struct ExcludedAppDetails {
        let displayName: String
        let icon: NSImage?
    }

    private struct ResolvedExcludedApp: Sendable {
        let identifier: String
        let displayName: String?
        let icon: CGImage?
    }

    var body: some View {
        generalSection
        privacySection
        storageSection
            .confirmationDialog(
                state.t("settings.clipboard.clear_unpinned_confirm.title"),
                isPresented: $confirmsClearUnpinned,
                titleVisibility: .visible
            ) {
                Button(state.t("settings.clipboard.clear_unpinned_confirm.confirm"), role: .destructive) {
                    AppDelegate.sharedDelegate.clipboardMonitor?.clearUnpinned()
                }
                Button(state.t("settings.clipboard.clear_confirm.cancel"), role: .cancel) {}
            } message: {
                Text(state.t("settings.clipboard.clear_unpinned_confirm.message"))
            }
            .confirmationDialog(
                state.t("settings.clipboard.clear_confirm.title"),
                isPresented: $confirmsClearAll,
                titleVisibility: .visible
            ) {
                Button(state.t("settings.clipboard.clear_confirm.confirm"), role: .destructive) {
                    AppDelegate.sharedDelegate.clipboardMonitor?.clearAll()
                }
                Button(state.t("settings.clipboard.clear_confirm.cancel"), role: .cancel) {}
            } message: {
                Text(state.t("settings.clipboard.clear_confirm.message"))
            }
    }

    private var generalSection: some View {
        Section(state.t("settings.clipboard.section.general")) {
            Toggle(isOn: setting(\.clipboardHistoryEnabled)) {
                Text(state.t("settings.clipboard.enable"))
                Text(state.t("settings.clipboard.enable.subtitle"))
            }
            .settingsAnchor("settings.clipboard.enable")

            Picker(state.t("settings.clipboard.max_items"), selection: setting(\.clipboardMaxItems)) {
                ForEach(ClipboardCaptureLimits.allowedHistoryCounts, id: \.self) { count in
                    Text("\(count)")
                        .monospacedDigit()
                        .tag(count)
                }
            }
            .pickerStyle(.menu)
            .settingsAnchor("settings.clipboard.max_items")

            Toggle(isOn: setting(\.clipboardStoreImages)) {
                Text(state.t("settings.clipboard.store_images"))
                Text(state.t("settings.clipboard.store_images.subtitle"))
            }
            .settingsAnchor("settings.clipboard.store_images")

            VStack(alignment: .leading, spacing: SaumSpace.xs) {
                Toggle(isOn: setting(\.clipboardAutoPaste)) {
                    Text(state.t("settings.clipboard.auto_paste"))
                    Text(state.t("settings.clipboard.auto_paste.subtitle"))
                }
                if state.prefs.clipboardHistoryEnabled && state.prefs.clipboardAutoPaste && !ClipboardPanelController.canSynthesizePaste {
                    HStack(spacing: SaumSpace.md) {
                        Label {
                            Text(state.t("settings.clipboard.auto_paste.needs_ax"))
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(contrast == .increased ? Color.primary : SaumPalette.warning)
                        }
                        .font(.subheadline)
                        Spacer(minLength: SaumSpace.md)
                        Button(state.t("settings.shelf.perm.authorize")) {
                            state.onRequestAccessibilityPermission?()
                        }
                        .controlSize(.small)
                        .fixedSize()
                    }
                    .padding(.top, SaumSpace.xs)
                }
            }
            .settingsAnchor("settings.clipboard.auto_paste")
        }
    }

    private var privacySection: some View {
        let bundleIDs = state.prefs.clipboardExcludedBundleIDs
        return Section {
            Toggle(isOn: setting(\.clipboardIgnoreConcealed)) {
                Text(state.t("settings.clipboard.ignore_concealed"))
                Text(state.t("settings.clipboard.ignore_concealed.subtitle"))
            }
            .settingsAnchor("settings.clipboard.ignore_concealed")

            Toggle(isOn: setting(\.clipboardSkipSensitivePatterns)) {
                Text(state.t("settings.clipboard.skip_sensitive_patterns"))
                Text(state.t("settings.clipboard.skip_sensitive_patterns.subtitle"))
            }
            .settingsAnchor("settings.clipboard.skip_sensitive_patterns")

            VStack(alignment: .leading, spacing: SaumSpace.md) {
                HStack {
                    Text(state.t("settings.clipboard.excluded_apps"))
                    Spacer()
                    Button(state.t("settings.clipboard.choose_app"), action: chooseApp)
                }
                ForEach(bundleIDs, id: \.self) { identifier in
                    let details = excludedAppDetails[identifier]
                    let displayLabel = details?.displayName ?? identifier
                    HStack(spacing: SaumSpace.md) {
                        if let icon = details?.icon {
                            Image(nsImage: icon)
                                .resizable()
                                .interpolation(.high)
                                .frame(width: 20, height: 20)
                                .accessibilityHidden(true)
                        } else {
                            Image(systemName: "app")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .frame(width: 20, height: 20)
                                .accessibilityHidden(true)
                        }
                        Text(displayLabel)
                            .font(details == nil ? .callout.monospaced() : .callout)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(identifier)
                        Spacer()
                        Button {
                            state.prefs.clipboardExcludedBundleIDs.removeAll { $0 == identifier }
                            sync()
                        } label: {
                            Image(systemName: "minus.circle")
                                .foregroundStyle(contrast == .increased ? Color.primary : Color.secondary)
                                .frame(width: 24, height: 24)
                                .contentShape(Rectangle())
                                .contentShape(.focusEffect, Circle())
                        }
                        .buttonStyle(.borderless)
                        .help(state.f("settings.clipboard.excluded_apps.remove_fmt", displayLabel))
                        .accessibilityLabel(state.f("settings.clipboard.excluded_apps.remove_fmt", displayLabel))
                    }
                }
            }
            .settingsAnchor("settings.clipboard.excluded_apps")
        } header: {
            Text(state.t("settings.clipboard.section.privacy"))
                .settingsAnchor("settings.clipboard.section.privacy")
        }
        .onAppear {
            excludedAppsVisible = true
            scheduleExcludedAppDetails()
        }
        .onChange(of: bundleIDs) { _, _ in scheduleExcludedAppDetails() }
        .onDisappear {
            excludedAppsVisible = false
            excludedAppRetryWait?.cancel()
        }
    }

    private var storageSection: some View {
        Section {
            HStack(spacing: SaumSpace.md) {
                Button {
                    AppDelegate.sharedDelegate.clipboardPanelController?.show()
                } label: {
                    Text(state.t("settings.clipboard.open_panel"))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.link)

                if state.prefs.globalHotkeysEnabled && state.prefs.hotkeyToggleClipboard {
                    let keycap = RoundedRectangle(cornerRadius: SaumRadius.insetRow, style: .continuous)
                    Text(state.prefs.effectiveHotkeyBinding(for: .toggleClipboardHistory).shortcutBadge)
                        .font(.callout.monospaced().weight(.medium))
                        .foregroundStyle(contrast == .increased ? Color.primary : Color.secondary)
                        .fixedSize()
                        .padding(.horizontal, SaumSpace.sm)
                        .padding(.vertical, SaumSpace.xxs)
                        .background(Color.primary.opacity(0.045), in: keycap)
                        .overlay {
                            keycap.strokeBorder(Color.primary.opacity(contrast == .increased ? 0.55 : 0.14), lineWidth: SaumStroke.regular)
                        }
                } else {
                    HStack(spacing: SaumSpace.sm) {
                        Text(state.t("settings.clipboard.shortcut.unavailable"))
                            .foregroundStyle(contrast == .increased ? Color.primary : Color.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button(state.t("settings.clipboard.shortcut.configure")) {
                            state.openSettings(section: .general)
                        }
                        .buttonStyle(.link)
                    }
                    .font(.caption)
                }
            }
            .settingsAnchor("settings.clipboard.open_panel")

            HStack(spacing: SaumSpace.md) {
                Spacer()
                Button(role: .destructive) {
                    confirmsClearUnpinned = true
                } label: {
                    Text(state.t("settings.clipboard.clear_unpinned"))
                        .foregroundStyle(SaumPalette.critical)
                }
                .settingsAnchor("settings.clipboard.clear_unpinned")

                Button(role: .destructive) {
                    confirmsClearAll = true
                } label: {
                    Text(state.t("settings.clipboard.clear_all"))
                        .foregroundStyle(SaumPalette.critical)
                }
                .settingsAnchor("settings.clipboard.clear_all")
            }
            .buttonStyle(.bordered)
            .id(Self.clearActionsID)
        } header: {
            Text(state.t("settings.clipboard.section.storage"))
                .settingsAnchor("settings.clipboard.section.storage")
        }
    }

    private func setting<Value>(_ keyPath: WritableKeyPath<UserPreferences, Value>) -> Binding<Value> {
        Binding(
            get: { state.prefs[keyPath: keyPath] },
            set: {
                state.prefs[keyPath: keyPath] = $0
                sync()
            }
        )
    }

    private func addExcludedBundleIDs(_ identifiers: [String]) {
        var changed = false
        for raw in identifiers {
            let identifier = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !identifier.isEmpty,
                  !state.prefs.clipboardExcludedBundleIDs.contains(where: { $0.caseInsensitiveCompare(identifier) == .orderedSame }) else {
                continue
            }
            state.prefs.clipboardExcludedBundleIDs.append(identifier)
            changed = true
        }
        if changed {
            sync()
        }
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.begin { response in
            guard response == .OK else { return }
            let identifiers = panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }
            addExcludedBundleIDs(identifiers)
        }
    }

    private func sync() {
        AppDelegate.sharedDelegate.syncClipboardState()
    }

    private func scheduleExcludedAppDetails() {
        excludedAppRetryWait?.cancel()
        guard excludedAppsVisible, excludedAppWorker == nil else { return }
        excludedAppWorker = Task {
            defer { excludedAppWorker = nil }
            while excludedAppsVisible {
                let identifiers = Set(state.prefs.clipboardExcludedBundleIDs)
                if excludedAppDetails.keys.contains(where: { !identifiers.contains($0) }) {
                    excludedAppDetails = excludedAppDetails.filter { identifiers.contains($0.key) }
                }
                excludedAppRetryAfter = excludedAppRetryAfter.filter { identifiers.contains($0.key) }
                let now = ContinuousClock.now
                let batch = Array(identifiers.lazy.filter {
                    excludedAppDetails[$0]?.icon == nil && (excludedAppRetryAfter[$0] ?? now) <= now
                }.prefix(Self.excludedAppBatchSize))
                if batch.isEmpty {
                    guard let retryAt = excludedAppRetryAfter.values.min() else { return }
                    let wait = Task<Void, Never> { try? await Task.sleep(until: retryAt, clock: .continuous) }
                    excludedAppRetryWait = wait
                    await wait.value
                    excludedAppRetryWait = nil
                    continue
                }
                let resolved = await Task.detached(priority: .utility) { Self.resolveExcludedAppsOffMain(batch) }.value
                guard excludedAppsVisible else { return }
                let latest = Set(state.prefs.clipboardExcludedBundleIDs)
                let retryAt = ContinuousClock.now.advanced(by: Self.excludedAppRetryDelay)
                var updated = excludedAppDetails
                for item in resolved where latest.contains(item.identifier) {
                    let icon = item.icon.map { NSImage(cgImage: $0, size: NSSize(width: 20, height: 20)) }
                    excludedAppRetryAfter[item.identifier] = icon == nil ? retryAt : nil
                    if let name = item.displayName {
                        updated[item.identifier] = ExcludedAppDetails(displayName: name, icon: icon)
                    }
                }
                excludedAppDetails = updated
            }
        }
    }

    nonisolated private static func resolveExcludedAppsOffMain(_ identifiers: [String]) -> [ResolvedExcludedApp] {
        var results: [ResolvedExcludedApp] = []
        results.reserveCapacity(identifiers.count)
        for identifier in identifiers {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) else {
                results.append(ResolvedExcludedApp(identifier: identifier, displayName: nil, icon: nil))
                continue
            }
            let displayName = FileManager.default.displayName(atPath: url.path)
            let source = NSWorkspace.shared.icon(forFile: url.path)
            let icon = downsampleIcon(source)
            results.append(ResolvedExcludedApp(identifier: identifier, displayName: displayName, icon: icon))
        }
        return results
    }

    nonisolated private static func downsampleIcon(_ source: NSImage) -> CGImage? {
        let size = NSSize(width: 20, height: 20)
        guard let context = CGContext(
            data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        context.scaleBy(x: 2.0, y: 2.0)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        source.draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }
}
