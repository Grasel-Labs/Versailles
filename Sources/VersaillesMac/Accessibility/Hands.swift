import ApplicationServices
import os
import VersaillesCore

/// Whether the person took a window in hand, from when this is made on: the mouse pressed on it or on the menu bar, or a shortcut. A plain key is not
/// about any window, nor is a press somewhere else. Asked over and over, it remembers.
final class Hands: Sendable {
    /// What the keys and the mouse did since the last time they were asked.
    struct Reading {
        /// A key went down, besides the ones held since the start.
        var isKeyDown = false
        /// Command, Control or Option is down.
        var hasModifiers = false
        /// Where the mouse is, when its button went down or is still down.
        var press: Point?
        var isOnMenuBar = false
    }

    struct Memory {
        private(set) var hasTouched = false
        private var hadModifiers = false

        /// `window`: where it is now. Its edges are taken a little outside of it, to be made larger.
        mutating func see(_ reading: Reading, window: Rect?) {
            if reading.isKeyDown, reading.hasModifiers || hadModifiers { hasTouched = true }
            hadModifiers = reading.hasModifiers
            guard let press = reading.press else { return }
            let isOnIt = window.map { $0.minX - 8...$0.maxX + 8 ~= press.x && $0.minY - 8...$0.maxY + 8 ~= press.y } ?? false
            if isOnIt || reading.isOnMenuBar { hasTouched = true }
        }
    }

    private struct State {
        var memory = Memory(), since = ContinuousClock.now
        /// The keys held to talk repeat by themselves, so the ones that are down by then count only once they are let go.
        var held = (0..<128).map(CGKeyCode.init).filter { CGEventSource.keyState(.hidSystemState, key: $0) }
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let read: @Sendable (inout State) -> Reading

    /// `reading`: what stands in for the keys and the mouse of this Mac.
    init(reading: (@Sendable () -> Reading)? = nil) {
        if let reading { read = { _ in reading() } } else { read = Self.readTheMac }
    }

    func haveTouched(_ window: @autoclosure () -> Rect?) -> Bool {
        // The window is asked outside of the lock, and only when it matters.
        let reading = state.withLock { read(&$0) }, frame = reading.press == nil ? nil : window()
        return state.withLock { state in
            state.memory.see(reading, window: frame)
            return state.memory.hasTouched
        }
    }

    @Sendable private static func readTheMac(_ state: inout State) -> Reading {
        let since = state.since
        state.since = ContinuousClock.now
        func came(_ event: CGEventType) -> Bool {
            CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: event) < since.duration(to: ContinuousClock.now) / .seconds(1)
        }
        var reading = Reading()
        reading.isKeyDown = state.held.isEmpty && came(.keyDown)
        state.held = state.held.filter { CGEventSource.keyState(.hidSystemState, key: $0) }
        reading.hasModifiers = !CGEventSource.flagsState(.hidSystemState).isDisjoint(with: [.maskCommand, .maskControl, .maskAlternate])
        if came(.leftMouseDown) || CGEventSource.buttonState(.hidSystemState, button: .left), let point = CGEvent(source: nil)?.location {
            reading.press = Point(x: point.x, y: point.y)
            var display = CGDirectDisplayID(), count: UInt32 = 0
            reading.isOnMenuBar = CGGetDisplaysWithPoint(point, 1, &display, &count) == .success && count > 0 && point.y - CGDisplayBounds(display).minY < 38
        }
        return reading
    }
}
