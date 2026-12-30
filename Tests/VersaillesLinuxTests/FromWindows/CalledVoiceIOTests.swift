import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
@testable import VersaillesLinux

/// A microphone that hears what the test says.
private final class Source: WindowsRequestVoice, @unchecked Sendable {
    let (events, input) = AsyncStream<VoiceEvent>.makeStream()
    private let lock = NSLock()
    private var isOpen = false
    var open: Bool { lock.withLock { isOpen } }
    /// What was asked of it.
    private(set) var asked: [String] = []
    /// What the person does just before it opens.
    var beforeItOpens: (@Sendable () async -> Void)?
    func setManualEndpointing(_ manual: Bool) async { lock.withLock { asked.append("manual \(manual)") } }
    func finishUtterance() async { lock.withLock { asked.append("finish") } }
    func startListening(locale: String, format: AudioFormat) async throws {
        await beforeItOpens?()
        lock.withLock { isOpen = true; asked.append("open") }
    }
    func stopListening() async { lock.withLock { isOpen = false } }
    func speak(_ text: String, voice: String?, locale: String) async throws {}
    func stopSpeaking() async {}
    func say(_ text: String, final: Bool = true) {
        input.yield(.transcript(Transcript(id: UUID(), text: text, isFinal: final, locale: "pt-BR",
                                           startedAt: Date(), updatedAt: Date(), providerID: "openai-stt")))
    }
}

private let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)

@Suite("Voice after pressing Falar")
struct CalledVoiceIOTests {
    /// To the extension: the words as they come, without what is secret in them, and why a short sentence did nothing.
    @Test(arguments: [false, true]) func theOpenMicrophoneSaysWhatItHearsAndWhyItWasSetAside(playing: Bool) async throws {
        let shell = FakeShell(), source = Source(), reads = Flag(false)
        let host = LinuxUIHost(shell: GnomeShell(bus: shell.way))
        defer { host.stop() }
        let window = LinuxOpenWindow(name: { "Versailles" }, sleep: { _ in while !reads.value { try await Task.sleep(for: .milliseconds(2)) } })
        let voice = CalledVoiceIO(source, soundPlaying: { playing }, isRequest: { _, _ in false }, names: { ["Versailles"] },
                                  hears: { window.hear($0) })
        func shown() throws -> [[String: Any]] {
            try shell.everythingAsked.filter { $0.method == "Microphone" }.map {
                try #require(JSONSerialization.jsonObject(with: Data($0.arguments.utf8)) as? [String: Any])
            }
        }
        var events = voice.events.makeAsyncIterator()
        voice.goOn()
        window.opened(for: 20, on: WindowsOverlay(host: host))
        try await voice.startListening(locale: "pt-BR", format: format)
        source.say("o cartão é 4111 1111 1111 1111", final: false)
        source.say("está ali")
        source.input.yield(.endpointReached)
        _ = await events.next()
        #expect(await events.next() == .endpointReached)
        try await eventually("the window, the words and the reason") { (try? shown().count) == 3 }
        let words = try #require(shown()[1]["words"] as? String)
        #expect(words.contains("cartão") && !words.contains("4111"))
        #expect(try shown()[2]["reason"] as? String == WakeSettingsText.setAside(playing ? .soundPlaying : .notARequest, name: "Versailles"))
        #expect(try shown().allSatisfy { $0["ofTheSession"] as? Bool == true })
        reads.value = true
        try await eventually("the reason leaves once it was read") { (try? shown().count) == 4 }
        #expect(try shown()[3]["reason"] == nil)
        // A sentence judged after the microphone closed brings nothing back.
        window.closed()
        window.hear(.setAside("está ali", .notARequest))
        host.overlayHide()
        await shell.wasAsked("Hide")
        #expect(try shown().count == 4)
        #expect(!shell.everythingAsked.contains { $0.arguments.contains("4111") })
    }

    /// The name is not needed here, and may be written as a word that nobody knows.
    @Test(arguments: [
        ("Versais, quanto é doze vezes sete?", "quanto é doze vezes sete?"), ("Ver sais. Abre o navegador", "Abre o navegador"),
        ("Their sails, open the browser", "open the browser"), ("Amanhã, abre o navegador", nil), ("Rafael, abre o navegador", nil),
        ("Versais", nil), ("Versais.", nil), ("abre o navegador", nil), ("First, open the browser", nil),
    ] as [(String, String?)])
    func whatSoundsLikeTheNameIsNoPartOfTheRequest(said: String, request: String?) {
        #expect(CalledVoiceIO.withoutTheName(said, names: ["Versailles", "Oi Versailles"]) == request)
    }

