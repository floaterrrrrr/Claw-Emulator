// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import SwiftUI

@MainActor
final class RetroAchievementsManager: ObservableObject {
    static let shared = RetroAchievementsManager()

    private static let enabledKey = "retroAchievements.enabled"
    private static let hardcoreKey = "retroAchievements.hardcore"
    private static let notificationsKey = "retroAchievements.unlockNotifications"
    private static let richPresenceKey = "retroAchievements.richPresence"
    private static let recentGamesKeyPrefix = "retroAchievements.recentGames."

    @Published var isEnabled: Bool {
        didSet {
            defaults.set(isEnabled, forKey: Self.enabledKey)
            syncNativePreferences()
            if !isEnabled {
                detachGame()
            }
        }
    }

    @Published var hardcoreMode: Bool {
        didSet {
            defaults.set(hardcoreMode, forKey: Self.hardcoreKey)
            syncNativePreferences()
        }
    }

    @Published var unlockNotificationsEnabled: Bool {
        didSet {
            defaults.set(unlockNotificationsEnabled, forKey: Self.notificationsKey)
        }
    }

    @Published var richPresenceEnabled: Bool {
        didSet {
            defaults.set(richPresenceEnabled, forKey: Self.richPresenceKey)
            syncNativePreferences()
        }
    }

    @Published private(set) var sessionState: RetroAchievementsSessionState = .signedOut
    @Published private(set) var statusMessage: String?
    @Published private(set) var activeSummary: AchievementSummary?
    @Published private(set) var activeAchievements: [GameAchievement] = []
    @Published private(set) var activeToast: AchievementUnlockBanner?
    @Published private(set) var gameStatusNote: String?
    @Published private(set) var recentGames: [RetroAchievementsRecentGame] = []
    @Published private(set) var recentUnlockedCount: UInt32 = 0
    @Published private(set) var hardcorePoints: UInt32 = 0
    @Published private(set) var softcorePoints: UInt32 = 0
    @Published private(set) var rank: UInt32? = nil
    @Published private(set) var isRefreshing = false

    private let credentials: RetroAchievementsCredentialStore
    private let defaults: UserDefaults
    private var activeConsoleShortTitle: String = ""
    private var activeLoadTask: Task<Void, Never>?
    private var toastDismissTask: Task<Void, Never>?
    private var toastQueue: [AchievementUnlockBanner] = []
    private var sessionEpoch: UInt64 = 0
    private var achievementListRequest: UInt64 = 0
    private var initialized = false

    init(
        credentials: RetroAchievementsCredentialStore = RetroAchievementsKeychain.shared,
        defaults: UserDefaults = .standard
    ) {
        self.credentials = credentials
        self.defaults = defaults
        if defaults.object(forKey: Self.enabledKey) != nil {
            self.isEnabled = defaults.bool(forKey: Self.enabledKey)
        } else {
            self.isEnabled = RetroAchievementsPreferenceDefaults.enabled
        }
        self.hardcoreMode = defaults.bool(forKey: Self.hardcoreKey)
        if defaults.object(forKey: Self.notificationsKey) != nil {
            self.unlockNotificationsEnabled = defaults.bool(forKey: Self.notificationsKey)
        } else {
            self.unlockNotificationsEnabled = RetroAchievementsPreferenceDefaults.unlockNotifications
        }
        if defaults.object(forKey: Self.richPresenceKey) != nil {
            self.richPresenceEnabled = defaults.bool(forKey: Self.richPresenceKey)
        } else {
            self.richPresenceEnabled = RetroAchievementsPreferenceDefaults.richPresence
        }
    }

    var effectiveHardcoreMode: Bool {
        isEnabled && hardcoreMode
    }

    // While a game is running its boot-time rules win over a newly enabled
    // preference; turning Hardcore off still applies at once.
    private var runningSession: RetroAchievementsSessionPolicy?

    var activeHardcoreMode: Bool {
        effectiveHardcoreMode && (runningSession?.hardcoreActive ?? true)
    }

    var effectiveModeLabel: String {
        activeHardcoreMode ? "Hardcore" : "Softcore"
    }

