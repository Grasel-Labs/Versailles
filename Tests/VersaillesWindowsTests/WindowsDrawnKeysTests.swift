import CWinNative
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

// ---- Só da sessão de tela (não vai para o PR) ----

private let ofTheSession = (ProcessInfo.processInfo.environment["VERSAILLES_PICTURES"] ?? "") + "/"

/// What the keys draw at this moment. No frame of the screen is waited for, so the moment is the one asked.
private struct DrawnNow {
    var pixels: [UInt8], width: Int32, height: Int32

    init(_ window: HWND) {
        var r = RECT()
        GetClientRect(window, &r)
        (width, height) = (r.right, r.bottom)
        let screen = GetDC(nil), dc = CreateCompatibleDC(screen), bitmap = CreateCompatibleBitmap(screen, width, height)
        defer { DeleteDC(dc); DeleteObject(bitmap); ReleaseDC(nil, screen) }
        let old = SelectObject(dc, bitmap)
        SendMessageW(window, UINT(WM_PRINTCLIENT), WPARAM(UInt(bitPattern: dc)), LPARAM(PRF_CLIENT))
        SelectObject(dc, old)
        var info = BITMAPINFO()
        info.bmiHeader = BITMAPINFOHEADER(biSize: DWORD(MemoryLayout<BITMAPINFOHEADER>.size), biWidth: width, biHeight: -height, biPlanes: 1, biBitCount: 32,
                                          biCompression: DWORD(BI_RGB), biSizeImage: 0, biXPelsPerMeter: 0, biYPelsPerMeter: 0, biClrUsed: 0, biClrImportant: 0)
        pixels = [UInt8](repeating: 0, count: Int(width * height) * 4)
        GetDIBits(dc, bitmap, 0, UINT(height), &pixels, &info, UINT(DIB_RGB_COLORS))
        for at in stride(from: 0, to: pixels.count, by: 4) { (pixels[at], pixels[at + 2], pixels[at + 3]) = (pixels[at + 2], pixels[at], 255) }
    }

    /// The middle of each blue key.
    var lit: [Int32] {
        var middles: [Int32] = [], start: Int32?
        for x in 0..<width {
            let at = (Int(height * 104 / 156) * Int(width) + Int(x)) * 4
            if Int(pixels[at + 2]) - Int(pixels[at]) > 90 { start = start ?? x } else if let from = start { middles.append((from + x) / 2); start = nil }
        }
        return middles
    }

