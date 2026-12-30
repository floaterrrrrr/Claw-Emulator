// SPDX-License-Identifier: GPL-3.0-or-later
import Combine
import SwiftUI

@MainActor final class GameUtilitiesModel: ObservableObject {
    static func hideControlsKey(for gameID: UUID) -> String { "hideControlsWithController.\(gameID.uuidString)" }
    static let bothScreensKey = "externalDisplayBothScreens"
    static let dimDeckKey = "externalDisplayDimDeck"

    let gameID: UUID
    @Published var titleID: UInt64 = 0
    @Published var gameName = "Game"
    @Published var system: GameSystem = .threeDS
    @Published var states: [SaveEntry] = []
    @Published var selectedSlot = 1
    @Published var autosaveEnabled: Bool
    @Published var autosaveMinutes: Int
    @Published var ready = false
    @Published var busy = false
    @Published var speed = 1
    @Published var message = "Save a snapshot of your progress."
    @Published var graphics = "Loading…"
    @Published var volume: Double
    @Published var opacity: Double
    @Published var orientation: GameplayOrientation
    @Published var showStats: Bool
    @Published var largerTouchScreen: Bool
    @Published var proportionalBottomScreen: Bool
    @Published var adaptStandardSkinsToDuoFold: Bool
    @Published var skinEnabled: Bool
    @Published var hideControlsWithController: Bool
    @Published var landscapeLayout: DualScreenLandscapePreset
    @Published var screenSwapShortcut: DualScreenSwapShortcut
    @Published var screensSwapped = false
    @Published var stateLoadingBlocked = false
    @Published var externalDisplayConnected = false
    @Published var bothScreensOnTV: Bool
    @Published var dimControllerDeck: Bool
    @Published private(set) var hasActiveCheats = false

    func setHasActiveCheats(_ value: Bool) {
        hasActiveCheats = value
    }

    init(gameID: UUID = UUID(), defaults: UserDefaults = .standard) {
        self.gameID = gameID
        func bounded(_ key: String, fallback: Double, minimum: Double = 0) -> Double {
            guard let value = defaults.object(forKey: key) as? Double, value.isFinite else { return fallback }
            return min(1, max(minimum, value))
        }
        volume = bounded("gameVolume", fallback: 1)
        opacity = bounded("controlOpacity", fallback: 0.85, minimum: 0.35)
        orientation = GameplayOrientation(rawValue: defaults.string(forKey: "gameOrientation") ?? "") ?? .automatic
        showStats = defaults.object(forKey: "showGameStats") as? Bool ?? true
        largerTouchScreen = defaults.bool(forKey: "largerTouchScreen")
        proportionalBottomScreen = defaults.bool(forKey: "proportionalBottomScreen")
        adaptStandardSkinsToDuoFold = defaults.object(forKey: "adaptStandardSkinsToDuoFold") as? Bool ?? true
        autosaveEnabled = defaults.object(forKey: "autosaveEnabled") as? Bool ?? true
        autosaveMinutes = min(10, max(1, defaults.object(forKey: "autosaveMinutes") as? Int ?? 5))
#if CLAW_FRONTEND_FIXTURE
        skinEnabled = ProcessInfo.processInfo.arguments.contains("--test-skin")
#else
        skinEnabled = defaults.object(forKey: "controllerSkin") as? Bool
            ?? defaults.object(forKey: "atomicControllerSkin") as? Bool ?? true
#endif
        hideControlsWithController = defaults.object(forKey: Self.hideControlsKey(for: gameID)) as? Bool ?? false
        landscapeLayout = LandscapeLayoutPreferences.preset(in: defaults)
        screenSwapShortcut = LandscapeLayoutPreferences.swapShortcut(in: defaults)
        bothScreensOnTV = defaults.object(forKey: Self.bothScreensKey) as? Bool ?? false
        dimControllerDeck = defaults.object(forKey: Self.dimDeckKey) as? Bool ?? false
    }
}

