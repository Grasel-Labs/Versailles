import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesLinux

/// A voice model that loads when the test lets it, and then writes a word for each 0.4 s of voice it is given.
private final class SlowModel: @unchecked Sendable {
    /// Of the voice of the tests, and of nothing else: the reader is given a sentence of its own before what was said.
    static let voice: Int16 = 12_000, word = 6_400
    let gate = Gate()
    private let words: [String], lock = NSLock()
    private var state = (fails: false, loads: 0, unloads: 0)
    init(_ words: String) { self.words = words.split(separator: " ").map(String.init) }
    var loads: Int { lock.withLock { state.loads } }
    var unloads: Int { lock.withLock { state.unloads } }
    func fails(_ fails: Bool) { lock.withLock { state.fails = fails } }

    var hooks: WindowsParakeet.Hooks {
        .init(load: { [self] _ in
            gate.waits()
            return lock.withLock {
                state.loads += 1
                return state.fails ? nil : UnsafeMutableRawPointer(bitPattern: 1)
            }
        }, unload: { [self] in if $0 != nil { lock.withLock { state.unloads += 1 } } }, read: { [words] model, samples in
            guard model != nil else { return nil }
            let said = samples.indices.filter { samples[$0] == Float(Self.voice) / 32_768 }
            let count = min(words.count, (said.count + Self.word / 2) / Self.word)
            guard count > 0, let last = said.last else { return ParakeetReading(text: "") }
            return ParakeetReading(text: words[..<count].joined(separator: " "),
                                   wordMarks: (0..<count).map { said[min(said.count - 1, $0 * Self.word)] } + [last])
        }, idle: .milliseconds(200))
    }
}

/// The microphone of the name.
private final class RoomSound: AudioInput, @unchecked Sendable {
    let level = AsyncStream<Float> { $0.finish() }, latency = Duration.zero
    private let lock = NSLock()
    private var state: (listener: AsyncThrowingStream<AudioChunk, Error>.Continuation?, opens: Int) = (nil, 0)
    var isOpen: Bool { lock.withLock { state.listener != nil } }
    var opens: Int { lock.withLock { state.opens } }

    func start(_: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> {
        let (sound, listener) = AsyncThrowingStream<AudioChunk, Error>.makeStream()
        lock.withLock { state = (listener, state.opens + 1) }
        return sound
    }
    func stop() async {
        lock.withLock {
            defer { state.listener = nil }
            return state.listener
        }?.finish()
    }
    /// 10 ms each, the first one from `began` on.
    func hear(_ pieces: [Int16], from began: UInt64) {
        let listener = lock.withLock { state.listener }
        for (index, value) in pieces.enumerated() {
            let sound = [Int16](repeating: value, count: 160).withUnsafeBufferPointer { Data(buffer: $0) }
            listener?.yield(AudioChunk(format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16), data: sound,
                                       hostTimeNanos: began + UInt64(index + 1) * 10_000_000))
        }
    }
}

