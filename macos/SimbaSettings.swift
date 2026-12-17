import AppKit
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

enum SettingsWordEdit {
    case saveExclusion(previous: String?, word: String), removeExclusion(String)
    case saveOverride(previous: String?, rule: SettingsOverride), removeOverride(String)
}

struct SettingsState: Equatable {
    var mode: SwitchingMode = .manual
    var filter: AppList?
    var showInMenuBar = true
    var menuBarIconStyle: MenuBarIconStyle = .realisticPaw
    var available: [InputLayout] = []
    var selected: Set<String> = []
    var whitelist: Set<String> = []
    var blacklist: Set<String> = []
    var bindings: [String: String] = [:]
    var skipAfterLeft = true
    var learn = false
    var exclusions: [String] = []
    var overrides: [SettingsOverride] = []
    var login: SMAppService.Status = .notRegistered

    var enabledLayouts: [InputLayout] { available.filter { selected.contains($0.id) } }
}

protocol SettingsLoginService {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}
extension SMAppService: SettingsLoginService {}

final class SettingsModel: ObservableObject {
    let preferences: SwitchingPreferences
    let readLayouts: () -> (available: [InputLayout], selected: Set<String>)
    private let toggleLayout: (String) -> Void
    let readWords: () -> (exclusions: [String], overrides: [SettingsOverride])
    let editWords: (SettingsWordEdit) throws -> Void
    let didChange: () -> Void
    private let loginService: SettingsLoginService
    @Published private(set) var state = SettingsState()
    @Published var problem: String?

    init(preferences: SwitchingPreferences,
         readLayouts: @escaping () -> (available: [InputLayout], selected: Set<String>),
         toggleLayout: @escaping (String) -> Void,
         readWords: @escaping () -> (exclusions: [String], overrides: [SettingsOverride]),
         editWords: @escaping (SettingsWordEdit) throws -> Void, didChange: @escaping () -> Void,
         loginService: SettingsLoginService = SMAppService.mainApp) {
        self.preferences = preferences
        self.readLayouts = readLayouts
        self.toggleLayout = toggleLayout
        self.readWords = readWords
        self.editWords = editWords
        self.didChange = didChange
        self.loginService = loginService
        refresh()
    }

    func refresh() {
        let layouts = readLayouts(), words = readWords()
        let next = SettingsState(mode: preferences.mode, filter: preferences.filter,
                                 showInMenuBar: preferences.showInMenuBar, menuBarIconStyle: preferences.menuBarIconStyle,
                                 available: layouts.available, selected: layouts.selected,
                                 whitelist: preferences.members(of: .whitelist),
                                 blacklist: preferences.members(of: .blacklist), bindings: preferences.bindings,
                                 skipAfterLeft: preferences.defaults.object(forKey: "skipAfterLeftArrow") as? Bool ?? true,
                                 learn: preferences.defaults.bool(forKey: "rememberKeptWords"),
                                 exclusions: words.exclusions.sorted(), overrides: words.overrides.sorted { $0.source < $1.source },
                                 login: loginService.status)
        if next != state { state = next }
    }

    func change(_ action: () -> Void) {
        action()
        didChange()
        refresh()
    }

    // Offer a download only on a user-initiated transition to a new language.
    // The selection stands whether or not the user accepts the download.
    func setLayout(_ layout: InputLayout, enabled: Bool,
                   catalog: [DictionaryEntry] = DictionaryStore.shared.catalog,
                   states: [String: DictionaryStatus] = DictionaryStore.shared.states,
                   needsAbbreviationUpdate: (String) -> Bool = DictionaryStore.shared.needsAbbreviationUpdate) -> DictionaryEntry? {
        guard enabled != state.selected.contains(layout.id) else { return nil }
        let alreadyActive = state.enabledLayouts.contains { $0.language == layout.language }
        toggleLayout(layout.id)
        refresh()
        guard enabled, !alreadyActive, state.selected.contains(layout.id) else { return nil }
        switch states[layout.language] {
        case nil, .failed: break
        case .ready where needsAbbreviationUpdate(layout.language): break
        case .ready, .downloading, .preparing: return nil
        }
        return catalog.first { $0.id == layout.language && !$0.isLocalOnly }
    }

    func setLogin(_ enabled: Bool) {
        do {
            if enabled { try loginService.register() }
            else { try loginService.unregister() }
        } catch {
            if loginService.status != .requiresApproval { problem = error.localizedDescription }
        }
        refresh()
    }

    func setPreferred(_ layout: String?, for ids: Set<String>) {
        change {
            var bindings = preferences.bindings
            for id in ids { bindings[id] = layout }
            preferences.bindings = bindings
        }
    }

