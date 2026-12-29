import Foundation
import Testing
@testable import VersaillesCore

private struct RestCatalog: FastPathApplicationResolving {
    static let names = ["Terminal", "Notas", "Mail", "Calculadora"]
    func resolveApplication(named name: String) -> FastPathApplication? { resolveExactApplication(named: name) }
    func resolveExactApplication(named name: String) -> FastPathApplication? {
        Self.names.first { TextNormalizer.normalize($0) == TextNormalizer.normalize(name) }
            .map { FastPathApplication(displayName: $0, bundleID: "com.example.\($0)") }
    }
    func isApplicationNameContinued(_ name: String) -> Bool? { false }
    func isApplicationRunning(bundleID: String) -> Bool? { true }
}

@Suite("What is left after the open window moved a window")
struct OpenWindowRestTests {
    private let pause = RequestAtAPause(fastPath: FastPathEngine(appResolver: RestCatalog()),
                                        applicationNames: { RestCatalog.names }, locale: "pt-BR")
    private let english = RequestAtAPause(fastPath: FastPathEngine(appResolver: RestCatalog()),
                                          applicationNames: { RestCatalog.names }, locale: "en-US")

    private func rest(_ done: String, _ sentence: String, locale: String = "pt-BR") -> RequestAtAPause.Rest {
        (locale == "en-US" ? english : pause).rest(of: done, in: sentence)
    }

    @Test("a placing order leaves the next order of the sentence")
    func leavesTheNextOrder() {
        let got = rest("Coloca o Terminal na esquerda", "Coloca o Terminal na esquerda e abre o Notas")
        #expect(got == .request("e abre o Notas", continues: false), "got \(got)")
    }

    @Test("a placing order leaves a second window with its verb")
    func leavesASecondWindowWithItsVerb() {
        let got = rest("Coloca o Terminal na esquerda", "Coloca o Terminal na esquerda e o Notas na direita")
        #expect(got == .request("e põe Notas na direita", continues: false), "got \(got)")
    }

    @Test("the same placing order asks for nothing more", arguments: [
        "Coloca o Terminal na esquerda",
        "Coloca o Terminal na esquerda.",
        "Coloca o Terminal na esquerda, por favor.",
    ])
    func sameOrderAsksForNothing(sentence: String) {
        let got = rest("Coloca o Terminal na esquerda", sentence)
        #expect(got == .nothing, "got \(got)")
    }

    @Test("a placing order corrected in the middle is read again whole, on the new side", arguments: [
        ("pt-BR", "Coloca o Terminal na esquerda", "Coloca o Terminal na esquerda… não, na direita"),
        ("pt-BR", "Coloca o Terminal na esquerda", "Coloca o Terminal na esquerda, aliás, na direita"),
        ("pt-BR", "Coloca o Terminal na esquerda", "Coloca o Terminal na esquerda… não, põe na direita"),
        ("en-US", "Put Terminal on the left", "Put Terminal on the left… no, on the right"),
    ])
    func changedSideEndsOnTheNewSide(locale: String, done: String, sentence: String) {
        let got = rest(done, sentence, locale: locale)
        #expect(got == .request(sentence, continues: false), "got \(got)")
    }

    @Test("a volume step followed by a final level is taken back")
    func volumeEndsAtTheLevel() {
        let got = rest("aumenta o volume", "aumenta o volume pra 50")
        #expect(got == .instead("aumenta o volume pra 50"), "got \(got)")
    }

    @Test("a volume step about another thing is taken back", arguments: [
        ("aumenta o volume", "aumenta o volume da TV"),
        ("abaixa o volume", "abaixa o volume da televisão da sala"),
    ])
    func volumeAboutAnotherThingIsTakenBack(done: String, sentence: String) {
        let got = rest(done, sentence)
        #expect(got == .instead(sentence), "got \(got)")
    }
}