    func sessionPolicy(for system: GameSystem) -> RetroAchievementsSessionPolicy {
        RetroAchievementsSessionPolicy(system: system, enabled: isEnabled, hardcore: hardcoreMode)
    }

    func beginSession(_ policy: RetroAchievementsSessionPolicy) {
        runningSession = policy
        syncNativePreferences()
    }

    func endSession() {
        runningSession = nil
        syncNativePreferences()
    }

    var dashboardMetrics: RetroAchievementsDashboardMetrics {
        RetroAchievementsDashboardMetrics(
            isEnabled: isEnabled,
            hardcoreMode: hardcoreMode,
            recentUnlockedCount: recentUnlockedCount,
            hardcorePoints: hardcorePoints,
            softcorePoints: softcorePoints,
            rank: rank
        )
    }

    var rankDisplay: String {
        dashboardMetrics.rankDisplay
    }

    func ensureInitialized() {
        guard !initialized else { return }
        initialized = true
        ClawRAInitialize()
        syncNativePreferences()
        ClawRASetUnlockCallback { achID, titlePtr, descPtr, points, rarity, badgePtr, unlockedCount, totalCount, unlockedPts, totalPts in
            let title = titlePtr.map { String(cString: $0) } ?? "Achievement"
            let desc = descPtr.map { String(cString: $0) } ?? ""
            let badgeString = badgePtr.map { String(cString: $0) } ?? ""
            let badgeURL = badgeString.isEmpty ? nil : URL(string: badgeString)
            MainActor.assumeIsolated {
                RetroAchievementsManager.shared.handleUnlock(
                    banner: AchievementUnlockBanner(
                        id: achID,
                        title: title,
                        description: desc,
                        points: points,
                        rarity: rarity,
                        badgeURL: badgeURL
                    ),
                    unlockedCount: unlockedCount,
                    totalCount: totalCount,
                    unlockedPoints: unlockedPts,
                    totalPoints: totalPts
                )
            }
        }
    }

    func restoreSessionIfAvailable() {
        ensureInitialized()
        guard case .signedOut = sessionState,
              let saved = credentials.load() else {
            return
        }
        sessionState = .signingIn
        statusMessage = nil
        loginWithSavedToken(saved, clearOnFailure: false)
    }

    func refreshAccount() {
        Task { await refreshAccountAsync() }
    }

    func refreshAccountAsync() async {
        ensureInitialized()
        guard sessionState.isSignedIn, !isRefreshing,
              let saved = credentials.load() else {
            return
        }
        isRefreshing = true
        await withCheckedContinuation { continuation in
            let box = CallbackBox { [weak self] ok, displayName, username, token, hcScore, scScore, _ in
                guard let self else {
                    continuation.resume()
                    return
                }
                self.isRefreshing = false
                if ok {
                    let effectiveUser = username.isEmpty ? saved.username : username
                    if !token.isEmpty {
                        _ = self.credentials.save(username: effectiveUser, token: token)
                    }
                    self.applySignedInSession(
                        username: effectiveUser,
                        displayName: displayName.isEmpty ? effectiveUser : displayName,
                        hardcoreScore: hcScore,
                        softcoreScore: scScore
                    )
                }
                continuation.resume()
            }
            let pointer = Unmanaged.passRetained(box).toOpaque()
            saved.username.withCString { userCStr in
                saved.token.withCString { tokenCStr in
                    ClawRALoginWithToken(userCStr, tokenCStr, raLoginTrampoline, pointer)
                }
            }
        }
    }

    func signIn(username: String, password: String) {
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !user.isEmpty, !password.isEmpty else {
            statusMessage = "Enter both your RetroAchievements username and password."
            return
        }
        ensureInitialized()
        sessionState = .signingIn
        statusMessage = nil
        let box = CallbackBox { [weak self] ok, displayName, actualUser, token, hcScore, scScore, error in
            guard let self else { return }
            if ok {
                let storedUser = actualUser.isEmpty ? user : actualUser
                if !token.isEmpty {
                    _ = self.credentials.save(username: storedUser, token: token)
                }
                self.applySignedInSession(
                    username: storedUser,
                    displayName: displayName.isEmpty ? storedUser : displayName,
                    hardcoreScore: hcScore,
                    softcoreScore: scScore
                )
            } else {
                self.sessionState = .signedOut
                self.statusMessage = error ?? "Sign-in failed."
            }
        }
        let pointer = Unmanaged.passRetained(box).toOpaque()
        user.withCString { userCStr in
            password.withCString { passCStr in
                ClawRALoginWithPassword(userCStr, passCStr, raLoginTrampoline, pointer)
            }
        }
    }

