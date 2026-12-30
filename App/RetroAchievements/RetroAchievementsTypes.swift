// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

enum RetroAchievementsConsole {
    // Canonical rcheevos RC_CONSOLE_* identifiers:
    // DS = 18, GBA = 5, GBC = 6, GB = 4, NES = 7; 3DS unsupported/disabled.
    static func consoleID(for system: GameSystem) -> UInt32? {
        switch system {
        case .threeDS: return nil
        case .ds: return 18
        case .gba: return 5
        case .gbc: return 6
        case .gb: return 4
        case .nes: return 7
        }
    }

    static func isSupported(_ system: GameSystem) -> Bool {
        consoleID(for: system) != nil
    }
}

// Hardcore rules for one game session, decided when the game boots. Changing the
// preference afterwards cannot alter a running session: turning Hardcore on
// takes effect after a restart, and a Hardcore session never regains loading.
struct RetroAchievementsSessionPolicy: Equatable, Sendable {
    static let blockedStatus = "Disabled in Hardcore Mode"
    let hardcoreActive: Bool

    init(system: GameSystem, enabled: Bool, hardcore: Bool) {
        hardcoreActive = RetroAchievementsConsole.isSupported(system) && enabled && hardcore
    }

    var allowsStateLoading: Bool { !hardcoreActive }

    // The slot a launch may restore. Hardcore always boots from battery/SRAM.
    func launchSlot(_ requested: Int?) -> Int? { allowsStateLoading ? requested : nil }
}

enum RetroAchievementsUnlockFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case hardcore
    case softcore

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "All"
        case .hardcore: return "Hardcore"
        case .softcore: return "Softcore"
        }
    }
}

enum RetroAchievementsPreferenceDefaults {
    static let enabled = true
    static let hardcoreMode = false
    static let unlockNotifications = true
    static let richPresence = true
}

struct AchievementUnlockBanner: Identifiable, Equatable, Sendable {
    let id: UInt32
    let title: String
    let description: String
    let points: UInt32
    let rarity: Float
    let badgeURL: URL?
}

struct AchievementSummary: Equatable, Sendable {
    let gameID: UInt32
    let gameTitle: String
    let unlockedCount: UInt32
    let totalCount: UInt32
    let unlockedPoints: UInt32
    let totalPoints: UInt32
}

enum AchievementUnlockState: UInt32, Sendable {
    case locked = 0
    case softcore = 1
    case hardcore = 2
}

// One achievement of the running game, as shown in the pause menu.
struct GameAchievement: Identifiable, Equatable, Sendable {
    let id: UInt32
    let title: String
    let description: String
    let points: UInt32
    let badgeURL: URL?
    let unlockState: AchievementUnlockState
    // Unlocked in the mode being played: a Softcore unlock is still locked in
    // a Hardcore session, which is also how the summary counts it.
    let isUnlocked: Bool
    let unlockedAt: Date?
    var measuredProgress = ""
    var measuredPercent: Float = 0
    var category: UInt8 = 1
    var bucket: UInt8 = 0

    // 0...1 while a locked achievement reports progress, otherwise nil.
    var progressFraction: Double? {
        guard !isUnlocked, !measuredProgress.isEmpty, measuredPercent.isFinite else { return nil }
        return min(1, max(0, Double(measuredPercent) / 100))
    }
}

enum GameAchievementFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case locked
    case unlocked

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "All"
        case .locked: return "Locked"
        case .unlocked: return "Unlocked"
        }
    }
}

struct GameAchievementSection: Identifiable, Equatable, Sendable {
    let filter: GameAchievementFilter
    let achievements: [GameAchievement]
    var id: String { filter.id }

