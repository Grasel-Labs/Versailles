import Foundation
import Synchronization
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
@testable import VersaillesLinux

@Suite("The same paste rule reads the clipboard for every language and a click by point")
struct PasteRuleTests {
    private let app = AppRef(bundleID: "org.example.Editor", name: "Editor", pid: 7)

    private func tree(title: String, help: String? = nil) -> (AccessibilitySnapshot, ScreenElement) {
        let item = ScreenElement(id: ElementID(rawValue: "e1"), role: .menuItem, rawRole: "AXMenuItem",
                                 title: title, help: help, app: app)
        return (AccessibilitySnapshot(app: app, elements: [item], capturedAt: Date()), item)
    }

    @Test(arguments: ["Paste", "Colar", "Pegar", "Coller", "Einfügen", "Incolla"])
    func localizedPasteMenuReadsTheClipboard(label: String) async {
        let (snapshot, item) = tree(title: label)
        let enrichment = SessionGateEnrichment(readClipboard: { "nota inventada" })
        let step = ActionStep(id: UUID(),
                              action: .click(target: .element(item.id), button: .left, count: 1),
                              origin: .planner)
        let result = await enrichment.enrichment(for: step, snapshot: snapshot)
        #expect(result.clipboard?.textLength == "nota inventada".count)
    }

    @Test func pasteNamedOnlyInTheHelpReadsTheClipboard() async {
        let (snapshot, item) = tree(title: "Custom", help: "Einfügen")
        let enrichment = SessionGateEnrichment(readClipboard: { "nota inventada" })
        let step = ActionStep(id: UUID(),
                              action: .click(target: .element(item.id), button: .left, count: 1),
                              origin: .planner)
        let result = await enrichment.enrichment(for: step, snapshot: snapshot)
        #expect(result.clipboard?.textLength == "nota inventada".count)
    }

    @Test func anotherMenuCommandIsNotPaste() async {
        let (snapshot, item) = tree(title: "Pasta")
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let enrichment = SessionGateEnrichment(readClipboard: {
            reads.withLock { $0 += 1 }
            return "nota inventada"
        })
        let step = ActionStep(id: UUID(),
                              action: .click(target: .element(item.id), button: .left, count: 1),
                              origin: .planner)
        let result = await enrichment.enrichment(for: step, snapshot: snapshot)
        #expect(result.clipboard == nil)
        #expect(reads.withLock { $0 } == 0)
    }

    @Test func aClickByPointOnAPasteItemReadsTheClipboardWhenTheItemIsResolved() async {
        let (snapshot, item) = tree(title: "Colar")
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let enrichment = SessionGateEnrichment(readClipboard: {
            reads.withLock { $0 += 1 }
            return "nota inventada"
        })
        let step = ActionStep(id: UUID(),
                              action: .click(target: .point(Point(x: 10, y: 10)), button: .left, count: 1),
                              origin: .planner)
        let unresolved = await enrichment.enrichment(for: step, snapshot: snapshot)
        #expect(unresolved.clipboard == nil)
        let resolved = await enrichment.enrichment(for: step, snapshot: snapshot, resolvedElement: item)
        #expect(resolved.clipboard?.textLength == "nota inventada".count)
        #expect(reads.withLock { $0 } == 1)
    }
}
