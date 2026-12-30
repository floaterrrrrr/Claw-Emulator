// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

final class AppReviewPromptTracker {
    static let cumulativeSecondsKey = "claw.review.cumulativeForegroundSeconds"
    static let secondsVersionKey = "claw.review.secondsVersion"
    static let lastPromptedVersionKey = "claw.review.lastPromptedVersion"
    static let lastPromptedDateKey = "claw.review.lastPromptedDate"
    static let defaultThresholdSeconds: TimeInterval = 600

    private let defaults: UserDefaults
    private let currentVersion: String
    private let thresholdSeconds: TimeInterval
    private var activeSessionStart: TimeInterval?
    private(set) var inActiveGameplay = false

    init(
        defaults: UserDefaults = .standard,
        currentVersion: String,
        thresholdSeconds: TimeInterval = AppReviewPromptTracker.defaultThresholdSeconds
    ) {
        self.defaults = defaults
        self.currentVersion = currentVersion
        self.thresholdSeconds = max(0, thresholdSeconds)
        // Time counts per version, so an update is used before it is rated.
        if defaults.string(forKey: Self.secondsVersionKey) != currentVersion {
            defaults.set(currentVersion, forKey: Self.secondsVersionKey)
            defaults.set(0.0, forKey: Self.cumulativeSecondsKey)
        }
    }

    var hasPromptedForCurrentVersion: Bool {
        defaults.string(forKey: Self.lastPromptedVersionKey) == currentVersion
    }

    func totalForegroundSeconds(at uptime: TimeInterval) -> TimeInterval {
        let stored = max(0, defaults.double(forKey: Self.cumulativeSecondsKey))
        guard let start = activeSessionStart else { return stored }
        return stored + max(0, uptime - start)
    }

    func hasReachedThreshold(at uptime: TimeInterval) -> Bool {
        totalForegroundSeconds(at: uptime) >= thresholdSeconds
    }

    func noteDidBecomeActive(at uptime: TimeInterval) {
        if let start = activeSessionStart {
            checkpoint(at: max(uptime, start))
        } else {
            activeSessionStart = uptime
        }
    }

    func noteWillResignActive(at uptime: TimeInterval) {
        checkpoint(at: uptime)
        activeSessionStart = nil
    }

    func setActiveGameplay(_ active: Bool, at uptime: TimeInterval) {
        checkpoint(at: uptime)
        inActiveGameplay = active
    }

    func checkpoint(at uptime: TimeInterval) {
        guard let start = activeSessionStart else { return }
        let delta = max(0, uptime - start)
        if delta > 0 {
            let stored = max(0, defaults.double(forKey: Self.cumulativeSecondsKey))
            defaults.set(stored + delta, forKey: Self.cumulativeSecondsKey)
        }
        activeSessionStart = uptime
    }

    func shouldRequestReviewNow(at uptime: TimeInterval, isForegroundActive: Bool) -> Bool {
        guard isForegroundActive, !inActiveGameplay, !hasPromptedForCurrentVersion else {
            return false
        }
        return totalForegroundSeconds(at: uptime) >= thresholdSeconds
    }

    func markPrompted(at uptime: TimeInterval, date: Date = Date()) {
        checkpoint(at: uptime)
        defaults.set(currentVersion, forKey: Self.lastPromptedVersionKey)
        defaults.set(date.timeIntervalSince1970, forKey: Self.lastPromptedDateKey)
    }
}

#if canImport(StoreKit) && canImport(UIKit)
import StoreKit
import UIKit

@MainActor final class AppReviewPromptManager {
    static let shared = AppReviewPromptManager()

    private let tracker: AppReviewPromptTracker
    private var started = false
    private var observers: [NSObjectProtocol] = []
    private var timer: Timer?

    private static var isAutomatedTestRun: Bool {
#if CLAW_FRONTEND_FIXTURE
        return true
#else
        return ProcessInfo.processInfo.arguments.contains {
            $0.hasPrefix("--test-") || $0.hasPrefix("--fixture-")
        }
#endif
    }

    init(defaults: UserDefaults = .standard) {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.2.0"
        self.tracker = AppReviewPromptTracker(defaults: defaults, currentVersion: version)
    }

    func start() {
        guard !started else { return }
        started = true
        let uptime = ProcessInfo.processInfo.systemUptime
        if UIApplication.shared.applicationState == .active {
            tracker.noteDidBecomeActive(at: uptime)
        }

        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                            object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let now = ProcessInfo.processInfo.systemUptime
                self.tracker.noteDidBecomeActive(at: now)
                self.startTimerIfNeeded()
                self.requestReviewIfEligible()
            }
        })
        observers.append(center.addObserver(forName: UIApplication.willResignActiveNotification,
                                            object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.tracker.noteWillResignActive(at: ProcessInfo.processInfo.systemUptime)
                self.stopTimer()
            }
        })
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                            object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.tracker.noteWillResignActive(at: ProcessInfo.processInfo.systemUptime)
                self.stopTimer()
            }
        })
        observers.append(center.addObserver(forName: UIApplication.willTerminateNotification,
                                            object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.tracker.noteWillResignActive(at: ProcessInfo.processInfo.systemUptime)
                self.stopTimer()
            }
        })

        startTimerIfNeeded()
        requestReviewIfEligible()
    }

    func enterGameplay() {
        start()
        tracker.setActiveGameplay(true, at: ProcessInfo.processInfo.systemUptime)
    }

    func enterPauseMenu() {
        start()
        tracker.setActiveGameplay(false, at: ProcessInfo.processInfo.systemUptime)
        requestReviewIfEligible()
    }

    func exitGameplay() {
        start()
        tracker.setActiveGameplay(false, at: ProcessInfo.processInfo.systemUptime)
        requestReviewIfEligible()
    }

    func noteHomeVisible() {
        start()
        tracker.setActiveGameplay(false, at: ProcessInfo.processInfo.systemUptime)
        requestReviewIfEligible()
    }

    private func startTimerIfNeeded() {
        guard timer == nil, !tracker.hasPromptedForCurrentVersion,
              UIApplication.shared.applicationState == .active else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let now = ProcessInfo.processInfo.systemUptime
                self.tracker.checkpoint(at: now)
                self.requestReviewIfEligible()
            }
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func requestReviewIfEligible() {
        if tracker.hasPromptedForCurrentVersion {
            stopTimer()
            return
        }
        guard !Self.isAutomatedTestRun else { return }
        let uptime = ProcessInfo.processInfo.systemUptime
        let active = UIApplication.shared.applicationState == .active
        guard tracker.shouldRequestReviewNow(at: uptime, isForegroundActive: active) else { return }
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive && $0.session.role == .windowApplication }) else { return }
        tracker.markPrompted(at: uptime)
        stopTimer()
        AppStore.requestReview(in: scene)
    }
}
#endif
