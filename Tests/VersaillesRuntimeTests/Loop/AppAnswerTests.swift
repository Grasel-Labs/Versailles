import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime

/// What the app wrote itself is never held against the screen or read as an offer: only a model's words are. In Portuguese, "Não consegui
/// confirmar…" looked like a refusal with an offer to confirm, and the model was told to do it: that pressed play on a playing video.
@Suite("The app's own words are not doubted")
struct AppAnswerTests {
    @Test(arguments: VideoBrowser.all, [("pt-BR", "Não consegui confirmar se está pausado."), ("en-US", "I couldn't tell if it was paused.")])
    func continuaOverADoubtPressesNothingAndSaysSo(browser: VideoBrowser, language: (code: String, said: String)) async {
        for muted in [false, true] {
            let page = VideoStand.Page(browser: browser, second: 60, alwaysSaysPlay: true, barStaysOld: true, muted: muted, offersSound: muted)
            let did = await VideoSession.say("continua", page, languages: [language.code])
            #expect(did.done.isEmpty && did.plays && did.errors.isEmpty, "\(did.done) \(did.errors)")
            // The route alone: no round after it.
            #expect(did.asked == 1, "\(did.lines)")
            #expect(did.answers == [language.said] && did.spoken == [language.said], "\(did.answers) \(did.spoken)")
            #expect(!did.lines.contains { $0.contains("doubted") }, "\(did.lines)")
        }
    }

    /// Words a model would be doubted for, each caught by another rule.
    struct Case: Sendable, CustomTestStringConvertible {
        let request, words: String
        var refuses = false
        var testDescription: String { "\(request): \(words)" }
    }

    static let cases = [
        // An offer to "confirmar" after "não consegui".
        Case(request: "continua", words: "Não consegui confirmar se está pausado."),
        // The same shape in English.
        Case(request: "continua", words: "I can't tell. Should I try again?"),
        // A refusal that sends the person to do it.
        Case(request: "continua", words: "Não vejo isso aqui. Role a página."),
        Case(request: "continue", words: "I can't see it here. Scroll down the page."),
        // A refusal about what is on the screen.
        Case(request: "continua", words: "Não achei isso na tela.", refuses: true),
        Case(request: "continue", words: "I couldn't find that on the screen.", refuses: true),
    ]

