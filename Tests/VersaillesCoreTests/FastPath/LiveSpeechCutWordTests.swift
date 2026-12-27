import Foundation
import Testing
@testable import VersaillesCore

/// The recognizer read a sound that ends in a voice still going (`Transcript.lastWordMayGoOn`).
@Suite struct LiveSpeechCutWordTests {
    private struct Catalog: FastPathApplicationResolving {
        var names: [String]
        func application(_ name: String) -> FastPathApplication? { FastPathApplication(displayName: name, bundleID: "com.example.\(name)") }
        func resolveExactApplication(named name: String) -> FastPathApplication? {
            names.first { TextNormalizer.normalize($0) == TextNormalizer.normalize(name) }.flatMap(application)
        }
        /// "man" and "calcu" are near enough of a name to be read as it.
        func resolveApplication(named name: String) -> FastPathApplication? {
            resolveExactApplication(named: ["man": "Mail", "calcu": "Calculadora"][name] ?? name)
        }
        func isApplicationNameContinued(_ name: String) -> Bool? {
            names.contains { TextNormalizer.normalize($0).hasPrefix(TextNormalizer.normalize(name) + " ") }
        }
    }
    private final class TestClock: @unchecked Sendable { var instant = ContinuousClock.now }
    private static let installed = ["Mail", "Terminal", "Calculadora", "Calendário", "Notas", "Google Chrome"]

    private struct Speech {
        let clock = TestClock()
        var live: LiveSpeechCoordinator
        init(_ names: [String]) {
            let clock = clock
            live = LiveSpeechCoordinator(fastPath: FastPathEngine(appResolver: Catalog(names: names)), applicationNames: { names }, now: { clock.instant })
        }
        /// What is asked for once `text` rested.
        mutating func hear(_ text: String, cut: Bool = true, paused: Bool = false, for rest: Duration = LiveSpeechSegmenter.stabilityDelay) -> [String] {
            var partial = Transcript(id: UUID(), text: text, isFinal: false, locale: "pt-BR", startedAt: Date(), updatedAt: Date(),
                                     providerID: "parakeet-local", endsSegment: paused)
            partial.lastWordMayGoOn = cut
            let requests = live.ingest(partial)
            clock.instant += rest
            return (requests + live.poll()).compactMap { if case let .immediate(order) = $0.kind { order.text } else { nil } }
        }
    }

    /// Measured on 26/12/2026: "volta para o to", with "po" still to come, was read as "volta para o fim".
    @Test func theEndReadInACutWordDoesNotScroll() {
        var speech = Speech(Self.installed)
        #expect(speech.hear("Volta para o fim.") == [])
        #expect(speech.hear("Volta para o topo.", cut: false, paused: true).count == 1)
    }

    @Test(arguments: ["Abre o man", "Abre o calcu", "Vai para o topo", "Rola até o fim", "Pausa"])
    func aRequestThatEndsInAWordThatMayGoOnWaits(_ said: String) {
        var speech = Speech(Self.installed)
        #expect(speech.hear(said) == [])
    }

    /// While the person speaks only what was said opens: a name that only resembles one waits for the final, which reads
    /// it as it does any sentence. "Man" is also a word of its own, and so is no application even then.
    @Test(arguments: [("Abre o man", nil), ("Abre o calcu", "Calculadora")] as [(String, String?)])
    func aNameThatOnlyResemblesWaitsForTheWholeSentence(_ said: String, opensAtTheEnd: String?) {
        var speech = Speech(Self.installed)
        #expect(speech.hear(said, cut: false, paused: true) == [])
        #expect(speech.hear(said, cut: false, for: LiveSpeechSegmenter.pauseDelay) == [])
        let final = Transcript(id: UUID(), text: said, isFinal: true, locale: "pt-BR", startedAt: Date(), updatedAt: Date(),
                               providerID: "parakeet-local")
        #expect(speech.live.ingest(final).map(\.kind) == [.finalTurn(final)])
        let decision = FastPathEngine(appResolver: Catalog(names: Self.installed))
            .evaluate(transcript: final, sessionOpen: true, snapshot: nil, lastActionLine: nil)
        #expect(decision.actions == opensAtTheEnd.map { [.openApplication(name: $0)] } ?? [])
    }

    @Test(arguments: ["Vai para o topo", "Rola até o fim"])
    func thePauseEndsTheWord(_ said: String) {
        var speech = Speech(Self.installed)
        #expect(speech.hear(said) == [])
        #expect(speech.hear(said, cut: false, paused: true).count == 1)
        var quiet = Speech(Self.installed)
        #expect(quiet.hear(said, for: LiveSpeechSegmenter.pauseDelay).count == 1, "no new word for that long is a pause too")
    }

