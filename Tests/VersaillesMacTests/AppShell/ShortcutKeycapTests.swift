import AppKit
import SwiftUI
import Testing
import VersaillesCore
@testable import VersaillesMac

@MainActor struct ShortcutKeycapTests {
    @Test(.graphical) func clickingThePictureKeepsTheResponderAndLeavesTheOtherKeyUp() throws {
        var time = 0.0
        let preview = ShortcutKeyPreview(now: { time })
        preview.show(["Fn", "Control"])
        let host = NSHostingView(rootView: ShortcutKeyRow(keys: ["Fn", "Control"], reduced: true, preview: preview))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 144), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        // Off the screen, but ordered in: SwiftUI puts the click areas in place only then.
        window.setFrameOrigin(NSPoint(x: -4_000, y: -4_000))
        window.orderFrontRegardless()
        defer { window.orderOut(nil); window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        let responder = window.firstResponder
        func send(_ type: NSEvent.EventType, x: CGFloat) throws {
            window.sendEvent(try #require(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: 72),
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 1)))
        }
        try send(.leftMouseDown, x: 99)
        #expect(preview.down == ["Fn"])
        time = 1
        try send(.leftMouseDragged, x: 201)
        #expect(preview.down.isEmpty)
        try send(.leftMouseUp, x: 201)
        try send(.leftMouseDown, x: 201)
        #expect(preview.down == ["⌃"])
        time = 2
        try send(.leftMouseUp, x: 201)
        #expect(preview.down.isEmpty)
        #expect(window.firstResponder === responder)
    }

    /// `NSApplication` keeps the release of a key from the window while Command is down.
    @Test(.graphical) func aLetterReleasedWithCommandDownComesBackUp() throws {
        var time = 0.0
        let preview = ShortcutKeyPreview(now: { time })
        preview.show(["Command", "K"])
        func key(_ type: NSEvent.EventType, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: 0, context: nil, characters: "k", charactersIgnoringModifiers: "k",
                isARepeat: false, keyCode: 0x28))
        }
        preview.receive(try key(.keyDown, .command))
        #expect(preview.down == ["K"])
        time = 1
        NSApplication.shared.sendEvent(try key(.keyUp, .command))
        #expect(preview.down.isEmpty)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERSAILLES_KEYCAP_FRAMES"] != nil))
    func pressAndRelease() throws {
        let folder = try #require(ProcessInfo.processInfo.environment["VERSAILLES_KEYCAP_FRAMES"])
        let times = [0, 12, 35, 90, 130, 180, 270, 390]
        let strips: [(name: String, keys: [String], moving: Set<String>)] = [
            ("", ["Fn", "⌃"], ["Fn"]), ("juntas-", ["Fn", "⌃"], ["Fn", "⌃"]),
            ("espaco-", [ShortcutRules.space], [ShortcutRules.space]),
        ]
        for (name, keys, moving) in strips {
            for scheme in [ColorScheme.light, .dark] {
                let dark = scheme == .dark
                let strip = HStack(spacing: 0) {
                    ForEach(times, id: \.self) { ms in
                        let t = Double(ms) / 1000
                        let duration = ShortcutKeyPresses.pressDuration
                        let amount = t <= duration ? ShortcutKeyFace.press.value(at: t / duration)
                            : 1 - ShortcutKeyFace.release.value(target: 1.0, time: t - duration)
                        VStack(spacing: 8) {
                            HStack(spacing: 14) {
                                ForEach(keys, id: \.self) { key in
                                    ShortcutKeyFace(legend: key, compact: false, reduced: false,
                                                    progress: moving.contains(key) ? amount : 0)
                                }
                            }.frame(width: 240, height: 130)
                            Text("\(ms) ms").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.vertical, 14)
                .background(Color(dobra: dark ? 0x262c3a : 0xf2f4f8))
                .environment(\.colorScheme, scheme)
                let host = NSHostingView(rootView: strip)
                let size = host.fittingSize
                let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless,
                                      backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentView = host
                defer { window.contentView = nil }
                let image = try SetupContrastTests.draw(host, size: size, scale: 1)
                let data = try #require(image.representation(using: .png, properties: [:]))
                try data.write(to: URL(filePath: folder).appending(path: name + (dark ? "escuro.png" : "claro.png")))
            }
        }
    }
}
