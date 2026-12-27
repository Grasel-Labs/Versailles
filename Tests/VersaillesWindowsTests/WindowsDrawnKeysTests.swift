import Foundation
import Testing
import WinSDK
@testable import VersaillesWindows

@Suite struct WindowsDrawnKeysTests {
    private func drawn(_ names: String...) -> WindowsDrawnKeys {
        var row = WindowsDrawnKeys()
        row.show(names)
        return row
    }

    @Test func eitherSideMovesItsKeyAndItStaysUntilBothAreUp() {
        var row = drawn("Ctrl", "Alt", "Espaço")
        row.hear(key: UInt32(VK_RCONTROL), down: true, at: 0)
        #expect(row.down == 0b001)
        row.hear(key: UInt32(VK_LCONTROL), down: true, at: 1)
        row.hear(key: UInt32(VK_RCONTROL), down: false, at: 2)
        #expect(row.down == 0b001)
        row.hear(key: UInt32(VK_LCONTROL), down: false, at: 3)
        #expect(row.down == 0)
        row.hear(key: UInt32(VK_RMENU), down: true, at: 4)
        row.hear(key: UInt32(VK_SPACE), down: true, at: 4)
        #expect(row.down == 0b110)
        row.hear(key: UInt32(VK_F1), down: true, at: 4)
        #expect(row.down == 0b110, "a key that is not drawn")
        row.show(["Ctrl", "Alt", "Espaço"])
        #expect(row.down == 0, "the keyboard went elsewhere")
    }

    @Test func aShortcutOfOneSideIsMovedOnlyByThatSide() {
        var row = drawn("Left Ctrl", "Alt esquerdo")
        row.hear(key: UInt32(VK_RCONTROL), down: true, at: 0)
        row.hear(key: UInt32(VK_RMENU), down: true, at: 0)
        #expect(row.down == 0)
        row.hear(key: UInt32(VK_LCONTROL), down: true, at: 0)
        row.hear(key: UInt32(VK_LMENU), down: true, at: 0)
        #expect(row.down == 0b11)
    }

    @Test func theWindowsKeyAndTheOnesOfTheKeyboardHaveTheirNames() {
        for (name, key) in [("Windows", VK_LWIN), ("Windows", VK_RWIN), ("Shift", VK_RSHIFT), ("Space", VK_SPACE), ("F9", VK_F9), ("K", 0x4B)] {
            var row = drawn(name)
            row.hear(key: UInt32(key), down: true, at: 0)
            #expect(row.down == 1, "\(name)")
        }
    }

    @Test func aQuickTapStaysForTheWholeWayDown() throws {
        var row = drawn("F9")
        row.point(at: 0, down: true, at: 1)
        row.point(at: 0, down: false, at: 1.01)
        #expect(row.down == 1)
        let next = try #require(row.nextRelease)
        row.advance(to: next)
        #expect(row.down == 0 && row.nextRelease == nil)
    }
}

private extension HiddenSettings {
    /// The place of the keys on the page, as Windows has it for who cannot see them.
    var keys: HWND? { controls("STATIC").first { text($0) == "Ctrl + Alt + Espaço" } }

    /// Where the middle of each blue key is, on a line that is below the words of all of them, up or down.
    func lit() throws -> [Int32] {
        let window = try #require(keys)
        var r = RECT()
        GetClientRect(window, &r)
        let screen = GetDC(nil), dc = CreateCompatibleDC(screen), bitmap = CreateCompatibleBitmap(screen, r.right, r.bottom)
        defer { DeleteDC(dc); DeleteObject(bitmap); ReleaseDC(nil, screen) }
        SelectObject(dc, bitmap)
        SendMessageW(window, UINT(WM_PRINTCLIENT), WPARAM(UInt(bitPattern: dc)), LPARAM(PRF_CLIENT))
        var middles: [Int32] = [], start: Int32?
        for x in 0..<r.right {
            let color = GetPixel(dc, x, r.bottom * 104 / 156), blue = Int32(color >> 16 & 255) - Int32(color & 255) > 90
            if blue { start = start ?? x } else if let from = start { middles.append((from + x) / 2); start = nil }
        }
        return middles
    }

    func key(_ key: Int32, scan: Int, right: Bool = false, down: Bool) {
        let isAlt = key == VK_MENU
        PostMessageW(window, UINT(down ? (isAlt ? WM_SYSKEYDOWN : WM_KEYDOWN) : (isAlt ? WM_SYSKEYUP : WM_KEYUP)), WPARAM(key),
                     LPARAM(1 | scan << 16 | (right ? 1 << 24 : 0) | (down ? 0 : 0xC000_0000)))
        settle()
    }

    /// The left button over the page, `x` and `y` inside the place of the keys.
    func mouse(_ message: Int32, _ x: Int32, _ y: Int32) throws {
        let window = try #require(keys)
        var at = POINT(x: x, y: y)
        MapWindowPoints(window, GetParent(window), &at, 1)
        PostMessageW(GetParent(window), UINT(message), WPARAM(MK_LBUTTON), LPARAM(Int(at.y) << 16 | Int(at.x) & 0xFFFF))
        settle()
    }
}

private let shortcutPage: [SettingsLine] = [
    .page(.shortcut, title: "Atalho"), .keys(["Ctrl", "Alt", "Espaço"]),
    .row("Segure para falar"), .recorder("shortcut.record", "Gravar", recording: "Pressione"),
    .page(.general, title: "Geral"), .row("Versão"), .button("other", "Fazer"),
]