    @Test(arguments: ["Rola para baixo", "Rola para cima", "Vai para o fim da página", "Abre o Notas", "Abre o Calendário", "Versailles abre o Google Chrome"])
    func aWholeWordActsAtOnce(_ said: String) {
        var speech = Speech(Self.installed)
        #expect(speech.hear(said).count == 1)
    }

    @Test func aNameThatAnotherOneBeginsWithWaits() {
        var speech = Speech(Self.installed + ["Notability", "Mailspring"])
        #expect(speech.hear("Abre o Mail") == [])
        #expect(speech.hear("Abre o Mail e rola para baixo").count == 2, "another request came after it")
        var notes = Speech(Self.installed + ["Notability"])
        #expect(notes.hear("Abre o Notas").count == 1, "Notability does not begin with Notas")
    }

    /// The sentence of the video, in one breath.
    @Test func aSideActsAtOnce() {
        var speech = Speech(Self.installed)
        #expect(speech.hear("Abre o Terminal na").count == 1)
        #expect(speech.hear("Abre o Terminal na direita").count == 1)
        #expect(speech.hear("Abre o Terminal na direita e depois abre a Calculadora na").count == 1)
        #expect(speech.hear("Abre o Terminal na direita e depois abre a Calculadora na esquerda").count == 1)
    }

    /// "Na" may be the beginning of "não, o Chrome", and "the" of "then". The name alone does not open yet: another one begins with it.
    @Test(arguments: ["Abre o Safari na", "Abre o Word na", "open Safari to", "open Safari on the"])
    func aPlaceBegunByACutWordWaits(_ said: String) {
        var speech = Speech(Self.installed + ["Safari", "Safari Technology Preview", "Word", "WordPress"])
        #expect(speech.hear(said) == [])
        #expect(speech.hear(said, cut: false).count == (said == "open Safari to" ? 0 : 1), "the word is whole")
    }

    @Test(arguments: ["Abre o Safari na direita", "open Safari on the right", "Abre o Word na esquerda"])
    func aSideIsWholeInACutWord(_ said: String) {
        var speech = Speech(Self.installed + ["Safari", "Safari Technology Preview", "Word", "WordPress"])
        #expect(speech.hear(said).count == 1)
    }

    @Test func theWordBeforeTheCutOneStillBeginsThePlace() {
        var speech = Speech(Self.installed + ["Safari", "Safari Technology Preview"])
        #expect(speech.hear("Abre o Safari na dire") == ["Abre o Safari"])
        #expect(speech.hear("Abre o Safari na direita") == ["põe Safari na direita"])
    }

    @Test func aCutWordAfterTheSideMayTakeItBack() {
        var speech = Speech(Self.installed)
        #expect(speech.hear("Abre o Terminal na") == ["Abre o Terminal"])
        #expect(speech.hear("Abre o Terminal na direita nã") == [])
        #expect(speech.hear("Abre o Terminal na direita e") == ["põe Terminal na direita"])
    }

    @Test(arguments: [("Aumenta o volume e abaixa o", "Aumenta o volume"), ("Pausa a música e minimiza a", "Pausa a música"), ("Vai para o topo e clica em", "Vai para o topo"),
                      ("Coloca em tela cheia e aumenta o", "Coloca em tela cheia"), ("Turn up the volume and minimize the", "Turn up the volume"),
                      ("Abre o Google Chrome e minimiza a", "Abre o Google Chrome")])
    func anotherRequestBegunEndsTheOneBefore(_ said: (all: String, first: String)) {
        var speech = Speech(Self.installed)
        #expect(speech.hear(said.all) == [said.first])
    }

    @Test func theOtherRequestRunsWhenItIsRead() {
        var speech = Speech(Self.installed)
        #expect(speech.hear("Vai para o topo e aumenta o") == ["Vai para o topo"])
        #expect(speech.hear("Vai para o topo e aumenta o volume") == [])
        #expect(speech.hear("Vai para o topo e aumenta o volume e minimiza a") == ["aumenta o volume"])
    }

