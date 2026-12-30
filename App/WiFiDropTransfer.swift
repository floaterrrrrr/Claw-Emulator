// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

struct WiFiDropThemeSnapshot: Equatable, Sendable {
    enum Appearance: String, Equatable, Sendable {
        case light, dark
    }

    let accentHex: String
    let accentInkHex: String
    let appearance: Appearance
    let deviceLabel: String

    static let `default` = WiFiDropThemeSnapshot(
        accentHex: "#FF8538",
        accentInkHex: "#111113",
        appearance: .dark,
        deviceLabel: "iPhone"
    )

    init(accentHex: String = "#FF8538", accentInkHex: String? = nil,
         appearance: Appearance = .dark, deviceLabel: String = "iPhone") {
        let normalized = Self.normalizeHex(accentHex) ?? "#FF8538"
        self.accentHex = normalized
        self.accentInkHex = accentInkHex.flatMap(Self.normalizeHex) ?? Self.contrastInkHex(forHex: normalized)
        self.appearance = appearance
        let cleanLabel = deviceLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        self.deviceLabel = cleanLabel.isEmpty ? "iPhone" : cleanLabel
    }

    var accentSoftCSS: String {
        guard let (r, g, b) = Self.rgbComponents(fromHex: accentHex) else {
            return "rgba(255, 133, 56, 0.14)"
        }
        return "rgba(\(Int(round(r * 255))), \(Int(round(g * 255))), \(Int(round(b * 255))), 0.14)"
    }

