// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import Combine
import ImageIO
import GameController
import Metal
import MetalKit
import QuartzCore
import SwiftUI
import UIKit

struct GameScreen: UIViewControllerRepresentable {
    let game: Game
    let resolution: Int
    let cpuClock: Int
    let asyncShaders: Bool
    let displayOptions: Int
    var initialStateSlot: Int? = nil
    var onLoaded: ((UInt64) -> Void)? = nil
    var onCoreMemoryReady: (@MainActor (UInt64) -> Void)? = nil
    var onPlaytime: ((TimeInterval) -> Void)? = nil
    var skipAutoResume = false
    let onExit: () -> Void
    func makeUIViewController(context: Context) -> GameController {
        GameController(game: game, resolution: resolution, cpuClock: cpuClock,
                       asyncShaders: asyncShaders, displayOptions: displayOptions, initialStateSlot: initialStateSlot,
                       onLoaded: onLoaded, onCoreMemoryReady: onCoreMemoryReady,
                       onPlaytime: onPlaytime, skipAutoResume: skipAutoResume, onExit: onExit)
    }
    func updateUIViewController(_ controller: GameController, context: Context) {}
    static func dismantleUIViewController(_ controller: GameController, coordinator: ()) {
        controller.stopForRemoval()
    }
}

final class MetalScreen: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }
    private let retroSurface: MTKView?
    var metalLayer: CAMetalLayer { (retroSurface?.layer ?? layer) as! CAMetalLayer }
    let nativeSize: CGSize
    var touch: ((CGPoint, Bool) -> Void)?
    private weak var trackedTouch: UITouch?
    private var effects: CAMetalLayer?
    private var link: CADisplayLink?
    private var runningEffects = false
    private var highRefresh = false
    private var allow120Hz = false
    private var externalDisplayConnected = false
    private var observedGameFPS: Double = 0
    private var lastTargetRefresh: DisplayRefreshTarget?
    private var powerLimited = false
    private var cappedSince: CFTimeInterval?
    private var effectsSuspended = false
    private var linkStarted: CFTimeInterval = 0
    private var linkHz = 0
    private static let unlocked = Bundle.main.object(
        forInfoDictionaryKey: "CADisableMinimumFrameDurationOnPhone"
    ) as? Bool == true

    func displayReason(_ reason: String) -> String {
        if reason == "native 60" && externalDisplayConnected { return "external" }
        guard reason == "refresh cap" else { return reason }
        if !Self.unlocked { return "plist off" }
        if let screen = window?.windowScene?.screen, screen.maximumFramesPerSecond < 120 {
            return "\(screen.maximumFramesPerSecond)Hz max"
        }
        if lastTargetRefresh?.preferred != 120 { return "60Hz request" }
        return linkHz >= 110 ? "refresh change" : "\(linkHz)Hz cap"
    }

    func configureFrameGenRefresh(allow120Hz: Bool, externalDisplay: Bool) {
        self.allow120Hz = allow120Hz
        self.externalDisplayConnected = externalDisplay
        let thermal = max(Int(ProcessInfo.processInfo.thermalState.rawValue), Int(Claw3DSAppliedThermalState()))
        updateDisplayPacing(gameFPS: observedGameFPS, thermalState: thermal)
    }

    func updateDisplayPacing(gameFPS: Double, thermalState: Int) {
        // The HUD counts a trailing second. A partial first sample from a
        // 60 FPS game must not immediately demote the initial 120 Hz probe.
        if gameFPS > 0 && (gameFPS > 45 || CACurrentMediaTime() - linkStarted >= 1) {
            observedGameFPS = gameFPS
        }
        guard let clock = link, let screen = window?.windowScene?.screen else { return }
        let target = DisplayRefreshPolicy.range(
            frameGenerationEnabled: highRefresh,
            allow120Hz: allow120Hz && Self.unlocked && !ProcessInfo.processInfo.isLowPowerModeEnabled,
            externalDisplayConnected: externalDisplayConnected,
            screenMaximumFPS: screen.maximumFramesPerSecond,
            observedGameFPS: observedGameFPS,
            thermalState: thermalState
        )
        guard target != lastTargetRefresh else { return }
        let previous = lastTargetRefresh
        lastTargetRefresh = target
        clock.preferredFrameRateRange = target.preferred >= 120
            ? CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
            : CAFrameRateRange(minimum: target.minimum, maximum: target.maximum, preferred: target.preferred)
        if let previous, (previous.preferred >= 120) != (target.preferred >= 120) {
            Claw3DSResetDisplay()
        }
    }

    func installEffects(generateFrames: Bool) {
        guard let device = metalLayer.device else { return }
        let output = CAMetalLayer()
        output.device = device
        output.pixelFormat = .bgra8Unorm
        output.framebufferOnly = false
        output.presentsWithTransaction = false
        output.allowsNextDrawableTimeout = true
        output.maximumDrawableCount = 3
        output.isOpaque = true
        output.isHidden = true
        layer.addSublayer(output)
        effects = output
        highRefresh = generateFrames
    }

    private func resizeEffects() {
        guard let effects, !bounds.isEmpty else { return }
        let scale = window?.windowScene?.screen.nativeScale ?? contentScaleFactor
        let pixels = CGSize(width: (bounds.width * scale).rounded(),
                            height: (bounds.height * scale).rounded())
        guard effects.frame != bounds || effects.drawableSize != pixels || effects.contentsScale != scale else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if effects.frame != bounds { effects.frame = bounds }
        if effects.drawableSize != pixels {
            effects.isHidden = true
            effects.contentsScale = scale
            effects.drawableSize = pixels
            // The renderer compares actual texture sizes. Rotating the
            // viewport need not clear the guest clock or rebuild MetalFX.
            if link != nil {
                lastTargetRefresh = nil
                linkStarted = CACurrentMediaTime()
                observedGameFPS = 0
                let heat = max(Int(ProcessInfo.processInfo.thermalState.rawValue), Int(Claw3DSAppliedThermalState()))
                updateDisplayPacing(gameFPS: 0, thermalState: heat)
            }
        } else if effects.contentsScale != scale {
            effects.contentsScale = scale
        }
        CATransaction.commit()
    }

    func runEffects(_ active: Bool, preserveObservedFPS: Bool = false) {
        guard let effects else { return }
        runningEffects = active
        link?.isPaused = true
        link?.invalidate()
        link = nil
        lastTargetRefresh = nil
        effects.isHidden = true
        Claw3DSResetDisplay()
        guard active, let screen = window?.windowScene?.screen else { return }
        resizeEffects()
        guard let clock = screen.displayLink(withTarget: self, selector: #selector(displayTick(_:))) else { return }
        let thermal = max(Int(ProcessInfo.processInfo.thermalState.rawValue), Int(Claw3DSAppliedThermalState()))
        link = clock
        powerLimited = ProcessInfo.processInfo.isLowPowerModeEnabled
        cappedSince = nil
        effectsSuspended = false
        linkStarted = CACurrentMediaTime()
        if !preserveObservedFPS { observedGameFPS = 0 }
        linkHz = 0
        // Set the range on the layer's own screen before the first callback.
        updateDisplayPacing(gameFPS: 0, thermalState: thermal)
        clock.isPaused = false
        clock.add(to: .main, forMode: .common)
    }

    func resumeEffectsIfNeeded() {
        guard runningEffects, link?.isPaused == true else { return }
        runEffects(true, preserveObservedFPS: true)
    }

    @objc private func displayTick(_ clock: CADisplayLink) {
        guard let effects else { return }
        if UIApplication.shared.applicationState != .active {
            clock.isPaused = true
            if !effectsSuspended {
                Claw3DSResetDisplay()
                effectsSuspended = true
            }
            effects.isHidden = true
            return
        }
        let active = ProcessInfo.processInfo.thermalState.rawValue < 2 && Claw3DSAppliedThermalState() < 2
        if !active && !effectsSuspended { Claw3DSResetDisplay() }
        if active && Claw3DSConsumePhaseResyncRequest() {
            runEffects(true, preserveObservedFPS: true)
            return
        }
        let period = clock.targetTimestamp - clock.timestamp
        if period > 0 { linkHz = Int((1 / period).rounded()) }
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        let returning = active && effectsSuspended
        effectsSuspended = !active
        // System policy can change the effective link without changing our
        // cached preferred range. Retry a sustained cap, never a single late tick.
        if active && !lowPower && lastTargetRefresh?.preferred == 120 && linkHz < 110 {
            if cappedSince == nil { cappedSince = clock.timestamp }
        } else {
            cappedSince = nil
        }
        let retry = cappedSince.map { clock.timestamp - $0 >= 2 } ?? false
        if Claw3DSConsumeRefreshRequest() || returning || lowPower != powerLimited || retry {
            powerLimited = lowPower
            cappedSince = nil
            lastTargetRefresh = nil
            if active && !lowPower {
                observedGameFPS = 0
                linkStarted = clock.timestamp
            }
            let heat = max(Int(ProcessInfo.processInfo.thermalState.rawValue), Int(Claw3DSAppliedThermalState()))
            updateDisplayPacing(gameFPS: 0, thermalState: heat)
        }
        let ready = active && Claw3DSDisplayTick(Unmanaged.passUnretained(effects).toOpaque(),
            clock.targetTimestamp, period)
        if effects.isHidden == ready { effects.isHidden = !ready }
    }

    init(width: Int, scale: Int, height: Int = 240, framebufferOnly: Bool = false) {
        let presentationScale = Int(Claw3DSPresentationScale(Int32(scale)))
        nativeSize = CGSize(width: width * presentationScale, height: height * presentationScale)
        let device = MTLCreateSystemDefaultDevice()
        retroSurface = framebufferOnly ? MTKView(frame: .zero, device: device) : nil
        super.init(frame: .zero)
        backgroundColor = .black
        if let retroSurface {
            // The existing native display link owns frame pacing and drawables.
            retroSurface.isPaused = true
            retroSurface.enableSetNeedsDisplay = false
            retroSurface.autoResizeDrawable = false
            retroSurface.isUserInteractionEnabled = false
            addSubview(retroSurface)
        }
        metalLayer.device = device
        metalLayer.pixelFormat = .bgra8Unorm
        // 3DS needs swapchain blits. Retro cores use the drawable only as a
        // render target, allowing Metal's framebuffer-only optimizations.
        metalLayer.framebufferOnly = framebufferOnly
        metalLayer.maximumDrawableCount = 2
        metalLayer.allowsNextDrawableTimeout = true
        metalLayer.presentsWithTransaction = false
        metalLayer.isOpaque = true
        contentScaleFactor = max(traitCollection.displayScale, 1)
        metalLayer.contentsScale = contentScaleFactor
        metalLayer.magnificationFilter = .nearest
        // The compositor may downsample to the physical screen. Keep linear
        // minification to avoid aliasing, while preserving pixel edges on enlargement.
        metalLayer.minificationFilter = .linear
        metalLayer.drawableSize = nativeSize
        isMultipleTouchEnabled = false
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    override func layoutSubviews() {
        super.layoutSubviews()
        if let retroSurface, retroSurface.frame != bounds { retroSurface.frame = bounds }
        resizeEffects()
        // Preserve the selected render resolution; never shrink 4x to 3x here.
        if metalLayer.drawableSize != nativeSize { metalLayer.drawableSize = nativeSize }
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        synchronizeBackingScale(window)
        if runningEffects { runEffects(true) }
    }
    func synchronizeBackingScale(_ destination: UIWindow?) {
        let scale = max(destination?.traitCollection.displayScale ?? traitCollection.displayScale, 1)
        if contentScaleFactor != scale { contentScaleFactor = scale }
        if let retroSurface, retroSurface.contentScaleFactor != scale { retroSurface.contentScaleFactor = scale }
        if metalLayer.contentsScale != scale { metalLayer.contentsScale = scale }
        if metalLayer.drawableSize != nativeSize { metalLayer.drawableSize = nativeSize }
        resizeEffects()
    }
    func cancelTouch() { trackedTouch = nil }
    private func send(_ value: UITouch, down: Bool) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let point = value.location(in: self)
        let mapped = Claw3DSMapTouch(Float(point.x), Float(point.y), Float(bounds.width), Float(bounds.height),
                                 Int32(nativeSize.width), Int32(nativeSize.height))
        guard mapped.x >= 0, mapped.y >= 0 else { return }
        touch?(CGPoint(x: CGFloat(mapped.x), y: CGFloat(mapped.y)), down)
    }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard trackedTouch == nil, let first = touches.first else { return }
        trackedTouch = first
        send(first, down: true)
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let trackedTouch, touches.contains(trackedTouch) { send(trackedTouch, down: true) }
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let trackedTouch, touches.contains(trackedTouch) {
            send(trackedTouch, down: false)
            self.trackedTouch = nil
        }
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        touch?(.zero, false)
        trackedTouch = nil
    }
}

// Empty overlay space lets touches reach the lower display.
private final class ControlsCanvas: UIView {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        subviews.contains { !$0.isHidden && $0.alpha > 0.01 && $0.isUserInteractionEnabled &&
            $0.point(inside: convert(point, to: $0), with: event) }
    }
}

private final class GameContainerView: UIView {
    private(set) var foldGeometry = FoldGeometry.none

    override func updateConstraints() {
        if #available(iOS 27.1, *) {
            let divisions = reservedRegions(kind: .division, options: .includeInactive)
            let occlusions = reservedRegions(kind: .occlusion).map(\.frame)
            if let region = divisions.first, !region.frame.isNull,
               region.frame.minX.isFinite, region.frame.minY.isFinite,
               region.frame.width.isFinite, region.frame.height.isFinite,
               region.frame.width > 0 || region.frame.height > 0 {
                foldGeometry = FoldGeometry(
                    division: region.frame,
                    isFoldActive: region.isActive,
                    isHorizontalFold: region.frame.width >= region.frame.height,
                    occlusions: occlusions)
            } else {
                foldGeometry = FoldGeometry(occlusions: occlusions)
            }
            setNeedsLayout()
        }
        super.updateConstraints()
    }
}

final class PerformanceHUDOverlay: UIView {
    private var hosted: (UIView & UIContentView)?
    private var lastText: String?
    private var lastPlacement: PerformanceHUDLayout.Placement?
    var content: PerformanceHUDContent?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityIdentifier = "performanceHUD"
    }

    required init?(coder: NSCoder) { nil }

    func place(primaryScreenRect: CGRect, safeArea: CGRect, allowEar: Bool = true) {
        let layout = PerformanceHUDLayout(primaryScreenRect: primaryScreenRect,
                                          safeArea: safeArea, allowEar: allowEar)
        if frame != layout.frame { frame = layout.frame }
        guard let content else { return }
        let bezel = layout.placement == .bezel
        let text = bezel ? content.wide : content.compact
        guard text != lastText || layout.placement != lastPlacement else { return }
        lastText = text
        lastPlacement = layout.placement

        let shadowOpacity: Double = bezel ? 0 : (layout.placement == .ear ? 0.5 : 1)
        let configuration = UIHostingConfiguration {
            Text(verbatim: text)
                .font(.system(size: bezel ? 11 : 10, weight: bezel ? .medium : .semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .foregroundStyle(.white.opacity(bezel ? 0.82 : 1))
                .shadow(color: .black.opacity(shadowOpacity), radius: 1, y: 0.5)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: bezel ? .center : .leading)
                .allowsHitTesting(false)
        }.margins(.all, 0)
        if let hosted {
            hosted.configuration = configuration
        } else {
            let label = configuration.makeContentView()
            label.frame = bounds
            label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(label)
            hosted = label
        }
    }
}

