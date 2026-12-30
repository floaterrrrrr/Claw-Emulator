// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

enum ConsoleLibraryInterface: String, CaseIterable, Identifiable {
    case modern, authentic
    var id: String { rawValue }
    var title: String { self == .modern ? "Claw UI" : "Stacked UI" }
    var summary: String {
        self == .modern ? "A focused cover carousel with subtle accent lighting."
            : "Browse by system, with a game list and cover panel."
    }
}

enum ConsoleSort: String, CaseIterable, Identifiable {
    case recent, title, playtime
    var id: String { rawValue }
    var title: String {
        switch self { case .recent: return "Recently played"; case .title: return "Title"; case .playtime: return "Time played" }
    }
}

// Readable hardware cards share their proportions in both library interfaces.
// Phones scroll the row; wider displays can fit all systems without squeezing.
struct ConsoleSystemBarLayout {
    static let regularHeight = 74.0
    static let largeTextHeight = 90.0
    let itemWidth: Double
    let itemHeight: Double
    let height: Double
    let spacing: Double
    let contentWidth: Double
    init(width: Double, largeText: Bool, count: Int = GameSystem.allCases.count + 1) {
        let available = width.isFinite ? max(0, width) : 0
        let items = max(1, count)
        spacing = 9
        let gaps = Double(items - 1) * spacing
        // Keep the hardware icons and labels readable on phones. Extra systems
        // scroll horizontally instead of being squeezed into tiny pills.
        itemWidth = largeText ? 132 : min(112, max(92, (available - 6 - gaps) / Double(items)))
        itemHeight = largeText ? 76 : 60
        height = largeText ? Self.largeTextHeight : Self.regularHeight
        contentWidth = Double(items) * itemWidth + gaps + 6
    }
}

enum ConsoleCatalog {
    static func displayName(_ value: String) -> String {
        var name = value.replacingOccurrences(of: "(?i)\\s*\\((USA|Europe|Japan|World|Korea|Taiwan|Australia|En[,)]|Rev[ .])[^)]*\\).*", with: "", options: .regularExpression)
        name = name.replacingOccurrences(of: "(?i)\\s+(decrypted|encrypted|trimmed)$", with: "", options: .regularExpression)
        name = name.replacingOccurrences(of: "\\s*\\[[^]]*\\]", with: "", options: .regularExpression)
        return name.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func games(_ games: [Game], system: GameSystem?, favorites: Bool, search: String,
                      sort: ConsoleSort) -> [Game] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return games.filter {
            (system == nil || $0.platform == system) && (!favorites || $0.favorite == true) &&
                (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query))
        }.sorted { a, b in
            if sort == .recent, a.lastPlayed != b.lastPlayed {
                return (a.lastPlayed ?? .distantPast) > (b.lastPlayed ?? .distantPast)
            }
            if sort == .playtime, seconds(a.playedSeconds) != seconds(b.playedSeconds) {
                return seconds(a.playedSeconds) > seconds(b.playedSeconds)
            }
            let order = a.name.localizedStandardCompare(b.name)
            return order == .orderedSame ? a.id.uuidString < b.id.uuidString : order == .orderedAscending
        }
    }
    static func seconds(_ value: Double?) -> Double {
        guard let value, value.isFinite, value > 0 else { return 0 }
        return value
    }
    static func playtime(_ value: Double?) -> String {
        let minutes = Int(min(seconds(value), 3_153_600_000) / 60)
        if minutes == 0 { return "Less than a minute" }
        if minutes < 60 { return "\(minutes)m" }
        return "\(minutes / 60)h \(minutes % 60)m"
    }
}

