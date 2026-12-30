// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

enum ExternalDisplayRoute: Equatable {
    case handset, primary, both

    init(connected: Bool, dualScreen: Bool, bothOnTV: Bool) {
        self = connected ? (dualScreen && bothOnTV ? .both : .primary) : .handset
    }

    var usesTV: Bool { self != .handset }
    func showsTouchScreen(dualScreen: Bool) -> Bool { dualScreen && self != .both }

    func handsetTouchFrame(main: CGRect, touch: CGRect, dualScreen: Bool) -> CGRect {
        guard showsTouchScreen(dualScreen: dualScreen) else { return .zero }
        return self == .primary ? main : touch
    }

    func televisionFrames(in bounds: CGRect, mainAspect: CGFloat) -> (top: CGRect, bottom: CGRect) {
        guard usesTV, bounds.width > 0, bounds.height > 0 else { return (.zero, .zero) }
        func fit(_ area: CGRect, _ aspect: CGFloat) -> CGRect {
            let width = min(area.width, area.height * aspect)
            let height = width / aspect
            return CGRect(x: area.midX - width / 2, y: area.midY - height / 2, width: width, height: height)
        }
        guard self == .both else { return (fit(bounds, mainAspect), .zero) }
        let gap: CGFloat = 16
        let width = max(0, (bounds.width - gap) / 2)
        let left = CGRect(x: bounds.minX, y: bounds.minY, width: width, height: bounds.height)
        let right = left.offsetBy(dx: width + gap, dy: 0)
        return (fit(left, mainAspect), fit(right, 4 / 3))
    }
}

#if canImport(UIKit)
import UIKit

@MainActor final class ExternalDisplayCoordinator {
    static let shared = ExternalDisplayCoordinator()
    static let changed = Notification.Name("ClawExternalDisplayChanged")
    private var displays: [ExternalDisplayHost] = []
    private var retiringWindows: [ObjectIdentifier: UIWindow] = [:]
    var destination: ExternalDisplayHost? { displays.last }

    func connect(_ host: ExternalDisplayHost) {
        displays.append(host)
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    func disconnect(_ host: ExternalDisplayHost, window: UIWindow?) {
        if host.hasAttachedScreens, let window {
            retiringWindows[ObjectIdentifier(host)] = window
        }
        displays.removeAll { $0 === host }
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    func finishRetirement(_ host: ExternalDisplayHost) {
        guard !host.hasAttachedScreens,
              let window = retiringWindows.removeValue(forKey: ObjectIdentifier(host)) else { return }
        window.isHidden = true
        window.rootViewController = nil
    }
}

@MainActor final class ExternalDisplaySceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var host: ExternalDisplayHost?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard session.role == .windowExternalDisplayNonInteractive, let scene = scene as? UIWindowScene else { return }
        let host = ExternalDisplayHost()
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.isUserInteractionEnabled = false
        self.window = window
        self.host = host
        window.isHidden = false
        ExternalDisplayCoordinator.shared.connect(host)
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        // UIKit owns the physical disconnect. Keep our window and its layer
        // tree alive until the asynchronous handoff moves the last Metal view.
        if let host { ExternalDisplayCoordinator.shared.disconnect(host, window: window) }
        host = nil
        window = nil
    }
}

@MainActor final class ExternalDisplayHost: UIViewController {
    private weak var top: UIView?
    private weak var bottom: UIView?
    private weak var performanceHUD: PerformanceHUDOverlay?
    private var route = ExternalDisplayRoute.handset
    private var aspect: CGFloat = 5 / 3
    private let curtain = UIView()
    var hasAttachedScreens: Bool {
        guard let root = viewIfLoaded else { return false }
        return top?.superview === root || bottom?.superview === root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        curtain.backgroundColor = .black
        curtain.isHidden = true
        view.addSubview(curtain)
    }

    func present(top: UIView, bottom: UIView?, route: ExternalDisplayRoute, aspect: CGFloat) {
        loadViewIfNeeded()
        self.top = top
        self.bottom = bottom
        self.route = route
        self.aspect = aspect
        view.insertSubview(top, belowSubview: curtain)
        if let bottom { view.insertSubview(bottom, belowSubview: curtain) }
        view.setNeedsLayout()
        view.layoutIfNeeded()
    }

    func attachPerformanceHUD(_ hud: PerformanceHUDOverlay?) {
        loadViewIfNeeded()
        performanceHUD = hud
        if let hud, hud.superview !== view {
            view.insertSubview(hud, belowSubview: curtain)
        }
        view.setNeedsLayout()
    }

    func removePresentation() {
        guard !hasAttachedScreens else { return }
        ExternalDisplayCoordinator.shared.finishRetirement(self)
        top = nil
        bottom = nil
        performanceHUD = nil
        curtain.isHidden = true
    }

    func showRestoreCurtain(_ show: Bool) { curtain.isHidden = !show }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let frames = route.televisionFrames(in: view.safeAreaLayoutGuide.layoutFrame, mainAspect: aspect)
        top?.frame = frames.top
        bottom?.frame = frames.bottom
        // A TV's overscan inset is not a usable status-bar ear.
        performanceHUD?.place(primaryScreenRect: frames.top,
                              safeArea: view.safeAreaLayoutGuide.layoutFrame, allowEar: false)
        curtain.frame = view.bounds
    }
}
#endif
