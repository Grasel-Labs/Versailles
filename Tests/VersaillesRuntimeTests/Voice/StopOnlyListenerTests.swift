import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

/// A recognizer session whose transcripts the test sends.
final class ScriptedStopSession: SpeechToTextSession, @unchecked Sendable {
    let transcripts: AsyncThrowingStream<Transcript, Error>
    private let continuation: AsyncThrowingStream<Transcript, Error>.Continuation
    private let lock = NSLock()
    private var cancelled = false
    private var written = "", writtenTimes: [UInt64]?, unwritten: String?, asked = 0
    private var lastEmpty: UInt64?
    let forgetsWordlessAudio: Duration?

    init(forgetsWordlessAudio: Duration? = nil) {
        self.forgetsWordlessAudio = forgetsWordlessAudio
        (transcripts, continuation) = AsyncThrowingStream.makeStream(of: Transcript.self)
    }

    var wasCancelled: Bool { lock.withLock { cancelled } }

    func say(_ text: String, isFinal: Bool = false, wordTimes: [UInt64]? = nil, wasRaised: Bool = false) {
        let now = Date()
        var transcript = Transcript(id: UUID(), text: text, isFinal: isFinal, locale: "pt-BR", confidence: 0.9,
                                    startedAt: now, updatedAt: now, providerID: "on-device")
        (transcript.wordTimes, transcript.wasRaised) = (wordTimes, wasRaised)
        lock.withLock { (written, writtenTimes) = isFinal ? ("", nil) : (text, wordTimes) }
        continuation.yield(transcript)
    }

    /// All that was said, of which only a part is written yet.
    func hears(_ text: String) { lock.withLock { unwritten = text } }

    /// How many times the final text was asked for.
    var finalsAsked: Int { lock.withLock { asked } }

    /// The recognizer fails by itself.
    func die() { continuation.finish(throwing: VersaillesError.providerUnavailable("recognizer")) }

    /// The host time of the last chunk with no audio in it that it was given.
    var emptyChunkTaken: UInt64? { lock.withLock { lastEmpty } }

    func append(_ chunk: AudioChunk) async throws {
        if chunk.data.isEmpty { lock.withLock { lastEmpty = chunk.hostTimeNanos } }
    }
    func finishInput() async throws {
        let (text, times) = lock.withLock { () -> (String, [UInt64]?) in
            asked += 1
            defer { unwritten = nil }
            return unwritten.map { ($0, nil) } ?? (written, writtenTimes)
        }
        if !text.isEmpty { say(text, isFinal: true, wordTimes: times) }
    }
    func cancel() async {
        lock.withLock { cancelled = true }
        continuation.finish()
    }
}

actor ScriptedOnDeviceRecognizer: OnDeviceSpeechRecognizing {
    nonisolated let id = ProviderID(rawValue: "on-device")
    nonisolated let kind = ProviderKind.speechToText
    nonisolated let displayName = "On device"
    nonisolated let capabilities: Set<Capability> = [.speechToText, .streamingSpeechToText]
    private(set) var sessions: [ScriptedStopSession] = []
    private let sessionsBeforeFailing: Int
    private let slowAfterFirst: LoopLatch?
    private let forgetsWordlessAudio: Duration?

    init(fails: Bool = false, sessionsBeforeFailing: Int = .max, slowAfterFirst: LoopLatch? = nil, forgetsWordlessAudio: Duration? = nil) {
        self.forgetsWordlessAudio = forgetsWordlessAudio
        self.sessionsBeforeFailing = fails ? 0 : sessionsBeforeFailing
        self.slowAfterFirst = slowAfterFirst
    }

    func supportedLocales() async -> [String] { ["pt-BR", "en-US"] }

    func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
        if sessions.count >= sessionsBeforeFailing { throw VersaillesError.invalidInput("no recognizer") }
        if !sessions.isEmpty { await slowAfterFirst?.enterAndWait() }
        let session = ScriptedStopSession(forgetsWordlessAudio: forgetsWordlessAudio)
        sessions.append(session)
        return session
    }
}

extension FakeAudioInput {
    /// A microphone that works: it gives audio and stays open until it is stopped.
    static func openMicrophone() -> FakeAudioInput {
        let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
        return FakeAudioInput(chunks: [AudioChunk(format: format, data: Data(count: 320), hostTimeNanos: 0)],
                              staysOpen: true)
    }