    // Locked ones come first, closest to completion on top and the rest in the
    // set's own order; unlocked ones follow, newest first.
    static func sections(
        of achievements: [GameAchievement], filter: GameAchievementFilter = .all
    ) -> [GameAchievementSection] {
        let listed = achievements.enumerated().filter {
            !RetroAchievementsNotice.isNotice(id: $0.element.id, title: $0.element.title)
        }
        let locked = listed.filter { !$0.element.isUnlocked }.sorted {
            let left = $0.element.progressFraction ?? 0, right = $1.element.progressFraction ?? 0
            return left != right ? left > right : $0.offset < $1.offset
        }
        let unlocked = listed.filter(\.element.isUnlocked).sorted {
            let left = $0.element.unlockedAt ?? .distantPast, right = $1.element.unlockedAt ?? .distantPast
            return left != right ? left > right : $0.offset < $1.offset
        }
        return [
            GameAchievementSection(filter: .locked, achievements: locked.map(\.element)),
            GameAchievementSection(filter: .unlocked, achievements: unlocked.map(\.element))
        ].filter { !$0.achievements.isEmpty && (filter == .all || filter == $0.filter) }
    }
}

// The server reports emulator and game-hash warnings as achievements. They are
// notices, so they are never counted, announced or kept in history.
enum RetroAchievementsNotice {
    static let firstPseudoID: UInt32 = 101_000_000
    private static let titles = ["Warning: Unknown Emulator", "Unsupported Game Version"]

    static func isNotice(id: UInt32, title: String) -> Bool {
        id >= firstPseudoID || isNoticeTitle(title)
    }

    static func isNoticeTitle(_ title: String) -> Bool {
        titles.contains { title.caseInsensitiveCompare($0) == .orderedSame }
    }
}

struct RetroAchievementsUnlockedRecord: Codable, Identifiable, Equatable, Sendable {
    let id: UInt32
    let title: String
    let description: String
    let points: UInt32
    let badgeURLString: String?
    let isHardcore: Bool
    let unlockedAt: Date?

    var badgeURL: URL? {
        guard let badgeURLString, !badgeURLString.isEmpty else { return nil }
        return URL(string: badgeURLString)
    }
}

struct RetroAchievementsRecentGame: Codable, Identifiable, Equatable, Sendable {
    var id: UInt32 { gameID }
    let gameID: UInt32
    let gameTitle: String
    let consoleShortTitle: String
    let unlockedCount: UInt32
    let totalCount: UInt32
    let unlockedPoints: UInt32
    let lastPlayed: Date?
    let achievements: [RetroAchievementsUnlockedRecord]

    init(
        gameID: UInt32,
        gameTitle: String = "",
        consoleShortTitle: String = "",
        unlockedCount: UInt32,
        totalCount: UInt32 = 0,
        unlockedPoints: UInt32 = 0,
        lastPlayed: Date? = nil,
        achievements: [RetroAchievementsUnlockedRecord] = []
    ) {
        self.gameID = gameID
        self.gameTitle = gameTitle
        self.consoleShortTitle = consoleShortTitle
        self.unlockedCount = unlockedCount
        self.totalCount = totalCount
        self.unlockedPoints = unlockedPoints
        self.lastPlayed = lastPlayed
        self.achievements = achievements
    }

    // Backward-compatible decoding for legacy records that only stored gameID and unlockedCount.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.gameID = try container.decode(UInt32.self, forKey: .gameID)
        self.gameTitle = try container.decodeIfPresent(String.self, forKey: .gameTitle) ?? ""
        self.consoleShortTitle = try container.decodeIfPresent(String.self, forKey: .consoleShortTitle) ?? ""
        self.unlockedCount = try container.decodeIfPresent(UInt32.self, forKey: .unlockedCount) ?? 0
        self.totalCount = try container.decodeIfPresent(UInt32.self, forKey: .totalCount) ?? 0
        self.unlockedPoints = try container.decodeIfPresent(UInt32.self, forKey: .unlockedPoints) ?? 0
        self.lastPlayed = try container.decodeIfPresent(Date.self, forKey: .lastPlayed)
        self.achievements = try container.decodeIfPresent([RetroAchievementsUnlockedRecord].self, forKey: .achievements) ?? []
    }

    var completionFraction: Double {
        guard totalCount > 0 else { return unlockedCount > 0 ? 1 : 0 }
        return min(1.0, Double(unlockedCount) / Double(totalCount))
    }

    var completionPercent: Int {
        Int((completionFraction * 100.0).rounded())
    }

    func filteredAchievements(by filter: RetroAchievementsUnlockFilter) -> [RetroAchievementsUnlockedRecord] {
        switch filter {
        case .all:
            return achievements
        case .hardcore:
            return achievements.filter(\.isHardcore)
        case .softcore:
            return achievements.filter { !$0.isHardcore }
        }
    }
}

