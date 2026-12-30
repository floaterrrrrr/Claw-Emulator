// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

@main enum ConsoleModeTests {
    static func main() {
        let television = CGRect(x: 20, y: 12, width: 1880, height: 1056)
        let primary = ExternalDisplayRoute(connected: true, dualScreen: true, bothOnTV: false)
        precondition(primary == .primary && primary.showsTouchScreen(dualScreen: true))
        let handsetMain = CGRect(x: 20, y: 80, width: 360, height: 270)
        let handsetTouch = CGRect(x: 50, y: 370, width: 300, height: 225)
        precondition(primary.handsetTouchFrame(main: handsetMain, touch: handsetTouch,
                                               dualScreen: true) == handsetMain)
        let single = primary.televisionFrames(in: television, mainAspect: 5 / 3)
        precondition(single.bottom == .zero && single.top.midX == television.midX)
        precondition(abs(single.top.width / single.top.height - 5 / 3) < 0.001)

        let both = ExternalDisplayRoute(connected: true, dualScreen: true, bothOnTV: true)
        precondition(both == .both && !both.showsTouchScreen(dualScreen: true))
        let pair = both.televisionFrames(in: television, mainAspect: 5 / 3)
        precondition(pair.top.minX >= television.minX && pair.bottom.maxX <= television.maxX)
        precondition(pair.top.maxX < pair.bottom.minX)
        precondition(abs(pair.bottom.width / pair.bottom.height - 4 / 3) < 0.001)
        let disconnected = ExternalDisplayRoute(connected: false, dualScreen: true, bothOnTV: true)
        precondition(disconnected == .handset && disconnected.showsTouchScreen(dualScreen: true))
        precondition(disconnected.handsetTouchFrame(main: handsetMain, touch: handsetTouch,
                                                    dualScreen: true) == handsetTouch)
        precondition(both.handsetTouchFrame(main: handsetMain, touch: handsetTouch, dualScreen: true) == .zero)
        precondition(disconnected.televisionFrames(in: television, mainAspect: 5 / 3).top == .zero)
        let gba = ExternalDisplayRoute(connected: true, dualScreen: false, bothOnTV: true)
        precondition(gba == .primary && !gba.showsTouchScreen(dualScreen: false))

        var input = ControllerMenuInput()
        let start = input.update(buttons: [.select], x: 0.3, y: 0)
        precondition(start.commands == [.select] && !start.moved)
        let held = input.update(buttons: [.select], x: 0.7, y: 0)
        precondition(held.commands.isEmpty && held.moved && input.direction == .right)
        let drift = input.update(buttons: [], x: 0.45, y: 0)
        precondition(!drift.moved && input.direction == .right)
        let back = input.update(buttons: [.back], x: 0.2, y: 0)
        precondition(back.commands == [.back] && input.direction == nil)
        let menu = input.update(buttons: [.menu, .actions], x: 0, y: 1)
        precondition(menu.commands == [.menu, .actions] && input.direction == .up)
        precondition(GameplayMenuCommand(commands: menu.commands, menu: false, blocked: false) == .open)
        precondition(GameplayMenuCommand(commands: menu.commands, menu: true, blocked: false) == .close)
        precondition(GameplayMenuCommand(commands: back.commands, menu: true, blocked: false) == .back)
        precondition(GameplayMenuCommand(commands: menu.commands, menu: true, blocked: true) == .none)
        let frontend = ControllerNavigationScope(ownsGame: false, pauseMenuOpen: false)
        precondition(frontend.allowsNavigation && frontend.allowsFrontendShortcuts && !frontend.bypassesMenuStateUpdates)
        let playing = ControllerNavigationScope(ownsGame: true, pauseMenuOpen: false)
        precondition(!playing.allowsNavigation && !playing.allowsFrontendShortcuts && playing.bypassesMenuStateUpdates)
        let paused = ControllerNavigationScope(ownsGame: true, pauseMenuOpen: true)
        precondition(paused.allowsNavigation && !paused.allowsFrontendShortcuts && !paused.bypassesMenuStateUpdates)
        precondition(ControllerNavigationScope(ownsGame: true, pauseMenuOpen: false) == playing)
        let navigation = input.update(buttons: [.previousTab, .nextTab], x: 0, y: 0)
        precondition(navigation.commands == [.previousTab, .nextTab])
        precondition(ControllerMenuInput.tabIndex(0, step: -1, count: 4) == 3)
        precondition(ControllerMenuInput.tabIndex(3, step: 1, count: 4) == 0)
        let point = CGPoint(x: 50, y: 100)
        let aligned = ConsoleDirection.down.score(from: point, to: CGPoint(x: 50, y: 165))!
        let diagonal = ConsoleDirection.down.score(from: point, to: CGPoint(x: 100, y: 130))!
        precondition(aligned < diagonal)
        precondition(ConsoleDirection.down.score(from: point, to: CGPoint(x: 50, y: 70)) == nil)
        precondition(ConsoleDirection.left.score(from: point, to: CGPoint(x: 10, y: 100))! <
                     ConsoleDirection.left.score(from: point, to: CGPoint(x: 20, y: 140))!)
        precondition(ConsoleDirection.right.score(from: point, to: CGPoint(x: 10, y: 100)) == nil)
        var gameStepInput = ControllerMenuInput()
        let l2r2 = gameStepInput.update(buttons: [.previousGame, .nextGame], x: 0, y: 0)
        precondition(l2r2.commands == [.previousGame, .nextGame])
        let tvPersistedOff = ExternalDisplayRoute(connected: false, dualScreen: true, bothOnTV: true)
        precondition(tvPersistedOff == .handset)
        let tvRestoredOn = ExternalDisplayRoute(connected: true, dualScreen: true, bothOnTV: true)
        precondition(tvRestoredOn == .both)
        if let plistData = try? Data(contentsOf: URL(fileURLWithPath: "App/Info.plist")),
           let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any] {
            precondition(plist["LSSupportsGameMode"] as? Bool == true, "App/Info.plist must enable LSSupportsGameMode")
            precondition(plist["LSApplicationCategoryType"] as? String == "public.app-category.games",
                         "App/Info.plist must set LSApplicationCategoryType to public.app-category.games")
            let localNet = (plist["NSLocalNetworkUsageDescription"] as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            precondition(!localNet.isEmpty, "App/Info.plist must set NSLocalNetworkUsageDescription")
        }
        if let consoleSource = try? String(contentsOfFile: "App/ControllerConsole.swift", encoding: .utf8) {
            precondition(consoleSource.contains("navigationScope.bypassesMenuStateUpdates"),
                         "ControllerConsole must bypass menu state updates during active gameplay")
        }
        print("PASS: external display routing and aspect ratios, controller edges, L2/R2 shortcuts, Game Mode plist, direct gameplay input path, stick hysteresis and tab wrapping")
    }
}
