// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

@MainActor
struct AchievementToastView: View {
    @ObservedObject var manager = RetroAchievementsManager.shared
    @Environment(\.clawAccent) private var accent
    var topInset: CGFloat = 0

    var body: some View {
        GeometryReader { _ in
            if let toast = manager.activeToast {
                VStack {
                    HStack(spacing: 10) {
                        AchievementBadgeView(url: toast.badgeURL, accent: accent, size: 34, cornerRadius: 8)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text("Achievement Unlocked")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(accent)
                                Text("+\(toast.points)")
                                    .font(.caption2.monospacedDigit().weight(.bold))
                                    .foregroundStyle(.white.opacity(0.85))
                            }
                            Text(toast.title)
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            if !toast.description.isEmpty {
                                Text(toast.description)
                                    .font(.caption2)
                                    .foregroundStyle(.white.opacity(0.78))
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(maxWidth: 310)
                    .background(Color.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 12))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12)
                            .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75)
                    }
                    .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
                    .padding(.top, max(8, topInset + 8))
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    Spacer(minLength: 0)
                }
                .allowsHitTesting(false)
            }
        }
        .ignoresSafeArea(edges: .horizontal) // Center on the screen, not between uneven insets.
        .allowsHitTesting(false)
    }
}

// The in-game toast has its own hosting controller, outside the tree that
// carries ClawStyle, so it resolves the selected accent itself.
@MainActor
struct AccentedAchievementToast: View {
    @AppStorage("clawAccent") private var accentName = ClawAccent.orange.rawValue
    @AppStorage("clawCustomAccentRGB") private var customRGB = ClawAccent.defaultCustomRGB
    var topInset: CGFloat = 0

    private var accent: Color {
        if let legacy = ClawAccent.legacyRGB(for: accentName) { return ClawAccent.customColor(legacy) }
        let selected = ClawAccent(rawValue: accentName) ?? .orange
        return selected == .custom ? ClawAccent.customColor(customRGB) : selected.color
    }

    var body: some View {
        AchievementToastView(topInset: topInset).environment(\.clawAccent, accent)
    }
}
