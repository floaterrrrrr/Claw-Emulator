// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

private func logStep(_ message: String) {
    print("RA test: \(message)")
    fflush(stdout)
}

private struct SourceContract {
    let path: String
    let text: String

    init(_ path: String) {
        self.path = path
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
            Self.fail("cannot read \(path)")
        }
        self.text = text
    }

    func require(_ substrings: String...) {
        for substring in substrings where !text.contains(substring) {
            Self.fail("\(path) is missing: \(substring)")
        }
    }

    func forbid(_ substrings: String...) {
        for substring in substrings where text.contains(substring) {
            Self.fail("\(path) must not contain: \(substring)")
        }
    }

    private static func fail(_ message: String) -> Never {
        fputs("RA source contract failed: \(message)\n", stderr)
        fflush(stderr)
        exit(1)
    }
}

enum DiskStore {
    static let gamesDirectory = URL(fileURLWithPath: "/tmp/Games")
    static let coverDirectory = URL(fileURLWithPath: "/tmp/Covers")
}

@main
struct RetroAchievementsTests {
    static func main() {
        logStep("console mapping")
        // Supported RA consoles vs disabled 3DS
        precondition(RetroAchievementsConsole.consoleID(for: .ds) == 18)
        precondition(RetroAchievementsConsole.consoleID(for: .gba) == 5)
        precondition(RetroAchievementsConsole.consoleID(for: .gbc) == 6)
        precondition(RetroAchievementsConsole.consoleID(for: .gb) == 4)
        precondition(RetroAchievementsConsole.consoleID(for: .nes) == 7)
        precondition(RetroAchievementsConsole.consoleID(for: .threeDS) == nil,
                     "3DS must disable RetroAchievements")
        precondition(!RetroAchievementsConsole.isSupported(.threeDS))
        for sys in [GameSystem.ds, .gba, .gbc, .gb, .nes] {
            precondition(RetroAchievementsConsole.isSupported(sys),
                         "Expected RA support for \(sys)")
        }

        logStep("hardcore session policy")
        for sys in [GameSystem.ds, .gba, .gbc, .gb, .nes] {
            let locked = RetroAchievementsSessionPolicy(system: sys, enabled: true, hardcore: true)
            precondition(locked.hardcoreActive && !locked.allowsStateLoading,
                         "Hardcore must block state loading on \(sys)")
            precondition(locked.launchSlot(3) == nil && locked.launchSlot(9) == nil,
                         "Hardcore must cold boot, ignoring launch and auto-resume slots")
            for (enabled, hardcore) in [(true, false), (false, true), (false, false)] {
                let open = RetroAchievementsSessionPolicy(system: sys, enabled: enabled, hardcore: hardcore)
                precondition(open.allowsStateLoading && open.launchSlot(3) == 3)
            }
        }
        let threeDS = RetroAchievementsSessionPolicy(system: .threeDS, enabled: true, hardcore: true)
        precondition(threeDS.allowsStateLoading && threeDS.launchSlot(2) == 2,
                     "3DS has no RetroAchievements, so Hardcore must not apply")
        precondition(RetroAchievementsSessionPolicy.blockedStatus == "Disabled in Hardcore Mode")

        logStep("preference defaults")
        // Preference defaults
        precondition(RetroAchievementsPreferenceDefaults.enabled)
        precondition(!RetroAchievementsPreferenceDefaults.hardcoreMode)
        precondition(RetroAchievementsPreferenceDefaults.unlockNotifications)
        precondition(RetroAchievementsPreferenceDefaults.richPresence)

        logStep("dashboard metrics & rank threshold")
        // Dashboard metrics, rank threshold (< 250 pts), progress, and global enable gating
        let unranked = RetroAchievementsDashboardMetrics(
            isEnabled: false,
            hardcoreMode: true,
            recentUnlockedCount: 0,
            hardcorePoints: 125,
            softcorePoints: 500,
            rank: 42
        )
        precondition(!unranked.effectiveHardcoreMode,
                     "Hardcore mode must stay inactive when Global RetroAchievements is off")
        precondition(unranked.modeLabel == "Softcore")
        precondition(!unranked.isRankQualified)
        precondition(abs(unranked.rankProgress - 0.5) < 0.001)
        precondition(unranked.rankDisplay == "Requires 250 points or more",
                     "Unexpected rank display under 250 points: \(unranked.rankDisplay)")

        let ranked = RetroAchievementsDashboardMetrics(
            isEnabled: true,
            hardcoreMode: true,
            recentUnlockedCount: 14,
            hardcorePoints: 250,
            softcorePoints: 120,
            rank: 128
        )
        precondition(ranked.effectiveHardcoreMode)
        precondition(ranked.modeLabel == "Hardcore")
        precondition(ranked.isRankQualified)
        precondition(abs(ranked.rankProgress - 1.0) < 0.001)
        precondition(ranked.rankDisplay == "#128",
                     "Unexpected rank display for qualified points: \(ranked.rankDisplay)")

        logStep("legacy recent-game JSON decoding")
        // Backward-compatible decoding of legacy recent-game JSON
        let legacyJSON = Data("[{\"gameID\":42,\"unlockedCount\":3}]".utf8)
        let decodedLegacy = try? JSONDecoder().decode([RetroAchievementsRecentGame].self, from: legacyJSON)
        precondition(decodedLegacy?.count == 1 && decodedLegacy?[0].gameID == 42 && decodedLegacy?[0].unlockedCount == 3,
                     "Legacy recent-game JSON must decode cleanly")
        precondition(decodedLegacy?[0].achievements.isEmpty == true && decodedLegacy?[0].totalCount == 0)

        logStep("10-game tracker, rich records & filtering")
        // Last 10 games tracking + rich achievement records + Hardcore/Softcore filtering
        precondition(RetroAchievementsRecentTracker.maxRecentGames == 10,
                     "Recent tracker cap must be 10 games")
        var recent: [RetroAchievementsRecentGame] = []
        for idx in UInt32(1)...UInt32(11) {
            recent = RetroAchievementsRecentTracker.record(
                gameID: idx,
                unlockedCount: idx * 2,
                existing: recent
            )
        }
        precondition(recent.count == 10, "Recent tracker must cap at 10 games")
        precondition(recent.first?.gameID == 11 && recent.last?.gameID == 2,
                     "Oldest game must evict cleanly")
        let expectedTenTotal = (UInt32(2)...UInt32(11)).reduce(0) { $0 + ($1 * 2) }
        precondition(RetroAchievementsRecentTracker.totalUnlocked(in: recent) == expectedTenTotal,
                     "Recent total should sum unlocks across last 10 games")

        let hcRecord = RetroAchievementsUnlockedRecord(
            id: 101,
            title: "First Badge",
            description: "Defeat the first gym leader.",
            points: 10,
            badgeURLString: "https://media.retroachievements.org/Badge/101.png",
            isHardcore: true,
            unlockedAt: Date(timeIntervalSince1970: 1_700_000_100)
        )
        let scRecord = RetroAchievementsUnlockedRecord(
            id: 102,
            title: "Starter Chosen",
            description: "Pick your first partner.",
            points: 5,
            badgeURLString: nil,
            isHardcore: false,
            unlockedAt: Date(timeIntervalSince1970: 1_700_000_050)
        )
        let merged = RetroAchievementsRecentTracker.mergeAchievement(hcRecord, into: [scRecord])
        let richList = RetroAchievementsRecentTracker.record(
            gameID: 2,
            gameTitle: "Emerald",
            consoleShortTitle: "GBA",
            unlockedCount: 2,
            totalCount: 50,
            unlockedPoints: 15,
            lastPlayed: Date(timeIntervalSince1970: 1_700_000_200),
            achievements: merged,
            existing: recent
        )
        precondition(richList.count == 10 && richList.first?.gameID == 2)
        precondition(richList.first?.completionPercent == 4)
        precondition(richList.first?.filteredAchievements(by: .all).count == 2)
        precondition(richList.first?.filteredAchievements(by: .hardcore).map(\.id) == [101])
        precondition(richList.first?.filteredAchievements(by: .softcore).map(\.id) == [102])
        precondition(RetroAchievementsRecentTracker.hardcoreUnlockCount(in: richList) == 1)
        precondition(RetroAchievementsRecentTracker.softcoreUnlockCount(in: richList) == 1)
        precondition(RetroAchievementsRecentTracker.totalPoints(in: richList) == 15)

        logStep("server notice filtering")
        func record(_ id: UInt32, _ title: String, points: UInt32 = 0) -> RetroAchievementsUnlockedRecord {
            RetroAchievementsUnlockedRecord(id: id, title: title, description: "", points: points,
                                            badgeURLString: nil, isHardcore: false, unlockedAt: nil)
        }
        let warning = record(101_000_001, "Warning: Unknown Emulator")
        let real = record(55, "Real Badge", points: 5)
        precondition(RetroAchievementsNotice.isNotice(id: 101_000_000, title: "Anything"))
        precondition(RetroAchievementsNotice.isNotice(id: 7, title: "Unsupported Game Version"))
        precondition(!RetroAchievementsNotice.isNotice(id: real.id, title: real.title))

        let filtered = RetroAchievementsRecentTracker.record(
            gameID: 9, gameTitle: "Game", consoleShortTitle: "GBA", unlockedCount: 1, totalCount: 4,
            unlockedPoints: 5, lastPlayed: nil, achievements: [warning, real], existing: [])
        precondition(filtered.first?.unlockedCount == 1 && filtered.first?.achievements == [real],
                     "Notices must not be counted or persisted")
        precondition(filtered.first?.completionPercent == 25, "Notices must not move the progress bar")

        let unsupported = RetroAchievementsRecentTracker.record(
            gameID: 10, gameTitle: "Game", consoleShortTitle: "GB", unlockedCount: 0, totalCount: 0,
            unlockedPoints: 0, lastPlayed: nil, achievements: [warning], existing: [])
        precondition(unsupported.isEmpty, "An unsupported hash must not create a game card")

        let cached = [
            RetroAchievementsRecentGame(gameID: 9, unlockedCount: 2, totalCount: 4, unlockedPoints: 5,
                                        achievements: [warning, real]),
            RetroAchievementsRecentGame(gameID: 10, unlockedCount: 1, achievements: [warning])
        ]
        let pruned = RetroAchievementsRecentTracker.pruningNotices(cached)
        precondition(pruned.map(\.gameID) == [9] && pruned[0].unlockedCount == 1
                     && pruned[0].achievements == [real], "Cached notices must be pruned")
        precondition(RetroAchievementsRecentTracker.totalUnlocked(in: pruned) == 1)

        logStep("game achievement list")
        func item(_ id: UInt32, unlocked: Bool = false, at time: TimeInterval? = nil,
                  progress: String = "", percent: Float = 0, title: String = "Badge") -> GameAchievement {
            GameAchievement(id: id, title: title, description: "", points: 5, badgeURL: nil,
                            unlockState: unlocked ? .softcore : .locked, isUnlocked: unlocked,
                            unlockedAt: time.map(Date.init(timeIntervalSince1970:)),
                            measuredProgress: progress, measuredPercent: percent)
        }
        let set = [
            item(1), item(2, unlocked: true, at: 100), item(3, progress: "1/10", percent: 10), item(4),
            item(5, unlocked: true, at: 300), item(6, progress: "9/10", percent: 90),
            item(7, unlocked: true), item(101_000_001, title: "Warning: Unknown Emulator")
        ]
        let sections = GameAchievementSection.sections(of: set)
        precondition(sections.map(\.filter) == [.locked, .unlocked])
        precondition(sections[0].achievements.map(\.id) == [6, 3, 1, 4],
                     "Closest to completion first, then the set's order, without notices")
        precondition(sections[1].achievements.map(\.id) == [5, 2, 7], "Newest unlock first, undated last")
        precondition(GameAchievementSection.sections(of: set, filter: .locked) == [sections[0]])
        precondition(GameAchievementSection.sections(of: set, filter: .unlocked) == [sections[1]])
        precondition(GameAchievementSection.sections(of: [item(1)], filter: .unlocked).isEmpty)
        precondition(GameAchievementSection.sections(of: []).isEmpty)
        precondition(item(1).progressFraction == nil, "No bar without measured progress")
        precondition(item(1, progress: "5/10", percent: 50).progressFraction == 0.5)
        precondition(item(1, progress: "12/10", percent: 120).progressFraction == 1)
        precondition(item(1, progress: "?", percent: .nan).progressFraction == nil)
        precondition(item(1, unlocked: true, progress: "10/10", percent: 100).progressFraction == nil)

        logStep("source contracts")
        // Source contract verification (no plaintext UserDefaults tokens, rcheevos package, Claw-original UI).
        // Failures name the file and substring: optimized precondition traps print nothing.
        let keychain = SourceContract("App/RetroAchievements/RetroAchievementsKeychain.swift")
        keychain.require("kSecClassGenericPassword")
        keychain.forbid("UserDefaults")

        let manager = SourceContract("App/RetroAchievements/RetroAchievementsManager.swift")
        manager.require("isMemoryReady()", "ClawRetroMemoryReady()", "ClawRASetHardcoreEnabled",
                        "ClawRASetRichPresenceEnabled", "ClawRAEnumerateUnlockedAchievements")

        let settings = SourceContract("App/RetroAchievements/RetroAchievementsSettingsView.swift")
        settings.require("Enable RetroAchievements", "Global Hardcore Mode", "Unlock Notifications",
                         "Rich Presence", "RecentAchievementsView", "Last 10 Games", "Hardcore Score:",
                         "Softcore Score:", "https://retroachievements.org",
                         "manager.isEnabled ? \"Connected\" : \"Paused\"")
        settings.forbid("Connected · ", "laurel", "ClawAccent.orange", ".orange")

        SourceContract("Native/RetroAchievements/ClawRAClient.mm").require(
            "rc_client_set_hardcore_enabled", "rc_client_do_frame",
            "rc_client_serialize_progress_sized", "rc_client_deserialize_progress_sized", "NSURLSession")

        SourceContract("Native/RetroAchievements/AchievementList.hpp").require(
            "rc_client_create_achievement_list", "rc_client_destroy_achievement_list",
            "rc_client_achievement_get_image_url")

        SourceContract("project.yml").require(
            "https://github.com/RetroAchievements/rcheevos",
            "revision: 1433173220a7eaede6a9ed7a18e94117be1821e0")

        SourceContract("Native/Retro/RetroRuntime.cpp").require(
            "RETRO_ENVIRONMENT_SET_MEMORY_MAPS", "hooks.onFrame")

        print("PASS: RetroAchievements console mapping, rich 10-game history, legacy migration, filtering, Keychain storage, and rcheevos contracts")
        fflush(stdout)
    }
}
