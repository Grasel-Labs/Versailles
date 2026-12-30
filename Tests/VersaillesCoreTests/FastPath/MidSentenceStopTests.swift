import Foundation
import Testing
@testable import VersaillesCore

private struct MidStopCatalog: FastPathApplicationResolving {
    static let apps: [String] = [
        "Terminal", "Notas", "Notes", "Safari", "Chrome", "Mail", "Calculadora",
    ]

    func resolveApplication(named name: String) -> FastPathApplication? { resolveExactApplication(named: name) }
    func resolveExactApplication(named name: String) -> FastPathApplication? {
        Self.apps.first { TextNormalizer.normalize($0) == TextNormalizer.normalize(name) }
            .map { FastPathApplication(displayName: $0, bundleID: "com.example.\(TextNormalizer.normalize($0))") }
    }
    func isApplicationNameContinued(_ name: String) -> Bool? {
        Self.apps.contains { TextNormalizer.normalize($0).hasPrefix(TextNormalizer.normalize(name) + " ") }
    }
    func isApplicationRunning(bundleID: String) -> Bool? { false }
}

@Suite("Mid-sentence stop before an imperative")
struct MidSentenceStopTests {
    private let engine = FastPathEngine(appResolver: MidStopCatalog())

    private final class TestClock: @unchecked Sendable { var instant = ContinuousClock.now }

    private func transcript(_ text: String, locale: String = "pt-BR", final: Bool = false) -> Transcript {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        return Transcript(id: UUID(), text: text, isFinal: final, locale: locale,
                          startedAt: now, updatedAt: now, providerID: "apple")
    }

    private func makeCoordinator() -> (LiveSpeechCoordinator, @Sendable (Duration) -> Void) {
        let clock = TestClock()
        let coordinator = LiveSpeechCoordinator(
            fastPath: engine,
            applicationNames: { MidStopCatalog.apps },
            now: { clock.instant }
        )
        return (coordinator, { clock.instant += $0 })
    }

    private func growing(_ text: String) -> [String] {
        let words = text.split(separator: " ")
        return (1...words.count).map { words.prefix($0).joined(separator: " ") }
    }

    private func speak(_ partials: [String], locale: String = "pt-BR", into coordinator: inout LiveSpeechCoordinator,
                       advance: @Sendable (Duration) -> Void) -> [LiveSpeechRequest] {
        var requests: [LiveSpeechRequest] = []
        for partial in partials {
            requests += coordinator.ingest(transcript(partial, locale: locale))
            advance(LiveSpeechSegmenter.stabilityDelay)
            requests += coordinator.poll()
        }
        advance(LiveSpeechSegmenter.pauseDelay)
        requests += coordinator.poll()
        return requests
    }

    // MARK: - Linguistic rule

    @Test("the observed sentence and similar phrases stop at para/stop before an imperative", arguments: [
        ("abre o terminal na direita para abre o bloco de notas na esquerda.", "para", "abre o bloco de notas na esquerda."),
        ("abre o Safari para fecha a janela", "para", "fecha a janela"),
        ("abre o Terminal na direita para coloca o bloco de notas na esquerda.", "para", "coloca o bloco de notas na esquerda."),
        ("rola pra baixo para minimiza a janela", "para", "minimiza a janela"),
        ("abre o Notas para cria uma nova nota", "para", "cria uma nova nota"),
        ("clica no botão para rola pra cima", "para", "rola pra cima"),
        ("abre o Safari para aumenta o volume", "para", "aumenta o volume"),
        ("abre o Safari pare abre o Notas", "pare", "abre o Notas"),
        ("open Terminal on the right stop open Notes", "stop", "open Notes"),
        ("scroll down stop close Safari", "stop", "close Safari"),
        ("abre o Terminal na direita para para abre o bloco de notas", "para para", "abre o bloco de notas"),
        ("abre o Safari pare pare abre o Notas", "pare pare", "abre o Notas"),
        ("abre o Terminal na direita para para para abre o bloco de notas", "para para para", "abre o bloco de notas"),
    ])
    func splitsMidSentenceStop(text: String, expectedStop: String, expectedAfter: String) {
        let split = StopPhrases.splitMidSentenceStop(text, apps: MidStopCatalog())
        #expect(split?.stop == expectedStop, "\(text): \(String(describing: split))")
        #expect(split?.after == expectedAfter, "\(text): \(String(describing: split))")
    }