enum RetroAchievementsRecentTracker {
    static let maxRecentGames = 10

    static func record(
        gameID: UInt32,
        unlockedCount: UInt32,
        existing: [RetroAchievementsRecentGame]
    ) -> [RetroAchievementsRecentGame] {
        let prior = existing.first(where: { $0.gameID == gameID })
        return record(
            gameID: gameID,
            gameTitle: prior?.gameTitle ?? "",
            consoleShortTitle: prior?.consoleShortTitle ?? "",
            unlockedCount: unlockedCount,
            totalCount: prior?.totalCount ?? 0,
            unlockedPoints: prior?.unlockedPoints ?? 0,
            lastPlayed: prior?.lastPlayed,
            achievements: prior?.achievements ?? [],
            existing: existing
        )
    }

    static func record(
        gameID: UInt32,
        gameTitle: String,
        consoleShortTitle: String,
        unlockedCount: UInt32,
        totalCount: UInt32,
        unlockedPoints: UInt32,
        lastPlayed: Date?,
        achievements: [RetroAchievementsUnlockedRecord],
        existing: [RetroAchievementsRecentGame]
    ) -> [RetroAchievementsRecentGame] {
        guard gameID > 0 else { return Array(existing.prefix(maxRecentGames)) }
        let prior = existing.first(where: { $0.gameID == gameID })
        let candidates = achievements.isEmpty ? (prior?.achievements ?? []) : achievements
        let mergedAchievements = candidates.filter {
            !RetroAchievementsNotice.isNotice(id: $0.id, title: $0.title)
        }
        // A game whose only entries are notices (an unsupported hash) gets no card.
        let onlyNotices = totalCount == 0 && mergedAchievements.isEmpty && !candidates.isEmpty
        if onlyNotices || RetroAchievementsNotice.isNoticeTitle(gameTitle) {
            return Array(existing.filter { $0.gameID != gameID }.prefix(maxRecentGames))
        }
        let sortedAchievements = mergedAchievements.sorted { lhs, rhs in
            let lDate = lhs.unlockedAt ?? .distantPast
            let rDate = rhs.unlockedAt ?? .distantPast
            if lDate != rDate { return lDate > rDate }
            return lhs.id > rhs.id
        }
        let effectiveUnlocked = max(unlockedCount, UInt32(sortedAchievements.count))
        let effectivePoints = max(
            unlockedPoints,
            sortedAchievements.reduce(UInt32(0)) { $0 &+ $1.points }
        )
        let entry = RetroAchievementsRecentGame(
            gameID: gameID,
            gameTitle: gameTitle.isEmpty ? (prior?.gameTitle ?? "") : gameTitle,
            consoleShortTitle: consoleShortTitle.isEmpty ? (prior?.consoleShortTitle ?? "") : consoleShortTitle,
            unlockedCount: effectiveUnlocked,
            totalCount: max(totalCount, prior?.totalCount ?? 0),
            unlockedPoints: effectivePoints,
            lastPlayed: lastPlayed ?? prior?.lastPlayed,
            achievements: sortedAchievements
        )
        var updated = existing.filter { $0.gameID != gameID }
        updated.insert(entry, at: 0)
        return Array(updated.prefix(maxRecentGames))
    }

