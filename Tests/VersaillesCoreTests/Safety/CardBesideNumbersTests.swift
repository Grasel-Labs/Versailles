import Foundation
import Testing
@testable import VersaillesCore

/// A card number is told from the numbers written beside it, and what is no card stays as it is. The numbers are the public ones for tests.
@Suite("A card number with other numbers beside it")
struct CardBesideNumbersTests {
    private static let mark = "<redacted:credit-card>"
    static let cards = ["4111 1111 1111 1111", "4111-1111-1111-1111", "4111.1111.1111.1111", "4111111111111111", "5555 5555 5555 4444", "5555555555554444",
                        "2223 0031 2200 3222", "3782 822463 10005", "378282246310005", "6011111111111117", "3056 930902 5904"]
    static let beside = ["15", "15 7", "15 7 2026", "3", "123 45 6789", "2026 1200 8080"]

    private static func clean(_ text: String) -> String { PrivacyRedactor().redactText(text).text }

    /// The numbers beside it may go with it, where all of them together have the right last digit too. Of the card nothing stays.
    @Test(arguments: cards, beside)
    func isCovered(card: String, others: String) {
        let numbers = Set(others.split(separator: " "))
        for text in ["\(others) \(card)", "\(card) \(others)", "\(others) \(card) \(others)", "abre o \(others)-\(card), agora"] {
            let clean = Self.clean(text)
            let left = clean.replacingOccurrences(of: Self.mark, with: " ").split { !$0.isNumber }
            #expect(clean.contains(Self.mark) && left.allSatisfy(numbers.contains), "\(text) \(clean)")
        }
    }

    @Test(arguments: cards, ["15", "15 7", "15 7 2026"])
    func theNumbersBeforeItStay(card: String, others: String) {
        #expect(Self.clean("\(others) \(card)") == "\(others) \(Self.mark)")
        #expect(PrivacyRedactor.recorded("t=15.204 step failed: \(others) \(card)") == "t=15.204 step failed: \(others) \(Self.mark)")
    }

    @Test func eachOfTwoIsCovered() {
        #expect(Self.clean("4111 1111 1111 1111 5555 5555 5555 4444") == "\(Self.mark) \(Self.mark)")
        #expect(Self.clean("1 4111111111111111 2 5555555555554444 3") == "1 \(Self.mark) 2 \(Self.mark) 3")
    }

    /// Alone, any grouping is still a card, as before.
    @Test(arguments: ["41111111 11111111", "4 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1", "400000000002", "4111-1111 1111.1111"])
    func aloneItIsReadAsBefore(card: String) { #expect(Self.clean("cartão \(card) fim") == "cartão \(Self.mark) fim") }

    /// Many of these have the digits of a card somewhere in them, with the right last one.
    @Test(arguments: [
        // Coordinates, and other fractions.
        "-23.5505 -46.4111111111111111", "x=812.4111111111111111 y=40", "0,4111111111111111 15",
        // Telephones.
        "11 4111-1111 1111-1111", "+55 11 94111-1111 11 1111-1111", "0800 41 11 11 1111 11 1111",
        // Dates and times.
        "2026 1227 0341 1111", "27/12/2026 03:41:11 4111", "2026-12-27 2026-12-28",
        // Longer numbers and names with digits.
        "99994111111111111111", "15 99994111111111111111 7", "1234567890123454111111111111111", "202412191200004111111111111111", "14111111111111111",
        "15 4111111111111111BR", "15 4111-1111-1111-1111-BR",
        // The key of an invoice.
        "3526 9916 3136 7061 8766 4111 1111 1111 1111 4839 4141",
        // The last digit is wrong.
        "15 4111 1111 1111 1112", "15 4111111111111112"
    ])
    func whatIsNoCardStays(text: String) { #expect(Self.clean(text) == text) }

    /// The groups after a card may make another card with it, and take the start of the number they belong to: all of that number goes.
    @Test(arguments: [
        ("15 4111 1111 1111 1111 102.456.789-09", "15 \(mark)"),
        ("4111 1111 1111 1111 102.456.789-09", mark),
        ("15 4111 1111 1111 1111 102-45-6789", "15 \(mark)"),
        ("123-45-3000 4111 1111 1111 1111", mark),
    ])
    func aNumberTheCardReachesIntoGoesWithIt(text: String, written: String) { #expect(Self.clean(text) == written) }

    @Test func aLineOfTheLogIsWrittenAsTheReports() {
        let line = StderrLogSink.formattedLine(level: .warning, category: "shortcut", message: "step failed reason=no 15 4111 1111 1111 1111\nhere")
        #expect(line == "[warning] [shortcut] step failed reason=no 15 \(Self.mark)\\nhere\n")
    }
}