private final class GameMenuHost: UIHostingController<GameUtilitiesOverlay> {
    var orientationMask: UIInterfaceOrientationMask = .allButUpsideDown
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { orientationMask }
    override var prefersStatusBarHidden: Bool { true }
    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }
}

final class GameController: UIViewController, UIAdaptivePresentationControllerDelegate, UIGestureRecognizerDelegate {
    private let game: Game
    private let engine: GameEngine
    private let resolution: Int, cpuClock: Int
    private let asyncShaders: Bool
    private let displayOptions: Int
    private let onExit: () -> Void
    private let initialStateSlot: Int?
    private let memoryLifecycle: CoreMemoryLifecycle
    private let onLoaded: ((UInt64) -> Void)?
    private let onPlaytime: ((TimeInterval) -> Void)?
    private let skipAutoResume: Bool
    private var playtimeClock = PlaytimeClock()
    // All controllers share the queue so a replacement cannot load before teardown finishes.
    private static let coreWorker = DispatchQueue(label: "claw.core", qos: .userInitiated)
    private static var activeFrontend: UUID?
    private static var originalIdleSetting: Bool?
    private let frontendID = UUID()
    private let worker = GameController.coreWorker
    private let audioActivation = AudioActivation()
    private let top: MetalScreen, bottom: MetalScreen
    private var externalHost: ExternalDisplayHost?
    private var displayRoute = ExternalDisplayRoute.handset
    private var displayHandoff: Task<Void, Never>?
    private let controllerDeckShade = UIView()
    private var handsetGameFrame = CGRect.zero
    @available(iOS 27.0, *)
    private var displayAccessory: UISceneAccessoryRegistration? {
        get { displayAccessoryStorage as? UISceneAccessoryRegistration }
        set { displayAccessoryStorage = newValue }
    }
    private var displayAccessoryStorage: Any?
    private let status = UILabel()
    private let performanceHUD = PerformanceHUDOverlay()
    private let pauseNotice = UIButton(type: .system)
    private let restoreCurtain = UIView()
    private let restorePicture = UIImageView()
    private let restoreSpinner = UIActivityIndicatorView(style: .medium)
    private let restoreRecovery = UIButton(type: .system)
    private let restoreBottomVeil = UIView()
    private var restoringDisplay = false
    private var curtainTicket = 0
    private var curtainStarted: TimeInterval = 0
    private var curtainSlot = 0
    private var curtainTitle: UInt64 = 0
    private let gear = UIButton(type: .system)
    private let editControlsShortcut = UIButton(type: .system)
    private var returnToGameplayAfterControlEditing = false
    private let inputArea = ControlsCanvas()
    private lazy var skin: ControllerSkin? = {
        guard let skin = ControllerSkin.bundled,
              UIImage(named: skin.background) != nil,
              skin.controls.allSatisfy({ UIImage(named: $0.asset) != nil }) else { return nil }
        return skin
    }()
    private let skinArtwork = UIImageView()
    private var skinArtworkAvailable = false
    private var lastArtworkScale: CGFloat = 0
    private var importedSkins: [String: ImportedSkinSession] = [:]
    private var minimalFloatingOrientations: Set<String> = []
    private var importedSkinsDisplayForm: SkinDisplayForm?
    private var importedSkinsRequestedDisplayForm: SkinDisplayForm?
    private var importedSkinsGeneration = 0
    private var importedSkinsLoading = false
    private var skinPrepTask: Task<Void, Never>?
    private var currentFold = FoldGeometry.none
    private struct DuplicateSkinControl: Equatable {
        let key: String
        let frame: CGRect
        let source: String
        let digital: Bool
        let asset: String?
        let ordinal: Int
    }
    private var duplicateControls: [UIView] = []
    private var lastDuplicateDescriptors: [DuplicateSkinControl] = []
    private var duplicatesVisible = false
    private var lastSkinLayout: ControllerSkinLayout?
    private var lastSkinOpacity = -1.0
    // Read preferences at launch/settings changes, never in the render loop.
    private var handheldConfiguration: HandheldControlsConfiguration?
    private var usingHandheldOverlay = false
    private var lastHandheldFrames: [HandheldControl: CGRect] = [:]
    private var comboButtons: [String: HeldButton] = [:]
    private var lastCombos: [HandheldCombo] = []
    private var controlsEditorHost: UIHostingController<HandheldControlsEditor>?
    private let quickSave = UIButton(type: .custom)
    private let quickLoad = UIButton(type: .custom)
    private let circle = CirclePad()
    private let dpad = DirectionPad()
    private let face = FaceButtons()
    private lazy var leftShoulder = button("L", .l)
    private lazy var rightShoulder = button("R", .r)
    private lazy var selectButton = button("Select", .select)
    private lazy var startButton = button("Start", .start)
    private let utilities: GameUtilitiesModel
    // Latched at construction: preference changes need a new session.
    private let hardcorePolicy: RetroAchievementsSessionPolicy
    private var menuHost: GameMenuHost? {
        didSet { viewIfLoaded?.setNeedsLayout() } // The pause notice depends on it.
    }
    private var importedDigitalStick = false
    private var lastImportedDigitalStick = false
    private var resumeAfterMenu = false
    // Paused by the system rather than the player, so nothing else will resume it.
    private var interrupted = false
    private var saveAndLeave = false
    private static let sharedStateStore = SaveStateStore(directory: DiskStore.coreDirectory.appendingPathComponent("save_states"))
    private let stateStore = GameController.sharedStateStore
    private var titleID: UInt64 = 0
    private var pendingSlot = 1
    private var pendingName = ""
    private var stateRequestPending = false
    private var continueAfterRestore = false
    private var checkingPreviousSession = true
    private var previousSession: SaveEntry?
    private static var autosaveInterval: Double {
#if CLAW_FRONTEND_FIXTURE
        return ProcessInfo.processInfo.arguments.contains("--test-autosave") ? 2 :
            Double(min(10, max(1, UserDefaults.standard.object(forKey: "autosaveMinutes") as? Int ?? 5))) * 60
#else
        return Double(min(10, max(1, UserDefaults.standard.object(forKey: "autosaveMinutes") as? Int ?? 5))) * 60
#endif
    }
    private var nextAutosave = ProcessInfo.processInfo.systemUptime + GameController.autosaveInterval
    private var schedulingAutosave = false
    private var nextMemoryHeadroomCheck: TimeInterval = 0
    private let performanceLog = PerformanceLog()
    private var requestedOrientation = GameplayOrientation.automatic
    private var lastLayoutSize = CGSize.zero
    private var observers: [NSObjectProtocol] = []
    private var controllers: [GCController] = []
    private var controllerReleaseRequired: Set<ObjectIdentifier> = []
    private var swapShortcutHeld: Set<ObjectIdentifier> = []
    private var controllerHintHost: UIHostingController<ConsoleControllerHints>?
    private var controllerHintFadeTask: Task<Void, Never>?
    private var achievementToastHost: UIHostingController<AccentedAchievementToast>?
    private var achievementToastObserver: AnyCancellable?
    private var cleanControllerView: CleanControllerViewState {
        CleanControllerViewState(hideControlsWithController: utilities.hideControlsWithController,
                                 controllerConnected: !controllers.isEmpty,
                                 externalDisplayConnected: displayRoute.usesTV)
    }
    private var timer: Timer?
    private var restorePollTimer: Timer?
    private var lastGraphicsScale = -1
    private var audioSessionReady = false
    private var held = HeldInputUnion<PadKey>()
    private var analogInputs: [String: (x: Float, y: Float)] = [:]
    private var analogOrder: [String] = []
    private var inputLocked: Bool { displayHandoff != nil || restoringDisplay || (utilities.busy && pendingSlot < 9) }
    private var started = false, loaded = false, paused = false, stopping = false
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        switch utilities.orientation {
        case .automatic: return .allButUpsideDown
        case .landscape: return .landscape
        case .portrait: return .portrait
        }
    }
    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation {
        switch utilities.orientation {
        case .landscape: return .landscapeRight
        case .portrait: return .portrait
        case .automatic: return view.window?.windowScene?.interfaceOrientation ?? .portrait
        }
    }
    override var prefersHomeIndicatorAutoHidden: Bool { false }
    override var prefersStatusBarHidden: Bool { true }
    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    init(game: Game, resolution: Int, cpuClock: Int, asyncShaders: Bool,
         displayOptions: Int, initialStateSlot: Int? = nil, onLoaded: ((UInt64) -> Void)? = nil,
         onCoreMemoryReady: (@MainActor (UInt64) -> Void)? = nil,
         onPlaytime: ((TimeInterval) -> Void)? = nil, skipAutoResume: Bool = false, onExit: @escaping () -> Void) {
        self.game = game
        self.engine = GameEngine(game: game)
        handheldConfiguration = game.platform.hasHandheldOverlay ? .load(system: game.platform) : nil
        let scale = game.platform == .threeDS ? min(Int(Claw3DSMaximumResolution()), Int(Claw3DSResolutionScale(Int32(resolution)))) : 1
        self.resolution = scale
        self.cpuClock = min(max(cpuClock, 50), 100)
        self.asyncShaders = asyncShaders
        let selectedOptions = game.platform == .threeDS ? displayOptions : 0
        self.displayOptions = selectedOptions
        self.onExit = onExit
        self.initialStateSlot = initialStateSlot
        self.onLoaded = onLoaded
        memoryLifecycle = CoreMemoryLifecycle(onCoreMemoryReady: onCoreMemoryReady)
        self.onPlaytime = onPlaytime
        self.skipAutoResume = skipAutoResume
        top = MetalScreen(width: game.platform.nativeWidth, scale: scale, height: game.platform.nativeHeight,
                          framebufferOnly: game.platform != .threeDS)
        bottom = MetalScreen(width: game.platform == .threeDS ? 320 : 256, scale: scale,
                             height: game.platform == .threeDS ? 240 : 192, framebufferOnly: game.platform != .threeDS)
        utilities = GameUtilitiesModel(gameID: game.id)
        hardcorePolicy = RetroAchievementsManager.shared.sessionPolicy(for: game.platform)
        utilities.stateLoadingBlocked = !hardcorePolicy.allowsStateLoading
        super.init(nibName: nil, bundle: nil)
        if selectedOptions != 0 {
            let allow120 = ThreeDSDisplay.current(for: game.id).allow120Hz
            top.installEffects(generateFrames: selectedOptions & ThreeDSDisplay.framesBit != 0)
            top.configureFrameGenRefresh(allow120Hz: allow120, externalDisplay: false)
            Claw3DSSetFrameGeneration120Hz(allow120)
        }
        if game.platform == .threeDS { bottom.metalLayer.magnificationFilter = .linear }
        utilities.gameName = game.name
        utilities.system = game.platform
        // Fixed for these systems; the 3DS text follows its active resolution.
        if game.platform != .threeDS {
            utilities.graphics = "\(game.platform.title) · Native resolution · Metal display · Interpreter"
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func loadView() {
        view = GameContainerView()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        view.clipsToBounds = true
        view.setNeedsUpdateConstraints()
        status.text = "Loading game…"
        status.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        status.textColor = .secondaryLabel
        status.numberOfLines = engine.is3DS ? 2 : 1
        if engine.is3DS {
            status.font = .monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
            status.textAlignment = .center
        }
        status.adjustsFontSizeToFitWidth = true
        status.minimumScaleFactor = 0.75
        status.isUserInteractionEnabled = true
        status.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(clawGraphicsStatus)))
        status.accessibilityIdentifier = "gameStatus"
        top.accessibilityIdentifier = "topScreen"
        bottom.accessibilityIdentifier = "bottomScreen"
        skinArtwork.backgroundColor = .clear
        skinArtwork.isUserInteractionEnabled = false
        skinArtwork.isAccessibilityElement = false
        skinArtwork.contentMode = .scaleToFill
        view.addSubview(skinArtwork)
        for screen in [top, bottom] {
            screen.isAccessibilityElement = true
            screen.accessibilityLabel = screen === top ? "Main display" : "Touch display"
            view.addSubview(screen)
        }
        performanceHUD.isHidden = true
        view.addSubview(performanceHUD)
        restoreCurtain.backgroundColor = .black
        restorePicture.contentMode = .scaleAspectFit
        restoreCurtain.addSubview(restorePicture)
        restoreSpinner.color = .white
        restoreSpinner.hidesWhenStopped = true
        restoreCurtain.addSubview(restoreSpinner)
        restoreRecovery.setTitle("Back to library", for: .normal)
        restoreRecovery.backgroundColor = .black.withAlphaComponent(0.85)
        restoreRecovery.tintColor = .white
        restoreRecovery.layer.cornerRadius = 12
        restoreRecovery.addTarget(self, action: #selector(clawConfirmExit), for: .touchUpInside)
        restoreRecovery.isHidden = true
        restoreCurtain.addSubview(restoreRecovery)
        restoreCurtain.accessibilityIdentifier = "restoreCurtain"
        restoreCurtain.isHidden = true
        restoreBottomVeil.backgroundColor = .black
        restoreBottomVeil.isHidden = true
        restoreBottomVeil.isUserInteractionEnabled = false
        view.addSubview(restoreCurtain)
        view.addSubview(restoreBottomVeil)
        view.addSubview(inputArea)
        inputArea.isUserInteractionEnabled = false
        buildControls()
        view.addSubview(status)
        var initialGear = UIButton.Configuration.plain()
        initialGear.image = UIImage(systemName: "gearshape", withConfiguration: UIImage.SymbolConfiguration(pointSize: 18))
        initialGear.baseForegroundColor = .white
        gear.configuration = initialGear
        gear.tintColor = .white
        gear.accessibilityLabel = "Game menu"
        gear.accessibilityIdentifier = "gameMenu"
        gear.addTarget(self, action: #selector(openMenu), for: .touchUpInside)
        gear.isEnabled = false
        view.addSubview(gear)
        var editStyle = UIButton.Configuration.plain()
        editStyle.image = UIImage(systemName: "hand.draw", withConfiguration: UIImage.SymbolConfiguration(pointSize: 18))
        editStyle.baseForegroundColor = .white
        editStyle.background.backgroundColor = .black.withAlphaComponent(0.35)
        editStyle.cornerStyle = .capsule
        editControlsShortcut.configuration = editStyle
        editControlsShortcut.accessibilityLabel = "Edit control layout"
        editControlsShortcut.accessibilityHint = "Pauses the game to move and resize controls"
        editControlsShortcut.accessibilityIdentifier = "quickEditControls"
        editControlsShortcut.isHidden = true
        editControlsShortcut.addTarget(self, action: #selector(openControlEditor), for: .touchUpInside)
        view.addSubview(editControlsShortcut)
        controllerDeckShade.backgroundColor = UIColor.black.withAlphaComponent(0.8)
        controllerDeckShade.isUserInteractionEnabled = false
        controllerDeckShade.isHidden = true
        view.addSubview(controllerDeckShade)
        var noticeStyle = UIButton.Configuration.filled()
        noticeStyle.title = "Paused · Tap to resume"
        noticeStyle.image = UIImage(systemName: "play.fill")
        noticeStyle.imagePadding = 8
        noticeStyle.baseForegroundColor = .white
        noticeStyle.baseBackgroundColor = .black.withAlphaComponent(0.8)
        noticeStyle.cornerStyle = .capsule
        noticeStyle.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 20, bottom: 12, trailing: 20)
        pauseNotice.configuration = noticeStyle
        pauseNotice.accessibilityIdentifier = "pauseNotice"
        pauseNotice.isHidden = true
        pauseNotice.addTarget(self, action: #selector(resumeFromNotice), for: .touchUpInside)
        view.addSubview(pauseNotice)
        if RetroAchievementsConsole.isSupported(game.platform) {
            let toastHost = UIHostingController(rootView: AccentedAchievementToast())
            toastHost.view.backgroundColor = .clear
            toastHost.view.isUserInteractionEnabled = false
            toastHost.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            toastHost.view.frame = view.bounds
            addChild(toastHost)
            view.insertSubview(toastHost.view, belowSubview: restoreCurtain)
            toastHost.didMove(toParent: self)
            achievementToastHost = toastHost
            achievementToastObserver = RetroAchievementsManager.shared.$activeToast
                .map { $0 != nil }.removeDuplicates().dropFirst()
                .sink { [weak self] shown in self?.fadePerformanceHUD(behindToast: shown) }
        }
        let threeFingerTap = UITapGestureRecognizer(target: self, action: #selector(handleCleanViewMenuGesture))
        threeFingerTap.numberOfTouchesRequired = 3
        threeFingerTap.cancelsTouchesInView = false
        threeFingerTap.delegate = self
        view.addGestureRecognizer(threeFingerTap)
        let cornerDoubleTap = UITapGestureRecognizer(target: self, action: #selector(handleCleanViewMenuGesture))
        cornerDoubleTap.numberOfTapsRequired = 2
        cornerDoubleTap.cancelsTouchesInView = false
        cornerDoubleTap.delegate = self
        view.addGestureRecognizer(cornerDoubleTap)
        observe(ExternalDisplayCoordinator.changed) { [weak self] in
            Task { @MainActor in self?.updateExternalDisplay() }
        }
        bottom.touch = { [weak self] point, down in
            guard self?.loaded == true, self?.paused == false, self?.inputLocked == false else { return }
            self?.engine.touch(Float(point.x), Float(point.y), down)
        }
        observe(UIApplication.willResignActiveNotification) { [weak self] in self?.interruptPlayback() }
        observe(UIApplication.didEnterBackgroundNotification) { [weak self] in self?.engine.requestPipelineCacheSave() }
        observe(UIApplication.didBecomeActiveNotification) { [weak self] in
            self?.top.resumeEffectsIfNeeded()
            self?.updateExternalDisplay()
            self?.presentPreviousSession()
        }
        observe(UIApplication.willTerminateNotification) { [weak self] in self?.finish() }
        observe(UIApplication.didReceiveMemoryWarningNotification) { [weak self] in self?.engine.memoryPressure() }
        observe(AVAudioSession.interruptionNotification) { [weak self] in self?.interruptPlayback() }
        observers.append(NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification,
                                                                  object: nil, queue: .main) { [weak self] note in
            let previous = note.userInfo?[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription
            MainActor.assumeIsolated {
                let outputs = (previous?.outputs ?? []) + AVAudioSession.sharedInstance().currentRoute.outputs
                // Moving the game to AirPlay or HDMI can change audio output
                // while the app remains active. The existing audio unit follows it.
                if outputs.contains(where: { $0.portType == .airPlay || $0.portType == .HDMI }) { return }
                self?.interruptPlayback()
            }
        })
        observe(ProcessInfo.thermalStateDidChangeNotification) { [weak self] in self?.updateThermalState() }
        observe(ThreeDSDisplay.frameGen120ChangedNotification) { [weak self] in
            guard let self, self.game.platform == .threeDS else { return }
            let allow120 = ThreeDSDisplay.current(for: self.game.id).allow120Hz && !self.displayRoute.usesTV
            Claw3DSSetFrameGeneration120Hz(allow120)
            self.top.configureFrameGenRefresh(allow120Hz: allow120, externalDisplay: self.displayRoute.usesTV)
        }
        observe(.GCControllerDidConnect) { [weak self] in self?.connectControllers() }
        observe(.GCControllerDidDisconnect) { [weak self] in
            self?.releaseInputs()
            self?.connectControllers()
        }
        if game.platform.hasHandheldOverlay {
            observe(.handheldControlsChanged) { [weak self] in
                guard let self else { return }
                self.releaseInputs()
                self.handheldConfiguration = .load(system: self.game.platform)
                self.view.setNeedsLayout()
            }
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started, !stopping else { return }
        guard Self.activeFrontend == nil else {
            stopping = true
            onExit()
            return
        }
        started = true
        LaunchTiming.shared.mark(.viewAppear)
        if Self.originalIdleSetting == nil {
            Self.originalIdleSetting = UIApplication.shared.isIdleTimerDisabled
        }
        Self.activeFrontend = frontendID
        AppReviewPromptManager.shared.enterGameplay()
        ControllerConsole.shared.setGameplayOwner(self) { [weak self] controller, commands in
            self?.handleController(controller, commands: commands) ?? true
        }
        if #available(iOS 27.0, *) {
            let configuration = UISceneConfiguration()
            configuration.delegateClass = ExternalDisplaySceneDelegate.self
            displayAccessory = registerSceneAccessory(.externalNonInteractive(sceneConfiguration: configuration))
        }
        UIApplication.shared.isIdleTimerDisabled = true
        applyMenuLayout()
        view.layoutIfNeeded()
        guard top.metalLayer.device != nil, bottom.metalLayer.device != nil,
              top.bounds.width > 0, (!game.platform.dualScreen || bottom.bounds.width > 0) else {
            showError("Metal graphics are unavailable on this device.")
            return
        }
        LaunchTiming.shared.mark(.rendererReady)
        engine.setVolume(Float(utilities.volume))
        // The controller owns both layers until the serial stop operation has joined the core thread.
        let topPointer = Unmanaged.passUnretained(top.metalLayer).toOpaque()
        let bottomPointer = Unmanaged.passUnretained(bottom.metalLayer).toOpaque()
        if engine.is3DS {
            showRestoreCurtain(slot: initialStateSlot ?? 0, titleOverride: game.titleID ?? 0)
        }
        let launchSlot = hardcorePolicy.launchSlot(initialStateSlot)
        worker.async { [self] in
            do {
                try ParallelGameLoader.prepare(game: game, slot: launchSlot, store: stateStore)
            } catch {
                let message = "Audio could not start: \(error.localizedDescription)"
                DispatchQueue.main.async { [self] in
                    guard !stopping else { return }
                    showError(message)
                }
                return
            }
            if engine.is3DS {
                Claw3DSSetDisableRightEyeRender(UserDefaults.standard.bool(forKey: "disableRightEyeRender"))
                Claw3DSSetAsyncShaderCompilation(asyncShaders)
            }
            let result = game.url.path.withCString { rom in
                DiskStore.coreDirectory.path.withCString { data in
                    engine.load(rom, data, topPointer, bottomPointer, Int32(resolution), Int32(cpuClock),
                             asyncShaders, Int32(displayOptions))
                }
            }
            if result == 0 {
                LaunchTiming.shared.mark(.coreBooted)
                // Native backstop, applied before the UI can request anything.
                if !hardcorePolicy.allowsStateLoading { engine.blockStateLoading() }
            }
            let error = result == 0 ? nil : String(cString: engine.lastError())
            DispatchQueue.main.async { [self] in
                guard !stopping else { return }
                if let error { showError(error); return }
                audioSessionReady = true
                loaded = true
                updateExternalDisplay()
                updateThermalState()
                paused = true
                titleID = engine.currentTitle()
                utilities.titleID = titleID
                utilities.setHasActiveCheats(engine.hasActiveCheats || ThreeDSCheatStore.hasActiveCheats(titleID: titleID))
                onLoaded?(titleID)
                RetroAchievementsManager.shared.beginSession(hardcorePolicy)
                RetroAchievementsManager.shared.attachGame(system: game.platform, romURL: game.url)
                connectControllers()
                if !hardcorePolicy.allowsStateLoading {
                    // Cold boot from the game's battery/SRAM save: no launch
                    // slot, no auto-resume and no Continue prompt.
                    finishSessionCheck()
                    refreshStates()
                    utilities.message = "\(RetroAchievementsSessionPolicy.blockedStatus): save states cannot be loaded."
                    setPaused(false)
                } else if let slot = launchSlot {
                    finishSessionCheck()
                    continueAfterRestore = requestState(restore: true, slot: slot)
                    if !continueAfterRestore { continueNormalBootAfterRestoreFailure() }
                } else if skipAutoResume {
                    finishSessionCheck()
                    setPaused(false)
                } else { checkPreviousSession() }
                timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.sample() }
                }
            }
        }
    }

    private func observe(_ name: Notification.Name, action: @escaping @MainActor @Sendable () -> Void) {
        observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { action() }
        })
    }

    private func buildControls() {
        for control in [circle, dpad, face, leftShoulder, rightShoulder, selectButton, startButton,
                        quickSave, quickLoad] {
            inputArea.addSubview(control)
        }
        quickSave.accessibilityLabel = "Save state"
        quickSave.accessibilityIdentifier = "skinQuickSave"
        quickSave.addTarget(self, action: #selector(skinSave), for: .touchUpInside)
        quickLoad.accessibilityLabel = "Load state"
        quickLoad.accessibilityIdentifier = "skinQuickLoad"
        quickLoad.addTarget(self, action: #selector(skinLoad), for: .touchUpInside)
        circle.moved = { [weak self] x, y in
            guard let self else { return }
            self.updateCircle(source: "circle", digital: self.usingHandheldOverlay || self.importedDigitalStick, x: x, y: y)
        }
        dpad.changed = { [weak self] keys in
            self?.updateDirections(keys, source: "dpad")
        }
        for (key, control) in face.buttons {
            let source = "face-\(key.rawValue)"
            control.changed = { [weak self] pressed in self?.send(key, pressed: pressed, source: source) }
        }
    }
    private func button(_ title: String, _ code: PadKey) -> HeldButton {
        let result = HeldButton(title)
        result.shoulderHaptic = code == .l || code == .r
        let source = "button-\(code.rawValue)"
        result.changed = { [weak self] pressed in self?.send(code, pressed: pressed, source: source) }
        return result
    }
    private func updateDirections(_ keys: Set<PadKey>, source: String) {
        for key in [PadKey.up, .down, .left, .right] {
            send(key, pressed: keys.contains(key), source: source)
        }
    }
    private func updateCircle(source: String, digital: Bool, x: Float, y: Float) {
        guard loaded, !paused, !stopping, !inputLocked else { return }
        guard digital else {
            updateAnalog(source: source, x: x, y: y)
            return
        }
        var keys = Set<PadKey>()
        if x < -0.35 { keys.insert(.left) }
        if x > 0.35 { keys.insert(.right) }
        if y > 0.35 { keys.insert(.up) }
        if y < -0.35 { keys.insert(.down) }
        updateDirections(keys, source: source)
    }
    private func updateAnalog(source: String, x: Float, y: Float) {
        guard loaded, !paused, !stopping, !inputLocked else { return }
        analogOrder.removeAll { $0 == source }
        if abs(x) < 0.0001 && abs(y) < 0.0001 {
            analogInputs.removeValue(forKey: source)
        } else {
            analogInputs[source] = (x, y)
            analogOrder.append(source)
        }
        let value = analogOrder.last.flatMap { analogInputs[$0] } ?? (0, 0)
        engine.analog(value.0, value.1)
    }
    private func clearAnalogInputs() {
        analogInputs.removeAll()
        analogOrder.removeAll()
        engine.analog(0, 0)
    }
    private func currentFoldGeometry() -> FoldGeometry {
        (view as? GameContainerView)?.foldGeometry ?? .none
    }

    private func updateExternalDisplay() {
        let destination = ExternalDisplayCoordinator.shared.destination
        utilities.externalDisplayConnected = destination != nil
        let requested = ExternalDisplayRoute(connected: destination != nil, dualScreen: game.platform.dualScreen,
                                             bothOnTV: utilities.bothScreensOnTV)
        guard loaded, !stopping, displayHandoff == nil,
              requested != displayRoute || destination !== externalHost else { return }
        displayHandoff = Task { @MainActor [weak self] in
            guard let self else { return }
            top.runEffects(false)
            await suspendPresentation(true, external: displayRoute.usesTV)
            // The emulation worker acknowledges at a RunLoop boundary, after
            // any active state restore and GPU submissions have finished. The
            // scene callback and main thread never wait on the worker.
            let clock = ContinuousClock()
            let fastUntil = clock.now.advanced(by: .seconds(1))
            while !stopping && engine.isRunning() && !engine.presentationIsDrained() {
                try? await Task.sleep(for: clock.now < fastUntil ? .milliseconds(16) : .milliseconds(125))
            }
            if !stopping && engine.isRunning() {
                releaseInputs()
                let host = ExternalDisplayCoordinator.shared.destination
                let route = ExternalDisplayRoute(connected: host != nil, dualScreen: game.platform.dualScreen,
                                                 bothOnTV: utilities.bothScreensOnTV)
                applyExternalRoute(route, host: host)
            }
            if !stopping {
                await suspendPresentation(false, external: displayRoute.usesTV)
                top.runEffects(!paused && !restoringDisplay)
            }
            // Wait for the previous acknowledgement to clear before a queued
            // second route can ask the emulation worker to quiesce again.
            while !stopping && engine.isRunning() && engine.is3DS && engine.presentationIsDrained() {
                try? await Task.sleep(for: .milliseconds(16))
            }
            displayHandoff = nil
            inputArea.isUserInteractionEnabled = !paused && !inputLocked
            if !stopping && engine.isRunning() { updateExternalDisplay() }
        }
    }

    private func suspendPresentation(_ value: Bool, external: Bool) async {
        let engine = engine
        await withCheckedContinuation { continuation in
            worker.async {
                engine.suspendPresentation(value, external: external)
                continuation.resume()
            }
        }
    }

    private func applyExternalRoute(_ route: ExternalDisplayRoute, host: ExternalDisplayHost?) {
        // Move the already-retained Metal views. Presenters keep the very same
        // Vulkan layers and cache. The effects layer follows the destination pixels.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let previousHost = externalHost
        if !route.usesTV && top.superview !== view {
            view.insertSubview(top, aboveSubview: skinArtwork)
        }
        if !route.usesTV && performanceHUD.superview !== view {
            view.insertSubview(performanceHUD, belowSubview: restoreCurtain)
        }
        if route != .both && bottom.superview !== view {
            view.insertSubview(bottom, aboveSubview: top.superview === view ? top : skinArtwork)
        }
        externalHost = host
        displayRoute = route
        let allow120 = ThreeDSDisplay.current(for: game.id).allow120Hz && !route.usesTV
        Claw3DSSetFrameGeneration120Hz(allow120)
        top.configureFrameGenRefresh(allow120Hz: allow120, externalDisplay: route.usesTV)
        host?.present(top: top, bottom: route == .both ? bottom : nil, route: route, aspect: game.platform.aspect)
        host?.attachPerformanceHUD(route.usesTV ? performanceHUD : nil)
        host?.showRestoreCurtain(restoringDisplay)
        view.setNeedsLayout()
        view.layoutIfNeeded()
        top.synchronizeBackingScale(route.usesTV ? host?.view.window : view.window)
        bottom.synchronizeBackingScale(route == .both ? host?.view.window : view.window)
        if let previousHost, previousHost !== host { previousHost.removePresentation() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        defer {
            if let host = controlsEditorHost {
                inputArea.isHidden = true; gear.isHidden = true; status.isHidden = true; performanceHUD.isHidden = true
                view.bringSubviewToFront(host.view)
            }
        }
        if lastLayoutSize != view.bounds.size {
            releaseInputs()
            lastLayoutSize = view.bounds.size
        }
        let safe = currentSafeRect()
        guard !safe.isNull, safe.width > 0, safe.height > 0 else { return }
        let fold = currentFoldGeometry()
        currentFold = fold
        let displaySafe = fold.occlusions.isEmpty ? safe
            : FoldGeometry.trim(safe, avoiding: fold.occlusions, minWidth: 160, minHeight: 160)
        let cleanView = cleanControllerView
        defer {
            layoutControlShortcut(safe: displaySafe)
            layoutRestoreCurtain()
            layoutPerformanceHUD(safe: safe)
            layoutPauseNotice(safe: displaySafe)
            if let toastHost = achievementToastHost {
                toastHost.rootView = AccentedAchievementToast(topInset: safe.minY)
                toastHost.view.frame = view.bounds
            }
        }
        if let configuration = handheldConfiguration, configuration.enabled,
           !displayRoute.usesTV, !cleanView.hideOnScreenControls {
            layoutHandheldControls(configuration, safe: safe, fold: fold)
            return
        }
        if usingHandheldOverlay {
            releaseInputs()
            usingHandheldOverlay = false
            dpad.isHidden = false
            for button in comboButtons.values { button.removeFromSuperview() }
            comboButtons.removeAll(); lastCombos = []
            circle.useFloatingStyle(false)
            inputArea.layer.allowsGroupOpacity = true
            lastHandheldFrames = [:]
            skinArtwork.isHidden = false
            gear.alpha = 1
            status.textColor = .secondaryLabel
            status.backgroundColor = .clear
            dpad.layer.borderWidth = 0
            lastSkinLayout = nil
            lastSkinOpacity = -1
        }
        let shortSide = min(view.bounds.width, view.bounds.height)
        let edgeToEdge = shortSide > 0 &&
            max(view.bounds.width, view.bounds.height) / shortSide > 2
        let displayForm: SkinDisplayForm = fold.hasDivision ? .inner : (edgeToEdge ? .outer : .standard)
        ensureImportedSkins(displayForm: displayForm)
        let orientation = safe.width > safe.height ? "landscape" : "portrait"
        let useSkins = utilities.skinEnabled && cleanView.allowsSkin
        let showStatus = !loaded || stopping || paused
        var imported = useSkins ? importedSkins[orientation] : nil
        var customLayout = imported?.variant.layout(in: safe, bounds: view.bounds,
                                                    mainAspect: CGFloat(game.platform.aspect),
                                                    hasSecondScreen: game.platform.dualScreen,
                                                    edgeToEdge: imported?.edgeToEdge ?? false,
                                                    fold: fold,
                                                    adaptToFold: utilities.adaptStandardSkinsToDuoFold,
                                                    isNativeDuo: imported?.nativeDuo ?? false)
        if useSkins && minimalFloatingOrientations.contains(orientation) {
            customLayout = ControllerSkinLayout.minimalFloating(in: safe, bounds: view.bounds,
                largerTouchScreen: utilities.largerTouchScreen, showStats: false, fold: fold)
        }
        if customLayout == nil, useSkins,
           fold.isHorizontalFold, utilities.adaptStandardSkinsToDuoFold,
           orientation != "portrait",
           let portraitSession = importedSkins["portrait"], !portraitSession.nativeDuo {
            let adapted = portraitSession.variant.layout(in: safe, bounds: view.bounds,
                                                         mainAspect: CGFloat(game.platform.aspect),
                                                         hasSecondScreen: game.platform.dualScreen,
                                                         edgeToEdge: portraitSession.edgeToEdge,
                                                         fold: fold,
                                                         adaptToFold: true,
                                                         isNativeDuo: false)
            if adapted != nil {
                imported = portraitSession
                customLayout = adapted
            }
        }
        if customLayout == nil { imported = nil }
        let themed = (customLayout ?? (useSkins ? skin.flatMap {
            ControllerSkinLayout.make(skin: $0, in: safe, bounds: view.bounds,
                                      mainAspect: CGFloat(game.platform.aspect), hasSecondScreen: game.platform.dualScreen,
                                      largerTouchScreen: utilities.largerTouchScreen, hasAnalog: game.platform == .threeDS,
                                      fold: fold)
        } : nil))?.proportionalScreens(enabled: engine.is3DS && utilities.proportionalBottomScreen)
        let layout: GameplayLayout
        var screenLayoutTopHidden = false
        var screenLayoutBottomHidden = false
        if cleanView.expandHandsetScreens {
            if game.platform.dualScreen, orientation == "landscape", !fold.hasDivision {
                let frames = LandscapeScreenGeometry.compute(
                    in: displaySafe,
                    preset: utilities.landscapeLayout,
                    mainAspect: CGFloat(game.platform.aspect),
                    largerTouchScreen: utilities.largerTouchScreen,
                    proportionalBottomScreen: engine.is3DS && utilities.proportionalBottomScreen,
                    swapped: utilities.screensSwapped
                )
                screenLayoutTopHidden = frames.topHidden
                screenLayoutBottomHidden = frames.bottomHidden
                let hud = CGRect(x: displaySafe.minX + 8, y: displaySafe.minY + 4,
                                 width: min(220, max(44, displaySafe.width - 16)), height: 28)
                layout = GameplayLayout(landscape: true, top: frames.top, bottom: frames.bottom,
                    circle: .zero, dpad: .zero, face: .zero, leftShoulder: .zero, rightShoulder: .zero,
                    select: .zero, start: .zero, hud: hud, gear: .zero)
            } else {
                layout = GameplayLayout.makeFullscreen(in: displaySafe, largerTouchScreen: utilities.largerTouchScreen,
                    mainAspect: CGFloat(game.platform.aspect),
                    hasSecondScreen: game.platform.dualScreen, fold: fold)
                    .proportionalScreens(enabled: engine.is3DS && utilities.proportionalBottomScreen)
            }
        } else {
            let baseLayout = themed?.gameplay ?? GameplayLayout.make(in: safe, largerTouchScreen: utilities.largerTouchScreen,
                mainAspect: displayRoute.usesTV ? 4 / 3 : CGFloat(game.platform.aspect),
                hasSecondScreen: !displayRoute.usesTV && game.platform.dualScreen, fold: fold)
                .proportionalScreens(enabled: !displayRoute.usesTV && engine.is3DS && utilities.proportionalBottomScreen)
            if game.platform.dualScreen, orientation == "landscape", !displayRoute.usesTV, !fold.hasDivision,
               utilities.landscapeLayout != .sideBySide, themed == nil || themed?.isMinimalFloating == true {
                let screenArea = themed?.isMinimalFloating == true ? safe
                    : CGRect(x: baseLayout.leftShoulder.maxX + 8, y: safe.minY + 26,
                             width: max(120, baseLayout.rightShoulder.minX - baseLayout.leftShoulder.maxX - 16),
                             height: max(80, safe.maxY - safe.minY - 76))
                let frames = LandscapeScreenGeometry.compute(
                    in: screenArea,
                    preset: utilities.landscapeLayout,
                    mainAspect: CGFloat(game.platform.aspect),
                    largerTouchScreen: utilities.largerTouchScreen,
                    proportionalBottomScreen: engine.is3DS && utilities.proportionalBottomScreen,
                    swapped: utilities.screensSwapped
                )
                screenLayoutTopHidden = frames.topHidden
                screenLayoutBottomHidden = frames.bottomHidden
                layout = GameplayLayout(landscape: baseLayout.landscape, top: frames.top, bottom: frames.bottom,
                    circle: baseLayout.circle, dpad: baseLayout.dpad, face: baseLayout.face,
                    leftShoulder: baseLayout.leftShoulder, rightShoulder: baseLayout.rightShoulder,
                    select: baseLayout.select, start: baseLayout.start, hud: baseLayout.hud, gear: baseLayout.gear)
            } else {
                layout = baseLayout
            }
        }
        skinArtwork.frame = view.bounds
        let displayScale = view.window?.traitCollection.displayScale ?? traitCollection.displayScale
        if themed != lastSkinLayout || utilities.opacity != lastSkinOpacity || displayScale != lastArtworkScale {
            lastSkinLayout = themed; lastSkinOpacity = utilities.opacity
            lastArtworkScale = displayScale
            // Release the old bitmap before allocating another orientation's
            // snapshot. No retained SwiftUI host or per-emulated-frame rendering.
            skinArtwork.image = nil
            skinArtwork.image = SkinArtworkSnapshot.image(skin: skin, layout: themed,
                opacity: utilities.opacity, system: game.platform, imported: imported,
                size: view.bounds.size, displayScale: displayScale)
            skinArtworkAvailable = skinArtwork.image != nil
            let usesSkin = themed != nil && skinArtworkAvailable
            let floating = usesSkin && themed?.isMinimalFloating == true
            circle.useSkin(usesSkin && !floating)
            circle.useFloatingStyle(floating)
            circle.alpha = floating ? 0.65 : 1
            dpad.useSkin(usesSkin)
            [leftShoulder, rightShoulder, selectButton, startButton].forEach { $0.useSkin(usesSkin) }
            face.buttons.values.forEach { $0.useSkin(usesSkin); $0.circularSkinTarget = usesSkin && imported == nil }
            let faceKeys: [String: PadKey] = ["a": .a, "b": .b, "x": .x, "y": .y]
            let importedMenu = imported?.variant.controls.contains(where: { $0.key == "menu" }) ?? false
            configureFooter(usesSkin, customArtwork: usesSkin && (imported != nil || floating),
                            customMenu: importedMenu || floating)
            face.skinFrames = (usesSkin ? themed : nil).map { theme in
                Dictionary(uniqueKeysWithValues: faceKeys.compactMap { key, code in
                    theme.hitFrames[key].map { (code, $0.offsetBy(dx: -layout.face.minX, dy: -layout.face.minY)) }
                })
            }
        }
        let usesSkin = themed != nil && skinArtworkAvailable
        updateDuplicateControls(session: usesSkin ? imported : nil, layout: themed, usesSkin: usesSkin)
        quickSave.isHidden = !usesSkin || themed?.quickSave.isEmpty == true
        quickLoad.isHidden = !usesSkin || themed?.quickLoad.isEmpty == true
        circle.setImportedArtwork((usesSkin ? imported : nil).flatMap { session in
            session.variant.controls.first(where: { $0.key == "circle" })?.asset.flatMap { session.images[$0] }
        })
        importedDigitalStick = imported?.variant.controls.first(where: { $0.key == "circle" })?.digitalDirections == true
        if importedDigitalStick != lastImportedDigitalStick {
            releaseInputs()
            lastImportedDigitalStick = importedDigitalStick
        }
        circle.accessibilityLabel = importedDigitalStick ? "Directional thumbstick" : "Circle pad"
        circle.isHidden = (game.platform != .threeDS && !importedDigitalStick) || layout.circle.isEmpty
        quickSave.frame = themed?.quickSave ?? .zero; quickLoad.frame = themed?.quickLoad ?? .zero
        inputArea.frame = view.bounds
        handsetGameFrame = layout.top
        if !displayRoute.usesTV {
            top.frame = layout.top
            top.isHidden = screenLayoutTopHidden
        } else {
            top.isHidden = false
        }
        if displayRoute != .both {
            bottom.frame = displayRoute.handsetTouchFrame(main: layout.top, touch: layout.bottom,
                                                          dualScreen: game.platform.dualScreen)
        }
        bottom.isHidden = !game.platform.dualScreen || (!displayRoute.usesTV && screenLayoutBottomHidden)
        controllerDeckShade.frame = view.bounds
        controllerDeckShade.isHidden = !displayRoute.usesTV || displayRoute.showsTouchScreen(dualScreen: game.platform.dualScreen)
            || !utilities.dimControllerDeck || controllers.isEmpty
        face.buttons[.x]?.isHidden = !game.platform.dualScreen
        face.buttons[.y]?.isHidden = !game.platform.dualScreen
        leftShoulder.isHidden = !game.platform.showsControl("l")
        rightShoulder.isHidden = !game.platform.showsControl("r")
        circle.frame = layout.circle; dpad.frame = layout.dpad; face.frame = layout.face
        leftShoulder.frame = layout.leftShoulder; rightShoulder.frame = layout.rightShoulder
        selectButton.frame = layout.select; startButton.frame = layout.start
        status.frame = layout.hud; gear.frame = layout.gear
        inputArea.alpha = CGFloat(utilities.opacity)
        inputArea.isHidden = cleanView.hideOnScreenControls
        skinArtwork.isHidden = cleanView.hideOnScreenControls || !skinArtworkAvailable
        gear.isHidden = cleanView.hideOnScreenControls
        bottom.isUserInteractionEnabled = true
        status.isHidden = !showStatus
    }
    private func layoutHandheldControls(_ configuration: HandheldControlsConfiguration, safe: CGRect, fold: FoldGeometry = .none) {
        if !usingHandheldOverlay {
            releaseInputs()
            usingHandheldOverlay = true
            // Apply opacity to the simple control layers directly, rather than
            // requesting an offscreen composite of the full-screen container.
            inputArea.layer.allowsGroupOpacity = false
            // Cancel pending skin work and release its bitmaps while floating
            // controls are active. Changing the view frame doesn't increase the
            // Metal drawable size, core resolution, or audio work.
            skinPrepTask?.cancel()
            skinPrepTask = nil
            importedSkinsGeneration += 1
            importedSkins.removeAll()
            minimalFloatingOrientations.removeAll()
            importedSkinsDisplayForm = nil; importedSkinsRequestedDisplayForm = nil
            importedSkinsLoading = false
            updateDuplicateControls(session: nil, layout: nil, usesSkin: false)
            skinArtwork.image = nil; skinArtwork.isHidden = true
            skinArtworkAvailable = false
            circle.useSkin(false); circle.setImportedArtwork(nil)
            dpad.useSkin(false)
            dpad.backgroundColor = UIColor.black.withAlphaComponent(0.55)
            dpad.layer.borderColor = UIColor.white.withAlphaComponent(0.65).cgColor
            dpad.layer.borderWidth = 1
            for button in [leftShoulder, rightShoulder, selectButton, startButton] + Array(face.buttons.values) {
                button.useSkin(false)
                button.circularSkinTarget = false
                var style = button.configuration
                style?.baseBackgroundColor = .black.withAlphaComponent(0.55)
                style?.background.strokeColor = .white.withAlphaComponent(0.65)
                style?.background.strokeWidth = 1
                style?.titleLineBreakMode = .byClipping
                button.configuration = style
                button.titleLabel?.numberOfLines = 1
                button.titleLabel?.adjustsFontSizeToFitWidth = true
                button.titleLabel?.minimumScaleFactor = 0.5
            }
            configureFooter(false)
            status.textColor = .white
            status.backgroundColor = .black.withAlphaComponent(0.4)
        }
        let foldSplit = fold.split(in: safe)
        let activeSafe = fold.occlusions.isEmpty ? safe
            : FoldGeometry.trim(safe, avoiding: fold.occlusions, minWidth: 120, minHeight: 120)
        let controlBounds = foldSplit?.second ?? view.bounds
        let controlSafe = foldSplit?.second ?? activeSafe
        let layout = safe.width > safe.height ? configuration.landscape : configuration.portrait
        let frames = layout.frames(in: controlBounds, system: game.platform, safeArea: controlSafe)
        if configuration.combos != lastCombos {
            releaseInputs()
            for button in comboButtons.values { button.removeFromSuperview() }
            comboButtons.removeAll()
            lastCombos = configuration.combos
            for combo in configuration.combos {
                let button = HeldButton(combo.name)
                button.accessibilityIdentifier = combo.key
                button.titleLabel?.adjustsFontSizeToFitWidth = true
                button.titleLabel?.minimumScaleFactor = 0.5
                button.titleLabel?.numberOfLines = 1
                var style = button.configuration
                style?.baseBackgroundColor = .black.withAlphaComponent(0.55)
                style?.background.strokeColor = .white.withAlphaComponent(0.65)
                style?.background.strokeWidth = 1
                style?.titleLineBreakMode = .byClipping
                button.configuration = style
                if let speed = combo.speed, game.platform == .gba {
                    var speedStyle = button.configuration
                    speedStyle?.title = nil; speedStyle?.image = FastForwardGlyph.image(speed: speed)
                    button.configuration = speedStyle
                    button.accessibilityLabel = "Fast forward \(speed)×"
                    button.addAction(UIAction { [weak self] _ in
                        guard let self else { return }
                        self.setSpeed(self.utilities.speed == speed ? 1 : speed)
                    }, for: .touchUpInside)
                } else {
                    let inputs = combo.keys
                    button.changed = { [weak self] pressed in
                        for key in inputs { self?.send(key, pressed: pressed, source: combo.key) }
                    }
                }
                inputArea.addSubview(button); comboButtons[combo.key] = button
            }
            updateSpeedButtons()
        }
        let allFrames = layout.allFrames(in: controlBounds, system: game.platform, combos: configuration.combos, safeArea: controlSafe)
        for (key, button) in comboButtons { button.frame = allFrames[key] ?? .zero }
        if frames != lastHandheldFrames {
            releaseInputs()
            lastHandheldFrames = frames
        }
        inputArea.frame = view.bounds
        // When unfolded, place the game image cleanly on the primary leaf and
        // keep floating controls on the opposite leaf; otherwise use full bounds.
        let screenBounds = foldSplit?.first ?? (fold.occlusions.isEmpty ? view.bounds : activeSafe)
        top.frame = HandheldViewport.frame(in: screenBounds, aspect: game.platform.aspect)
        bottom.isHidden = true; bottom.frame = .zero
        circle.isHidden = configuration.movement != .joystick
        dpad.isHidden = configuration.movement == .joystick
        circle.useFloatingStyle(true)
        circle.frame = frames[.dpad] ?? .zero
        quickSave.isHidden = true; quickLoad.isHidden = true
        face.buttons[.x]?.isHidden = true; face.buttons[.y]?.isHidden = true
        leftShoulder.isHidden = game.platform != .gba
        rightShoulder.isHidden = game.platform != .gba
        dpad.frame = frames[.dpad] ?? .zero
        leftShoulder.frame = frames[.l] ?? .zero; rightShoulder.frame = frames[.r] ?? .zero
        selectButton.frame = frames[.select] ?? .zero; startButton.frame = frames[.start] ?? .zero
        let a = frames[.a] ?? .zero, b = frames[.b] ?? .zero, faceBounds = a.union(b)
        face.frame = faceBounds
        face.skinFrames = [.a: a.offsetBy(dx: -faceBounds.minX, dy: -faceBounds.minY),
                           .b: b.offsetBy(dx: -faceBounds.minX, dy: -faceBounds.minY)]
        gear.frame = frames[.menu] ?? .zero
        gear.alpha = max(0.65, configuration.opacity)
        inputArea.alpha = CGFloat(configuration.opacity)
        let statusArea = foldSplit?.second ?? activeSafe
        status.frame = CGRect(x: statusArea.minX + 8, y: statusArea.minY + 4,
                              width: min(220, max(44, statusArea.width - 64)), height: 32)
        status.isHidden = !paused && loaded && !stopping
    }
    private func currentSafeRect() -> CGRect {
        var safe = view.bounds.inset(by: view.safeAreaInsets)
        // The SwiftUI cover ignores safe areas; retain the physical window's
        // notch and home-indicator insets even if the child reports zero.
        if let window = view.window {
            let physical = view.convert(window.bounds.inset(by: window.safeAreaInsets), from: window)
            safe = safe.intersection(physical)
        }
        return safe
    }
    private func layoutPerformanceHUD(safe: CGRect) {
        let visible = utilities.showStats && !paused && loaded && !stopping && controlsEditorHost == nil
        if performanceHUD.isHidden == visible { performanceHUD.isHidden = !visible }
        guard visible else { return }
        if displayRoute.usesTV {
            externalHost?.view.setNeedsLayout()
            return
        }
        performanceHUD.place(primaryScreenRect: top.isHidden && !bottom.isHidden ? bottom.frame : top.frame,
                             safeArea: safe)
    }
    /// The achievement banner covers the FPS readout. On a TV they are on
    /// different screens. The short delay spans the gap between two banners.
    private func fadePerformanceHUD(behindToast shown: Bool) {
        let hidden = shown && !displayRoute.usesTV
        UIView.animate(withDuration: 0.2, delay: hidden ? 0 : 0.3,
                       options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.performanceHUD.alpha = hidden ? 0 : 1
        }
    }
    /// Imported skins have no room for the status label and a clean view hides
    /// the menu button, so an interrupted game shows its own way to resume.
    private func layoutPauseNotice(safe: CGRect) {
        pauseNotice.isHidden = !interrupted || !paused || !loaded || stopping || checkingPreviousSession
            || restoringDisplay || controlsEditorHost != nil || menuHost != nil
        guard !pauseNotice.isHidden else { return }
        let screen = displayRoute.usesTV ? safe : (top.isHidden && !bottom.isHidden ? bottom.frame : top.frame)
        let visible = screen.intersection(safe)
        let area = visible.isEmpty ? safe : visible
        pauseNotice.sizeToFit()
        pauseNotice.bounds.size = CGSize(width: min(pauseNotice.bounds.width, safe.width),
                                         height: max(44, pauseNotice.bounds.height))
        pauseNotice.center = CGPoint(x: area.midX, y: area.midY)
    }
    @objc private func resumeFromNotice() {
        guard !utilities.busy, menuHost == nil, presentedViewController == nil else { return }
        setPaused(false)
    }
    private func ensureImportedSkins(displayForm: SkinDisplayForm) {
        guard utilities.skinEnabled else { return }
        guard importedSkinsDisplayForm != displayForm else { return }
        guard !importedSkinsLoading || importedSkinsRequestedDisplayForm != displayForm else { return }
        importedSkinsGeneration += 1
        let generation = importedSkinsGeneration
        importedSkinsLoading = true
        importedSkinsRequestedDisplayForm = displayForm
        // Sessions are variant-specific. Drop the previous display form rather than
        // painting the wrong canvas while the new bounds are loaded.
        importedSkins.removeAll()
        minimalFloatingOrientations.removeAll()
        lastSkinLayout = nil
        lastDuplicateDescriptors = []
        duplicatesVisible = false
        skinPrepTask?.cancel()
        skinPrepTask = Task { [weak self] in
            await self?.prepareImportedSkins(displayForm: displayForm, generation: generation)
        }
    }
    private func prepareImportedSkins(displayForm: SkinDisplayForm, generation: Int) async {
        let skinStart = ProcessInfo.processInfo.systemUptime
        let activeOrientation = view.bounds.width > view.bounds.height ? "landscape" : "portrait"
        let order = activeOrientation == "landscape" ? ["landscape", "portrait"] : ["portrait", "landscape"]
        let available = (try? await ImportedSkinStore.shared.list()) ?? []
        var loaded: [String: ImportedSkinSession] = [:]
        var floating: Set<String> = []
        for orientation in order {
            guard !Task.isCancelled, generation == importedSkinsGeneration, !stopping else { return }
            let selected = ImportedSkin.selected(system: game.platform, orientation: orientation, game: game.id, available: available)
            if selected == ControllerSkinLayout.minimalFloatingID {
                floating.insert(orientation)
            } else if selected != "obsidian" {
                do {
                    if let session = try await ImportedSkinSession.load(id: selected, orientation: orientation, displayForm: displayForm) {
                        guard !Task.isCancelled, generation == importedSkinsGeneration, !stopping else { return }
                        loaded[orientation] = session
                    }
                } catch {
                    guard !Task.isCancelled, generation == importedSkinsGeneration, !stopping else { return }
                    utilities.message = "Skin unavailable; using Obsidian. " + error.localizedDescription
                }
            }
            guard !Task.isCancelled, generation == importedSkinsGeneration, !stopping else { return }
            if orientation == activeOrientation {
                importedSkins = loaded
                minimalFloatingOrientations = floating
                importedSkinsDisplayForm = displayForm
                importedSkinsRequestedDisplayForm = nil
                importedSkinsLoading = false
                lastSkinLayout = nil
                lastDuplicateDescriptors = []
                duplicatesVisible = false
                view.setNeedsLayout()
                ParallelGameLoader.record("active skin preparation", since: skinStart)
                LaunchTiming.shared.mark(.skinReady)
            } else {
                importedSkins = loaded
                minimalFloatingOrientations = floating
                lastSkinLayout = nil
                view.setNeedsLayout()
            }
        }
    }
    private func updateDuplicateControls(session: ImportedSkinSession?, layout: ControllerSkinLayout?, usesSkin: Bool) {
        let descriptors = duplicateDescriptors(session: session, layout: layout, usesSkin: usesSkin)
        guard descriptors != lastDuplicateDescriptors || duplicatesVisible != usesSkin else { return }
        lastDuplicateDescriptors = descriptors
        duplicatesVisible = usesSkin
        if !duplicateControls.isEmpty {
            // Removing a latched touch view must first release every unioned
            // source so a held button cannot remain pressed in the core.
            releaseInputs()
            for control in duplicateControls { control.removeFromSuperview() }
            duplicateControls.removeAll()
        }
        guard usesSkin, let session else { return }
        for descriptor in descriptors {
            addDuplicateControl(descriptor, session: session)
        }
    }
    private func duplicateDescriptors(session: ImportedSkinSession?, layout: ControllerSkinLayout?,
                                      usesSkin: Bool) -> [DuplicateSkinControl] {
        guard usesSkin, let session, let layout,
              session.variant.controls.count == layout.importedFrames.count else { return [] }
        var seen = Set<String>()
        var counts: [String: Int] = [:]
        var result: [DuplicateSkinControl] = []
        for (index, control) in session.variant.controls.enumerated() {
            // The first authored region is already owned by the primary UIKit
            // control. Every later region gets its own hit view and input source.
            guard !seen.insert(control.key).inserted else { continue }
            let frame = layout.importedFrames[index]
            guard frame.width > 0, frame.height > 0 else { continue }
            if let pad = padKey(for: control.key) {
                if (pad == .x || pad == .y) && !game.platform.dualScreen { continue }
                if (pad == .l || pad == .r) && !game.platform.showsControl(control.key) { continue }
            } else if control.key == "dpad" || control.key == "circle" {
                // Both movement controls can be duplicated freely.
            } else if control.key == "menu" {
                guard layout.hitFrames["menu"] != nil else { continue }
            } else if control.key == "save" {
                guard !layout.quickSave.isEmpty else { continue }
            } else if control.key == "load" {
                guard !layout.quickLoad.isEmpty else { continue }
            } else {
                continue
            }
            let ordinal = (counts[control.key] ?? 0) + 1
            counts[control.key] = ordinal
            result.append(DuplicateSkinControl(key: control.key, frame: frame,
                                               source: "duplicate-\(control.key)-\(ordinal)",
                                               digital: control.digitalDirections == true,
                                               asset: control.asset, ordinal: ordinal))
        }
        return result
    }
    private func addDuplicateControl(_ descriptor: DuplicateSkinControl, session: ImportedSkinSession) {
        if let key = padKey(for: descriptor.key) {
            let control = HeldButton(label(for: key))
            control.frame = descriptor.frame
            control.useSkin(true)
            control.shoulderHaptic = key == .l || key == .r
            control.accessibilityIdentifier = "pad\(label(for: key))Extra\(descriptor.ordinal)"
            control.isHidden = !game.platform.showsControl(descriptor.key)
            let source = descriptor.source
            control.changed = { [weak self] pressed in
                self?.send(key, pressed: pressed, source: source)
            }
            installDuplicate(control)
            return
        }
        switch descriptor.key {
        case "dpad":
            let pad = DirectionPad()
            pad.frame = descriptor.frame
            pad.useSkin(true)
            pad.accessibilityIdentifier = "directionPadExtra\(descriptor.ordinal)"
            let source = descriptor.source
            pad.changed = { [weak self] keys in self?.updateDirections(keys, source: source) }
            installDuplicate(pad)
        case "circle":
            let pad = CirclePad()
            pad.frame = descriptor.frame
            pad.useSkin(true)
            pad.accessibilityIdentifier = "circlePadExtra\(descriptor.ordinal)"
            pad.accessibilityLabel = descriptor.digital ? "Directional thumbstick" : "Circle pad"
            pad.setImportedArtwork(descriptor.asset.flatMap { session.images[$0] })
            pad.isHidden = (!descriptor.digital && game.platform != .threeDS) || descriptor.frame.isEmpty
            let source = descriptor.source
            pad.moved = { [weak self] x, y in
                self?.updateCircle(source: source, digital: descriptor.digital, x: x, y: y)
            }
            installDuplicate(pad)
        case "menu":
            addDuplicateAction(descriptor.frame, action: #selector(openMenu), label: "Game menu",
                               identifier: "gameMenuExtra\(descriptor.ordinal)")
        case "save":
            addDuplicateAction(descriptor.frame, action: #selector(skinSave), label: "Save state",
                               identifier: "skinQuickSaveExtra\(descriptor.ordinal)")
        case "load":
            addDuplicateAction(descriptor.frame, action: #selector(skinLoad), label: "Load state",
                               identifier: "skinQuickLoadExtra\(descriptor.ordinal)")
        default:
            break
        }
    }
    private func installDuplicate(_ control: UIView) {
        inputArea.addSubview(control)
        duplicateControls.append(control)
    }
    private func addDuplicateAction(_ frame: CGRect, action: Selector, label: String, identifier: String) {
        let button = UIButton(type: .custom)
        button.frame = frame
        button.backgroundColor = .clear
        button.isAccessibilityElement = true
        button.accessibilityLabel = label
        button.accessibilityIdentifier = identifier
        button.addTarget(self, action: action, for: .touchUpInside)
        installDuplicate(button)
    }
    private func padKey(for key: String) -> PadKey? {
        switch key {
        case "a": return .a
        case "b": return .b
        case "x": return .x
        case "y": return .y
        case "l": return .l
        case "r": return .r
        case "start": return .start
        case "select": return .select
        default: return nil
        }
    }
    private func label(for key: PadKey) -> String {
        switch key {
        case .a: return "A"
        case .b: return "B"
        case .x: return "X"
        case .y: return "Y"
        case .l: return "L"
        case .r: return "R"
        case .start: return "Start"
        case .select: return "Select"
        default: return ""
        }
    }
    private func configureFooter(_ themed: Bool, customArtwork: Bool = false, customMenu: Bool = false) {
        for (button, label, icon) in [(quickSave, "Save", "square.and.arrow.down"),
                                      (gear, "Menu", "gearshape"),
                                      (quickLoad, "Load", "arrow.counterclockwise")] {
            var config = UIButton.Configuration.plain()
            config.image = UIImage(systemName: icon)
            config.title = themed && button !== gear && view.bounds.width <= view.bounds.height ? label : nil
            config.imagePadding = 6
            config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 6, bottom: 4, trailing: 6)
            config.titleLineBreakMode = .byClipping
            config.baseForegroundColor = .white
            if themed {
                config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 14)
                config.background.backgroundColor = UIColor(white: 0.08, alpha: 1)
                config.background.strokeColor = UIColor(white: 0.4, alpha: 1)
                config.background.strokeWidth = 0.7
                config.background.cornerRadius = view.bounds.width > view.bounds.height || button === gear ? 22 : 10
                config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { value in
                    var value = value; value.font = UIFont.systemFont(ofSize: 12, weight: .medium); return value
                }
            }
            // Imported artwork normally supplies Save/Load/Menu visuals. If the
            // author did not map a menu, keep Claw's built-in gear visible so
            // the game can still be paused and exited.
            if customArtwork && (button !== gear || customMenu) {
                config.image = nil; config.title = nil
                config.background.backgroundColor = .clear
                config.background.strokeWidth = 0
            }
            // Clear any legacy normal-state image so UIButton.Configuration.image = nil
            // never leaves a ghost glyph on top of skin artwork.
            button.setImage(nil, for: .normal)
            button.configuration = config
            if button === quickLoad && !hardcorePolicy.allowsStateLoading {
                button.isEnabled = false
                button.alpha = 0.35
                button.accessibilityValue = RetroAchievementsSessionPolicy.blockedStatus
            }
            button.titleLabel?.numberOfLines = 1
            button.titleLabel?.adjustsFontSizeToFitWidth = true
            button.titleLabel?.minimumScaleFactor = 0.85
        }
    }
    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange(); view.setNeedsUpdateConstraints(); view.setNeedsLayout()
    }
    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        releaseInputs()
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: { [weak self] _ in
            self?.view.setNeedsUpdateConstraints()
            self?.view.setNeedsLayout()
        })
    }
    private func applyMenuLayout() {
        GameOrientationPolicy.mask = supportedInterfaceOrientations
        let defaults = UserDefaults.standard
        defaults.set(utilities.orientation.rawValue, forKey: "gameOrientation")
        defaults.set(utilities.opacity, forKey: "controlOpacity")
        defaults.set(utilities.showStats, forKey: "showGameStats")
        defaults.set(utilities.largerTouchScreen, forKey: "largerTouchScreen")
        defaults.set(utilities.proportionalBottomScreen, forKey: "proportionalBottomScreen")
        defaults.set(utilities.adaptStandardSkinsToDuoFold, forKey: "adaptStandardSkinsToDuoFold")
        defaults.set(utilities.skinEnabled, forKey: "controllerSkin")
        defaults.set(utilities.hideControlsWithController, forKey: GameUtilitiesModel.hideControlsKey(for: game.id))
        if utilities.landscapeLayout != .singleFullscreen { utilities.screensSwapped = false }
        LandscapeLayoutPreferences.setPreset(utilities.landscapeLayout, in: defaults)
        LandscapeLayoutPreferences.setSwapShortcut(utilities.screenSwapShortcut, in: defaults)
        defaults.set(utilities.bothScreensOnTV, forKey: GameUtilitiesModel.bothScreensKey)
        defaults.set(utilities.dimControllerDeck, forKey: GameUtilitiesModel.dimDeckKey)
        let wasAutosaving = defaults.object(forKey: "autosaveEnabled") as? Bool ?? true
        defaults.set(utilities.autosaveEnabled, forKey: "autosaveEnabled")
        let minutes = min(10, max(1, utilities.autosaveMinutes))
        if defaults.integer(forKey: "autosaveMinutes") != minutes || (!wasAutosaving && utilities.autosaveEnabled) {
            defaults.set(minutes, forKey: "autosaveMinutes")
            nextAutosave = ProcessInfo.processInfo.systemUptime + Double(minutes) * 60
        }
        releaseInputs()
        updateExternalDisplay()
        if cleanControllerView.hideOnScreenControls || controllers.isEmpty {
            scheduleControllerHintVisibility(fadeAfterDelay: false)
        }
        view.setNeedsLayout()
        menuHost?.orientationMask = supportedInterfaceOrientations
        menuHost?.setNeedsUpdateOfSupportedInterfaceOrientations()
        setNeedsUpdateOfSupportedInterfaceOrientations()
        guard requestedOrientation != utilities.orientation else { return }
        requestedOrientation = utilities.orientation
        if utilities.orientation != .automatic {
            view.window?.windowScene?.requestGeometryUpdate(.iOS(interfaceOrientations: supportedInterfaceOrientations)) { [weak self] error in
                self?.utilities.message = "Rotation: \(error.localizedDescription)"
            }
        }
    }
    private func setVolume(_ value: Double) {
        guard value.isFinite else { return }
        utilities.volume = min(1, max(0, value))
        UserDefaults.standard.set(utilities.volume, forKey: "gameVolume")
        engine.setVolume(Float(utilities.volume))
    }
    private func interruptPlayback() {
        audioSessionReady = false
        resumeAfterMenu = false
        interrupted = true
        setPaused(true)
    }
    private func refreshActiveCheats() {
        engine.reloadCheats(titleID: titleID)
        utilities.setHasActiveCheats(ThreeDSCheatStore.hasActiveCheats(titleID: titleID) || engine.hasActiveCheats)
    }
    @objc private func openMenu() {
        presentMenu()
    }
    @objc private func skinSave() { presentMenu { [weak self] in self?.confirmSave() } }
    @objc private func skinLoad() { presentMenu { [weak self] in self?.confirmRestore() } }
    private func presentMenu(afterPresentation: (() -> Void)? = nil) {
        guard loaded, !stopping, !checkingPreviousSession, !utilities.busy,
              presentedViewController == nil else { return }
        resumeAfterMenu = !paused
        let selectedSpeed = utilities.speed
        setPaused(true)
        // Pausing clears held input but preserves the user's selected speed.
        setSpeed(selectedSpeed)
        let host = GameMenuHost(rootView: GameUtilitiesOverlay(model: utilities,
            onResume: { [weak self] in self?.closeMenu(resume: true) },
            onSpeed: { [weak self] in self?.setSpeed($0) },
            onSave: { [weak self] in self?.confirmSave() },
            onRestore: { [weak self] in self?.confirmRestore() },
            onSaveAndLeave: { [weak self] in
                guard let self else { return }
                self.confirmSave(leave: true)
            },
            onLoadSlot: { [weak self] in self?.confirmRestore(slot: $0.slot) },
            onDeleteSlot: { [weak self] in self?.confirmDelete($0) },
            onStop: { [weak self] in self?.clawConfirmExit() },
            onVolume: { [weak self] in self?.setVolume($0) },
            onLayout: { [weak self] in self?.applyMenuLayout() },
            onEditControls: { [weak self] in self?.editLiveControls() },
            onCheatsChanged: { [weak self] in self?.refreshActiveCheats() }))
        host.orientationMask = supportedInterfaceOrientations
        host.modalPresentationStyle = .overFullScreen
        host.modalPresentationCapturesStatusBarAppearance = true
        host.view.backgroundColor = .clear
        menuHost = host
        present(host, animated: true) { [weak self, weak host] in
            guard let self, let host, self.menuHost === host, !self.stopping else { return }
            ControllerConsole.shared.setGameplayMenu(true, owner: self)
            if let afterPresentation {
                afterPresentation()
            } else {
                AppReviewPromptManager.shared.enterPauseMenu()
            }
        }
        host.presentationController?.delegate = self
    }
    private func closeMenu(resume: Bool) {
        guard !utilities.busy, !stopping, let host = menuHost else { return }
        ControllerConsole.shared.setGameplayMenu(false, owner: self)
        resumeAfterMenu = false
        host.dismiss(animated: true) { [weak self] in
            self?.menuHost = nil
            if resume { self?.setPaused(false) }
        }
    }
    private func editLiveControls(selectShortcut: Bool = false) {
        guard game.platform.hasHandheldOverlay, loaded, !checkingPreviousSession, !stopping, !utilities.busy,
              controlsEditorHost == nil else { return }
        returnToGameplayAfterControlEditing = menuHost == nil && !paused
        setPaused(true)
        resumeAfterMenu = false
        let openEditor: () -> Void = { [weak self] in
            guard let self, !self.stopping else { return }
            self.menuHost = nil
            let configuration = HandheldControlsConfiguration.load(system: self.game.platform)
            self.handheldConfiguration = HandheldControlsConfiguration(enabled: true,
                movement: configuration.movement, combos: configuration.combos, opacity: configuration.opacity,
                portrait: configuration.portrait, landscape: configuration.landscape)
            self.view.setNeedsLayout(); self.view.layoutIfNeeded()
            let editor = HandheldControlsEditor(initialSystem: self.game.platform, liveCanvas: self.view.bounds.size,
                initialSelection: selectShortcut ? .edit : .dpad) { [weak self] saved in
                self?.finishControlEditing(saved: saved)
            }
            self.installControlsEditor(editor)
        }
        if let menu = menuHost {
            ControllerConsole.shared.setGameplayMenu(false, owner: self)
            menu.dismiss(animated: false, completion: openEditor)
        }
        else { openEditor() }
    }
    @objc private func openControlEditor() {
        guard menuHost == nil, controlsEditorHost == nil, !paused else { return }
        InterfaceHaptics.action()
        editLiveControls(selectShortcut: true)
    }
    private func layoutControlShortcut(safe: CGRect) {
        editControlsShortcut.isHidden = cleanControllerView.hideOnScreenControls
            || !game.platform.hasHandheldOverlay || !loaded || stopping || controlsEditorHost != nil
        editControlsShortcut.isEnabled = utilities.ready && !utilities.busy && !paused
        guard !editControlsShortcut.isHidden else { return }
        let layout = (view.bounds.width > view.bounds.height ? handheldConfiguration?.landscape : handheldConfiguration?.portrait)
            ?? HandheldControlLayout()
        let foldSplit = currentFold.split(in: safe)
        let bounds = foldSplit?.second ?? view.bounds
        let targetSafe = foldSplit?.second ?? safe
        editControlsShortcut.frame = (usingHandheldOverlay ? lastHandheldFrames[.edit] : nil)
            ?? layout.frames(in: bounds, system: game.platform, safeArea: targetSafe)[.edit] ?? .zero
        editControlsShortcut.alpha = gear.alpha
    }
    private func installControlsEditor(_ editor: HandheldControlsEditor) {
        let host = UIHostingController(rootView: editor)
        controlsEditorHost = host
        host.view.backgroundColor = .clear
        host.view.isOpaque = false
        addChild(host); host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view); host.didMove(toParent: self)
        inputArea.isHidden = true; gear.isHidden = true; status.isHidden = true
        editControlsShortcut.isHidden = true
    }
    private func finishControlEditing(saved: Bool) {
        guard controlsEditorHost != nil else { return }
        removeControlsEditor()
        inputArea.isHidden = false; gear.isHidden = false
        handheldConfiguration = .load(system: game.platform)
        view.setNeedsLayout(); view.layoutIfNeeded()
        guard !stopping else { return }
        let resume = saved || returnToGameplayAfterControlEditing
        returnToGameplayAfterControlEditing = false
        if resume { setPaused(false) }
        else { presentMenu() }
    }
    private func removeControlsEditor() {
        guard let host = controlsEditorHost else { return }
        host.willMove(toParent: nil); host.view.removeFromSuperview(); host.removeFromParent()
        controlsEditorHost = nil
    }
    func presentationControllerShouldDismiss(_ presentationController: UIPresentationController) -> Bool {
        !utilities.busy && !stopping
    }
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        ControllerConsole.shared.setGameplayMenu(false, owner: self)
        menuHost = nil
        let resume = resumeAfterMenu
        resumeAfterMenu = false
        if resume { setPaused(false) }
    }
    private var alertPresenter: UIViewController { menuHost ?? self }
    private func presentPrompt(title: String, message: String, confirmTitle: String,
                               destructive: Bool = false, initialName: String? = nil,
                               onCancel: @escaping () -> Void = {},
                               onConfirm: @escaping (String) -> Void) {
        let host = UIHostingController(rootView: ClawGamePrompt(title: title, message: message,
            confirmTitle: confirmTitle, destructive: destructive, initialName: initialName,
            onCancel: onCancel, onConfirm: onConfirm).modifier(ClawStyle()).statusBarHidden(true))
        host.view.backgroundColor = .clear
        host.modalPresentationStyle = .overFullScreen
        host.modalTransitionStyle = .crossDissolve
        alertPresenter.present(host, animated: true)
    }
    private func send(_ code: PadKey, pressed: Bool, source: String = "touch") {
        guard loaded, !paused, !stopping, !inputLocked else { return }
        // Sources are unioned: a controller release must not cancel the same
        // button held on the touch overlay, and a duplicate visual region must
        // not release an input still held by the primary region (or another
        // duplicate).
        if let nowPressed = held.set(code, pressed: pressed, source: source) {
            engine.button(code.rawValue, nowPressed)
        }
    }
    private func releaseInputs() {
        for code in held.allInputs { engine.button(code.rawValue, false) }
        held.removeAll()
        circle.reset(); dpad.reset(); face.reset(); bottom.cancelTouch()
        [leftShoulder, rightShoulder, selectButton, startButton].forEach { $0.reset() }
        comboButtons.values.forEach { $0.reset() }
        resetDuplicateControls()
        clearAnalogInputs()
        engine.touch(0, 0, false)
    }
    private func resetDuplicateControls() {
        for control in duplicateControls {
            (control as? HeldButton)?.reset()
            (control as? DirectionPad)?.reset()
            (control as? CirclePad)?.reset()
        }
    }
    private func connectControllers() {
        controllers = GCController.controllers()
        controllerReleaseRequired.formIntersection(controllers.map(ObjectIdentifier.init))
        view.setNeedsLayout()
        if loaded && !stopping {
            if !controllers.isEmpty && controllerHintHost == nil {
                let host = UIHostingController(rootView: ConsoleControllerHints(gameplay: true))
                host.sizingOptions = .intrinsicContentSize
                addChild(host)
                host.view.backgroundColor = .clear
                host.view.isUserInteractionEnabled = false
                host.view.translatesAutoresizingMaskIntoConstraints = false
                view.insertSubview(host.view, belowSubview: controllerDeckShade)
                NSLayoutConstraint.activate([
                    host.view.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
                    host.view.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -4),
                    host.view.widthAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.widthAnchor, constant: -16),
                ])
                host.didMove(toParent: self)
                controllerHintHost = host
            }
            scheduleControllerHintVisibility(fadeAfterDelay: !controllers.isEmpty)
        }
    }

    private func scheduleControllerHintVisibility(fadeAfterDelay: Bool) {
        controllerHintFadeTask?.cancel()
        controllerHintFadeTask = nil
        guard let hintView = controllerHintHost?.view else { return }
        if controllers.isEmpty || cleanControllerView.hideOnScreenControls {
            hintView.isHidden = true
            hintView.alpha = 0
            return
        }
        hintView.isHidden = false
        guard fadeAfterDelay else {
            hintView.alpha = 0
            return
        }
        hintView.alpha = 1
        controllerHintFadeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2.2))
            guard let self, !Task.isCancelled, !self.controllers.isEmpty,
                  !self.cleanControllerView.hideOnScreenControls else { return }
            UIView.animate(withDuration: 0.35) {
                self.controllerHintHost?.view.alpha = 0
            }
        }
    }

    @objc private func handleCleanViewMenuGesture() {
        guard cleanControllerView.hideOnScreenControls, loaded, !paused, !stopping, menuHost == nil else { return }
        openMenu()
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard cleanControllerView.hideOnScreenControls, loaded, !paused, !stopping, menuHost == nil else { return false }
        if let tap = gestureRecognizer as? UITapGestureRecognizer, tap.numberOfTapsRequired == 2 {
            let safe = view.bounds.inset(by: view.safeAreaInsets)
            let corner = CGRect(x: max(safe.minX, safe.maxX - 88), y: safe.minY,
                                width: min(88, safe.width), height: min(88, safe.height))
            return corner.contains(touch.location(in: view))
        }
        return true
    }

    private func handleController(_ controller: GCController, commands: Set<ConsoleCommand>) -> Bool {
        guard loaded, !stopping else { return true }
        let id = ObjectIdentifier(controller)
        let menuCommand = GameplayMenuCommand(commands: commands, menu: menuHost != nil,
            blocked: utilities.busy || checkingPreviousSession || controlsEditorHost != nil)
        if menuCommand == .open || menuCommand == .close {
            controllerReleaseRequired.insert(id)
            if let menu = menuHost {
                if menu.presentedViewController == nil { closeMenu(resume: true) }
            } else if presentedViewController == nil {
                openMenu()
            }
            return true
        }
        if let menu = menuHost {
            controllerReleaseRequired.insert(id)
            if menuCommand == .back, utilities.ready {
                if let modal = menu.presentedViewController, !modal.isModalInPresentation {
                    modal.dismiss(animated: true)
                    ControllerConsole.shared.resetFocus()
                } else if !ControllerConsole.shared.goBack(dismissModal: false) {
                    closeMenu(resume: true)
                }
                return true
            }
            return false
        }
        if presentedViewController != nil || controlsEditorHost != nil {
            controllerReleaseRequired.insert(id)
            return true
        }
        guard !paused, !inputLocked, displayHandoff == nil else { return true }
        let mappings: [(GCControllerButtonInput, PadKey)]
        let dpad: GCControllerDirectionPad
        var stick: GCControllerDirectionPad?
        let canSwapScreens = game.platform.dualScreen && !displayRoute.usesTV &&
            view.bounds.width > view.bounds.height && utilities.landscapeLayout == .singleFullscreen
        let usesR3ForSwap = canSwapScreens && utilities.screenSwapShortcut == .r3
        if let pad = controller.extendedGamepad {
            let swapInput = canSwapScreens
                ? (utilities.screenSwapShortcut == .l3 ? pad.leftThumbstickButton
                    : utilities.screenSwapShortcut == .r3 ? pad.rightThumbstickButton : nil)
                : nil
            if let swapInput, swapInput.isPressed {
                if !swapShortcutHeld.contains(id) {
                    swapShortcutHeld.insert(id)
                    utilities.screensSwapped.toggle()
                    view.setNeedsLayout()
                }
            } else {
                swapShortcutHeld.remove(id)
            }
            // Position-based guest mapping: south = B, east = A, north = X.
            mappings = [(pad.buttonA, .b), (pad.buttonB, .a), (pad.buttonX, .y), (pad.buttonY, .x),
                        (pad.leftShoulder, .l), (pad.rightShoulder, .r)] +
                (pad.buttonOptions.map { [($0, PadKey.select)] } ?? []) +
                (!usesR3ForSwap ? (pad.rightThumbstickButton.map { [($0, PadKey.start)] } ?? []) : [])
            dpad = pad.dpad
            stick = pad.leftThumbstick
        } else if let pad = controller.microGamepad {
            mappings = [(pad.buttonA, .b), (pad.buttonX, .a)]
            dpad = pad.dpad
        } else { return true }
        let inputs = mappings + [
            (dpad.up, .up), (dpad.down, .down), (dpad.left, .left), (dpad.right, .right)]
        let x = stick?.xAxis.value ?? 0
        let y = stick?.yAxis.value ?? 0
        if controllerReleaseRequired.contains(id) {
            if !inputs.contains(where: { $0.0.isPressed }) && max(abs(x), abs(y)) < 0.2 {
                controllerReleaseRequired.remove(id)
            }
            return true
        }
        let source = "controller-\(id)"
        for (input, key) in inputs { send(key, pressed: input.isPressed, source: source) }
        updateAnalog(source: source, x: x, y: y)
        return true
    }

    private func setSpeed(_ value: Int) {
        guard loaded, !stopping, !utilities.busy else { return }
        utilities.speed = [1, 2, 4].contains(value) ? value : 1
        engine.setSpeed(Int32(utilities.speed))
        if displayOptions & ThreeDSDisplay.framesBit != 0 { Claw3DSResetDisplay() }
        updateSpeedButtons()
        switch utilities.speed {
        case 2: utilities.message = "Target 2× speed · Faster, higher-pitched game audio."
        case 4: utilities.message = "Target 4× speed · Game audio muted."
        default: utilities.message = "Normal speed"
        }
    }
    private func updateSpeedButtons() {
        let accentName = UserDefaults.standard.string(forKey: "clawAccent") ?? ClawAccent.orange.rawValue
        let accentChoice = ClawAccent(rawValue: accentName) ?? .orange
        let accent = UIColor(accentChoice == .custom
            ? ClawAccent.customColor(UserDefaults.standard.object(forKey: "clawCustomAccentRGB") as? Int
                ?? ClawAccent.defaultCustomRGB)
            : accentChoice.color)
        for combo in lastCombos {
            guard let speed = combo.speed, let button = comboButtons[combo.key] else { continue }
            let active = utilities.speed == speed
            button.accessibilityValue = active ? "On" : "Off"
            guard button.isSelected != active else { continue }
            button.isSelected = active
            var style = button.configuration
            style?.baseBackgroundColor = active ? accent.withAlphaComponent(0.85) : .black.withAlphaComponent(0.55)
            style?.background.strokeColor = active ? accent : UIColor.white.withAlphaComponent(0.65)
            button.configuration = style
        }
    }
    @discardableResult private func requestState(restore: Bool, slot: Int? = nil, name: String = "") -> Bool {
        guard loaded, !stopping, !utilities.busy else { return false }
        if restore && !hardcorePolicy.allowsStateLoading {
            utilities.message = RetroAchievementsSessionPolicy.blockedStatus
            return false
        }
        let selected = slot ?? utilities.selectedSlot
        if restore || selected < 9 { releaseInputs() }
        let accepted = restore ? engine.restore(Int32(selected)) : engine.save(Int32(selected))
        guard accepted else {
            utilities.message = "The game is busy. Try again in a moment."
            return false
        }
        if restore && importedSkinsDisplayForm != nil {
            skinPrepTask?.cancel()
            skinPrepTask = nil
        }
        pendingSlot = selected; pendingName = name; stateRequestPending = true
        utilities.busy = true
        if restore && engine.is3DS { showRestoreCurtain(slot: selected) }
        utilities.message = restore ? "Loading slot \(selected)…" : "Saving slot \(selected)…"
        gear.isEnabled = false
        menuHost?.isModalInPresentation = true
        inputArea.isUserInteractionEnabled = !paused && !inputLocked
        return true
    }
    private func confirmRestore(slot: Int? = nil) {
        guard loaded, !stopping, !utilities.busy else { return }
        guard hardcorePolicy.allowsStateLoading else {
            utilities.message = RetroAchievementsSessionPolicy.blockedStatus
            return
        }
        let wasPaused = paused
        setPaused(true)
        let selected = slot ?? utilities.selectedSlot
        presentPrompt(title: "Load slot \(selected)?", message: "Your current progress will be replaced by this snapshot.",
                      confirmTitle: "Load", onCancel: { [weak self] in self?.setPaused(wasPaused) }) { [weak self] _ in
            self?.requestState(restore: true, slot: selected)
        }
    }
    private func refreshStates(recordName: String? = nil, slot: Int = 1, completion: @escaping @MainActor () -> Void = {}) {
        let title = titleID
        let engine = engine, queue = DispatchQueue.global(qos: .utility)
        Task { [weak self, stateStore] in
            do {
                let entries: [SaveEntry]
                if let name = recordName {
                    entries = try await stateStore.record(title: title, slot: slot, name: name)
                    guard self?.stopping == false else { return }
                    let image: Data? = await withCheckedContinuation { continuation in
                        queue.async { continuation.resume(returning: engine.savePreview(title: title, slot: slot)) }
                    }
                    guard self?.stopping == false else { return }
                    if let image, let saved = entries.first(where: { $0.slot == slot }) {
                        try? await stateStore.storePreview(image, title: title, slot: slot, savedAt: saved.date)
                    }
                }
                else { entries = try await stateStore.list(title: title) }
                guard let self, !self.stopping else { return }
                self.utilities.states = entries
            } catch { self?.utilities.message = "Save list: \(error.localizedDescription)" }
            completion()
        }
    }
    private func checkPreviousSession() {
        let title = titleID
        Task { [weak self, stateStore] in
            do {
                let entries = try await stateStore.list(title: title)
                guard let self, !self.stopping else { return }
                self.utilities.states = entries
                guard let recent = entries.first else {
                    self.finishSessionCheck(); self.setPaused(false); return
                }
                self.previousSession = recent
                self.presentPreviousSession()
            } catch {
                self?.utilities.message = "Save list: \(error.localizedDescription)"
                self?.finishSessionCheck()
                self?.setPaused(false)
            }
        }
    }
    private func finishSessionCheck() {
        guard !stopping else { return }
        checkingPreviousSession = false
        previousSession = nil
        utilities.ready = true
        gear.isEnabled = !utilities.busy
    }
    private func presentPreviousSession() {
        guard loaded, !stopping, checkingPreviousSession, let recent = previousSession,
              UIApplication.shared.applicationState == .active,
              view.window != nil, presentedViewController == nil else { return }
        let alert = UIAlertController(title: "Previous session found—continue?",
            message: "\(recent.label) · \(recent.date.formatted(date: .abbreviated, time: .standard))",
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Start Normally", style: .cancel) { [weak self] _ in
            self?.finishSessionCheck(); self?.setPaused(false)
        })
        alert.addAction(UIAlertAction(title: "Continue", style: .default) { [weak self] _ in
            guard let self else { return }
            self.finishSessionCheck()
            self.continueAfterRestore = self.requestState(restore: true, slot: recent.slot)
            if !self.continueAfterRestore { self.continueNormalBootAfterRestoreFailure() }
        })
        present(alert, animated: true)
    }
    private func confirmSave(leave: Bool = false) {
        guard loaded, !stopping, !utilities.busy else { return }
        let slot = utilities.selectedSlot
        let existing = utilities.states.first { $0.slot == slot }
        presentPrompt(title: existing == nil ? "Save to slot \(slot)?" : "Overwrite slot \(slot)?",
                      message: existing == nil ? "Create a manual save of your current progress." : "This replaces the previous snapshot in this slot.",
                      confirmTitle: "Save", initialName: existing?.name ?? "") { [weak self] name in
            guard let self else { return }
            let accepted = self.requestState(restore: false, slot: slot, name: name)
            self.saveAndLeave = leave && accepted
        }
    }
    private func confirmDelete(_ entry: SaveEntry) {
        guard !utilities.busy, !stopping else { return }
        presentPrompt(title: "Delete this save?", message: "\(entry.label) · Slot \(entry.slot). This cannot be undone.",
                      confirmTitle: "Delete", destructive: true) { [weak self] _ in
            guard let self else { return }
            self.utilities.busy = true
            let title = self.titleID
            Task { [weak self, stateStore] in
                do {
                    let entries = try await stateStore.delete(title: title, slot: entry.slot)
                    self?.utilities.states = entries
                } catch { self?.utilities.message = error.localizedDescription }
                self?.utilities.busy = false
            }
        }
    }
    private func scheduleAutosave() {
        schedulingAutosave = true
        let title = titleID
        Task { [weak self, stateStore] in
            do {
                let slot = try await stateStore.autosaveSlot(title: title)
                guard let self, !self.stopping else { return }
                if !self.paused { _ = self.requestState(restore: false, slot: slot) }
            } catch { self?.utilities.message = "Auto Save: \(error.localizedDescription)" }
            self?.nextAutosave = ProcessInfo.processInfo.systemUptime + Self.autosaveInterval
            self?.schedulingAutosave = false
        }
    }
    private func setPaused(_ value: Bool) {
        guard loaded, !stopping else { return }
        if !value && UIApplication.shared.applicationState != .active {
            interrupted = true
            view.setNeedsLayout()
            return
        }
        if !value && paused {
            if audioSessionReady {
                applyPausedState(false)
                return
            }
            status.text = "Resuming…"
            audioActivation.request(on: worker, activate: {
                try AVAudioSession.sharedInstance().setActive(true)
            }) { [weak self] error in
                guard let self, self.loaded, !self.stopping,
                      Self.activeFrontend == self.frontendID,
                      UIApplication.shared.applicationState == .active else { return }
                if let error {
                    self.audioSessionReady = false
                    self.status.text = "Audio is unavailable. Try Resume again after the interruption."
                    self.utilities.message = "Audio: \(error)"
                    return
                }
                self.audioSessionReady = true
                self.applyPausedState(false)
            }
            return
        }
        if value {
            audioActivation.cancel()
            releaseInputs()
            if !utilities.busy { utilities.message = "Paused" }
        }
        applyPausedState(value)
    }
    private func layoutRestoreCurtain() {
        restoreCurtain.frame = displayRoute.usesTV ? handsetGameFrame : top.frame
        restoreBottomVeil.frame = displayRoute == .both ? .zero : bottom.frame
        restorePicture.frame = restoreCurtain.bounds
        restoreSpinner.center = CGPoint(x: restoreCurtain.bounds.midX, y: restoreCurtain.bounds.midY)
        restoreRecovery.frame = CGRect(x: max(0, restoreCurtain.bounds.midX - 80),
            y: max(0, restoreCurtain.bounds.maxY - 52), width: min(160, restoreCurtain.bounds.width), height: 44)
    }
    private func showRestoreCurtain(slot: Int, titleOverride: UInt64? = nil) {
        let title = titleOverride ?? titleID
        if restoringDisplay && curtainSlot == slot && curtainTitle == title { return }
        curtainTicket += 1
        let ticket = curtainTicket
        curtainSlot = slot; curtainTitle = title
        restoringDisplay = true
        top.runEffects(false)
        externalHost?.showRestoreCurtain(true)
        curtainStarted = ProcessInfo.processInfo.systemUptime
        restoreCurtain.layer.removeAllAnimations()
        restoreCurtain.alpha = 1; restorePicture.image = nil
        restoreCurtain.isHidden = false; restoreBottomVeil.isHidden = false
        restoreRecovery.isHidden = true
        restoreSpinner.startAnimating()
        restoreSpinner.isAccessibilityElement = true
        restoreSpinner.accessibilityLabel = slot > 0 ? "Restoring saved game" : "Starting game"
        layoutRestoreCurtain()
        restorePollTimer?.invalidate()
        restorePollTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                // Until this load succeeds, native readiness can still belong to the previous game.
                guard let self, self.loaded, self.restoringDisplay, !self.stopping else { return }
                // A paused Continue cannot present until the state handoff
                // resumes the guest. Don't wait for the 500 ms stats tick.
                if self.continueAfterRestore { self.pollStateRequest() }
                guard self.restoringDisplay, !self.utilities.busy,
                      self.engine.restoreDisplayReady() else { return }
                self.hideRestoreCurtain()
            }
        }
        Task { [weak self, stateStore] in
            guard let entries = try? await stateStore.list(title: title),
                  let entry = entries.first(where: { $0.slot == slot }),
                  let url = try? await stateStore.preview(title: title, entry: entry),
                  let self, self.curtainTicket == ticket else { return }
            DispatchQueue.global(qos: .utility).async { [weak self] in
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceThumbnailMaxPixelSize: 1600,
                        kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { return }
                let image = UIImage(cgImage: decoded)
                DispatchQueue.main.async {
                    guard let self, self.curtainTicket == ticket, self.restoringDisplay else { return }
                    self.restorePicture.image = image
                }
            }
        }
    }
    private func hideRestoreCurtain() {
        guard restoringDisplay else { return }
        restoringDisplay = false
        restorePollTimer?.invalidate()
        restorePollTimer = nil
        LaunchTiming.shared.mark(.firstFramePresented)
        top.runEffects(!paused && !stopping && displayHandoff == nil)
        externalHost?.showRestoreCurtain(false)
        curtainTicket += 1
        let ticket = curtainTicket
        restoreSpinner.stopAnimating()
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.2, animations: {
            self.restoreCurtain.alpha = 0
        }, completion: { [weak self] _ in
            guard let self, self.curtainTicket == ticket else { return }
            self.restoreCurtain.isHidden = true; self.restorePicture.image = nil
            self.restoreBottomVeil.isHidden = true
        })
        inputArea.isUserInteractionEnabled = !paused && !inputLocked
        ControlHaptics.shared.setActive(!paused && !inputLocked)
        view.setNeedsLayout()
    }
    private func updateThermalState() {
        guard loaded, !stopping else { return }
        let thermal = Int(ProcessInfo.processInfo.thermalState.rawValue)
        engine.setThermalState(Int32(thermal))
        top.updateDisplayPacing(gameFPS: 0, thermalState: max(thermal, Int(engine.appliedThermalState())))
    }
    private func applyPausedState(_ value: Bool) {
        ClawResetFrameTimes() // A pause is not a slow frame.
        if !value { ControllerConsole.shared.setGameplayMenu(false, owner: self) }
        if value { checkpointPlaytime() }
        else if loaded && !stopping {
            playtimeClock.resume(at: ProcessInfo.processInfo.systemUptime)
            AppReviewPromptManager.shared.enterGameplay()
        }
        paused = value
        if !value { interrupted = false }
        ControlHaptics.shared.setActive(!value && !inputLocked)
        if !value { updateThermalState() }
        top.runEffects(!value && !restoringDisplay && displayHandoff == nil && !stopping,
                       preserveObservedFPS: !value)
        if !value {
            memoryLifecycle.willResume(title: titleID, running: engine.isRunning(),
                ready: loaded && !stopping && Self.activeFrontend == frontendID &&
                    !checkingPreviousSession && !stateRequestPending)
        }
        engine.pause(value)
        inputArea.isUserInteractionEnabled = !value && !inputLocked
        status.text = value ? "Paused" : "Resuming…"
        if !value { scheduleControllerHintVisibility(fadeAfterDelay: true) }
        if !value && !restoringDisplay && !engine.is3DS {
            LaunchTiming.shared.mark(.firstFramePresented)
        }
        view.setNeedsLayout()
    }
    private func pollStateRequest() {
        if utilities.busy && stateRequestPending {
            let operation = engine.stateStatus()
            if operation != 1 {
                stateRequestPending = false
                switch operation {
                case 2: utilities.message = "Slot \(pendingSlot) saved."
                case 3:
                    memoryLifecycle.didRestore()
                    utilities.message = "Slot \(pendingSlot) loaded. Tap Resume to continue."
                default: utilities.message = String(cString: engine.stateError())
                }
                if operation != 3 { hideRestoreCurtain() }
                let shouldResume = continueAfterRestore
                continueAfterRestore = false
                let shouldLeave = saveAndLeave && operation == 2
                saveAndLeave = false
                // Finish metadata before enabling exit or a second save. The
                // library can then immediately show the correct name/frame.
                refreshStates(recordName: operation == 2 ? pendingName : nil, slot: pendingSlot) { [weak self] in
                    guard let self, !self.stopping else { return }
                    self.utilities.busy = false
                    self.gear.isEnabled = true
                    self.menuHost?.isModalInPresentation = false
                    self.inputArea.isUserInteractionEnabled = !self.paused && !self.inputLocked
                    if shouldResume {
                        if operation == 3 { self.setPaused(false) }
                        else if self.engine.isRunning() { self.continueNormalBootAfterRestoreFailure() }
                    }
                    if shouldLeave { self.finish() }
                }
            }
        }
    }
    private func sample() {
        guard loaded, !stopping else { return }
        let uptime = ProcessInfo.processInfo.systemUptime
        if restoringDisplay && !utilities.busy && engine.restoreDisplayReady() { hideRestoreCurtain() }
        if restoringDisplay && uptime - curtainStarted > 15 { restoreRecovery.isHidden = false }
        if uptime >= nextMemoryHeadroomCheck {
            nextMemoryHeadroomCheck = uptime + 2
            let available = engine.availableMemoryBytes()
            if available > 0 && available < 192 * 1024 * 1024 { engine.memoryPressure() }
        }
        pollStateRequest()
        if !engine.isRunning() {
            timer?.invalidate()
            if engine.didRequestShutdown() {
                finish()
                return
            }
            worker.async { [self] in
                let error = String(cString: engine.lastError())
                DispatchQueue.main.async {
                    guard !self.stopping else { return }
                    self.showError(error.isEmpty ? "The game stopped." : error)
                }
            }
            return
        }
        if !paused { logPerformance(uptime: uptime) }
        if utilities.autosaveEnabled, !paused, !utilities.busy, !restoringDisplay, !schedulingAutosave,
           ProcessInfo.processInfo.systemUptime >= nextAutosave { scheduleAutosave() }
        let thermal = engine.appliedThermalState()
        if !engine.is3DS {
            if utilities.showStats && !paused {
                performanceHUD.content = .fpsOnly(engine.fps())
                layoutPerformanceHUD(safe: currentSafeRect())
            } else if !performanceHUD.isHidden {
                performanceHUD.isHidden = true
            }
            return
        }
        if !paused {
            let stats = Claw3DSDisplayStats()
            top.updateDisplayPacing(
                gameFPS: stats.pacing, // A partial count would undo its own switch forever.
                thermalState: max(Int(ProcessInfo.processInfo.thermalState.rawValue), Int(thermal))
            )
            let activeScale = Int(Claw3DSActiveResolution())
            if activeScale != lastGraphicsScale {
                lastGraphicsScale = activeScale
                utilities.graphics = ThreeDSDisplay.pauseSubtitle(
                    scale: activeScale, options: displayOptions
                )
            }
            if utilities.showStats {
                performanceHUD.content = .format3DS(
                    game: stats.game, display: stats.display, generated: stats.generated,
                    frameGenerationEnabled: displayOptions & ThreeDSDisplay.framesBit != 0,
                    frameStatus: top.displayReason(String(cString: stats.frameStatus)),
                    speedMultiplier: utilities.speed
                )
                layoutPerformanceHUD(safe: currentSafeRect())
            } else if !performanceHUD.isHidden {
                performanceHUD.isHidden = true
            }
        }
    }
    private func logPerformance(uptime: TimeInterval) {
        guard performanceLog.isDue(uptime) else { return }
        let display: ClawDisplayStats? = engine.is3DS ? Claw3DSDisplayStats() : nil
        performanceLog.write(
            uptime: uptime, system: game.platform.title,
            gameFPS: display?.game ?? engine.fps(), displayFPS: display?.display ?? engine.fps(),
            generatedFPS: display?.generated ?? 0, frames: ClawTakeFrameTimes(),
            availableBytes: engine.availableMemoryBytes(), speed: utilities.speed
        )
    }
    @objc private func clawGraphicsStatus() {
        guard !stopping, !checkingPreviousSession, engine.metalFXStatus() == -1,
              presentedViewController == nil else { return }
        let reason = String(cString: engine.metalFXError())
        let alert = UIAlertController(title: "MetalFX fallback", message: reason.isEmpty
            ? "MetalFX could not start. Native rendering is active." : reason, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        alertPresenter.present(alert, animated: true)
    }
    @objc private func clawConfirmExit() {
        setPaused(true)
        presentPrompt(title: "Stop game?", message: "Your last in-game save is kept. Unsaved progress will be lost.",
                      confirmTitle: "Stop", destructive: true) { [weak self] _ in self?.finish() }
    }
    private func continueNormalBootAfterRestoreFailure() {
        // Both engines stop themselves if deserialization touched unsafe state.
        // Only an intact, still-running boot may continue after a rejected file.
        guard engine.isRunning(), !stopping else { return }
        utilities.message = "The save state could not be loaded. Starting normally; your save file is unchanged."
        setPaused(false)
    }
    private func showError(_ message: String) {
        guard !stopping else { return }
        top.runEffects(false)
        RetroAchievementsManager.shared.detachGame()
        RetroAchievementsManager.shared.endSession()
        skinPrepTask?.cancel()
        skinPrepTask = nil
        hideRestoreCurtain()
        checkpointPlaytime()
        ControlHaptics.shared.setActive(false)
        audioActivation.cancel()
        timer?.invalidate()
        utilities.ready = false
        inputArea.isUserInteractionEnabled = false
        gear.isEnabled = false
        let alert = UIAlertController(title: "Game could not continue", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Back to library", style: .default) { [weak self] _ in self?.finish() })
        alertPresenter.present(alert, animated: true)
    }
    func stopForRemoval() { finish(returnToLibrary: false) }
    private func checkpointPlaytime() {
        let seconds = playtimeClock.pause(at: ProcessInfo.processInfo.systemUptime)
        if seconds > 0 { onPlaytime?(seconds) }
    }
    private func finish(returnToLibrary: Bool = true) {
        guard !stopping else { return }
        top.runEffects(false)
        RetroAchievementsManager.shared.detachGame()
        RetroAchievementsManager.shared.endSession()
        guard Self.activeFrontend == frontendID else {
            stopping = true
            if returnToLibrary { onExit() }
            return
        }
        checkpointPlaytime()
        stopping = true
        removeControlsEditor()
        controllerHintFadeTask?.cancel()
        controllerHintFadeTask = nil
        displayHandoff?.cancel()
        displayHandoff = nil
        skinPrepTask?.cancel()
        skinPrepTask = nil
        importedSkinsGeneration += 1
        importedSkinsLoading = false
        ControlHaptics.shared.setActive(false)
        audioActivation.cancel()
        utilities.ready = false
        utilities.speed = 1
        releaseInputs()
        engine.requestStop()
        timer?.invalidate()
        restorePollTimer?.invalidate()
        restorePollTimer = nil
        inputArea.isUserInteractionEnabled = false
        gear.isEnabled = false
        status.text = "Stopping…"
        ControllerConsole.shared.setGameplayMenu(false, owner: self)
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        worker.async { [self] in
            engine.stop()
            DispatchQueue.main.async { [self] in
                loaded = false
                ControllerConsole.shared.releaseGameplayOwner(self)
                if externalHost != nil { applyExternalRoute(.handset, host: nil) }
                if #available(iOS 27.0, *), let displayAccessory {
                    unregisterSceneAccessory(displayAccessory)
                    self.displayAccessory = nil
                }
                if Self.activeFrontend == frontendID {
                    GameOrientationPolicy.mask = .allButUpsideDown
                    UIApplication.shared.isIdleTimerDisabled = Self.originalIdleSetting ?? false
                    Self.originalIdleSetting = nil
                    Self.activeFrontend = nil
                    // Queue deactivation before a replacement can queue its load.
                    worker.async { [self] in
                        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
                        DispatchQueue.main.async { [self] in
                            if returnToLibrary { onExit() }
                        }
                    }
                } else if returnToLibrary {
                    onExit()
                }
            }
        }
    }
    deinit {
        timer?.invalidate()
        restorePollTimer?.invalidate()
        skinPrepTask?.cancel()
        displayHandoff?.cancel()
        controllerHintFadeTask?.cancel()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }
}

