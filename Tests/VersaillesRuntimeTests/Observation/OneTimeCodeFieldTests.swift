import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

@Suite("One-time code field labels in ObservationValuePolicy")
struct OneTimeCodeFieldTests {
    private let app = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 42)

    private func field(
        label: String, value: String, rawRole: String = "AXTextField", role: ElementRole = .textField, help: String? = nil
    ) -> ScreenElement {
        ScreenElement(
            id: ElementID(rawValue: "f1"),
            role: role,
            rawRole: rawRole,
            title: label,
            label: label,
            value: value,
            help: help,
            frame: Rect(x: 10, y: 10, width: 160, height: 32),
            isEnabled: true,
            app: app
        )
    }

    @Test("plain code labels with 4 to 8 alphanumeric values are hidden and marked secure", arguments: [
        ("code", "482913"),
        ("Code", "482913"),
        ("Enter code", "A1B2C3"),
        ("Your code", "1234"),
        ("Entrez le code", "12345678"),
        ("Votre code", "987654"),
        ("Code eingeben", "482913"),
        ("Ihr Code", "ab12cd"),
        ("Codice", "482913"),
        ("Código", "482913"),
    ])
    func shortCodeValueIsHiddenAndSecure(label: String, value: String) {
        let element = field(label: label, value: value)
        let result = ObservationValuePolicy.classify(elements: [element])
        #expect(result.hiddenElementIDs.contains(element.id), "\(label) = \(value)")
        #expect(result.secureElementIDs.contains(element.id), "\(label) = \(value)")
    }

    @Test("public code labels remain visible", arguments: [
        ("ZIP code", "94107"),
        ("Postal code", "12345"),
        ("CEP code", "01001"),
        ("Promo code", "SAVE20"),
        ("Coupon code", "DISC10"),
        ("Discount code", "OFF15"),
        ("Country code", "0055"),
        ("Area code", "0110"),
        ("Dial code", "0044"),
        ("Product code", "AB1234"),
        ("Item code", "IT9988"),
        ("SKU code", "SKU123"),
        ("Bar code", "123456"),
        ("QR code", "QR1234"),
        ("Error code", "E4040"),
        ("Status code", "2000"),
        ("Source code", "main42"),
        ("Color code", "FF00AA"),
        ("Class code", "CS101"),
        ("Course code", "MATH1"),
        ("Language code", "ptBR"),
        ("Airport code", "GRU1"),
        ("Booking code", "AB12CD"),
    ])
    func publicCodeRemainsVisible(label: String, value: String) {
        let element = field(label: label, value: value)
        let result = ObservationValuePolicy.classify(elements: [element])
        #expect(!result.hiddenElementIDs.contains(element.id), "\(label) = \(value)")
        #expect(!result.secureElementIDs.contains(element.id), "\(label) = \(value)")
    }

    @Test("code editors, long text, and short values outside 4-8 characters remain visible", arguments: [
        ("Code", "123", "AXTextField", ElementRole.textField),
        ("Code", "123456789", "AXTextField", .textField),
        ("Code", "let x = 1", "AXTextField", .textField),
        ("Code", "main42", "AXTextArea", .textArea),
        ("Code", "func run() { print(1) }", "AXTextArea", .textArea),
    ])
    func editorAndOutOfRangeValuesRemainVisible(label: String, value: String, rawRole: String, role: ElementRole) {
        let element = field(label: label, value: value, rawRole: rawRole, role: role)
        let result = ObservationValuePolicy.classify(elements: [element])
        #expect(!result.hiddenElementIDs.contains(element.id), "\(label) / \(rawRole) = \(value)")
        #expect(!result.secureElementIDs.contains(element.id), "\(label) / \(rawRole) = \(value)")
    }

    @Test("public code hint on help keeps the field visible")
    func publicCodeHelpKeepsVisible() {
        let element = field(label: "Code", value: "94107", help: "Postal code")
        let result = ObservationValuePolicy.classify(elements: [element])
        #expect(!result.hiddenElementIDs.contains(element.id))
        #expect(!result.secureElementIDs.contains(element.id))
    }
}