    func signOut() {
        detachGame()
        ensureInitialized()
        ClawRALogout()
        credentials.clear()
        sessionState = .signedOut
        statusMessage = nil
        hardcorePoints = 0
        softcorePoints = 0
        rank = nil
        recentGames = []
        recentUnlockedCount = 0
        isRefreshing = false
    }

    func attachGame(
        system: GameSystem,
        romURL: URL,
        isMemoryReady: @escaping @Sendable () -> Bool = { ClawRetroMemoryReady() }
    ) {
        detachGame()
        guard RetroAchievementsConsole.isSupported(system),
              let consoleID = RetroAchievementsConsole.consoleID(for: system),
              sessionState.isSignedIn else {
            return
        }
        guard isEnabled else {
            gameStatusNote = "RetroAchievements is turned off in Settings."
            return
        }
        ensureInitialized()
        syncNativePreferences()
        sessionEpoch &+= 1
        let epoch = sessionEpoch
        let modeLabel = effectiveModeLabel
        let consoleShort = system.shortTitle
        activeConsoleShortTitle = consoleShort
        gameStatusNote = "Identifying game for RetroAchievements…"
        activeLoadTask = Task { @MainActor [weak self] in
            let maxAttempts = 400 // up to 10 seconds
            var ready = isMemoryReady()
            var attempts = 0
            while !ready && attempts < maxAttempts && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(25))
                ready = isMemoryReady()
                attempts += 1
            }
            guard let self, !Task.isCancelled, self.sessionEpoch == epoch else { return }
            guard ready else {
                self.gameStatusNote = "Core memory unavailable for RetroAchievements."
                return
            }
            let box = GameCallbackBox { [weak self] ok, gameID, title, unlocked, total, unlockedPts, totalPts, error in
                guard let self, self.sessionEpoch == epoch else { return }
                // No real achievements means an unsupported or empty set: keep
                // it out of the dashboard and Recent Achievements.
                if ok && gameID > 0 && total > 0 && !RetroAchievementsNotice.isNoticeTitle(title) {
                    self.activeSummary = AchievementSummary(
                        gameID: gameID,
                        gameTitle: title,
                        unlockedCount: unlocked,
                        totalCount: total,
                        unlockedPoints: unlockedPts,
                        totalPoints: totalPts
                    )
                    self.refreshAchievements()
                    let unlockedItems = self.fetchLoadedUnlockedAchievements()
                    self.recordRecentGame(
                        gameID: gameID,
                        gameTitle: title,
                        consoleShortTitle: consoleShort,
                        unlockedCount: unlocked,
                        totalCount: total,
                        unlockedPoints: unlockedPts,
                        lastPlayed: Date(),
                        achievements: unlockedItems
                    )
                    self.gameStatusNote = "\(unlocked) of \(total) achievements unlocked (\(modeLabel))"
                } else {
                    self.activeSummary = nil
                    self.gameStatusNote = ok
                        ? "No achievements registered for this ROM."
                        : (error ?? "Unrecognized ROM (no achievements).")
                }
            }
            let pointer = Unmanaged.passRetained(box).toOpaque()
            romURL.path.withCString { romPathCStr in
                ClawRALoadGame(consoleID, romPathCStr, raGameLoadTrampoline, pointer)
            }
        }
    }

    func detachGame() {
        sessionEpoch &+= 1
        activeLoadTask?.cancel()
        activeLoadTask = nil
        toastDismissTask?.cancel()
        toastDismissTask = nil
        toastQueue.removeAll()
        activeToast = nil
        activeSummary = nil
        activeAchievements = []
        activeConsoleShortTitle = ""
        gameStatusNote = nil
        if initialized {
            ClawRAUnloadGame()
        }
    }

    // Reads the running game's list in the background, so opening the pause
    // menu never waits for it. Only the newest request may publish.
    func refreshAchievements() {
        guard activeSummary != nil else { return }
        let epoch = sessionEpoch
        achievementListRequest &+= 1
        let request = achievementListRequest
        Task { @MainActor [weak self] in
            let list = await Task.detached(priority: .userInitiated) { loadedGameAchievements() }.value
            guard let self, let list, self.sessionEpoch == epoch,
                  self.achievementListRequest == request, self.activeAchievements != list else { return }
            self.activeAchievements = list
        }
    }

    private func loginWithSavedToken(_ saved: (username: String, token: String), clearOnFailure: Bool) {
        let box = CallbackBox { [weak self] ok, displayName, username, token, hcScore, scScore, error in
            guard let self else { return }
            if ok {
                let effectiveUser = username.isEmpty ? saved.username : username
                if !token.isEmpty {
                    _ = self.credentials.save(username: effectiveUser, token: token)
                }
                self.applySignedInSession(
                    username: effectiveUser,
                    displayName: displayName.isEmpty ? effectiveUser : displayName,
                    hardcoreScore: hcScore,
                    softcoreScore: scScore
                )
            } else {
                if clearOnFailure { self.credentials.clear() }
                self.sessionState = .signedOut
                self.statusMessage = error ?? "Session expired. Please sign in again."
            }
        }
        let pointer = Unmanaged.passRetained(box).toOpaque()
        saved.username.withCString { userCStr in
            saved.token.withCString { tokenCStr in
                ClawRALoginWithToken(userCStr, tokenCStr, raLoginTrampoline, pointer)
            }
        }
    }

    private func syncNativePreferences() {
        guard initialized else { return }
        ClawRASetHardcoreEnabled(activeHardcoreMode)
        ClawRASetRichPresenceEnabled(isEnabled && richPresenceEnabled)
    }

    private func applySignedInSession(
        username: String,
        displayName: String,
        hardcoreScore: UInt32,
        softcoreScore: UInt32
    ) {
        hardcorePoints = hardcoreScore
        softcorePoints = softcoreScore
        rank = nil
        loadRecentGames(for: username)
        sessionState = .signedIn(
            username: username,
            displayName: displayName,
            hardcorePoints: hardcoreScore,
            softcorePoints: softcoreScore,
            rank: rank
        )
        statusMessage = nil
    }

    private func loadRecentGames(for username: String) {
        let key = Self.recentGamesKeyPrefix + username.lowercased()
        if let data = defaults.data(forKey: key),
           let decoded = try? JSONDecoder().decode([RetroAchievementsRecentGame].self, from: data) {
            let cleaned = RetroAchievementsRecentTracker.pruningNotices(decoded)
            recentGames = Array(cleaned.prefix(RetroAchievementsRecentTracker.maxRecentGames))
            if cleaned != decoded, let encoded = try? JSONEncoder().encode(recentGames) {
                defaults.set(encoded, forKey: key)
            }
        } else {
            recentGames = []
        }
        recentUnlockedCount = RetroAchievementsRecentTracker.totalUnlocked(in: recentGames)
    }

    private func recordRecentGame(
        gameID: UInt32,
        gameTitle: String,
        consoleShortTitle: String,
        unlockedCount: UInt32,
        totalCount: UInt32,
        unlockedPoints: UInt32,
        lastPlayed: Date?,
        achievements: [RetroAchievementsUnlockedRecord]
    ) {
        recentGames = RetroAchievementsRecentTracker.record(
            gameID: gameID,
            gameTitle: gameTitle,
            consoleShortTitle: consoleShortTitle,
            unlockedCount: unlockedCount,
            totalCount: totalCount,
            unlockedPoints: unlockedPoints,
            lastPlayed: lastPlayed,
            achievements: achievements,
            existing: recentGames
        )
        recentUnlockedCount = RetroAchievementsRecentTracker.totalUnlocked(in: recentGames)
        if let user = sessionState.username,
           let encoded = try? JSONEncoder().encode(recentGames) {
            defaults.set(encoded, forKey: Self.recentGamesKeyPrefix + user.lowercased())
        }
    }

    private func fetchLoadedUnlockedAchievements() -> [RetroAchievementsUnlockedRecord] {
        let collector = UnlockedCollector()
        let ptr = Unmanaged.passUnretained(collector).toOpaque()
        ClawRAEnumerateUnlockedAchievements(raUnlockedEnumTrampoline, ptr)
        return collector.records
    }

    private func handleUnlock(
        banner: AchievementUnlockBanner,
        unlockedCount: UInt32,
        totalCount: UInt32,
        unlockedPoints: UInt32,
        totalPoints: UInt32
    ) {
        guard !RetroAchievementsNotice.isNotice(id: banner.id, title: banner.title) else { return }
        let newRecord = RetroAchievementsUnlockedRecord(
            id: banner.id,
            title: banner.title,
            description: banner.description,
            points: banner.points,
            badgeURLString: banner.badgeURL?.absoluteString,
            isHardcore: activeHardcoreMode,
            unlockedAt: Date()
        )
        if let current = activeSummary {
            activeSummary = AchievementSummary(
                gameID: current.gameID,
                gameTitle: current.gameTitle,
                unlockedCount: unlockedCount,
                totalCount: totalCount,
                unlockedPoints: unlockedPoints,
                totalPoints: totalPoints
            )
            let existingAchievements = recentGames.first(where: { $0.gameID == current.gameID })?.achievements ?? []
            let merged = RetroAchievementsRecentTracker.mergeAchievement(newRecord, into: existingAchievements)
            recordRecentGame(
                gameID: current.gameID,
                gameTitle: current.gameTitle,
                consoleShortTitle: activeConsoleShortTitle,
                unlockedCount: unlockedCount,
                totalCount: totalCount,
                unlockedPoints: unlockedPoints,
                lastPlayed: Date(),
                achievements: merged
            )
            gameStatusNote = "\(unlockedCount) of \(totalCount) achievements unlocked (\(effectiveModeLabel))"
            refreshAchievements()
        }
        if activeHardcoreMode {
            hardcorePoints &+= banner.points
        } else {
            softcorePoints &+= banner.points
        }
        if let user = sessionState.username, let displayName = sessionState.displayName {
            sessionState = .signedIn(
                username: user,
                displayName: displayName,
                hardcorePoints: hardcorePoints,
                softcorePoints: softcorePoints,
                rank: rank
            )
        }
        if unlockNotificationsEnabled {
            toastQueue.append(banner)
            presentNextToastIfNeeded()
        }
    }

    private func presentNextToastIfNeeded() {
        guard activeToast == nil, !toastQueue.isEmpty else { return }
        let next = toastQueue.removeFirst()
        withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
            activeToast = next
        }
        toastDismissTask?.cancel()
        toastDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3.6))
            guard let self, !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                self.activeToast = nil
            }
            try? await Task.sleep(for: .milliseconds(280))
            guard !Task.isCancelled else { return }
            self.presentNextToastIfNeeded()
        }
    }
}

