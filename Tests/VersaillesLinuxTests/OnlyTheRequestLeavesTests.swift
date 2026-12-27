import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesLinux

private let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
private let voice = AudioChunk(format: format, data: Data(repeating: 0x20, count: 3_200), hostTimeNanos: 0)

/// The recognizer of Settings as it is, with nobody at the other end.
private struct Internet {
    let transport = MockHTTPTransport()
    let recognizer: OpenAISpeechToTextProvider
    /// How many recordings were sent.
    var sent: Int { transport.recordedRequests().count }

    init() throws {
        let address = try #require(URL(string: "https://voz.example.com"))
        transport.addResponse(HTTPResponse(statusCode: 200, body: Data(#"{"text":"de longe"}"#.utf8)), for: address.appendingPathComponent("v1/audio/transcriptions"))
        recognizer = OpenAISpeechToTextProvider(configuration: OpenAISpeechConfiguration(baseURL: address), transport: transport)
    }
}

/// Who hears on this computer.
enum HeardHere: CaseIterable, Sendable {
    case works, fails, missing

    fileprivate func provider(_ internet: Internet) -> OnlyTheRequestLeaves {
        let local: WindowsParakeetProvider? = switch self {
        case .works: WindowsParakeetProvider(hear: { _ in ParakeetReading(text: "daqui") }, reserve: internet.recognizer)
        case .fails: WindowsParakeetProvider(hear: { _ in throw VersaillesError.providerUnavailable("broken") }, reserve: internet.recognizer)
        case .missing: nil
        }
        return OnlyTheRequestLeaves(asked: local ?? internet.recognizer, waiting: local?.onlyHere)
    }
}

@Suite("Only a request leaves this computer to be understood")
struct OnlyTheRequestLeavesTests {
    private func say(to session: any SpeechToTextSession) async throws {
        try await session.append(voice)
        try await session.finishInput()
    }

    @Test("a microphone nobody asked for sends nothing, also when the recognizer here fails", arguments: HeardHere.allCases)
    func waitingSendsNothing(here: HeardHere) async throws {
        let internet = try Internet(), provider = here.provider(internet)
        if here == .missing {
            await #expect(throws: VersaillesError.self) { try await provider.makeSession(locale: "pt-BR", format: format) }
        } else {
            let session = try await provider.makeSession(locale: "pt-BR", format: format)
            if here == .works { try await say(to: session) } else { await #expect(throws: (any Error).self) { try await say(to: session) } }
            await session.cancel()
        }
        #expect(internet.sent == 0)
    }

    @Test("the request may use the reserve, and what the same microphone hears after it may not", arguments: HeardHere.allCases)
    func afterTheRequestNothingIsSent(here: HeardHere) async throws {
        let internet = try Internet(), provider = here.provider(internet), sends = here == .works ? 0 : 1
        let session = try await OnlyTheRequestLeaves.$isAsked.withValue(true) { try await provider.makeSession(locale: "pt-BR", format: format) }
        var words = session.transcripts.makeAsyncIterator()
        try await say(to: session)
        #expect(try await words.next()?.text == (here == .works ? "daqui" : "de longe"))
        #expect(internet.sent == sends)
        if here == .works {
            try await say(to: session)
            #expect(try await words.next()?.text == "daqui")
        } else {
            await #expect(throws: (any Error).self) { try await say(to: session) }
        }
        #expect(internet.sent == sends, "talk after it stays here")
        await session.cancel()
    }

    /// Each sentence of the recording: 0.7 s of a voice between silences.
    private static func room(sentences: Int) -> FakeAudioInput {
        FakeAudioInput(chunks: (0..<27 * sentences).map { tenth in
            AudioChunk(format: format, data: (3..<10).contains(tenth % 27) ? voice.data : Data(count: 3_200), hostTimeNanos: UInt64(tenth + 1) * 100_000_000)
        }, staysOpen: true)
    }

    @Test("with nobody here to hear it, the talk after a request closes the microphone, and the request goes on", .timeLimit(.minutes(1)))
    func theRoomIsNotSent() async throws {
        let internet = try Internet(), microphone = Self.room(sentences: 3)
        let voice = CalledVoiceIO(VoicePipeline(dependencies: .init(audioInput: microphone, speechToText: HeardHere.missing.provider(internet),
                                                                    textToSpeech: nil, audioOutput: nil)))
        let failing = Task { [errors = voice.errors] in for await error in errors { Issue.record("\(error)") } }
        defer { failing.cancel() }
        var events = voice.events.makeAsyncIterator()
        try await voice.press { try await voice.startListening(locale: "pt-BR", format: format) }
        while let event = await events.next() {
            if case let .transcript(heard) = event, heard.isFinal { #expect(heard.text == "de longe" && heard.origin == .shortcut); break }
        }
        while voice.isOpen { try await Task.sleep(for: .milliseconds(5)) }
        #expect(!voice.isConversing)
        #expect(internet.sent == 1, "the request, and nothing after it")
        await voice.stopListening()
    }

    @Test("with nobody to hear what comes after a request, the request goes on; of a microphone that opened by itself, it is said", arguments: [true, false])
    func whoIsToldThatNobodyHears(pressed: Bool) async throws {
        let microphone = Microphone(), voice = CalledVoiceIO(microphone), other = VersaillesError.providerUnavailable("no microphone")
        if pressed {
            try await voice.press { try await voice.startListening(locale: "pt-BR", format: format) }
        } else {
            voice.goOn()
            try await voice.startListening(locale: "pt-BR", format: format)
        }
        // The words of the request may still be on their way to the session.
        microphone.fail(OnlyTheRequestLeaves.nobodyHears)
        microphone.fail(other)
        microphone.fail(nil)
        var told: [VersaillesError] = []
        for await error in voice.errors { told.append(error) }
        #expect(told == (pressed ? [other] : [OnlyTheRequestLeaves.nobodyHears, other]))
        #expect(!voice.isOpen && !voice.isConversing)
    }

    @Test("a model that cannot read hears nobody", .timeLimit(.minutes(1)))
    func theBrokenModelSaysSo() async throws {
        let session = try await HeardHere.fails.provider(Internet()).makeSession(locale: "pt-BR", format: format)
        await #expect(throws: OnlyTheRequestLeaves.nobodyHears) { try await say(to: session) }
        await session.cancel()
    }

    @Test("a request starts at the press, and not with what the microphone of the name heard before it", .timeLimit(.minutes(1)), arguments: [true, false])
    func theRequestStartsAtThePress(byTheBar: Bool) async throws {
        let bench = try Bench()
        defer { bench.end() }
        let assembly = WindowsSessionAssembly(overlay: FakeOverlay(), secrets: bench.secrets, transport: MockHTTPTransport(), configurationStore: bench.store)
        assembly.voiceModels = bench.voice
        let tail = assembly.tail, now = WindowsAudioInput.hostTimeNanos(), tenth: UInt64 = 100_000_000
        func heard(at moment: UInt64) -> AudioChunk { AudioChunk(format: format, data: voice.data, hostTimeNanos: moment) }
        tail.keep(true)
        tail.opening(.wake)
        for index in 0..<20 { _ = tail.take(heard(at: now - UInt64(19 - index) * tenth), level: 0.1, from: .wake, keeps: true) }
        // With nobody to hear, it says so for some seconds: not waited for.
        let asking = Task { if byTheBar { await assembly.listenForTheBar() } else { await assembly.toggleListening() } }
        asking.cancel()
        await asking.value
        tail.opening(.request)
        let given = tail.take(heard(at: now + tenth), level: 0.1, from: .request, keeps: false)
        #expect((1...3).contains(given.count), "0.15 s before the press at most, of the 2 s there were")
        await assembly.stop()
    }

    @Test("only the person's own press asks: going on, the microphone of a question and the name do not")
    func whoAsks() async throws {
        let microphone = Microphone(), voice = CalledVoiceIO(microphone)
        try await voice.press { try await voice.startListening(locale: "pt-BR", format: format) }
        voice.goOn()
        try await voice.startListening(locale: "pt-BR", format: format)
        try await voice.startListening(locale: "pt-BR", format: format)
        try await voice.press(by: .wakePhrase) { try await voice.startListening(locale: "pt-BR", format: format) }
        #expect(microphone.asked.withLock { $0 } == [true, false, false, false], "nor does the name, which a video can say")
    }

    @Test("a press asks for its own microphone, and for none that opens beside it or later")
    func aPressIsForItsOwnMicrophone() async throws {
        let microphone = Microphone(), voice = CalledVoiceIO(microphone)
        await voice.press {}
        voice.converse()
        try await voice.startListening(locale: "pt-BR", format: format)
        try await voice.press {
            // The one of the name was on its way.
            try await Task.detached { try await voice.startListening(locale: "pt-BR", format: format) }.value
            try await voice.startListening(locale: "pt-BR", format: format)
            // For the question of what was asked with the press.
            try await voice.startListening(locale: "pt-BR", format: format)
        }
        #expect(microphone.asked.withLock { $0 } == [false, false, true, false])
    }

    @Test("a call by the name does not take a request made with the key back to what was said before it")
    func theKeyGoesFirst() {
        let session = LinuxVoiceSession(), now = WindowsAudioInput.hostTimeNanos(), tenth: UInt64 = 100_000_000
        let tail = MicrophoneTail(now: { now }, soundPlaying: { false })
        tail.keep(true)
        tail.opening(.wake)
        for index in 0..<20 { _ = tail.take(AudioChunk(format: format, data: voice.data, hostTimeNanos: now - UInt64(19 - index) * tenth), level: 0.1, from: .wake, keeps: true) }
        // Somebody said the name, and pressed the key before that was understood. Its microphone is open by the time it is.
        let before = session.presses
        session.pressBegins(tail)
        #expect(!session.nameGoesFirst(since: before) { Issue.record("it went back") })
        session.pressIsOver()
        #expect(!session.nameGoesFirst(since: before) { Issue.record("it went back") })
        tail.opening(.request)
        #expect(tail.take(AudioChunk(format: format, data: voice.data, hostTimeNanos: now + tenth), level: 0.1, from: .request, keeps: false).count <= 3)
        var began = false
        #expect(session.nameGoesFirst(since: session.presses) { began = true } && began)
    }

    @Test("the microphone opens by itself only with a model of this computer to hear it", arguments: [true, false])
    func whoOpensByItself(isHere: Bool) throws {
        let bench = try Bench()
        defer { bench.end() }
        if isHere { try bench.voice.pretendToHave(.parakeet) }
        let assembly = WindowsSessionAssembly(overlay: FakeOverlay(), secrets: bench.secrets, transport: MockHTTPTransport(), configurationStore: bench.store)
        assembly.voiceModels = bench.voice
        #expect(assembly.sessionConfiguration().reopenListeningOnAsk == isHere, "for the answer to a question")
        #expect((assembly.openWindow(WakeSettings(isEnabled: false, followUpEnabled: true)) != nil) == isHere, "after a request")
        #expect(assembly.openWindow(WakeSettings(isEnabled: false, followUpEnabled: false)) == nil)
    }
}

/// Tells who opened it.
private final class Microphone: WindowsRequestVoice, Sendable {
    let asked = OSAllocatedUnfairLock<[Bool]>(initialState: [])
    let events = AsyncStream<VoiceEvent> { $0.finish() }
    private let failures = AsyncStream<VersaillesError>.makeStream()
    var errors: AsyncStream<VersaillesError> { failures.stream }
    /// Nil: there will be no other.
    func fail(_ error: VersaillesError?) { if let error { failures.continuation.yield(error) } else { failures.continuation.finish() } }
    func setManualEndpointing(_ manual: Bool) async {}
    func finishUtterance() async {}
    func startListening(locale: String, format: AudioFormat) async throws { asked.withLock { $0.append(OnlyTheRequestLeaves.isAsked) } }
    func stopListening() async {}
    func speak(_ text: String, voice: String?, locale: String) async throws {}
    func stopSpeaking() async {}
}