    /// Audio goes on, with nothing in it, until what `listener` heard is decided and the final text it asked `session`
    /// for is read. Words said before that would take the late text for their own: time would then move before they were
    /// read, and the listener would wait for a moment that never comes.
    func goOn(until listener: StopOnlyListener, reading session: ScriptedStopSession?) async {
        let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
        let asked = session?.finalsAsked ?? 0, weighed = await listener.weighedForTesting
        #expect(await SignalWait.poll(every: .milliseconds(1)) {
            guard await listener.isWaitingForTesting else { return true }
            self.deliver(AudioChunk(format: format, data: Data(count: 320), hostTimeNanos: 0))
            return false
        })
        guard let session, session.finalsAsked > asked else { return }
        #expect(await SignalWait.poll { await listener.weighedForTesting > weighed })
    }
}

/// Until `condition` holds, by the clock: on a busy machine a count of turns can pass before the listener runs once.
private func eventually(_ condition: @Sendable () async -> Bool) async -> Bool {
    await SignalWait.poll(every: .milliseconds(1), condition)
}

/// Says each text once the listener weighed the one before it: its time goes on only after that, on any machine.
private func say(_ texts: [String], _ session: ScriptedStopSession, to listener: StopOnlyListener) async {
    for text in texts {
        let before = await listener.weighedForTesting
        session.say(text)
        #expect(await eventually { await listener.weighedForTesting > before }, "\(text)")
    }
}

@Suite("StopOnlyListener: the microphone that hears only stop phrases")
struct StopOnlyListenerTests {
    @Test("a late close leaves the next microphone's stop commands connected")
    func lateCloseKeepsNewCommands() async throws {
        let stopping = AsyncStream<Void>.makeStream()
        let resume = LoopLatch()
        let audio = ScriptedAudioInput {
            stopping.continuation.yield()
            await resume.enterAndWait()
        }
        let recognizer = ScriptedOnDeviceRecognizer()
        let listener = StopOnlyListener(audioInput: audio, recognizer: recognizer, clock: ManualTimeSource().source)
        let old = await listener.open(locale: "pt-BR")
        let closing = Task { await listener.close() }
        _ = await stopping.stream.first { _ in true }
        var next = await listener.open(locale: "pt-BR").makeAsyncIterator()
        await resume.open()
        await closing.value
        try #require(await recognizer.sessions.last).say("pare", isFinal: true)
        #expect(await next.next() == .stop)
        await listener.close()
        #expect(await old.first { _ in true } == nil)
        #expect(await !listener.isListening)
    }

    @Test("only a stop phrase comes out; other speech is dropped")
    func onlyStopPhrasesComeOut() async throws {
        let audio = FakeAudioInput.openMicrophone()
        let recognizer = ScriptedOnDeviceRecognizer()
        let listener = StopOnlyListener(audioInput: audio, recognizer: recognizer, clock: ManualTimeSource().source)
        let stops = await listener.open(locale: "pt-BR")
        #expect(await listener.isListening)
        let session = try #require(await recognizer.sessions.first)

        let heard = HeardCount()
        let reader = Task { for await _ in stops { heard.add() } }
        session.say("continua rolando")
        session.say("abre o terminal")
        session.say("ok pode parar")
        #expect(await eventually { heard.value == 1 })

        await listener.close()
        await reader.value
        #expect(heard.value == 1)
    }

    @Test("the recognizer's growing words give one direction, then the stop said after it (15h27)")
    func directionOnceThenStop() async throws {
        let audio = FakeAudioInput.openMicrophone()
        let recognizer = ScriptedOnDeviceRecognizer()
        // "role para" waits 0.7 s for its next word: on a time nobody moves, a slow machine does not make it a stop.
        let listener = StopOnlyListener(audioInput: audio, recognizer: recognizer, clock: ManualTimeSource().source)
        let commands = await listener.open(locale: "pt-BR")
        let session = try #require(await recognizer.sessions.first)

        let heard = HeardCommands()
        let reader = Task { for await command in commands { heard.add(command) } }
        session.say("agora role para")
        session.say("agora role para cima")
        session.say("Agora role para cima.")
        #expect(await eventually { heard.values == [.direction(up: true)] })
        session.say("Agora role para cima. Pari.")
        #expect(await eventually { heard.values == [.direction(up: true), .stop] })

        await listener.close()
        await reader.value
        #expect(heard.values == [.direction(up: true), .stop])
    }

