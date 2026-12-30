// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UniformTypeIdentifiers

struct CheatsOverlayView: View {
    let titleID: UInt64
    let onCheatsChanged: () -> Void

    @Environment(\.clawAccent) private var accent
    @State private var entries: [ThreeDSCheatEntry] = []
    @State private var importing = false
    @State private var editingEntry: ThreeDSCheatEntry?
    @State private var addingNew = false
    @State private var errorMessage: String?

    var body: some View {
        ClawOptionsPage(title: "Cheats", symbol: "wand.and.stars") {
            ClawSettingsSection(
                title: "Session integrity",
                footer: titleID == 0
                    ? "Title ID unavailable for this ROM."
                    : "Title ID \(String(format: "%016llX", titleID)) · Stored as Citra/Gateway .txt cheats."
            ) {
                HStack {
                    Text("Active cheats")
                    Spacer()
                    Text(entries.contains(where: \.isEnabled) ? "\(entries.filter(\.isEnabled).count) active" : "None")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(entries.contains(where: \.isEnabled) ? accent : .secondary)
                }
                .accessibilityIdentifier("activeCheatsSummary")
            }

            HStack(spacing: 10) {
                Button {
                    addingNew = true
                } label: {
                    Label("Add Cheat", systemImage: "plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(ClawPrimaryButton())
                .disabled(titleID == 0)
                .accessibilityIdentifier("addCheatButton")

                Button {
                    importing = true
                } label: {
                    Label("Import .txt", systemImage: "doc.badge.plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(titleID == 0)
                .accessibilityIdentifier("importCheatsButton")
            }

            if entries.isEmpty {
                ClawSettingsSection(title: "Saved cheats") {
                    Text("No cheats for this game yet. Add a Gateway/Citra code or import a .txt cheat file.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } else {
                ClawSettingsSection(title: "Saved cheats") {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                        if index > 0 { Divider() }
                        HStack(alignment: .center, spacing: 10) {
                            Toggle(isOn: Binding(
                                get: { entries.indices.contains(index) ? entries[index].isEnabled : false },
                                set: { enabled in
                                    guard entries.indices.contains(index) else { return }
                                    entries[index].isEnabled = enabled
                                    persist()
                                }
                            )) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.name)
                                        .font(.subheadline.weight(.medium))
                                    Text("\(entry.codeLines.count) line\(entry.codeLines.count == 1 ? "" : "s")")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .accessibilityIdentifier("cheatToggle.\(entry.name)")

                            Button {
                                editingEntry = entry
                            } label: {
                                Image(systemName: "pencil")
                                    .frame(width: 34, height: 34)
                            }
                            .buttonStyle(.bordered)
                            .accessibilityLabel("Edit \(entry.name)")
                        }
                    }
                }
            }
        }
        .onAppear { reloadFromDisk() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.plainText]) { result in
            switch result {
            case .success(let url):
                importFile(from: url)
            case .failure(let error):
                errorMessage = error.localizedDescription
            }
        }
        .sheet(isPresented: $addingNew) {
            CheatEditorSheet(title: "New Cheat", initial: ThreeDSCheatEntry(name: "", codeLines: [])) { created in
                entries.append(created)
                persist()
            }
        }
        .sheet(item: $editingEntry) { target in
            CheatEditorSheet(
                title: "Edit Cheat",
                initial: target,
                onDelete: {
                    entries.removeAll { $0.id == target.id }
                    persist()
                }
            ) { updated in
                if let idx = entries.firstIndex(where: { $0.id == target.id }) {
                    entries[idx] = updated
                    persist()
                }
            }
        }
        .alert("Cheat Error", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func reloadFromDisk() {
        entries = ThreeDSCheatStore.load(titleID: titleID)
    }

    private func persist() {
        do {
            try ThreeDSCheatStore.save(entries, titleID: titleID)
            onCheatsChanged()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func importFile(from url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .ascii) else {
                errorMessage = "The selected cheat file could not be decoded as text."
                return
            }
            entries = try ThreeDSCheatStore.importText(text, titleID: titleID)
            onCheatsChanged()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct CheatEditorSheet: View {
    let title: String
    let initial: ThreeDSCheatEntry
    var onDelete: (() -> Void)? = nil
    let onSave: (ThreeDSCheatEntry) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var codeText: String
    @State private var notesText: String
    @State private var isEnabled: Bool

    init(
        title: String,
        initial: ThreeDSCheatEntry,
        onDelete: (() -> Void)? = nil,
        onSave: @escaping (ThreeDSCheatEntry) -> Void
    ) {
        self.title = title
        self.initial = initial
        self.onDelete = onDelete
        self.onSave = onSave
        _name = State(initialValue: initial.name)
        _codeText = State(initialValue: initial.codeText)
        _notesText = State(initialValue: initial.notesText)
        _isEnabled = State(initialValue: initial.isEnabled)
    }

    private var validation: (validLines: [String], invalidLines: [String]) {
        GatewayCheatParser.validateCodeBlock(codeText)
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !validation.validLines.isEmpty &&
            validation.invalidLines.isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Details") {
                    TextField("Cheat Name", text: $name)
                    Toggle("Enabled", isOn: $isEnabled)
                }
                Section {
                    TextEditor(text: $codeText)
                        .font(.system(.callout, design: .monospaced))
                        .frame(minHeight: 140)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                } header: {
                    Text("Gateway / Action Replay Code")
                } footer: {
                    if let bad = validation.invalidLines.first {
                        Text("Invalid code line: \(bad). Expected 8 hex digits, a space, and 8 hex digits.")
                            .foregroundStyle(.red)
                    } else {
                        Text("One 32-bit instruction pair per line, e.g. 00123456 000003E7.")
                    }
                }
                Section("Notes (Optional)") {
                    TextEditor(text: $notesText)
                        .frame(minHeight: 70)
                }
                if let onDelete {
                    Section {
                        Button("Delete Cheat", role: .destructive) {
                            onDelete()
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let cleanNotes = notesText
                            .components(separatedBy: .newlines)
                            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                            .filter { !$0.isEmpty }
                        let updated = ThreeDSCheatEntry(
                            id: initial.id,
                            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                            codeLines: validation.validLines,
                            notes: cleanNotes,
                            isEnabled: isEnabled
                        )
                        onSave(updated)
                        dismiss()
                    }
                    .disabled(!canSave)
                }
            }
        }
    }
}
