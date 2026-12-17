import SwiftUI
import UniformTypeIdentifiers

struct DictionarySettings: View {
    @ObservedObject var store: DictionaryStore
    let selectedLanguages: Set<String>
    @State private var adding = false

    var body: some View {
        let downloads = store.catalog.filter { store.states[$0.id] != nil }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Dictionaries").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { adding = true } label: {
                    Label("Add dictionary", systemImage: "plus")
                }
            }
            Text("Downloaded dictionaries work offline. Simba includes a small built-in vocabulary for eight languages.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            List(downloads) { entry in
                DictionaryRow(entry: entry, status: store.states[entry.id], store: store, allowsRemoval: true)
            }
            .listStyle(.plain)
            .overlay {
                if downloads.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "books.vertical").font(.largeTitle).accessibilityHidden(true)
                        Text("No dictionaries downloaded")
                    }
                    .foregroundStyle(.secondary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .accessibilityLabel("Dictionaries")
        }
        .sheet(isPresented: $adding) {
            DictionaryCatalog(store: store, selectedLanguages: selectedLanguages)
        }
    }
}

struct DictionaryCatalog: View {
    @ObservedObject var store: DictionaryStore
    let selectedLanguages: Set<String>
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @FocusState private var searching: Bool

    var body: some View {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = store.catalog.filter { entry in
            search.isEmpty || entry.name.localizedStandardContains(search)
                || entry.id.localizedStandardContains(search) || entry.source.localizedStandardContains(search)
        }
        // Keep the main packs together, ahead of optional supplements.
        let chosen = matches.filter { selectedLanguages.contains($0.language) }
        let selected = chosen.filter { $0.supplementFor == nil } + chosen.filter { $0.supplementFor != nil }
        let others = matches.filter { !selectedLanguages.contains($0.language) }

        VStack(alignment: .leading, spacing: 12) {
            Text("Add dictionary").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            TextField("Search languages", text: $query)
                .textFieldStyle(.roundedBorder).focused($searching)
            List {
                if !selected.isEmpty {
                    Section("Selected layouts") { rows(selected) }
                }
                if selected.isEmpty {
                    rows(others)
                } else if !others.isEmpty {
                    Section("Other languages") { rows(others) }
                }
            }
            .listStyle(.plain)
            .overlay {
                if matches.isEmpty { Text("No matching dictionaries").foregroundStyle(.secondary) }
            }
            .clipShape(RoundedRectangle(cornerRadius: 7))
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20).frame(width: 500, height: 430)
        .onAppear { searching = true }
    }

    private func rows(_ entries: [DictionaryEntry]) -> some View {
        ForEach(entries) { entry in
            DictionaryRow(entry: entry, status: store.states[entry.id], store: store, allowsRemoval: false)
        }
    }
}