@MainActor struct GameUtilitiesOverlay: View {
    @ObservedObject var model: GameUtilitiesModel
    let onResume: () -> Void
    let onSpeed: (Int) -> Void
    let onSave: () -> Void
    let onRestore: () -> Void
    let onSaveAndLeave: () -> Void
    let onLoadSlot: (SaveEntry) -> Void
    let onDeleteSlot: (SaveEntry) -> Void
    let onStop: () -> Void
    let onVolume: (Double) -> Void
    let onLayout: () -> Void
    let onEditControls: () -> Void
    var onCheatsChanged: () -> Void = {}
    @AppStorage("clawAccent") private var accentName = ClawAccent.orange.rawValue
    @AppStorage("clawCustomAccentRGB") private var customRGB = ClawAccent.defaultCustomRGB
    @AppStorage("controlHaptics") private var haptics = true
    @ObservedObject private var battery = BatteryMonitor.shared
    @State private var observingBattery = false
    @State private var choosingSlot = false
    private var accent: Color {
        accentName == ClawAccent.custom.rawValue ? ClawAccent.customColor(customRGB)
            : (ClawAccent(rawValue: accentName) ?? .orange).color
    }
    var body: some View {
        GeometryReader { geometry in
            let cardHeight = min(max(100, geometry.size.height - 32), 760)
            // A phone on its side is too short for one column, so it gets two.
            let wide = geometry.size.width > geometry.size.height && geometry.size.height < 500
            ZStack(alignment: geometry.size.width > geometry.size.height ? .trailing : .center) {
                Color.black.opacity(0.5).ignoresSafeArea()
                NavigationStack { menu(wide: wide, height: cardHeight) }
                .frame(width: min(geometry.size.width - 32, wide ? 720 : 520),
                       height: cardHeight)
                .background(ClawPalette.background, in: RoundedRectangle(cornerRadius: 28))
                .clipShape(RoundedRectangle(cornerRadius: 28))
                .overlay(RoundedRectangle(cornerRadius: 28).strokeBorder(ClawPalette.border.opacity(0.6), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.24), radius: 24, y: 12)
                .padding(16)
            }
        }.tint(accent).environment(\.clawAccent, accent).buttonStyle(ConsolePressStyle()).preferredColorScheme(.dark)
            .overlay(alignment: .bottom) { ConsoleControllerHints().padding(.bottom, 3) }
            .onAppear {
                RetroAchievementsManager.shared.refreshAchievements()
                guard !observingBattery else { return }
                battery.begin(); observingBattery = true
            }
            .onDisappear {
                guard observingBattery else { return }
                battery.end(); observingBattery = false
            }
            .onChange(of: model.orientation) { _, _ in onLayout() }
            .onChange(of: model.opacity) { _, _ in onLayout() }
            .onChange(of: model.showStats) { _, _ in onLayout() }
            .onChange(of: model.largerTouchScreen) { _, _ in onLayout() }
            .onChange(of: model.proportionalBottomScreen) { _, _ in onLayout() }
            .onChange(of: model.bothScreensOnTV) { _, _ in onLayout() }
            .onChange(of: model.dimControllerDeck) { _, _ in onLayout() }
            .onChange(of: model.adaptStandardSkinsToDuoFold) { _, _ in onLayout() }
            .onChange(of: model.skinEnabled) { _, _ in onLayout() }
            .onChange(of: model.hideControlsWithController) { _, _ in onLayout() }
            .onChange(of: model.landscapeLayout) { _, _ in onLayout() }
            .onChange(of: model.screenSwapShortcut) { _, _ in onLayout() }
            .onChange(of: model.screensSwapped) { _, _ in onLayout() }
            .onChange(of: model.autosaveEnabled) { _, _ in onLayout() }
            .onChange(of: model.autosaveMinutes) { _, _ in onLayout() }
    }
    // Everything is on one page, sized from the space there is. Only very large
    // text, which no size can hold, falls back to scrolling.
    //
    // Each piece returns AnyView on purpose. SwiftUI otherwise nests the types
    // of every row and linked page into one, and resolving that type can
    // overflow the main thread's stack when the menu opens.
    private func menu(wide: Bool, height: CGFloat) -> AnyView {
        let fitted = wide ? wideMenu(height: height)
            : height >= 740 ? tallMenu(spacing: 13, height: 55)
            : height >= 700 ? tallMenu(spacing: 12, height: 52)
            : height >= 640 ? tallMenu(spacing: 9, height: 48)
            : tallMenu(spacing: 7, height: 44)
        let compact = wide ? fitted : tallMenu(spacing: 7, height: 44)
        return AnyView(ViewThatFits(in: .vertical) {
            fitted
            compact
            ScrollView { tallMenu(spacing: 10, height: 48) }.accessibilityIdentifier("pauseMenuScroll")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(ClawPalette.background).foregroundStyle(.primary)
        .toolbar(.hidden, for: .navigationBar))
    }
    // Spare height is shared equally between the sections, so there is no
    // single gap and the menu fills the card.
    private func tallMenu(spacing: CGFloat, height: CGFloat) -> AnyView {
        AnyView(VStack(spacing: 0) {
            header(detailLines: 2)
            Spacer(minLength: spacing)
            playSection(spacing: spacing)
            Spacer(minLength: spacing)
            actions(spacing: spacing, height: height)
            Spacer(minLength: spacing)
            leaveSection(height: height)
        }.padding(.horizontal, 20).padding(.vertical, 16))
    }
    private func wideMenu(height: CGFloat) -> AnyView {
        // Five rows with four gaps, plus the Hardcore note when it shows.
        let free = height - 24 - 32 - (model.stateLoadingBlocked ? 24 : 0)
        let rowHeight = min(56, max(44, (free / 5).rounded(.down)))
        return AnyView(HStack(spacing: 20) {
            VStack(spacing: 0) {
                header(detailLines: 1)
                Spacer(minLength: 8)
                playSection(spacing: 8)
                Spacer(minLength: 8)
                leaveSection(height: 44)
            }.frame(maxWidth: .infinity)
            actions(spacing: 8, height: rowHeight).frame(maxWidth: .infinity)
        }.padding(.horizontal, 20).padding(.vertical, 12))
    }
    private func playSection(spacing: CGFloat) -> AnyView {
        AnyView(VStack(spacing: spacing) {
            resumeButton
            playback
        })
    }
    private func leaveSection(height: CGFloat) -> AnyView {
        AnyView(VStack(spacing: 8) {
            status
            leaveButton(height: height)
        })
    }
    private func header(detailLines: Int) -> AnyView {
        AnyView(VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(model.gameName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Text("Paused").font(.title2.bold()).lineLimit(1)
                }
                Spacer(minLength: 0)
                BatteryStatusLabel(monitor: battery, accent: accent, showsBackground: true,
                                   identifier: "gameBattery")
                Button(action: onResume) {
                    Image(systemName: "xmark").font(.subheadline.weight(.semibold))
                        .frame(width: 44, height: 44).background(ClawPalette.subtleFill, in: Circle())
                }.disabled(!model.ready || model.busy).accessibilityLabel("Close game menu")
            }
            Text(model.graphics).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                .lineLimit(detailLines).minimumScaleFactor(0.75)
        })
    }
    private var resumeButton: AnyView {
        AnyView(Button(action: onResume) {
            Label("Resume", systemImage: "play.fill").frame(maxWidth: .infinity)
        }.buttonStyle(ClawPrimaryButton()).accessibilityIdentifier("resumeGame")
            .controllerPreferredFocus()
            .disabled(!model.ready || model.busy))
    }
    private var playback: AnyView {
        AnyView(VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Speed").font(.subheadline)
                ClawSpeedPicker(selection: Binding(get: { model.speed }, set: onSpeed))
                    .accessibilityIdentifier("playbackSpeed")
            }.disabled(!model.ready || model.busy)
            HStack {
                Text("Game volume").font(.subheadline)
                Slider(value: Binding(get: { model.volume }, set: onVolume), in: 0...1)
                    .consoleAdjustableTarget { onVolume(model.volume + Double($0) * 0.05) }
                    .accessibilityLabel("Game volume").accessibilityIdentifier("gameVolume")
                Text(model.volume, format: .percent.precision(.fractionLength(0))).font(.caption).monospacedDigit()
            }
        })
    }
    private func actions(spacing: CGFloat, height: CGFloat) -> AnyView {
        AnyView(VStack(alignment: .leading, spacing: spacing) {
            stateTiles(spacing: spacing, height: height)
            settingsTiles(spacing: spacing, height: height)
            if model.stateLoadingBlocked {
                Label("Load state: \(RetroAchievementsSessionPolicy.blockedStatus)", systemImage: "flame")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.75)
                    .accessibilityIdentifier("hardcoreLoadStatus")
            }
            pageLink("manageStates", enabled: model.ready && !model.busy,
                     label: menuRow("All saves", "clock.arrow.circlepath", height: height),
                     page: AnyView(SaveStateManager(model: model, onLoad: onLoadSlot, onDelete: onDeleteSlot)))
            if RetroAchievementsConsole.isSupported(model.system) {
                pageLink("gameAchievements", enabled: model.ready && !model.busy,
                         label: menuRow("Achievements", "trophy", height: height,
                                        value: RetroAchievementsManager.shared.activeSummary.map { "\($0.unlockedCount)/\($0.totalCount)" }),
                         page: AnyView(GameAchievementsOverlayView(system: model.system)))
            }
            pageLink("saveOptions", enabled: true,
                     label: menuRow("Save options · Slot \(model.selectedSlot)", "slider.horizontal.3", height: height),
                     page: saveOptions)
            if model.system == .threeDS {
                pageLink("gameCheats", enabled: model.ready && !model.busy,
                         label: menuRow("Cheats", "wand.and.stars", height: height, value: model.hasActiveCheats ? "Active" : nil),
                         page: AnyView(CheatsOverlayView(titleID: model.titleID, onCheatsChanged: onCheatsChanged)))
            }
        })
    }
    private func pageLink(_ id: String, enabled: Bool, label: AnyView, page: AnyView) -> AnyView {
        AnyView(NavigationLink { page } label: { label }.accessibilityIdentifier(id).disabled(!enabled))
    }
    private func stateTiles(spacing: CGFloat, height: CGFloat) -> AnyView {
        AnyView(HStack(spacing: spacing) {
            Button(action: onSave) { tile("Save state", "square.and.arrow.down", height: height) }
                .accessibilityIdentifier("saveState")
            Button(action: onRestore) { tile("Load state", "arrow.counterclockwise", height: height) }
                .accessibilityIdentifier("loadState")
                .disabled(model.stateLoadingBlocked)
                .opacity(model.stateLoadingBlocked ? 0.4 : 1)
                .accessibilityValue(model.stateLoadingBlocked ? RetroAchievementsSessionPolicy.blockedStatus : "")
        }.disabled(!model.ready || model.busy))
    }
    private func settingsTiles(spacing: CGFloat, height: CGFloat) -> AnyView {
        AnyView(HStack(spacing: spacing) {
            pageLink("gameControlsSettings", enabled: true, label: tile("Controls", "gamecontroller", height: height), page: controls)
            pageLink("gameGraphicsSettings", enabled: true, label: tile("Graphics", "gearshape", height: height), page: graphics)
        }.disabled(!model.ready || model.busy))
    }
    private var status: AnyView {
        AnyView(HStack(spacing: 8) {
            if model.busy { ProgressView().controlSize(.small) }
            Text(model.message).font(.caption).foregroundStyle(.secondary).lineLimit(2).minimumScaleFactor(0.85)
        }.frame(minHeight: 16))
    }
    private func leaveButton(height: CGFloat) -> AnyView {
        AnyView(Button(action: onStop) {
            tile("Return to library", "rectangle.portrait.and.arrow.right", height: height)
        }.disabled(model.busy).accessibilityIdentifier("stopGame"))
    }
    private func tile(_ title: String, _ icon: String, height: CGFloat) -> AnyView {
        AnyView(HStack(spacing: 10) {
            Image(systemName: icon).font(.title3)
            Text(title).font(.subheadline.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
        }.frame(maxWidth: .infinity, minHeight: height).padding(.horizontal, 8).menuCapsule())
    }
    private func menuRow(_ title: String, _ icon: String, height: CGFloat, value: String? = nil) -> AnyView {
        AnyView(HStack {
            Label(title, systemImage: icon).lineLimit(1)
            Spacer(minLength: 8)
            if let value {
                Text(value).font(.caption.monospacedDigit().weight(.semibold)).foregroundStyle(accent).lineLimit(1)
            }
            Image(systemName: "chevron.right")
        }.font(.subheadline).frame(minHeight: height).padding(.horizontal, 16).menuCapsule())
    }
    private var controls: AnyView {
        AnyView(ClawOptionsPage(title: "Controls", symbol: "gamecontroller") {
            ClawSettingsSection(title: "Controller view") {
                Toggle("Hide controls with controller", isOn: $model.hideControlsWithController)
                    .accessibilityIdentifier("hideControlsWithController")
                Text("Hides on-screen buttons and expands the game display when a controller is connected.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if model.system.hasHandheldOverlay {
                HandheldControlsOptions(system: model.system, usesFormRows: false, onEditLive: onEditControls)
            }
            ClawSettingsSection(title: "Display") {
                Text("Orientation").font(.subheadline.weight(.medium))
                ConsoleSegments(values: GameplayOrientation.allCases, selection: $model.orientation) { $0.title }
                    .accessibilityIdentifier("gameOrientation")
                Divider()
                Text("External Display & AirPlay").font(.subheadline.weight(.medium))
                HStack(alignment: .firstTextBaseline) {
                    Text(model.externalDisplayConnected ? "Connected" : "Not connected")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(model.externalDisplayConnected ? accent : .secondary)
                    Spacer(minLength: 8)
                    Text(model.externalDisplayConnected
                        ? (model.system.dualScreen
                            ? (model.bothScreensOnTV ? "Both Screens on TV" : "Top Screen on TV")
                            : "Game on TV")
                        : "USB-C HDMI or Screen Mirroring")
                        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                }
                if !model.externalDisplayConnected {
                    Text("Start Screen Mirroring from Control Center or connect USB-C HDMI.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if model.system.dualScreen {
                    ConsoleSegments(values: [false, true], selection: $model.bothScreensOnTV) {
                        $0 ? "Both Screens on TV" : "Top Screen on TV"
                    }.accessibilityIdentifier("externalDisplayMode")
                } else {
                    Text("TV Output: Game on TV (Controls on iPhone)")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Toggle("Dim iPhone screen with controller", isOn: $model.dimControllerDeck)
                    .disabled(model.system.dualScreen && !model.bothScreensOnTV)
                    .accessibilityIdentifier("dimControllerDeck")
                if model.system.dualScreen {
                    Divider()
                    LandscapeLayoutPickerSection(
                        preset: $model.landscapeLayout,
                        swapShortcut: $model.screenSwapShortcut,
                        showSwapAction: true,
                        isSwapped: model.screensSwapped,
                        onSwapNow: { model.screensSwapped.toggle() }
                    )
                    Divider()
                    Toggle("Larger touch screen", isOn: $model.largerTouchScreen)
                    Text("Uses more space in landscape.").font(.caption).foregroundStyle(.secondary)
                }
                if model.system == .threeDS {
                    Divider()
                    Toggle("Proportional Bottom Screen", isOn: $model.proportionalBottomScreen)
                        .accessibilityIdentifier("proportionalBottomScreen")
                    Text("Matches both displays’ pixel scale within the available space. The touch screen uses bilinear filtering.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Divider()
                Toggle("Adapt standard skins to Duo fold", isOn: $model.adaptStandardSkinsToDuoFold)
                    .accessibilityIdentifier("adaptStandardSkinsToDuoFold")
                Text("Places the primary screen above a horizontal fold and fits controls below.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ClawSettingsSection(title: "Control appearance", footer: "Choose or import skins from the Skins tab in your library.") {
                ClawSettingsSlider(title: "Skin control opacity", value: $model.opacity, range: 0.35...1)
            }
            ClawSettingsSection(title: "Feedback") {
                Toggle("Control haptics", isOn: $haptics)
            }
        })
    }
    private var graphics: AnyView {
        AnyView(ClawOptionsPage(title: "Graphics", symbol: "sparkles.tv") {
            if model.system.dualScreen {
                ClawSettingsSection(title: "Layout") {
                    LandscapeLayoutPickerSection(
                        preset: $model.landscapeLayout,
                        swapShortcut: $model.screenSwapShortcut,
                        showSwapAction: true,
                        isSwapped: model.screensSwapped,
                        onSwapNow: { model.screensSwapped.toggle() }
                    )
                }
            }
            UnifiedGraphicsSettingsSections(
                isInGame: true,
                system: model.system,
                currentSessionText: model.graphics,
                onPerformanceHUDChanged: { model.showStats = $0 }
            )
        })
    }
    private var saveOptions: AnyView {
        AnyView(ClawOptionsPage(title: "Save options", symbol: "slider.horizontal.3") {
            ClawSettingsSection(title: "Manual saves", footer: "Eight slots, with a name and preview for each snapshot.") {
                Button { choosingSlot = true } label: {
                    ClawSettingsRow(title: "Manual slot", symbol: "square.stack", value: "Slot \(model.selectedSlot)")
                }.accessibilityIdentifier("manualSlot")
            }
            ClawSettingsSection(title: "Automatic saves", footer: "Three rotating snapshots, kept separately from your manual saves.") {
                Toggle("Auto Save", isOn: $model.autosaveEnabled).accessibilityIdentifier("autosaveEnabled")
                Divider()
                ConsoleMinuteStepper(minutes: $model.autosaveMinutes).accessibilityIdentifier("autosaveMinutes")
                    .disabled(!model.autosaveEnabled)
            }
            Button(action: onSaveAndLeave) {
                Label("Save & return to library", systemImage: "square.and.arrow.down")
                    .frame(maxWidth: .infinity)
            }.buttonStyle(ClawPrimaryButton()).accessibilityIdentifier("saveAndLeave")
                .disabled(!model.ready || model.busy)
            Text("You’ll confirm before saving. Keep using the game’s own save menu too.")
                .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 4)
        }
            .sheet(isPresented: $choosingSlot) {
                ConsoleSettingsPage(title: "Manual save slot", subtitle: "Choose your next snapshot’s slot.", symbol: "square.stack", closeLabel: "Done") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 120))], spacing: 10) {
                        ForEach(1...8, id: \.self) { slot in
                            Button {
                                model.selectedSlot = slot; choosingSlot = false
                            } label: {
                                HStack {
                                    Text("Slot \(slot)")
                                    Spacer()
                                    if model.selectedSlot == slot { Image(systemName: "checkmark.circle.fill") }
                                }.padding(14).frame(minHeight: 54)
                                    .background(ClawPalette.card, in: RoundedRectangle(cornerRadius: 14))
                                    .overlay(RoundedRectangle(cornerRadius: 14)
                                        .strokeBorder(model.selectedSlot == slot ? accent : ClawPalette.border))
                            }.buttonStyle(ConsolePressStyle()).accessibilityIdentifier("chooseManualSlot\(slot)")
                                .accessibilityAddTraits(model.selectedSlot == slot ? .isSelected : [])
                        }
                    }
                }
                    .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
            })
    }
}

private extension View {
    func menuCapsule() -> some View {
        background(ClawPalette.card, in: Capsule())
            .overlay(Capsule().strokeBorder(ClawPalette.border, lineWidth: 0.8))
            .contentShape(Capsule())
    }
}