    @Test("while a request runs, an answer comes out only with the name, once the words settle, and once each time it is said")
    func answersByName() async throws {
        let audio = FakeAudioInput.openMicrophone()
        let recognizer = ScriptedOnDeviceRecognizer()
        let time = ManualTimeSource()
        let listener = StopOnlyListener(audioInput: audio, recognizer: recognizer, names: { WakePhraseDetector(phrases: ["Versailles"]) },
                                        clock: time.source)
        let commands = await listener.open(locale: "pt-BR", during: .request)
        let session = try #require(await recognizer.sessions.first)
        let heard = HeardCommands()
        let reader = Task { for await command in commands { heard.add(command) } }
        await say(["sim", "Versailles, abre as Notas", "Versailles, pode", "Versailles, pode mandar"], session, to: listener)
        #expect(heard.values.isEmpty, "the words may still go on")
        time.advance(by: StopOnlyListener.unfinishedStopDelay)
        #expect(await eventually { !heard.values.isEmpty })
        #expect(heard.answers == ["pode mandar"])
        await say(["Versailles, pode mandar", "Versailles, pode mandar, e agora", "Versailles, pode mandar, e agora. Versailles, não"],
                  session, to: listener)
        time.advance(by: StopOnlyListener.unfinishedStopDelay)
        #expect(await eventually { heard.values.count > 1 })
        #expect(heard.answers == ["pode mandar", "não"])
        #expect(heard.values.count == 2)
        await listener.close()
        await reader.value
    }

    @Test("an answer tells when its name was first heard, however late the rest of it comes")
    func whenTheAnswerBegan() async throws {
        let recognizer = ScriptedOnDeviceRecognizer()
        let time = ManualTimeSource()
        let listener = StopOnlyListener(audioInput: FakeAudioInput.openMicrophone(), recognizer: recognizer,
                                        names: { WakePhraseDetector(phrases: ["Versailles"]) }, clock: time.source)
        let commands = await listener.open(locale: "pt-BR", during: .request)
        let session = try #require(await recognizer.sessions.first)
        let heard = HeardCommands()
        let reader = Task { for await command in commands { heard.add(command) } }
        #expect(await eventually { await listener.gaveAudioForTesting })
        let named = time.source.now()
        session.say("Versailles, pode")
        // It waits for the word after "pode": the name was read.
        await time.waitForSleepers()
        time.advance(by: .milliseconds(500))
        let weighed = await listener.weighedForTesting
        session.say("Versailles, pode mandar", wordTimes: [1, 2, 3, 4])
        #expect(await eventually { await listener.weighedForTesting > weighed })
        #expect(await eventually { time.advance(by: .milliseconds(100)); return !heard.values.isEmpty })
        #expect(heard.answers == ["pode mandar"])
        guard case let .answer(answer)? = heard.values.first else { return }
        #expect(answer.isByName && answer.wordTimes == [1, 2, 3, 4], "with them the microphone can say who answered")
        #expect(answer.began == named - StopOnlyListener.recognitionDelay)
        await listener.close()
        await reader.value
    }

    @Test("an answer tells whether it was only understood read louder", arguments: [true, false])
    func readLouder(wasRaised: Bool) async throws {
        let recognizer = ScriptedOnDeviceRecognizer()
        let listener = StopOnlyListener(audioInput: FakeAudioInput.openMicrophone(), recognizer: recognizer,
                                        names: { WakePhraseDetector(phrases: ["Versailles"]) }, clock: ManualTimeSource().source)
        let commands = await listener.open(locale: "pt-BR", during: .request)
        let session = try #require(await recognizer.sessions.first)
        let heard = HeardCommands()
        let reader = Task { for await command in commands { heard.add(command) } }
        session.say("Versailles, pode mandar", isFinal: true, wasRaised: wasRaised)
        #expect(await eventually { !heard.values.isEmpty })
        guard case let .answer(answer)? = heard.values.first else { Issue.record("\(heard.values)"); return }
        #expect(answer.wasRaised == wasRaised)
        await listener.close()
        await reader.value
    }