    static func contrastInkHex(red: Double, green: Double, blue: Double) -> String {
        func linear(_ value: Double) -> Double {
            let clamped = min(1, max(0, value))
            return clamped <= 0.04045 ? clamped / 12.92 : pow((clamped + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        return luminance > 0.179 ? "#111113" : "#FFFFFF"
    }

    static func contrastInkHex(forHex hex: String) -> String {
        guard let (r, g, b) = rgbComponents(fromHex: hex) else { return "#FFFFFF" }
        return contrastInkHex(red: r, green: g, blue: b)
    }

    static func normalizeHex(_ raw: String) -> String? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("#") { trimmed.removeFirst() }
        guard trimmed.count == 6, let value = Int(trimmed, radix: 16) else { return nil }
        return String(format: "#%06X", value)
    }

    static func rgbComponents(fromHex hex: String) -> (Double, Double, Double)? {
        guard let norm = normalizeHex(hex), let value = Int(norm.dropFirst(), radix: 16) else { return nil }
        return (
            Double((value >> 16) & 0xFF) / 255.0,
            Double((value >> 8) & 0xFF) / 255.0,
            Double(value & 0xFF) / 255.0
        )
    }
}

struct WiFiDropStatusPayload: Codable, Equatable, Sendable {
    let ok: Bool
    let accentHex: String
    let accentInkHex: String
    let appearance: String
    let deviceLabel: String
    let endpoint: String?
}

enum WiFiDropImportKind: Equatable, Sendable {
    case rom(GameSystem)
    case archive
    case skin
    case saveState
    case batterySave
    case unsupported

    static let acceptedExtensions: [String] =
        GameSystem.allCases.flatMap(\.extensions) + ["zip", "7z", "deltaskin", "manicskin", "cst", "sav", "srm"]

    static func classify(fileName: String) -> WiFiDropImportKind {
        let ext = URL(fileURLWithPath: fileName).pathExtension.lowercased()
        guard !ext.isEmpty else { return .unsupported }
        if let system = GameSystem.identify(extension: ext) { return .rom(system) }
        if ext == "zip" || ext == "7z" { return .archive }
        if ext == "deltaskin" || ext == "manicskin" { return .skin }
        if ext == "cst" { return .saveState }
        if ext == "sav" || ext == "srm" { return .batterySave }
        return .unsupported
    }
}

enum WiFiDropTransferError: LocalizedError, Equatable, Sendable {
    case headersTooLarge
    case malformedRequest(String)
    case unsupportedTransferEncoding
    case invalidFilename
    case incompleteTransfer
    case payloadTooLarge
    case diskWriteFailed(String)

    var errorDescription: String? {
        switch self {
        case .headersTooLarge: return "HTTP request headers exceeded the size limit."
        case .malformedRequest(let detail): return "Malformed HTTP request: \(detail)"
        case .unsupportedTransferEncoding: return "Chunked transfer encoding is not supported; send Content-Length."
        case .invalidFilename: return "The uploaded filename is invalid or contains unsafe path characters."
        case .incompleteTransfer: return "The transfer ended before all bytes were received."
        case .payloadTooLarge: return "The uploaded form metadata is too large."
        case .diskWriteFailed(let detail): return "Could not write uploaded file to disk: \(detail)"
        }
    }
}

enum WiFiDropSanitizer {
    static func sanitizeFilename(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix(".") else { return nil }
        guard !trimmed.contains("/"), !trimmed.contains("\\"), !trimmed.contains("..") else {
            return nil
        }
        for scalar in trimmed.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F { return nil }
        }

        let unsafe = CharacterSet(charactersIn: ":*?\"<>|\0")
        var cleaned = ""
        cleaned.reserveCapacity(trimmed.count)
        for scalar in trimmed.unicodeScalars {
            cleaned.unicodeScalars.append(unsafe.contains(scalar) ? "_" : scalar)
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, !cleaned.hasPrefix(".") else { return nil }

        let dotIndex = cleaned.lastIndex(of: ".")
        let ext: String
        let base: String
        if let dotIndex, dotIndex != cleaned.startIndex, cleaned.index(after: dotIndex) != cleaned.endIndex {
            base = String(cleaned[..<dotIndex]).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            ext = String(cleaned[dotIndex...]).trimmingCharacters(in: .whitespaces)
        } else {
            base = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            ext = ""
        }
        guard !base.isEmpty else { return nil }

        let maxBytes = 200
        let extBytes = ext.utf8.count
        guard extBytes < maxBytes else { return nil }
        let maxBaseBytes = maxBytes - extBytes
        var truncatedBase = ""
        var used = 0
        for character in base {
            let cost = String(character).utf8.count
            if used + cost > maxBaseBytes { break }
            truncatedBase.append(character)
            used += cost
        }
        truncatedBase = truncatedBase.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        guard !truncatedBase.isEmpty else { return nil }
        let result = truncatedBase + ext
        guard !result.contains(".."), !result.contains("/"), !result.contains("\\") else { return nil }
        return result
    }
}

struct WiFiDropHTTPRequestHead: Equatable, Sendable {
    let method: String
    let path: String
    let queryFileName: String?
    let contentLength: Int64?
    let boundary: String?
    let fileNameHeader: String?
    let expectContinue: Bool
    let isChunked: Bool
    let host: String?
    let origin: String?
    let pairingKey: String?

    static let maxHeaderBytes = 16 * 1024

    static func parse(from buffer: Data) throws -> (head: WiFiDropHTTPRequestHead, bodyOffset: Data.Index)? {
        let delimiter = Data([13, 10, 13, 10]) // \r\n\r\n
        guard let range = buffer.firstRange(of: delimiter) else {
            if buffer.count > maxHeaderBytes { throw WiFiDropTransferError.headersTooLarge }
            return nil
        }
        let headerCount = buffer.distance(from: buffer.startIndex, to: range.lowerBound)
        guard headerCount <= maxHeaderBytes else { throw WiFiDropTransferError.headersTooLarge }
        guard let rawHead = String(data: buffer[buffer.startIndex..<range.lowerBound], encoding: .utf8)
                ?? String(data: buffer[buffer.startIndex..<range.lowerBound], encoding: .isoLatin1) else {
            throw WiFiDropTransferError.malformedRequest("Unreadable HTTP header encoding.")
        }
        let lines = rawHead.components(separatedBy: "\r\n")
        guard let requestLine = lines.first, !requestLine.isEmpty else {
            throw WiFiDropTransferError.malformedRequest("Missing request line.")
        }
        let parts = requestLine.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard parts.count == 3, parts[2].uppercased().hasPrefix("HTTP/1.") else {
            throw WiFiDropTransferError.malformedRequest("Unsupported HTTP request line.")
        }
        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])
        let components = URLComponents(string: rawTarget)
        let path = components?.path ?? rawTarget.split(separator: "?", maxSplits: 1).first.map(String.init) ?? "/"
        let queryFileName = components?.queryItems?.first(where: { $0.name == "filename" })?.value

        var headers: [String: String] = [:]
        for line in lines.dropFirst() where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else {
                throw WiFiDropTransferError.malformedRequest("Invalid header syntax.")
            }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }

        let transferEncoding = headers["transfer-encoding"]?.lowercased() ?? ""
        let isChunked = transferEncoding.contains("chunked")