    @Test("prepositions, directions, quotes, negations, and dictated text never stop", arguments: [
        "abre o Safari para ver o jogo",
        "abre o Notas para mim",
        "manda isso para Ana abre aspas bom dia",
        "vai para a direita",
        "coloca o Safari para a direita",
        "abre o Safari para abrir o Gmail",
        "abre o Notas para escrever uma lista",
        "manda um email para o João",
        "abre o Safari para pesquisa",
        "abre o Safari para compra",
        "escreve vai para abre a porta",
        "digita abre o Terminal na direita para abre o bloco de notas",
        "abre o vídeo \"para abre a porta\"",
        "abre o Safari para o João",
        "stop the music",
        "go to the bus stop",
        "abre o Safari não para abre o Notas",
        "abre o Terminal na direita para traz",
        "abre o Safari para ve o jogo",
        "abre o Safari para",
    ])
    func doesNotSplitNonStops(text: String) {
        #expect(StopPhrases.splitMidSentenceStop(text, apps: MidStopCatalog()) == nil, "\(text)")
    }

    @Test("isStopBeforeImperative recognizes Portuguese and English imperatives without matching infinitives or nouns")
    func imperativePredicate() {
        #expect(StopPhrases.isStopBeforeImperative(in: ["direita", "para", "abre"], at: 1))
        #expect(StopPhrases.isStopBeforeImperative(in: ["safari", "para", "fecha"], at: 1))
        #expect(StopPhrases.isStopBeforeImperative(in: ["safari", "para", "coloca"], at: 1))
        #expect(StopPhrases.isStopBeforeImperative(in: ["right", "stop", "open"], at: 1))
        #expect(!StopPhrases.isStopBeforeImperative(in: ["safari", "para", "ver"], at: 1))
        #expect(!StopPhrases.isStopBeforeImperative(in: ["safari", "para", "abrir"], at: 1))
        #expect(!StopPhrases.isStopBeforeImperative(in: ["notas", "para", "mim"], at: 1))
        #expect(!StopPhrases.isStopBeforeImperative(in: ["vai", "para", "a"], at: 1))
        #expect(!StopPhrases.isStopBeforeImperative(in: ["safari", "para"], at: 1))
    }

    // MARK: - Live speech segmentation and coordination

    @Test("growing partials emit a stop mid-sentence without taking back what already finished")
    func growingPartialsStopMidSentence() {
        let sentence = "abre o terminal na direita para abre o bloco de notas na esquerda."
        var (coordinator, advance) = makeCoordinator()
        let during = speak(growing(sentence), into: &coordinator, advance: advance)
        let stopIndex = during.firstIndex { if case .stop = $0.kind { true } else { false } }
        #expect(stopIndex != nil, "expected mid-sentence stop in \(during)")
        #expect(!during.contains { if case .takeBack = $0.kind { true } else { false } }, "must not undo finished actions")
        if let stopIndex, case let .stop(stopped) = during[stopIndex].kind {
            #expect(stopped.text == "para")
        }
        let final = coordinator.ingest(transcript(sentence, final: true))
        let all = during + final
        let hasAfter = all.contains {
            switch $0.kind {
            case let .immediate(t), let .clauseTurn(t), let .finalTurn(t):
                t.text.lowercased().contains("abre o bloco de notas na esquerda")
            default:
                false
            }
        }
        #expect(hasAfter, "expected request after stop in \(all)")
    }