    func save(_ name: String) throws {
        var bytes: UnsafeMutablePointer<UInt8>?, count = 0
        #expect(versailles_win_encode_image(pixels, width, height, 0, 0, &bytes, &count) == 0)
        defer { versailles_win_free(bytes) }
        let folder = URL(fileURLWithPath: ofTheSession)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(bytes: try #require(bytes), count: count).write(to: folder.appendingPathComponent(name + ".png"))
    }
}

private func keysPage(_ names: [String]) -> [SettingsLine] {
    [.page(.shortcut, title: "Atalho"), .keys(names), .row("Segure para falar"), .recorder("shortcut.record", "Gravar", recording: "Pressione")]
}

private extension HiddenSettings {
    func row(_ names: [String]) throws -> HWND { try #require(controls("STATIC").first { text($0) == names.joined(separator: " + ") }) }
}

private func untilThen(_ milliseconds: Int, since: ContinuousClock.Instant) { while ContinuousClock.now - since < .milliseconds(milliseconds) {} }

private func strike(_ key: Int32, down: Bool, extended: Bool = false) {
    var input = INPUT()
    input.type = DWORD(INPUT_KEYBOARD)
    input.ki.wVk = WORD(key)
    input.ki.wScan = WORD(MapVirtualKeyW(UINT(key), UINT(MAPVK_VK_TO_VSC)))
    input.ki.dwFlags = (down ? 0 : DWORD(KEYEVENTF_KEYUP)) | (extended ? DWORD(KEYEVENTF_EXTENDEDKEY) : 0)
    _ = SendInput(1, &input, Int32(MemoryLayout<INPUT>.size))
}

extension WindowsPillTests {
    /// The moments of the strip of the Mac. Each one is a press of its own, so one drawing never delays the next.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERSAILLES_PICTURES"] != nil)) func sessaoTeclas() throws {
        var animated: WindowsBool = true
        SystemParametersInfoW(UINT(SPI_GETCLIENTAREAANIMATION), 0, &animated, 0)
        defer { SystemParametersInfoW(UINT(SPI_SETCLIENTAREAANIMATION), 0, UnsafeMutableRawPointer(bitPattern: animated.boolValue ? 1 : 0), 0) }
        for light in [true, false] {
            try withWindows(light: light) {
                for (tag, names) in [("espaco", ["Espaço"]), ("atalho", ["Ctrl", "Alt", "Espaço"])] {
                    let settings = HiddenSettings(keysPage(names), .shortcut)
                    defer { settings.host.stop() }
                    settings.size(864, 554, scale: 192)
                    let row = try settings.row(names), page = try #require(GetParent(row))
                    var r = RECT()
                    GetClientRect(row, &r)
                    // On the row of three, the first one.
                    var at = POINT(x: names.count == 1 ? r.right / 2 : 0, y: r.bottom / 2)
                    if names.count > 1 {
                        settings.key(VK_CONTROL, scan: 0x1D, down: true)
                        Thread.sleep(forTimeInterval: 0.2)
                        at.x = try #require(DrawnNow(row).lit.first)
                        settings.key(VK_CONTROL, scan: 0x1D, down: false)
                        Thread.sleep(forTimeInterval: 0.6)
                    }
                    MapWindowPoints(row, page, &at, 1)
                    let place = LPARAM(Int(at.y) << 16 | Int(at.x) & 0xFFFF)
                    func hold(_ down: Bool) { SendMessageW(page, UINT(down ? WM_LBUTTONDOWN : WM_LBUTTONUP), WPARAM(down ? MK_LBUTTON : 0), place) }
                    for moves in [true, false] {
                        SystemParametersInfoW(UINT(SPI_SETCLIENTAREAANIMATION), 0, UnsafeMutableRawPointer(bitPattern: moves ? 1 : 0), 0)
                        for ms in moves ? [0, 12, 35, 90, 130, 180, 270, 390] : [0, 90] {
                            if ms > 0 { hold(true) }
                            let since = ContinuousClock.now
                            if ms > 90 { untilThen(90, since: since); hold(false) }
                            untilThen(ms, since: since)
                            let frame = DrawnNow(row)
                            if ms > 0, ms <= 90 { hold(false) }
                            try frame.save("teclas-\(light ? "claro" : "escuro")-\(tag)-\(moves ? "" : "parada-")\(String(repeating: "0", count: 3 - String(ms).count))\(ms)")
                            Thread.sleep(forTimeInterval: 0.65)
                        }
                    }
                }
            }
        }
    }

    /// The keys as the keyboard sends them, with the window in front. Says what it saw in `teclas-de-verdade.txt`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERSAILLES_PICTURES"] != nil)) func sessaoTeclasDeVerdade() throws {
        let settings = HiddenSettings(keysPage(["Windows", "Alt", "K"]), .shortcut)
        var said: [String] = []
        defer {
            for key in [VK_SPACE, VK_LMENU, VK_LCONTROL] { strike(key, down: false) }
            for key in [VK_RMENU, VK_LWIN] { strike(key, down: false, extended: true) }
            settings.host.stop()
            try? said.joined(separator: "\n").write(toFile: ofTheSession + "teclas-de-verdade.txt", atomically: true, encoding: .utf8)
        }
        func show(_ names: [String]) throws -> HWND {
            // The one these tests open stays out of the screen for as long as it lives: this is another.
            settings.close()
            settings.host.openSettings(SettingsLine.encode(keysPage(names)), section: .shortcut, hidden: false)
            settings.settle()
            let window = try #require(settings.window)
            SetWindowPos(window, HWND(bitPattern: -1), 0, 0, 0, 0, UINT(SWP_NOMOVE | SWP_NOSIZE))
            // A click on an empty place brings it to the front, as a person would.
            var r = RECT()
            GetWindowRect(window, &r)
            SetCursorPos((r.left + r.right) / 2, r.bottom - 24)
            for flag in [MOUSEEVENTF_LEFTDOWN, MOUSEEVENTF_LEFTUP] {
                var click = INPUT()
                click.type = DWORD(INPUT_MOUSE)
                click.mi.dwFlags = DWORD(flag)
                _ = SendInput(1, &click, Int32(MemoryLayout<INPUT>.size))
            }
            Thread.sleep(forTimeInterval: 0.4)
            said.append("a janela está na frente: \(GetForegroundWindow() == window)")
            return try settings.row(names)
        }
        func see(_ what: String, _ row: HWND, _ wanted: Int, after seconds: Double = 0.25) {
            Thread.sleep(forTimeInterval: seconds)
            let count = DrawnNow(row).lit.count
            said.append("\(count == wanted ? "certo" : "ERRADO"): \(what): \(count) embaixo, esperado \(wanted)")
            #expect(count == wanted, "\(what)")
        }