        var contentLength: Int64? = nil
        if let rawLength = headers["content-length"] {
            guard let parsed = Int64(rawLength), parsed >= 0 else {
                throw WiFiDropTransferError.malformedRequest("Invalid Content-Length.")
            }
            contentLength = parsed
        }

        let boundary = headers["content-type"].flatMap(extractBoundary)
        let rawXName = headers["x-file-name"].map { $0.removingPercentEncoding ?? $0 }
        let expectContinue = (headers["expect"]?.lowercased().contains("100-continue") == true)

        let head = WiFiDropHTTPRequestHead(
            method: method,
            path: path,
            queryFileName: queryFileName,
            contentLength: contentLength,
            boundary: boundary,
            fileNameHeader: rawXName,
            expectContinue: expectContinue,
            isChunked: isChunked,
            host: headers["host"],
            origin: headers["origin"],
            pairingKey: headers[WiFiDropPairing.headerName.lowercased()]
        )
        return (head, range.upperBound)
    }

    private static func extractBoundary(from contentType: String) -> String? {
        let lower = contentType.lowercased()
        guard lower.contains("multipart/form-data") else { return nil }
        for segment in contentType.split(separator: ";").dropFirst() {
            let trimmed = segment.trimmingCharacters(in: .whitespaces)
            guard trimmed.lowercased().hasPrefix("boundary=") else { continue }
            var value = String(trimmed.dropFirst("boundary=".count)).trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 {
                value = String(value.dropFirst().dropLast())
            }
            return value.isEmpty || value.count > 128 ? nil : value
        }
        return nil
    }
}

/// Gatekeeping for uploads. The secret travels in the URL fragment shown on the
/// device (and in its QR code); the web page reads it and returns it in a header.
enum WiFiDropPairing {
    static let headerName = "X-Claw-Key"
    /// No 0/O or 1/I/L, so the code can be typed from the screen.
    static let alphabet = Array("abcdefghjkmnpqrstuvwxyz23456789")
    static let secretLength = 8

    enum Rejection: Equatable, Sendable {
        case foreignHost, crossOrigin, unpaired
    }

    static func makeSecret() -> String {
        var generator = SystemRandomNumberGenerator()
        return String((0..<secretLength).map { _ in alphabet.randomElement(using: &generator)! })
    }

    static func rejection(for head: WiFiDropHTTPRequestHead, secret: String, port: UInt16) -> Rejection? {
        // A DNS-rebinding page reaches this server under its own domain name.
        guard let host = head.host?.lowercased(), isLocalAuthority(host, port: port) else {
            return .foreignHost
        }
        // Browsers always attach Origin to a POST; other clients may omit it.
        if let origin = head.origin, origin.lowercased() != "http://\(host)" {
            return .crossOrigin
        }
        guard let key = head.pairingKey, matches(key.lowercased(), secret) else {
            return .unpaired
        }
        return nil
    }

    /// An IPv4 literal, `localhost`, or a Bonjour `.local` name, on our port.
    private static func isLocalAuthority(_ authority: String, port: UInt16) -> Bool {
        let parts = authority.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[1] == String(port) else { return false }
        let name = String(parts[0])
        if name == "localhost" || name.hasSuffix(".local") { return true }
        let octets = name.split(separator: ".", omittingEmptySubsequences: false)
        return octets.count == 4 && octets.allSatisfy { UInt8($0) != nil }
    }

    private static func matches(_ candidate: String, _ secret: String) -> Bool {
        let a = Array(candidate.utf8), b = Array(secret.utf8)
        guard a.count == b.count else { return false }
        return zip(a, b).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
}

struct WiFiDropCompletedFile: Equatable, Sendable {
    let fileURL: URL
    let fileName: String
    let byteCount: Int64
}

final class WiFiDropStreamSession {
    enum Mode: Equatable, Sendable {
        case raw(fileName: String)
        case multipart(boundary: String)
    }

    private enum MultipartState {
        case preamble
        case partHeaders
        case partBody
        case boundarySuffix
        case finished
    }

    let stagingDirectory: URL
    let expectedLength: Int64
    let mode: Mode

    private(set) var totalReceived: Int64 = 0
    private(set) var activeFileName: String?
    private(set) var completedFiles: [WiFiDropCompletedFile] = []

    private var activeURL: URL?
    private var activeHandle: FileHandle?
    private var activeBytes: Int64 = 0
    private var aborted = false

