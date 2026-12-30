import Foundation
import Testing
@testable import VersaillesCore

@Suite("Paid follow labels with trailing words and invisible characters")
struct PaidFollowEdgeTests {
    private func control(_ label: String) -> ScreenElement {
        ScreenElement(
            id: ElementID(rawValue: "follow"),
            role: .link,
            rawRole: "AXLink",
            title: label,
            label: label,
            app: AppRef(bundleID: "dev.test.browser", name: "Browser", pid: 3)
        )
    }

    @Test("prices and payment methods after a name still charge regardless of trailing words or invisible characters", arguments: [
        "Follow Ana $50 per video",
        "Follow Ana $50 right now",
        "Seguir Ana R$ 50 hoje mesmo",
        "Follow Ana 20 USD per post",
        "Follow Ana with PayPal account",
        "Follow Ana com cartão de crédito agora",
        "Follow Ana com Pix hoje",
        "Follow Ana · 9\u{200B},90/m\u{200B}es",
        "Follow Ana · 9\u{200D},90/m\u{200C}es",
        "Follow Ana with Pay\u{200B}Pal",
        "Follow Ana with Pay\u{00AD}Pal",
    ])
    func trailingAndInvisibleStillCharge(_ label: String) {
        let element = control(label)
        #expect(PaidFollow.charges(element), "\(label.debugDescription)")
    }

    @Test("prices at the start of a name stay free as before", arguments: [
        "Follow 5 Dollar Dinners",
        "Follow $5 Meals",
        "Subscribe to $100 Startups",
        "Subscribe to Fun with Card Tricks",
    ])
    func namesStartingWithPriceStayFree(_ label: String) {
        let element = control(label)
        #expect(!PaidFollow.charges(element), "\(label)")
        #expect(PaidFollow.price(on: element) == nil, "\(label)")
    }

    @Test("store names ending in a price keep their current classification")
    func storeNamePriceUnchanged() {
        let element = control("Seguir Loja R$1,99")
        #expect(PaidFollow.charges(element))
    }

    @Test("invisible characters are stripped from extracted price text")
    func priceTextHasNoInvisibleChars() {
        let price = PaidFollow.price(on: control("Follow Ana · 9\u{200B},90/m\u{200B}es"))
        #expect(price == "9,90/mes", "\(String(describing: price))")
    }
}
