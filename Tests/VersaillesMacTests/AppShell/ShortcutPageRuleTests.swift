import AppKit
import SwiftUI
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesMac

/// The keys drawn on the shortcut page: a held key lights, letting go puts it out, and recording lights them all.
@Suite(.serialized, .timeLimit(.minutes(5))) @MainActor
struct ShortcutPageRuleTests {
    // MARK: - The model the page draws from

    @Test func aHeldKeyLightsAndLettingGoPutsItOut() async throws {
        let preview = ShortcutKeyPreview()
        preview.show(["Option", "K"])
        preview.receive(try key(.flagsChanged, code: 0x3a, flags: .option))
        #expect(preview.down == ["⌥"])
        preview.receive(try key(.keyDown, code: 0x28, flags: .option))
        #expect(preview.down == ["⌥", "K"])
        preview.receive(try key(.keyUp, code: 0x28, flags: .option))
        preview.receive(try key(.flagsChanged, code: 0x3a))
        await pollWhile(every: .milliseconds(10)) { !preview.down.isEmpty }
        #expect(preview.down.isEmpty)
    }

    /// The model asks the time whenever a key changes and as it waits for a release, so whatever of a press is left running shows.
    @Test func afterAResetNothingOfThePressIsStillRunning() async throws {
        let clock = Clock()
        let preview = ShortcutKeyPreview(now: clock.now)
        let down = try key(.keyDown, code: 0x28, flags: .command), up = try key(.keyUp, code: 0x28, flags: .command)

        // A release is pending: the key was let go before the press was drawn.
        preview.show(["K"])
        preview.set("K", down: true)
        preview.set("K", down: false)
        #expect(preview.down == ["K"])
        // Once the wait has begun, the main thread stays busy for longer than it lasts, as on a loaded machine: the
        // reset then comes after the sleep has ended and before the release has run.
        let before = clock.asked
        await waitWhile { clock.asked == before }
        usleep(200_000)
        preview.reset()
        #expect(preview.down.isEmpty)
        var asked = clock.asked
        try await Task.sleep(for: .milliseconds(500))
        #expect(clock.asked == asked, "the pending release does nothing once reset")

        // A key is held: its release is followed, which Command keeps from the window.
        preview.receive(down)
        clock.time += 10
        asked = clock.asked
        NSApplication.shared.sendEvent(up)
        #expect(clock.asked > asked, "the release is followed while the key is down")
        #expect(preview.down.isEmpty)
        preview.receive(down)
        preview.reset()
        asked = clock.asked
        NSApplication.shared.sendEvent(up)
        #expect(clock.asked == asked, "and no longer after the reset")
    }

    @Test func aRepeatFromTheKeyboardIsNotAnotherPress() throws {
        let preview = ShortcutKeyPreview()
        preview.show(["K"])
        preview.receive(try key(.keyDown, code: 0x28, repeated: true))
        #expect(preview.down.isEmpty)
        preview.receive(try key(.keyDown, code: 0x28))
        #expect(preview.down == ["K"])
    }

    @Test func theKeysGoOutWhenThePageIsNoLongerSeen() {
        let scene = SetupPresentation()
        func hold() {
            (scene.visible, scene.key) = (true, true)
            scene.keycaps.show(["Fn"])
            scene.keycaps.set("Fn", down: true)
            #expect(scene.keycaps.down == ["Fn"])
        }
        hold()
        scene.visible = false
        #expect(scene.keycaps.down.isEmpty)
        hold()
        scene.key = false
        #expect(scene.keycaps.down.isEmpty)
        hold()
        scene.tab = .voice
        #expect(scene.keycaps.down.isEmpty)
    }