    /// What closes waits for the end of the sentence, and what was said after it runs after it.
    @Test(arguments: ["Fecha a janela, vai para o topo e aumenta o volume", "Fecha o Notas e coloca em tela cheia e aumenta o volume", "Close the window, go to the top and turn up the volume"])
    func nothingRunsAheadOfARequestThatWaits(_ said: String) {
        for ends in [Array(said.indices.dropFirst()), said.indices.filter { said[$0] == " " }] {
            var speech = Speech(Self.installed)
            for end in ends { #expect(speech.hear(String(said[..<end])) == [], "\(said[..<end])") }
            #expect(speech.live.actedCount == 0)
            let final = Transcript(id: UUID(), text: said + ".", isFinal: true, locale: "pt-BR", startedAt: Date(), updatedAt: Date(), providerID: "parakeet-local")
            let left = speech.live.ingest(final).map { if case let .finalTurn(turn) = $0.kind { turn.text } else { "" } }
            #expect(left == [said + "."])
        }
    }

    /// Said letter by letter and word by word: the "e" of "em" is no joint, and what comes after one may need the verb before it.
    @Test(arguments: [
        "Aumenta o volume em vinte", "Abaixa o volume em cinco", "Abaixa o volume em cinquenta", "Aumenta o volume e o brilho", "Aumenta o som e o brilho para cinquenta",
        "Abaixa o volume e o brilho pela metade", "Tira o som e o microfone", "Coloca em tela cheia e com legenda", "Vai para o topo e não, para o fim",
        "Turn up the volume and brightness", "Turn up the volume and the brightness", "Pause the video and audio", "Pausa o vídeo e a música", "Pausa a música e o vídeo também",
        "Pausa a música em dez minutos", "Pausa a música daqui a dez minutos", "Pause the music in ten minutes", "Pausa a música, quer dizer, o vídeo",
    ])
    func aRequestStillBeingSaidWaits(_ said: String) {
        var letters = Speech(Self.installed + ["Música"]), words = letters
        for end in said.indices.dropFirst() { #expect(letters.hear(String(said[..<end])) == [], "\(said[..<end])") }
        for end in said.indices where said[end] == " " { #expect(words.hear(String(said[..<end])) == [], "\(said[..<end])") }
    }

    /// What each stretch of `said`, letter by letter and word by word, lets go before the end.
    @Test(arguments: [
        ("Clica em salvar e sair", nil), ("Clica em salvar e sai", nil), ("Clica no botão salvar e enviar", nil), ("Aperta salvar e fechar", nil), ("Clica em criar e abrir projeto", nil),
        ("Click save and close", nil), ("Save and close", nil), ("Clica em salvar e sai da", "Clica em salvar"), ("Click save and close the", "Click save"),
        ("Clica em copiar e abre o", "Clica em copiar"), ("Clica em salvar e depois fecha", "Clica em salvar"), ("Clica em salvar, abre", "Clica em salvar"),
    ] as [(String, String?)])
    func aNameOfAButtonIsNotCutAtItsJoint(_ said: (all: String, first: String?)) {
        for ends in [Array(said.all.indices.dropFirst()), said.all.indices.filter { said.all[$0] == " " }] {
            var segmenter = LiveSpeechSegmenter()
            let ready = (ends + [said.all.endIndex]).flatMap { segmenter.ingest(String(said.all[..<$0])).ready.map(\.text) }
            #expect(ready.first?.trimmingCharacters(in: .punctuationCharacters) == said.first && ready.count <= 1)
        }
    }

    @Test(arguments: ["Avança vinte e", "Toca a música e", "Abre o not e", "Aumenta o volume em vinte e", "Fecha o Notas e", "Escreve bom dia e", "Abre a loja e", "e",
                      "Aumenta o volume e", "Aumenta o volume e abaixa", "Vai para o topo e", "Vai para o topo e para o fi", "Coloca em tela cheia e pa", "Pausa a música e além", "Avança vinte e minimiza a"])
    func whatMayGoOnAfterTheJointWaits(_ said: String) {
        var speech = Speech(Self.installed)
        #expect(speech.hear(said) == [])
    }

    /// A name with the joint inside.
    @Test func aNameThatGoesOnAfterTheJointWaits() {
        var speech = Speech(Self.installed + ["Notas e Listas"])
        #expect(speech.hear("Abre o Notas e") == [])
    }

    @Test func aRecognizerThatDoesNotSayActsAsBefore() {
        var speech = Speech(Self.installed)
        #expect(speech.hear("Vai para o topo", cut: false).count == 1)
    }

    @Test func onlyTheMacsRecognizersRestForLess() {
        #expect(["apple-speech", "parakeet-local", "windows-parakeet"].map(LiveSpeechSegmenter.stabilityDelay(writtenBy:))
            == [.milliseconds(150), .milliseconds(150), .milliseconds(300)])
    }

    @Test func theMarkIsNeverWrittenDown() throws {
        var partial = Transcript(id: UUID(), text: "abre", isFinal: false, locale: "pt-BR", startedAt: Date(), updatedAt: Date(), providerID: "parakeet-local")
        partial.lastWordMayGoOn = true
        #expect(try JSONDecoder().decode(Transcript.self, from: JSONEncoder().encode(partial)).lastWordMayGoOn == false)
    }
}