private final class UnlockedCollector {
    var records: [RetroAchievementsUnlockedRecord] = []
}

private final class GameAchievementCollector {
    var achievements: [GameAchievement] = []
}

// Nil when no game is loaded.
private func loadedGameAchievements() -> [GameAchievement]? {
    let collector = GameAchievementCollector()
    let context = Unmanaged.passUnretained(collector).toOpaque()
    let loaded = withExtendedLifetime(collector) {
        ClawRAEnumerateAchievements(raAchievementTrampoline, context)
    }
    return loaded ? collector.achievements : nil
}

private func raAchievementTrampoline(
    _ achievement: UnsafePointer<ClawRAAchievement>?,
    _ context: UnsafeMutableRawPointer?
) {
    guard let item = achievement?.pointee, let context else { return }
    let collector = Unmanaged<GameAchievementCollector>.fromOpaque(context).takeUnretainedValue()
    let badge = item.badgeURL.map { String(cString: $0) } ?? ""
    collector.achievements.append(
        GameAchievement(
            id: item.achievementID,
            title: item.title.map { String(cString: $0) } ?? "Achievement",
            description: item.description.map { String(cString: $0) } ?? "",
            points: item.points,
            badgeURL: badge.isEmpty ? nil : URL(string: badge),
            unlockState: AchievementUnlockState(rawValue: UInt32(item.unlockState.rawValue)) ?? .locked,
            isUnlocked: item.earned,
            unlockedAt: item.unlockTime > 0 ? Date(timeIntervalSince1970: TimeInterval(item.unlockTime)) : nil,
            measuredProgress: item.measuredProgress.map { String(cString: $0) } ?? "",
            measuredPercent: item.measuredPercent,
            category: item.category,
            bucket: item.bucket
        )
    )
}