struct ClawGamePrompt: View {
    let title: String
    let message: String
    let confirmTitle: String
    let destructive: Bool
    let initialName: String?
    var cancelTitle: String? = "Cancel"
    let onCancel: () -> Void
    let onConfirm: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.clawAccent) private var accent
    @State private var name = ""
    @State private var confirmed: Bool?
    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 0) {
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 16) {
                    Text(title).font(.title3.bold())
                    Text(message).font(.subheadline).foregroundStyle(.secondary)
                    if initialName != nil {
                        TextField("Optional save name", text: $name)
                            .textInputAutocapitalization(.sentences)
                            .accessibilityIdentifier("saveName")
                            .padding(14).background(ClawPalette.subtleFill, in: RoundedRectangle(cornerRadius: 14))
                    }
                    HStack(spacing: 10) {
                        if let cancelTitle {
                            Button { confirmed = false; dismiss() } label: {
                                Text(cancelTitle).frame(maxWidth: .infinity, minHeight: 48)
                                    .consoleGlass(radius: 100).contentShape(Capsule())
                            }.accessibilityIdentifier("promptCancel")
                        }
                        Button { confirmed = true; dismiss() } label: {
                            Text(confirmTitle).frame(maxWidth: .infinity, minHeight: 48)
                                .background(destructive ? Color.red.opacity(0.82) : accent.clawSelectionFill, in: Capsule())
                                .foregroundStyle(.white).contentShape(Capsule())
                        }.accessibilityIdentifier("promptConfirm")
                    }.font(.subheadline.weight(.semibold)).buttonStyle(ConsolePressStyle())
                }.padding(20).frame(maxWidth: 400)
                    .background(ClawPalette.card, in: RoundedRectangle(cornerRadius: 30, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 30, style: .continuous).strokeBorder(ClawPalette.border, lineWidth: 1))
                    .padding(20).accessibilityElement(children: .contain).accessibilityIdentifier("gamePrompt")
                Spacer(minLength: 0)
                }.frame(minHeight: geometry.size.height)
            }.frame(maxWidth: .infinity)
        }.background(Color.black.opacity(0.58)).onAppear { name = initialName ?? "" }
            .onDisappear {
                guard let confirmed else { return }
                if confirmed { onConfirm(name) } else { onCancel() }
            }
    }
}
