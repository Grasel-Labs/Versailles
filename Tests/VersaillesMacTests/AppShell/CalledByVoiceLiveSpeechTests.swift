import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
@testable import VersaillesMac

/// Called by voice, the request after the name is heard by the panel's microphone: a clear local order runs while
/// the person still speaks, and only the rest of the sentence goes to the session when the final comes.
@Suite("AppShell called by voice while speaking", .timeLimit(.minutes(5)))
@MainActor
struct CalledByVoiceLiveSpeechTests {
    private actor Voice: InvocationVoiceControlling {
        nonisolated let events: AsyncStream<VoiceEvent>
        private let continuation: AsyncStream<VoiceEvent>.Continuation
        nonisolated let errors = AsyncStream<VersaillesError> { _ in }
        nonisolated let level = AsyncStream<Float> { _ in }
        private(set) var starts = 0
        private(set) var stops: [String] = []
        private var listening = false

        init() { (events, continuation) = AsyncStream.makeStream(of: VoiceEvent.self) }
        var isListeningNow: Bool { listening }
        func startListening(locale: String, format: AudioFormat) async throws {
            starts += 1
            listening = true
        }
        func stopListening() async {
            listening = false
            stops.append("close")
        }
        func stopListeningAfterTheRequest() async {
            listening = false
            stops.append("leave")
        }
        func setManualEndpointing(_ value: Bool) async {}
        nonisolated func emit(_ event: VoiceEvent) { continuation.yield(event) }
    }