// Boxes cross the C boundary. Their only state is an immutable main-actor
// closure, so the trampolines can hand them over from any thread.
private final class CallbackBox: Sendable {
    typealias Handler = @MainActor @Sendable (Bool, String, String, String, UInt32, UInt32, String?) -> Void
    let handler: Handler
    init(_ handler: @escaping Handler) {
        self.handler = handler
    }
}

private final class GameCallbackBox: Sendable {
    typealias Handler = @MainActor @Sendable (Bool, UInt32, String, UInt32, UInt32, UInt32, UInt32, String?) -> Void
    let handler: Handler
    init(_ handler: @escaping Handler) {
        self.handler = handler
    }
}

private func raUnlockedEnumTrampoline(
    _ achievementID: UInt32,
    _ title: UnsafePointer<CChar>?,
    _ description: UnsafePointer<CChar>?,
    _ points: UInt32,
    _ badgeURL: UnsafePointer<CChar>?,
    _ hardcore: Bool,
    _ unlockTime: Int64,
    _ context: UnsafeMutableRawPointer?
) {
    guard let context else { return }
    let collector = Unmanaged<UnlockedCollector>.fromOpaque(context).takeUnretainedValue()
    let titleStr = title.map { String(cString: $0) } ?? "Achievement"
    let descStr = description.map { String(cString: $0) } ?? ""
    let badgeStr = badgeURL.map { String(cString: $0) }
    let date: Date? = unlockTime > 0 ? Date(timeIntervalSince1970: TimeInterval(unlockTime)) : nil
    collector.records.append(
        RetroAchievementsUnlockedRecord(
            id: achievementID,
            title: titleStr,
            description: descStr,
            points: points,
            badgeURLString: (badgeStr?.isEmpty == false) ? badgeStr : nil,
            isHardcore: hardcore,
            unlockedAt: date
        )
    )
}