    @Test("the sentence after the press is a request; later ones pass only when they are for the assistant")
    func marksAndFilters() async throws {
        let source = Source()
        let voice = CalledVoiceIO(source, isRequest: { words, playing in words.hasPrefix("abre") && !playing })
        var events = voice.events.makeAsyncIterator()
        func next() async -> Transcript? {
            guard case let .transcript(heard)? = await events.next() else { return nil }
            return heard
        }
        try await voice.press { try await voice.startListening(locale: "pt-BR", format: format) }
        source.say("o bloco de notas, abre e escreve um poema")
        #expect(await next()?.origin == .shortcut)

        // Talk with somebody else never reaches the session; the next request does.
        source.say("e depois disse que vinha jantar")
        source.say("abre o navegador")
        let request = await next()
        #expect(request?.text == "abre o navegador")
        #expect(request?.origin == .openMicrophone && request?.conversation == .silence)

        // A "sim" is only an answer while something is asked, and it keeps its own proof of who said it.
        source.say("sim")
        voice.setAsking(false)
        source.say("para")
        #expect(await next()?.text == "para")
        voice.setAsking(true)
        source.say("sim")
        let yes = await next()
        #expect(yes?.text == "sim" && yes?.conversation == nil && yes?.origin == .openMicrophone)

        // The session opened it for the answer to its own question: any words.
        try await voice.startListening(locale: "pt-BR", format: format)
        source.say("para a minha irmã Joana")
        #expect(await next()?.text == "para a minha irmã Joana")
    }

    @Test("over what the computer plays, words count as in silence only when somebody in the room said them",
          arguments: [MeasuredVoice.room, .silence, .partly, .loudspeaker, nil])
    func whoSaidIt(who: MeasuredVoice?) async throws {
        let source = Source()
        let voice = CalledVoiceIO(source, soundPlaying: { true }, isRequest: { words, playing in words == "para" || !playing }, measure: { _ in who })
        var events = voice.events.makeAsyncIterator()
        voice.goOn()
        try await voice.startListening(locale: "pt-BR", format: format)
        source.say("abre o navegador")
        source.say("para")
        source.input.finish()
        guard case let .transcript(heard)? = await events.next() else { Issue.record("no transcript"); return }
        let isNear = who == .room || who == .silence
        #expect(heard.text == (isNear ? "abre o navegador" : "para"))
        guard isNear else { return }
        #expect(heard.measured == who && heard.conversation == (who == .room ? .playing : .silence) && heard.isJudgedRequest == (who == .room))
    }

    @Test("an order nobody can tell who gave passes when what it is about is here", arguments: [MeasuredVoice.partly, .mixed, .loudspeaker, nil])
    func whatIsHereMayTell(who: MeasuredVoice?) async throws {
        let source = Source()
        let voice = CalledVoiceIO(source, soundPlaying: { true }, isRequest: { words, playing in words != "e ele foi embora" && !playing },
                                  measure: { _ in who }, isItsTargetHere: { words, measured in words != "abre o cofre" && measured == who })
        var events = voice.events.makeAsyncIterator()
        voice.goOn()
        try await voice.startListening(locale: "pt-BR", format: format)
        for words in ["e ele foi embora", "abre o cofre", "abre o navegador"] { source.say(words) }
        source.input.finish()
        let heard = await events.next()
        guard who?.isInDoubt == true else { return #expect(heard == nil) }
        guard case let .transcript(order)? = heard else { Issue.record("no transcript"); return }
        #expect(order.text == "abre o navegador" && order.isJudgedRequest && order.conversation == .playing && order.measured == who)
    }

    @Test func aStopOnTheWayOfTheMicrophoneClosesItAsItOpens() async {
        let source = Source(), voice = CalledVoiceIO(source)
        source.beforeItOpens = { [unowned voice] in await voice.stopListening() }
        await #expect(throws: CancellationError.self) {
            try await voice.press { try await voice.startListening(locale: "pt-BR", format: format) }
        }
        #expect(!source.open && !voice.isOpen)
    }