    /// Only on the shortcut page, in a window that is in front, showing its content and done animating.
    @Test func theWindowLightsAKeyOnlyWhenItsShortcutPageIsStill() throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let shell = ShellWindow(model: fixture.model, onboarding: false)
        defer { shell.window.close() }
        let scene = shell.scene
        func press(_ change: (SetupPresentation) -> Void) throws -> Set<String> {
            scene.tab = .shortcut
            (scene.key, scene.visible, scene.contentVisible, scene.geometry) = (true, true, true, nil)
            change(scene)
            scene.keycaps.show(["Fn"])
            shell.window.sendEvent(try key(.flagsChanged, code: 0x3f, flags: .function))
            return scene.keycaps.down
        }
        #expect(try press { _ in } == ["Fn"])
        #expect(try press { $0.tab = .voice }.isEmpty)
        #expect(try press { $0.key = false }.isEmpty)
        #expect(try press { $0.visible = false }.isEmpty)
        #expect(try press { $0.contentVisible = false }.isEmpty)
        let screen = try #require(NSScreen.screens.first)
        #expect(try press { $0.geometry = SetupGeometry(screen: screen, panel: shell.window.frame) }.isEmpty, "while it animates")
    }

    // MARK: - What is drawn

    @Test func recordingDrawsEveryKeyDown() throws {
        let keys = ["⌃", "⌥"]
        let resting = try pixels(ShortcutKeyRow(keys: keys, reduced: true))
        let held = try pixels(ShortcutKeyRow(keys: keys, pressed: true, reduced: true))
        let recording = try pixels(ShortcutKeyRow(keys: keys, live: true, reduced: true))
        #expect(resting != held)
        #expect(recording.count == held.count)
        // Measured on the Mac mini: two renders of the same row differed by 1/255 in at most 478 of 118560
        // channel samples while the renderer warms up; a resting key differs from a held one by up to 235/255
        // in 52321 samples. One level is raster rounding, not a different drawing.
        let deepestDifference = zip(recording, held).map { abs(Int($0) - Int($1)) }.max() ?? 0
        #expect(deepestDifference <= 1, "recording differs from a held key by \(deepestDifference)/255")
    }

    @Test func withReduceMotionAPressedKeyChangesColorWhereItIs() throws {
        func face(reduced: Bool, down: Bool) -> some View {
            ShortcutKeyFace(legend: "F17", compact: false, reduced: reduced, progress: down ? 1 : 0).padding(20)
        }
        #expect(try pixels(face(reduced: true, down: false)) != pixels(face(reduced: true, down: true)))
        #expect(try shape(face(reduced: true, down: false)) == shape(face(reduced: true, down: true)))
        #expect(try shape(face(reduced: false, down: false)) != shape(face(reduced: false, down: true)), "otherwise it travels")
    }

    /// Right after the key is let go an animated cap is still on its way, and one that is not animated has arrived. A busy machine can
    /// look too late to see the way, so it looks a few times.
    @Test(arguments: [true, false])
    func withReduceMotionAKeyIsNotAnimated(reduced: Bool) async throws {
        let preview = ShortcutKeyPreview()
        preview.show(["F17"])
        let host = NSHostingView(rootView: ShortcutKeyRow(keys: ["F17"], reduced: reduced, preview: preview)
            .frame(width: 300, height: 156))
        let window = offScreen(host, width: 300, height: 156)
        defer { window.orderOut(nil); window.contentView = nil }
        try await Task.sleep(for: .seconds(1))
        var seenOnItsWay = false
        for _ in 0..<5 where !seenOnItsWay {
            preview.set("F17", down: true)
            try await Task.sleep(for: .milliseconds(600))
            preview.set("F17", down: false)
            #expect(preview.down.isEmpty)
            try await Task.sleep(for: .milliseconds(60))
            let early = try drawn(host)
            try await Task.sleep(for: .milliseconds(600))
            seenOnItsWay = try early != drawn(host)
        }
        #expect(seenOnItsWay == !reduced)
    }

    // MARK: - The page draws from that model

    @Test func theShortcutPageLightsRecordsAndLetsGoThroughThatModel() async throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        try fixture.progress.save(OnboardingState(globalShortcut: "Ctrl+Opt+F17"))
        await fixture.model.load()
        let scene = SetupPresentation()
        (scene.tab, scene.visible, scene.key) = (.shortcut, true, true)
        let page = PageSwitch()
        let host = NSHostingView(rootView: Page(model: fixture.model, scene: scene, page: page).frame(width: 792))
        let window = offScreen(host, width: 792, height: 500)
        defer { window.orderOut(nil); window.contentView = nil }
        window.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(200))
        let keys = scene.keycaps

        // The last key of a registered shortcut is heard of from the shortcut itself, not from the window.
        fixture.shortcut.feedback.update(true)
        await pollWhile(every: .milliseconds(16)) { keys.down.isEmpty }
        #expect(keys.down == ["F17"])
        fixture.shortcut.feedback.update(false)
        await pollWhile(every: .milliseconds(16)) { !keys.down.isEmpty }
        #expect(keys.down.isEmpty)

        keys.set("F17", down: true)
        DistributedNotificationCenter.default().post(name: SessionPresence.screenLocked, object: nil)
        await pollWhile(every: .milliseconds(10)) { !keys.down.isEmpty }
        #expect(keys.down.isEmpty, "locking the screen lets go")

        // Recording, started as from the keyboard: nothing of the old shortcut goes down.
        let field = try #require(keyProxies(in: host).first)
        _ = window.makeFirstResponder(field)
        func press(_ characters: String, code: UInt16) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
        }
        window.sendEvent(try press("\r", code: 36))
        // A press of F17 that lights says that the recording has not reached the drawing yet.
        await pollWhile {
            keys.set("F17", down: true)
            return !keys.down.isEmpty
        }
        #expect(keys.down.isEmpty, "while recording")
        fixture.shortcut.feedback.update(true)
        try await Task.sleep(for: .milliseconds(100))
        #expect(keys.down.isEmpty, "while recording, from the shortcut itself")
        fixture.shortcut.feedback.update(false)
        // Through the application, where the recorder listens.
        NSApplication.shared.sendEvent(try press("\u{1b}", code: 53))
        await pollWhile {
            keys.set("F17", down: true)
            return keys.down.isEmpty
        }
        #expect(keys.down == ["F17"], "after Esc the old shortcut is back")

        page.shown = false
        await pollWhile(every: .milliseconds(10)) { !keys.down.isEmpty }
        #expect(keys.down.isEmpty, "leaving the page lets go")
    }
}