private struct DictionaryRow: View {
    let entry: DictionaryEntry
    let status: DictionaryStatus?
    let store: DictionaryStore
    let allowsRemoval: Bool
    @State private var confirmingRemoval = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.name).fontWeight(.medium)
                    if let homepage = entry.homepage {
                        Link(destination: homepage) {
                            HStack(spacing: 3) {
                                Text(entry.source).lineLimit(1)
                                Image(systemName: "arrow.up.right").imageScale(.small).accessibilityHidden(true)
                            }
                        }
                        .buttonStyle(.link).font(.callout).help(homepage.absoluteString)
                    } else {
                        Text("Local word list").font(.callout).foregroundStyle(.secondary)
                    }
                    if !allowsRemoval {
                        Text(entry.isLocalOnly ? L10n.text("UTF-8 .txt or .dic file, one word per line.") : entry.license)
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                controls
            }
            if case .ready = status, store.needsAbbreviationUpdate(entry.id) {
                HStack(spacing: 10) {
                    if entry.isLocalOnly {
                        Text("Reimport your word list to recognize abbreviations.")
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        ImportDictionaryButton(store: store, entry: entry, replacingLegacy: true)
                    } else {
                        let size = Int64(entry.size).formatted(.byteCount(style: .file))
                        Text(L10n.format("Download again to recognize abbreviations (%@).", size))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button(LocalizedStringKey(store.upgradeErrors[entry.id] == nil ? "Download" : "Retry")) {
                            store.install(entry, replacingLegacy: true)
                        }.buttonStyle(.bordered)
                    }
                }.font(.callout)
                if let error = store.upgradeErrors[entry.id] {
                    Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
            }
            if case let .failed(reason) = status {
                Text(reason).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
        }
        .controlSize(.small)
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
        .alert(L10n.format("Remove the dictionary for %@?", entry.removalName), isPresented: $confirmingRemoval) {
            Button("Remove", role: .destructive) { store.remove(entry) }
            Button("Cancel", role: .cancel) {}
        }
    }

    @ViewBuilder private var controls: some View {
        switch status {
        case nil:
            if entry.isLocalOnly {
                ImportDictionaryButton(store: store, entry: entry)
            } else {
                Text(Int64(entry.size), format: .byteCount(style: .file))
                    .font(.callout).foregroundStyle(.secondary)
                Button("Download") { store.install(entry) }.buttonStyle(.bordered)
            }
        case let .downloading(progress):
            VStack(alignment: .trailing, spacing: 3) {
                HStack(spacing: 4) {
                    Text("Downloading")
                    Text(progress, format: .percent).monospacedDigit()
                }.font(.callout)
                ProgressView(value: progress).frame(width: 110)
            }
            dismissButton("Cancel") { store.cancel(entry) }
        case .preparing:
            ProgressView().controlSize(.small)
            Text("Preparing…").font(.callout)
            if store.canCancel(entry.id) {
                dismissButton("Cancel") { store.cancel(entry) }
            }
        case let .ready(count):
            VStack(alignment: .trailing, spacing: 3) {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityHidden(true)
                    Text("Ready")
                }
                Text(L10n.format("Words · %@", count.formatted())).font(.caption).foregroundStyle(.secondary)
            }
            if allowsRemoval {
                Button { confirmingRemoval = true } label: {
                    Image(systemName: "trash").frame(width: 20, height: 22)
                }
                .buttonStyle(.borderless)
                .help(L10n.format("Remove dictionary for %@", entry.removalName))
                .accessibilityLabel(L10n.format("Remove dictionary for %@", entry.removalName))
            }
        case .failed:
            if entry.isLocalOnly {
                ImportDictionaryButton(store: store, entry: entry)
            } else {
                Button("Retry") { store.install(entry) }.buttonStyle(.bordered)
            }
            if allowsRemoval {
                dismissButton("Dismiss") { store.remove(entry) }
            }
        }
    }

    private func dismissButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark.circle").frame(width: 20, height: 22)
        }
        .buttonStyle(.borderless)
        .help(title)
        .accessibilityLabel(title)
    }
}

private struct ImportDictionaryButton: View {
    let store: DictionaryStore
    let entry: DictionaryEntry
    var replacingLegacy = false
    @State private var choosingFile = false
    @State private var importError: String?
    private static let fileTypes = ["txt", "dic"].compactMap { UTType(filenameExtension: $0) }

    var body: some View {
        Button("Import…") { choosingFile = true }
            .buttonStyle(.bordered)
            .fileImporter(isPresented: $choosingFile, allowedContentTypes: Self.fileTypes) { result in
                switch result {
                case .success(let file): store.importFile(file, for: entry, replacingLegacy: replacingLegacy)
                case .failure(let error): importError = error.localizedDescription
                }
            }
            .alert("Could not prepare this dictionary.", isPresented: Binding(
                get: { importError != nil }, set: { if !$0 { importError = nil } }
            )) { Button("OK") { importError = nil } } message: { Text(importError ?? "") }
    }
}