    func editMembers(_ list: AppList, adding: Set<String> = [], removing: Set<String> = []) {
        change {
            let updated = preferences.members(of: list).union(adding).subtracting(removing)
            preferences.setMembers(updated, of: list)
        }
    }

    func save(_ edit: SettingsWordEdit) throws {
        try editWords(edit)
        refresh()
    }

    func chooseApps(_ completion: @escaping (Set<String>) -> Void) {
        guard let window = NSApp.keyWindow, window.attachedSheet == nil else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.treatsFilePackagesAsDirectories = false
        panel.directoryURL = FileManager.default.urls(for: .applicationDirectory, in: .localDomainMask).first
        panel.prompt = L10n.text("Choose")
        panel.beginSheetModal(for: window) { response in
            guard response == .OK else { return }
            let ids = Set(panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }
                .filter { $0 != Bundle.main.bundleIdentifier })
            if !ids.isEmpty { completion(ids) }
        }
    }
}

enum SettingsSection: String, CaseIterable, Identifiable {
    case general = "General", mode = "Mode", hotkey = "Hotkey", apps = "Apps", words = "Words"
    case dictionaries = "Dictionaries", about = "About"
    var id: Self { self }
    var title: String { L10n.text(rawValue) }
    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .mode: return "switch.2"
        case .hotkey: return "keyboard"
        case .apps: return "square.grid.2x2"
        case .words: return "text.book.closed"
        case .dictionaries: return "books.vertical"
        case .about: return "info.circle"
        }
    }
}

struct SimbaSettingsView: View {
    static let defaultSize = NSSize(width: 880, height: 628)
    @ObservedObject var model: SettingsModel
    @State private var section: SettingsSection = .general

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(SettingsSection.allCases) { page in
                    let selected = section == page
                    Button { section = page } label: {
                        HStack(spacing: 8) {
                            Image(systemName: page.symbol).frame(width: 18)
                            Text(page.title)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 9).frame(height: 30)
                        .foregroundStyle(Color(nsColor: selected ? .alternateSelectedControlTextColor : .labelColor))
                        .background(RoundedRectangle(cornerRadius: 6).fill(
                            selected ? Color(nsColor: .selectedContentBackgroundColor) : .clear))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
                Spacer()
            }
            .padding(9).frame(minWidth: 138)
            .fixedSize(horizontal: true, vertical: false)
            .background(Color(nsColor: .underPageBackgroundColor))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Settings sections")
            Divider()
            SettingsDetail(section: section, model: model)
        }
        .frame(minWidth: 640, idealWidth: Self.defaultSize.width, minHeight: 440, idealHeight: Self.defaultSize.height)
        .alert("Settings could not be updated", isPresented: Binding(
            get: { model.problem != nil }, set: { if !$0 { model.problem = nil } }
        )) { Button("OK") { model.problem = nil } } message: { Text(model.problem ?? "") }
    }
}