    private func log(_ step: PlannedStep, _ request: String) async -> [String] {
        let lines = VideoSession.Lines()
        let harness = LoopTestHarness(router: FakeTurnRouter { _, _ in .planner(stream: makePlannedStream([step])) },
                                      diagnostics: { lines.add($0) })
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.asked(request))
        _ = await waitUntil { await harness.coordinator.state == .idle }
        await harness.coordinator.stop()
        return lines.all
    }

    @Test(arguments: cases)
    func onlyAModelsWordsAreDoubted(_ told: Case) async {
        let model = told.refuses ? PlannerControl.cannot(told.words) : .answer(PlannerAnswer(text: told.words))
        let doubted = await log(.control(model), told.request)
        #expect(doubted.contains { $0.contains("doubted") }, "\(doubted)")
        let own = await log(PlannedStep.control(model).writtenByTheApp, told.request)
        #expect(!own.contains { $0.contains("doubted") }, "\(own)")
    }

    /// The model tried the web for what is the person's own, and is answered that it was not found. What is asked was to copy it,
    /// and nothing was copied: the model still gets its one more round, to find it on the screen.
    @Test(arguments: ["copia o que a Ana me mandou", "copy what Sam sent me"])
    func aSearchKeptOffTheWebStillGetsTheRound(_ said: String) async throws {
        let page = try #require(SearchSites.webSearchPage(for: "contrato"))
        let search = PlannedStep.action(LoopTestFixtures.step(.openURL(page), origin: .planner))
        let lines = VideoSession.Lines()
        let harness = LoopTestHarness(
            router: FakeTurnRouter { _, _ in .planner(stream: UncertainAnswer.searched(makePlannedStream([search]), for: said, generation: 1)) },
            diagnostics: { lines.add($0) }, clipboardChanges: { 0 })
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.asked(said))
        _ = await waitUntil { await harness.coordinator.state == .idle }
        await harness.coordinator.stop()
        #expect(lines.all.contains { $0.contains("end doubted reason=nothing-copied") }, "\(lines.all)")
        #expect(await harness.executor.executedSteps.isEmpty)
    }

    /// One request read through what the app puts in the place of what the model wrote, and what the loop said of it.
    private func swapped(_ step: PlannedStep, _ said: String, isCopied: Bool = false) async throws -> (first: PlannedStep?, log: [String], answers: [String]) {
        var first: PlannedStep?
        for try await read in UncertainAnswer.searched(makePlannedStream([step]), for: said, generation: 1) where first == nil { first = read }
        let lines = VideoSession.Lines(), reads = VideoSession.Lines()
        let harness = LoopTestHarness(
            router: FakeTurnRouter { _, _ in .planner(stream: UncertainAnswer.searched(makePlannedStream([step]), for: said, generation: 1)) },
            diagnostics: { lines.add($0) }, // Changed by the time it is looked at again, when something was copied.
            clipboardChanges: { reads.add(""); return isCopied ? reads.all.count : 0 })
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.asked(said))
        _ = await waitUntil { await harness.coordinator.state == .idle }
        let answers = await harness.overlay.answers.map(\.text)
        await harness.coordinator.stop()
        return (first, lines.all, answers)
    }

    private static let refusals = [
        ("copia o que a Ana me mandou", "Não consigo ver a mensagem."), ("copy what Sam sent me", "I can't see the message."),
        ("copia a mensagem da Ana", "Não consigo ver a mensagem."), ("copy the message from Sam", "I can't see the message."),
    ]

    /// The sentence is the app's, and nothing was copied all the same.
    @Test(arguments: refusals)
    func aRefusalSwappedForTheAppsSentenceStillChecksTheCopy(_ said: String, _ refusal: String) async throws {
        let (first, log, _) = try await swapped(.control(.answer(PlannerAnswer(text: refusal))), said)
        #expect(first == .control(.answer(PlannerAnswer(text: SpokenMessages.notFoundOnTheScreen(), byTheApp: true))), "\(String(describing: first))")
        #expect(log.contains { $0.contains("end doubted reason=nothing-copied") }, "\(log)")
    }

    /// The same where a search for words that only point is answered as not understood.
    @Test(arguments: [("copia a idade dele", "idade dele"), ("copy his age", "his age")])
    func aLooseSearchSwappedForTheAppsSentenceStillChecksTheCopy(_ said: String, _ words: String) async throws {
        let page = try #require(SearchSites.webSearchPage(for: words))
        let (first, log, _) = try await swapped(.action(LoopTestFixtures.step(.openURL(page), origin: .planner)), said)
        #expect(first == .control(.appCannot(SpokenMessages.requestNotUnderstood(heard: said))), "\(String(describing: first))")
        #expect(log.contains { $0.contains("end doubted reason=nothing-copied") }, "\(log)")
    }

    /// Something was copied, or nothing was to be: the app's sentence ends the request.
    @Test(arguments: [("copia o que a Ana me mandou", true), ("copy what Sam sent me", true), ("o que a Ana me mandou?", false),
                      ("what did Sam send me?", false)])
    func theAppsSentenceEndsWhatLeftNothingUndone(_ said: String, _ isCopied: Bool) async throws {
        let (first, log, answers) = try await swapped(.control(.answer(PlannerAnswer(text: "Não consigo ver a mensagem."))), said, isCopied: isCopied)
        let expected = SpokenMessages.notFoundOnTheScreen()
        #expect(first == .control(.answer(PlannerAnswer(text: expected, byTheApp: true))), "\(String(describing: first))")
        #expect(answers.last == expected, "\(answers)")
        #expect(!log.contains { $0.contains("doubted") }, "\(log)")
    }

    /// A sum asked with the calculator in front is worked out by the app, and its display still shows another number.
    @Test(arguments: ["quanto é 12 vezes 8?", "what is 12 times 8?"])
    func aSumOfTheAppStandsOverTheCalculator(_ said: String) async {
        let calculator = MacInFront.calculator(AppRef(bundleID: "com.apple.calculator", name: "Calculadora", pid: 7), [], result: "160", before: "160")
        let engine = TurnRouterEngine(), lines = VideoSession.Lines()
        let harness = LoopTestHarness(
            observer: FakeObserver(snapshot: calculator),
            router: FakeTurnRouter(routeHandler: { try await engine.route(transcript: $0, context: $1) }),
            diagnostics: { lines.add($0) })
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.asked(said))
        _ = await waitUntil { await harness.coordinator.state == .idle }
        #expect(await harness.overlay.answers.last?.text.contains("96") == true, "\(lines.all)")
        #expect(!lines.all.contains { $0.contains("doubted") }, "\(lines.all)")
        #expect(await harness.executor.executedSteps.isEmpty)
        await harness.coordinator.stop()
    }
}