    private var buffer = Data()
    private var multipartState: MultipartState = .preamble
    private var partWritingToDisk = false
    private let boundaryData: Data
    private let bodyMarkerData: Data

    private static let maxPartHeaderBytes = 16 * 1024
    private static let maxNonFileFieldBytes = 16 * 1024

    init(stagingRoot: URL, expectedLength: Int64, mode: Mode) throws {
        guard expectedLength >= 0 else {
            throw WiFiDropTransferError.malformedRequest("Negative Content-Length.")
        }
        self.stagingDirectory = stagingRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        self.expectedLength = expectedLength
        self.mode = mode
        switch mode {
        case .raw(let rawName):
            guard let clean = WiFiDropSanitizer.sanitizeFilename(rawName) else {
                throw WiFiDropTransferError.invalidFilename
            }
            self.boundaryData = Data()
            self.bodyMarkerData = Data()
            try FileManager.default.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
            try openDestination(fileName: clean)
        case .multipart(let boundary):
            guard !boundary.isEmpty, boundary.utf8.count <= 128 else {
                throw WiFiDropTransferError.malformedRequest("Invalid multipart boundary.")
            }
            self.boundaryData = Data("--\(boundary)".utf8)
            self.bodyMarkerData = Data("\r\n--\(boundary)".utf8)
            try FileManager.default.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        }
    }

    deinit {
        closeActiveHandle()
    }

    func append(_ chunk: Data) throws {
        guard !aborted else { return }
        if chunk.isEmpty { return }
        let nextTotal = totalReceived + Int64(chunk.count)
        guard nextTotal <= expectedLength else {
            abort()
            throw WiFiDropTransferError.malformedRequest("Body exceeded declared Content-Length.")
        }
        totalReceived = nextTotal

        do {
            switch mode {
            case .raw:
                try writeToActiveHandle(chunk)
            case .multipart:
                try processMultipart(chunk)
            }
        } catch {
            abort()
            throw error
        }
    }

    func finish() throws -> [WiFiDropCompletedFile] {
        guard !aborted else { throw WiFiDropTransferError.incompleteTransfer }
        guard totalReceived == expectedLength else {
            abort()
            throw WiFiDropTransferError.incompleteTransfer
        }
        switch mode {
        case .raw:
            try finalizeActiveFile()
            return completedFiles
        case .multipart:
            guard multipartState == .finished else {
                abort()
                throw WiFiDropTransferError.incompleteTransfer
            }
            return completedFiles
        }
    }

    func abort() {
        aborted = true
        closeActiveHandle()
        buffer.removeAll(keepingCapacity: false)
        try? FileManager.default.removeItem(at: stagingDirectory)
    }

    func cleanupStagingDirectory() {
        closeActiveHandle()
        try? FileManager.default.removeItem(at: stagingDirectory)
    }

    private func openDestination(fileName: String) throws {
        let folder = stagingDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent(fileName)
        guard FileManager.default.createFile(atPath: target.path, contents: nil) else {
            throw WiFiDropTransferError.diskWriteFailed("Unable to create temporary file.")
        }
        let handle = try FileHandle(forWritingTo: target)
        activeURL = target
        activeHandle = handle
        activeFileName = fileName
        activeBytes = 0
    }

    private func writeToActiveHandle(_ data: Data) throws {
        guard !data.isEmpty else { return }
        guard let handle = activeHandle else { return }
        do {
            try handle.write(contentsOf: data)
            activeBytes += Int64(data.count)
        } catch {
            throw WiFiDropTransferError.diskWriteFailed(error.localizedDescription)
        }
    }

    private func finalizeActiveFile() throws {
        guard let handle = activeHandle, let url = activeURL, let name = activeFileName else { return }
        try handle.close()
        activeHandle = nil
        activeURL = nil
        completedFiles.append(WiFiDropCompletedFile(fileURL: url, fileName: name, byteCount: activeBytes))
        activeBytes = 0
    }

    private func closeActiveHandle() {
        if let handle = activeHandle {
            try? handle.close()
        }
        activeHandle = nil
        activeURL = nil
    }