private func raLoginTrampoline(
    _ succeeded: Bool,
    _ displayName: UnsafePointer<CChar>?,
    _ username: UnsafePointer<CChar>?,
    _ token: UnsafePointer<CChar>?,
    _ hardcorePoints: UInt32,
    _ softcorePoints: UInt32,
    _ errorMessage: UnsafePointer<CChar>?,
    _ context: UnsafeMutableRawPointer?
) {
    guard let context else { return }
    let box = Unmanaged<CallbackBox>.fromOpaque(context).takeRetainedValue()
    let dName = displayName.map { String(cString: $0) } ?? ""
    let uName = username.map { String(cString: $0) } ?? ""
    let tok = token.map { String(cString: $0) } ?? ""
    let err = errorMessage.map { String(cString: $0) }
    Task { @MainActor in
        box.handler(succeeded, dName, uName, tok, hardcorePoints, softcorePoints, err)
    }
}

private func raGameLoadTrampoline(
    _ succeeded: Bool,
    _ gameID: UInt32,
    _ title: UnsafePointer<CChar>?,
    _ unlockedCount: UInt32,
    _ totalCount: UInt32,
    _ unlockedPoints: UInt32,
    _ totalPoints: UInt32,
    _ errorMessage: UnsafePointer<CChar>?,
    _ context: UnsafeMutableRawPointer?
) {
    guard let context else { return }
    let box = Unmanaged<GameCallbackBox>.fromOpaque(context).takeRetainedValue()
    let gameTitle = title.map { String(cString: $0) } ?? ""
    let err = errorMessage.map { String(cString: $0) }
    Task { @MainActor in
        box.handler(succeeded, gameID, gameTitle, unlockedCount, totalCount, unlockedPoints, totalPoints, err)
    }
}
