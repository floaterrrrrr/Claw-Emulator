// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

@main struct ParallelGameLoaderTests {
    enum Failure: Error { case audio }

    @MainActor static func main() {
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        do {
            try ParallelGameLoader.prepare(readAhead: {
                started.signal()
                release.wait()
                finished.signal()
            }) {
                let status = started.wait(timeout: .now() + 5)
                precondition(status == .success)
                release.signal()
                throw Failure.audio
            }
            fatalError("Lost audio activation error")
        } catch Failure.audio {
            let status = finished.wait(timeout: .now())
            precondition(status == .success, "Orphaned read-ahead on launch failure")
        } catch { fatalError("Unexpected failure") }
        var activated = 0
        ParallelGameLoader.prepare(readAhead: nil) { activated += 1 }
        precondition(activated == 1)

        var titles = [UInt64]()
        let memory = CoreMemoryLifecycle { titles.append($0) }
        memory.willResume(title: 7, running: false, ready: true)
        memory.willResume(title: 7, running: true, ready: false)
        precondition(titles.isEmpty)
        memory.didRestore()
        memory.willResume(title: 7, running: true, ready: true)
        memory.willResume(title: 7, running: true, ready: true)
        precondition(titles == [7])
        memory.didRestore()
        memory.willResume(title: 7, running: true, ready: true)
        precondition(titles == [7, 7])
        print("PASS: audio/read overlap, failed launch join and RAM lifecycle")
    }
}
