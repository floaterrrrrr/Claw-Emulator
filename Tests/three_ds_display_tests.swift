// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

@main
struct DisplayTests {
    static func main() {
        let suite = "Claw.Display.Tests.\(UUID().uuidString)"
        guard let store = UserDefaults(suiteName: suite) else { fatalError("No fixture defaults") }
        defer { store.removePersistentDomain(forName: suite) }
        let first = UUID(), second = UUID()
        func load(_ id: UUID, max: Int = 4, support: Bool = true) -> ThreeDSDisplay {
            ThreeDSDisplay(gameID: id, recommended: 2, maximum: max,
                           spatialSupported: support, framesSupported: support, store: store)
        }
        precondition(load(first).scale == 2 && load(first).options == 0, "Fresh Auto / effects off")
        store.set(false, forKey: "automaticGraphicsProfile")
        store.set(4, forKey: "resolution")
        store.set(2, forKey: "metalFXInput")
        precondition(load(first).scale == 2 && load(first).options == 2, "Legacy spatial input")
        store.set(0, forKey: "metalFXInput")
        precondition(load(first).scale == 4, "Legacy manual scale")
        ThreeDSDisplay.migrate(store)
        store.set(true, forKey: "automaticGraphicsProfile")
        ThreeDSDisplay.migrate(store)
        precondition(load(first).scale == 4 && load(first).options == 0, "Independent CPU settings")

        for value in 0...4 {
            store.set(value, forKey: ThreeDSDisplay.scaleKey)
            precondition(load(first).scale == (value == 0 ? 2 : value), "Scale \(value) did not persist")
            precondition(load(first) == load(second), "Both games must observe the unified global resolution")
        }
        store.set(1, forKey: ThreeDSDisplay.aaKey)
        store.set(1, forKey: ThreeDSDisplay.framesKey)
        store.set(1, forKey: ThreeDSDisplay.spatialKey)
        precondition(load(first).options == 14 && load(second).options == 14, "Unified global effects")
        precondition(load(first, max: 1, support: false).options == 4, "FXAA survives unsupported MetalFX")
        precondition(load(first, max: 1).scale == 1, "Device memory limit")

        // Stale legacy per-game overrides (e.g. 2x left behind when Homepage says 4x)
        // must be cleared and never cause drift.
        store.set(4, forKey: ThreeDSDisplay.scaleKey)
        store.set(0, forKey: ThreeDSDisplay.aaKey)
        store.set(1, forKey: ThreeDSDisplay.spatialKey)
        store.set(1, forKey: ThreeDSDisplay.framesKey)
        store.set(2, forKey: ThreeDSDisplay.key(ThreeDSDisplay.scaleKey, first))
        store.set(1, forKey: ThreeDSDisplay.key(ThreeDSDisplay.aaKey, first))
        store.set(0, forKey: ThreeDSDisplay.key(ThreeDSDisplay.spatialKey, first))
        store.set(0, forKey: ThreeDSDisplay.key(ThreeDSDisplay.framesKey, first))
        let unifiedFirst = load(first)
        let unifiedSecond = load(second)
        precondition(unifiedFirst.scale == 4 && unifiedFirst.options == 10,
                     "Stale per-game override must not override Homepage 4x/effects")
        precondition(unifiedFirst == unifiedSecond, "All games must match unified global graphics")
        precondition(store.object(forKey: ThreeDSDisplay.key(ThreeDSDisplay.scaleKey, first)) == nil,
                     "Migration must remove stale per-game resolution override")
        precondition(store.object(forKey: ThreeDSDisplay.key(ThreeDSDisplay.aaKey, first)) == nil,
                     "Migration must remove stale per-game FXAA override")

        // Restoring recommended settings clears all toggles and resets global scale/effects.
        store.set(false, forKey: "automaticGraphicsProfile")
        store.set(75, forKey: "cpuClock")
        store.set(true, forKey: "disableRightEyeRender")
        precondition(ThreeDSDisplay.predictiveCaching(in: store))
        store.set(false, forKey: ThreeDSDisplay.predictiveKey)
        ThreeDSDisplay.migrate(store)
        precondition(!ThreeDSDisplay.predictiveCaching(in: store))
        store.set(false, forKey: "asyncShaderCompilation")
        ThreeDSDisplay.restoreRecommended(in: store)
        precondition(store.bool(forKey: "automaticGraphicsProfile") == true)
        precondition(store.integer(forKey: "cpuClock") == 100)
        precondition(store.bool(forKey: "disableRightEyeRender") == false)
        precondition(store.bool(forKey: "asyncShaderCompilation") == true)
        precondition(ThreeDSDisplay.predictiveCaching(in: store))
        precondition(load(first).scale == 2 && load(first).options == 0)

        precondition(ThreeDSDisplay.pauseSubtitle(scale: 4, options: 14) ==
                     "4× (960p) · FXAA · MetalFX · Frame Gen")
        precondition(ThreeDSDisplay.pauseSubtitle(scale: 1, options: 0) == "1× (240p)")
        precondition(ThreeDSDisplay.pauseSubtitle(scale: 2, options: 4) == "2× (480p) · FXAA")
        precondition(ThreeDSDisplay.pauseSubtitle(scale: 3, options: 10) ==
                     "3× (720p) · MetalFX · Frame Gen")

        if let settings = try? String(contentsOfFile: "App/ClawSettings.swift", encoding: .utf8),
           let utilities = try? String(contentsOfFile: "App/GameUtilitiesOverlay.swift", encoding: .utf8) {
            precondition(settings.contains("UnifiedGraphicsSettingsSections()"),
                         "Homepage Graphics must use UnifiedGraphicsSettingsSections")
            precondition(utilities.contains("UnifiedGraphicsSettingsSections("),
                         "In-Game Graphics must use UnifiedGraphicsSettingsSections")
            precondition(!utilities.contains("ThreeDSDisplaySettings(gameID:"),
                         "In-Game Graphics must not instantiate per-game ThreeDSDisplaySettings")
        }

        let launchID = UUID()
        LaunchTiming.shared.begin(gameID: launchID)
        LaunchTiming.shared.mark(.viewAppear)
        LaunchTiming.shared.mark(.skinReady)
        LaunchTiming.shared.mark(.rendererReady)
        LaunchTiming.shared.mark(.coreBooted)
        LaunchTiming.shared.mark(.firstFramePresented)
        let firstViewAppear = LaunchTiming.shared.elapsedMilliseconds(for: .viewAppear)
        LaunchTiming.shared.mark(.viewAppear)
        precondition(LaunchTiming.shared.elapsedMilliseconds(for: .viewAppear) == firstViewAppear,
                     "LaunchTiming.mark should keep the first timestamp per launch")
        let snapshot = LaunchTiming.shared.snapshot()
        precondition(snapshot.map(\.phase) == LaunchPhase.allCases,
                     "LaunchTiming snapshot must preserve all launch phases in order")
        for index in 1..<snapshot.count {
            precondition(snapshot[index].elapsedMs >= snapshot[index - 1].elapsedMs,
                         "LaunchTiming milestones must be monotonically non-decreasing")
        }
        LaunchTiming.shared.begin(gameID: UUID())
        precondition(LaunchTiming.shared.elapsedMilliseconds(for: .firstFramePresented) == nil,
                     "LaunchTiming.begin must reset prior launch milestones for rapid relaunch")

        if let clawApp = try? String(contentsOfFile: "App/ClawApp.swift", encoding: .utf8),
           let gameScreen = try? String(contentsOfFile: "App/GameScreen.swift", encoding: .utf8),
           let skinLayout = try? String(contentsOfFile: "App/ImportedSkinLayout.swift", encoding: .utf8),
           let metalPresentation = try? String(contentsOfFile: "Native/MetalPresentation.mm", encoding: .utf8),
           let mockCore = try? String(contentsOfFile: "Tests/FrontendHarness/MockCore.mm", encoding: .utf8) {
            precondition(clawApp.contains("Claw3DSWarmMetalPipelines()"),
                         "ClawApp must pre-warm Metal pipelines")
            precondition(!clawApp.contains("await DiskArtwork.clearLibraryCache()\n            if UIApplication"),
                         "startGame must not block launch on DiskArtwork cache clearing")
            precondition(gameScreen.contains("audioSessionReady") && gameScreen.contains("restorePollTimer"),
                         "GameScreen must skip duplicate audio activation and poll restoreDisplayReady promptly")
            precondition(skinLayout.contains("ImportedSkinSessionCache") &&
                         skinLayout.contains("didReceiveMemoryWarningNotification") &&
                         skinLayout.contains("ImportedSkinStore.didChangeNotification"),
                         "ImportedSkinLayout must cache decoded skins and evict on memory warning/store change")
            precondition(metalPresentation.contains("SharedMetalContext") &&
                         metalPresentation.contains("WarmMetalPresentation()"),
                         "MetalPresentation must share compiled compute pipelines")
            precondition(mockCore.contains("Claw3DSWarmMetalPipelines()"),
                         "MockCore must stub Claw3DSWarmMetalPipelines for UI harness builds")
        }

        if let settings = try? String(contentsOfFile: "App/ClawSettings.swift", encoding: .utf8),
           let utilities = try? String(contentsOfFile: "App/GameUtilitiesOverlay.swift", encoding: .utf8) {
            precondition(settings.contains("performanceHUDToggle") &&
                         !settings.contains("Toggle(\"Show performance\""),
                         "ClawSettings must expose a single unified Performance HUD toggle")
            precondition(utilities.contains("Text(model.graphics)"), "Pause header must show pipeline details")
            precondition(utilities.contains("onPerformanceHUDChanged") &&
                         !utilities.contains("Toggle(\"Show performance\""),
                         "GameUtilitiesOverlay must sync Performance HUD through UnifiedGraphicsSettingsSections without duplicates")
        }

        func checkHUD(_ content: PerformanceHUDContent, _ wide: String, _ compact: String) {
            precondition(content.wide == wide && content.compact == compact,
                         "Unexpected live HUD: \(content)")
        }
        func stats(_ game: Double, _ display: Double, _ status: String,
                   speed: Int = 1) -> PerformanceHUDContent {
            PerformanceHUDContent.format3DS(
                game: game, display: display, generated: display - game,
                frameGenerationEnabled: status != "off", frameStatus: status, speedMultiplier: speed
            )
        }
        // A positive number of presented midpoints does not by itself
        // establish a net FPS gain. The UI compares the displayed numbers.
        for output in [11.0, 20, 26, 30, 30.2] {
            checkHUD(.format3DS(game: 30, display: output, generated: 7,
                                frameGenerationEnabled: true, frameStatus: "active"), "30 FPS", "30 FPS")
        }
        checkHUD(.format3DS(game: 30, display: 60, generated: 0,
                            frameGenerationEnabled: true, frameStatus: "waiting"), "30 FPS", "30 FPS")
        checkHUD(stats(30, 60, "waiting"), "30 → 60 FPS", "30→60")
        checkHUD(stats(60, 120, "active"), "60 → 120 FPS", "60→120")
        checkHUD(stats(60, 72, "waiting · 800x480 · midpoint GPU 3.1ms"), "60 → 72 FPS", "60→72")
        checkHUD(stats(60, 120, "active · 640x384 · last gap 80ms"), "60 → 120 FPS", "60→120")
        for cause in ["native 60", "init", "60Hz cap", "gpu 9.4ms", "stall", "unsupported",
                      "history gap", "history gap 80ms", "scene-cut", "paused", "fallback: drawable"] {
            checkHUD(stats(60, 60, cause), "60 FPS", "60 FPS")
            checkHUD(stats(60, 120, cause + " · 640x384"), "60 FPS", "60 FPS")
            checkHUD(stats(30, 60, cause), "30 FPS", "30 FPS")
        }
        precondition(DisplayRefreshPolicy.range(
            frameGenerationEnabled: true, allow120Hz: true, externalDisplayConnected: false,
            screenMaximumFPS: 120, observedGameFPS: 0, thermalState: 0
        ) == DisplayRefreshTarget(minimum: 80, maximum: 120, preferred: 120),
        "Request ProMotion before the first FPS sample")
        checkHUD(stats(60, 60, "off"), "60 FPS", "60 FPS")
        checkHUD(stats(29.97, 29.97, "off"), "30 FPS", "30 FPS")
        checkHUD(stats(60, 120, "active", speed: 4), "60 FPS", "60 FPS")
        checkHUD(stats(60, 60, "off", speed: 2), "60 FPS", "60 FPS")
        checkHUD(.fpsOnly(59.94), "60 FPS", "60 FPS")
        checkHUD(.fpsOnly(120), "120 FPS", "120 FPS")

        let portraitSafe = CGRect(x: 0, y: 59, width: 393, height: 759)
        for gap in [CGFloat(20), 75] {
            let primary = CGRect(x: 30, y: portraitSafe.minY + gap, width: 300, height: 180)
            let bezel = PerformanceHUDLayout(primaryScreenRect: primary, safeArea: portraitSafe)
            precondition(bezel.placement == .bezel && bezel.frame.midX == primary.midX)
            precondition(bezel.frame.midY == portraitSafe.minY + gap / 2)
            precondition(bezel.frame.minY >= portraitSafe.minY && bezel.frame.maxY <= primary.minY)
        }
        for top in [CGFloat(44), 59] {
            let safe = CGRect(x: 0, y: top, width: 393, height: 759)
            for y in [0, top, top + 19] {
                let primary = CGRect(x: 0, y: y, width: 393, height: 236)
                let ear = PerformanceHUDLayout(primaryScreenRect: primary, safeArea: safe)
                precondition(ear.placement == .ear && ear.frame.minX == 18 && ear.frame.width <= 96)
                precondition(ear.frame.midY == top / 2 && ear.frame.maxY <= top)
            }
        }
        let landscape = CGRect(x: 0, y: 0, width: 852, height: 393)
        let fallback = PerformanceHUDLayout(primaryScreenRect: landscape,
                                            safeArea: CGRect(x: 59, y: 0, width: 734, height: 372))
        precondition(fallback.placement == .fallback && landscape.contains(fallback.frame))
        precondition(fallback.frame.origin == CGPoint(x: 6, y: 6))
        let tv = PerformanceHUDLayout(primaryScreenRect: portraitSafe, safeArea: portraitSafe, allowEar: false)
        precondition(tv.placement == .fallback && tv.frame.minY == portraitSafe.minY + 6)
        let small = CGRect(x: 20, y: 40, width: 80, height: 48)
        let inset = PerformanceHUDLayout(primaryScreenRect: small, safeArea: small)
        precondition(inset.frame.width == 68 && inset.frame.origin == CGPoint(x: 26, y: 46))

        if let gameScreen = try? String(contentsOfFile: "App/GameScreen.swift", encoding: .utf8) {
            precondition(gameScreen.contains("PerformanceHUDOverlay") &&
                         gameScreen.contains("PerformanceHUDLayout(primaryScreenRect:") &&
                         gameScreen.contains(".allowsHitTesting(false)"),
                         "GameScreen must render the noninteractive bezel-first PerformanceHUDOverlay")
            precondition(gameScreen.contains("link?.isPaused = true") &&
                         gameScreen.contains("Claw3DSSetFrameGeneration120Hz") &&
                         gameScreen.contains("Claw3DSConsumePhaseResyncRequest()") &&
                         gameScreen.contains("resumeEffectsIfNeeded()") &&
                         !gameScreen.contains("var refreshDiagnostics") &&
                         gameScreen.contains("skinPrepTask?.cancel()"),
                         "GameScreen must pause display links on pause, wire 120 Hz toggle and phase resync live, omit dead refreshDiagnostics, and cancel skin tasks on teardown")
        }

        if let settings = try? String(contentsOfFile: "App/ClawSettings.swift", encoding: .utf8) {
            precondition(settings.contains("allow120HzFrameGen") &&
                         settings.contains("Claw3DSSetPredictiveShaderCaching(true)") &&
                         settings.contains("Claw3DSSetFrameGeneration120Hz(false)"),
                         "ClawSettings must expose allow120HzFrameGen and reset predictive caching and 120 Hz in restoreRecommended")
        }
        if let retro = try? String(contentsOfFile: "Native/Retro/RetroCore.mm", encoding: .utf8) {
            precondition(retro.contains("link.paused = shouldPause") && retro.contains("display.paused = YES"),
                         "RetroCore must pause CAMetalDisplayLink while gameplay or presentation is paused")
        }
        if let worker = try? String(contentsOfFile: "ThirdParty/Cytrus/include/common/thread_worker.h", encoding: .utf8) {
            precondition(worker.contains("QOS_CLASS_UTILITY"),
                         "StatefulThreadWorker must keep background shader/pipeline workers at utility QoS on Apple")
        }

        let defaultDisplay = load(first)
        precondition(!defaultDisplay.allow120Hz, "Allow 120 Hz must default to false")
        store.set(true, forKey: ThreeDSDisplay.frames120HzKey)
        precondition(load(first).allow120Hz, "ThreeDSDisplay must read frames120HzKey")
        ThreeDSDisplay.restoreRecommended(in: store)
        precondition(!load(first).allow120Hz, "restoreRecommended must reset allow120Hz to false")

        precondition(DisplayRefreshPolicy.range(
            frameGenerationEnabled: false, allow120Hz: false, externalDisplayConnected: false,
            screenMaximumFPS: 120, observedGameFPS: 30, thermalState: 0
        ) == DisplayRefreshTarget(minimum: 24, maximum: 60, preferred: 30),
        "Steady 30 FPS with Frame Gen OFF should target 30 Hz")

        for rate in [18.0, 23, 26, 30, 31] {
            for allow in [false, true] {
                let target = DisplayRefreshPolicy.range(
                    frameGenerationEnabled: true, allow120Hz: allow, externalDisplayConnected: false,
                    screenMaximumFPS: 120, observedGameFPS: rate, thermalState: 0)
                precondition(target.minimum == 60 && target.preferred == 60 && target.maximum == 60)
            }
        }

        precondition(DisplayRefreshPolicy.range(
            frameGenerationEnabled: true, allow120Hz: true, externalDisplayConnected: false,
            screenMaximumFPS: 120, observedGameFPS: 30, thermalState: 0
        ) == DisplayRefreshTarget(minimum: 60, maximum: 60, preferred: 60),
        "30->60 Frame Gen should stay at 60 Hz even when Allow 120 Hz is ON")

        precondition(DisplayRefreshPolicy.range(
            frameGenerationEnabled: true, allow120Hz: false, externalDisplayConnected: false,
            screenMaximumFPS: 120, observedGameFPS: 60, thermalState: 0
        ) == DisplayRefreshTarget(minimum: 60, maximum: 60, preferred: 60),
        "60 FPS with Allow 120 Hz OFF must cap at 60 Hz")

        precondition(DisplayRefreshPolicy.range(
            frameGenerationEnabled: true, allow120Hz: true, externalDisplayConnected: false,
            screenMaximumFPS: 120, observedGameFPS: 60, thermalState: 0
        ) == DisplayRefreshTarget(minimum: 80, maximum: 120, preferred: 120),
        "60 FPS with Allow 120 Hz ON on ProMotion handset should request 120 Hz")

        precondition(DisplayRefreshPolicy.range(
            frameGenerationEnabled: true, allow120Hz: true, externalDisplayConnected: true,
            screenMaximumFPS: 120, observedGameFPS: 60, thermalState: 0
        ) == DisplayRefreshTarget(minimum: 30, maximum: 60, preferred: 60),
        "External TV must clamp 120 Hz back to 60 Hz")

        precondition(DisplayRefreshPolicy.range(
            frameGenerationEnabled: true, allow120Hz: true, externalDisplayConnected: false,
            screenMaximumFPS: 60, observedGameFPS: 60, thermalState: 0
        ) == DisplayRefreshTarget(minimum: 60, maximum: 60, preferred: 60),
        "60 Hz display must clamp Allow 120 Hz to 60 Hz")

        precondition(DisplayRefreshPolicy.range(
            frameGenerationEnabled: true, allow120Hz: true, externalDisplayConnected: false,
            screenMaximumFPS: 120, observedGameFPS: 60, thermalState: 2
        ) == DisplayRefreshTarget(minimum: 30, maximum: 60, preferred: 60),
        "Serious thermal state must drop 120 Hz back to 60 Hz")

        precondition(DisplayRefreshPolicy.range(
            frameGenerationEnabled: true, allow120Hz: true, externalDisplayConnected: false,
            screenMaximumFPS: 120, observedGameFPS: 60, thermalState: 1
        ) == DisplayRefreshTarget(minimum: 80, maximum: 120, preferred: 120),
        "Fair thermal state should allow 120 Hz resume when opted in")

        precondition(DisplayRefreshPolicy.range(
            frameGenerationEnabled: true, allow120Hz: true, externalDisplayConnected: false,
            screenMaximumFPS: 120, observedGameFPS: 60, thermalState: 3
        ) == DisplayRefreshTarget(minimum: 24, maximum: 60, preferred: 30),
        "Critical thermal state must drop to 30 Hz")

        print("PASS: Unified 3DS display persistence, legacy cleanup, single source of truth, HUD metrics, launch timing and cache checks")
    }
}