// Geometry budget for a fixed portrait HOME screen, excluding header and bottom dock.
// Optional recent tiles yield space first; large accessibility text uses a scroll fallback.
struct ConsolePortraitLayout {
    let coverSide: Double
    let showRecent: Bool
    let filterHeight: Double
    init(width: Double, height: Double, hasRecent: Bool, hasResume: Bool = false, largeText: Bool = false) {
        filterHeight = largeText ? ConsoleSystemBarLayout.largeTextHeight : ConsoleSystemBarLayout.regularHeight
        // Filters 74/90, cover light inset 20, details 46, launch 48/88,
        // actions 44, row gaps 25 and vertical padding 8. Count/sort live in Search.
        let base = 191.0 + filterHeight + (hasResume ? 40 : 0)
        showRecent = hasRecent && height - base - 85 >= 145
        coverSide = max(64, min(width * 0.68, height - base - (showRecent ? 85 : 0)))
    }
}

enum CoverArtLifecycle {
    static func shouldReleaseImage(visible: Bool, active: Bool, memoryPressure: Bool = false) -> Bool {
        memoryPressure || (!visible && active)
    }
}

// Pure battery formatting shared by the library and the in-game header. The
// monitor owns live UIDevice values; these helpers keep placeholders and
// accessibility copy identical in both places.
enum BatteryPresentation {
    static func percentText(_ level: Float) -> String {
        guard level.isFinite, level >= 0 else { return "—" }
        return "\(min(100, Int((level * 100).rounded())))%"
    }
    static func symbolName(_ level: Float) -> String {
        guard level.isFinite, level >= 0 else { return "battery.0percent" }
        if level <= 0.15 { return "battery.0percent" }
        if level <= 0.35 { return "battery.25percent" }
        if level <= 0.65 { return "battery.50percent" }
        if level <= 0.85 { return "battery.75percent" }
        return "battery.100percent"
    }
    static func accessibilityText(_ level: Float, charging: Bool) -> String {
        guard level.isFinite, level >= 0 else { return "Battery unavailable" }
        let percent = min(100, Int((level * 100).rounded()))
        return "Battery \(percent) percent" + (charging ? ", charging" : "")
    }
}

// Input presses are unioned per source. A duplicate visual region for one
// input uses its own source, so releasing one region or a controller must not
// cancel the same input still held by another region.
struct HeldInputUnion<Input: Hashable> {
    private var held: [String: Set<Input>] = [:]
    var allInputs: Set<Input> { Set(held.values.flatMap { $0 }) }
    // Returns the new pressed state only when it actually changed; nil means
    // another source already holds the input (or already released it).
    mutating func set(_ input: Input, pressed: Bool, source: String) -> Bool? {
        let wasPressed = held.values.contains { $0.contains(input) }
        if pressed { held[source, default: []].insert(input) } else { held[source]?.remove(input) }
        let nowPressed = held.values.contains { $0.contains(input) }
        return wasPressed == nowPressed ? nil : nowPressed
    }
    mutating func removeAll() { held.removeAll() }
}

// Horizontal dock selection with a dead zone around internal boundaries.
// Returning nil means "keep the current page"; this prevents a finger resting
// on a boundary from alternating pages and firing repeated haptics. The outer
// edges are not dead zones because the first and last pages must stay reachable.
enum ConsoleNavigation {
    static func selectionIndex(forX x: Double, width: Double, count: Int,
                               deadZone: Double = 10) -> Int? {
        guard count > 0, width.isFinite, width > 0, x.isFinite else { return nil }
        let clamped = min(max(x, 0), width.nextDown)
        let cell = width / Double(count)
        guard cell.isFinite, cell > 0 else { return nil }
        let raw = clamped / cell
        let boundary = raw.rounded()
        let zone = deadZone.isFinite ? max(0, deadZone) : 0
        // Compare in points. Dividing and then multiplying the distance made
        // an exact 10-point edge become 9.999999999999996 on both architectures.
        if boundary >= 1, boundary <= Double(count - 1), abs(clamped - boundary * cell) < zone {
            return nil
        }
        return min(count - 1, max(0, Int(raw)))
    }
}