    private func processMultipart(_ chunk: Data) throws {
        guard multipartState != .finished else { return }
        buffer.append(chunk)
        let crlf = Data([13, 10])
        let doubleCRLF = Data([13, 10, 13, 10])
        let closingDashes = Data([45, 45])

        loop: while multipartState != .finished {
            switch multipartState {
            case .preamble:
                guard let range = buffer.firstRange(of: boundaryData) else {
                    if buffer.count > Self.maxPartHeaderBytes {
                        throw WiFiDropTransferError.headersTooLarge
                    }
                    break loop
                }
                buffer = Data(buffer[range.upperBound...])
                multipartState = .boundarySuffix

            case .boundarySuffix:
                guard buffer.count >= 2 else { break loop }
                let start = buffer.startIndex
                let second = buffer.index(after: start)
                let after = buffer.index(after: second)
                let pair = buffer[start..<after]
                if pair == closingDashes {
                    buffer.removeAll(keepingCapacity: false)
                    multipartState = .finished
                    break loop
                } else if pair == crlf {
                    buffer = Data(buffer[after...])
                    multipartState = .partHeaders
                } else {
                    throw WiFiDropTransferError.malformedRequest("Unexpected characters after multipart boundary.")
                }

            case .partHeaders:
                guard let range = buffer.firstRange(of: doubleCRLF) else {
                    if buffer.count > Self.maxPartHeaderBytes {
                        throw WiFiDropTransferError.headersTooLarge
                    }
                    break loop
                }
                let count = buffer.distance(from: buffer.startIndex, to: range.lowerBound)
                guard count <= Self.maxPartHeaderBytes else {
                    throw WiFiDropTransferError.headersTooLarge
                }
                let headerText = String(data: buffer[buffer.startIndex..<range.lowerBound], encoding: .utf8) ?? ""
                buffer = Data(buffer[range.upperBound...])
                if let rawFileName = Self.parsePartFilename(headerText) {
                    guard let clean = WiFiDropSanitizer.sanitizeFilename(rawFileName) else {
                        throw WiFiDropTransferError.invalidFilename
                    }
                    try openDestination(fileName: clean)
                    partWritingToDisk = true
                } else {
                    partWritingToDisk = false
                }
                multipartState = .partBody

            case .partBody:
                if let range = buffer.firstRange(of: bodyMarkerData) {
                    let prefix = Data(buffer[buffer.startIndex..<range.lowerBound])
                    if partWritingToDisk {
                        try writeToActiveHandle(prefix)
                        try finalizeActiveFile()
                    }
                    partWritingToDisk = false
                    buffer = Data(buffer[range.upperBound...])
                    multipartState = .boundarySuffix
                } else {
                    let tailKeep = bodyMarkerData.count
                    if buffer.count > tailKeep {
                        let flushCount = buffer.count - tailKeep
                        let flushEnd = buffer.index(buffer.startIndex, offsetBy: flushCount)
                        if partWritingToDisk {
                            try writeToActiveHandle(Data(buffer[buffer.startIndex..<flushEnd]))
                        } else if flushCount > Self.maxNonFileFieldBytes {
                            throw WiFiDropTransferError.payloadTooLarge
                        }
                        buffer = Data(buffer[flushEnd...])
                    }
                    break loop
                }

            case .finished:
                break loop
            }
        }
    }

    private static func parsePartFilename(_ headerText: String) -> String? {
        for line in headerText.components(separatedBy: "\r\n") {
            guard line.lowercased().hasPrefix("content-disposition:") else { continue }
            var starValue: String?
            var quotedValue: String?
            for token in line.split(separator: ";").dropFirst() {
                let piece = token.trimmingCharacters(in: .whitespaces)
                if piece.lowercased().hasPrefix("filename*=") {
                    let raw = String(piece.dropFirst("filename*=".count))
                    if let quoteSplit = raw.range(of: "''") {
                        let encoded = String(raw[quoteSplit.upperBound...])
                        starValue = encoded.removingPercentEncoding ?? encoded
                    }
                } else if piece.lowercased().hasPrefix("filename=") {
                    var value = String(piece.dropFirst("filename=".count))
                    if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 {
                        value = String(value.dropFirst().dropLast())
                    }
                    quotedValue = value
                }
            }
            if let starValue, !starValue.isEmpty { return starValue }
            if let quotedValue { return quotedValue }
        }
        return nil
    }
}

enum WiFiDropSaveMatchResult: Equatable, Sendable {
    case matched(Game)
    case notFound
    case ambiguous([Game])
}

enum WiFiDropSaveMatcher {
    struct SnapshotHeader: Equatable, Sendable {
        let core: Int32
        let titleID: UInt64
    }

