import Foundation
import Testing
@testable import VersaillesCore

/// An installed application's name may hold a word that opens an order, or a dot: "Play Books", "Dr. Play Studio". No
/// reading of the sentence cuts it, whole or while it is being said.
@Suite("An installed name is never cut")
struct InstalledNameNeverCutTests {
    private static let names = ["Dr. Play Studio", "Play Books", "Abrir Fácil", "Stop Motion Studio", "St. Regis", "Pause", "Finder. Play Studio"]

    private struct Apps: FastPathApplicationResolving {
        var installed = InstalledNameNeverCutTests.names + ["Finder", "Safari"]
        /// As the catalog does, the start of a name opens it too: "Dr." for "Dr. Play Studio".
        func resolveApplication(named name: String) -> FastPathApplication? {
            resolveExactApplication(named: name)
                ?? installed.first { TextNormalizer.normalize($0).hasPrefix(TextNormalizer.normalize(name) + " ") }
                    .flatMap { resolveExactApplication(named: $0) }
        }
        func resolveExactApplication(named name: String) -> FastPathApplication? {
            installed.first { TextNormalizer.normalize($0) == TextNormalizer.normalize(name) }
                .map { FastPathApplication(displayName: $0, bundleID: "com.example.\($0)") }
        }
        func isApplicationNameContinued(_ name: String) -> Bool? {
            installed.contains { TextNormalizer.normalize($0).hasPrefix(TextNormalizer.normalize(name) + " ") }
        }
    }

    private let engine = FastPathEngine(appResolver: Apps(), system: .mac)

    private func transcript(_ text: String, final: Bool = true) -> Transcript {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        return Transcript(id: UUID(), text: text, isFinal: final, locale: "pt-BR", startedAt: now, updatedAt: now,
                          providerID: "parakeet-local", origin: .shortcut, soundWhileSaid: false)
    }

    private func evaluate(_ text: String) -> FastPathDecision {
        engine.evaluate(transcript: transcript(text), sessionOpen: true, snapshot: nil, lastActionLine: nil)
    }

    private static let openings = ["abre o %", "abre o %.", "open %", "abre o aplicativo %", "abre o %, por favor"]

    @Test(arguments: names, openings)
    func saidAloneItOpens(_ name: String, _ form: String) {
        let text = form.replacingOccurrences(of: "%", with: name)
        let decision = evaluate(text)
        #expect(decision.actions == [.openApplication(name: name)], "\(text): \(decision.route) \(String(describing: decision.clarification))")
        #expect(decision.remainder == nil)
    }

    @Test(arguments: names, ["abre o % e escreve bom dia", "abre o %. Escreve bom dia", "open %, type bom dia"])
    func theOrderAfterItIsStillRead(_ name: String, _ form: String) {
        let text = form.replacingOccurrences(of: "%", with: name)
        let decision = evaluate(text)
        #expect(decision.actions.first == .openApplication(name: name), "\(text): \(decision.route) \(String(describing: decision.clarification))")
        #expect(decision.remainder.map(TextNormalizer.normalize)?.hasSuffix("bom dia") == true || decision.actions.count > 1, "\(text): \(decision.actions)")
    }

    /// A name that begins with the whole name of another application.
    @Test(arguments: ["abre o Finder. Play Studio", "abre o Finder, Play Studio", "open Finder, Play Studio", "open Finder Play Studio"])
    func theLongerNameWins(_ text: String) {
        #expect(evaluate(text).actions == [.openApplication(name: "Finder. Play Studio")], "\(text): \(evaluate(text).route)")
    }

    /// The words as a recognizer writes them, one more at each partial, and the final: what was handed over, and before the final.
    private func said(_ text: String, resting gap: Duration, apps: [String]? = nil) -> (all: [LiveSpeechRequest], early: [LiveSpeechRequest]) {
        final class Clock: @unchecked Sendable { var instant = ContinuousClock.now }
        let clock = Clock()
        let catalog = apps.map { Apps(installed: $0) } ?? Apps()
        var coordinator = LiveSpeechCoordinator(fastPath: FastPathEngine(appResolver: catalog, system: .mac), applicationNames: { catalog.installed },
                                                now: { clock.instant })
        let words = text.split(separator: " ")
        var early: [LiveSpeechRequest] = []
        for count in 1...words.count {
            _ = coordinator.ingest(transcript(words.prefix(count).joined(separator: " "), final: false))
            clock.instant += gap
            early += coordinator.poll()
        }
        return (early + coordinator.ingest(transcript(text)), early)
    }

    private func orders(_ requests: [LiveSpeechRequest]) -> [String] {
        requests.compactMap { request in
            switch request.kind {
            case let .immediate(order), let .clauseTurn(order), let .finalTurn(order), let .stop(order): order.text
            case let .corrected(_, whole): whole
            case .deferred, .takeBack, .finalHandled: nil
            }
        }
    }

