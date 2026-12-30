// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
#if os(iOS)
import AVFoundation
import os
#endif

// Enter only on the serial core worker, after previous-session teardown.
// Keep AVAudioSession on that worker and join hints even on audio failure.
enum ParallelGameLoader {
    static func prepare(readAhead: (@Sendable () -> Void)?, audio: () throws -> Void) rethrows {
        guard let readAhead else { return try audio() }
        let reads = DispatchGroup()
        DispatchQueue.global(qos: .userInitiated).async(group: reads, execute: readAhead)
        defer { reads.wait() }
        try audio()
    }

#if os(iOS)
    private static let log = Logger(subsystem: "com.claw.app", category: "LaunchTiming")

    static func record(_ stage: String, since start: TimeInterval) {
        let ms = (ProcessInfo.processInfo.systemUptime - start) * 1000
        log.debug("launch \(stage, privacy: .public) \(ms, format: .fixed(precision: 2)) ms")
    }

    static func prepare(game: Game, slot: Int?, store: SaveStateStore) throws {
        let hints: (@Sendable () -> Void)?
        if Claw3DSAvailableMemoryBytes() >= 512 * 1024 * 1024 {
            hints = {
                game.url.path.withCString { ClawAdviseLaunchRead($0) }
                if let slot, let title = game.titleID {
                    store.file(title, slot).path.withCString { ClawAdviseLaunchRead($0) }
                }
            }
        } else {
            hints = nil
        }
        try prepare(readAhead: hints) {
            let start = ProcessInfo.processInfo.systemUptime
            defer { record("audio initialization", since: start) }
            try configureAudioSession(lowLatency: game.platform.core == 1)
        }
    }

    private static func configureAudioSession(lowLatency: Bool) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try session.setPreferredSampleRate(48_000)
        // mGBA requests 5.3 ms callbacks; its native sink adapts to the actual
        // hardware slice and underruns. A preferred duration is only a hint.
        // The verified 3DS callback preference remains 1024 / 48000 seconds.
        try session.setPreferredIOBufferDuration((lowLatency ? 256.0 : 1024.0) / 48_000.0)
        try session.setActive(true)
    }
#endif
}

// On the main actor, after the Continue decision and any state replacement,
// while the guest is still paused. Clients receive identity, never a pointer
// into a RAM allocation which could be invalidated by the next restore.
@MainActor final class CoreMemoryLifecycle {
    private var pending = true
    private let onCoreMemoryReady: (@MainActor (UInt64) -> Void)?

    init(onCoreMemoryReady: (@MainActor (UInt64) -> Void)?) {
        self.onCoreMemoryReady = onCoreMemoryReady
    }

    func didRestore() { pending = true }

    func willResume(title: UInt64, running: Bool, ready: Bool) {
        guard pending, running, ready else { return }
        pending = false
        onCoreMemoryReady?(title)
    }
}
