import AppKit
import SwiftUI
import SaumCore

struct PopoverPinButton: View {
    @Bindable var state: AppState
    @State private var pinned = false
    @State private var originalLevel: NSWindow.Level?

    var body: some View {
        Button {
            pinned.toggle()
            let popover = AppDelegate.sharedDelegate.popover
            popover?.behavior = pinned ? .applicationDefined : .transient
            let window = popover?.contentViewController?.view.window
            if pinned { originalLevel = window?.level }
            window?.level = pinned ? .floating : (originalLevel ?? .normal)
            if !pinned { popover?.performClose(nil) }
        } label: {
            Image(systemName: pinned ? "pin.fill" : "pin")
                .font(.callout.weight(.medium))
                .foregroundStyle(pinned ? Color.accentColor : Color.primary)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.circle)
        .controlSize(.regular)
        .accessibilityLabel(L10n.string(pinned ? "header.unpin" : "header.pin", language: state.language))
        .help(L10n.string(pinned ? "header.unpin" : "header.pin", language: state.language))
        .onChange(of: state.isPopoverOpen) { _, open in
            if !open {
                pinned = false
                AppDelegate.sharedDelegate.popover?.behavior = .transient
                if let originalLevel {
                    AppDelegate.sharedDelegate.popover?.contentViewController?.view.window?.level = originalLevel
                }
                originalLevel = nil
            }
        }
    }
}

struct DiagnosticCopyFeedbackReset: ViewModifier {
    @Binding var copied: Bool

    func body(content: Content) -> some View {
        content.task(id: copied) {
            guard copied else { return }
            do { try await Task.sleep(for: .milliseconds(1800)) } catch { return }
            copied = false
        }
    }
}
