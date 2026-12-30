// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

enum DualScreenLandscapePreset: String, CaseIterable, Identifiable, Sendable {
    case sideBySide
    case hybrid
    case singleFullscreen

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sideBySide: return "Side-by-Side"
        case .hybrid: return "Hybrid (Large Main + Mini Bottom)"
        case .singleFullscreen: return "Single-Screen Fullscreen"
        }
    }

    var shortTitle: String {
        switch self {
        case .sideBySide: return "Side-by-Side"
        case .hybrid: return "Hybrid"
        case .singleFullscreen: return "Fullscreen"
        }
    }
}

enum DualScreenSwapShortcut: String, CaseIterable, Identifiable, Sendable {
    case l3
    case r3
    case off

    var id: String { rawValue }

    var title: String {
        switch self {
        case .l3: return "L3 (Left Stick)"
        case .r3: return "R3 (Right Stick)"
        case .off: return "Off"
        }
    }

    var shortTitle: String {
        switch self {
        case .l3: return "L3"
        case .r3: return "R3"
        case .off: return "Off"
        }
    }
}

enum LandscapeLayoutPreferences {
    static let presetKey = "dualScreenLandscapePreset"
    static let swapShortcutKey = "dualScreenSwapShortcut"
    static let changedNotification = Notification.Name("ClawLandscapeLayoutChanged")

    static func preset(in store: UserDefaults = .standard) -> DualScreenLandscapePreset {
        DualScreenLandscapePreset(rawValue: store.string(forKey: presetKey) ?? "") ?? .sideBySide
    }

    static func swapShortcut(in store: UserDefaults = .standard) -> DualScreenSwapShortcut {
        DualScreenSwapShortcut(rawValue: store.string(forKey: swapShortcutKey) ?? "") ?? .l3
    }

    static func setPreset(_ value: DualScreenLandscapePreset, in store: UserDefaults = .standard) {
        store.set(value.rawValue, forKey: presetKey)
        NotificationCenter.default.post(name: changedNotification, object: nil)
    }

    static func setSwapShortcut(_ value: DualScreenSwapShortcut, in store: UserDefaults = .standard) {
        store.set(value.rawValue, forKey: swapShortcutKey)
        NotificationCenter.default.post(name: changedNotification, object: nil)
    }
}

#if canImport(CoreGraphics)
struct LandscapeDualScreenFrames: Equatable, Sendable {
    let top: CGRect
    let bottom: CGRect
    let topHidden: Bool
    let bottomHidden: Bool
}

enum LandscapeScreenGeometry {
    static func fit(_ area: CGRect, aspect: CGFloat) -> CGRect {
        guard area.width > 0, area.height > 0, aspect > 0,
              area.width.isFinite, area.height.isFinite, aspect.isFinite else { return .zero }
        let width = min(area.width, area.height * aspect)
        let height = width / aspect
        return CGRect(x: area.midX - width / 2, y: area.midY - height / 2, width: width, height: height)
    }

    static func compute(
        in safe: CGRect,
        preset: DualScreenLandscapePreset,
        mainAspect: CGFloat = 5.0 / 3.0,
        bottomAspect: CGFloat = 4.0 / 3.0,
        largerTouchScreen: Bool = false,
        proportionalBottomScreen: Bool = false,
        swapped: Bool = false
    ) -> LandscapeDualScreenFrames {
        guard !safe.isNull, safe.width > 0, safe.height > 0 else {
            return LandscapeDualScreenFrames(top: .zero, bottom: .zero, topHidden: true, bottomHidden: true)
        }
        let gap: CGFloat = 8
        switch preset {
        case .sideBySide:
            let bottomFraction: CGFloat = largerTouchScreen ? 0.42 : 0.34
            let topAvailW = max(80, (safe.width - gap) * (1 - bottomFraction))
            let bottomAvailW = max(80, safe.width - gap - topAvailW)
            var topSize = fit(CGRect(x: 0, y: 0, width: topAvailW, height: safe.height), aspect: mainAspect).size
            var bottomSize = fit(CGRect(x: 0, y: 0, width: bottomAvailW, height: safe.height), aspect: bottomAspect).size
            if proportionalBottomScreen, topSize.width > 0, bottomSize.width > 0 {
                let topRefW = 240.0 * mainAspect
                let scale = min(topSize.width / topRefW, topSize.height / 240.0,
                                bottomSize.width / (240.0 * bottomAspect), bottomSize.height / 240.0)
                topSize = CGSize(width: topRefW * scale, height: 240.0 * scale)
                bottomSize = CGSize(width: 240.0 * bottomAspect * scale, height: 240.0 * scale)
            }
            let totalW = topSize.width + gap + bottomSize.width
            let startX = safe.midX - totalW / 2
            let topRect = CGRect(x: startX, y: safe.midY - topSize.height / 2,
                                 width: topSize.width, height: topSize.height)
            let bottomRect = CGRect(x: topRect.maxX + gap, y: safe.midY - bottomSize.height / 2,
                                    width: bottomSize.width, height: bottomSize.height)
            return LandscapeDualScreenFrames(top: topRect, bottom: bottomRect, topHidden: false, bottomHidden: false)

        case .hybrid:
            // Main top screen dominates on the left (~72% width, full height);
            // miniaturized bottom touch screen docks cleanly on the right (~28% width).
            let usableW = max(80, safe.width - gap)
            let leftAvailW = usableW * 0.72
            let rightAvailW = usableW - leftAvailW
            let topSize = fit(CGRect(x: 0, y: 0, width: leftAvailW, height: safe.height), aspect: mainAspect).size
            let bottomSize = fit(CGRect(x: 0, y: 0, width: rightAvailW, height: safe.height), aspect: bottomAspect).size
            let totalW = topSize.width + gap + bottomSize.width
            let startX = safe.midX - totalW / 2
            let topRect = CGRect(x: startX, y: safe.midY - topSize.height / 2,
                                 width: topSize.width, height: topSize.height)
            let bottomY = max(safe.minY, topRect.maxY - bottomSize.height)
            let bottomRect = CGRect(x: topRect.maxX + gap, y: bottomY,
                                    width: bottomSize.width, height: bottomSize.height)
            return LandscapeDualScreenFrames(top: topRect, bottom: bottomRect, topHidden: false, bottomHidden: false)

        case .singleFullscreen:
            if swapped {
                let bottomRect = fit(safe, aspect: bottomAspect)
                return LandscapeDualScreenFrames(top: .zero, bottom: bottomRect, topHidden: true, bottomHidden: false)
            }
            let topRect = fit(safe, aspect: mainAspect)
            return LandscapeDualScreenFrames(top: topRect, bottom: .zero, topHidden: false, bottomHidden: true)
        }
    }
}
#endif
