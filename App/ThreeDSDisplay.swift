// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
#if canImport(os)
import os
#endif

// Single global source of truth for 3DS display preferences across Homepage
// Settings -> Graphics and In-Game Graphics. Zero means Auto for resolution
// and Off for effects; any legacy per-game overrides are cleared on migration.
struct ThreeDSDisplay: Equatable {
    static let spatialBit = 2
    static let aaBit = 4
    static let framesBit = 8
    static let scaleKey = "threeDS.internalResolution"
    static let spatialKey = "threeDS.spatial"
    static let aaKey = "threeDS.fxaa"
    static let framesKey = "threeDS.frameGeneration"
    static let frames120HzKey = "threeDS.frameGeneration120Hz"
    static let predictiveKey = "predictiveShaderCachingEnabled"

    static func predictiveCaching(in store: UserDefaults) -> Bool {
        store.object(forKey: predictiveKey) as? Bool ?? true
    }
    static let performanceHUDKey = "showGameStats"
    static let frameGen120ChangedNotification = Notification.Name("ClawFrameGen120HzChanged")
    static let resolutions = ["Auto", "1× Native (240p)", "2× (480p)", "3× (720p)", "4× (960p)"]
    private static let allDisplayKeys = [scaleKey, spatialKey, aaKey, framesKey]

    static func key(_ base: String, _ id: UUID?) -> String {
        id.map { base + "." + $0.uuidString } ?? base
    }

    // The previous manual MetalFX mode always rendered a 2× source.
    static func legacyScale(_ store: UserDefaults) -> Int {
        guard store.object(forKey: "automaticGraphicsProfile") as? Bool == false else { return 0 }
        if legacySpatial(store) == 1 { return 2 }
        let scale = store.integer(forKey: "resolution")
        return (1...4).contains(scale) ? scale : 2
    }

    static func legacySpatial(_ store: UserDefaults) -> Int {
        let manual = store.object(forKey: "automaticGraphicsProfile") as? Bool == false
        return manual && [2, 3].contains(store.object(forKey: "metalFXInput") as? Int ?? 2) ? 1 : 0
    }

    static func clearLegacyPerGameOverrides(in store: UserDefaults = .standard) {
        let prefixes = allDisplayKeys.map { $0 + "." }
        for existingKey in store.dictionaryRepresentation().keys {
            if prefixes.contains(where: { existingKey.hasPrefix($0) }) {
                store.removeObject(forKey: existingKey)
            }
        }
    }

    static func migrate(_ store: UserDefaults = .standard) {
        // Freeze legacy choices before the independent CPU control can change.
        if store.object(forKey: scaleKey) == nil { store.set(legacyScale(store), forKey: scaleKey) }
        if store.object(forKey: spatialKey) == nil { store.set(legacySpatial(store), forKey: spatialKey) }
        clearLegacyPerGameOverrides(in: store)
    }

    static func restoreRecommended(in store: UserDefaults = .standard) {
        store.set(true, forKey: "automaticGraphicsProfile")
        store.set(100, forKey: "cpuClock")
        for key in allDisplayKeys {
            store.set(0, forKey: key)
        }
        store.set(true, forKey: "asyncShaderCompilation")
        store.set(true, forKey: predictiveKey)
        store.set(false, forKey: "disableRightEyeRender")
        store.set(false, forKey: frames120HzKey)
        clearLegacyPerGameOverrides(in: store)
        NotificationCenter.default.post(name: frameGen120ChangedNotification, object: false)
    }

    let scale: Int
    let options: Int
    let requestedOptions: Int
    let allow120Hz: Bool