// No polling, wall clock, or frame-loop work. Call only at session transitions.
struct PlaytimeClock {
    private var startedAt: TimeInterval?
    mutating func resume(at uptime: TimeInterval) {
        guard uptime.isFinite, startedAt == nil else { return }
        startedAt = uptime
    }
    mutating func pause(at uptime: TimeInterval) -> TimeInterval {
        guard let start = startedAt else { return 0 }
        startedAt = nil
        guard uptime.isFinite, uptime >= start else { return 0 }
        return uptime - start
    }
}

extension GameSystem {
    var libretroDirectory: String {
        switch self {
        case .threeDS: return "Nintendo - Nintendo 3DS"
        case .ds: return "Nintendo - Nintendo DS"
        case .gba: return "Nintendo - Game Boy Advance"
        case .gb: return "Nintendo - Game Boy"
        case .gbc: return "Nintendo - Game Boy Color"
        case .nes: return "Nintendo - Nintendo Entertainment System"
        }
    }

    var libretroRepoName: String {
        switch self {
        case .threeDS: return "Nintendo_-_Nintendo_3DS"
        case .ds: return "Nintendo_-_Nintendo_DS"
        case .gba: return "Nintendo_-_Game_Boy_Advance"
        case .gb: return "Nintendo_-_Game_Boy"
        case .gbc: return "Nintendo_-_Game_Boy_Color"
        case .nes: return "Nintendo_-_Nintendo_Entertainment_System"
        }
    }

    var boxArtAspect: Double {
        switch self {
        case .threeDS, .ds: return 1.12
        case .gba, .gb, .gbc: return 1.0
        case .nes: return 0.72
        }
    }
}

enum BoxArtMatcher {
    enum Region: Int, Equatable, Sendable {
        case usa, world, europe, australia, japan, korea, other

        var defaultPriority: Int {
            switch self {
            case .usa: return 200
            case .world: return 160
            case .europe: return 120
            case .australia: return 80
            case .japan: return 40
            case .korea: return 20
            case .other: return 10
            }
        }
    }

    struct ParsedTitle: Equatable, Sendable {
        let tokens: [String]
        let regions: [Region]
        let isPrerelease: Bool
    }

    private static let regionMap: [String: Region] = [
        "usa": .usa, "u": .usa, "us": .usa,
        "world": .world, "w": .world,
        "europe": .europe, "eu": .europe, "e": .europe, "eur": .europe, "uk": .europe,
        "germany": .europe, "france": .europe, "spain": .europe, "italy": .europe,
        "australia": .australia, "a": .australia, "aus": .australia,
        "japan": .japan, "j": .japan, "jp": .japan, "jpn": .japan,
        "korea": .korea, "k": .korea, "kor": .korea,
        "canada": .usa
    ]

    private static let prereleaseMarkers: Set<String> = [
        "beta", "proto", "prototype", "demo", "sample", "kiosk", "preview", "promo", "test", "competition"
    ]

    private static let noiseParentheticalMarkers: Set<String> = [
        "decrypted", "encrypted", "trimmed", "en", "ja", "fr", "de", "es", "it", "ko", "zh", "zh-hans",
        "zh-hant", "nl", "pt", "pt-br", "sv", "ru", "pl", "da", "no", "fi",
        "rev", "v1", "v2", "alt", "sgb", "gb", "compatible", "ndsi", "enhanced", "virtual", "console",
        "eshop", "classic", "collectors", "edition", "switch", "3ds", "dsi", "disc", "unl", "aftermarket"
    ]

    private static let sequelGuardTokens: Set<String> = [
        "2", "3", "4", "5", "6", "7", "8", "9", "10",
        "ii", "iii", "iv", "v", "vi", "vii", "viii", "ix", "x",
        "dx", "ex", "sp", "hd", "plus", "deluxe", "ultra", "super", "mega", "alpha", "omega",
        "zero", "returns", "remake", "advance", "pocket", "generations", "origins", "special", "new", "mini",
        "black", "white", "sun", "moon", "red", "blue", "yellow", "green", "gold", "silver", "crystal",
        "ruby", "sapphire", "emerald", "diamond", "pearl", "platinum", "heartgold", "soulsilver",
        "firered", "leafgreen", "lets", "go"
    ]

