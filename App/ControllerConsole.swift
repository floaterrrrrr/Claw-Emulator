// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

enum ConsoleDirection: Equatable {
    case up, down, left, right

    init?(x: Float, y: Float, threshold: Float = 0.55) {
        guard max(abs(x), abs(y)) >= threshold else { return nil }
        if abs(x) > abs(y) { self = x > 0 ? .right : .left }
        else { self = y > 0 ? .up : .down }
    }

    func score(from origin: CGPoint, to target: CGPoint) -> CGFloat? {
        let dx = target.x - origin.x, dy = target.y - origin.y
        let forward: CGFloat
        let cross: CGFloat
        switch self {
        case .up: forward = -dy; cross = abs(dx)
        case .down: forward = dy; cross = abs(dx)
        case .left: forward = -dx; cross = abs(dy)
        case .right: forward = dx; cross = abs(dy)
        }
        guard forward > 2 else { return nil }
        return forward + cross * 3 + cross * cross / forward
    }
}

enum ConsoleCommand: Hashable {
    case select, back, previousTab, nextTab, previousGame, nextGame, actions, menu, guestStart
}

enum GameplayMenuCommand: Equatable {
    case none, open, close, back

    init(commands: Set<ConsoleCommand>, menu: Bool, blocked: Bool) {
        if blocked { self = .none }
        else if commands.contains(.menu) { self = menu ? .close : .open }
        else if menu && commands.contains(.back) { self = .back }
        else { self = .none }
    }
}

enum ControllerNavigationScope: Equatable {
    case frontend, gameplay, pauseMenu

    init(ownsGame: Bool, pauseMenuOpen: Bool) {
        self = ownsGame ? (pauseMenuOpen ? .pauseMenu : .gameplay) : .frontend
    }

    var allowsNavigation: Bool { self != .gameplay }
    var allowsFrontendShortcuts: Bool { self == .frontend }
    var bypassesMenuStateUpdates: Bool { self == .gameplay }
}

struct ControllerMenuInput {
    private(set) var direction: ConsoleDirection?
    private var held: Set<ConsoleCommand> = []

    mutating func update(buttons: Set<ConsoleCommand>, x: Float, y: Float) -> (commands: Set<ConsoleCommand>, moved: Bool) {
        let commands = buttons.subtracting(held)
        held = buttons
        let next = ConsoleDirection(x: x, y: y, threshold: direction == nil ? 0.55 : 0.38)
        let moved = next != nil && next != direction
        direction = next
        return (commands, moved)
    }

    static func tabIndex(_ index: Int, step: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return (index + step % count + count) % count
    }
}

#if canImport(UIKit)
import Combine
import GameController
import SwiftUI
import UIKit

@MainActor final class ControllerConsole: ObservableObject {
    static let shared = ControllerConsole()
    @Published private(set) var active = false
    @Published private(set) var focusedID: UUID?
    @Published private(set) var glyphs: [ConsoleCommand: String] = [:]
    let shortcuts = PassthroughSubject<ConsoleCommand, Never>()

    private var states: [ObjectIdentifier: ControllerMenuInput] = [:]
    private var gameplayMenuHeld: Set<ObjectIdentifier> = []
    private var targets: [WeakTarget] = []
    private weak var gameplayOwner: AnyObject?
    private var gameplay: ((GCController, Set<ConsoleCommand>) -> Bool)?
    private var gameMenuOpen = false
    private var adjustingID: UUID?
    private var repeatTask: Task<Void, Never>?
    private var repeatOwner: ObjectIdentifier?
    private var observers: [NSObjectProtocol] = []
    private var navigationScope: ControllerNavigationScope {
        ControllerNavigationScope(ownsGame: gameplayOwner != nil, pauseMenuOpen: gameMenuOpen)
    }

    private struct WeakTarget {
        weak var anchor: ConsoleControlAnchor?
    }