    init(recommended: Int, maximum: Int, spatialSupported: Bool,
         framesSupported: Bool, store: UserDefaults = .standard) {
        Self.clearLegacyPerGameOverrides(in: store)
        func choice(_ key: String, upper: Int = 1, fallback: Int = 0) -> Int {
            if let value = store.object(forKey: key) as? Int, (0...upper).contains(value) {
                return value
            }
            return fallback
        }
        let requested = choice(Self.scaleKey, upper: 4, fallback: Self.legacyScale(store))
        scale = max(1, min(maximum, 4, requested == 0 ? recommended : requested))
        let spatial = choice(Self.spatialKey, fallback: Self.legacySpatial(store)) == 1
        let fxaa = choice(Self.aaKey) == 1
        let frames = choice(Self.framesKey) == 1
        allow120Hz = store.object(forKey: Self.frames120HzKey) as? Bool ?? false
        requestedOptions = (spatial ? Self.spatialBit : 0) | (fxaa ? Self.aaBit : 0) |
            (frames ? Self.framesBit : 0)
        options = requestedOptions & (Self.aaBit | (spatialSupported ? Self.spatialBit : 0) |
            (framesSupported ? Self.framesBit : 0))
    }

    init(gameID: UUID, recommended: Int, maximum: Int, spatialSupported: Bool,
         framesSupported: Bool, store: UserDefaults = .standard) {
        self.init(recommended: recommended, maximum: maximum,
                  spatialSupported: spatialSupported, framesSupported: framesSupported, store: store)
    }

    // Describe the supported settings for this session. Transient renderer
    // status (including native-size bypass) belongs to internal diagnostics.
    static func pauseSubtitle(scale: Int, options: Int) -> String {
        var parts = ["\(scale)× (\(scale * 240)p)"]
        if options & aaBit != 0 { parts.append("FXAA") }
        if options & spatialBit != 0 { parts.append("MetalFX") }
        if options & framesBit != 0 { parts.append("Frame Gen") }
        return parts.joined(separator: " · ")
    }
}

struct DisplayRefreshTarget: Equatable {
    let minimum: Float
    let maximum: Float
    let preferred: Float
}

enum DisplayRefreshPolicy {
    static func range(
        frameGenerationEnabled: Bool,
        allow120Hz: Bool,
        externalDisplayConnected: Bool,
        screenMaximumFPS: Int,
        observedGameFPS: Double,
        thermalState: Int
    ) -> DisplayRefreshTarget {
        let cap = Float(min(60, max(30, screenMaximumFPS)))
        if thermalState >= 3 {
            return DisplayRefreshTarget(minimum: 24, maximum: cap, preferred: 30)
        }
        let thermallyLimited = thermalState >= 2
        if frameGenerationEnabled && allow120Hz && !externalDisplayConnected &&
            screenMaximumFPS >= 120 && !thermallyLimited && (observedGameFPS == 0 || observedGameFPS > 45) {
            return DisplayRefreshTarget(minimum: 80, maximum: 120, preferred: 120)
        }
        if observedGameFPS > 0 && observedGameFPS <= 45 &&
            (!frameGenerationEnabled || thermallyLimited) {
            return DisplayRefreshTarget(minimum: 24, maximum: cap, preferred: 30)
        }
        // A preferred rate alone still allows a 30 Hz link to starve
        // every other output. Respect system and external display limits.
        if frameGenerationEnabled && !thermallyLimited && !externalDisplayConnected && cap == 60 {
            return DisplayRefreshTarget(minimum: 60, maximum: 60, preferred: 60)
        }
        return DisplayRefreshTarget(minimum: min(30, cap), maximum: cap, preferred: cap)
    }
}

struct PerformanceHUDContent: Equatable {
    let wide: String
    let compact: String

