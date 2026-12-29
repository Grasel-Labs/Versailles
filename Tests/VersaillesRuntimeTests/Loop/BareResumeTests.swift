import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

/// "Continua" and "toca", said alone, go on with what is stopped, and never open an application to do it.
@Suite("Going on, said alone", .timeLimit(.minutes(5)))
struct BareResumeTests {
    @Test("the stopped video plays by its own button", arguments: VideoBrowser.all)
    func plays(browser: VideoBrowser) async {
        for text in ["continua", "toca", "continue"] {
            let did = await VideoSession.say(text, .init(browser: browser, second: 60, plays: false, alwaysSaysPlay: true, saysItIsDown: true))
            #expect(did.done == ["video-play"] && did.plays && did.errors.isEmpty && did.asked == 0, "\(text) \(did)")
        }
    }

    @Test("one that plays already is left alone", arguments: VideoBrowser.all)
    func leftAlone(browser: VideoBrowser) async {
        let did = await VideoSession.say("continua", .init(browser: browser, second: 60, plays: true))
        #expect(did.done.isEmpty && did.plays && did.errors.isEmpty && did.lines.contains { $0.contains("actions=[answer]") }, "\(did)")
    }

    private static let blank = AccessibilitySnapshot(
        app: AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 101), windowTitle: "Página",
        elements: [ScreenElement(id: ElementID(rawValue: "window"), role: .window, rawRole: "AXWindow", frame: Rect(x: 0, y: 0, width: 900, height: 600), depth: 0),
                   ScreenElement(id: ElementID(rawValue: "web"), role: .other, rawRole: "AXWebArea", frame: Rect(x: 0, y: 80, width: 900, height: 520), depth: 1),
                   ScreenElement(id: ElementID(rawValue: "text"), role: .staticText, rawRole: "AXStaticText", value: "Olá", frame: Rect(x: 10, y: 100, width: 80, height: 20),
                                 depth: 2)],
        capturedAt: Date(timeIntervalSince1970: 0))

    private func route(_ text: String, sound: Bool?, player: OpenPlayer? = nil) async throws
        -> (keys: [Action], said: String?, asksThePlayer: Bool) {
        var context = RouterSessionContext(sessionOpen: true, audioPlaying: sound)
        context.openPlayer = player
        let decision = try await TurnRouterEngine().route(
            transcript: LoopTestFixtures.transcript(text), snapshot: Self.blank, screenImage: nil,
            context: context, speculated: nil)
        switch decision {
        case let .steps(steps, _, _): return (steps.map(\.action), nil, steps.contains(where: \.resumesAPlayer))
        case let .planned(stream, _):
            for try await step in stream {
                if case let .control(.answer(answer)) = step { return ([], answer.text, false) }
            }
            return ([], nil, false)
        default: return ([], nil, false)
        }
    }

    /// The person expects an open player that is stopped to go on.
    @Test(arguments: [(OpenPlayer.stopped, false), (.stopped, nil)] as [(OpenPlayer, Bool?)])
    func anOpenPlayerGoesOn(player: OpenPlayer, sound: Bool?) async throws {
        for text in ["continua", "toca"] {
            let did = try await route(text, sound: sound, player: player)
            #expect(did.keys == [ScreenIntentResolver.mediaKey] && did.asksThePlayer, "\(text) \(did)")
        }
    }

    /// The key toggles, so it never goes where something plays, or may play.
    @Test(arguments: [(OpenPlayer.playing, false), (.open, true), (.stopped, true)] as [(OpenPlayer, Bool)])
    func whatPlaysIsLeftAlone(player: OpenPlayer, sound: Bool) async throws {
        let did = try await route("continua", sound: sound, player: player)
        #expect(did.keys.isEmpty && did.said == SpokenMessages.alreadyPlaying(), "\(did)")
    }

    @Test(arguments: [false, nil] as [Bool?])
    func aPlayerThatCannotBeHeardOfGetsNoKey(sound: Bool?) async throws {
        let did = try await route("continua", sound: sound, player: .open)
        #expect(did.keys.isEmpty && did.said == SpokenMessages.pauseUnknown(), "\(did)")
    }

    /// As on a screen with no video: whoever reads it decides, for the play key would open the music application.
    @Test(arguments: ["continua", "toca"], [false, nil] as [Bool?])
    func withNothingKnownToBePausedItIsForTheModel(text: String, sound: Bool?) async throws {
        var context = RouterSessionContext(sessionOpen: true, audioPlaying: sound)
        context.openPlayer = nil
        let decision = try await TurnRouterEngine().route(
            transcript: LoopTestFixtures.transcript(text), snapshot: Self.blank, screenImage: nil, context: context, speculated: nil)
        // No model is given to this router: what is left for one is not decided.
        guard case .unableToDecide = decision else { Issue.record("\(text) \(decision)"); return }
    }

    @Test(arguments: ["continua", "toca"])
    func anExpiredPauseGivesAnAnswer(text: String) async throws {
        var context = RouterSessionContext(sessionOpen: true, audioPlaying: false)
        context.mediaKeyPause = MediaKeyPause(programs: [7]) { _ in false }
        let decision = try await TurnRouterEngine().route(
            transcript: LoopTestFixtures.transcript(text), snapshot: Self.blank, screenImage: nil, context: context, speculated: nil)
        guard case let .planned(stream, _) = decision else { Issue.record("\(decision)"); return }
        var said: String?
        for try await step in stream {
            if case let .control(.answer(answer)) = step { said = answer.text }
        }
        #expect(said == SpokenMessages.pauseUnknown())
    }

    /// With no video in sight, a button that plays or goes on may be what the word asks for.
    @Test(arguments: [("continua", "Reproduzir"), ("continue", "Continue"), ("toca", "Play")])
    func aButtonOfTheScreenIsLeftToTheModel(text: String, button: String) async throws {
        var screen = Self.blank
        screen.elements.append(ScreenElement(id: ElementID(rawValue: "button"), role: .button, rawRole: "AXButton", label: button,
                                             frame: Rect(x: 10, y: 140, width: 80, height: 30), actions: ["AXPress"], depth: 2))
        var context = RouterSessionContext(sessionOpen: true, audioPlaying: false)
        context.openPlayer = .open
        let decision = try await TurnRouterEngine().route(
            transcript: LoopTestFixtures.transcript(text), snapshot: screen, screenImage: nil, context: context, speculated: nil)
        guard case .unableToDecide = decision else {
            Issue.record("\(text) was decided with \(button) there: \(decision)")
            return
        }
    }

    /// A stopped player that is told to play needs no key: the key might go to the video of a page.
    @Test(arguments: [PlayResult.started, .alreadyPlaying, .failed, .unavailable])
    func thePlayerIsAskedWithoutAKey(answers: PlayResult) async {
        let input = FakeInputDriver()
        let executor = ActionExecutor(input: input, applications: FakeApplicationController(runningApplications: [Self.blank.app]), accessibility: FakeAccessibilityReader(snapshots: [Self.blank], frontmost: Self.blank.app),
                                      players: Players(answers: answers))
        var step = ActionStep(id: UUID(), action: ScreenIntentResolver.mediaKey, origin: .fastPath)
        step.resumesAPlayer = true
        var page = Self.blank.elements[1]
        page.app = Self.blank.app
        let did = await executor.execute(step, approvedTarget: page)
        #expect((did == .success) == (answers == .started || answers == .alreadyPlaying) && input.recordedPrimitives().isEmpty, "\(input.recordedPrimitives())")
    }

    private struct Players: PlayerTelling {
        let answers: PlayResult
        func openPlayer() async -> OpenPlayer? { .stopped }
        func play() async -> PlayResult { answers }
    }

    /// The whole loop: "pausa a música" presses the key, and the same browser is still open.
    @Test func afterTheSoundWasPaused() async {
        let key = [ScreenIntentResolver.mediaKey]
        let browser = FakeApplicationController(runningApplications: [Self.blank.app])
        for (first, sound) in [("pausa a música", true), ("aumenta o volume", false)] {
            let pressed = await Self.said([first, "continua"], sound: sound, applications: browser)
            #expect(pressed.filter { key.contains($0) }.count == (sound ? 2 : 0), "\(first) \(pressed)")
        }
    }

    /// The whole loop reads the programs that are open: with no player among them no key goes, or the music application would open.
    @Test(arguments: [("com.spotify.client", false, 0), ("com.tidal.desktop", false, 0), ("com.apple.Safari", false, 0),
                      ("com.spotify.client", true, 0)])
    func theOpenProgramsSayWhetherAPlayerIsThere(program: String, sound: Bool, keys: Int) async {
        let open = FakeApplicationController(runningApplications: [AppRef(bundleID: program, name: "X", pid: 7)])
        let pressed = await Self.said(["continua"], sound: sound, applications: open)
        #expect(pressed.filter { $0 == ScreenIntentResolver.mediaKey }.count == keys, "\(program) \(pressed)")
    }

    private actor Speakers: MediaPlaybackProbing {
        var playing: Bool
        init(_ playing: Bool) { self.playing = playing }
        func toggle() { playing.toggle() }
        func isAudioPlaying() -> Bool? { playing }
        func isAnySoundPlaying() -> Bool? { playing }
    }

    private static func said(_ texts: [String], sound: Bool, applications: (any ApplicationController)? = nil) async -> [Action] {
        let engine = TurnRouterEngine(), speakers = Speakers(sound)
        let harness = LoopTestHarness(
            observer: FakeObserver(snapshot: blank),
            router: FakeTurnRouter(routeHandler: { try await engine.route(transcript: $0, context: $1) }),
            executor: FakeStepExecutor(customHandler: { step in
                if step.action == ScreenIntentResolver.mediaKey { await speakers.toggle() }
                return ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
            }),
            mediaPlayback: speakers, applications: applications)
        for text in texts { await harness.coordinator.runTurn(transcript: LoopTestFixtures.asked(text)) }
        let pressed = await harness.executor.executedSteps.map(\.action)
        await harness.coordinator.stop()
        return pressed
    }
}
