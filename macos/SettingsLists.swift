import SwiftUI

/// A native, single-selection settings list with compact editing controls.
private struct EditableList<Row: Identifiable, RowContent: View>: View where Row.ID == String {
    let title: String
    let rows: [Row]
    @Binding var selection: String?
    var canAdd = true
    var add: () -> Void
    var remove: (String) -> Void
    var edit: ((String) -> Void)?
    @ViewBuilder var rowContent: (Row) -> RowContent

    private var selected: String? { selection.flatMap { id in rows.contains { $0.id == id } ? id : nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            VStack(spacing: 0) {
                ZStack {
                    List(rows, selection: $selection) { row in
                        rowContent(row).tag(row.id)
                    }.listStyle(.plain).accessibilityLabel(title)
                    if rows.isEmpty {
                        Text("No entries").font(.callout).foregroundStyle(.secondary)
                            .allowsHitTesting(false)
                    }
                }
                Divider()
                HStack(spacing: 2) {
                    actionButton("plus", L10n.format("Add to %@", title), enabled: canAdd, action: add)
                    actionButton("minus", L10n.format("Remove from %@", title), enabled: selected != nil) {
                        if let selected { remove(selected) }
                    }
                    if let edit {
                        actionButton("pencil", L10n.text("Edit selected entry"), enabled: selected != nil) {
                            if let selected { edit(selected) }
                        }
                    }
                    Spacer()
                }.padding(.horizontal, 4).frame(height: 23)
                    .background(Color(nsColor: .windowBackgroundColor))
            }
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
        }
    }

    private func actionButton(_ symbol: String, _ label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: 23, height: 19) }
            .buttonStyle(.borderless).disabled(!enabled).help(label).accessibilityLabel(label)
    }
}

private struct ApplicationRow: Identifiable {
    let id: String
    let name: String
    let icon: NSImage?

    init(id: String) {
        self.id = id
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else {
            self.name = id
            self.icon = nil
            return
        }
        let localized = FileManager.default.displayName(atPath: url.path)
        self.name = localized.hasSuffix(".app") ? String(localized.dropLast(4)) : localized
        self.icon = NSWorkspace.shared.icon(forFile: url.path)
    }

    static func sorted(_ ids: Set<String>) -> [ApplicationRow] {
        ids.map(ApplicationRow.init).sorted { a, b in
            a.name == b.name ? a.id < b.id : a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    var label: some View {
        HStack(spacing: 6) {
            if let icon { Image(nsImage: icon).resizable().frame(width: 16, height: 16).accessibilityHidden(true) }
            Text(name).lineLimit(1).truncationMode(.middle)
        }.help(name + " (" + id + ")")
    }
}

private struct AppMembership: View {
    let list: AppList
    @ObservedObject var model: SettingsModel
    @State private var selected: String?

    var body: some View {
        let rows = ApplicationRow.sorted(list == .whitelist ? model.state.whitelist : model.state.blacklist)
        EditableList(title: list.title, rows: rows, selection: $selected, add: {
            model.chooseApps { ids in
                model.editMembers(list, adding: ids)
                selected = ids.sorted().first
            }
        }, remove: { id in
            model.editMembers(list, removing: [id])
            selected = nil
        }) { $0.label }
    }
}

private struct PendingApps: Identifiable {
    let id = UUID()
    let ids: Set<String>
}

struct AppsSettings: View {
    @ObservedObject var model: SettingsModel
    @State private var preferred: String?
    @State private var pending: PendingApps?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                AppMembership(list: .whitelist, model: model)
                AppMembership(list: .blacklist, model: model)
            }
            Divider()
            HStack(alignment: .center, spacing: 16) {
                EditableList(title: L10n.text("Preferred layouts"), rows: ApplicationRow.sorted(Set(model.state.bindings.keys)),
                             selection: $preferred, canAdd: !model.state.enabledLayouts.isEmpty,
                             add: { model.chooseApps { pending = PendingApps(ids: $0) } },
                             remove: { id in model.setPreferred(nil, for: [id]); preferred = nil }) { $0.label }
                VStack(alignment: .leading, spacing: 5) {
                    Text("Layout").font(.headline)
                    let active = preferred.flatMap { model.state.bindings[$0] }
                    Picker("Layout", selection: Binding<String?>(get: { active }, set: { layout in
                        guard let id = preferred else { return }
                        model.setPreferred(layout, for: [id])
                        if layout == nil { preferred = nil }
                    })) {
                        Text("Keep current").tag(nil as String?)
                        if let active, !model.state.selected.contains(active) {
                            let name = model.state.available.first { $0.id == active }?.name ?? active
                            Text(L10n.format("%@ (inactive)", name)).tag(active as String?)
                        }
                        ForEach(model.state.enabledLayouts, id: \.id) { layout in
                            Text(layout.name).tag(layout.id as String?)
                        }
                    }.labelsHidden().disabled(active == nil)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .sheet(item: $pending) { request in
            PreferredSheet(request: request, model: model) { ids, layout in
                model.setPreferred(layout, for: ids)
                preferred = ids.sorted().first
            }
        }
    }
}

private struct PreferredSheet: View {
    let request: PendingApps
    @ObservedObject var model: SettingsModel
    let assign: (Set<String>, String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var layoutID = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Preferred layout").font(.headline)
            Text(ApplicationRow.sorted(request.ids).map(\.name).joined(separator: ", "))
                .lineLimit(3).foregroundStyle(.secondary)
            Picker("Layout", selection: $layoutID) {
                Text("Choose a layout").tag("")
                ForEach(model.state.enabledLayouts, id: \.id) { Text($0.name).tag($0.id) }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { assign(request.ids, layoutID); dismiss() }
                    .keyboardShortcut(.defaultAction).disabled(!model.state.selected.contains(layoutID))
            }
        }.padding(20).frame(width: 350)
    }
}

private struct ExcludedWord: Identifiable {
    let id: String
}

private struct WordSheetRequest: Identifiable {
    enum Entry { case exclusion(String?), override(SettingsOverride?) }
    let id = UUID()
    let entry: Entry
}

struct WordsSettings: View {
    @ObservedObject var model: SettingsModel
    @State private var excluded: String?
    @State private var overrideWord: String?
    @State private var sheet: WordSheetRequest?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 7) {
                    EditableList(title: L10n.text("Exclusions"), rows: model.state.exclusions.map(ExcludedWord.init),
                                 selection: $excluded,
                                 add: { sheet = WordSheetRequest(entry: .exclusion(nil)) },
                                 remove: { remove(.removeExclusion($0)) },
                                 edit: { sheet = WordSheetRequest(entry: .exclusion($0)) }) {
                        Text($0.id).lineLimit(1).truncationMode(.middle).help($0.id)
                    }
                    Text("Keep these words as typed.").font(.callout).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 7) {
                    EditableList(title: L10n.text("Overrides"), rows: model.state.overrides, selection: $overrideWord,
                                 canAdd: !model.state.enabledLayouts.isEmpty,
                                 add: { sheet = WordSheetRequest(entry: .override(nil)) },
                                 remove: { remove(.removeOverride($0)) },
                                 edit: { id in
                                     if let rule = model.state.overrides.first(where: { $0.id == id }) {
                                         sheet = WordSheetRequest(entry: .override(rule))
                                     }
                                 }) { rule in
                        Text(rule.source + " → " + rule.replacement).lineLimit(1).truncationMode(.middle)
                            .help(rule.source + " → " + rule.replacement)
                    }
                    Text("Replace a spelling and select its layout.").font(.callout).foregroundStyle(.secondary)
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Automatically add manually fixed words to Exclusions", isOn: Binding(get: { model.state.learn }, set: { enabled in
                    model.change { model.preferences.defaults.set(enabled, forKey: "rememberKeptWords") }
                }))
                Text(L10n.format("After you switch a word with %@ or undo Simba’s correction, start the next word after one space to save the spelling you kept.", Hotkey.current.title))
                    .font(.callout).foregroundStyle(.secondary).padding(.leading, 23)
            }
        }
        .sheet(item: $sheet) { request in WordSheet(request: request, model: model) }
    }

    private func remove(_ edit: SettingsWordEdit) {
        do { try model.save(edit) } catch { model.problem = error.localizedDescription }
    }
}