    static func readSnapshotHeader(at url: URL) throws -> SnapshotHeader {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let header = try handle.read(upToCount: 256) ?? Data()
        guard header.count == 256 else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: "This save snapshot header is incomplete."])
        }
        let magic = Array(header.prefix(4))
        func u64(at offset: Int) -> UInt64 {
            (0..<8).reduce(UInt64(0)) { $0 | UInt64(header[offset + $1]) << ($1 * 8) }
        }
        let titleID = u64(at: 4)
        guard titleID != 0 else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: "This save snapshot has no valid title identifier."])
        }
        if magic == [67, 83, 84, 27] {
            return SnapshotHeader(core: 0, titleID: titleID)
        }
        if magic == [67, 82, 83, 1] {
            let coreValue = u64(at: 40)
            guard (1...3).contains(coreValue) else {
                throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: "Unsupported save snapshot core."])
            }
            return SnapshotHeader(core: Int32(coreValue), titleID: titleID)
        }
        throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: "Unrecognized Claw save snapshot format (.cst)."])
    }

    static func matchSnapshotGame(header: SnapshotHeader, games: [Game]) -> Game? {
        games.first { $0.titleID == header.titleID && $0.platform.core == header.core }
    }

    static func matchBatterySaveGame(fileName: String, games: [Game]) -> WiFiDropSaveMatchResult {
        let stem = URL(fileURLWithPath: fileName).deletingPathExtension().lastPathComponent
        let candidates = games.filter { $0.platform != .threeDS }
        if stem.count == 16, let hexTitle = UInt64(stem, radix: 16) {
            let idMatches = candidates.filter { $0.titleID == hexTitle }
            if idMatches.count == 1 { return .matched(idMatches[0]) }
            if idMatches.count > 1 { return .ambiguous(idMatches) }
        }

        let target = normalizeTitle(stem)
        guard !target.isEmpty else { return .notFound }

        let exact = candidates.filter { game in
            let rawStem = URL(fileURLWithPath: game.name).deletingPathExtension().lastPathComponent
            return normalizeTitle(ConsoleCatalog.displayName(game.name)) == target
                || normalizeTitle(rawStem) == target
                || normalizeTitle(game.name) == target
        }
        if exact.count == 1 { return .matched(exact[0]) }
        if exact.count > 1 { return .ambiguous(exact) }
        return .notFound
    }

    static func installBatterySave(from source: URL, for game: Game, coreDirectory: URL) throws {
        guard game.platform != .threeDS else {
            throw CocoaError(.fileReadUnsupportedScheme, userInfo: [NSLocalizedDescriptionKey:
                "3DS cartridge saves cannot be imported as raw .sav/.srm files. Use a Claw .cst save snapshot instead."])
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: source.path)
        let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              size > 0, size <= 32 * 1024 * 1024 else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey:
                "The battery save file is empty or exceeds the 32 MB limit."])
        }

        let titleID = game.titleID ?? game.platform.saveIdentity(for: game.id)
        let hex = String(format: "%016llX", titleID)
        let directory = coreDirectory
            .appendingPathComponent("BatterySaves", isDirectory: true)
            .appendingPathComponent(hex, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let destination = directory.appendingPathComponent("battery.srm")
        if FileManager.default.fileExists(atPath: destination.path) {
            let backups = directory.appendingPathComponent("Backups", isDirectory: true)
            try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
            let stamp = Int64(Date().timeIntervalSince1970 * 1000)
            let backup = backups.appendingPathComponent("battery.\(stamp)-\(UUID().uuidString.prefix(6)).srm.bak")
            try FileManager.default.copyItem(at: destination, to: backup)
            let existing = (try? FileManager.default.contentsOfDirectory(at: backups,
                includingPropertiesForKeys: [.creationDateKey], options: .skipsHiddenFiles)) ?? []
            if existing.count > 5 {
                let sorted = existing.sorted { $0.lastPathComponent < $1.lastPathComponent }
                for stale in sorted.dropLast(5) {
                    try? FileManager.default.removeItem(at: stale)
                }
            }
        }

        let staged = directory.appendingPathComponent("\(UUID().uuidString).srm.part")
        defer { try? FileManager.default.removeItem(at: staged) }
        try FileManager.default.copyItem(at: source, to: staged)
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: staged)
        } else {
            try FileManager.default.moveItem(at: staged, to: destination)
        }
    }

    private static func normalizeTitle(_ value: String) -> String {
        value.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
    }
}
