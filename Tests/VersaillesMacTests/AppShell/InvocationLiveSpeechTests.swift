import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
#if canImport(VersaillesMac)
@testable import VersaillesMac
#elseif os(Linux)
@testable import VersaillesLinux
#else
@testable import VersaillesWindows
#endif

/// The one piece that runs a sentence before its end, whoever hears it: the panel of the Mac or the session's voice on Windows.
@Suite("Speech that runs before its end", .timeLimit(.minutes(2)))
@MainActor
struct InvocationLiveSpeechTests {
    /// What reaches the session, in order.
    private actor Session: InvocationTurnCoordinating {
        private(set) var turns: [String] = []
        private(set) var stops: [String] = []
        private(set) var stoppedAt: Date?
        nonisolated let held = AsyncStream<Void>.makeStream()
        private var holdsNext: Bool
        private var running: CheckedContinuation<Void, Never>?

        init(holdingTheFirst: Bool) { holdsNext = holdingTheFirst }

        /// The words measured as this computer's, and whether the measure is still at it.
        private var computers: Set<String> = [], isMeasuring = false, waiting: [CheckedContinuation<Void, Never>] = []
        private(set) var heldQuestions: [UUID] = [], asked: [String] = []

        func computerPlayed(_ words: String, isStillMeasuring: Bool = false) {
            computers.insert(words)
            isMeasuring = isStillMeasuring
        }

        func measured() {
            isMeasuring = false
            waiting.forEach { $0.resume() }
            waiting = []
        }

        func isFromThisComputer(_ transcript: Transcript) async -> Bool {
            asked.append(transcript.text)
            if isMeasuring { await withCheckedContinuation { waiting.append($0) } }
            return computers.contains(transcript.text)
        }

        func holdQuestions(of transcript: UUID, for verdict: ComputerVerdict) { heldQuestions.append(transcript) }

        func runTurn(transcript: Transcript) async {
            stoppedAt = nil
            turns.append(transcript.text)
            guard holdsNext else { return }
            holdsNext = false
            await withCheckedContinuation {
                running = $0
                held.continuation.yield()
            }
        }

        func interrupt() async { stop("closed") }
        func interruptKeepingMicrophone(source: InterruptSource) async { stop("open:\(source.rawValue)") }

        func stop(saidAt moment: Date, keepsMicrophone: Bool) async {
            stoppedAt = moment
            stop(keepsMicrophone ? "open:voice" : "closed")
        }

        private func stop(_ how: String) {
            stops.append(how)
            letGo()
        }

        func letGo() {
            running?.resume()
            running = nil
        }

        func reached(_ count: Int) async { await waitWhile(every: .milliseconds(1)) { turns.count < count } }
    }

    /// Time that only the test moves.
    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private let origin = ContinuousClock.now
        private var elapsed = Duration.zero
        private var sleeping: [UUID: (wake: Duration, end: AsyncStream<Void>.Continuation)] = [:]

        var time: SpeechTime {
            SpeechTime(now: { [self] in lock.withLock { origin + elapsed } }, sleep: { [self] in try await sleep($0) })
        }

        private func sleep(_ duration: Duration) async throws {
            let id = UUID(), (ended, end) = AsyncStream<Void>.makeStream()
            lock.withLock { sleeping[id] = (elapsed + duration, end) }
            for await _ in ended { return }
            lock.withLock { sleeping[id] = nil }
            throw CancellationError()
        }