    static func format3DS(
        game: Double, display: Double, generated: Double, frameGenerationEnabled: Bool,
        frameStatus: String, speedMultiplier: Int = 1
    ) -> Self {
        // A trailing sample can still include generated frames after a
        // fallback or speed change. Never put the status text in the HUD.
        let state = frameStatus.components(separatedBy: " · ").first
        guard frameGenerationEnabled, speedMultiplier == 1, generated >= 1,
              game.isFinite, display.isFinite, game > 0, display.rounded(.toNearestOrEven) > game.rounded(.toNearestOrEven),
              state == "waiting" || state == "active" else {
            return fpsOnly(game)
        }
        let source = String(format: "%.0f", game)
        let output = String(format: "%.0f", display)
        return Self(wide: "\(source) → \(output) FPS", compact: "\(source)→\(output)")
    }

    static func fpsOnly(_ fps: Double) -> Self {
        let text = String(format: "%.0f FPS", fps)
        return Self(wide: text, compact: text)
    }
}

#if canImport(CoreGraphics)
struct PerformanceHUDLayout {
    enum Placement { case bezel, ear, fallback }
    let placement: Placement
    let frame: CGRect

    init(primaryScreenRect primary: CGRect, safeArea: CGRect, allowEar: Bool = true) {
        guard !primary.isEmpty else {
            placement = .fallback
            frame = .zero
            return
        }
        let top = safeArea.isEmpty ? 0 : safeArea.minY
        let gap = primary.minY - top
        let height: CGFloat = 16
        if gap >= 20 {
            placement = .bezel
            frame = CGRect(x: primary.minX, y: top + (gap - height) / 2,
                           width: primary.width, height: height)
        } else if allowEar && top >= 44 {
            placement = .ear
            frame = CGRect(x: safeArea.minX + 18, y: (top - height) / 2,
                           width: min(96, max(0, safeArea.width / 2 - 18)), height: height)
        } else {
            placement = .fallback
            frame = CGRect(x: primary.minX + 6, y: primary.minY + 6,
                           width: min(96, max(0, primary.width - 12)),
                           height: min(height, max(0, primary.height - 12)))
        }
    }
}
#endif

enum LaunchPhase: String, CaseIterable {
    case tap
    case viewAppear
    case skinReady
    case rendererReady
    case coreBooted
    case firstFramePresented
}

final class LaunchTiming: @unchecked Sendable {
    static let shared = LaunchTiming()

    private let lock = NSLock()
    private var launchID: UUID?
    private var startTime: CFAbsoluteTime = 0
    private var milestones: [LaunchPhase: Double] = [:]
#if canImport(os)
    @available(iOS 14.0, macOS 11.0, *)
    private static let logger = Logger(subsystem: "com.claw.app", category: "LaunchTiming")
#endif

    func begin(gameID: UUID) {
        let now = CFAbsoluteTimeGetCurrent()
        lock.lock()
        launchID = gameID
        startTime = now
        milestones = [.tap: 0]
        lock.unlock()
#if canImport(os)
        if #available(iOS 14.0, macOS 11.0, *) {
            Self.logger.debug("launch begin game=\(gameID.uuidString, privacy: .public)")
        }
#endif
    }

    func mark(_ phase: LaunchPhase) {
        let now = CFAbsoluteTimeGetCurrent()
        lock.lock()
        guard launchID != nil, milestones[phase] == nil else {
            lock.unlock()
            return
        }
        let elapsedMs = max(0, (now - startTime) * 1000)
        milestones[phase] = elapsedMs
        lock.unlock()
#if canImport(os)
        if #available(iOS 14.0, macOS 11.0, *) {
            Self.logger.debug("launch phase=\(phase.rawValue, privacy: .public) elapsedMs=\(elapsedMs, format: .fixed(precision: 1))")
        }
#endif
    }

    func elapsedMilliseconds(for phase: LaunchPhase) -> Double? {
        lock.lock()
        defer { lock.unlock() }
        return milestones[phase]
    }

    func snapshot() -> [(phase: LaunchPhase, elapsedMs: Double)] {
        lock.lock()
        let copy = milestones
        lock.unlock()
        return LaunchPhase.allCases.compactMap { phase in
            copy[phase].map { (phase, $0) }
        }
    }
}
