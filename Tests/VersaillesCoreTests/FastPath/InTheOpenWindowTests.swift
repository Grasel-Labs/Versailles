import Foundation
import Testing
@testable import VersaillesCore

/// The open window after a call: the person says the order without the name, and the rest of the sentence may still come.
private struct WindowCatalog: FastPathApplicationResolving {
    static let apps: [(name: String, isOpen: Bool)] = [
        ("Notas", true), ("Mail", true), ("Terminal", false), ("Calculadora", false), ("Safari", true),
    ]
    func resolveApplication(named name: String) -> FastPathApplication? { resolveExactApplication(named: name) }
    func resolveExactApplication(named name: String) -> FastPathApplication? {
        Self.apps.first { TextNormalizer.normalize($0.name) == TextNormalizer.normalize(name) }
            .map { FastPathApplication(displayName: $0.name, bundleID: "com.example.\($0.name)") }
    }
    func isApplicationNameContinued(_ name: String) -> Bool? {
        Self.apps.contains { TextNormalizer.normalize($0.name).hasPrefix(TextNormalizer.normalize(name) + " ") }
    }
    func isApplicationRunning(bundleID: String) -> Bool? {
        Self.apps.contains { $0.isOpen && "com.example.\($0.name)" == bundleID }
    }
}

/// What runs while the person still speaks in the open window: a clear order the sentence begins with, with a sure way back.
@Suite("An order at rest in the open window")
struct InTheOpenWindowTests {
    private let pause = RequestAtAPause(fastPath: FastPathEngine(appResolver: WindowCatalog()),
                                        applicationNames: { WindowCatalog.apps.map(\.name) }, locale: "pt-BR")

    @Test("what the sentence begins with runs while said", arguments: [
        "Abre o Terminal na direita", "Abre o Terminal na direita e abre o Mail na esquerda", "Coloca o Terminal na esquerda",
        "Coloque o Terminal na esquerda", "Põe o Terminal na direita", "abre o Notas e abre o Mail", "rola pra baixo",
        "aumenta o volume", "muta o som", "pausa a música", "Put Terminal on the left", "open Terminal on the right",
    ])
    func runs(sentence: String) {
        #expect(pause.mayRunInTheOpenWindow(in: sentence, after: []) != nil)
    }

    @Test("talk and what has no way back wait for the silence", arguments: [
        "ah, abre o Terminal", "ele falou que abre o Terminal", "não abre o Terminal", "fecha o Terminal",
        "escreve bom dia", "nova aba", "toca a música", "coloca o Terminal", "coloca o Terminal na",
        "que horas são", "não, abre o Terminal", "abre o Terminal não", "aumenta o volume em 20",
    ])
    func waits(sentence: String) {
        #expect(pause.mayRunInTheOpenWindow(in: sentence, after: []) == nil)
    }
}