        var row = try show(["Windows", "Alt", "K"])
        strike(VK_LWIN, down: true, extended: true)
        see("tecla Windows apertada", row, 1)
        strike(VK_LWIN, down: false, extended: true)
        see("tecla Windows solta, com o menu Iniciar aberto", row, 0, after: 1.2)
        strike(VK_ESCAPE, down: true)
        strike(VK_ESCAPE, down: false)
        Thread.sleep(forTimeInterval: 0.6)

        row = try show(["Ctrl", "Alt", "Espaço"])
        if let brazilian = LoadKeyboardLayoutW(wideString("00010416"), 0) {
            PostMessageW(settings.window, UINT(WM_INPUTLANGCHANGEREQUEST), 0, LPARAM(Int(bitPattern: brazilian)))
            settings.settle()
        }
        strike(VK_RMENU, down: true, extended: true)
        see("AltGr move só o Alt", row, 1)
        strike(VK_RMENU, down: false, extended: true)
        see("AltGr solto", row, 0, after: 0.7)

        try #require(settings.host.setShortcut(WindowsShortcut(modifiers: UInt32(MOD_CONTROL | MOD_ALT), key: UInt32(VK_SPACE)), name: "Ctrl + Alt + Espaço"))
        strike(VK_LCONTROL, down: true)
        see("Ctrl do atalho em vigor", row, 1)
        strike(VK_LMENU, down: true)
        see("Ctrl e Alt", row, 2)
        strike(VK_SPACE, down: true)
        see("o atalho em vigor inteiro", row, 3)
        for key in [VK_SPACE, VK_LMENU, VK_LCONTROL] { strike(key, down: false) }
        see("tudo solto", row, 0, after: 0.8)
    }
}

