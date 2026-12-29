import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime
@testable import VersaillesMac

/// Refused talk stays out of the open-window rule word by word: only sentences with a prefix that becomes an order are
/// listed, and none of those orders passes the assistant filter in the situation they were refused in (over sound).
@Suite("Open window: refused talk never runs word by word")
struct OpenWindowForeignTalkTests {
    private static let refused: [(sentence: String, locale: String, soundPlaying: Bool)] = [
        ("abre o Notas e cria uma nota", "pt-BR", true),
        ("abre o Notas e escreve oi", "pt-BR", true),
        ("open Notes and type hi", "pt-BR", true),
        ("abre o Safari e entra no YouTube", "pt-BR", true),
        ("abre o Calendário", "pt-BR", true),
        ("abre o Notas", "pt-BR", true),
        ("open Notes", "pt-BR", true),
        ("vai pro Notas", "pt-BR", true),
        ("open the calendar", "pt-BR", true),
    ]

    @Test("no prefix of refused talk becomes an order the assistant accepts")
    func noPrefixOfRefusedTalkBecomesAnAcceptedOrder() {
        let applications = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Notas", bundleID: "com.apple.Notes", path: "/System/Applications/Notes.app", alternateNames: ["Notes"]),
            InstalledApp(displayName: "Calendário", bundleID: "com.apple.iCal", path: "/System/Applications/Calendar.app", alternateNames: ["Calendar"]),
            InstalledApp(displayName: "Safari", bundleID: "com.apple.Safari", path: "/System/Applications/Safari.app"),
            InstalledApp(displayName: "Terminal", bundleID: "com.apple.Terminal", path: "/System/Applications/Utilities/Terminal.app"),
        ])
        let fastPath = RoutingServices(registry: ProviderRegistry(), applications: applications).fastPath
        let names = ["Notas", "Calendário", "Safari", "Terminal"]
        var orders = 0
        for row in Self.refused {
            let rules = RequestAtAPause(fastPath: fastPath, applicationNames: { names }, locale: row.locale)
            let words = row.sentence.split(whereSeparator: \.isWhitespace).map(String.init)
            var formed = 0
            for end in 1...words.count {
                let prefix = words[0..<end].joined(separator: " ")
                guard let order = rules.mayRunInTheOpenWindow(in: prefix, after: []) else { continue }
                formed += 1
                orders += 1
                let passes = HeardVoice.isForTheAssistant(order, fastPath: fastPath, locale: row.locale, soundPlaying: row.soundPlaying)
                #expect(!passes, "\(row.sentence) ran: \(prefix) -> \(order)")
            }
            #expect(formed > 0, "\(row.sentence) has a prefix that becomes an order")
        }
        #expect(orders > 0, "the table has orders to prove")
    }
}