    private init() {
        observers.append(NotificationCenter.default.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] event in
            MainActor.assumeIsolated {
                if let controller = event.object as? GCController { self?.observe(controller) }
            }
        })
        observers.append(NotificationCenter.default.addObserver(forName: .GCControllerDidDisconnect, object: nil, queue: .main) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, let controller = event.object as? GCController else { return }
                let id = ObjectIdentifier(controller)
                self.states.removeValue(forKey: id)
                self.gameplayMenuHeld.remove(id)
                if self.repeatOwner == id { self.stopRepeating() }
                if GCController.controllers().isEmpty { self.noteTouch() }
            }
        })
        GCController.controllers().forEach(observe)
    }

    func setGameplayOwner(_ owner: AnyObject, input: @escaping (GCController, Set<ConsoleCommand>) -> Bool) {
        gameplayOwner = owner
        gameplay = input
        gameMenuOpen = false
        gameplayMenuHeld.removeAll()
        resetFocus()
    }

    func setGameplayMenu(_ open: Bool, owner: AnyObject) {
        guard gameplayOwner === owner, gameMenuOpen != open else { return }
        gameMenuOpen = open
        gameplayMenuHeld.removeAll()
        resetFocus()
    }

    func releaseGameplayOwner(_ owner: AnyObject) {
        guard gameplayOwner === owner else { return }
        gameplayOwner = nil
        gameplay = nil
        gameMenuOpen = false
        gameplayMenuHeld.removeAll()
        resetFocus()
    }

    func register(_ anchor: ConsoleControlAnchor) {
        targets.removeAll { $0.anchor == nil || $0.anchor === anchor }
        targets.append(WeakTarget(anchor: anchor))
    }

    func noteTouch() {
        if active { active = false }
        adjustingID = nil
        stopRepeating()
    }

    func resetFocus() {
        if focusedID != nil { focusedID = nil }
        adjustingID = nil
        stopRepeating()
    }

    var focusedGame: UUID? { currentTarget()?.game }
    var isPresentingModal: Bool {
        guard let root = activeWindow()?.rootViewController else { return false }
        return frontModal(root) != nil
    }

    @discardableResult func goBack(dismissModal: Bool = true) -> Bool {
        guard navigationScope.allowsNavigation else { return false }
        if adjustingID != nil { adjustingID = nil; return true }
        if let back = candidates().first(where: { $0.anchor.back }) {
            back.anchor.action?()
            resetFocus()
            return true
        }
        guard dismissModal, let root = activeWindow()?.rootViewController,
              let modal = frontModal(root),
              !modal.isModalInPresentation, !modal.isBeingDismissed else { return false }
        modal.dismiss(animated: true)
        resetFocus()
        return true
    }

    private func observe(_ controller: GCController) {
        controller.handlerQueue = .main
        if glyphs.isEmpty { seedGlyphs(for: controller) }
        if let pad = controller.extendedGamepad {
            pad.valueChangedHandler = { [weak self, weak controller] _, _ in
                MainActor.assumeIsolated { if let controller { self?.receive(controller) } }
            }
        } else if let pad = controller.microGamepad {
            pad.allowsRotation = true
            pad.reportsAbsoluteDpadValues = false
            pad.valueChangedHandler = { [weak self, weak controller] _, _ in
                MainActor.assumeIsolated { if let controller { self?.receive(controller) } }
            }
        }
    }

    private func seedGlyphs(for controller: GCController) {
        let pairs: [(ConsoleCommand, GCControllerButtonInput)]
        if let pad = controller.extendedGamepad {
            var list: [(ConsoleCommand, GCControllerButtonInput)] = [
                (.select, pad.buttonA), (.back, pad.buttonB), (.actions, pad.buttonY),
                (.previousTab, pad.leftShoulder), (.nextTab, pad.rightShoulder),
                (.previousGame, pad.leftTrigger), (.nextGame, pad.rightTrigger),
                (.menu, pad.buttonMenu)
            ]
            if let start = pad.rightThumbstickButton { list.append((.guestStart, start)) }
            pairs = list
        } else if let pad = controller.microGamepad {
            pairs = [(.select, pad.buttonA), (.back, pad.buttonX), (.menu, pad.buttonMenu)]
        } else { return }
        let symbols = Dictionary(uniqueKeysWithValues: pairs.map { ($0.0, $0.1.sfSymbolsName ?? "circle") })
        if glyphs != symbols { glyphs = symbols }
    }

    private func receive(_ controller: GCController) {
        let id = ObjectIdentifier(controller)
        if navigationScope.bypassesMenuStateUpdates {
            let menuDown = controller.extendedGamepad?.buttonMenu.isPressed
                ?? controller.microGamepad?.buttonMenu.isPressed
                ?? false
            let menuEdge = menuDown && !gameplayMenuHeld.contains(id)
            if menuDown { gameplayMenuHeld.insert(id) }
            else { gameplayMenuHeld.remove(id) }
            if menuEdge {
                seedGlyphs(for: controller)
                if !active { active = true }
                _ = gameplay?(controller, [.menu])
            } else {
                _ = gameplay?(controller, [])
            }
            return
        }
        var inputs: [(ConsoleCommand, GCControllerButtonInput)] = []
        let x: Float, y: Float
        var gameplayInput = false
        if let pad = controller.extendedGamepad {
            inputs = [(.select, pad.buttonA), (.back, pad.buttonB), (.actions, pad.buttonY),
                      (.previousTab, pad.leftShoulder), (.nextTab, pad.rightShoulder),
                      (.previousGame, pad.leftTrigger), (.nextGame, pad.rightTrigger),
                      (.menu, pad.buttonMenu)]
            if let start = pad.rightThumbstickButton { inputs.append((.guestStart, start)) }
            let digital = max(abs(pad.dpad.xAxis.value), abs(pad.dpad.yAxis.value)) > 0.25
            x = digital ? pad.dpad.xAxis.value : pad.leftThumbstick.xAxis.value
            y = digital ? pad.dpad.yAxis.value : pad.leftThumbstick.yAxis.value
            gameplayInput = pad.buttonX.isPressed || pad.buttonOptions?.isPressed == true ||
                pad.rightThumbstickButton?.isPressed == true
        } else if let pad = controller.microGamepad {
            inputs = [(.select, pad.buttonA), (.back, pad.buttonX), (.menu, pad.buttonMenu)]
            x = pad.dpad.xAxis.value; y = pad.dpad.yAxis.value
        } else { return }
        let pressed = Set(inputs.filter { $0.1.isPressed }.map(\.0))
        var state = states[id] ?? ControllerMenuInput()
        let events = state.update(buttons: pressed, x: x, y: y)
        states[id] = state
        if !events.commands.isEmpty || events.moved ||
            (gameplayOwner != nil && (gameplayInput || max(abs(x), abs(y)) > 0.25)) {
            let symbols = Dictionary(uniqueKeysWithValues: inputs.map { ($0.0, $0.1.sfSymbolsName ?? "circle") })
            if glyphs != symbols { glyphs = symbols }
            if !active { active = true }
        }
        if gameplayOwner != nil, gameplay?(controller, events.commands) == true {
            stopRepeating()
            return
        }
        let scope = navigationScope
        guard scope.allowsNavigation else { stopRepeating(); return }
        if focusedID == nil { _ = firstTarget() }
        if events.moved, let direction = state.direction {
            move(direction)
            startRepeating(id, direction: direction)
        } else if repeatOwner == id && state.direction == nil { stopRepeating() }
        for command in [ConsoleCommand.back, .select, .previousTab, .nextTab, .previousGame, .nextGame, .actions]
            where events.commands.contains(command) {
            switch command {
            case .select:
                if let target = currentTarget() ?? firstTarget() {
                    if target.adjust != nil { adjustingID = adjustingID == target.id ? nil : target.id }
                    else { target.action?() }
                }
            case .back:
                if !goBack(), scope.allowsFrontendShortcuts { shortcuts.send(command) }
            default:
                if scope.allowsFrontendShortcuts { shortcuts.send(command) }
            }
            break
        }
    }

    private func startRepeating(_ owner: ObjectIdentifier, direction: ConsoleDirection) {
        stopRepeating()
        repeatOwner = owner
        repeatTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(330))
            while !Task.isCancelled, let self, self.active, self.navigationScope.allowsNavigation,
                  self.states[owner]?.direction == direction {
                self.move(direction)
                try? await Task.sleep(for: .milliseconds(105))
            }
        }
    }

    private func stopRepeating() {
        repeatTask?.cancel()
        repeatTask = nil
        repeatOwner = nil
    }

    private func activeWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.session.role == .windowApplication && $0.activationState == .foregroundActive }
            .compactMap(\.keyWindow).first
    }

    private func frontController(_ root: UIViewController) -> UIViewController {
        if let modal = root.presentedViewController, !modal.isBeingDismissed { return frontController(modal) }
        if let tab = root as? UITabBarController, let selected = tab.selectedViewController { return frontController(selected) }
        if let navigation = root as? UINavigationController, let visible = navigation.visibleViewController {
            return frontController(visible)
        }
        return root
    }

    private func frontModal(_ root: UIViewController) -> UIViewController? {
        if let modal = root.presentedViewController, !modal.isBeingDismissed { return frontModal(modal) ?? modal }
        if let tab = root as? UITabBarController, let selected = tab.selectedViewController { return frontModal(selected) }
        if let navigation = root as? UINavigationController, let visible = navigation.visibleViewController {
            return frontModal(visible)
        }
        return nil
    }

    private typealias Candidate = (anchor: ConsoleControlAnchor, rect: CGRect)

    private func candidates() -> [Candidate] {
        guard let window = activeWindow(), let root = window.rootViewController,
              let scope = frontController(root).viewIfLoaded else { return [] }
        return targets.compactMap { target in
            guard let anchor = target.anchor, anchor.window === window, anchor.isDescendant(of: scope),
                  anchor.action != nil, !anchor.bounds.isEmpty else { return nil }
            let rect = anchor.convert(anchor.bounds, to: window)
            var clip = window.bounds
            var ancestor = anchor.superview
            while let item = ancestor, item !== window {
                if item.isHidden || item.alpha < 0.01 { return nil }
                if item.clipsToBounds { clip = clip.intersection(item.convert(item.bounds, to: window)) }
                ancestor = item.superview
            }
            let visible = clip.intersection(rect)
            guard !visible.isEmpty, visible.width >= min(16, rect.width),
                  visible.height >= min(16, rect.height) else { return nil }
            return (anchor, rect)
        }
    }

    private func currentTarget() -> ConsoleControlAnchor? {
        candidates().first { $0.anchor.id == focusedID }?.anchor
    }

    func focusPreferred() {
        focusedID = firstTarget()?.id
    }

    private func firstTarget() -> ConsoleControlAnchor? {
        let first = candidates().min {
            if $0.anchor.preferred != $1.anchor.preferred { return $0.anchor.preferred }
            return abs($0.rect.midY - $1.rect.midY) > 12 ? $0.rect.midY < $1.rect.midY : $0.rect.midX < $1.rect.midX
        }?.anchor
        focusedID = first?.id
        return first
    }

    private func move(_ direction: ConsoleDirection) {
        let visible = candidates()
        guard let selected = visible.first(where: { $0.anchor.id == focusedID }) else {
            _ = firstTarget()
            return
        }
        if adjustingID == selected.anchor.id {
            if direction == .left || direction == .right { selected.anchor.adjust?(direction == .right ? 1 : -1) }
            return
        }
        if (direction == .left || direction == .right),
           let onHorizontalStep = selected.anchor.onHorizontalStep,
           onHorizontalStep(direction == .right ? 1 : -1) {
            return
        }
        let origin = CGPoint(x: selected.rect.midX, y: selected.rect.midY)
        let next = visible.compactMap { target -> (ConsoleControlAnchor, CGFloat)? in
            guard let score = direction.score(from: origin, to: CGPoint(x: target.rect.midX, y: target.rect.midY)) else {
                return nil
            }
            return (target.anchor, score)
        }.min { $0.1 < $1.1 }?.0
        if let next { focusedID = next.id }
        else { selected.anchor.scroll(direction) }
    }
}

