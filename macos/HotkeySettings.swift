import AppKit
import SwiftUI

extension Hotkey {
    var title: String { customLabel ?? L10n.text(titleKey) }
}

struct HotkeySettings: View {
    @State private var shortcut = Hotkey.current
    @State private var monitor: Any?
    @State private var invalid = false

    private var selection: Binding<String> {
        Binding(get: {
            monitor == nil ? shortcut.titleKey : "Custom"
        }, set: { key in
            if let choice = Hotkey.presets.first(where: { $0.titleKey == key }) { save(choice) }
            else { startRecording() }
        })
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(L10n.format("Press %@ to cycle the last word or selected text through your layouts.", shortcut.title))
                Picker("Hotkey", selection: selection) {
                    ForEach(Hotkey.presets, id: \.titleKey) { preset in
                        Text(preset.title).tag(preset.titleKey)
                    }
                    Text("Custom").tag("Custom")
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        if monitor != nil {
                            Text("Press your shortcut…").foregroundStyle(.secondary)
                            Button("Cancel") { stopRecording() }
                        } else {
                            if let label = shortcut.customLabel {
                                Text(label).font(.body.monospaced().weight(.medium))
                            }
                            Button("Record shortcut…") { startRecording() }
                        }
                    }
                    if invalid {
                        Text("That shortcut is unavailable. Try another.")
                            .foregroundStyle(.red)
                    }
                    Text("Use ⌃ or ⌘ with a letter or number, or use a function key. Press Esc to cancel.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.leading, 22)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 4)
        }
        .onDisappear { stopRecording() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            stopRecording()
        }
    }

    private func save(_ choice: Hotkey) {
        stopRecording()
        Hotkey.current = choice
        shortcut = choice
    }

    private func startRecording() {
        guard monitor == nil, let window = NSApp.keyWindow else { return }
        // Capture physical keys before AppKit dispatches key equivalents, only
        // while this settings window has focus. Leave the old shortcut intact on cancel.
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak window] event in
            guard let window, window.isKeyWindow, event.window === window else { return event }
            guard !event.isARepeat else { return nil }
            if event.keyCode == 53 { stopRecording() }
            else if let choice = Hotkey.record(event) { save(choice) }
            else { invalid = true }
            return nil
        }
    }

    private func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        invalid = false
    }
}