    @Test("a full unpunctuated utterance arriving at once still splits before para and before abre")
    func segmenterSplitsWholeSentenceWithoutCommas() {
        var segmenter = LiveSpeechSegmenter(apps: MidStopCatalog())
        let result = segmenter.ingest("abre o terminal na direita para abre o bloco de notas na esquerda.")
        #expect(result.ready.map(\.words) == [
            ["abre", "o", "terminal", "na", "direita"],
            ["para"],
        ])
        #expect(LiveSpeechTokens(result.remaining).words == ["abre", "o", "bloco", "de", "notas", "na", "esquerda"])
    }

    @Test("consecutive para/pare stops join into one stop in partials and final")
    func consecutiveStopsJoin() {
        let sentence = "abre o terminal na direita para para abre o bloco de notas"
        #expect(StopPhrases.splitMidSentenceStop(sentence, apps: MidStopCatalog())?.stop == "para para")
        #expect(StopPhrases.splitMidSentenceStop(sentence, apps: MidStopCatalog())?.after == "abre o bloco de notas")
        var segmenter = LiveSpeechSegmenter(apps: MidStopCatalog())
        let partial = segmenter.ingest(sentence)
        #expect(partial.ready.map(\.words) == [
            ["abre", "o", "terminal", "na", "direita"],
            ["para", "para"],
        ])
        #expect(LiveSpeechTokens(partial.remaining).words == ["abre", "o", "bloco", "de", "notas"])
        var (coordinator, advance) = makeCoordinator()
        let during = speak(growing(sentence), into: &coordinator, advance: advance)
        let stops = during.compactMap { request -> String? in
            if case let .stop(t) = request.kind { t.text } else { nil }
        }
        #expect(stops == ["para para"], "\(during)")
        let final = coordinator.ingest(transcript(sentence, final: true))
        let all = during + final
        #expect(!all.contains { request in
            guard case let .stop(t) = request.kind else { return false }
            return t.text == "para"
        }, "\(all)")
        #expect(all.contains {
            switch $0.kind {
            case let .immediate(t), let .clauseTurn(t), let .finalTurn(t):
                t.text.lowercased().contains("abre o bloco de notas")
            default: false
            }
        }, "\(all)")
    }

    @Test("a stop after a placed window is emitted while the speech goes on", arguments: [
        "abre o terminal na direita e para abre o bloco de notas",
        "abre o terminal na direita, para abre o bloco de notas",
    ])
    func stopAfterPlacedWindowIsImmediate(sentence: String) {
        var (coordinator, advance) = makeCoordinator()
        let during = speak(growing(sentence), into: &coordinator, advance: advance)
        let stopped = during.contains { request in
            if case let .stop(t) = request.kind { t.text == "para" } else { false }
        }
        #expect(stopped, "\(sentence): \(during)")
    }

    @Test("sound while speaking with no measured voice does not emit a mid-sentence stop in live speech")
    func unmeasuredSoundDoesNotStopMidSentenceInLiveSpeech() {
        let clock = TestClock()
        var live = LiveSpeechCoordinator(fastPath: engine, applicationNames: { MidStopCatalog.apps }, now: { clock.instant })
        let sentence = "abre o terminal na direita para abre o bloco de notas na esquerda."
        var requests: [LiveSpeechRequest] = []
        let words = sentence.split(separator: " ")
        for count in 1...words.count {
            var spoken = transcript(words.prefix(count).joined(separator: " "), final: false)
            spoken.origin = .openMicrophone
            spoken.soundWhileSaid = true
            requests += live.ingest(spoken)
            clock.instant += LiveSpeechSegmenter.stabilityDelay
            requests += live.poll()
        }
        #expect(!requests.contains { if case .stop = $0.kind { true } else { false } }, "\(requests)")
    }

    @Test("a bare para alone still stops with sound and no measured voice")
    func bareParaStillStopsWithoutProof() {
        let clock = TestClock()
        var live = LiveSpeechCoordinator(fastPath: engine, now: { clock.instant })
        var spoken = transcript("para", final: false)
        spoken.origin = .openMicrophone
        spoken.soundWhileSaid = true
        _ = live.ingest(spoken)
        clock.instant += LiveSpeechSegmenter.pauseDelay
        let requests = live.poll()
        #expect(requests.contains { if case let .stop(t) = $0.kind { t.text == "para" } else { false } }, "\(requests)")
    }

    @Test("a final arriving with nothing acted earlier still splits at para and runs only what follows")
    func finalOnlySplitsAtMidSentenceStop() {
        let sentence = "abre o terminal na direita para abre o bloco de notas na esquerda."
        var (coordinator, _) = makeCoordinator()
        let requests = coordinator.ingest(transcript(sentence, final: true))
        #expect(requests.count == 2, "\(requests)")
        guard case let .stop(stopped) = requests.first?.kind,
              case let .finalTurn(after) = requests.last?.kind else {
            Issue.record("expected [.stop, .finalTurn], got \(requests)")
            return
        }
        #expect(stopped.text == "para")
        #expect(after.text == "abre o bloco de notas na esquerda.")
    }

    @Test("English unpunctuated stop between orders stops and runs the next order")
    func englishMidSentenceStopInLiveSpeech() {
        let sentence = "open Terminal on the right stop open Notes"
        var (coordinator, advance) = makeCoordinator()
        let requests = speak(growing(sentence), locale: "en-US", into: &coordinator, advance: advance)
        #expect(requests.contains { if case let .stop(t) = $0.kind { t.text == "stop" } else { false } }, "\(requests)")
        let final = coordinator.ingest(transcript(sentence, locale: "en-US", final: true))
        let all = requests + final
        #expect(all.contains {
            switch $0.kind {
            case let .immediate(t), let .clauseTurn(t), let .finalTurn(t):
                t.text.lowercased().contains("open notes")
            default:
                false
            }
        }, "\(all)")
    }

    @Test("prepositions and dictated text do not emit a stop in live speech", arguments: [
        "abre o Safari para ver o jogo",
        "abre o Notas para mim",
        "escreve compre pão para abre a porta",
        "pode escrever abre o Safari para fecha a janela",
        "agora digita abre o Terminal na direita para abre o bloco de notas",
        "manda para a Ana abre aspas para abre a porta",
        "manda uma mensagem para a Ana: abre o Safari para fecha a janela",
        "vai para a direita",
    ])
    func liveSpeechDoesNotStopOnNonStops(sentence: String) {
        var (coordinator, advance) = makeCoordinator()
        let requests = speak(growing(sentence), into: &coordinator, advance: advance)
            + coordinator.ingest(transcript(sentence, final: true))
        #expect(!requests.contains { if case .stop = $0.kind { true } else { false } }, "\(sentence): \(requests)")
    }

    @Test("a leading para followed by an imperative splits into stop plus order")
    func leadingParaWithoutCommaSplits() {
        var segmenter = LiveSpeechSegmenter(apps: MidStopCatalog())
        let result = segmenter.ingest("para abre o Safari")
        #expect(result.ready.map(\.words) == [["para"]])
        #expect(LiveSpeechTokens(result.remaining).words == ["abre", "o", "safari"])
    }

    @Test("para followed by an infinitive with a complement is a preposition, while para por favor stays a stop")
    func paraWithInfinitiveVsPoliteStop() {
        #expect(!StopPhrases.isStop(normalized: TextNormalizer.normalize("para ver o jogo"), config: .default))
        #expect(!StopPhrases.isStop(normalized: TextNormalizer.normalize("para abrir o Gmail"), config: .default))
        #expect(StopPhrases.isStop(normalized: TextNormalizer.normalize("para por favor"), config: .default))
    }

    @Test("Para cancelar alone is a stop")
    func paraCancelarAloneStops() {
        #expect(StopPhrases.isStop(normalized: TextNormalizer.normalize("Para cancelar"), config: .default))
        #expect(StopPhrases.isStop(normalized: TextNormalizer.normalize("para cancelar."), config: .default))
        #expect(StopPhrases.isStop(normalized: TextNormalizer.normalize("para cancelar"), config: .default, isAtWork: true))
    }

    // MARK: - Second round defects

    @Test("para after manda, envia and send stops before an imperative when a window is moved", arguments: [
        ("manda a janela para a direita para abre o Notas", "para", "abre o Notas"),
        ("envia a janela para a esquerda para fecha o bloco de notas", "para", "fecha o bloco de notas"),
        ("send the window to the right stop open Notes", "stop", "open Notes"),
    ])
    func sendWindowStillStops(text: String, expectedStop: String, expectedAfter: String) {
        let split = StopPhrases.splitMidSentenceStop(text, apps: MidStopCatalog())
        #expect(split?.stop == expectedStop, "\(text): \(String(describing: split))")
        #expect(split?.after == expectedAfter, "\(text): \(String(describing: split))")
    }

    @Test("message text after manda, envia and send is protected from a stop", arguments: [
        "manda para a Ana abre aspas para abre a porta",
        "manda isso para Ana abre aspas bom dia",
        "manda isso para Ana abre aspas para abre a porta",
        "manda uma mensagem para a Ana: abre o Safari para fecha a janela",
        "envia um email para o João dizendo para abre o Notas",
        "send the message to Ana: open Terminal stop open Notes",
    ])
    func sendMessageTextDoesNotStop(text: String) {
        #expect(StopPhrases.splitMidSentenceStop(text, apps: MidStopCatalog()) == nil, "\(text)")
    }

    @Test("para before a verb that is also a noun stops when an object follows", arguments: [
        ("abre o Terminal para pesquisa o preço", "para", "pesquisa o preço"),
        ("abre o Safari para liga o Wi-Fi", "para", "liga o Wi-Fi"),
        ("abre o Safari para volta a música", "para", "volta a música"),
        ("abre o Safari para copia o link", "para", "copia o link"),
        ("abre o Safari para procura o Notas", "para", "procura o Notas"),
        ("rola pra baixo para pesquisa gatos", "para", "pesquisa gatos"),
    ])
    func ambiguousVerbWithObjectStops(text: String, expectedStop: String, expectedAfter: String) {
        let split = StopPhrases.splitMidSentenceStop(text, apps: MidStopCatalog())
        #expect(split?.stop == expectedStop, "\(text): \(String(describing: split))")
        #expect(split?.after == expectedAfter, "\(text): \(String(describing: split))")
    }

    @Test("para before an ambiguous verb at clause end or before a preposition stays a preposition", arguments: [
        "muda o Finder para lista",
        "vai para Conta",
        "volta para Busca",
        "abre o Safari para compra",
        "abre o Safari para pesquisa",
        "abre o Safari para pesquisa de gatos",
    ])
    func ambiguousVerbWithoutObjectDoesNotStop(text: String) {
        #expect(StopPhrases.splitMidSentenceStop(text, apps: MidStopCatalog()) == nil, "\(text)")
    }

    @Test("regression: a stop clause still recognizes action verbs after para")
    func startsStopClauseKeepsActionVerbs() {
        #expect(LiveSpeechSegmenter.startsStopClause(["rola", "pra", "baixo", "para", "pesquisa", "gatos"], at: 3))
        let split = StopPhrases.splitMidSentenceStop("rola pra baixo, para pesquisa gatos", apps: MidStopCatalog())
        #expect(split?.stop == "para")
        #expect(split?.after == "pesquisa gatos")
    }

    @Test("a dictation verb anywhere before para protects the whole text", arguments: [
        "pode escrever abre o Safari para fecha a janela",
        "agora digita abre o Terminal na direita para abre o bloco de notas",
        "por favor anota abre o Safari para fecha a janela",
        "please write open Safari stop close Notes",
        "agora digita abre o Terminal para liga o Wi-Fi",
    ])
    func dictationBeforeStopProtectsWholeText(text: String) {
        #expect(StopPhrases.splitMidSentenceStop(text, apps: MidStopCatalog()) == nil, "\(text)")
    }

    @Test("guard phrases never cut as a mid-sentence stop", arguments: [
        "clica em cancelar compra",
        "cancela compra do curso",
        "cancel order 12",
        "pausa download",
        "muda o Finder para lista",
        "vai para Conta",
        "volta para Busca",
        "abre o Safari para compra",
    ])
    func guardPhrasesDoNotCut(text: String) {
        #expect(StopPhrases.splitMidSentenceStop(text, apps: MidStopCatalog()) == nil, "\(text)")
    }

    @Test("a partial ending in para ve waits for the rest instead of stopping")
    func partialParaVeWaits() {
        #expect(!StopPhrases.isStopBeforeImperative(in: ["abre", "o", "safari", "para", "ve"], at: 3))
        let partial = "abre o Safari para ve"
        var (coordinator, advance) = makeCoordinator()
        let requests = speak(growing(partial), into: &coordinator, advance: advance)
        #expect(!requests.contains { if case .stop = $0.kind { true } else { false } }, "\(requests)")
        var segmenter = LiveSpeechSegmenter(apps: MidStopCatalog())
        let result = segmenter.ingest(partial)
        #expect(!result.ready.contains { $0.words == ["para"] }, "\(result)")
    }

    @Test("loudspeaker speech with mid-sentence para never emits a stop")
    func loudspeakerMidSentenceDoesNotStopInLiveSpeech() {
        let clock = TestClock()
        let coordinator = LiveSpeechCoordinator(fastPath: engine, applicationNames: { MidStopCatalog.apps }, now: { clock.instant })
        var live = coordinator
        let sentence = "abre o terminal na direita para abre o bloco de notas na esquerda."
        var requests: [LiveSpeechRequest] = []
        let words = sentence.split(separator: " ")
        for count in 1...words.count {
            var spoken = transcript(words.prefix(count).joined(separator: " "), final: false)
            spoken.origin = .openMicrophone
            spoken.measured = .loudspeaker
            requests += live.ingest(spoken)
            clock.instant += LiveSpeechSegmenter.stabilityDelay
            requests += live.poll()
        }
        #expect(!requests.contains { if case .stop = $0.kind { true } else { false } }, "\(requests)")
    }

    @Test("RequestAtAPause does not run early before a mid-sentence stop")
    func requestAtAPauseHoldsMidSentenceStop() {
        let pause = RequestAtAPause(fastPath: engine, applicationNames: { MidStopCatalog.apps }, locale: "pt-BR")
        #expect(pause.mayRunAlready(in: "abre o terminal na direita para abre o bloco de notas na esquerda.", after: []) == nil)
        #expect(pause.mayRunInTheOpenWindow(in: "abre o terminal na direita para abre o bloco de notas na esquerda.", after: []) == nil)
    }

    @Test("CompoundRequest does not execute an opening locally when followed by a mid-sentence stop")
    func compoundRequestDoesNotRunBeforeMidSentenceStop() {
        let decision = engine.evaluate(
            transcript: transcript("abre o Notas e para abre o Safari", final: true),
            sessionOpen: true,
            snapshot: nil,
            lastActionLine: nil
        )
        #expect(decision.actions.isEmpty, "\(decision)")
    }
}