@MainActor final class ConsoleControlAnchor: UIView {
    var id = UUID()
    var action: (() -> Void)?
    var game: UUID?
    var back = false
    var preferred = false
    var adjust: ((Int) -> Void)?
    var onHorizontalStep: ((Int) -> Bool)?
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { ControllerConsole.shared.register(self) }
    }

    func scroll(_ direction: ConsoleDirection) {
        var ancestor = superview
        while let view = ancestor {
            defer { ancestor = view.superview }
            guard let scroll = view as? UIScrollView else { continue }
            let inset = scroll.adjustedContentInset
            var offset = scroll.contentOffset
            switch direction {
            case .up: offset.y -= scroll.bounds.height * 0.55
            case .down: offset.y += scroll.bounds.height * 0.55
            case .left: offset.x -= scroll.bounds.width * 0.55
            case .right: offset.x += scroll.bounds.width * 0.55
            }
            offset.x = min(max(-inset.left, scroll.contentSize.width - scroll.bounds.width + inset.right), max(-inset.left, offset.x))
            offset.y = min(max(-inset.top, scroll.contentSize.height - scroll.bounds.height + inset.bottom), max(-inset.top, offset.y))
            guard offset != scroll.contentOffset else { continue }
            scroll.setContentOffset(offset, animated: !UIAccessibility.isReduceMotionEnabled)
            return
        }
    }
}

