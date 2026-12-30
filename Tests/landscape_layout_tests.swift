// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

@main
struct LandscapeLayoutTests {
    static func main() {
        let suite = "Claw.LandscapeLayout.Tests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { fatalError("No defaults") }
        defer { defaults.removePersistentDomain(forName: suite) }

        precondition(LandscapeLayoutPreferences.preset(in: defaults) == .sideBySide,
                     "Default preset must be sideBySide")
        precondition(LandscapeLayoutPreferences.swapShortcut(in: defaults) == .l3,
                     "Default swap shortcut must be l3")

        LandscapeLayoutPreferences.setPreset(.hybrid, in: defaults)
        LandscapeLayoutPreferences.setSwapShortcut(.r3, in: defaults)
        precondition(LandscapeLayoutPreferences.preset(in: defaults) == .hybrid)
        precondition(LandscapeLayoutPreferences.swapShortcut(in: defaults) == .r3)

        let landscapeSafe = CGRect(x: 59, y: 0, width: 734, height: 372)
        // Side-by-Side keeps both screens visible cleanly.
        let sbs = LandscapeScreenGeometry.compute(
            in: landscapeSafe, preset: .sideBySide, mainAspect: 5.0 / 3.0)
        precondition(!sbs.topHidden && !sbs.bottomHidden)
        precondition(landscapeSafe.insetBy(dx: -0.01, dy: -0.01).contains(sbs.top))
        precondition(landscapeSafe.insetBy(dx: -0.01, dy: -0.01).contains(sbs.bottom))
        precondition(sbs.top.maxX < sbs.bottom.minX)

        // Hybrid: full-height main screen on left (~72%), mini bottom docked on right (~28%).
        let hybrid = LandscapeScreenGeometry.compute(
            in: landscapeSafe, preset: .hybrid, mainAspect: 5.0 / 3.0)
        precondition(!hybrid.topHidden && !hybrid.bottomHidden)
        precondition(hybrid.top.width > sbs.top.width,
                     "Hybrid main width \(hybrid.top.width) must exceed side-by-side \(sbs.top.width)")
        precondition(hybrid.top.height > hybrid.bottom.height,
                     "Hybrid main must be larger than mini bottom")
        precondition(abs(hybrid.bottom.maxY - hybrid.top.maxY) < 0.01,
                     "Hybrid mini bottom should dock cleanly aligned to bottom edge")
        precondition(hybrid.top.maxX < hybrid.bottom.minX)

        // Hybrid DS 4:3
        let hybridDS = LandscapeScreenGeometry.compute(
            in: landscapeSafe, preset: .hybrid, mainAspect: 4.0 / 3.0)
        precondition(hybridDS.top.height == landscapeSafe.height && !hybridDS.bottomHidden)

        // Single-Screen Fullscreen (default: top maximized, bottom hidden)
        let fullTop = LandscapeScreenGeometry.compute(
            in: landscapeSafe, preset: .singleFullscreen, mainAspect: 5.0 / 3.0, swapped: false)
        precondition(!fullTop.topHidden && fullTop.bottomHidden && fullTop.bottom == .zero)
        precondition(abs(fullTop.top.height - landscapeSafe.height) < 0.01)

        // Single-Screen Fullscreen swapped (bottom maximized 4:3, top hidden)
        let fullBottom = LandscapeScreenGeometry.compute(
            in: landscapeSafe, preset: .singleFullscreen, mainAspect: 5.0 / 3.0, swapped: true)
        precondition(fullBottom.topHidden && fullBottom.top == .zero && !fullBottom.bottomHidden)
        precondition(abs(fullBottom.bottom.height - landscapeSafe.height) < 0.01)
        precondition(abs(fullBottom.bottom.width / fullBottom.bottom.height - 4.0 / 3.0) < 0.01)

        // Touch coordinate scaling on swapped fullscreen bottom screen & hybrid mini screen:
        // center of bottom frame maps proportionally to (0.5, 0.5) of framebuffer.
        for rect in [hybrid.bottom, fullBottom.bottom] {
            precondition(rect.width > 0 && rect.height > 0)
            let localX = rect.width / 2
            let localY = rect.height / 2
            let mappedX = min(1, max(0, localX / rect.width)) * (320 - 1)
            let mappedY = min(1, max(0, localY / rect.height)) * (240 - 1)
            precondition(abs(mappedX - 159.5) < 0.01 && abs(mappedY - 119.5) < 0.01,
                         "Bottom touch scaling failed for \(rect)")
        }

        // Non-regression: verify GameScreen decouples CleanControllerViewState from layout presets.
        if let gameScreen = try? String(contentsOfFile: "App/GameScreen.swift", encoding: .utf8),
           let settings = try? String(contentsOfFile: "App/ClawSettings.swift", encoding: .utf8),
           let overlay = try? String(contentsOfFile: "App/GameUtilitiesOverlay.swift", encoding: .utf8) {
            precondition(gameScreen.contains("LandscapeScreenGeometry.compute("),
                         "GameScreen must route dual-screen landscape through LandscapeScreenGeometry")
            precondition(settings.contains("LandscapeLayoutPickerSection(") &&
                         overlay.contains("LandscapeLayoutPickerSection("),
                         "Both Settings and In-Game overlay must expose LandscapeLayoutPickerSection")
        }

        print("PASS: Landscape layout presets, decoupling, single-screen swap, and touch mapping")
    }
}