    static func sanitizeNoIntroCharacters(_ title: String) -> String {
        let forbidden: Set<Character> = ["&", "*", "/", ":", "<", ">", "?", "\\", "|"]
        return String(title.map { forbidden.contains($0) ? "_" : $0 })
    }

    static func urlEncodedPathComponent(_ component: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return component.addingPercentEncoding(withAllowedCharacters: allowed) ?? component
    }

    static func decodeHTMLEntities(_ value: String) -> String {
        value.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&#x27;", with: "'", options: .caseInsensitive)
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
    }

    static func parseHTMLDirectoryIndex(_ html: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"(?i)href="([^"?]+\.png)"|href='([^'?]+\.png)'"#) else {
            return []
        }
        let ns = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: ns.length))
        var seen = Set<String>()
        var result: [String] = []
        for match in matches {
            let range = match.range(at: 1).location != NSNotFound ? match.range(at: 1) : match.range(at: 2)
            guard range.location != NSNotFound else { continue }
            var raw = ns.substring(with: range)
            if let slash = raw.lastIndex(of: "/") {
                raw = String(raw[raw.index(after: slash)...])
            }
            let entityDecoded = decodeHTMLEntities(raw)
            let unescaped = entityDecoded.removingPercentEncoding ?? entityDecoded
            guard !unescaped.isEmpty, unescaped != ".", unescaped != "..",
                  seen.insert(unescaped).inserted else { continue }
            result.append(unescaped)
        }
        return result
    }

    static func libretroBoxArtURLs(system: GameSystem, filename: String) -> [URL] {
        let encodedSystem = urlEncodedPathComponent(system.libretroDirectory)
        let encodedFile = urlEncodedPathComponent(filename)
        return [
            URL(string: "https://thumbnails.libretro.com/\(encodedSystem)/Named_Boxarts/\(encodedFile)"),
            URL(string: "https://raw.githubusercontent.com/libretro-thumbnails/\(system.libretroRepoName)/master/Named_Boxarts/\(encodedFile)")
        ].compactMap { $0 }
    }

    static func parse(_ raw: String) -> ParsedTitle {
        var working = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        working = working.replacingOccurrences(
            of: "(?i)\\.(png|jpe?g|webp|3ds|3dsx|cia|cxi|cci|app|nds|srl|gba|gbc?|nes|unif|unf|sgb)$",
            with: "", options: .regularExpression)
        // Remove square bracket dump tags like [!], [b1], [T+Eng].
        working = working.replacingOccurrences(of: "\\[[^\\]]*\\]", with: " ", options: .regularExpression)

        var regions: [Region] = []
        var isPrerelease = false
        var cleaned = ""
        var index = working.startIndex
        while index < working.endIndex {
            let ch = working[index]
            if ch == "(", let close = working[working.index(after: index)...].firstIndex(of: ")") {
                let inside = String(working[working.index(after: index)..<close])
                let parts = inside
                    .lowercased()
                    .components(separatedBy: CharacterSet(charactersIn: ",;/ "))
                    .filter { !$0.isEmpty }
                var foundRegion = false
                var foundNoise = false
                for part in parts {
                    if let region = regionMap[part] {
                        if !regions.contains(region) { regions.append(region) }
                        foundRegion = true
                    }
                    if prereleaseMarkers.contains(part) {
                        isPrerelease = true
                        foundNoise = true
                    }
                    if noiseParentheticalMarkers.contains(part) || part.hasPrefix("rev") || part.hasPrefix("v1.") || part.hasPrefix("v2.") || part.hasPrefix("v0.") {
                        foundNoise = true
                    }
                }
                if !foundRegion && !foundNoise {
                    cleaned.append(" ")
                    cleaned.append(inside)
                    cleaned.append(" ")
                }
                index = working.index(after: close)
            } else {
                cleaned.append(ch)
                index = working.index(after: index)
            }
        }

        cleaned = cleaned.replacingOccurrences(
            of: "(?i)\\b(decrypted|encrypted|trimmed)\\b",
            with: " ", options: .regularExpression)
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        // Reorder No-Intro trailing articles ("Legend of Zelda, The - ..." -> "The Legend of Zelda - ...").
        cleaned = cleaned.replacingOccurrences(
            of: "^(.+?),\\s+(The|A|An)(?=\\s*[-:]|$)",
            with: "$2 $1", options: [.regularExpression, .caseInsensitive])
        cleaned = sanitizeNoIntroCharacters(cleaned)
        cleaned = cleaned.folding(options: [.diacriticInsensitive, .caseInsensitive],
                                  locale: Locale(identifier: "en_US_POSIX"))
        cleaned = cleaned.replacingOccurrences(of: "™", with: " ")
            .replacingOccurrences(of: "®", with: " ")
            .replacingOccurrences(of: "©", with: " ")
            .replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "’", with: "")

        let tokens = cleaned.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        return ParsedTitle(tokens: tokens, regions: regions, isPrerelease: isPrerelease)
    }

    static func bestMatch(queries: [String], in indexFilenames: [String]) -> String? {
        let parsedQueries = queries
            .map { parse($0) }
            .filter { !$0.tokens.isEmpty }
        guard !parsedQueries.isEmpty else { return nil }
        let preferredRegions = parsedQueries.flatMap(\.regions)
        let allowPrerelease = parsedQueries.contains(where: \.isPrerelease)

        var bestName: String?
        var bestScore = Int.min

        for filename in indexFilenames where filename.lowercased().hasSuffix(".png") {
            let candidate = parse(filename)
            guard !candidate.tokens.isEmpty else { continue }
            var titleScore: Int?

            for query in parsedQueries {
                if candidate.tokens == query.tokens {
                    titleScore = max(titleScore ?? Int.min, 10_000)
                    continue
                }
                // Safe contiguous subset fallback (e.g. "Ocarina of Time 3D" in "The Legend of Zelda - Ocarina of Time 3D")
                // strictly rejecting any unmatched sequel/edition/number token on either side.
                if query.tokens.count >= 2 && query.tokens.count < candidate.tokens.count {
                    var matchedContiguous = false
                    for start in 0...(candidate.tokens.count - query.tokens.count) {
                        if Array(candidate.tokens[start..<(start + query.tokens.count)]) == query.tokens {
                            matchedContiguous = true
                            break
                        }
                    }
                    if matchedContiguous {
                        let querySet = Set(query.tokens)
                        let unmatched = candidate.tokens.filter { !querySet.contains($0) }
                        let hasGuard = unmatched.contains { token in
                            sequelGuardTokens.contains(token) || Int(token) != nil
                        }
                        if !hasGuard && unmatched.count <= 4 &&
                            Double(query.tokens.count) / Double(candidate.tokens.count) >= 0.45 {
                            let coverage = Int((Double(query.tokens.count) / Double(candidate.tokens.count)) * 1000)
                            titleScore = max(titleScore ?? Int.min, 5_000 + coverage)
                        }
                    }
                }
            }

            guard var score = titleScore else { continue }
            if !preferredRegions.isEmpty {
                if let matchIndex = candidate.regions.compactMap({ preferredRegions.firstIndex(of: $0) }).min() {
                    score += 500 - matchIndex * 40
                } else {
                    score += candidate.regions.map(\.defaultPriority).max() ?? 0
                }
            } else {
                score += candidate.regions.map(\.defaultPriority).max() ?? 0
            }
            if candidate.isPrerelease && !allowPrerelease {
                score -= 2_000
            }
            score -= candidate.regions.count * 4
            score -= min(100, filename.count / 3)

            if score > bestScore {
                bestScore = score
                bestName = filename
            }
        }
        return bestName
    }
}
