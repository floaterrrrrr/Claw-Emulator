// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UIKit

private struct ClawCrestPolygon: InsettableShape {
    var insetAmount: CGFloat = 0

    func inset(by amount: CGFloat) -> some InsettableShape {
        var copy = self
        copy.insetAmount += amount
        return copy
    }

    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: insetAmount, dy: insetAmount)
        let inset = min(r.width, r.height) * 0.24
        var path = Path()
        path.move(to: CGPoint(x: r.minX + inset, y: r.minY))
        path.addLine(to: CGPoint(x: r.maxX - inset, y: r.minY))
        path.addLine(to: CGPoint(x: r.maxX, y: r.minY + inset))
        path.addLine(to: CGPoint(x: r.maxX, y: r.maxY - inset))
        path.addLine(to: CGPoint(x: r.maxX - inset, y: r.maxY))
        path.addLine(to: CGPoint(x: r.minX + inset, y: r.maxY))
        path.addLine(to: CGPoint(x: r.minX, y: r.maxY - inset))
        path.addLine(to: CGPoint(x: r.minX, y: r.minY + inset))
        path.closeSubpath()
        return path
    }
}

@MainActor
struct RetroAchievementsSettingsView: View {
    @ObservedObject private var manager = RetroAchievementsManager.shared
    @Environment(\.clawAccent) private var accent
    @Environment(\.colorScheme) private var colorScheme
    @State private var username = ""
    @State private var password = ""

    var body: some View {
        ConsoleSettingsPage(
            title: "RetroAchievements",
            subtitle: "Track milestones across DS, GBA, GBC, GB & NES.",
            symbol: "trophy.fill"
        ) {
            VStack(alignment: .leading, spacing: 16) {
                accountSection
                globalTogglesSection
                gameplayDisplaySection
                achievementHeroLink
                scoreSummaryCard
                footerLink
            }
            .padding(.bottom, 88)
        }
        .refreshable {
            await manager.refreshAccountAsync()
        }
        .onAppear { manager.restoreSessionIfAvailable() }
    }

