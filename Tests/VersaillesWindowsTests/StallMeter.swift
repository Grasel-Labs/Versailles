import Foundation
import Testing

/// How long Swift ran nothing, and how long a thread of the meter's own stood still, while a test ran. A test that ran out of time
/// waited for the computer when both stood still, for Swift's threads when only Swift did, and for an answer that did not come when
/// neither did. It says so only for a test that was slow, and changes nothing in what the test does.
final class StallMeter: @unchecked Sendable {
    private enum Who: Int { case swift, thread }

    private let clock = ContinuousClock()
    private let lock = NSLock()
    private let name: String
    private let start: ContinuousClock.Instant
    private var seen: [ContinuousClock.Instant]
    private var longest: [Duration] = [.zero, .zero]
    private var isOver = false

    init(_ name: String? = nil) {
        self.name = name ?? Test.current?.name ?? "?"
        start = clock.now
        seen = [start, start]
        Task.detached { [self] in
            while tick(.swift) { try? await Task.sleep(for: .milliseconds(100)) }
        }
        Thread.detachNewThread { [self] in
            // Said from this thread too, for a test that never comes back.
            var isTold = false
            while tick(.thread) {
                if !isTold, clock.now - start > .seconds(30) {
                    print(lock.withLock { told("still running") })
                    isTold = true
                }
                Thread.sleep(forTimeInterval: 0.1)
            }
        }
    }

    func end() {
        let line: String? = lock.withLock {
            guard !isOver else { return nil }
            isOver = true
            count(.swift)
            count(.thread)
            return clock.now - start > .seconds(20) || longest.max()! > .seconds(2) ? told("ended") : nil
        }
        if let line { print(line) }
    }

    private func tick(_ who: Who) -> Bool {
        lock.withLock {
            guard !isOver else { return false }
            count(who)
            seen[who.rawValue] = clock.now
            return true
        }
    }

    private func count(_ who: Who) { longest[who.rawValue] = max(longest[who.rawValue], clock.now - seen[who.rawValue]) }

    private func told(_ state: String) -> String {
        "stall \(state) after \(clock.now - start): Swift ran nothing for up to \(longest[0]), a thread of its own stood still for up to "
            + "\(longest[1]) — \(name)"
    }
}