    @Test("the name in the middle of a sentence answers nothing; after a silence it does", arguments: [
        (Duration.milliseconds(300), false), (.milliseconds(1_200), true),
    ])
    func theNameAfterASilence(silence: Duration, answers: Bool) async throws {
        let recognizer = ScriptedOnDeviceRecognizer()
        let time = ManualTimeSource()
        let listener = StopOnlyListener(audioInput: FakeAudioInput.openMicrophone(), recognizer: recognizer,
                                        names: { WakePhraseDetector(phrases: ["Versailles"]) }, clock: time.source)
        let commands = await listener.open(locale: "pt-BR", during: .request)
        let session = try #require(await recognizer.sessions.first)
        let heard = HeardCommands()
        let reader = Task { for await command in commands { heard.add(command) } }
        await say(["eu falei", "eu falei que o"], session, to: listener)
        time.advance(by: silence)
        await say(["Eu falei que o Versa", "Eu falei que o Versailles", "Eu falei que o Versailles pode"], session, to: listener)
        time.advance(by: .seconds(2))
        if answers { #expect(await eventually { !heard.values.isEmpty }) } else { try await Task.sleep(for: .milliseconds(100)) }
        #expect(heard.answers == (answers ? ["pode"] : []))
        #expect(heard.values.count == heard.answers.count)
        await listener.close()
        await reader.value
    }

    @Test("close stops the microphone, cancels recognition and finishes the stream")
    func closeClosesEverything() async throws {
        let audio = FakeAudioInput.openMicrophone()
        let recognizer = ScriptedOnDeviceRecognizer()
        let listener = StopOnlyListener(audioInput: audio, recognizer: recognizer)
        let stops = await listener.open(locale: "en-US")
        await listener.close()
        #expect(await !listener.isListening)
        #expect(audio.stopCount() == 1)
        #expect(try #require(await recognizer.sessions.first).wasCancelled)
        for await _ in stops { Issue.record("nothing after close") }
        // Idempotent.
        await listener.close()
        #expect(audio.stopCount() == 1)
    }

    @Test("without the person's permission the microphone never opens and nothing is asked")
    func neverOpensWithoutPermission() async {
        let audio = FakeAudioInput.openMicrophone()
        let recognizer = ScriptedOnDeviceRecognizer()
        let listener = StopOnlyListener(audioInput: audio, recognizer: recognizer, mayOpenMicrophone: { false })
        let stops = await listener.open(locale: "pt-BR")
        for await _ in stops { Issue.record("no stop without a microphone") }
        #expect(audio.recordedConfigurations().isEmpty)
        #expect(await recognizer.sessions.isEmpty)
        #expect(await !listener.isListening)
    }

    @Test("a recognizer that cannot start leaves the microphone closed")
    func failedRecognizerLeavesItClosed() async {
        let audio = FakeAudioInput.openMicrophone()
        let listener = StopOnlyListener(audioInput: audio, recognizer: ScriptedOnDeviceRecognizer(fails: true))
        let stops = await listener.open(locale: "pt-BR")
        for await _ in stops { Issue.record("no stop without a recognizer") }
        #expect(audio.recordedConfigurations().isEmpty)
        #expect(await !listener.isListening)
    }

    // MARK: - "para" with the next word still to come

    /// A listener on manual time, open, with what it hears collected.
    private func opened(
        _ recognizer: ScriptedOnDeviceRecognizer, audio: any AudioInput = FakeAudioInput.openMicrophone(), time: ManualTimeSource
    ) async -> (listener: StopOnlyListener, heard: HeardCommands, reader: Task<Void, Never>) {
        let listener = StopOnlyListener(audioInput: audio, recognizer: recognizer, clock: time.source)
        let commands = await listener.open(locale: "pt-BR")
        let heard = HeardCommands()
        let reader = Task {
            for await command in commands { heard.add(command) }
            heard.end()
        }
        // The first audio arrived: the wait for it is over, and nothing else sleeps yet.
        if audio is FakeAudioInput { #expect(await eventually { await listener.gaveAudioForTesting }) }
        return (listener, heard, reader)
    }

    @Test("the stop after an echo in the same text begins at the last stop word")
    func lastStopWordTime() async throws {
        let time = ManualTimeSource()
        let recognizer = ScriptedOnDeviceRecognizer()
        let listener = StopOnlyListener(audioInput: FakeAudioInput.openMicrophone(), recognizer: recognizer, clock: time.source)
        let commands = await listener.openHeard(locale: "pt-BR", during: .request)
        let session = try #require(await recognizer.sessions.first)
        #expect(await SignalWait.poll(limit: .seconds(20), every: .milliseconds(1)) { await listener.gaveAudioForTesting })
        let since = await listener.weighedForTesting
        session.say("clicar no botão stop")
        #expect(await SignalWait.poll(limit: .seconds(20), every: .milliseconds(1)) { await listener.weighedForTesting > since })
        var iterator = commands.makeAsyncIterator()
        let echo = try #require(await iterator.next())
        #expect(echo.command == .stop)
        let before = time.source.now()
        time.advance(by: .seconds(5))
        let weighed = await listener.weighedForTesting
        session.say("clicar no botão stop stop", isFinal: true)
        #expect(await SignalWait.poll(limit: .seconds(20), every: .milliseconds(1)) { await listener.weighedForTesting > weighed })
        let person = try #require(await iterator.next())
        #expect(person.command == .stop)
        #expect(person.began.map { $0 >= before + .seconds(3) } == true, "the last stop word, not the first")
        await listener.close()
    }

    @Test("the recognizer dies with a half-said 'para': the stop is told and listening opens again")
    func failedWithPendingStopReopens() async throws {
        let bench = try await AudioBench()
        await bench.hear(AudioBench.sound(true, 400, from: 20))
        #expect(await bench.say("para"))
        bench.session.die()
        #expect(await SignalWait.poll(limit: .seconds(20), every: .milliseconds(1)) { bench.heard.values == [.stop] })
        #expect(await SignalWait.poll(limit: .seconds(20), every: .milliseconds(1)) { await bench.recognizer.sessions.count == 2 })
        #expect(await SignalWait.poll(limit: .seconds(20), every: .milliseconds(1)) { await bench.listener.isListening })
        await bench.close()
    }

    @Test("'continua para' with no word after it stops 0.7 s later, however often it is rewritten")
    func unfinishedParaBecomesAStop() async throws {
        let time = ManualTimeSource()
        let recognizer = ScriptedOnDeviceRecognizer()
        let (listener, heard, reader) = await opened(recognizer, time: time)
        let session = try #require(await recognizer.sessions.first)
        // Time goes on only once each was weighed. A sleeper is no sign of it: the wait for the first audio may still be one.
        await say(["continua para"], session, to: listener)
        time.advance(by: .milliseconds(600))
        await say(["Continua para"], session, to: listener)
        #expect(heard.values.isEmpty)
        time.advance(by: .milliseconds(100))
        #expect(await eventually { heard.values == [.stop] })
        await listener.close()
        await reader.value
    }

    /// A request listener on manual time whose microphone the test talks into, twenty milliseconds at a time.
    private final class AudioBench: @unchecked Sendable {
        static let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
        let time: ManualTimeSource, heard: HeardCommands, listener: StopOnlyListener, audio: FakeAudioInput
        let session: ScriptedStopSession, recognizer: ScriptedOnDeviceRecognizer
        private let reader: Task<Void, Never>

        init() async throws {
            let recognizer = ScriptedOnDeviceRecognizer()
            let time = ManualTimeSource(), heard = HeardCommands()
            let audio = FakeAudioInput(chunks: [Self.sound(false, 20, from: 0)[0]], staysOpen: true)
            let listener = StopOnlyListener(audioInput: audio, recognizer: recognizer, clock: time.source)
            let commands = await listener.open(locale: "pt-BR", during: .request)
            let session = try #require(await recognizer.sessions.first)
            let reader = Task {
                for await command in commands { heard.add(command) }
                heard.end()
            }
            (self.time, self.heard, self.listener, self.audio, self.session, self.recognizer, self.reader) = (time, heard, listener, audio, session, recognizer, reader)
            #expect(await eventually { await listener.gaveAudioForTesting })
        }

        /// Gives the audio and returns once the listener is done with all of it.
        func hear(_ chunks: [AudioChunk]) async {
            for chunk in chunks { audio.deliver(chunk) }
            guard let last = chunks.last else { return }
            let end = AudioChunk(format: last.format, data: Data(), hostTimeNanos: last.hostTimeNanos + 1)
            audio.deliver(end)
            #expect(await eventually { session.emptyChunkTaken == end.hostTimeNanos })
        }

        /// Says `text` as a partial text of the recognizer, and waits for it to be weighed.
        @discardableResult
        func say(_ text: String, waiting: Bool = true) async -> Bool {
            let before = await listener.weighedForTesting
            session.say(text)
            guard await eventually({ await listener.weighedForTesting > before }) else { return false }
            if waiting { return await eventually { await listener.isWaitingForTesting } }
            return true
        }

        func close() async {
            await listener.close()
            await reader.value
        }

        /// Audio of `milliseconds`, in 20 ms chunks, ending at `start + offset + 20` ms after the host clock's one second.
        static func sound(_ loud: Bool, _ milliseconds: Int, from start: Int) -> [AudioChunk] {
            stride(from: 0, to: milliseconds, by: 20).map { offset in
                let samples = (0..<320).map { Int16(loud ? ($0 % 40 < 20 ? 8_000 : -8_000) : 0) }
                return AudioChunk(format: format, data: samples.withUnsafeBytes { Data($0) },
                                  hostTimeNanos: UInt64(1_000 + start + offset + 20) * 1_000_000)
            }
        }
    }

    @Test("a partial 'para' alone stops after 300 ms of silence, without a final word or the 700 ms delay", arguments: [240, 320])
    func unfinishedParaStopsOnShortSilence(pause: Int) async throws {
        let bench = try await AudioBench()
        await bench.hear(AudioBench.sound(true, 400, from: 20))
        #expect(await bench.say("para"))
        await bench.hear(AudioBench.sound(false, pause, from: 420))
        if pause < 300 {
            // Still waiting: the manual clock did not move, so not even the 700 ms deadline passed.
            #expect(bench.heard.values.isEmpty)
            await bench.hear(AudioBench.sound(false, 300 - pause, from: 420 + pause))
        }
        #expect(await SignalWait.poll(limit: .seconds(20), every: .milliseconds(1)) { bench.heard.values == [.stop] })
        #expect(bench.time.elapsed == .zero, "no real time was waited")
        #expect(bench.session.finalsAsked == 0, "the recognizer never closed the text")
        await bench.close()
    }

    @Test("'para' with continuous voice that turns into 'para o Safari' does not stop")
    func unfinishedParaWithMoreWordsDoesNotStop() async throws {
        let bench = try await AudioBench()
        await bench.hear(AudioBench.sound(true, 400, from: 20))
        #expect(await bench.say("para"))
        // A pause of 240 ms, less than the short silence, and the voice goes on.
        await bench.hear(AudioBench.sound(false, 240, from: 420))
        await bench.hear(AudioBench.sound(true, 300, from: 660))
        #expect(await bench.say("para o Safari", waiting: false))
        bench.time.advance(by: StopOnlyListener.unfinishedStopDelay)
        for _ in 0..<200 { await Task.yield() }
        #expect(bench.heard.values.isEmpty)
        await bench.close()
        #expect(bench.heard.values.isEmpty)
    }

    @Test("'para' with constant noise waits the full 700 ms")
    func unfinishedParaWithConstantNoiseWaits() async throws {
        let bench = try await AudioBench()
        await bench.hear(AudioBench.sound(true, 400, from: 20))
        #expect(await bench.say("para"))
        await bench.hear(AudioBench.sound(true, 1_000, from: 420))
        bench.time.advance(by: .milliseconds(699))
        for _ in 0..<200 { await Task.yield() }
        #expect(bench.heard.values.isEmpty)
        bench.time.advance(by: .milliseconds(1))
        #expect(await SignalWait.poll(limit: .seconds(20), every: .milliseconds(1)) { bench.heard.values == [.stop] })
        await bench.close()
        #expect(bench.heard.values == [.stop])
    }

    @Test("a long voice with a 300 ms silence before a late partial 'para' does not stop, and 'para cima' still wins")
    func latePartialParaAfterLongVoiceDoesNotStop() async throws {
        let bench = try await AudioBench()
        await bench.hear(AudioBench.sound(true, 700, from: 20))
        await bench.hear(AudioBench.sound(false, 300, from: 720))
        #expect(await bench.say("para", waiting: false))
        #expect(await bench.listener.isWaitingForTesting, "a long voice with 300 ms of silence is not the word alone")
        #expect(bench.heard.values.isEmpty)
        bench.time.advance(by: .milliseconds(400))
        #expect(await bench.say("para cima", waiting: false))
        for _ in 0..<200 { await Task.yield() }
        bench.time.advance(by: StopOnlyListener.unfinishedStopDelay)
        for _ in 0..<200 { await Task.yield() }
        #expect(bench.heard.values.isEmpty, "'para cima' cancels the stop as it did before")
        await bench.close()
    }

    @Test("a long voice with a 300 ms silence before a late partial 'para' does not stop, and 'para o Safari' still wins")
    func latePartialParaBeforeSafariDoesNotStop() async throws {
        let bench = try await AudioBench()
        await bench.hear(AudioBench.sound(true, 700, from: 20))
        await bench.hear(AudioBench.sound(false, 300, from: 720))
        #expect(await bench.say("para", waiting: false))
        #expect(await bench.listener.isWaitingForTesting, "a long voice with 300 ms of silence is not the word alone")
        #expect(bench.heard.values.isEmpty)
        bench.time.advance(by: .milliseconds(400))
        #expect(await bench.say("para o Safari", waiting: false))
        for _ in 0..<200 { await Task.yield() }
        bench.time.advance(by: StopOnlyListener.unfinishedStopDelay)
        for _ in 0..<200 { await Task.yield() }
        #expect(bench.heard.values.isEmpty, "'para o Safari' cancels the stop as it did before")
        await bench.close()
    }

    @Test("a partial 'para' arriving after 300 ms of silence behind a short voice stops at once")
    func latePartialParaAfterShortVoiceStopsAtOnce() async throws {
        let bench = try await AudioBench()
        await bench.hear(AudioBench.sound(true, 400, from: 20))
        await bench.hear(AudioBench.sound(false, 300, from: 420))
        #expect(await bench.say("para", waiting: false))
        #expect(await SignalWait.poll(limit: .seconds(20), every: .milliseconds(1)) { bench.heard.values == [.stop] })
        #expect(bench.time.elapsed == .zero, "no real time was waited")
        #expect(bench.session.finalsAsked == 0, "the recognizer never closed the text")
        await bench.close()
    }

    @Test("a long voice from before, like music, still waits the full 700 ms after 'para' and 300 ms of silence")
    func unfinishedParaAfterLongVoiceWaits() async throws {
        let bench = try await AudioBench()
        await bench.hear(AudioBench.sound(true, 700, from: 20))
        #expect(await bench.say("para"))
        await bench.hear(AudioBench.sound(false, 300, from: 720))
        #expect(bench.heard.values.isEmpty, "a long voice is not the word alone")
        bench.time.advance(by: .milliseconds(699))
        for _ in 0..<200 { await Task.yield() }
        #expect(bench.heard.values.isEmpty)
        bench.time.advance(by: .milliseconds(1))
        #expect(await SignalWait.poll(limit: .seconds(20), every: .milliseconds(1)) { bench.heard.values == [.stop] })
        await bench.close()
        #expect(bench.heard.values == [.stop])
    }

    @Test("'role para' and then 'cima' in time is only a direction")
    func unfinishedParaBecomesADirection() async throws {
        let time = ManualTimeSource()
        let recognizer = ScriptedOnDeviceRecognizer()
        let (listener, heard, reader) = await opened(recognizer, time: time)
        let session = try #require(await recognizer.sessions.first)
        await say(["role para"], session, to: listener)
        session.say("role para cima")
        #expect(await eventually { heard.values == [.direction(up: true)] })
        time.advance(by: .seconds(5))
        for _ in 0..<200 { await Task.yield() }
        #expect(heard.values == [.direction(up: true)])
        await listener.close()
        await reader.value
    }

    // MARK: - Listening that fails

    @Test("the recognizer fails once: listening opens again, on the same stream, and hears 'pare'")
    func reopensOnce() async throws {
        let time = ManualTimeSource()
        let audio = FakeAudioInput.openMicrophone()
        let recognizer = ScriptedOnDeviceRecognizer()
        let (listener, heard, reader) = await opened(recognizer, audio: audio, time: time)
        try #require(await recognizer.sessions.first).die()
        #expect(await eventually { await recognizer.sessions.count == 2 })
        #expect(await eventually { await listener.isListening })
        // The limit for opening again no longer runs.
        #expect(await eventually { await listener.gaveAudioForTesting })
        try #require(await recognizer.sessions.last).say("para de descer")
        #expect(await eventually { heard.values == [.stop] })
        #expect(!heard.ended)
        await listener.close()
        await reader.value
        #expect(audio.recordedConfigurations().count == 2)
        #expect(audio.stopCount() == 2)
    }

    @Test("it fails again: the stream finishes and the microphone is closed")
    func secondFailureEndsListening() async throws {
        let audio = FakeAudioInput.openMicrophone()
        let recognizer = ScriptedOnDeviceRecognizer()
        let (listener, heard, _) = await opened(recognizer, audio: audio, time: ManualTimeSource())
        try #require(await recognizer.sessions.first).die()
        #expect(await eventually { await recognizer.sessions.count == 2 })
        #expect(await eventually { await listener.isListening })
        try #require(await recognizer.sessions.last).die()
        #expect(await eventually { heard.ended })
        #expect(heard.values.isEmpty)
        #expect(await !listener.isListening)
        #expect(await eventually { audio.stopCount() == 2 })
        #expect(await recognizer.sessions.count == 2)
    }

    @Test("the recognizer cannot be made again: the stream finishes at once")
    func failedReopeningEndsListening() async throws {
        let recognizer = ScriptedOnDeviceRecognizer(sessionsBeforeFailing: 1)
        let (listener, heard, _) = await opened(recognizer, time: ManualTimeSource())
        try #require(await recognizer.sessions.first).die()
        #expect(await eventually { heard.ended })
        #expect(await !listener.isListening)
    }

    @Test("opening again that takes longer than 1 s is given up, and what opens late is closed")
    func slowReopeningIsGivenUp() async throws {
        let time = ManualTimeSource()
        let audio = FakeAudioInput.openMicrophone()
        let latch = LoopLatch()
        let recognizer = ScriptedOnDeviceRecognizer(slowAfterFirst: latch)
        let (listener, heard, _) = await opened(recognizer, audio: audio, time: time)
        try #require(await recognizer.sessions.first).die()
        #expect(await latch.waitUntilEntered())
        await time.waitForSleepers()
        time.advance(by: .milliseconds(900))
        for _ in 0..<200 { await Task.yield() }
        #expect(!heard.ended)
        time.advance(by: .milliseconds(100))
        #expect(await eventually { heard.ended })
        await latch.open()
        #expect(await eventually { await recognizer.sessions.last?.wasCancelled == true })
        #expect(await !listener.isListening)
        // The microphone was not opened for the session that came late.
        #expect(audio.recordedConfigurations().count == 1)
    }

    @Test("the microphone fails, or somebody else closes it, with or without any audio before: that is a failure too",
          arguments: [true, false], [true, false])
    func lostMicrophoneIsNoticed(_ throwing: Bool, _ withAudio: Bool) async throws {
        let audio = ScriptedAudioInput()
        let recognizer = ScriptedOnDeviceRecognizer()
        let (listener, _, reader) = await opened(recognizer, audio: audio, time: ManualTimeSource())
        audio.end(throwing: throwing, afterAudio: withAudio)
        #expect(await eventually { await recognizer.sessions.count == 2 })
        #expect(await eventually { await listener.isListening })
        await listener.close()
        await reader.value
    }

    @Test("an open microphone that gives no audio for 2 s is lost: the stream finishes and the microphone closes")
    func silentMicrophoneIsLost() async throws {
        let time = ManualTimeSource()
        let audio = ScriptedAudioInput()
        let recognizer = ScriptedOnDeviceRecognizer()
        let (listener, heard, _) = await opened(recognizer, audio: audio, time: time)
        await time.waitForSleepers()
        time.advance(by: .milliseconds(1_900))
        for _ in 0..<200 { await Task.yield() }
        #expect(!heard.ended)
        #expect(await listener.isListening)
        time.advance(by: .milliseconds(100))
        #expect(await eventually { heard.ended })
        #expect(await !listener.isListening)
        #expect(await eventually { audio.stopCount == 1 })
        #expect(await recognizer.sessions.count == 1)
    }

    @Test("a headset that gives its first audio just before 2 s is not lost")
    func slowMicrophoneIsKept() async throws {
        let time = ManualTimeSource()
        let audio = ScriptedAudioInput()
        let (listener, heard, reader) = await opened(ScriptedOnDeviceRecognizer(), audio: audio, time: time)
        await time.waitForSleepers()
        time.advance(by: .milliseconds(1_900))
        audio.deliver()
        #expect(await eventually { await listener.gaveAudioForTesting })
        time.advance(by: .seconds(10))
        for _ in 0..<200 { await Task.yield() }
        #expect(!heard.ended)
        #expect(await listener.isListening)
        await listener.close()
        await reader.value
    }
}

/// A microphone that the test ends.
private final class ScriptedAudioInput: AudioInput, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: AsyncThrowingStream<AudioChunk, Error>.Continuation?
    var level: AsyncStream<Float> { AsyncStream { $0.finish() } }

    func start(_ config: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> {
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: AudioChunk.self)
        lock.withLock { self.continuation = continuation }
        return stream
    }

    private let onStop: @Sendable () async -> Void

    init(onStop: @escaping @Sendable () async -> Void = {}) {
        self.onStop = onStop
    }

    private var stops = 0
    var stopCount: Int { lock.withLock { stops } }

    func stop() async {
        let continuation = lock.withLock {
            stops += 1
            return self.continuation
        }
        continuation?.finish()
        await onStop()
    }

    func deliver() {
        let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
        _ = lock.withLock { continuation }?
            .yield(AudioChunk(format: format, data: Data(count: 320), hostTimeNanos: 0))
    }

    func end(throwing: Bool, afterAudio: Bool) {
        if afterAudio { deliver() }
        lock.withLock { continuation }?
            .finish(throwing: throwing ? VersaillesError.providerUnavailable("gone") : nil)
    }
}

private final class HeardCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func add() { lock.withLock { count += 1 } }
}

final class HeardCommands: @unchecked Sendable {
    private let lock = NSLock()
    private var commands: [ContinuousVoiceCommand] = []
    private var finished = false
    /// The stream finished.
    var ended: Bool { lock.withLock { finished } }
    func end() { lock.withLock { finished = true } }
    var values: [ContinuousVoiceCommand] { lock.withLock { commands } }
    /// The words of the answers among them.
    var answers: [String] {
        values.compactMap { if case let .answer(answer) = $0 { answer.words } else { nil } }
    }
    func add(_ command: ContinuousVoiceCommand) { lock.withLock { commands.append(command) } }
}