    @Test("words heard while the person types do not reach the session")
    func typingWins() async throws {
        let source = Source(), typing = Flag(true)
        let voice = CalledVoiceIO(source, wordsCount: { !typing.value })
        var events = voice.events.makeAsyncIterator()
        try await voice.press { try await voice.startListening(locale: "pt-BR", format: format) }
        source.say("abre o navegador")
        source.input.yield(.endpointReached)
        guard case .endpointReached? = await events.next() else { Issue.record("the words passed"); return }
        typing.value = false
        source.say("abre o navegador")
        guard case .transcript? = await events.next() else { Issue.record("the words did not pass"); return }
    }

    @Test("words said while the computer plays sound are marked, even when it ends with them")
    func remembersSound() async throws {
        let source = Source(), playing = Flag(true)
        let voice = CalledVoiceIO(source, soundPlaying: { playing.value })
        var events = voice.events.makeAsyncIterator()
        voice.goOn()
        try await voice.startListening(locale: "pt-BR", format: format)
        source.input.yield(.userSpeechStarted)
        _ = await events.next()
        playing.value = false
        source.say("aumenta o volume")
        guard case let .transcript(heard)? = await events.next() else { Issue.record("no transcript"); return }
        #expect(heard.conversation == .playing)
    }

    @Test("a sentence after the name is a call, and worth less when only the sound had the name",
          arguments: [(.wakePhrase, true, false), (.openMicrophone, true, false), (.openMicrophone, false, true)] as [(RequestOrigin, Bool, Bool)])
    func aSentenceAfterTheName(origin: RequestOrigin, isPlaying: Bool, isJudged: Bool) async throws {
        let source = Source(), voice = CalledVoiceIO(source, soundPlaying: { isPlaying })
        var events = voice.events.makeAsyncIterator()
        try await voice.press(by: origin) { try await voice.startListening(locale: "pt-BR", format: format) }
        source.input.yield(.userSpeechStarted)
        source.say("abre o navegador")
        _ = await events.next()
        guard case let .transcript(heard)? = await events.next() else { return #expect(Bool(false)) }
        #expect(heard.origin == origin && heard.soundWhileSaid == isPlaying && heard.isJudgedRequest == isJudged)
    }

    @Test("the name heard again by the microphone of the request is not the request, which is still to come",
          arguments: [.wakePhrase, .openMicrophone] as [RequestOrigin])
    func theNameHeardAgain(origin: RequestOrigin) async throws {
        let source = Source(), voice = CalledVoiceIO(source, isRequest: { _, _ in false })
        let events = voice.events
        let call = UnwrittenCall(names: WakePhraseDetector(settings: WakeSettings(isEnabled: true, phrases: ["Versailles"], preferredLanguages: ["pt-BR"])),
                                 isInTheSound: { true })
        try await voice.press(by: origin, unfinishedCall: call) { try await voice.startListening(locale: "pt-BR", format: format) }
        for words in ["Vê-se a Ilhes.", "Abri os arquivos.", "e depois ele foi embora"] {
            source.input.yield(.userSpeechStarted)
            source.say(words)
            source.input.yield(.endpointReached)
        }
        source.input.finish()
        let heard: [Transcript] = await events.reduce(into: []) { if case let .transcript(said) = $1 { $0.append(said) } }
        #expect(heard.map(\.text) == ["Abri os arquivos."] && heard.first?.origin == origin)
    }

    private func waitForTheWatcher(_ clock: SteppedClock) async -> Bool {
        for _ in 0..<2000 {
            if clock.pending() > 0 { return true }
            await Task.yield()
        }
        return false
    }

    private func waitUntilHeard(_ voice: CalledVoiceIO) async -> Bool {
        for _ in 0..<2000 {
            if voice.isOverSound { return true }
            await Task.yield()
        }
        return false
    }

    @Test("sound that starts and stops while the person speaks still counts")
    func soundDuringSpeech() async throws {
        let source = Source(), playing = Flag(false), reads = Locked(0), clock = SteppedClock()
        let voice = CalledVoiceIO(source, soundPlaying: { reads.update { $0 += 1 }; return playing.value },
                                  measure: { _ in .room }, clock: clock)
        var events = voice.events.makeAsyncIterator()
        try await voice.press(by: .wakePhrase) { try await voice.startListening(locale: "pt-BR", format: format) }
        #expect(await waitForTheWatcher(clock), "the request microphone watches the sound")
        source.input.yield(.userSpeechStarted)
        _ = await events.next()
        let before = reads.value
        playing.value = true
        clock.advance(by: .milliseconds(150))
        for _ in 0..<2000 {
            if reads.value > before { break }
            await Task.yield()
        }
        playing.value = false
        #expect(await waitUntilHeard(voice))
        source.say("abre o navegador")
        guard case let .transcript(heard)? = await events.next() else { return #expect(Bool(false)) }
        #expect(heard.text == "abre o navegador" && heard.soundWhileSaid == true && heard.measured == .room)
        await voice.stopListening()
    }

    @Test("sound that begins just before the final is seen at the end")
    func soundAtTheFinal() async throws {
        let source = Source(), playing = Flag(false), clock = SteppedClock()
        let voice = CalledVoiceIO(source, soundPlaying: { playing.value }, measure: { _ in .room }, clock: clock)
        var events = voice.events.makeAsyncIterator()
        try await voice.press(by: .wakePhrase) { try await voice.startListening(locale: "pt-BR", format: format) }
        playing.value = true
        source.say("abre o navegador")
        guard case let .transcript(heard)? = await events.next() else { return #expect(Bool(false)) }
        #expect(heard.text == "abre o navegador" && heard.soundWhileSaid == true && heard.measured == .room)
        await voice.stopListening()
    }

    @Test("what the loudspeaker said is cleared, but a stop still stops", arguments: [("abre o navegador", ""), ("para", "para")])
    func loudspeakerIsClearedExceptAStop(said: String, kept: String) async throws {
        let source = Source(), measures = Locked(0), clock = SteppedClock()
        let voice = CalledVoiceIO(source, soundPlaying: { true }, measure: { _ in measures.update { $0 += 1 }; return .loudspeaker }, clock: clock)
        var events = voice.events.makeAsyncIterator()
        try await voice.press(by: .wakePhrase) { try await voice.startListening(locale: "pt-BR", format: format) }
        source.say(said)
        guard case let .transcript(heard)? = await events.next() else { return #expect(Bool(false)) }
        #expect(heard.text == kept)
        #expect(measures.value == (kept.isEmpty ? 1 : 0))
        await voice.stopListening()
    }

    @Test func theSoundOfTheCallReachesTheRequestMicrophone() async throws {
        let source = Source(), clock = SteppedClock()
        let voice = CalledVoiceIO(source, soundPlaying: { false }, isRequest: { _, _ in true }, measure: { _ in .room }, clock: clock)
        var events = voice.events.makeAsyncIterator()
        try await voice.press(by: .wakePhrase, soundBefore: true) { try await voice.startListening(locale: "pt-BR", format: format) }
        source.say("abre o navegador")
        guard case let .transcript(heard)? = await events.next() else { return #expect(Bool(false)) }
        #expect(heard.origin == .wakePhrase && heard.soundWhileSaid == true && heard.measured == .room)

        let quiet = Source()
        let control = CalledVoiceIO(quiet, soundPlaying: { false }, isRequest: { _, _ in true }, measure: { _ in .room }, clock: clock)
        var controlEvents = control.events.makeAsyncIterator()
        try await control.press(by: .wakePhrase) { try await control.startListening(locale: "pt-BR", format: format) }
        quiet.say("abre o navegador")
        guard case let .transcript(withoutSound)? = await controlEvents.next() else { return #expect(Bool(false)) }
        #expect(withoutSound.soundWhileSaid == false && withoutSound.measured == nil)
        await voice.stopListening()
        await control.stopListening()
    }

    @Test func whatOnlyTheScreenNamesCountsAsAnyone() async throws {
        let source = Source()
        let voice = CalledVoiceIO(source, soundPlaying: { false },
                                  isRequest: { words, _ in words == "clica em faturas e pagamentos" },
                                  isNamedInFront: { words in words == "vai apagar tudo" })
        var events = voice.events.makeAsyncIterator()
        voice.goOn()
        try await voice.startListening(locale: "pt-BR", format: format)
        source.say("vai apagar tudo")
        guard case let .transcript(named)? = await events.next() else { return #expect(Bool(false)) }
        #expect(named.speaker(soundPlaying: false) == .anyone)

        source.say("clica em faturas e pagamentos")
        guard case let .transcript(direct)? = await events.next() else { return #expect(Bool(false)) }
        #expect(direct.speaker(soundPlaying: false) == .person)
        await voice.stopListening()
    }

    @Test("the person speaking over low music is still a request")
    func speechOverLowMusic() async throws {
        let source = Source(), clock = SteppedClock()
        let voice = CalledVoiceIO(source, soundPlaying: { true }, measure: { _ in .room }, clock: clock)
        var events = voice.events.makeAsyncIterator()
        try await voice.press(by: .openMicrophone) { try await voice.startListening(locale: "pt-BR", format: format) }
        source.input.yield(.userSpeechStarted)
        _ = await events.next()
        source.say("abre o navegador")
        guard case let .transcript(heard)? = await events.next() else { return #expect(Bool(false)) }
        #expect(heard.text == "abre o navegador" && heard.soundWhileSaid == true && heard.measured == .room && heard.isJudgedRequest == true)
        await voice.stopListening()
    }

    @Test("sound from one request does not stay for the next")
    func soundStateIsReset() async throws {
        let source = Source(), playing = Flag(true), clock = SteppedClock()
        let voice = CalledVoiceIO(source, soundPlaying: { playing.value }, measure: { _ in .loudspeaker }, clock: clock)
        var events = voice.events.makeAsyncIterator()
        try await voice.press(by: .wakePhrase) { try await voice.startListening(locale: "pt-BR", format: format) }
        source.input.yield(.userSpeechStarted)
        _ = await events.next()
        await voice.stopListening()
        #expect(voice.isOverSound, "what was heard stays after stopping")
        playing.value = false
        try await voice.press(by: .wakePhrase) { try await voice.startListening(locale: "pt-BR", format: format) }
        #expect(!voice.isOverSound, "a new microphone starts clean")
        source.say("abre o navegador")
        guard case let .transcript(heard)? = await events.next() else { return #expect(Bool(false)) }
        #expect(heard.text == "abre o navegador" && heard.soundWhileSaid == false && heard.measured == nil)
        await voice.stopListening()
    }

    @Test("an open conversation after the music ended still takes a request without the name")
    func openConversationAfterMusic() async throws {
        let source = Source(), playing = Flag(true), clock = SteppedClock()
        let voice = CalledVoiceIO(source, soundPlaying: { playing.value }, isRequest: { _, soundPlaying in !soundPlaying },
                                  measure: { _ in .room }, clock: clock)
        var events = voice.events.makeAsyncIterator()
        try await voice.press(by: .wakePhrase) { try await voice.startListening(locale: "pt-BR", format: format) }
        source.input.yield(.userSpeechStarted)
        _ = await events.next()
        source.say("faz uma tarefa")
        guard case .transcript? = await events.next() else { return #expect(Bool(false)) }
        playing.value = false
        source.input.yield(.userSpeechStarted)
        _ = await events.next()
        source.say("abre o navegador")
        source.input.finish()
        guard case let .transcript(heard)? = await events.next() else { return #expect(Bool(false)) }
        #expect(heard.text == "abre o navegador" && heard.conversation == .silence)
        await voice.stopListening()
    }

    @Test("the sound watch does not mark in the open conversation")
    func watchIgnoresOpenConversation() async throws {
        let source = Source(), playing = Flag(false), reads = Locked(0), clock = SteppedClock()
        let voice = CalledVoiceIO(source, soundPlaying: { reads.update { $0 += 1 }; return playing.value },
                                  isRequest: { _, _ in true }, measure: { _ in .room }, clock: clock)
        var events = voice.events.makeAsyncIterator()
        try await voice.press(by: .wakePhrase) { try await voice.startListening(locale: "pt-BR", format: format) }
        #expect(await waitForTheWatcher(clock))
        source.input.yield(.userSpeechStarted)
        _ = await events.next()
        source.say("faz uma tarefa")
        guard case .transcript? = await events.next() else { return #expect(Bool(false)) }
        let before = reads.value
        playing.value = true
        clock.advance(by: .milliseconds(150))
        for _ in 0..<200 { await Task.yield() }
        #expect(reads.value == before && !voice.isOverSound)
        await voice.stopListening()
    }

    @Test("sound heard before stopListening still reaches the final")
    func soundSurvivesStopBeforeFinal() async throws {
        let source = Source(), playing = Flag(false), clock = SteppedClock()
        let voice = CalledVoiceIO(source, soundPlaying: { playing.value }, isRequest: { _, _ in true },
                                  measure: { _ in .room }, clock: clock)
        var events = voice.events.makeAsyncIterator()
        try await voice.press(by: .wakePhrase) { try await voice.startListening(locale: "pt-BR", format: format) }
        #expect(await waitForTheWatcher(clock))
        source.input.yield(.userSpeechStarted)
        _ = await events.next()
        playing.value = true
        clock.advance(by: .milliseconds(150))
        #expect(await waitUntilHeard(voice))
        playing.value = false
        await voice.stopListening()
        #expect(voice.isOverSound)
        source.say("abre o navegador")
        source.input.finish()
        guard case let .transcript(heard)? = await events.next() else { return #expect(Bool(false)) }
        #expect(heard.text == "abre o navegador" && heard.soundWhileSaid == true && heard.measured == .room)
    }

    @Test("sound still counts after only the name was heard and the request stays open")
    func soundAfterNameOnly() async throws {
        let source = Source(), playing = Flag(false), clock = SteppedClock()
        let names = WakePhraseDetector(settings: WakeSettings(phrases: ["Versailles"], preferredLanguages: ["pt-BR"]))
        let call = UnwrittenCall(names: names, isInTheSound: { true })
        let voice = CalledVoiceIO(source, soundPlaying: { playing.value }, isRequest: { _, _ in false },
                                  measure: { _ in .room }, clock: clock)
        var events = voice.events.makeAsyncIterator()
        try await voice.press(by: .wakePhrase, unfinishedCall: call) { try await voice.startListening(locale: "pt-BR", format: format) }
        #expect(await waitForTheWatcher(clock))
        source.say("Vê-se a Ilhes.")
        source.input.yield(.endpointReached)
        source.input.yield(.userSpeechStarted)
        guard case .userSpeechStarted? = await events.next() else { return #expect(Bool(false)) }
        playing.value = true
        clock.advance(by: .milliseconds(150))
        #expect(await waitUntilHeard(voice))
        playing.value = false
        source.say("Abri os arquivos.")
        source.input.finish()
        var heard: Transcript?
        while let event = await events.next() {
            if case let .transcript(words) = event { heard = words }
        }
        #expect(heard?.soundWhileSaid == true && heard?.measured == .room)
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Bool
    init(_ value: Bool) { stored = value }
    var value: Bool { get { lock.withLock { stored } } set { lock.withLock { stored = newValue } } }
}

@Suite("Microphone left open after a request")
struct OpenConversationTests {
    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        func add(_ line: String) { lock.withLock { lines.append(line) } }
        var all: [String] { lock.withLock { lines } }
    }

    private func conversation(_ voice: CalledVoiceIO, _ log: Log, window: Duration = .milliseconds(200),
                              hearsHere: Bool = true, isSomebodyThere: Bool = true, pause: Duration = .milliseconds(10)) -> OpenConversation {
        OpenConversation(
            voice: voice,
            session: .init(listen: {
                log.add("listen")
                guard isSomebodyThere else { return false }
                try? await voice.startListening(locale: "pt-BR", format: format)
                return true
            }, close: {
                log.add("close")
                await voice.stopListening()
            }, hearsHere: { hearsHere }, tellHow: { log.add("tell") }, over: { log.add("over") }),
            window: { window }, volume: { if $0 { log.add("low") } }, pause: pause, reading: .milliseconds(10))
    }

    @Test("with nobody on this computer to hear it, it closes, and the pill says how to speak again, unless it has something to read",
          .timeLimit(.minutes(1)), arguments: [AgentState.acting, .error])
    func nobodyHere(before state: AgentState) async throws {
        let (source, voice) = try await pressed()
        let log = Log(), open = conversation(voice, log, hearsHere: false), told = state == .error ? ["low", "over"] : ["low", "over", "tell"]
        for state in [AgentState.listening, .thinking, state, .idle] { await open.handle(.stateChanged(state)) }
        while log.all.count < told.count { try await Task.sleep(for: .milliseconds(5)) }
        #expect(log.all == told && !source.open && !voice.isConversing)
    }

    @Test("with nobody at the computer it does not listen again, and is over", .timeLimit(.minutes(1)))
    func nobodyThere() async throws {
        let (source, voice) = try await pressed()
        await voice.stopListening()
        let log = Log(), open = conversation(voice, log, isSomebodyThere: false)
        for state in [AgentState.listening, .thinking, .idle] { await open.handle(.stateChanged(state)) }
        while log.all.last != "over" { try await Task.sleep(for: .milliseconds(5)) }
        #expect(log.all == ["low", "listen", "over"] && !source.open && !voice.isConversing)
    }

    private func pressed() async throws -> (Source, CalledVoiceIO) {
        let source = Source(), voice = CalledVoiceIO(source)
        try await voice.press(conversation: true) { try await voice.startListening(locale: "pt-BR", format: format) }
        return (source, voice)
    }

    @Test("it listens again after the request, without lowering the sound, and closes when nobody speaks")
    func listensAgainThenCloses() async throws {
        let (source, voice) = try await pressed()
        let log = Log(), open = conversation(voice, log)
        for state in [AgentState.listening, .thinking, .acting, .idle] { await open.handle(.stateChanged(state)) }
        for _ in 0..<300 where !(log.all.contains("listen") && source.open) { try await Task.sleep(for: .milliseconds(10)) }
        await open.handle(.stateChanged(.listening))
        #expect(log.all == ["low", "listen"] && source.open)
        for _ in 0..<300 where source.open || voice.isConversing { try await Task.sleep(for: .milliseconds(10)) }
        #expect(log.all == ["low", "listen", "close"] && !source.open && !voice.isConversing)
    }

    @Test("stopped by the person, or not asked for as a conversation, the microphone does not stay open",
          arguments: [InterruptSource.escapeKey, .shortcut, .ui, .safety, nil])
    func closesForGood(stopped: InterruptSource?) async throws {
        let (source, voice) = try await pressed()
        // The shortcut, and not "Ativar escuta".
        if stopped == nil { await voice.press {} }
        let log = Log(), open = conversation(voice, log, window: .seconds(60))
        await open.handle(.stateChanged(.thinking))
        if let stopped {
            await open.handle(.interrupted(stopped))
            await open.handle(.stateChanged(.interrupted))
        }
        await open.handle(.stateChanged(.idle))
        for _ in 0..<300 where source.open { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!source.open)
        // Nor does it open again.
        try await Task.sleep(for: .milliseconds(200))
        #expect(log.all.isEmpty && !source.open)
        #expect(!voice.isConversing)
    }

    @Test("\"para\" and a hand on the mouse end the request, and the conversation goes on",
          .timeLimit(.minutes(1)), arguments: [InterruptSource.voice, .userMouse, .userKeyboard])
    func aStoppedRequestIsNotTheEnd(source stop: InterruptSource) async throws {
        let (source, voice) = try await pressed()
        await voice.stopListening()
        let log = Log(), open = conversation(voice, log, window: .seconds(60))
        for event in [AgentEvent.stateChanged(.thinking), .interrupted(stop), .stateChanged(.interrupted), .stateChanged(.idle)] {
            await open.handle(event)
        }
        while !source.open { try await Task.sleep(for: .milliseconds(5)) }
        #expect(log.all == ["listen"] && voice.isConversing)
        await open.end()
    }

    @Test("ended in the pause between two requests, it does not open again, and is over", .timeLimit(.minutes(1)))
    func endsInThePause() async throws {
        let (source, voice) = try await pressed()
        let log = Log(), open = conversation(voice, log, pause: .milliseconds(300))
        for state in [AgentState.listening, .thinking, .idle] { await open.handle(.stateChanged(state)) }
        voice.endConversation()
        while log.all.last != "over" { try await Task.sleep(for: .milliseconds(5)) }
        #expect(log.all == ["low", "over"] && !source.open)
    }

    @Test("a typed request opens no microphone")
    func typedStaysQuiet() async throws {
        let source = Source(), log = Log(), open = conversation(CalledVoiceIO(source), log)
        for state in [AgentState.thinking, .idle] { await open.handle(.stateChanged(state)) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(log.all.isEmpty && !source.open)
    }
}
