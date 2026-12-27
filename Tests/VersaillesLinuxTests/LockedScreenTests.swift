import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesLinux

/// Hands that stay in the first step until they are let go.
private actor SlowHands: StepExecutor {
    private(set) var actions: [Action] = []
    private let (began, begin) = AsyncStream<Void>.makeStream(), (ended, end) = AsyncStream<Void>.makeStream()
    func executeStep(_ step: ActionStep, approvedTarget: ScreenElement?) async -> ActionExecutionResult {
        actions.append(step.action)
        begin.yield()
        for await _ in ended { break }
        return ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
    }
    func resetInterruptState() async {}
    nonisolated func stopMonitoring() {}
    nonisolated func isWorking() async { for await _ in began { break } }
    nonisolated func letGo() { end.finish() }
}

private struct SilentVoice: WindowsRequestVoice {
    var opening: @Sendable () async -> Void = {}, closing: @Sendable () -> Void = {}
    var events = AsyncStream<VoiceEvent> { $0.finish() }
    func setManualEndpointing(_ manual: Bool) async {}
    func finishUtterance() async {}
    func startListening(locale: String, format: AudioFormat) async throws { await opening() }
    func stopListening() async { closing() }
    func speak(_ text: String, voice: String?, locale: String) async throws {}
    func stopSpeaking() async {}
}

/// Hears the text it is given.
private struct Echo: SpeechToTextProvider {
    final class Session: SpeechToTextSession {
        private let pair = AsyncThrowingStream<Transcript, Error>.makeStream()
        var transcripts: AsyncThrowingStream<Transcript, Error> { pair.stream }
        func append(_ chunk: AudioChunk) async throws {
            pair.continuation.yield(Transcript(id: UUID(), text: String(decoding: chunk.data, as: UTF8.self), isFinal: true, locale: "pt-BR",
                                               startedAt: Date(), updatedAt: Date(), providerID: "test"))
        }
        func finishInput() async throws {}
        func cancel() async { pair.continuation.finish() }
    }
    let id = ProviderID(rawValue: "test"), kind = ProviderKind.speechToText, displayName = "test", capabilities: Set<Capability> = [.speechToText]
    func supportedLocales() async -> [String] { ["pt-BR"] }
    func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession { Session() }
}