@MainActor
private final class Fixture {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let suite = "Versailles.ShortcutPageRuleTests." + UUID().uuidString
    let shortcut = GlobalShortcut(registersWithSystem: false) {}
    let progress: OnboardingStateStore
    let model: ShellModel

    init() throws {
        progress = OnboardingStateStore(fileURL: directory.appendingPathComponent("onboarding.json"))
        model = ShellModel(
            permissions: FakePermissionsProvider(statuses: [:]),
            hardware: FakeHardwareProfile(hardwareInfo: HardwareInfo(chip: "Test", architecture: "arm64",
                physicalMemoryBytes: 8 << 30, hasNeuralEngine: true, osName: "macOS",
                osVersion: OSVersion(major: 27, minor: 3, patch: 0))),
            secrets: InMemorySecretStore(), transport: MockHTTPTransport(),
            factories: PlatformProviderFactories(
                makeJev: { entry, _, _ in FakeDecisionProvider(id: entry.id) },
                makeAppleSpeech: { entry in FakeSpeechToText(id: entry.id) }),
            shortcut: shortcut,
            store: ConfigurationStore(fileURL: directory.appendingPathComponent("providers.json")),
            progress: progress,
            defaults: try #require(UserDefaults(suiteName: suite)),
            runDemo: { _ in .succeeded }, onMute: { _ in })
    }

    func clean() {
        shortcut.unregister()
        try? FileManager.default.removeItem(at: directory)
        UserDefaults.standard.removePersistentDomain(forName: suite)
    }
}

@MainActor @Observable
private final class PageSwitch {
    var shown = true
}

/// The page's editor, which can be left without the tab of the scene changing.
private struct Page: View {
    let model: ShellModel
    let scene: SetupPresentation
    let page: PageSwitch

    var body: some View {
        if page.shown { ShortcutEditor(model: model, scene: scene) } else { Text("another page") }
    }
}

/// The time the model is given, moved by hand, counting how often it is asked for.
@MainActor
private final class Clock {
    var time = 100.0
    private(set) var asked = 0

    func now() -> Double {
        asked += 1
        return time
    }
}

@MainActor
private func offScreen(_ host: NSView, width: CGFloat, height: CGFloat) -> NSWindow {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: .titled,
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.setFrameOrigin(NSPoint(x: -4_000, y: -4_000))
    window.orderFrontRegardless()
    host.layoutSubtreeIfNeeded()
    return window
}

private func keyProxies(in view: NSView) -> [NSView] {
    (String(describing: type(of: view)) == "KeyViewProxy" ? [view] : []) + view.subviews.flatMap(keyProxies)
}

/// Premultiplied RGBA of `view`, as it would be drawn.
@MainActor
private func pixels(_ view: some View) throws -> [UInt8] {
    let image = try #require(ImageRenderer(content: view).cgImage)
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
    try bytes.withUnsafeMutableBytes { buffer in
        let context = try #require(CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    return bytes
}

/// Where `view` draws anything solid, whatever its color.
@MainActor
private func shape(_ view: some View) throws -> [Bool] {
    let all = try pixels(view)
    return stride(from: 3, to: all.count, by: 4).map { all[$0] > 200 }
}

@MainActor
private func drawn(_ view: NSView) throws -> Data {
    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    return try #require(bitmap.tiffRepresentation)
}

@MainActor
private func key(_ type: NSEvent.EventType, code: UInt16, flags: NSEvent.ModifierFlags = [], repeated: Bool = false) throws -> NSEvent {
    // A change of modifiers carries no characters, and AppKit refuses to be asked for them.
    let characters = type == .flagsChanged ? "" : "k"
    return try #require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0,
        windowNumber: 0, context: nil, characters: characters, charactersIgnoringModifiers: characters,
        isARepeat: repeated, keyCode: code))
}
