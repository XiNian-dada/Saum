import SwiftUI
import UniformTypeIdentifiers
import SaumCore

struct SettingsClipboardSection: View {
    @Bindable var state: AppState
    @State private var bundleID = ""
    @State private var confirmsClearAll = false
    @State private var confirmsClearUnpinned = false
    @State private var excludedAppDetails: [String: ExcludedAppDetails] = [:]

    private struct ExcludedAppDetails {
        let displayName: String
        let icon: NSImage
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

            Toggle(isOn: setting(\.clipboardStoreImages)) {
                Text(state.t("settings.clipboard.store_images"))
                Text(state.t("settings.clipboard.store_images.subtitle"))
            }

            VStack(alignment: .leading, spacing: 4) {
                Toggle(isOn: setting(\.clipboardAutoPaste)) {
                    Text(state.t("settings.clipboard.auto_paste"))
                    Text(state.t("settings.clipboard.auto_paste.subtitle"))
                }
                if state.prefs.clipboardAutoPaste && !ClipboardPanelController.canSynthesizePaste {
                    HStack(spacing: 8) {
                        Label(
                            state.t("settings.clipboard.auto_paste.needs_ax"),
                            systemImage: "exclamationmark.triangle.fill"
                        )
                        .font(.caption)
                        .foregroundStyle(SaumPalette.warning)
                        Spacer(minLength: 8)
                        Button(state.t("settings.shelf.perm.authorize")) {
                            state.onRequestAccessibilityPermission?()
                        }
                        .controlSize(.small)
                    }
                    .padding(.top, 2)
                }
            }
        }
    }

    private var privacySection: some View {
        Section(state.t("settings.clipboard.section.privacy")) {
            Toggle(isOn: setting(\.clipboardIgnoreConcealed)) {
                Text(state.t("settings.clipboard.ignore_concealed"))
                Text(state.t("settings.clipboard.ignore_concealed.subtitle"))
            }
            .settingsAnchor("settings.clipboard.section.privacy")

            VStack(alignment: .leading, spacing: 8) {
                Text(state.t("settings.clipboard.excluded_apps"))
                    .font(.subheadline.weight(.medium))
                HStack(spacing: 8) {
                    TextField(text: $bundleID, prompt: Text(state.t("settings.clipboard.excluded_apps.placeholder"))) {
                        Text(state.t("settings.clipboard.excluded_apps"))
                    }
                        .textFieldStyle(.roundedBorder)
                        .labelsHidden()
                        .onSubmit(addBundleID)
                    Button(state.t("settings.clipboard.excluded_apps.add"), action: addBundleID)
                        .disabled(bundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button(state.t("settings.clipboard.choose_app"), action: chooseApp)
                }
                ForEach(state.prefs.clipboardExcludedBundleIDs, id: \.self) { identifier in
                    HStack {
                        if let details = excludedAppDetails[identifier] {
                            Image(nsImage: details.icon)
                                .resizable().frame(width: 20, height: 20)
                            Text(details.displayName)
                                .lineLimit(1)
                        }
                        Text(identifier)
                            .font(.callout.monospaced())
                            .textSelection(.enabled)
                        Spacer()
                        Button {
                            state.prefs.clipboardExcludedBundleIDs.removeAll { $0 == identifier }
                            sync()
                        } label: {
                            Image(systemName: "minus.circle")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help(state.t("clipboard.action.delete"))
                    }
                }
            }
        }
        .onAppear(perform: refreshExcludedAppDetails)
        .onChange(of: state.prefs.clipboardExcludedBundleIDs) { _, _ in
            refreshExcludedAppDetails()
        }
    }

    private var storageSection: some View {
        Section(state.t("settings.clipboard.section.storage")) {
            Button {
                AppDelegate.sharedDelegate.clipboardPanelController?.show()
            } label: {
                HStack {
                    Text(state.t("settings.clipboard.open_panel"))
                    Spacer()
                    Text(state.prefs.effectiveHotkeyBinding(for: .toggleClipboardHistory).shortcutBadge)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
            }

            Button(state.t("settings.clipboard.clear_unpinned"), role: .destructive) {
                confirmsClearUnpinned = true
            }
            .settingsAnchor("settings.clipboard.section.storage")

            Button(state.t("settings.clipboard.clear_all"), role: .destructive) {
                confirmsClearAll = true
            }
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

    private func addBundleID() {
        let identifier = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !identifier.isEmpty,
              !state.prefs.clipboardExcludedBundleIDs.contains(where: { $0.caseInsensitiveCompare(identifier) == .orderedSame }) else {
            return
        }
        state.prefs.clipboardExcludedBundleIDs.append(identifier)
        bundleID = ""
        sync()
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.begin { response in
            guard response == .OK, let url = panel.url, let identifier = Bundle(url: url)?.bundleIdentifier else { return }
            bundleID = identifier
            addBundleID()
        }
    }

    private func sync() {
        AppDelegate.sharedDelegate.syncClipboardState()
    }

    private func refreshExcludedAppDetails() {
        let identifiers = Set(state.prefs.clipboardExcludedBundleIDs)
        excludedAppDetails = excludedAppDetails.filter { identifiers.contains($0.key) }

        for identifier in identifiers where excludedAppDetails[identifier] == nil {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) else {
                continue
            }
            excludedAppDetails[identifier] = ExcludedAppDetails(
                displayName: FileManager.default.displayName(atPath: url.path),
                icon: NSWorkspace.shared.icon(forFile: url.path)
            )
        }
    }
}
