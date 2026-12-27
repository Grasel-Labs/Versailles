import AppKit
import Observation
import QuartzCore
import VersaillesCore

@MainActor @Observable
final class ShortcutKeyPreview {
    private(set) var down: Set<String> = []
    @ObservationIgnored private var row = ShortcutKeyPresses(keys: [])
    @ObservationIgnored private var release: Task<Void, Never>?
    @ObservationIgnored private var keyUpMonitor: Any?
    private let now: () -> Double

    init(now: @escaping () -> Double = CACurrentMediaTime) { self.now = now }

    isolated deinit { stopFollowingKeyUp() }

    func show(_ keys: [String]) {
        reset()
        row = ShortcutKeyPresses(keys: Set(keys.map(keyLegend)))
    }

    func reset() {
        release?.cancel()
        release = nil
        stopFollowingKeyUp()
        row.reset()
        down = []
    }

    func receive(_ event: NSEvent) {
        switch event.type {
        case .flagsChanged:
            // The flag stays set until both sides are up. Arrows and F keys can carry Fn on their own.
            guard let flag = ModifierChord.modifier(forKeyCode: event.keyCode),
                  let symbol = ShortcutRules.symbols(flag).first else { return }
            set(symbol, down: event.modifierFlags.contains(flag))
        case .keyDown, .keyUp:
            guard !event.isARepeat, let key = ShortcutRules.keys[event.keyCode] else { return }
            let legend = keyLegend(key)
            set(legend, down: event.type == .keyDown)
            if event.type == .keyDown, down.contains(legend) { followKeyUp(of: event.keyCode) }
        default: break
        }
    }

    /// `NSApplication` does not hand a window the release of a key while Command is down. This monitor sees only the
    /// app's own events, changes none, and lives only while the drawn key is down.
    private func followKeyUp(of code: UInt16) {
        stopFollowingKeyUp()
        keyUpMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyUp) { [weak self] event in
            MainActor.assumeIsolated {
                guard event.keyCode == code else { return }
                self?.stopFollowingKeyUp()
                self?.receive(event)
            }
            return event
        }
    }

    private func stopFollowingKeyUp() {
        if let keyUpMonitor { NSEvent.removeMonitor(keyUpMonitor) }
        keyUpMonitor = nil
    }

    func set(_ legend: String, source: ShortcutKeyPresses.Source = .keyboard, down: Bool) {
        row.set(legend, source: source, down: down, at: now())
        refresh()
    }

    private func refresh() {
        if down != row.down { down = row.down }
        release?.cancel()
        release = nil
        guard let next = row.nextRelease else { return }
        release = Task { [weak self, now] in
            do { try await Task.sleep(for: .seconds(max(0, next - now()))) } catch { return }
            self?.row.advance(to: now())
            self?.refresh()
        }
    }
}
