// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

@MainActor
struct GameAchievementsOverlayView: View {
    let system: GameSystem
    @ObservedObject private var manager = RetroAchievementsManager.shared
    @Environment(\.clawAccent) private var accent
    @State private var filter = GameAchievementFilter.all

    var body: some View {
        ClawOptionsPage(title: "Achievements", symbol: "trophy.fill") {
            if !RetroAchievementsConsole.isSupported(system) {
                ClawSettingsSection(title: "Status") {
                    Text("RetroAchievements is not enabled for \(system.title).")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } else if !manager.isEnabled {
                ClawSettingsSection(
                    title: "Turned off",
                    footer: "Enable Global RetroAchievements from Settings on the Home screen to track milestones."
                ) {
                    Text("Global RetroAchievements is currently turned off.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } else if manager.sessionState == .signingIn {
                ClawSettingsSection(title: "Status") {
                    Text("Signing in to RetroAchievements…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } else if !manager.sessionState.isSignedIn {
                ClawSettingsSection(
                    title: "Not signed in",
                    footer: "Sign in to RetroAchievements from Settings on the Home screen to earn achievements."
                ) {
                    Text("Sign in from Settings → RetroAchievements to track achievements.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } else {
                if let summary = manager.activeSummary {
                    ClawSettingsSection(title: summary.gameTitle.isEmpty ? "Current game" : summary.gameTitle) {
                        LabeledContent("Mode") {
                            Text(manager.effectiveModeLabel).foregroundStyle(accent)
                        }
                        Divider()
                        LabeledContent("Unlocked", value: "\(summary.unlockedCount) / \(summary.totalCount)")
                        Divider()
                        LabeledContent("Points", value: "\(summary.unlockedPoints) / \(summary.totalPoints)")
                    }
                    achievementList
                } else {
                    ClawSettingsSection(title: "Session") {
                        Text(manager.gameStatusNote
                             ?? "Achievements were not loaded for this session. Restart the game while signed in and online.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .onAppear { manager.refreshAchievements() }
    }

    @ViewBuilder
    private var achievementList: some View {
        if manager.activeAchievements.isEmpty {
            ClawSettingsSection(title: "") {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Loading achievements…").font(.subheadline).foregroundStyle(.secondary)
                }
            }
        } else {
            ConsoleSegments(values: GameAchievementFilter.allCases, selection: $filter) { $0.title }
                .accessibilityIdentifier("achievementFilter")
            let sections = GameAchievementSection.sections(of: manager.activeAchievements, filter: filter)
            if sections.isEmpty {
                ClawSettingsSection(title: "") {
                    Text(filter == .unlocked ? "Nothing unlocked yet." : "Every achievement is unlocked.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(sections) { section in
                    Text("\(section.filter.title) · \(section.achievements.count)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(section.achievements) { GameAchievementRow(achievement: $0) }
                }
            }
            .accessibilityIdentifier("achievementList")
        }
    }
}

@MainActor
private struct GameAchievementRow: View {
    let achievement: GameAchievement
    @Environment(\.clawAccent) private var accent

    private var status: (symbol: String, text: String)? {
        switch achievement.unlockState {
        case .locked: return nil
        case .softcore: return (symbol: "leaf", text: "Softcore")
        case .hardcore: return (symbol: "flame", text: "Hardcore")
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            AchievementBadgeView(url: achievement.badgeURL, accent: accent, locked: !achievement.isUnlocked)
            VStack(alignment: .leading, spacing: 4) {
                Text(achievement.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(achievement.isUnlocked ? .primary : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !achievement.description.isEmpty {
                    Text(achievement.description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    Text("\(achievement.points) pts")
                        .font(.caption2.monospacedDigit().weight(.bold))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(accent.opacity(0.16), in: Capsule())
                    if let status {
                        Label(status.text, systemImage: status.symbol)
                            .labelStyle(.titleAndIcon)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(achievement.isUnlocked ? accent : .secondary)
                    }
                    if achievement.isUnlocked, let date = achievement.unlockedAt {
                        Text(date.formatted(.dateTime.month(.abbreviated).day().year()))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .padding(.top, 2)
                if let progress = achievement.progressFraction {
                    HStack(spacing: 8) {
                        ProgressView(value: progress).tint(accent)
                        Text(achievement.measuredProgress)
                            .font(.caption2.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 2)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: achievement.isUnlocked ? "checkmark.circle.fill" : "lock.fill")
                .font(.subheadline)
                .foregroundStyle(achievement.isUnlocked ? accent : .secondary)
                .accessibilityLabel(achievement.isUnlocked ? "Unlocked" : "Locked")
        }
        .padding(12)
        .background(ClawPalette.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(ClawPalette.border, lineWidth: 0.7))
        .accessibilityElement(children: .combine)
    }
}