    /// At rest for a moment, or with a pause in the middle of the name: no piece of it is handed over, and no media key.
    @Test(arguments: names, openings)
    func saidAWordAtATimeItIsHandedOverWhole(_ name: String, _ form: String) {
        let text = form.replacingOccurrences(of: "%", with: name)
        for gap in [Duration.milliseconds(400), .seconds(2)] {
            let ran = said(text, resting: gap).all
            #expect(!orders(ran).isEmpty, "\(text) \(gap)")
            for order in orders(ran) {
                #expect(TextNormalizer.normalize(order).contains(TextNormalizer.normalize(name)), "\(text) \(gap): \(orders(ran))")
            }
            #expect(!ran.contains { if case .takeBack = $0.kind { true } else { false } }, "\(ran.map(\.kind))")
        }
    }

    @Test(arguments: ["abre o Finder. Play Studio", "open Finder, Play Studio"])
    func theLongerNameIsHandedOverWhole(_ text: String) {
        for gap in [Duration.milliseconds(400), .seconds(2)] {
            let ran = said(text, resting: gap).all
            for order in orders(ran) {
                #expect(evaluate(order).actions == [.openApplication(name: "Finder. Play Studio")], "\(gap): \(orders(ran))")
            }
        }
    }

    /// Said after another order, or after a verb that is no opening, the name is as whole as after "abre".
    @Test(arguments: names, [
        "rola pra baixo e abre o %", "open Safari and then open %", "abre o Safari e depois abre o %", "entra no %", "mostra o %",
        "quero abrir o %", "rola pra baixo e abre o arquivo %",
    ])
    func saidLaterItIsNeverParted(_ name: String, _ form: String) {
        let text = form.replacingOccurrences(of: "%", with: name)
        let whole = TextNormalizer.normalize(name), head = TextNormalizer.words(whole)[0]
        for gap in [Duration.milliseconds(400), .seconds(2)] {
            let ran = said(text, resting: gap).all
            for order in orders(ran).map(TextNormalizer.normalize) {
                let words = TextNormalizer.words(order)
                #expect(!words.contains(head) || order.contains(whole), "\(text) \(gap): \(orders(ran))")
            }
            #expect(!ran.contains { if case .takeBack = $0.kind { true } else { false } }, "\(ran.map(\.kind))")
        }
    }

    @Test(arguments: names, ["pode abrir o %", "open the % app", "abre o % pra mim"])
    func politeWordsAroundItChangeNothing(_ name: String, _ form: String) {
        let text = form.replacingOccurrences(of: "%", with: name)
        #expect(evaluate(text).actions == [.openApplication(name: name)], "\(text): \(evaluate(text).route) \(evaluate(text).remainder ?? "")")
    }

    @Test(arguments: ["mostra o ", "show me "])
    func aLongNameLaterInTheSentenceStaysWhole(_ lead: String) {
        let name = "Finder. Play Music Studio Pro Plus Max Edition"
        let catalog = Apps(installed: ["Finder", name])
        let text = lead + name
        var reader = LiveSpeechSegmenter(apps: catalog)
        let words = text.split(separator: " ")
        for end in 1...words.count {
            let part = words.prefix(end).joined(separator: " ")
            #expect(reader.ingest(part).ready.isEmpty, "\(part)")
        }
        let result = reader.ingest(text + " and scroll down")
        #expect(result.ready.map(\.text) == [text])
        #expect(result.remaining == "scroll down")
    }

    /// Only a name that may still go on holds an opening back.
    @Test(arguments: [("abre o Finder agora", "abre o Finder"), ("open Safari now", "open Safari")])
    func anOpeningNoNameGoesOnFromIsNotDelayed(_ text: String, _ opening: String) {
        let early = said(text, resting: .seconds(2), apps: ["Finder", "Safari"]).early
        #expect(orders(early).first == opening, "\(orders(early))")
    }

    @Test(arguments: [
        ("scroll down and don't", " minimize the window"), ("scroll down and don’t", " minimize the window"),
        ("abre o arquivo Dr. Play", " Studio"), ("open the file Dr. Play", " Studio"),
    ])
    func thePauseDoesNotReleaseAnInnerVerb(_ first: String, _ rest: String) {
        final class Clock: @unchecked Sendable { var instant = ContinuousClock.now }
        let clock = Clock()
        let reader = FastPathEngine(appResolver: Apps(installed: ["Finder"]), system: .mac)
        var live = LiveSpeechCoordinator(fastPath: reader, now: { clock.instant })
        _ = live.ingest(transcript(first, final: false))
        clock.instant += .seconds(2)
        let early = live.poll()
        let final = live.ingest(transcript(first + rest))
        #expect(orders(early).isEmpty)
        #expect(orders(final) == [first + rest])
    }
}