/// The app's own session and its own voice model, which is not in the memory yet when the person speaks.
@Suite("What is said while the voice model loads", .timeLimit(.minutes(1))) struct SpeechWhileLoadingTests {
    private struct App {
        let bench: Bench, model: SlowModel, assembly: WindowsSessionAssembly, host = LinuxUIHost(shell: GnomeShell())
        let microphone = SpokenMicrophone(), room = RoomSound(), overlay = FakeOverlay(), hands = CountingHands()

        init(hears words: String) async throws {
            (bench, model) = (try Bench(), SlowModel(words))
            try bench.voice.pretendToHave(.parakeet)
            assembly = WindowsSessionAssembly(uiHost: host, overlay: overlay, secrets: bench.secrets, transport: MockHTTPTransport(),
                                              configurationStore: bench.store, microphone: WindowsAudioInput(device: microphone.device))
            assembly.voiceModels = bench.voice
            assembly.test = .init(observer: EditorInFront(), executor: hands, parakeet: model.hooks)
            await assembly.setSilentMode(true)
            await assembly.start()
            await assembly.hasOnly([InstalledApp(displayName: "Calculadora", bundleID: "org.example.Calculator", path: "/usr/bin/true")])
        }

        /// `told`: that it does not hear. `sleep`: before it tries again.
        func names(told: @escaping @Sendable () -> Bool = { true }, sleep: @escaping @Sendable (Duration) async throws -> Void = { _ in }) -> NameListening {
            var app = assembly.callsByName(showingOn: host)
            app.settings = { WakeSettings(isEnabled: true, phrases: ["Versailles"]) }
            app.locale = { "pt-BR" }
            app.soundPlaying = { false }
            app.microphone = { [room, tail = assembly.tail, model = app.model] in NameMicrophone(room, tail: tail, mayOpen: { true }, model: model) }
            (app.tellNotListening, app.sleep) = (told, sleep)
            return NameListening(app: app, tail: assembly.tail)
        }

        func acts() async throws { try await eventually("something is done") { await !hands.actions.isEmpty } }
        func end() async {
            await assembly.stop()
            host.stop()
            bench.end()
        }
    }

    /// `before` and `after` in pieces of 10 ms, with `words` in between.
    private static func said(_ words: Int, before: Int, after: Int) -> [Int16] {
        [Int16](repeating: 10, count: before) + [Int16](repeating: SlowModel.voice, count: words * 40) + [Int16](repeating: 10, count: after)
    }

    enum Out: CaseIterable { case neverLoaded, leftTheMemory }

    @Test("a request with the shortcut is done once the model is there", arguments: Out.allCases) func theShortcut(_ out: Out) async throws {
        let app = try await App(hears: "abre a calculadora")
        if out == .leftTheMemory {
            app.assembly.parakeetInUse()?.prepare()
            try await eventually("it left the memory") { app.model.unloads == 1 }
        }
        app.model.gate.shut()
        let press = WindowsAudioInput.hostTimeNanos() - 5_000_000_000
        app.assembly.heard(.shortcut(.pressed, at: press))
        try await eventually("it listens") { await app.assembly.currentSession()?.state == .listening && app.microphone.isOpen }
        app.microphone.hear(Self.said(3, before: 20, after: 40), from: press)
        app.assembly.heard(.shortcut(.released, at: press + 2_000_000_000))
        try await eventually("it loads") { app.model.gate.isReached }
        try await Task.sleep(for: .milliseconds(700))
        #expect(await app.hands.actions.isEmpty)
        app.model.gate.open()
        try await app.acts()
        #expect(await app.hands.actions == [.openApplication(name: "Calculadora")])
        await app.end()
    }

    /// Eight seconds went by, with the call at the start of them: the listening for the name gives up in less than one.
    @Test func aCallByTheNameIsDoneOnceTheModelIsThere() async throws {
        let app = try await App(hears: "Versailles abre a calculadora"), names = app.names()
        app.model.gate.shut()
        await names.personReturned()
        try await eventually("it loads, and the microphone is open") { app.model.gate.isReached && app.room.isOpen }
        let began = WindowsAudioInput.hostTimeNanos() - 8_000_000_000
        app.room.hear(Self.said(4, before: 60, after: 560), from: began)
        try await Task.sleep(for: .milliseconds(300))
        #expect(await app.hands.actions.isEmpty)
        app.model.gate.open()
        try await eventually("it is ready") { app.assembly.modelOfTheVoice == .ready }
        app.room.hear([10], from: began + 7_800_000_000)
        try await app.acts()
        #expect(await app.hands.actions == [.openApplication(name: "Calculadora")])
        await names.stop()
        await app.end()
    }

    @Test func whoSpokeToAModelThatDoesNotLoadIsTold() async throws {
        let app = try await App(hears: "abre a calculadora")
        app.model.fails(true)
        let press = WindowsAudioInput.hostTimeNanos() - 5_000_000_000
        app.assembly.heard(.shortcut(.pressed, at: press))
        try await eventually("it listens") { app.microphone.isOpen }
        app.microphone.hear(Self.said(3, before: 20, after: 40), from: press)
        app.assembly.heard(.shortcut(.released, at: press + 2_000_000_000))
        let why = VoiceProblem.preparationFailed.message(on: .linux)
        try await eventually("the pill says why") { app.overlay.recordedStates().contains { $0.state == .error && $0.detail == why } }
        #expect(await app.hands.actions.isEmpty)
        await app.end()
    }

    /// Told once, however many times it tries, and again only after it worked. The microphone does not stay open for nobody.
    @Test func whoMayCallAModelThatDoesNotLoadIsToldOnce() async throws {
        let app = try await App(hears: ""), told = OSAllocatedUnfairLock(initialState: 0), again = Gate()
        app.model.fails(true)
        again.shut()
        let names = app.names(told: { told.withLock { $0 += 1; return true } }) { if $0 >= .seconds(5) { await again.isPassed() } }
        await names.personReturned()
        try await eventually("it cannot load") { app.assembly.modelOfTheVoice == .failed && app.room.isOpen }
        app.room.hear([10], from: WindowsAudioInput.hostTimeNanos())
        try await eventually("the person is told") { told.withLock { $0 } == 1 }
        #expect(!app.room.isOpen)
        again.open()
        try await eventually("it tries again") {
            app.room.hear([10], from: WindowsAudioInput.hostTimeNanos())
            return app.model.loads >= 3
        }
        #expect(told.withLock { $0 } == 1)
        await names.stop()
        await app.end()
    }
}