    private final class ComingBox: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String] = []
        func add(_ text: String) { lock.withLock { values.append(text) } }
        var all: [String] { lock.withLock { values } }
    }

    private actor Coordinator: InvocationTurnCoordinating {
        nonisolated let coming = ComingBox()
        private(set) var turns: [String] = []
        private(set) var submitted: [String] = []
        private(set) var stops: [String] = []
        private(set) var judged: [String] = []
        private var holdsFirstTurn: Bool
        private var holdsSubmitted: Bool
        private var turnWaiting: CheckedContinuation<Void, Never>?
        private var submittedWaiting: CheckedContinuation<Void, Never>?

        init(holdFirstTurn: Bool = false, holdSubmitted: Bool = false) {
            holdsFirstTurn = holdFirstTurn
            holdsSubmitted = holdSubmitted
        }

        func runTurn(transcript: Transcript) async {
            turns.append(transcript.text)
            guard holdsFirstTurn else { return }
            holdsFirstTurn = false
            await withCheckedContinuation { turnWaiting = $0 }
        }
        func runSubmittedTurn(transcript: Transcript) async -> InvocationTurnEnding {
            submitted.append(transcript.text)
            guard holdsSubmitted else { return .finished }
            holdsSubmitted = false
            await withCheckedContinuation { submittedWaiting = $0 }
            return .finished
        }
        nonisolated func isComing(_ transcript: Transcript) { coming.add(transcript.text) }
        func stop(saidAt moment: Date, keepsMicrophone: Bool) async {
            stops.append(keepsMicrophone ? "open:voice" : "closed")
        }
        func interrupt() async { stops.append("closed") }
        func isFromThisComputer(_ transcript: Transcript) async -> Bool {
            judged.append(transcript.text)
            return false
        }
        func releaseTurn() { turnWaiting?.resume(); turnWaiting = nil }
        func releaseSubmitted() { submittedWaiting?.resume(); submittedWaiting = nil }
    }

    private final class Screen {
        var dismissals = 0
        var starts = 0
    }

    private struct Fixture {
        let voice = Voice()
        let coordinator: Coordinator
        let screen = Screen()
        let controller: InvocationPanelController
        let model: InvocationPanelModel

        @MainActor init(holdFirstTurn: Bool = false, holdSubmitted: Bool = false) {
            let coordinator = Coordinator(holdFirstTurn: holdFirstTurn, holdSubmitted: holdSubmitted)
            self.coordinator = coordinator
            let model = InvocationPanelModel()
            self.model = model
            let voice = self.voice, screen = self.screen
            controller = InvocationPanelController(
                model: model, voice: voice, coordinator: coordinator,
                idleTimeout: UnexercisedClocks.idleTimeout, audioLimit: .seconds(7_000),
                watchdogSleep: UnexercisedClocks.watchdogSleep,
                present: {}, dismiss: { screen.dismissals += 1 }, announce: { _ in },
                frontmostApplication: { "com.apple.finder" })
            let catalog = InstalledAppsCatalog(initialApps: [
                InstalledApp(displayName: "Terminal", bundleID: "com.apple.Terminal",
                             path: "/System/Applications/Utilities/Terminal.app"),
                InstalledApp(displayName: "Notas", bundleID: "com.apple.Notes",
                             path: "/System/Applications/Notes.app"),
            ])
            controller.configureLiveSpeech(
                fastPath: RoutingServices(registry: ProviderRegistry(), applications: catalog).fastPath,
                applicationNames: { ["Terminal", "Notas"] })
        }

        func transcript(_ text: String, final: Bool, pause: Bool = false,
                        soundWhileSaid: Bool? = nil, measured: MeasuredVoice? = nil) -> Transcript {
            let now = Date()
            var transcript = Transcript(id: UUID(), text: text, isFinal: final, locale: "pt-BR",
                                        startedAt: now, updatedAt: now, providerID: "test",
                                        origin: .wakePhrase, endsSegment: pause,
                                        soundWhileSaid: soundWhileSaid)
            transcript.measured = measured
            return transcript
        }
    }

    private func waitFor(_ condition: @MainActor () async -> Bool) async {
        await pollWhile(every: .milliseconds(10)) { await !condition() }
    }

    @Test func aKnownWindowRunsWhileTheRestIsStillBeingSaid() async {
        let f = Fixture()
        f.controller.open(mode: .voiceOnly)
        await waitFor { await f.voice.starts == 1 }
        f.voice.emit(.userSpeechStarted)
        f.voice.emit(.transcript(f.transcript("Abre o Terminal na direita e abre o Fulano na esquerda", final: false, pause: true)))
        await waitFor { await f.coordinator.turns.count == 1 }
        #expect(await f.coordinator.turns == ["Abre o Terminal na direita"])

        f.voice.emit(.transcript(f.transcript("Abre o Terminal na direita e abre o Fulano na esquerda.", final: true)))
        f.voice.emit(.endpointReached)
        await waitFor { await f.coordinator.turns.count == 2 }
        let last = await f.coordinator.turns.last
        #expect(last?.contains("Fulano") == true)
        #expect(last?.contains("Terminal") == false, "the part that ran is not asked again")
        await waitFor { f.screen.dismissals == 1 }
        #expect(f.screen.dismissals == 1)
        await f.controller.shutdown()
    }

    /// The window opened early and only the final brings its side; the order after it is still asked.
    @Test func aWindowThatOnlyGetsItsSideInTheFinalKeepsTheRest() async {
        let f = Fixture()
        f.controller.open(mode: .voiceOnly)
        await waitFor { await f.voice.starts == 1 }
        f.voice.emit(.userSpeechStarted)
        f.voice.emit(.transcript(f.transcript("Abre o Terminal na", final: false, pause: true)))
        await waitFor { await f.coordinator.turns.count == 1 }
        #expect(await f.coordinator.turns == ["Abre o Terminal"])

        f.voice.emit(.transcript(f.transcript("Abre o Terminal na direita e abre o Notas", final: true)))
        f.voice.emit(.endpointReached)
        await waitFor { await f.coordinator.turns.count >= 3 }
        let turns = await f.coordinator.turns
        #expect(turns.count == 3, "turns=\(turns)")
        #expect(turns.contains { $0.contains("Terminal") && $0.contains("direita") }, "turns=\(turns)")
        #expect(turns.last?.contains("Notas") == true, "turns=\(turns)")
        await waitFor { f.screen.dismissals == 1 }
        await f.controller.shutdown()
    }

    /// The final turns the scroll the other way and asks for an app after it: both run, in order.
    @Test func theScrollTheFinalTurnsAroundStillRunsWhatFollows() async {
        let f = Fixture()
        f.controller.open(mode: .voiceOnly)
        await waitFor { await f.voice.starts == 1 }
        f.voice.emit(.userSpeechStarted)
        f.voice.emit(.transcript(f.transcript("rola pra baixo", final: false, pause: true)))
        await waitFor { await f.coordinator.turns.count == 1 }
        #expect(await f.coordinator.turns == ["rola pra baixo"])

        f.voice.emit(.transcript(f.transcript("rola pra cima e abre o Notas", final: true)))
        f.voice.emit(.endpointReached)
        await waitFor { await f.coordinator.turns.count >= 4 }
        let turns = await f.coordinator.turns
        #expect(turns.count == 4, "turns=\(turns)")
        #expect(turns.filter { $0.contains("rola pra cima") }.count == 2, "turns=\(turns)")
        #expect(turns.last?.contains("Notas") == true, "turns=\(turns)")
        await waitFor { f.screen.dismissals == 1 }
        await f.controller.shutdown()
    }

    /// The name was called, but this Mac was playing sound: nobody measured the partial as somebody's, so nothing runs
    /// before the final.
    @Test func aPartialOverSoundWaitsForTheFinal() async {
        let f = Fixture()
        f.controller.open(mode: .voiceOnly)
        await waitFor { await f.voice.starts == 1 }
        var partial = f.transcript("Abre o Terminal na direita e abre o Fulano na esquerda", final: false, pause: true)
        partial.soundWhileSaid = true
        f.voice.emit(.userSpeechStarted)
        f.voice.emit(.transcript(partial))
        await waitFor { await f.coordinator.judged.count == 1 }
        #expect(await f.coordinator.turns.isEmpty)
        await f.controller.shutdown()
    }

    /// Called by name with nothing run while the person spoke: one normal submission, microphone closed, pill thinking,
    /// with and without sound, and with the measurement in doubt.
    @Test(arguments: [
        (true as Bool?, nil as MeasuredVoice?), (false as Bool?, nil as MeasuredVoice?),
        (true as Bool?, .partly as MeasuredVoice?), (true as Bool?, .mixed as MeasuredVoice?),
    ])
    func aCallByNameWithoutEarlyActionSubmitsOnce(soundWhileSaid: Bool?, measured: MeasuredVoice?) async {
        let f = Fixture(holdSubmitted: true)
        f.controller.open(mode: .voiceOnly)
        await waitFor { await f.voice.starts == 1 }
        f.voice.emit(.userSpeechStarted)
        f.voice.emit(.transcript(f.transcript("abre o Terminal", final: true, soundWhileSaid: soundWhileSaid, measured: measured)))
        f.voice.emit(.endpointReached)
        await waitFor { await f.coordinator.submitted.count == 1 }
        await waitFor { await f.voice.isListeningNow == false }
        #expect(await f.coordinator.turns.isEmpty)
        #expect(await f.coordinator.submitted == ["abre o Terminal"])
        #expect(f.coordinator.coming.all == ["abre o Terminal"])
        #expect(await f.voice.isListeningNow == false)
        #expect(await f.voice.stops.contains("leave"))
        #expect(f.model.phase == .submitting)
        await f.coordinator.releaseSubmitted()
        await waitFor { f.screen.dismissals == 1 }
        #expect(await f.coordinator.submitted.count == 1)
        await f.controller.shutdown()
    }

    /// The first part ran; then this Mac played sound and the final came with nobody measuring who spoke: the rest still
    /// goes once, and the pill thinks while it does.
    @Test func theRestAfterAnEarlyPartRunsOnceWithSound() async {
        let f = Fixture()
        f.controller.open(mode: .voiceOnly)
        await waitFor { await f.voice.starts == 1 }
        f.voice.emit(.userSpeechStarted)
        f.voice.emit(.transcript(f.transcript("Abre o Terminal na direita e abre o Fulano na esquerda", final: false, pause: true)))
        await waitFor { await f.coordinator.turns.count == 1 }
        #expect(await f.coordinator.turns == ["Abre o Terminal na direita"])
        f.voice.emit(.transcript(f.transcript("Abre o Terminal na direita e abre o Fulano na esquerda.", final: true,
                                              soundWhileSaid: true)))
        f.voice.emit(.endpointReached)
        await waitFor { await f.coordinator.turns.count == 2 }
        let turns = await f.coordinator.turns
        #expect(turns.count == 2)
        #expect(turns.last?.contains("Fulano") == true)
        #expect(turns.last?.contains("Terminal") == false, "the part that ran is not asked again")
        #expect(await f.coordinator.submitted.isEmpty)
        await waitFor { f.screen.dismissals == 1 }
        #expect(await f.coordinator.turns.count == 2, "the rest runs once")
        await f.controller.shutdown()
    }

    /// Called by name with this Mac playing sound, "para" in the middle of the speech still stops the running request.
    @Test func aStopByNameWithSoundStillStops() async {
        let f = Fixture(holdFirstTurn: true)
        f.controller.open(mode: .voiceOnly)
        await waitFor { await f.voice.starts == 1 }
        f.voice.emit(.userSpeechStarted)
        f.voice.emit(.transcript(f.transcript("rola pra baixo", final: false, pause: true)))
        await waitFor { await f.coordinator.turns.count == 1 }
        f.voice.emit(.transcript(f.transcript("rola pra baixo, para", final: false, pause: true, soundWhileSaid: true)))
        await waitFor { await f.coordinator.stops.isEmpty == false }
        #expect(await f.coordinator.stops == ["open:voice"])
        await f.coordinator.releaseTurn()
        await f.controller.shutdown()
        #expect(await f.coordinator.turns.first == "rola pra baixo")
    }

    /// Escape in the middle, with the first part already done: the rest never runs and the pill closes.
    @Test func escapeAfterAnEarlyPartDropsTheRest() async {
        let f = Fixture()
        f.controller.open(mode: .voiceOnly)
        await waitFor { await f.voice.starts == 1 }
        f.voice.emit(.userSpeechStarted)
        f.voice.emit(.transcript(f.transcript("Abre o Terminal na direita e abre o Fulano na esquerda", final: false, pause: true)))
        await waitFor { await f.coordinator.turns.count == 1 }
        f.controller.cancel()
        await waitFor { f.screen.dismissals == 1 }
        await f.controller.shutdown()
        #expect(await f.coordinator.turns.count == 1)
        #expect(await f.coordinator.submitted.isEmpty)
        #expect(f.screen.dismissals == 1)
    }

}