private struct WordSheet: View {
    let request: WordSheetRequest
    @ObservedObject var model: SettingsModel
    @Environment(\.dismiss) private var dismiss
    @State private var source: String
    @State private var replacement: String
    @State private var target: String
    @State private var error: String?
    @FocusState private var focusWord: Bool

    init(request: WordSheetRequest, model: SettingsModel) {
        self.request = request
        self.model = model
        // A sheet captures the original row once so external refreshes preserve unfinished edits.
        switch request.entry {
        case let .exclusion(word):
            _source = State(initialValue: word ?? "")
            _replacement = State(initialValue: "")
            _target = State(initialValue: "")
        case let .override(rule):
            _source = State(initialValue: rule?.source ?? "")
            _replacement = State(initialValue: rule?.replacement ?? "")
            _target = State(initialValue: rule?.layoutID ?? "")
        }
    }

    private var isRule: Bool { if case .override = request.entry { return true }; return false }
    private var title: String {
        switch request.entry {
        case .exclusion(nil): return L10n.text("Add exclusion")
        case .exclusion: return L10n.text("Edit exclusion")
        case .override(nil): return L10n.text("Add override")
        case .override: return L10n.text("Edit override")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 9) {
                GridRow {
                    Text(isRule ? L10n.text("As typed") : L10n.text("Word"))
                    TextField(isRule ? L10n.text("Original spelling") : L10n.text("Spelling"), text: $source)
                        .labelsHidden().focused($focusWord)
                }
                if isRule {
                    GridRow { Text("Replace with"); TextField("Replacement", text: $replacement).labelsHidden() }
                    GridRow {
                        Text("Layout")
                        Picker("Layout", selection: $target) {
                            Text("Choose a layout").tag("")
                            if !target.isEmpty && !model.state.selected.contains(target) { Text("Inactive layout").tag(target) }
                            ForEach(model.state.enabledLayouts, id: \.id) { Text($0.name).tag($0.id) }
                        }.labelsHidden()
                    }
                }
            }
            if let error { Text(error).font(.callout).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save", action: save).keyboardShortcut(.defaultAction)
                    .disabled(!isValidSwitchingWord(source) || (isRule && (!isValidSwitchingWord(replacement) || !model.state.selected.contains(target))))
            }
        }.padding(20).frame(width: 355)
        .onAppear { focusWord = true }
    }

    private func save() {
        do {
            switch request.entry {
            case let .exclusion(previous):
                try model.save(.saveExclusion(previous: previous, word: source))
            case let .override(previous):
                try model.save(.saveOverride(previous: previous?.source,
                    rule: SettingsOverride(source: source, replacement: replacement, layoutID: target)))
            }
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
