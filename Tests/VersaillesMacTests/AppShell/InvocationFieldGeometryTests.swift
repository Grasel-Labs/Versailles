import AppKit
import Testing
import VersaillesRuntime
@testable import VersaillesMac

/// The typing field must never scroll sideways: its document is wider than the visible
/// area (375 pt in 368 pt), so on focus AppKit centered the overflow and cropped the
/// first glyph — measured at −3.5 pt, exactly (368 − 375) / 2.
@Suite(.enabled(if: TestEnvironment.realDesktop, TestEnvironment.realDesktopOnly), .serialized) @MainActor
struct InvocationFieldGeometryTests {
    private func textView(in view: NSView?) -> NSTextView? {
        guard let view else { return nil }
        if let text = view as? NSTextView, text.isEditable { return text }
        for sub in view.subviews { if let f = textView(in: sub) { return f } }
        return nil
    }

    private func catalog() -> InstalledAppsCatalog {
        InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Calculadora", bundleID: "com.apple.calculator", path: "/System/Applications/Calculator.app"),
            InstalledApp(displayName: "Safari", bundleID: "com.apple.Safari", path: "/Applications/Safari.app"),
        ])
    }

    private func expectNoSidewaysScroll(_ label: String, _ text: NSTextView) {
        guard let scroll = text.enclosingScrollView else {
            Issue.record("\(label): no scroll view")
            return
        }
        let clip = scroll.contentView
        #expect(!scroll.drawsBackground, "\(label): scroll view draws a background")
        #expect(!clip.drawsBackground, "\(label): clip view draws a background")
        #expect(text.frame.width <= scroll.contentSize.width + 0.5,
                "\(label): document \(text.frame.width) wider than visible \(scroll.contentSize.width)")
        #expect(abs(clip.bounds.origin.x) <= 0.5,
                "\(label): clip scrolled sideways by \(clip.bounds.origin.x)")
    }

    @Test(arguments: ["aqua", "darkAqua"])
    func fieldNeverScrollsSideways(look: String) async throws {
        let model = InvocationPanelModel(installedApplications: catalog())
        let window = InvocationPanelWindow(model: model)
        window.panelForTesting.appearance = NSAppearance(named: look == "darkAqua" ? .darkAqua : .aqua)
        model.update(phase: .typing, mode: .textOnly, announcement: nil, audioLevel: 0)
        window.show(onKey: {}, onCancel: {})
        try? await Task.sleep(for: .milliseconds(900))
        let text = try #require(textView(in: window.panelForTesting.contentView))
        expectNoSidewaysScroll("empty", text)

        text.insertText("abre", replacementRange: text.selectedRange())
        try? await Task.sleep(for: .milliseconds(300))
        expectNoSidewaysScroll("one-word", text)
        #expect(model.draft == "abre")

        let fullLine = "abre a pagina da loja e clica em continuar agora mesmo"
        text.insertText(String(fullLine.dropFirst(4)), replacementRange: text.selectedRange())
        try? await Task.sleep(for: .milliseconds(300))
        expectNoSidewaysScroll("full-line", text)
        #expect(model.draft == fullLine)

        text.insertText(" e depois confere o endereco e o pagamento da compra inteira", replacementRange: text.selectedRange())
        try? await Task.sleep(for: .milliseconds(300))
        expectNoSidewaysScroll("many-lines", text)

        // A tagged app pill stays inline and whole.
        text.setSelectedRange(NSRange(location: text.string.count, length: 0))
        text.insertText(" abre o @saf", replacementRange: text.selectedRange())
        try? await Task.sleep(for: .milliseconds(200))
        #expect(model.isMentionPickerOpen, "the @ list opens")
        text.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try? await Task.sleep(for: .milliseconds(300))
        #expect(model.mentionedApplications.map(\.displayName) == ["Safari"], "the @ pill is tagged")
        expectNoSidewaysScroll("with-mention", text)

        window.hide()
    }
}