struct SettingsDetail: View {
    let section: SettingsSection
    @ObservedObject var model: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if section != .about && section != .dictionaries {
                Text(section.title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            }
            switch section {
            case .general: ScrollView { GeneralSettings(model: model) }
            case .mode: ModeSettings(model: model)
            case .hotkey: HotkeySettings()
            case .apps: AppsSettings(model: model)
            case .words: WordsSettings(model: model)
            case .dictionaries:
                DictionarySettings(store: .shared, selectedLanguages: Set(model.state.enabledLayouts.map(\.language)))
            case .about: AboutSettings()
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

private struct GeneralSettings: View {
    @ObservedObject var model: SettingsModel
    @State private var dictionaryOffer: DictionaryEntry?
    @State private var showingDictionaries = false

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Simba Switcher corrects words typed in the wrong keyboard layout.")
                Text(L10n.format("Press %@ to cycle the last word through your layouts. The first tap restores an automatic correction or uses your previous layout. Select text to cycle it in macOS order.", Hotkey.current.title))
                    .font(.callout).foregroundStyle(.secondary)
            }
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(model.state.selected.count < 2 ? LocalizedStringKey("Choose your languages") : "Keyboard layouts")
                        .font(.headline)
                    Spacer()
                    Text(verbatim: L10n.format("%d of 5 active", Int32(model.state.selected.count)))
                        .font(.callout).foregroundStyle(.secondary)
                }
                if model.state.selected.count >= 5 {
                    Text("Turn off a layout to select another.")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    Text("Choose two to five languages from your macOS input sources.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Group {
                    if model.state.available.isEmpty {
                        Text("Add a supported input source in Keyboard Settings.")
                            .font(.callout).foregroundStyle(.secondary)
                    } else if model.state.available.count > 10 {
                        ScrollView { layoutGrid }
                            .frame(height: 5 * 27 + 4 * 3)
                    } else {
                        layoutGrid
                    }
                }.padding(9).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: .controlBackgroundColor)))
                HStack(spacing: 10) {
                    Button("Download dictionaries…") { showingDictionaries = true }
                        .buttonStyle(.borderedProminent)
                    Button("Open Keyboard Settings…") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }.controlSize(.small)
                Text("Download dictionaries to recognize more words and abbreviations offline.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            VStack(alignment: .leading, spacing: 7) {
                Toggle("Show in menu bar", isOn: Binding(
                    get: { model.state.showInMenuBar },
                    set: { visible in model.change { model.preferences.showInMenuBar = visible } }
                ))
                if model.state.showInMenuBar {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) {
                            Text("Icon style").accessibilityHidden(true)
                            stylePickerAndPreview
                        }.fixedSize()
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Icon style").accessibilityHidden(true)
                            stylePickerAndPreview
                        }
                    }.padding(.leading, 23)
                } else {
                    Text("Open Simba Switcher from Applications to return to Settings.")
                        .font(.callout).foregroundStyle(.secondary).padding(.leading, 23)
                }
                Toggle("Start at login", isOn: Binding(
                    get: { model.state.login == .enabled || model.state.login == .requiresApproval },
                    set: { model.setLogin($0) }))
                if model.state.login == .requiresApproval {
                    Button("Approve in Login Items…") { SMAppService.openSystemSettingsLoginItems() }
                        .controlSize(.small)
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                Text("Permissions").font(.headline)
                VStack(alignment: .leading, spacing: 5) {
                    Button(SwitcherAccess.controlTitle) { SwitcherAccess.Pane.control.open() }
                    Button("Open Input Monitoring Settings…") { SwitcherAccess.Pane.input.open() }
                }.buttonStyle(.link)
                DisclosureGroup("Setup and privacy") {
                    VStack(alignment: .leading, spacing: 8) {
                        if EditorGrant.scoped {
                            Text(SwitcherAccess.allApps)
                            Text(SwitcherAccess.selectedApps)
                        }
                        Text(SwitcherAccess.privacy)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 4)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            Divider()
            UpdateSettings()
        }
        .sheet(isPresented: $showingDictionaries) {
            DictionaryCatalog(store: .shared, selectedLanguages: Set(model.state.enabledLayouts.map(\.language)))
        }
        .alert(L10n.format("Download the dictionary for %@?", dictionaryOffer?.name ?? ""),
               isPresented: Binding(get: { dictionaryOffer != nil }, set: { if !$0 { dictionaryOffer = nil } }),
               presenting: dictionaryOffer) { entry in
            Button("Download") {
                let store = DictionaryStore.shared
                store.install(entry, replacingLegacy: store.needsAbbreviationUpdate(entry.id))
            }
            Button("Not Now", role: .cancel) {}
        } message: { entry in
            let size = Int64(entry.size).formatted(.byteCount(style: .file))
            let explanation = L10n.text("Recognize more words and abbreviations offline. You can also download this later in Dictionaries.")
            Text(verbatim: "\(explanation)\n\n\(entry.source) · \(size)\n\(entry.license)")
        }
    }

    private var stylePickerAndPreview: some View {
        HStack(spacing: 10) {
            Picker("Icon style", selection: Binding(
                get: { model.state.menuBarIconStyle },
                set: { style in model.change { model.preferences.menuBarIconStyle = style } }
            )) {
                ForEach(MenuBarIconStyle.allCases, id: \.self) { style in
                    Text(style.title).tag(style)
                }
            }.labelsHidden()
            MenuStylePreview(style: model.state.menuBarIconStyle)
                .id(model.state.menuBarIconStyle)
                .fixedSize()
        }
    }

    private var layoutGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 2),
                  alignment: .leading, spacing: 3) {
            ForEach(model.state.available, id: \.id) { layout in
                let chosen = model.state.selected.contains(layout.id)
                let hasVariant = model.state.enabledLayouts.contains { $0.language == layout.language }
                Toggle(layout.name, isOn: Binding(get: { chosen }, set: { enabled in
                    dictionaryOffer = model.setLayout(layout, enabled: enabled)
                }))
                .disabled(!chosen && !hasVariant && model.state.selected.count >= 5)
                .frame(minHeight: 27, alignment: .leading)
            }
        }
    }
}

