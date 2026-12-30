// SPDX-License-Identifier: GPL-3.0-or-later
import Darwin
import Foundation

/// One line per second of gameplay, kept in Documents/Logs so it can be copied
/// off the phone with the Files app or over USB. It stays on the device and
/// records the system name only: no game names, title IDs or account details.
@MainActor
final class PerformanceLog {
    private static let header = "time,system,game_fps,display_fps,generated_fps,frames,frame_ms_avg,"
        + "frame_ms_max,slow_frames,memory_mb,available_mb,thermal,low_power,speed\n"
    private let writer = Writer(header: PerformanceLog.header)
    private var nextWrite: TimeInterval = 0

    init() { ClawResetFrameTimes() }

    func isDue(_ uptime: TimeInterval) -> Bool { uptime >= nextWrite }

    func write(uptime: TimeInterval, system: String, gameFPS: Double, displayFPS: Double,
               generatedFPS: Double, frames: ClawFrameTimes, availableBytes: UInt64, speed: Int) {
        nextWrite = uptime + 1
        let megabyte = 1_048_576.0
        let fields: [String] = [
            Date().ISO8601Format(), system.replacingOccurrences(of: ",", with: " "),
            String(format: "%.1f", gameFPS), String(format: "%.1f", displayFPS),
            String(format: "%.1f", generatedFPS), String(frames.frames),
            String(format: "%.2f", frames.averageMS), String(format: "%.2f", frames.worstMS),
            String(frames.slow), String(format: "%.0f", Double(Self.footprintBytes()) / megabyte),
            String(format: "%.0f", Double(availableBytes) / megabyte),
            String(ProcessInfo.processInfo.thermalState.rawValue),
            ProcessInfo.processInfo.isLowPowerModeEnabled ? "1" : "0", String(speed),
        ]
        let line: String = fields.joined(separator: ",") + "\n"
        writer.append(line)
    }

    /// The figure iOS compares with the app's memory limit.
    private static func footprintBytes() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }

    /// File work stays off the main thread. Past 2 MB the log becomes
    /// performance.previous.csv and a new one starts.
    private final class Writer: Sendable {
        private let queue = DispatchQueue(label: "claw.performance-log", qos: .utility)
        private let header: String

        init(header: String) { self.header = header }

        func append(_ line: String) {
            queue.async { [header] in
                let files = FileManager.default
                guard let documents = files.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
                let folder = documents.appendingPathComponent("Logs", isDirectory: true)
                let log = folder.appendingPathComponent("performance.csv")
                try? files.createDirectory(at: folder, withIntermediateDirectories: true)
                let size = (try? log.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                if size > 2_000_000 {
                    let previous = folder.appendingPathComponent("performance.previous.csv")
                    try? files.removeItem(at: previous)
                    try? files.moveItem(at: log, to: previous)
                }
                if !files.fileExists(atPath: log.path) {
                    try? Data(header.utf8).write(to: log)
                }
                guard let handle = try? FileHandle(forWritingTo: log) else { return }
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: Data(line.utf8))
            }
        }
    }
}