        func pass(_ duration: Duration) {
            let due = lock.withLock {
                elapsed += duration
                let due = sleeping.filter { $0.value.wake <= elapsed }
                due.keys.forEach { sleeping[$0] = nil }
                return due.values.map(\.end)
            }
            due.forEach { $0.yield() }
        }
    }

    private final class Host: InvocationLiveSpeechHost {
        var actsOnPartials = true
        var isConversing = false
        var isCalledByVoice = false
        var finalCharacters = 0
        private(set) var corrections: [String] = []
        private(set) var shown: [String] = []
        private(set) var isDone = false
        nonisolated let makeWayEntered = AsyncStream<Void>.makeStream()
        private var stopsAtMakeWay = false
        private var makeWayWaiting: CheckedContinuation<Void, Never>?
        func isRequestOverSound(_ transcript: Transcript) -> Bool { false }
        func show(_ detail: String) { if detail == SpokenMessages.thatWasTheComputer() { shown.append(detail) } }
        func holdMakeWay() { stopsAtMakeWay = true }
        func releaseMakeWay() {
            makeWayWaiting?.resume()
            makeWayWaiting = nil
        }
        func makeWay(early: Bool) async {
            guard stopsAtMakeWay else { return }
            stopsAtMakeWay = false
            makeWayEntered.continuation.yield(())
            await withCheckedContinuation { makeWayWaiting = $0 }
        }
        func turnEnded() {}
        func clauseIgnored() {}
        func clauseEnded(_ request: LiveSpeechRequest) {}
        func stopSaid() {}
        func nothingLeftToRun() { isDone = true }
        func corrected(_ detail: String) { corrections.append(detail) }
        func queueEnded() async {}
    }

    @MainActor
    private struct Bench {
        let session: Session
        let host = Host()
        let clock = Clock()
        let live: InvocationLiveSpeech

        init(holdingTheFirst: Bool = false) {
            session = Session(holdingTheFirst: holdingTheFirst)
            live = InvocationLiveSpeech(coordinator: session, speechTime: clock.time, frontmostLimit: .zero, frontmostApplication: { "com.example.Notes" })
            live.host = host
            let catalog = InstalledAppsCatalog(initialApps: [InstalledApp(displayName: "Notas", bundleID: "com.example.Notes", path: "/Notas"),
                                                             InstalledApp(displayName: "Safari", bundleID: "com.example.Safari", path: "/Safari")])
            live.configure((FastPathEngine(appResolver: catalog), { ["Notas", "Safari"] }, nil))
        }

        /// `pause`: the recognizer heard the person stop for a moment.
        func say(_ text: String, final: Bool = false, pause: Bool = true, over sound: ConversationSound? = nil, at times: [UInt64]? = nil,
                 origin: RequestOrigin? = nil, soundWhileSaid: Bool? = nil) {
            var words = Transcript(id: UUID(), text: text, isFinal: final, locale: "pt-BR", startedAt: Date(), updatedAt: Date(),
                                   providerID: "teste", origin: origin, conversation: sound, endsSegment: !final && pause,
                                   soundWhileSaid: soundWhileSaid)
            words.wordTimes = times
            live.hear(words)
        }

        /// The final as the panel hands it over: with the queue still its to change.
        func release(_ text: String) {
            let words = Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: Date(), updatedAt: Date(), providerID: "teste")
            live.enqueue(live.requests(ofTheFinal: words, isRequest: true))
        }

        /// Everything that was to run ran.
        func settle() async { await live.queueTask?.value }
    }

    @Test("a command this computer played, while the shortcut is held, opens nothing, and neither does its end")
    func whatTheComputerPlayed() async {
        let bench = Bench()
        await bench.session.computerPlayed("abre as notas, rola")
        await bench.session.computerPlayed("abre as notas, rola.")
        bench.say("abre as notas, rola")
        await bench.settle()
        #expect(await bench.session.turns.isEmpty)
        #expect(bench.host.shown == [SpokenMessages.thatWasTheComputer()])
        bench.release("abre as notas, rola.")
        await bench.settle()
        #expect(await bench.session.turns.isEmpty)
        #expect(bench.host.corrections == [SpokenMessages.thatWasTheComputer()])
    }

    @Test("a whole sentence this computer played is never a turn")
    func theComputersSentence() async {
        let bench = Bench()
        await bench.session.computerPlayed("escreva um recado", isStillMeasuring: true)
        bench.release("escreva um recado")
        try? await Task.sleep(for: .milliseconds(300))
        #expect(await bench.session.turns.isEmpty, "it waits for all of the verdict")
        await bench.session.measured()
        await bench.settle()
        #expect(await bench.session.turns.isEmpty)
        #expect(bench.host.corrections == [SpokenMessages.thatWasTheComputer()])
    }

    @Test("a partial that says the same words again is not measured again, and the final is")
    func theSameWordsAgain() async throws {
        let bench = Bench()
        for _ in 0..<2 { bench.say("abre as", pause: false, at: [1, 2]) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(await bench.session.asked == ["abre as"])
        bench.say("abre as", final: true, at: [1, 2])
        try await Task.sleep(for: .milliseconds(100))
        #expect(await bench.session.asked == ["abre as", "abre as"])
    }

    /// The verdict is waited for a moment only, and the session is told to ask nothing before the rest of it.
    @Test("a fast command whose verdict is late goes on as before")
    func aLateVerdict() async {
        let bench = Bench()
        await bench.session.computerPlayed("abre as notas, rola", isStillMeasuring: true)
        bench.say("abre as notas, rola")
        await bench.session.reached(1)
        #expect(await bench.session.turns == ["abre as notas"])
        #expect(await bench.session.heldQuestions.count == 1)
        await bench.session.measured()
        await bench.settle()
    }

    @Test func aDiscardedTurnCannotActForTheNextUtterance() async throws {
        let bench = Bench(holdingTheFirst: true)
        bench.say("abre as notas, rola")
        _ = await bench.session.held.stream.first { @Sendable _ in true }
        let first = try #require(bench.live.queueTask)
        bench.live.reset()
        bench.live.startOver()
        bench.live.configure(try #require(bench.live.grammar))
        await bench.session.letGo()
        await first.value
        #expect(!bench.live.hadEarlyAction)
        #expect(!bench.live.isTurnRunning)
    }

    @Test func aDiscardedTurnCanStillBeStoppedUntilItEnds() async throws {
        let bench = Bench(holdingTheFirst: true)
        bench.say("abre as notas, rola")
        _ = await bench.session.held.stream.first { @Sendable _ in true }
        let first = try #require(bench.live.queueTask)
        bench.live.reset()
        #expect(bench.live.isTurnRunning)
        await bench.session.letGo()
        await first.value
        #expect(!bench.live.isTurnRunning)
    }

    @Test func twoOrdersRunBeforeTheFinalWhichBringsOnlyTheRest() async {
        let bench = Bench()
        bench.say("Abre as notas cria uma nova nota e preencha")
        await bench.session.reached(2)
        #expect(await bench.session.turns == ["Abre as notas", "cria uma nova nota"])
        bench.say("Abre as notas, cria uma nova nota e preencha uma lista de compras com pão.", final: true)
        await bench.settle()
        #expect(await bench.session.turns.last == "e preencha uma lista de compras com pão.")
        #expect(await bench.session.turns.count == 3)
    }

    @Test func aStopDropsWhatDidNotStart() async {
        let bench = Bench(holdingTheFirst: true)
        bench.say("take me to X, rola pra baixo, rola")
        await bench.session.reached(1)
        bench.say("take me to X, rola pra baixo, para, rola pra cima, rola")
        await bench.session.reached(2)
        await bench.settle()
        #expect(await bench.session.turns == ["take me to X", "rola pra cima"])
        #expect(await bench.session.stops == ["open:voice"])
    }

    /// The stop says whether what ran was said before it, drops only what waited until then, and leaves what was said after it.
    @Test func droppingWhatWaitsReportsTheRunningOneAndKeepsWhatWasSaidAfter() async throws {
        let bench = Bench(holdingTheFirst: true)
        bench.say("Abre as notas, rola pra baixo, rola")
        await bench.session.reached(1)
        let stop = Date(), after = stop.addingTimeInterval(60)
        let later = Transcript(id: UUID(), text: "Abre o Safari.", isFinal: true, locale: "pt-BR", startedAt: after, updatedAt: after, providerID: "teste")
        bench.live.enqueue([LiveSpeechRequest(kind: .finalTurn(later), detail: "Abre o Safari.", clause: .other)])
        #expect(bench.live.dropWhatWaits(saidUntil: stop), "the one running was said before the stop")
        await bench.session.letGo()
        await bench.settle()
        #expect(await bench.session.turns == ["Abre as notas", "Abre o Safari."])
    }

    @Test func aFinalThatChangesWhatRanDropsWhatWaits() async {
        let bench = Bench(holdingTheFirst: true)
        bench.say("take me to X, rola pra baixo, take me to Y, rola")
        await bench.session.reached(1)
        bench.say("Take me to the news site, rola pra baixo, take me to Y.", final: true)
        await bench.session.letGo()
        await bench.settle()
        #expect(await bench.session.turns == ["take me to X"])
        #expect(bench.host.corrections.count == 1)
    }

    /// The scroll down never ran: the way back would roll the page up for nothing, twice.
    @Test func aScrollStillWaitingWhenTheFinalTurnsItIsNeverRun() async {
        let bench = Bench(holdingTheFirst: true)
        bench.say("abre as notas, rola pra baixo")
        await bench.session.reached(1)
        bench.release("Abre as notas, rola pra cima.")
        await bench.session.letGo()
        await bench.settle()
        #expect(await bench.session.turns == ["abre as notas", "rola pra cima."])
        #expect(bench.host.corrections.isEmpty)
    }

    /// The app heard wrong had not opened yet: it never does, and nothing has to be closed.
    @Test func aWrongAppStillWaitingWhenTheFinalNamesAnotherNeverOpens() async {
        let bench = Bench(holdingTheFirst: true)
        bench.say("rola pra baixo, abre o Notas")
        await bench.session.reached(1)
        bench.release("Rola pra baixo, abre o Safari.")
        await bench.session.letGo()
        await bench.settle()
        #expect(await bench.session.turns == ["rola pra baixo", "abre o Safari."])
        #expect(bench.host.corrections.isEmpty)
    }

    @Test func whatClosesOrDeletesWaitsForTheWholeSentence() async {
        let bench = Bench()
        bench.say("fecha a janela, abre as notas, rola")
        await bench.settle()
        #expect(await bench.session.turns.isEmpty)
        bench.say("Fecha a janela, abre as notas, rola para baixo.", final: true)
        await bench.settle()
        #expect(await bench.session.turns == ["Fecha a janela, abre as notas, rola para baixo."])
    }

    @Test("with no key held, only this computer's own commands run early, and none over sound")
    func aConversationIsMoreCareful() async {
        for (words, sound, ran) in [("take me to X, rola", ConversationSound.silence, 0), ("abre as notas, rola", .silence, 1), ("abre as notas, rola", .playing, 0)] {
            let bench = Bench()
            bench.host.isConversing = true
            bench.say(words, over: sound)
            await bench.settle()
            #expect(await bench.session.turns.count == ran, "\(words) \(sound)")
        }
    }

    /// Called by voice, the microphone may still hear this Mac: a partial over sound waits until the words are measured,
    /// and in silence the clear local order runs at once.
    @Test("called by voice, a partial over sound waits; in silence it runs")
    func calledByVoiceOverSound() async {
        for (soundWhileSaid, ran) in [(true, 0), (false, 1)] as [(Bool, Int)] {
            let bench = Bench()
            bench.host.isConversing = true
            bench.host.isCalledByVoice = true
            bench.say("abre as notas, rola", origin: .wakePhrase, soundWhileSaid: soundWhileSaid)
            await bench.settle()
            #expect(await bench.session.turns.count == ran, "soundWhileSaid=\(soundWhileSaid)")
        }
    }

    /// The same clock tick: a request said right after a stop this speech saw is a new request, never what the stop takes.
    @Test func aRequestAfterAStopWithTheSameTimeStillRuns() async {
        let bench = Bench()
        let moment = Date()
        let stop = Transcript(id: UUID(), text: "Para.", isFinal: true, locale: "pt-BR", startedAt: moment, updatedAt: moment, providerID: "teste")
        bench.live.stop(stop, all: true)
        bench.host.holdMakeWay()
        let after = Transcript(id: UUID(), text: "Abre o Safari.", isFinal: true, locale: "pt-BR", startedAt: moment, updatedAt: moment,
                               providerID: "teste")
        bench.live.enqueue(bench.live.requests(ofTheFinal: after, isRequest: true))
        var entered = bench.host.makeWayEntered.stream.makeAsyncIterator()
        _ = await entered.next()
        await bench.live.dropWhatWasStopped()
        bench.host.releaseMakeWay()
        await bench.settle()
        #expect(await bench.session.turns == ["Abre o Safari."])
    }

    /// Said before a stop the speech saw, and still suspended outside the queue when it comes: it never runs.
    @Test func aRequestSuspendedBeforeASeenStopNeverRuns() async {
        let bench = Bench()
        let moment = Date()
        let before = Transcript(id: UUID(), text: "Abre o Safari.", isFinal: true, locale: "pt-BR",
                                startedAt: moment.addingTimeInterval(-1), updatedAt: moment.addingTimeInterval(-1), providerID: "teste")
        let after = Transcript(id: UUID(), text: "Abre as notas.", isFinal: true, locale: "pt-BR",
                               startedAt: moment.addingTimeInterval(1), updatedAt: moment.addingTimeInterval(1), providerID: "teste")
        bench.live.stopSeen(at: moment)
        bench.live.enqueue([LiveSpeechRequest(kind: .finalTurn(before), detail: before.text, clause: .other)])
        await bench.settle()
        #expect(await bench.session.turns.isEmpty, "what was said before the stop never runs")
        bench.live.enqueue([LiveSpeechRequest(kind: .finalTurn(after), detail: after.text, clause: .other)])
        await bench.settle()
        #expect(await bench.session.turns == ["Abre as notas."], "what was said after the stop still runs")
    }

    /// Said before the stop, even when the queue only sees it after the stop: it never runs.
    @Test func aRequestSaidBeforeASeenStopNeverRuns() async {
        let bench = Bench()
        let moment = Date()
        let before = Transcript(id: UUID(), text: "Abre o Safari.", isFinal: true, locale: "pt-BR",
                                startedAt: moment.addingTimeInterval(-1), updatedAt: moment.addingTimeInterval(-1), providerID: "teste")
        let after = Transcript(id: UUID(), text: "Abre as notas.", isFinal: true, locale: "pt-BR",
                               startedAt: moment.addingTimeInterval(1), updatedAt: moment.addingTimeInterval(1), providerID: "teste")
        bench.live.stopSeen(at: moment)
        bench.live.enqueue([LiveSpeechRequest(kind: .finalTurn(before), detail: before.text, clause: .other)])
        _ = bench.live.dropWhatWaits(saidUntil: moment)
        #expect(bench.live.queue.isEmpty, "what was said before the stop never runs, even arriving after it")
        bench.live.enqueue([LiveSpeechRequest(kind: .finalTurn(after), detail: after.text, clause: .other)])
        _ = bench.live.dropWhatWaits(saidUntil: moment)
        await bench.settle()
        #expect(await bench.session.turns == ["Abre as notas."], "what was said after the stop still runs")
    }

    /// Without times per word the stop and what was said around it keep the order of the words.
    @Test func aStopWithoutWordTimesKeepsTheOrderOfTheWords() async {
        do {
            let bench = Bench()
            bench.say("abre as Notas, para")
            bench.say("abre as Notas, para", final: true)
            await bench.settle()
            #expect(await bench.session.turns.isEmpty, "what was said before the stop never runs")
        }
        do {
            let bench = Bench()
            bench.say("para, abre as Notas")
            bench.say("para, abre as Notas", final: true)
            await bench.settle()
            #expect(await bench.session.turns == ["abre as Notas"], "what was said after the stop runs")
        }
        do {
            let bench = Bench()
            let moment = Date()
            let stop = Transcript(id: UUID(), text: "para", isFinal: true, locale: "pt-BR", startedAt: moment, updatedAt: moment, providerID: "teste")
            bench.live.stop(stop, all: true)
            for _ in 0..<100 where await bench.session.stoppedAt != moment { await Task.yield() }
            #expect(await bench.session.stoppedAt == moment, "the session got the moment the stop was said")
            let after = Transcript(id: UUID(), text: "rola pra baixo", isFinal: true, locale: "pt-BR",
                                   startedAt: moment.addingTimeInterval(1), updatedAt: moment.addingTimeInterval(1), providerID: "teste")
            bench.live.enqueue([LiveSpeechRequest(kind: .finalTurn(after), detail: after.text, clause: .other)])
            await bench.settle()
            #expect(await bench.session.turns == ["rola pra baixo"], "another sentence after the stop still runs")
        }
        do {
            let bench = Bench(holdingTheFirst: true)
            bench.say("take me to X, abre o Safari")
            await bench.session.reached(1)
            let moment = Date()
            let stop = Transcript(id: UUID(), text: "para", isFinal: true, locale: "pt-BR", startedAt: moment, updatedAt: moment, providerID: "teste")
            bench.live.stop(stop, all: true)
            for _ in 0..<100 where await bench.session.stops.isEmpty { await Task.yield() }
            await bench.session.letGo()
            await bench.settle()
            #expect(await bench.session.turns == ["take me to X"], "what waited before the stop never opens")
        }
    }

    @Test func theWordsMustStopChangingFirst() async {
        let bench = Bench()
        bench.say("abre as notas, rola", pause: false)
        #expect(bench.live.queueTask == nil)
        await waitWhile(every: .milliseconds(1)) {
            bench.clock.pass(.milliseconds(100))
            return bench.live.queueTask == nil && !bench.live.hadEarlyAction
        }
        await bench.settle()
        #expect(await bench.session.turns == ["abre as notas"])
    }
}
