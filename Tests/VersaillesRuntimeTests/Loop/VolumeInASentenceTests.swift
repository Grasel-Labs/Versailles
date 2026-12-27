import Foundation
import Testing
import Foundation
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesCore
@testable import VersaillesRuntime

/// The volume and another order in one sentence: the first runs while the person still speaks.
@Suite("Volume with another order in the same sentence", .timeLimit(.minutes(5)))
struct VolumeInASentenceTests {
    private actor Done {
        var volume: [Int] = [], opened: [String] = []
        func set(_ value: Int) -> SettingResult {
            volume.append(value)
            return .changed
        }
        func open(_ name: String) { opened.append(name) }
    }

    static func speech(_ text: String, isFinal: Bool, locale: String) -> Transcript {
        let now = Date()
        return Transcript(id: UUID(), text: text, isFinal: isFinal, locale: locale, startedAt: now, updatedAt: now,
                          providerID: "test", origin: .shortcut)
    }

    /// Each way the sentence reaches the session, as the app hands it over. `early` of the first turns ran with the person
    /// still speaking.
    static func readings(of sentence: String, locale: String) -> [(how: String, early: Int, turns: [(isClause: Bool, said: Transcript)])] {
        func turns(_ requests: [LiveSpeechRequest]) -> [(Bool, Transcript)] {
            requests.compactMap {
                switch $0.kind {
                case let .clauseTurn(order): (true, order)
                case let .immediate(order), let .finalTurn(order): (false, order)
                default: nil
                }
            }
        }
        var all: [(String, Int, [(Bool, Transcript)])] = [("whole", 0, [(false, speech(sentence, isFinal: true, locale: locale))])]
        let pieces = ReadInPiecesTests.pieces(of: sentence)
        for cuts in [pieces] + pieces.map({ [$0] }) {
            var live = LiveSpeechCoordinator(fastPath: FastPathEngine(appResolver: ReadInPiecesTests.Installed()),
                                             applicationNames: { ReadInPiecesTests.Installed.names })
            let early = turns(cuts.flatMap { live.atThePause(speech($0, isFinal: false, locale: locale)) })
            all.append(("held at \(cuts)", early.count, early + turns(live.ingest(speech(sentence, isFinal: true, locale: locale)))))
        }
        let called = ReadInPiecesTests.whileSaid(sentence, pieces: pieces, locale: locale)
        all.append(("called, while said", called.count - 1, called.map { (false, speech($0, isFinal: true, locale: locale)) }))
        return all
    }

    @Test(arguments: [
        ("volume em 50, e abre o Safari", "pt-BR"), ("volume em 50 e abre o Safari", "pt-BR"),
        ("põe o volume em 50 e abre o Safari", "pt-BR"), ("abre o Safari e põe o volume em 50", "pt-BR"),
        ("set the volume to 50, and open Safari", "en-US"), ("set the volume to 50 and open Safari", "en-US"),
        ("open Safari and set the volume to 50", "en-US"),
        // A name that is a site too: only the list of installed apps tells which.
        ("abre o GitHub e põe o volume em 50", "pt-BR"),
    ])
    func bothAreDoneAndNothingIsSaid(_ sentence: String, _ locale: String) async {
        for reading in Self.readings(of: sentence, locale: locale) {
            let done = Done(), voice = FakeVoiceIO()
            let session = SessionCoordinator(dependencies: .init(
                router: InvokedRouter(engine: TurnRouterEngine(fastPath: FastPathEngine(appResolver: ReadInPiecesTests.Installed(), system: .mac), settings: [.volume]),
                                      agent: AgentProcessIdentity(), isOfOnePress: true, log: { _ in }),
                controls: SystemControls(setVolume: { await done.set($0) }),
                gate: SafetyStepGate(),
                executor: FakeStepExecutor { step in
                    if case let .openApplication(name) = step.action { await done.open(name) }
                    return ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
                },
                observer: FakeObserver(), voice: voice, overlay: LoopFakeOverlay(), journal: ActionJournal(), eventBus: EventBus()),
                applicationResolver: ReadInPiecesTests.Installed())
            for turn in reading.turns {
                if turn.isClause { await session.runClauseTurn(transcript: turn.said) } else { await session.runTurn(transcript: turn.said) }
            }
            await session.stop()
            let ran = "\(reading.how): \(reading.turns.map(\.said.text))"
            #expect(await done.volume == [50], "\(ran)")
            // The whole sentence may come after its beginning ran: bringing the app again does no harm.
            #expect(Set(await done.opened) == [sentence.contains("GitHub") ? "GitHub" : "Safari"], "\(ran)")
            #expect(await voice.spokenTexts == [], "\(ran)")
        }
    }

    @Test(arguments: [
        ("ativa o modo escuro e abre o Safari", false), ("turn on dark mode and open Safari", false),
        ("abre o Safari e ativa o modo escuro", true), ("open Safari and turn on dark mode", true),
    ])
    func anAppearanceAlreadySetStillOpensTheApp(_ sentence: String, _ isLast: Bool) async {
        let apps = ReadInPiecesTests.Installed(), executor = FakeStepExecutor(), voice = FakeVoiceIO()
        let engine = TurnRouterEngine(fastPath: FastPathEngine(appResolver: apps, system: .mac), settings: [.darkMode])
        let session = SessionCoordinator(dependencies: .init(
            router: InvokedRouter(engine: engine, agent: AgentProcessIdentity(), isOfOnePress: true, log: { _ in }),
            controls: SystemControls(setDarkMode: { _ in .already }), gate: SafetyStepGate(), executor: executor,
            observer: FakeObserver(), voice: voice, overlay: LoopFakeOverlay(), journal: ActionJournal(), eventBus: EventBus()),
            applicationResolver: apps)
        await session.runTurn(transcript: LoopTestFixtures.asked(sentence))
        await session.stop()
        #expect(await executor.executedSteps.map(\.action) == [.openApplication(name: "Safari")])
        #expect(await voice.spokenTexts == (isLast ? [SpokenMessages.alreadySo()] : []))
    }
}
