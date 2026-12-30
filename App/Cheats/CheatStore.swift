// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

struct ThreeDSCheatEntry: Identifiable, Equatable, Sendable {
    let id: UUID
    var name: String
    var codeLines: [String]
    var notes: [String]
    var isEnabled: Bool

    init(
        id: UUID = UUID(),
        name: String,
        codeLines: [String],
        notes: [String] = [],
        isEnabled: Bool = false
    ) {
        self.id = id
        self.name = name
        self.codeLines = codeLines
        self.notes = notes
        self.isEnabled = isEnabled
    }

    var codeText: String {
        codeLines.joined(separator: "\n")
    }

    var notesText: String {
        notes.joined(separator: "\n")
    }
}

enum GatewayCheatParser {
    static func normalizedCodeLine(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(whereSeparator: { $0.isWhitespace })
        guard parts.count == 2 else { return nil }
        let lhs = String(parts[0])
        let rhs = String(parts[1])
        guard lhs.count == 8, rhs.count == 8,
              lhs.allSatisfy(\.isHexDigit), rhs.allSatisfy(\.isHexDigit) else {
            return nil
        }
        return "\(lhs.uppercased()) \(rhs.uppercased())"
    }

    static func validateCodeBlock(_ text: String) -> (validLines: [String], invalidLines: [String]) {
        var valid: [String] = []
        var invalid: [String] = []
        for rawLine in text.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if let normalized = normalizedCodeLine(trimmed) {
                valid.append(normalized)
            } else {
                invalid.append(trimmed)
            }
        }
        return (valid, invalid)
    }

    static func parse(_ content: String) -> [ThreeDSCheatEntry] {
        var cleaned = content
        if cleaned.hasPrefix("\u{FEFF}") {
            cleaned.removeFirst()
        }
        let lines = cleaned
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")

        var entries: [ThreeDSCheatEntry] = []
        var currentName: String?
        var currentLines: [String] = []
        var currentNotes: [String] = []
        var currentEnabled = false
        var currentInvalid = false
        var inBraceComment = false

        func flushCurrent() {
            guard let name = currentName else { return }
            let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedName.isEmpty && !currentInvalid && !currentLines.isEmpty {
                entries.append(ThreeDSCheatEntry(
                    name: trimmedName,
                    codeLines: currentLines,
                    notes: currentNotes,
                    isEnabled: currentEnabled
                ))
            }
            currentName = nil
            currentLines = []
            currentNotes = []
            currentEnabled = false
            currentInvalid = false
        }

        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if inBraceComment {
                if let endIdx = line.firstIndex(of: "}") {
                    let note = String(line[..<endIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !note.isEmpty { currentNotes.append(note) }
                    inBraceComment = false
                } else if !line.isEmpty {
                    currentNotes.append(line)
                }
                continue
            }

            if line.isEmpty { continue }

            // Folder markers in Gateway/Citra files: [++Folder++] or [--]
            if (line.hasPrefix("[++") && line.hasSuffix("++]")) || line == "[--]" {
                flushCurrent()
                continue
            }

            if line.hasPrefix("[") && line.hasSuffix("]") && line.count >= 3 {
                flushCurrent()
                let inner = String(line.dropFirst().dropLast())
                currentName = inner
                continue
            }

            guard currentName != nil else { continue }

            if line.hasPrefix("{") {
                if line.hasSuffix("}") && line.count >= 2 {
                    let inner = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !inner.isEmpty { currentNotes.append(inner) }
                } else {
                    let inner = String(line.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !inner.isEmpty { currentNotes.append(inner) }
                    inBraceComment = true
                }
                continue
            }

            if line.hasPrefix("*") {
                let directive = String(line.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
                if directive.caseInsensitiveCompare("citra_enabled") == .orderedSame {
                    currentEnabled = true
                } else if directive.caseInsensitiveCompare("citra_disabled") == .orderedSame {
                    currentEnabled = false
                } else if !directive.isEmpty {
                    currentNotes.append(directive)
                }
                continue
            }

            if let normalized = normalizedCodeLine(line) {
                currentLines.append(normalized)
            } else {
                currentInvalid = true
            }
        }

        if !inBraceComment {
            flushCurrent()
        }
        return entries
    }

    static func serialize(_ entries: [ThreeDSCheatEntry]) -> String {
        var blocks: [String] = []
        for entry in entries {
            let trimmedName = entry.name
                .replacingOccurrences(of: "[", with: "(")
                .replacingOccurrences(of: "]", with: ")")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedName.isEmpty, !entry.codeLines.isEmpty else { continue }
            var lines: [String] = ["[\(trimmedName)]"]
            if entry.isEnabled {
                lines.append("*citra_enabled")
            }
            for note in entry.notes {
                let cleanNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleanNote.isEmpty && cleanNote.caseInsensitiveCompare("citra_enabled") != .orderedSame {
                    lines.append("*\(cleanNote)")
                }
            }
            lines.append(contentsOf: entry.codeLines)
            blocks.append(lines.joined(separator: "\n"))
        }
        return blocks.isEmpty ? "" : blocks.joined(separator: "\n\n") + "\n"
    }
}

enum ThreeDSCheatStore {
    static var defaultDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("EmulationData", isDirectory: true)
            .appendingPathComponent("cheats", isDirectory: true)
    }

    static func fileURL(for titleID: UInt64, in directory: URL? = nil) -> URL {
        let dir = directory ?? defaultDirectory
        let filename = String(format: "%016llX.txt", titleID)
        return dir.appendingPathComponent(filename, isDirectory: false)
    }

    static func load(titleID: UInt64, in directory: URL? = nil) -> [ThreeDSCheatEntry] {
        guard titleID != 0 else { return [] }
        let url = fileURL(for: titleID, in: directory)
        guard let data = try? Data(contentsOf: url),
              let content = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .ascii) else {
            return []
        }
        return GatewayCheatParser.parse(content)
    }

    static func save(_ entries: [ThreeDSCheatEntry], titleID: UInt64, in directory: URL? = nil) throws {
        guard titleID != 0 else { return }
        let dir = directory ?? defaultDirectory
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = fileURL(for: titleID, in: dir)
        let text = GatewayCheatParser.serialize(entries)
        if text.isEmpty {
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
            return
        }
        try Data(text.utf8).write(to: url, options: .atomic)
    }

    @discardableResult
    static func importText(_ rawText: String, titleID: UInt64, in directory: URL? = nil) throws -> [ThreeDSCheatEntry] {
        let imported = GatewayCheatParser.parse(rawText)
        guard !imported.isEmpty else {
            throw NSError(domain: "ClawCheats", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "No valid Gateway/Citra cheat entries were found in the file."
            ])
        }
        var current = load(titleID: titleID, in: directory)
        for entry in imported {
            if let existingIdx = current.firstIndex(where: { $0.name.caseInsensitiveCompare(entry.name) == .orderedSame }) {
                current[existingIdx] = ThreeDSCheatEntry(
                    id: current[existingIdx].id,
                    name: entry.name,
                    codeLines: entry.codeLines,
                    notes: entry.notes,
                    isEnabled: entry.isEnabled || current[existingIdx].isEnabled
                )
            } else {
                current.append(entry)
            }
        }
        try save(current, titleID: titleID, in: directory)
        return current
    }

    static func hasActiveCheats(titleID: UInt64, in directory: URL? = nil) -> Bool {
        load(titleID: titleID, in: directory).contains(where: \.isEnabled)
    }
}
