import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// The same rule with the catalog of the app, which also opens an application by the start of its name.
@Suite("An installed name is never cut, with the app catalog")
struct InstalledNameWholeTests {
    private static let resolver = InstalledAppResolver(apps: [
        "Finder. Play Music Studio Pro Plus Max", "Finder. Play Games With Friends Online Today", "Finder. Play Music and Video Studio Pro",
        "Paper and Press Enter", "Finder", "Finder. Play Studio", "Dr. Play Studio", "Play Books", "Stop Motion Studio", "Abrir Fácil", "Safari",
    ].map {
        InstalledApp(displayName: $0, bundleID: "dev.test." + $0.filter(\.isLetter), path: "/Applications/\($0).app")
    }.sortedForCatalog())
    private static let engine = FastPathEngine(appResolver: resolver, system: .mac)

    private static func transcript(_ text: String, final: Bool = true) -> Transcript {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        return Transcript(id: UUID(), text: text, isFinal: final, locale: "pt-BR", startedAt: now, updatedAt: now,
                          providerID: "parakeet-local", origin: .shortcut, soundWhileSaid: false)
    }

    private static let cases = [
        ("open Finder. Play Music Studio Pro Plus Max", "Finder. Play Music Studio Pro Plus Max"),
        ("open Finder. Play Games With Friends Online Today", "Finder. Play Games With Friends Online Today"),
        ("open Finder. Play Music and Video Studio Pro", "Finder. Play Music and Video Studio Pro"),
        ("open Paper and Press Enter", "Paper and Press Enter"),
        ("abre o Finder. Play Studio", "Finder. Play Studio"), ("abre o Finder, Play Studio", "Finder. Play Studio"),
        ("abre o Dr. Play Studio", "Dr. Play Studio"), ("open Dr. Play Studio", "Dr. Play Studio"),
        ("abre o aplicativo Play Books", "Play Books"), ("abre o Stop Motion Studio", "Stop Motion Studio"), ("abre o Abrir Fácil", "Abrir Fácil"),
    ]

    @Test(arguments: cases)
    func theWholeNameOpens(_ text: String, _ name: String) {
        let decision = Self.engine.evaluate(transcript: Self.transcript(text), sessionOpen: true, snapshot: nil, lastActionLine: nil)
        #expect(decision.actions == [.openApplication(name: name)], "\(decision.route) \(String(describing: decision.clarification))")
    }

    @Test(arguments: ["mostra o Finder. Play Music Studio Pro Plus Max", "show me Finder. Play Games With Friends Online Today"])
    func aNameAfterOtherWordsKeepsItsInnerVerb(_ text: String) {
        var reader = LiveSpeechSegmenter(apps: Self.resolver)
        let result = reader.ingest(text + " and scroll down")
        #expect(result.ready.map(\.text) == [text])
        #expect(result.remaining == "scroll down")
    }

    /// A pause after each word: nothing handed over holds only a piece of the name.
    @Test(arguments: cases)
    func nothingIsHandedOverBeforeTheNameIsWhole(_ text: String, _ name: String) {
        final class Clock: @unchecked Sendable { var instant = ContinuousClock.now }
        let clock = Clock()
        var coordinator = LiveSpeechCoordinator(fastPath: Self.engine, applicationNames: { ["Finder", "Finder. Play Studio", name] },
                                                now: { clock.instant })
        let words = text.split(separator: " ")
        var ran: [LiveSpeechRequest] = []
        for count in 1...words.count {
            _ = coordinator.ingest(Self.transcript(words.prefix(count).joined(separator: " "), final: false))
            clock.instant += .seconds(2)
            ran += coordinator.poll()
        }
        ran += coordinator.ingest(Self.transcript(text))
        for request in ran {
            guard case let .immediate(order) = request.kind else { continue }
            let decision = Self.engine.evaluate(transcript: order, sessionOpen: true, snapshot: nil, lastActionLine: nil)
            #expect(decision.actions == [.openApplication(name: name)], "\(ran.map(\.kind))")
        }
    }
}