    @ViewBuilder
    private var accountSection: some View {
        switch manager.sessionState {
        case .signedOut, .signingIn:
            VStack(alignment: .leading, spacing: 12) {
                ClawSettingsSection(
                    title: "Account",
                    footer: "Your password is sent once to obtain an API token stored in the iOS Keychain. Active on DS, GBA, GBC, GB, and NES (3DS excluded)."
                ) {
                    TextField("Username", text: $username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textContentType(.username)
                        .accessibilityIdentifier("raUsernameField")
                    Divider()
                    SecureField("Password", text: $password)
                        .textContentType(.password)
                        .accessibilityIdentifier("raPasswordField")
                }

                if let note = manager.statusMessage, !note.isEmpty {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .padding(.horizontal, 4)
                }

                Button {
                    let pass = password
                    password = ""
                    manager.signIn(username: username, password: pass)
                } label: {
                    if case .signingIn = manager.sessionState {
                        ProgressView().frame(maxWidth: .infinity)
                    } else {
                        Label("Sign In", systemImage: "person.badge.key.fill")
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(ClawPrimaryButton())
                .disabled(manager.sessionState == .signingIn ||
                          username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                          password.isEmpty)
                .accessibilityIdentifier("raSignInButton")
            }

        case let .signedIn(user, displayName, _, _, _):
            let encodedUser = user.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? user
            let profileURL = URL(string: "https://retroachievements.org/user/\(encodedUser)")

            HStack(spacing: 8) {
                if let profileURL {
                    Link(destination: profileURL) {
                        accountIdentityContent(user: user, displayName: displayName)
                    }
                    .buttonStyle(ConsolePressStyle())
                    .layoutPriority(1)
                    .accessibilityIdentifier("raProfileLink")
                } else {
                    accountIdentityContent(user: user, displayName: displayName)
                        .layoutPriority(1)
                }

                Spacer(minLength: 4)

                HStack(spacing: 6) {
                    Button {
                        manager.refreshAccount()
                    } label: {
                        Group {
                            if manager.isRefreshing {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(accent)
                            }
                        }
                        .frame(width: 34, height: 34)
                        .background(ClawPalette.subtleFill, in: Circle())
                        .overlay(Circle().strokeBorder(ClawPalette.border, lineWidth: 0.7))
                    }
                    .buttonStyle(ConsolePressStyle())
                    .disabled(manager.isRefreshing)
                    .accessibilityLabel("Refresh RetroAchievements profile")
                    .accessibilityIdentifier("raRefreshButton")

                    Button {
                        manager.signOut()
                    } label: {
                        Text("Sign Out")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(accent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(ClawPalette.subtleFill, in: Capsule())
                            .overlay(Capsule().strokeBorder(ClawPalette.border, lineWidth: 0.7))
                    }
                    .buttonStyle(ConsolePressStyle())
                    .accessibilityIdentifier("raSignOutButton")
                }
                .fixedSize(horizontal: true, vertical: false)
            }
            .padding(14)
            .background(ClawPalette.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(ClawPalette.border, lineWidth: 0.7))
        }
    }

    private func accountIdentityContent(user: String, displayName: String) -> some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(accent.opacity(0.14))
                    .frame(width: 40, height: 40)
                Image(systemName: "person.crop.circle.fill")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(accent)
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(displayName == user ? user : "\(displayName) (@\(user))")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Image(systemName: "arrow.up.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(accent)
                        .accessibilityHidden(true)
                }
                HStack(spacing: 6) {
                    Circle()
                        .fill(manager.isEnabled ? accent : Color.secondary)
                        .frame(width: 7, height: 7)
                    Text(manager.isEnabled ? "Connected" : "Paused")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .fixedSize(horizontal: true, vertical: false)
            }
            .layoutPriority(1)
        }
    }

    private var globalTogglesSection: some View {
        ClawSettingsSection(title: "") {
            toggleRow(
                symbol: "gamecontroller",
                title: "Enable RetroAchievements",
                subtitle: "Track achievements across supported consoles",
                isOn: $manager.isEnabled,
                disabled: false,
                identifier: "raGlobalEnableToggle"
            )
            Divider()
            toggleRow(
                symbol: "flame",
                title: "Global Hardcore Mode",
                subtitle: "Blocks loading save states. Applies from your next game launch.",
                isOn: Binding(
                    get: { manager.hardcoreMode },
                    set: { if manager.isEnabled { manager.hardcoreMode = $0 } }
                ),
                disabled: !manager.isEnabled,
                identifier: "raHardcoreModeToggle"
            )
            Text("Softcore unlocks are active now. Hardcore credit requires official RetroAchievements emulator approval—until Claw is whitelisted, RetroAchievements records unlocks as Softcore.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("raHardcoreApprovalNote")
        }
    }

    private var gameplayDisplaySection: some View {
        ClawSettingsSection(title: "GAMEPLAY & DISPLAY") {
            toggleRow(
                symbol: "bell.badge",
                title: "Unlock Notifications",
                subtitle: "Show banners when achievements unlock",
                isOn: Binding(
                    get: { manager.unlockNotificationsEnabled },
                    set: { if manager.isEnabled { manager.unlockNotificationsEnabled = $0 } }
                ),
                disabled: !manager.isEnabled,
                identifier: "raUnlockNotificationsToggle"
            )
            Divider()
            toggleRow(
                symbol: "waveform.path.ecg",
                title: "Rich Presence",
                subtitle: "Share live game progress on your profile",
                isOn: Binding(
                    get: { manager.richPresenceEnabled },
                    set: { if manager.isEnabled { manager.richPresenceEnabled = $0 } }
                ),
                disabled: !manager.isEnabled,
                identifier: "raRichPresenceToggle"
            )
        }
    }

    private func toggleRow(
        symbol: String,
        title: String,
        subtitle: String?,
        isOn: Binding<Bool>,
        disabled: Bool,
        identifier: String
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(accent.opacity(colorScheme == .dark ? 0.16 : 0.12))
                    .frame(width: 34, height: 34)
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(accent)
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(1)

            Toggle(isOn: isOn) {
                Text(title)
            }
            .labelsHidden()
            .disabled(disabled)
            .accessibilityIdentifier(identifier)
        }
        .frame(minHeight: 44)
        .opacity(disabled ? 0.5 : 1)
    }

    private var achievementHeroLink: some View {
        NavigationLink {
            RecentAchievementsView()
        } label: {
            achievementHeroCard
        }
        .buttonStyle(ConsolePressStyle())
        .accessibilityIdentifier("raRecentAchievementsLink")
    }

    private var achievementHeroCard: some View {
        let secondaryTone = colorScheme == .dark
            ? Color(red: 0.12, green: 0.14, blue: 0.17)
            : Color(red: 0.94, green: 0.95, blue: 0.97)
        let accentWash = accent.opacity(colorScheme == .dark ? 0.16 : 0.10)
        let softWash = accent.opacity(colorScheme == .dark ? 0.06 : 0.04)

        return HStack(spacing: 16) {
            clawAchievementEmblem

            VStack(alignment: .leading, spacing: 4) {
                Text("\(manager.recentUnlockedCount)")
                    .font(.system(size: 36, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(accent)
                    .accessibilityIdentifier("raRecentUnlockedCount")

                Text("Achievements Unlocked")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)

                Text("Last 10 Games")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            Image(systemName: "chevron.right")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(accent.opacity(0.85))
                .accessibilityHidden(true)
        }
        .padding(.vertical, 20)
        .padding(.horizontal, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .fill(
                        LinearGradient(
                            stops: [
                                .init(color: ClawPalette.card, location: 0.0),
                                .init(color: secondaryTone, location: 0.55),
                                .init(color: ClawPalette.card, location: 1.0)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [accentWash, softWash, .clear],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(ClawPalette.border, lineWidth: 0.7)
        )
    }

    private var clawAchievementEmblem: some View {
        ZStack {
            Circle()
                .strokeBorder(accent.opacity(0.24), lineWidth: 1.2)
                .frame(width: 68, height: 68)

            ClawCrestPolygon()
                .fill(accent.opacity(colorScheme == .dark ? 0.18 : 0.12))
                .frame(width: 54, height: 54)
                .overlay {
                    ClawCrestPolygon()
                        .strokeBorder(accent.opacity(0.45), lineWidth: 1.1)
                }

            Image(systemName: "medal.fill")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(accent)
        }
        .accessibilityHidden(true)
    }

    private var scoreSummaryCard: some View {
        let metrics = manager.dashboardMetrics
        return ClawSettingsSection(title: "") {
            scoreRow(
                symbol: "flame",
                symbolColor: accent,
                label: "Hardcore Score:",
                value: "\(manager.hardcorePoints)",
                subtitle: "No cheats or save states allowed"
            )
            Divider()
            scoreRow(
                symbol: "leaf",
                symbolColor: accent.opacity(0.82),
                label: "Softcore Score:",
                value: "\(manager.softcorePoints)",
                subtitle: "Play with cheats and save states"
            )
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                scoreRow(
                    symbol: "crown",
                    symbolColor: accent,
                    label: "Rank:",
                    value: manager.rankDisplay,
                    subtitle: nil
                )
                if manager.hardcorePoints < RetroAchievementsDashboardMetrics.minimumRankedHardcorePoints {
                    VStack(alignment: .leading, spacing: 4) {
                        GeometryReader { proxy in
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(ClawPalette.subtleFill)
                                Capsule()
                                    .fill(accent)
                                    .frame(width: max(0, proxy.size.width * metrics.rankProgress))
                            }
                        }
                        .frame(height: 5)
                        Text("\(manager.hardcorePoints) / \(RetroAchievementsDashboardMetrics.minimumRankedHardcorePoints) hardcore pts")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .padding(.leading, 36)
                }
            }
        }
    }

    private func scoreRow(
        symbol: String,
        symbolColor: Color,
        label: String,
        value: String,
        subtitle: String?
    ) -> some View {
        HStack(alignment: subtitle == nil ? .center : .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(symbolColor)
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(label)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(value)
                        .font(.subheadline.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(accent)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 32)
    }

    private var footerLink: some View {
        HStack(spacing: 4) {
            Text("Learn more at")
                .foregroundStyle(.secondary)
            if let raURL = URL(string: "https://retroachievements.org") {
                Link("RetroAchievements", destination: raURL)
                    .underline()
                    .foregroundStyle(accent)
            }
        }
        .font(.caption)
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.top, 2)
    }
}

@MainActor
struct RecentAchievementsView: View {
    @ObservedObject private var manager = RetroAchievementsManager.shared
    @Environment(\.clawAccent) private var accent
    @Environment(\.colorScheme) private var colorScheme
    @State private var filter: RetroAchievementsUnlockFilter = .all
    @State private var expandedGameIDs: Set<UInt32> = []

    private var totalUnlocked: UInt32 {
        RetroAchievementsRecentTracker.totalUnlocked(in: manager.recentGames)
    }

    private var totalPoints: UInt32 {
        RetroAchievementsRecentTracker.totalPoints(in: manager.recentGames)
    }

    private var hardcoreUnlocks: UInt32 {
        RetroAchievementsRecentTracker.hardcoreUnlockCount(in: manager.recentGames)
    }

    private var softcoreUnlocks: UInt32 {
        RetroAchievementsRecentTracker.softcoreUnlockCount(in: manager.recentGames)
    }

    private var visibleGames: [RetroAchievementsRecentGame] {
        switch filter {
        case .all:
            return manager.recentGames
        case .hardcore, .softcore:
            return manager.recentGames.filter { !$0.filteredAchievements(by: filter).isEmpty }
        }
    }

    var body: some View {
        ConsoleSettingsPage(
            title: "Recent Achievements",
            subtitle: "Last 10 Games",
            symbol: "medal.fill"
        ) {
            VStack(alignment: .leading, spacing: 16) {
                summaryBar
                filterPills

                if totalUnlocked == 0 && manager.recentGames.isEmpty {
                    emptyStateCard
                } else if visibleGames.isEmpty {
                    filteredEmptyCard
                } else {
                    ForEach(visibleGames) { game in
                        gameCard(game)
                    }
                }
            }
            .padding(.bottom, 88)
        }
        .onAppear {
            if expandedGameIDs.isEmpty, let first = manager.recentGames.first {
                expandedGameIDs.insert(first.gameID)
            }
        }
    }

    private var summaryBar: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                summaryStat(value: "\(totalUnlocked)", label: "Unlocked")
                Divider().frame(height: 30)
                summaryStat(value: "\(totalPoints)", label: "Points")
                Divider().frame(height: 30)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 4) {
                        Image(systemName: "flame")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(accent)
                        Text("\(hardcoreUnlocks) HC")
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.primary)
                    }
                    HStack(spacing: 4) {
                        Image(systemName: "leaf")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(accent.opacity(0.82))
                        Text("\(softcoreUnlocks) SC")
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(16)
        .background(ClawPalette.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(ClawPalette.border, lineWidth: 0.7))
    }

    private func summaryStat(value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.title3.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(accent)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var filterPills: some View {
        HStack(spacing: 8) {
            ForEach(RetroAchievementsUnlockFilter.allCases) { option in
                let selected = filter == option
                Button {
                    filter = option
                } label: {
                    Text(option.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(selected ? accent.clawReadableLabel : .primary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(
                            selected ? accent : ClawPalette.card,
                            in: Capsule()
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(selected ? accent : ClawPalette.border, lineWidth: 0.8)
                        )
                }
                .buttonStyle(ConsolePressStyle())
                .accessibilityIdentifier("raFilter_\(option.rawValue)")
            }
            Spacer(minLength: 0)
        }
    }

    private func gameCard(_ game: RetroAchievementsRecentGame) -> some View {
        let isExpanded = expandedGameIDs.contains(game.gameID)
        let items = game.filteredAchievements(by: filter)
        let titleText = game.gameTitle.isEmpty ? "Game #\(game.gameID)" : game.gameTitle

        return VStack(alignment: .leading, spacing: 12) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    if isExpanded {
                        expandedGameIDs.remove(game.gameID)
                    } else {
                        expandedGameIDs.insert(game.gameID)
                    }
                }
            } label: {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top, spacing: 8) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(titleText)
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(.primary)
                                    .fixedSize(horizontal: false, vertical: true)
                                if !game.consoleShortTitle.isEmpty {
                                    Text(game.consoleShortTitle)
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(accent)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(accent.opacity(0.14), in: Capsule())
                                }
                            }

                            HStack(spacing: 8) {
                                Text("\(game.unlockedPoints) pts")
                                    .font(.caption.monospacedDigit().weight(.semibold))
                                    .foregroundStyle(accent)
                                if let lastPlayed = game.lastPlayed {
                                    Text("·")
                                        .foregroundStyle(.secondary)
                                    Text(relativeDateString(lastPlayed))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }

                        Spacer(minLength: 6)

                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(accent)
                            .padding(.top, 4)
                    }

                    VStack(alignment: .leading, spacing: 5) {
                        GeometryReader { proxy in
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(ClawPalette.subtleFill)
                                Capsule()
                                    .fill(accent)
                                    .frame(width: max(0, proxy.size.width * game.completionFraction))
                            }
                        }
                        .frame(height: 6)

                        HStack {
                            Text(game.totalCount > 0
                                 ? "\(game.unlockedCount) / \(game.totalCount) unlocked"
                                 : "\(game.unlockedCount) unlocked")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Spacer()
                            if game.totalCount > 0 {
                                Text("\(game.completionPercent)%")
                                    .font(.caption2.monospacedDigit().weight(.semibold))
                                    .foregroundStyle(accent)
                            }
                        }
                    }
                }
            }
            .buttonStyle(.plain)

            if isExpanded {
                Divider()
                if items.isEmpty {
                    Text("No unlocked achievements recorded for this filter yet.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(items) { ach in
                            achievementDetailRow(ach)
                            if ach.id != items.last?.id {
                                Divider()
                            }
                        }
                    }
                }
            }
        }
        .padding(16)
        .background(ClawPalette.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(ClawPalette.border, lineWidth: 0.7))
    }

    private func achievementDetailRow(_ ach: RetroAchievementsUnlockedRecord) -> some View {
        HStack(alignment: .top, spacing: 12) {
            AchievementBadgeView(url: ach.badgeURL, accent: accent, fallbackSymbol: "medal.fill")

            VStack(alignment: .leading, spacing: 4) {
                Text(ach.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)

                if !ach.description.isEmpty {
                    Text(ach.description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 8) {
                    Text("\(ach.points) pts")
                        .font(.caption2.monospacedDigit().weight(.bold))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(accent.opacity(colorScheme == .dark ? 0.16 : 0.12), in: Capsule())

                    HStack(spacing: 3) {
                        Image(systemName: ach.isHardcore ? "flame" : "leaf")
                            .font(.caption2.weight(.semibold))
                        Text(ach.isHardcore ? "Hardcore" : "Softcore")
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(accent)

                    if let unlockedAt = ach.unlockedAt {
                        Text(unlockedAt.formatted(.dateTime.month(.abbreviated).day().hour().minute()))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
                .padding(.top, 2)
            }
            Spacer(minLength: 0)
        }
    }

    private var emptyStateCard: some View {
        VStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(accent.opacity(0.14))
                    .frame(width: 54, height: 54)
                Image(systemName: "medal.fill")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(accent)
            }
            Text("No Achievements Unlocked Yet")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.primary)
            Text("Achievements unlocked across your DS, GBA, GBC, GB, and NES games will appear here.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 28)
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity)
        .background(ClawPalette.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(ClawPalette.border, lineWidth: 0.7))
    }

    private var filteredEmptyCard: some View {
        Text("No \(filter.title.lowercased()) achievements found in your last 10 games.")
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(20)
            .background(ClawPalette.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(ClawPalette.border, lineWidth: 0.7))
    }

    private func relativeDateString(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}