private struct ConsoleAnchorView: UIViewRepresentable {
    let id: UUID
    let action: (() -> Void)?
    let game: UUID?
    let back: Bool
    let preferred: Bool
    let adjust: ((Int) -> Void)?
    let onHorizontalStep: ((Int) -> Bool)?
    func makeUIView(context: Context) -> ConsoleControlAnchor {
        let view = ConsoleControlAnchor()
        view.isUserInteractionEnabled = false
        return view
    }
    func updateUIView(_ view: ConsoleControlAnchor, context: Context) {
        view.id = id
        view.action = action
        view.game = game
        view.back = back
        view.preferred = preferred
        view.adjust = adjust
        view.onHorizontalStep = onHorizontalStep
    }
}

private struct ControllerGameKey: EnvironmentKey { static let defaultValue: UUID? = nil }
private struct ControllerActionKey: EnvironmentKey { static let defaultValue: (() -> Void)? = nil }
private struct ControllerBackKey: EnvironmentKey { static let defaultValue = false }
private struct ControllerPreferredKey: EnvironmentKey { static let defaultValue = false }

private struct ConsoleFocusTarget: ViewModifier {
    let action: () -> Void
    var adjust: ((Int) -> Void)? = nil
    var onHorizontalStep: ((Int) -> Bool)? = nil
    var showsRing = true
    @Environment(\.clawAccent) private var accent
    @Environment(\.isEnabled) private var enabled
    @Environment(\.controllerGameID) private var game
    @Environment(\.controllerAction) private var alternate
    @Environment(\.controllerBack) private var back
    @Environment(\.controllerPreferred) private var preferred
    @ObservedObject private var controller = ControllerConsole.shared
    @State private var id = UUID()
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        let selected = enabled && controller.active && controller.focusedID == id
        content
            .focusable(selected, interactions: .edit)
            .focused($focused)
            .onChange(of: selected) { _, value in focused = value }
            .background {
                ConsoleAnchorView(id: id, action: enabled ? alternate ?? action : nil,
                                  game: game, back: back, preferred: preferred,
                                  adjust: adjust, onHorizontalStep: onHorizontalStep)
            }
            .overlay {
                if selected && showsRing {
                    RoundedRectangle(cornerRadius: 12).strokeBorder(accent, lineWidth: 3)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
    }
}

extension EnvironmentValues {
    fileprivate var controllerGameID: UUID? {
        get { self[ControllerGameKey.self] }
        set { self[ControllerGameKey.self] = newValue }
    }
    fileprivate var controllerAction: (() -> Void)? {
        get { self[ControllerActionKey.self] }
        set { self[ControllerActionKey.self] = newValue }
    }
    fileprivate var controllerBack: Bool {
        get { self[ControllerBackKey.self] }
        set { self[ControllerBackKey.self] = newValue }
    }
    fileprivate var controllerPreferred: Bool {
        get { self[ControllerPreferredKey.self] }
        set { self[ControllerPreferredKey.self] = newValue }
    }
}

extension View {
    func consoleFocusTarget(action: @escaping () -> Void) -> some View { modifier(ConsoleFocusTarget(action: action)) }
    func consoleHorizontalStepTarget(showsRing: Bool = true, action: @escaping () -> Void,
                                     onStep: @escaping (Int) -> Bool) -> some View {
        modifier(ConsoleFocusTarget(action: action, onHorizontalStep: onStep, showsRing: showsRing))
    }
    func consoleAdjustableTarget(_ adjust: @escaping (Int) -> Void) -> some View {
        modifier(ConsoleFocusTarget(action: {}, adjust: adjust))
    }
    func controllerGame(_ id: UUID, launch: (() -> Void)? = nil) -> some View {
        environment(\.controllerGameID, id).environment(\.controllerAction, launch)
    }
    func controllerBackAction() -> some View { environment(\.controllerBack, true) }
    func controllerPreferredFocus(_ preferred: Bool = true) -> some View {
        environment(\.controllerPreferred, preferred)
    }
}

struct ConsoleControllerHints: View {
    var library = false
    var gameplay = false
    @ObservedObject private var controller = ControllerConsole.shared
    var body: some View {
        if controller.active {
            HStack(spacing: 12) {
                if gameplay {
                    hint(.menu, "Menu"); hint(.guestStart, "Start")
                } else {
                    hint(.select, "Select"); hint(.back, "Back")
                    if library { hint(.previousTab, "Tabs"); hint(.nextTab, ""); hint(.actions, "Actions") }
                    else { hint(.menu, "Resume") }
                }
            }.font(.caption2.weight(.medium)).padding(.horizontal, 12).padding(.vertical, 6)
                .lineLimit(1).minimumScaleFactor(0.85)
                .background(.regularMaterial, in: Capsule()).allowsHitTesting(false)
        }
    }

    @ViewBuilder private func hint(_ command: ConsoleCommand, _ text: String) -> some View {
        if let symbol = controller.glyphs[command] {
            if text.isEmpty { Image(systemName: symbol).accessibilityHidden(true) }
            else { Label(text, systemImage: symbol) }
        }
    }
}

struct ConsoleTouchMonitor: UIViewRepresentable {
    func makeUIView(context: Context) -> Monitor { Monitor() }
    func updateUIView(_ uiView: Monitor, context: Context) {}
    static func dismantleUIView(_ uiView: Monitor, coordinator: ()) { uiView.detach() }

    final class Monitor: UIView {
        private weak var observedWindow: UIWindow?
        private let tap = TouchBegan()
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window !== observedWindow else { return }
            detach()
            observedWindow = window
            window?.addGestureRecognizer(tap)
        }
        func detach() {
            observedWindow?.removeGestureRecognizer(tap)
            observedWindow = nil
        }
    }

    private final class TouchBegan: UIGestureRecognizer {
        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            if touches.contains(where: { $0.type == .direct || $0.type == .pencil }) {
                ControllerConsole.shared.noteTouch()
            }
            state = .failed
        }
    }
}
#endif