@Suite struct LockedScreenTests {
    private static let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)

    /// Whoever asked for it: whoever locks found nothing open to close.
    @Test func aMicrophoneThatWasOpeningAsTheScreenLockedCloses() async {
        let presence = OSAllocatedUnfairLock<Int?>(initialState: 0), calls = OSAllocatedUnfairLock<[String]>(initialState: [])
        let voice = CalledVoiceIO(SilentVoice(opening: {
            calls.withLock { $0.append("open") }
            presence.withLock { $0 = nil }
        }, closing: { calls.withLock { $0.append("close") } }), recognizer: HeardSinceTheLock(base: Echo(), presence: { presence.withLock { $0 } }))
        await #expect(throws: CancellationError.self) { try await voice.press { try await voice.startListening(locale: "pt-BR", format: Self.format) } }
        #expect(!voice.isOpen && !voice.isConversing)
        await #expect(throws: CancellationError.self) { try await voice.startListening(locale: "pt-BR", format: Self.format) }
        #expect(calls.withLock { $0 } == ["open", "close"])
    }

    /// It took so long to open that the screen locked, somebody came back, and asked for something else.
    @Test(.timeLimit(.minutes(1))) func aMicrophoneThatOpensTooLateClosesNothingOfTheNextRequest() async throws {
        let presence = OSAllocatedUnfairLock<Int?>(initialState: 0), calls = OSAllocatedUnfairLock<[String]>(initialState: [])
        let (asked, ask) = AsyncStream<Void>.makeStream(), (opened, open) = AsyncStream<Void>.makeStream()
        let voice = CalledVoiceIO(SilentVoice(opening: {
            let isFirst = calls.withLock { $0.append("open"); return $0.count == 1 }
            guard isFirst else { return }
            ask.finish()
            for await _ in opened {}
        }, closing: { calls.withLock { $0.append("close") } }), recognizer: HeardSinceTheLock(base: Echo(), presence: { presence.withLock { $0 } }))
        let late = Task { try await voice.startListening(locale: "pt-BR", format: Self.format) }
        for await _ in asked {}
        presence.withLock { $0 = nil }
        await voice.stopListening()
        presence.withLock { $0 = 1 }
        try await voice.startListening(locale: "pt-BR", format: Self.format)
        open.finish()
        await #expect(throws: CancellationError.self) { try await late.value }
        #expect(voice.isOpen)
        #expect(calls.withLock { $0 } == ["open", "close", "open"])
    }

    /// The recognizer took its time, and the screen locked meanwhile.
    @Test func aMicrophoneAskedForBehindTheLockDoesNotOpen() async throws {
        struct Counted: AudioInput {
            let opens: @Sendable () -> Void
            var level: AsyncStream<Float> { AsyncStream { $0.finish() } }
            func start(_ config: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> {
                opens()
                return AsyncThrowingStream { $0.finish() }
            }
            func stop() async {}
        }
        let session = LinuxVoiceSession(), opens = OSAllocatedUnfairLock(initialState: 0)
        let microphone = MicrophoneWhileHere(base: Counted { opens.withLock { $0 += 1 } }, isAway: { session.isAway })
        _ = session.leave()
        await #expect(throws: CancellationError.self) { _ = try await microphone.start(AudioInputConfiguration(voiceProcessing: false)) }
        #expect(opens.withLock { $0 } == 0)
        session.comeBack()
        _ = try await microphone.start(AudioInputConfiguration(voiceProcessing: false))
        #expect(opens.withLock { $0 } == 1)
    }

    /// The words were read, and waited for their turn while the screen locked, somebody came back and asked for something else.
    @Test(.timeLimit(.minutes(1))) func wordsHeardBeforeTheLockAreNotDoneAfterIt() async throws {
        let presence = OSAllocatedUnfairLock<Int?>(initialState: 0), (events, input) = AsyncStream<VoiceEvent>.makeStream()
        let recognizer = HeardSinceTheLock(base: Echo(), presence: { presence.withLock { $0 } })
        // The last thing said is judged for as long as it takes to lock the screen.
        let voice = CalledVoiceIO(SilentVoice(events: events), isRequest: { words, _ in
            if words.contains("relógio") { presence.withLock { $0 = 2 } }
            return true
        }, recognizer: recognizer)
        func open() async throws -> any SpeechToTextSession {
            try await voice.press { try await voice.startListening(locale: "pt-BR", format: Self.format) }
            return try await recognizer.makeSession(locale: "pt-BR", format: Self.format)
        }
        func say(_ text: String, to session: any SpeechToTextSession) async throws {
            try await session.append(AudioChunk(format: Self.format, data: Data(text.utf8), hostTimeNanos: 1))
            for try await heard in session.transcripts { input.yield(.transcript(heard)); break }
        }
        let before = try await open()
        try await say("abre o bloco de notas", to: before)
        presence.withLock { $0 = 1 }
        let after = try await open()
        try await say("abre a calculadora", to: after)
        try await say("abre o relógio", to: after)
        input.finish()
        var passed: [Transcript] = []
        for await case let .transcript(heard) in voice.events { passed.append(heard) }
        #expect(passed.map(\.text) == ["abre a calculadora"])
        #expect(passed.first?.origin == .shortcut, "what was dropped did not take the place of the request")
    }

    @Test(.timeLimit(.minutes(1))) func aRequestUnderWayEndsAndDoesNotGoOnWhenThePersonIsBack() async throws {
        let bench = try Bench(), hands = SlowHands()
        defer { bench.end() }
        let assembly = WindowsSessionAssembly(overlay: FakeOverlay(), secrets: bench.secrets, transport: MockHTTPTransport(), configurationStore: bench.store)
        assembly.voiceModels = bench.voice
        assembly.test = .init(observer: EditorInFront(), executor: hands)
        await assembly.setSilentMode(true)
        await assembly.start()
        await assembly.hasOnly(["Calculadora", "Relógio"].map { InstalledApp(displayName: $0, bundleID: "org.example.\($0)", path: "/usr/bin/true") })
        let events = await assembly.eventBus.subscribe()
        let request = Task { await assembly.submitText("abra a calculadora e abra o relógio") }
        await hands.isWorking()
        let locked = Task { await assembly.personLeft() }
        for await event in events {
            if case let .interrupted(source) = event { #expect(source == .safety); break }
            if case .stateChanged(.idle) = event { Issue.record("it ended by itself"); break }
        }
        hands.letGo()
        await locked.value
        await assembly.personReturned()
        await request.value
        #expect(await hands.actions.count == 1, "the second program is not opened")
        await assembly.stop()
    }

    @Test(.timeLimit(.minutes(1))) func noRequestBeginsUntilThePersonIsBack() async throws {
        let bench = try Bench(), hands = SlowHands()
        defer { bench.end() }
        let assembly = WindowsSessionAssembly(overlay: FakeOverlay(), secrets: bench.secrets, transport: MockHTTPTransport(), configurationStore: bench.store)
        assembly.voiceModels = bench.voice
        assembly.test = .init(observer: EditorInFront(), executor: hands)
        await assembly.setSilentMode(true)
        await assembly.start()
        await assembly.hasOnly([InstalledApp(displayName: "Calculadora", bundleID: "org.example.Calculadora", path: "/usr/bin/true")])
        hands.letGo()
        await assembly.personLeft()
        await assembly.submitText("abra a calculadora")
        #expect(await hands.actions.isEmpty)
        let voice = try #require(assembly.voiceState.called)
        await #expect(throws: CancellationError.self) { try await voice.startListening(locale: "pt-BR", format: Self.format) }
        await assembly.personReturned()
        // Said with the name before the lock, and understood only now.
        let call = WakeActivation(source: .wakePhrase, phrase: "Versailles", request: "abra a calculadora")
        #expect(await !assembly.called(call, locks: assembly.voiceSession.locks - 1))
        await LinuxVoiceSession.$asked.withValue(assembly.voiceSession.locks - 1) { await assembly.submitText("abra a calculadora") }
        #expect(await hands.actions.isEmpty)
        #expect(await assembly.called(call, locks: assembly.voiceSession.locks))
        #expect(await hands.actions.count == 1)
        await assembly.stop()
    }

    @Test(.timeLimit(.minutes(1))) func theMicrophoneOfTheTestInSettingsClosesAndNothingOfItIsKept() async throws {
        let bench = try Bench(), microphone = FakeAudioInput(staysOpen: true)
        defer { bench.end() }
        let assembly = WindowsSessionAssembly(overlay: FakeOverlay(), secrets: bench.secrets, transport: MockHTTPTransport(), configurationStore: bench.store)
        assembly.voiceModels = bench.voice
        let (ends, end) = AsyncStream<Bool>.makeStream()
        #expect(await assembly.beginMicrophoneTest(with: microphone, onLevel: { _ in }, onEnded: { end.yield($0) }) == .started)
        // Told again of who is here, which changes nothing.
        await assembly.personReturned()
        microphone.deliver(AudioChunk(format: Self.format, data: Data(repeating: 0x20, count: 3_200), hostTimeNanos: 1))
        await assembly.personLeft()
        #expect(microphone.stopCount() > 0, "at once, and not when its minute is over")
        #expect(await ends.first { _ in true } == false, "the page is told")
        #expect(await assembly.beginMicrophoneTest(with: microphone, onLevel: { _ in }, onEnded: { _ in }) == .failed)
        #expect(microphone.recordedConfigurations().count == 1, "it does not open behind the lock")
    }

    /// With the request done and nothing to interrupt.
    @Test func theMicrophoneStillOpenAfterARequestCloses() async throws {
        let bench = try Bench(), voice = CalledVoiceIO(SilentVoice())
        defer { bench.end() }
        let assembly = WindowsSessionAssembly(overlay: FakeOverlay(), secrets: bench.secrets, transport: MockHTTPTransport(), configurationStore: bench.store)
        assembly.voiceState.called = voice
        try await voice.startListening(locale: "pt-BR", format: Self.format)
        #expect(voice.isOpen)
        await assembly.personLeft()
        #expect(!voice.isOpen)
    }

    /// In the moment between a request and the microphone that opens again after it.
    @Test(.timeLimit(.minutes(1))) func aConversationThatEndedDoesNotOpenTheMicrophoneAgain() async {
        let voice = CalledVoiceIO(SilentVoice()), (ended, end) = AsyncStream<Void>.makeStream()
        let conversation = OpenConversation(voice: voice, session: .init(listen: { Issue.record("it opened"); return false }, close: {}, rest: {}),
                                            window: { voice.endConversation(); end.finish(); return .seconds(60) }, volume: { _ in }, pause: .milliseconds(1))
        voice.converse()
        await conversation.handle(.stateChanged(.idle))
        for await _ in ended {}
        try? await Task.sleep(for: .milliseconds(100))
        await conversation.end()
    }
}
