import Foundation
import Testing
import VersaillesCore
@testable import VersaillesLinux

/// With a truncated reading, a page with a purchase word in its address is not taken for a headline.
@Suite("Web page headline with a truncated reading")
struct WebPageHeadlineTests {
    private let app = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 1)

    private func snapshot(truncated: Bool) -> AccessibilitySnapshot {
        let text = ScreenElement(id: ElementID(rawValue: "t"), role: .staticText, rawRole: "AXStaticText",
                                 value: "Este site usa cookies e outras tecnologias para melhorar a experiencia de navegacao e mostrar conteudo relevante aos visitantes interessados.",
                                 frame: Rect(x: 0, y: 0, width: 500, height: 20))
        return AccessibilitySnapshot(app: app, windowTitle: "Pagamento seguro da sua compra internacional", elements: [text],
                                     capturedAt: Date(timeIntervalSince1970: 1), truncated: truncated)
    }

    @Test func truncatedPageWithPurchaseWordInAddressIsNotAHeadline() {
        let shop = URL(string: "https://shop.example.com/pedido/123")!
        let news = URL(string: "https://jornal.example.com/economia/reforma")!
        let title = "Pagamento seguro da sua compra internacional"
        #expect(WebPageClassifier.isOnlyAHeadline(url: shop, title: title, snapshot: snapshot(truncated: false)))
        #expect(!WebPageClassifier.isOnlyAHeadline(url: shop, title: title, snapshot: snapshot(truncated: true)))
        #expect(WebPageClassifier.isOnlyAHeadline(url: news, title: title, snapshot: snapshot(truncated: true)))
    }
}
