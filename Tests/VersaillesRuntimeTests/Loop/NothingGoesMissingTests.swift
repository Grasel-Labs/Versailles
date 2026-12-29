import Foundation
import Testing
import VersaillesCore
import VersaillesTestSupport
@testable import VersaillesRuntime

/// No part of a request goes missing: it is done, it reaches the text model, or the person reads why not.
@Suite("Nothing of a request goes missing")
struct NothingGoesMissingTests {
    /// Two requests a recording stopwatch saw end short, with what the recognizer had heard at each millisecond.
    private static let english: [(at: Int, text: String)] = [
        (1204, "Switch"), (2128, "Switch to"), (2136, "Switch to text edit"), (2137, "Switch to text edit and"), (2747, "Switch to text edit and write"),
        (2748, "Switch to text edit and write good morning."), (2749, "Switch to text edit and write good morning."),
    ]
    private static let portuguese: [(at: Int, text: String)] = [
        (1199, "A"), (1205, "Abri"), (1206, "Abriu"), (2131, "Abriu o"), (2137, "Abriu o arquivo"), (2138, "Abriu o arquivo lista"),
        (2694, "Abriu o arquivo lista de compras"), (2695, "Abriu o arquivo lista de compras"),
    ]

    private static let browser = ItemMac.browser
    private static var textEdit: ItemMac.App {
        var app = ItemMac.editor("Editor de Texto", "com.apple.TextEdit", pid: 605, menu: "Novo")
        (app.pages, app.cursor) = (["rascunho"], 0)
        return app
    }

    private static func room(front: String = "Ardia", textModel: Bool) -> ItemRoom {
        let apps = [browser, textEdit, ItemMac.notes, ItemMac.finder]
        return ItemRoom(ItemMac(front: front, apps), installed: apps, plans: ["done", "done", "done"], probes: true, textModel: textModel,
                        decision: FakeDecisionProvider(answers: [:]), asInApp: true)
    }

    private static func asked(_ room: ItemRoom) -> String { room.model.requests.map(WritingByVoiceTests.Model.says).joined(separator: "\n") }

    @Test("With a text model, the English request reaches it or is done whole")
    func englishWithAModel() async {
        let room = Self.room(textModel: true)
        await room.replay(Self.english, locale: "en-US")
        #expect(room.mac.allTyped == "good morning" || Self.asked(room).contains("write good morning"), "\(room.mac.done) \(room.lines)")
    }

    @Test("With a text model, the past tense the recognizer heard reaches it")
    func portugueseWithAModel() async {
        let room = Self.room(textModel: true)
        await room.replay(Self.portuguese)
        #expect(Self.asked(room).contains("Abriu o arquivo lista de compras"), "\(room.mac.done) \(room.lines)")
    }

    @Test("With no text model, the opening stays done and the pill asks for one")
    func englishWithNoModel() async {
        let room = Self.room(textModel: false)
        await room.replay(Self.english, locale: "en-US")
        let said = await room.said()
        let typed = room.mac.allTyped
        #expect(typed == "good morning" || said.contains(SpokenMessages.restNeedsTextModel(
            firstStep: .openApplication(name: "Editor de Texto"), remainder: "write good morning.")), "\(said) \(room.mac.done) \(room.lines)")
        #expect(room.mac.done.contains { $0.contains("Editor de Texto") }, "\(room.mac.done)")
    }

    /// The period the recognizer writes between two orders: both used to be read as the name of one application.
    @Test("Two orders in two sentences are both read", arguments: [true, false])
    func twoSentences(_ textModel: Bool) async {
        let room = Self.room(textModel: textModel)
        await room.replay([(500, "Abre o Finder. Escreve bom dia")])
        let said = await room.said()
        #expect(room.mac.done.contains { $0.contains("Finder") }, "\(room.mac.done) \(said)")
        if textModel {
            #expect(room.mac.allTyped == "bom dia" || Self.asked(room).contains("bom dia"), "\(room.mac.done) \(said)")
        } else {
            let expected = SpokenMessages.restNeedsTextModel(firstStep: .openApplication(name: "Finder"), remainder: "Escreve bom dia.")
            #expect(said.contains(expected), "\(room.mac.done) \(said)")
        }
    }

    @Test("With no text model, the past tense is answered in the pill")
    func portugueseWithNoModel() async {
        let room = Self.room(textModel: false)
        await room.replay(Self.portuguese)
        let said = await room.said()
        #expect(said.contains(SpokenMessages.needsTextModel()), "\(said) \(room.mac.done) \(room.lines)")
    }
}