private struct MenuStylePreview: View {
    let style: MenuBarIconStyle
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase = LayoutKeycap.Phase.pressing
    @State private var replay = 0

    var body: some View {
        Button { replay += 1 } label: {
            HStack(spacing: 5) {
                icon(code: "US", phase: .idle)
                icon(code: phase == .idle || phase == .descending ? "US" : "PL", phase: phase)
            }
            .padding(.horizontal, 5)
            .frame(height: 28)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.format("Preview %@", style.title))
        .help(L10n.text("Replay the menu bar press"))
        .task(id: replay) {
            guard !reduceMotion else { phase = .pressing; return }
            // Leave the contact frame visible beside the resting icon for comparison.
            phase = .idle
            do {
                try await Task.sleep(for: .milliseconds(240))
                phase = .descending
                try await Task.sleep(for: .milliseconds(65))
                phase = .pressing
            } catch { return }
        }
    }

    private func icon(code: String, phase: LayoutKeycap.Phase) -> some View {
        let frame = MenuIconArtwork.shared.frame(style: style, code: code, phase: phase)
        return ZStack {
            if let base = frame.base {
                Image(nsImage: base).renderingMode(.template).foregroundStyle(.primary)
            }
            if let overlay = frame.overlay {
                Image(nsImage: overlay).renderingMode(.original)
            }
        }
        .accessibilityHidden(true)
    }
}

private struct ModeSettings: View {
    @ObservedObject var model: SettingsModel
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(SwitchingMode.allCases, id: \.self) { mode in
                VStack(alignment: .leading, spacing: 6) {
                    ModeRadioButton(title: mode.title, selected: model.state.mode == mode) {
                        model.change { model.preferences.mode = mode }
                    }.fixedSize()
                    if mode == .automatic {
                        Picker("Enabled for", selection: Binding(get: { model.state.filter }, set: { value in
                            model.change { model.preferences.filter = value }
                        })) {
                            Text("All apps").tag(nil as AppList?)
                            Text("Whitelist").tag(AppList.whitelist as AppList?)
                            Text("All apps except blacklist").tag(AppList.blacklist as AppList?)
                        }.disabled(model.state.mode != .automatic).padding(.leading, 23)
                    } else if mode == .manual {
                        Text(L10n.format("Press %@ to cycle the last word or selected text through your layouts.", Hotkey.current.title))
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true).padding(.leading, 23)
                    }
                }
            }
            Divider()
            Toggle("Skip the word if Left Arrow was pressed before Space", isOn: Binding(
                get: { model.state.skipAfterLeft },
                set: { flag in model.change { model.preferences.defaults.set(flag, forKey: "skipAfterLeftArrow") } }
            ))
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

// AppKit's individual radio buttons allow each mode to have its own accessory controls.
private struct ModeRadioButton: NSViewRepresentable {
    let title: String
    let selected: Bool
    let select: () -> Void

    final class Coordinator: NSObject {
        var action: () -> Void
        init(_ action: @escaping () -> Void) { self.action = action }
        @objc func picked() { action() }
    }

    func makeCoordinator() -> Coordinator { Coordinator(select) }
    func makeNSView(context: Context) -> NSButton {
        NSButton(radioButtonWithTitle: title, target: context.coordinator, action: #selector(Coordinator.picked))
    }
    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.action = select
        button.state = selected ? .on : .off
    }
}

private struct UpdateSettings: View {
    @ObservedObject private var updates = AppUpdater.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Toggle(isOn: Binding(get: { updates.automaticChecks }, set: updates.setAutomaticChecks)) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Automatically check for updates")
                    Text("Every 4 hours").font(.callout).foregroundStyle(.secondary)
                }
            }
            if updates.automaticChecks {
                Toggle("Automatically install updates in silent mode", isOn: Binding(
                    get: { updates.automaticInstall }, set: updates.setAutomaticInstall))
                    .padding(.leading, 23)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct AboutSettings: View {
    @ObservedObject private var updates = AppUpdater.shared

    var body: some View {
        VStack(spacing: 9) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable().scaledToFit().frame(width: 100, height: 100)
                .accessibilityHidden(true)
            Text(verbatim: "Simba Switcher").font(.title.bold())
            Text(L10n.format("Version %@", Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""))
                .foregroundStyle(.secondary)
            Text("Developed by Vladyslav Lishafai, OTC Soft.")
                .font(.callout).padding(.top, 8)
            Button("Check for Updates…") { updates.check() }
                .disabled(!updates.canCheck).padding(.vertical, 6)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