    // Cleans history saved before notices were filtered.
    static func pruningNotices(_ games: [RetroAchievementsRecentGame]) -> [RetroAchievementsRecentGame] {
        games.compactMap { game in
            if RetroAchievementsNotice.isNoticeTitle(game.gameTitle) { return nil }
            let notices = game.achievements.filter {
                RetroAchievementsNotice.isNotice(id: $0.id, title: $0.title)
            }
            guard !notices.isEmpty else { return game }
            let kept = game.achievements.filter {
                !RetroAchievementsNotice.isNotice(id: $0.id, title: $0.title)
            }
            if kept.isEmpty && game.totalCount == 0 { return nil }
            let removed = UInt32(notices.count)
            let removedPoints = notices.reduce(UInt32(0)) { $0 &+ $1.points }
            var unlocked = max(UInt32(kept.count), game.unlockedCount - min(removed, game.unlockedCount))
            if game.totalCount > 0 { unlocked = min(unlocked, game.totalCount) }
            return RetroAchievementsRecentGame(
                gameID: game.gameID,
                gameTitle: game.gameTitle,
                consoleShortTitle: game.consoleShortTitle,
                unlockedCount: unlocked,
                totalCount: game.totalCount,
                unlockedPoints: game.unlockedPoints - min(removedPoints, game.unlockedPoints),
                lastPlayed: game.lastPlayed,
                achievements: kept
            )
        }
    }

    static func mergeAchievement(
        _ record: RetroAchievementsUnlockedRecord,
        into existing: [RetroAchievementsUnlockedRecord]
    ) -> [RetroAchievementsUnlockedRecord] {
        var filtered = existing.filter { $0.id != record.id }
        filtered.insert(record, at: 0)
        return filtered.sorted { lhs, rhs in
            let lDate = lhs.unlockedAt ?? .distantPast
            let rDate = rhs.unlockedAt ?? .distantPast
            if lDate != rDate { return lDate > rDate }
            return lhs.id > rhs.id
        }
    }

    static func totalUnlocked(in games: [RetroAchievementsRecentGame]) -> UInt32 {
        games.prefix(maxRecentGames).reduce(0) { partial, item in
            partial &+ item.unlockedCount
        }
    }

    static func totalPoints(in games: [RetroAchievementsRecentGame]) -> UInt32 {
        games.prefix(maxRecentGames).reduce(0) { partial, item in
            partial &+ item.unlockedPoints
        }
    }

    static func hardcoreUnlockCount(in games: [RetroAchievementsRecentGame]) -> UInt32 {
        games.prefix(maxRecentGames).reduce(0) { partial, game in
            partial &+ UInt32(game.achievements.filter(\.isHardcore).count)
        }
    }

    static func softcoreUnlockCount(in games: [RetroAchievementsRecentGame]) -> UInt32 {
        games.prefix(maxRecentGames).reduce(0) { partial, game in
            partial &+ UInt32(game.achievements.filter { !$0.isHardcore }.count)
        }
    }
}

struct RetroAchievementsDashboardMetrics: Equatable, Sendable {
    static let minimumRankedHardcorePoints: UInt32 = 250

    let isEnabled: Bool
    let hardcoreMode: Bool
    let recentUnlockedCount: UInt32
    let hardcorePoints: UInt32
    let softcorePoints: UInt32
    let rank: UInt32?

    var effectiveHardcoreMode: Bool {
        isEnabled && hardcoreMode
    }

    var modeLabel: String {
        effectiveHardcoreMode ? "Hardcore" : "Softcore"
    }

    var isRankQualified: Bool {
        hardcorePoints >= Self.minimumRankedHardcorePoints && (rank ?? 0) > 0
    }

    var rankProgress: Double {
        min(1.0, Double(hardcorePoints) / Double(Self.minimumRankedHardcorePoints))
    }

    var rankDisplay: String {
        if hardcorePoints >= Self.minimumRankedHardcorePoints, let rank, rank > 0 {
            return "#\(rank)"
        }
        return "Requires 250 points or more"
    }
}

enum RetroAchievementsSessionState: Equatable, Sendable {
    case signedOut
    case signingIn
    case signedIn(
        username: String,
        displayName: String,
        hardcorePoints: UInt32,
        softcorePoints: UInt32,
        rank: UInt32?
    )

    var isSignedIn: Bool {
        if case .signedIn = self { return true }
        return false
    }

    var username: String? {
        if case let .signedIn(user, _, _, _, _) = self { return user }
        return nil
    }

    var displayName: String? {
        if case let .signedIn(_, displayName, _, _, _) = self { return displayName }
        return nil
    }
}
