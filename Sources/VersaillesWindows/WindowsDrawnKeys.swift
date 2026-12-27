import CWinNative
import VersaillesCore
import WinSDK

/// Which of the keys drawn on the shortcut page are down, by the rule of every system. Only for the eye: the shortcut, its recorder and the
/// keyboard go on as they were. The window tells it only what comes to it while that page is in front, and nothing is kept.
struct WindowsDrawnKeys {
    private var names: [String] = []
    private var presses = ShortcutKeyPresses(keys: [])

    /// Other keys are drawn, or the keyboard went elsewhere: none is down.
    mutating func show(_ names: [String]) {
        self.names = names
        presses = ShortcutKeyPresses(keys: Set(names))
    }

    /// `key`: a `VK_*` that tells left from right. A shortcut that asks for one side draws its name, and the other side is not that key.
    mutating func hear(key: UInt32, down: Bool, at now: Double) {
        let side = WindowsModifierFlags(key: key)
        let written = WindowsShortcut(modifiers: side.modifiers, key: side.isEmpty ? key : 0)
        let called = ["pt-BR", "en-US"].flatMap { written.names([$0]) + side.names(preferredLanguages: [$0]) }
        guard let name = names.first(where: called.contains) else { return }
        let isLeft = !side.isDisjoint(with: [.leftControl, .leftAlt, .leftShift, .leftWindows])
        presses.set(name, source: side.isEmpty ? .keyboard : isLeft ? .left : .right, down: down, at: now)
    }

    mutating func point(at index: Int, down: Bool, at now: Double) {
        guard names.indices.contains(index) else { return }
        presses.set(names[index], source: .pointer, down: down, at: now)
    }

    mutating func advance(to now: Double) { presses.advance(to: now) }

    /// One bit for each key, in the order they are drawn.
    var down: UInt32 { names.indices.reduce(0) { presses.down.contains(names[$1]) ? $0 | 1 << $1 : $0 } }
    var nextRelease: Double? { presses.nextRelease }

    /// Of the one Settings window. Only its thread gets here.
    private nonisolated(unsafe) static var shown = WindowsDrawnKeys()

    static func connect() {
        versailles_win_settings_set_drawn_keys { what, names, key, isDown, now, next in
            switch Int(what) {
            case VERSAILLES_WIN_DRAWN_KEYS_SHOW: WindowsDrawnKeys.shown.show(names.map { String(cString: $0).split(separator: "\t").map(String.init) } ?? [])
            case VERSAILLES_WIN_DRAWN_KEYS_KEY: WindowsDrawnKeys.shown.hear(key: UInt32(key), down: isDown != 0, at: now)
            case VERSAILLES_WIN_DRAWN_KEYS_POINTER: WindowsDrawnKeys.shown.point(at: Int(key), down: isDown != 0, at: now)
            default: WindowsDrawnKeys.shown.advance(to: now)
            }
            next?.pointee = WindowsDrawnKeys.shown.nextRelease ?? 0
            return WindowsDrawnKeys.shown.down
        }
    }
}