/// With real windows, so among `WindowsPillTests`: one at a time.
extension WindowsPillTests {
    private func wait(_ settings: HiddenSettings, for count: Int) async throws -> [Int32] {
        for _ in 0..<200 {
            if try settings.lit().count == count { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        let lit = try settings.lit()
        #expect(lit.count == count)
        return lit
    }

    @Test func eachDrawnKeyGoesDownWithItsOwn() async throws {
        let settings = HiddenSettings(shortcutPage, .shortcut)
        defer { settings.host.stop() }
        #expect(try settings.lit().isEmpty)
        var places: [Int32] = []
        for (key, scan) in [(VK_CONTROL, 0x1D), (VK_MENU, 0x38), (VK_SPACE, 0x39)] {
            settings.key(key, scan: scan, down: true)
            places += try await wait(settings, for: 1)
            settings.key(key, scan: scan, down: false)
            _ = try await wait(settings, for: 0)
        }
        #expect(places == places.sorted() && Set(places).count == 3, "each at its place")
        settings.key(VK_CONTROL, scan: 0x1D, right: true, down: true)
        #expect(try await wait(settings, for: 1).first.map { abs($0 - places[0]) <= 1 } == true, "the right one is the same key")
        settings.key(VK_CONTROL, scan: 0x1D, down: true)
        settings.key(VK_CONTROL, scan: 0x1D, right: true, down: false)
        try await Task.sleep(for: .milliseconds(200))
        #expect(try settings.lit().count == 1, "the left one is still down")
        settings.key(VK_CONTROL, scan: 0x1D, down: false)
        _ = try await wait(settings, for: 0)
        #expect(settings.heard().isEmpty, "it is only for the eye")
    }

    /// It comes as a left Ctrl and a right Alt of the same moment, and the second may be late.
    @Test(arguments: [20, 100]) func altGrMovesOnlyTheAlt(_ pause: Int) async throws {
        let settings = HiddenSettings(shortcutPage, .shortcut)
        defer { settings.host.stop() }
        settings.key(VK_MENU, scan: 0x38, right: true, down: true)
        let alt = try #require(try await wait(settings, for: 1).first)
        settings.key(VK_MENU, scan: 0x38, right: true, down: false)
        _ = try await wait(settings, for: 0)

        let start = GetTickCount()
        while GetTickCount() == start {} // so that both are of the same moment
        PostMessageW(settings.window, UINT(WM_KEYDOWN), WPARAM(VK_CONTROL), 1 | 0x1D << 16)
        PostMessageW(settings.window, UINT(WM_KEYDOWN), WPARAM(VK_MENU), 1 | 0x38 << 16 | 1 << 24)
        settings.settle()
        #expect(try await wait(settings, for: 1).first.map { abs($0 - alt) <= 1 } == true)
        settings.key(VK_CONTROL, scan: 0x1D, down: false)
        settings.key(VK_MENU, scan: 0x38, right: true, down: false)
        _ = try await wait(settings, for: 0)

        settings.key(VK_CONTROL, scan: 0x1D, down: true)
        try await Task.sleep(for: .milliseconds(pause))
        settings.key(VK_MENU, scan: 0x38, right: true, down: true)
        _ = try await wait(settings, for: 2) // a Ctrl of the person goes down as ever
    }

    @Test func aClickMovesTheKeyAndNothingElse() async throws {
        let settings = HiddenSettings(shortcutPage, .shortcut)
        defer { settings.host.stop() }
        settings.enter(settings.tabs[0])
        let focused = settings.focused
        settings.key(VK_MENU, scan: 0x38, down: true)
        let middle = try #require(try await wait(settings, for: 1).first)
        settings.key(VK_MENU, scan: 0x38, down: false)
        _ = try await wait(settings, for: 0)
        var r = RECT()
        GetClientRect(try #require(settings.keys), &r)
        try settings.mouse(WM_LBUTTONDOWN, middle, r.bottom / 2)
        #expect(try await wait(settings, for: 1).first.map { abs($0 - middle) <= 1 } == true)
        try settings.mouse(WM_LBUTTONUP, middle, r.bottom / 2)
        _ = try await wait(settings, for: 0)
        try settings.mouse(WM_LBUTTONDOWN, middle, r.bottom / 2)
        _ = try await wait(settings, for: 1)
        try settings.mouse(WM_MOUSEMOVE, 2, r.bottom / 2)
        _ = try await wait(settings, for: 0)
        #expect(settings.focused == focused)
        #expect(settings.heard().isEmpty)
    }

    @Test func aKeyIsNotLeftDownWhenTheKeyboardOrThePageGoes() async throws {
        let settings = HiddenSettings(shortcutPage, .shortcut)
        defer { settings.host.stop() }
        settings.key(VK_CONTROL, scan: 0x1D, down: true)
        _ = try await wait(settings, for: 1)
        SendMessageW(settings.window, UINT(WM_ACTIVATE), WPARAM(WA_INACTIVE), 0)
        _ = try await wait(settings, for: 0)
        settings.key(VK_CONTROL, scan: 0x1D, down: true)
        _ = try await wait(settings, for: 1)
        settings.open(shortcutPage, .general)
        settings.open(shortcutPage, .shortcut)
        #expect(try settings.lit().isEmpty)
        // While another shortcut is recorded, the keys are its answer.
        settings.key(VK_CONTROL, scan: 0x1D, down: false)
        try settings.click("Gravar")
        settings.key(VK_SPACE, scan: 0x39, down: true)
        try await Task.sleep(for: .milliseconds(200))
        #expect(try settings.lit().isEmpty)
    }
}