extension WindowsPillTests {
    /// Proof only: what each keyboard writes with AltGr, and whether writing with it calls the app. Says it in `altgr.txt`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERSAILLES_PICTURES"] != nil)) func sessaoAltGr() throws {
        var said: [String] = []
        defer { try? said.joined(separator: "\n").write(toFile: ofTheSession + "altgr.txt", atomically: true, encoding: .utf8) }
        for name in ["00000409", "00020409", "00000416", "00010416", "00000407", "0000040A", "00000415"] {
            guard let layout = LoadKeyboardLayoutW(wideString(name), UINT(KLF_NOTELLSHELL)) else { said.append("\(name): none"); continue }
            var state = [BYTE](repeating: 0, count: 256)
            for key in [VK_CONTROL, VK_LCONTROL, VK_MENU, VK_RMENU] { state[Int(key)] = 0x80 }
            for (label, key) in [("space", UINT(VK_SPACE)), ("Q", UINT(0x51)), ("W", UINT(0x57)), ("E", UINT(0x45))] {
                var text = [WCHAR](repeating: 0, count: 8)
                let count = ToUnicodeEx(key, MapVirtualKeyExW(key, UINT(MAPVK_VK_TO_VSC), layout), state, &text, 8, 4, layout)
                said.append("\(name) \(label): \(count) \(text.prefix(Int(abs(count))).map { String($0, radix: 16) })")
            }
        }
        let settings = HiddenSettings([.page(.general, title: "Geral"), .row("Um texto"), .text("text", value: "", width: 300)])
        settings.close()
        defer {
            for key in [VK_SPACE, VK_LMENU, VK_LCONTROL] { strike(key, down: false) }
            strike(VK_RMENU, down: false, extended: true)
            settings.host.stop()
        }
        settings.host.openSettings(SettingsLine.encode([.page(.general, title: "Geral"), .row("Um texto"), .text("text", value: "", width: 300)]), section: .general, hidden: false)
        settings.settle()
        let window = try #require(settings.window)
        SetWindowPos(window, HWND(bitPattern: -1), 0, 0, 0, 0, UINT(SWP_NOMOVE | SWP_NOSIZE))
        let field = try #require(settings.controls("EDIT").first)
        for (layoutName, name) in [("00000409", "US"), ("00010416", "ABNT2"), ("00000409", "US again"), ("00020409", "US-Intl"), ("00000407", "German")] {
            let layout = LoadKeyboardLayoutW(wideString(layoutName), 0)
            for (shortcut, words) in [(WindowsShortcut(modifiers: 3, key: 32), "Ctrl+Alt+Space"), (WindowsShortcut(modifiers: 2, key: 32), "Ctrl+Space"), (WindowsShortcut(modifiers: 3, key: 0x51), "Ctrl+Alt+Q")] {
                let isTaken = settings.host.setShortcut(shortcut, name: words)
                for (key, keyName) in [(Int32(0x51), "Q"), (Int32(0x57), "W"), (VK_SPACE, "Space")] {
                    for (realControl, alt) in [(false, VK_RMENU), (true, VK_LMENU)] {
                        var r = RECT()
                        GetWindowRect(field, &r)
                        SetCursorPos((r.left + r.right) / 2, (r.top + r.bottom) / 2)
                        for flag in [MOUSEEVENTF_LEFTDOWN, MOUSEEVENTF_LEFTUP] {
                            var click = INPUT()
                            click.type = DWORD(INPUT_MOUSE)
                            click.mi.dwFlags = DWORD(flag)
                            _ = SendInput(1, &click, Int32(MemoryLayout<INPUT>.size))
                        }
                        Thread.sleep(forTimeInterval: 0.2)
                        PostMessageW(window, UINT(WM_INPUTLANGCHANGEREQUEST), 0, LPARAM(Int(bitPattern: layout)))
                        settings.settle()
                        settings.type("", in: field)
                        _ = settings.heard()
                        if realControl { strike(VK_LCONTROL, down: true); Thread.sleep(forTimeInterval: 0.1) }
                        strike(alt, down: true, extended: alt == VK_RMENU)
                        Thread.sleep(forTimeInterval: 0.05)
                        let state = [VK_LCONTROL, VK_RCONTROL, VK_LMENU, VK_RMENU].map { GetAsyncKeyState($0) < 0 ? "1" : "0" }.joined()
                        strike(key, down: true)
                        strike(key, down: false)
                        Thread.sleep(forTimeInterval: 0.05)
                        strike(alt, down: false, extended: alt == VK_RMENU)
                        if realControl { strike(VK_LCONTROL, down: false) }
                        Thread.sleep(forTimeInterval: 0.25)
                        settings.settle()
                        let heard = settings.heard(), stuck = [key, VK_LCONTROL, VK_LMENU, VK_RMENU].filter { GetAsyncKeyState($0) < 0 }
                        said.append("\(name), \(words) (\(isTaken)), \(realControl ? "left Ctrl+left Alt" : "right Alt")+\(keyName): front \(GetForegroundWindow() == window), held \(state), wrote \(Array(settings.text(field).utf16).map { String($0, radix: 16) }), called \(heard.filter { $0 == "hotkey" }.count) stuck \(stuck)")
                    }
                }
            }
        }
    }
}
