/// Visual feedback only. Each platform supplies the same identifier for a drawn key and its events.
/// Times are monotonic seconds. Wake once at nextRelease only if a tap ended before the face landed.
public struct ShortcutKeyPresses: Sendable {
    public enum Source: Sendable { case keyboard, left, right, pointer }
    public static let pressDuration = 0.09

    private struct Press: Sendable {
        var sources: Set<Source> = []
        var earliestRelease: Double
    }

    private let keys: Set<String>
    private var presses: [String: Press] = [:]

    public init(keys: Set<String>) { self.keys = keys }

    public var down: Set<String> { Set(presses.keys) }
    public var nextRelease: Double? {
        presses.values.compactMap { $0.sources.isEmpty ? $0.earliestRelease : nil }.min()
    }

    public mutating func set(_ key: String, source: Source = .keyboard, down: Bool, at now: Double) {
        guard keys.contains(key) else { return }
        var press = presses[key] ?? Press(earliestRelease: now)
        if down {
            if press.sources.isEmpty { press.earliestRelease = now + Self.pressDuration }
            press.sources.insert(source)
        } else {
            press.sources.remove(source)
        }
        presses[key] = press.sources.isEmpty && now >= press.earliestRelease ? nil : press
    }

    public mutating func advance(to now: Double) {
        presses = presses.filter { !$0.value.sources.isEmpty || $0.value.earliestRelease > now }
    }

    public mutating func reset() { presses.removeAll() }
}
