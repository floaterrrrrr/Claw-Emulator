// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

@main enum AppReviewTests {
    static func main() {
        let suite = "Claw.Review.Tests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { fatalError("No fixture defaults") }
        defer { defaults.removePersistentDomain(forName: suite) }

        // 1. Accumulates foreground time across active/background sessions and persists across launches.
        let launch1 = AppReviewPromptTracker(defaults: defaults, currentVersion: "1.2.0", thresholdSeconds: 600)
        launch1.noteDidBecomeActive(at: 100)
        precondition(launch1.totalForegroundSeconds(at: 400) == 300)
        precondition(!launch1.hasReachedThreshold(at: 400))
        precondition(!launch1.shouldRequestReviewNow(at: 400, isForegroundActive: true))
        launch1.noteWillResignActive(at: 400) // 300s persisted

        // Background gap (uptime 400 -> 2000) must NOT count toward foreground usage.
        let launch2 = AppReviewPromptTracker(defaults: defaults, currentVersion: "1.2.0", thresholdSeconds: 600)
        precondition(launch2.totalForegroundSeconds(at: 2000) == 300,
                     "Background time must not count toward active usage")
        launch2.noteDidBecomeActive(at: 2000)
        precondition(launch2.totalForegroundSeconds(at: 2299) == 599)
        precondition(!launch2.hasReachedThreshold(at: 2299))
        precondition(!launch2.shouldRequestReviewNow(at: 2299, isForegroundActive: true))

        // 2. Active gameplay crosses the 600s threshold, but review prompt is deferred while playing.
        launch2.setActiveGameplay(true, at: 2250)
        precondition(launch2.totalForegroundSeconds(at: 2300) == 600)
        precondition(launch2.hasReachedThreshold(at: 2300))
        precondition(!launch2.shouldRequestReviewNow(at: 2300, isForegroundActive: true),
                     "Review prompt must NOT fire over live gameplay")

        // 3. Exiting gameplay or opening Pause Menu transitions to a safe boundary and triggers prompt.
        launch2.setActiveGameplay(false, at: 2310)
        precondition(!launch2.shouldRequestReviewNow(at: 2310, isForegroundActive: false),
                     "Review prompt must require foreground active state")
        precondition(launch2.shouldRequestReviewNow(at: 2310, isForegroundActive: true),
                     "Review prompt should trigger at safe boundary once >= 600s")

        // 4. Marking prompted deduplicates for the current version across subsequent boundaries & relaunches.
        launch2.markPrompted(at: 2310)
        precondition(launch2.hasPromptedForCurrentVersion)
        precondition(!launch2.shouldRequestReviewNow(at: 2500, isForegroundActive: true),
                     "Must not prompt twice in the same version")

        let relaunchSameVersion = AppReviewPromptTracker(defaults: defaults, currentVersion: "1.2.0", thresholdSeconds: 600)
        relaunchSameVersion.noteDidBecomeActive(at: 3000)
        precondition(relaunchSameVersion.hasPromptedForCurrentVersion)
        precondition(!relaunchSameVersion.shouldRequestReviewNow(at: 4000, isForegroundActive: true),
                     "Same version deduplication must persist across relaunch")

        // 5. A new app version may ask again, but only after its own 600s of use.
        let nextVersion = AppReviewPromptTracker(defaults: defaults, currentVersion: "1.3.0", thresholdSeconds: 600)
        nextVersion.noteDidBecomeActive(at: 5000)
        precondition(!nextVersion.hasPromptedForCurrentVersion)
        precondition(nextVersion.totalForegroundSeconds(at: 5000) == 0)
        precondition(!nextVersion.shouldRequestReviewNow(at: 5599, isForegroundActive: true),
                     "An update must not prompt on time spent in the previous version")
        precondition(nextVersion.shouldRequestReviewNow(at: 5600, isForegroundActive: true))
        nextVersion.noteWillResignActive(at: 5300)
        let nextVersionRelaunch = AppReviewPromptTracker(defaults: defaults, currentVersion: "1.3.0", thresholdSeconds: 600)
        precondition(nextVersionRelaunch.totalForegroundSeconds(at: 6000) == 300,
                     "Relaunching the same version must keep its time")

        // 6. Time stored before it was counted per version belongs to an older version.
        defaults.removeObject(forKey: AppReviewPromptTracker.secondsVersionKey)
        defaults.set(5000.0, forKey: AppReviewPromptTracker.cumulativeSecondsKey)
        let updated = AppReviewPromptTracker(defaults: defaults, currentVersion: "1.3.0", thresholdSeconds: 600)
        precondition(updated.totalForegroundSeconds(at: 7000) == 0)

        print("PASS: AppReviewPromptTracker 600s foreground accumulation, gameplay deferral, safe boundaries and version deduplication")
    }
}
