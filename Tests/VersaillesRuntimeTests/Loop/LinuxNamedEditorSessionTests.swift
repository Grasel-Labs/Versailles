import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

/// "Escreve bom dia no Mousepad" with Mousepad in front on a document that already has text: in session
/// (real grammar, router, gate and loop; the system is Linux and the applications are made up) the words
/// go to a new item and the open document is left untouched — nothing is typed into it.
@Suite("Write to a named editor on Linux, in session")
struct LinuxNamedEditorSessionTests {
    private struct Catalog: FastPathApplicationResolving {
        let apps: [InstalledApp]
        func resolveApplication(named name: String) -> FastPathApplication? { resolveExactApplication(named: name) }
        func resolveExactApplication(named name: String) -> FastPathApplication? {
            let said = TextNormalizer.normalize(name)
            return apps.first { $0.bundleID == name || TextNormalizer.normalize($0.displayName) == said }
                .map { FastPathApplication(displayName: $0.displayName, bundleID: $0.bundleID, writesText: $0.writesText) }
        }
        func resolveApplication(bundleID: String) -> FastPathApplication? {
            apps.first { $0.bundleID.caseInsensitiveCompare(bundleID) == .orderedSame }
                .map { FastPathApplication(displayName: $0.displayName, bundleID: $0.bundleID, writesText: $0.writesText) }
        }
    }

    @Test("A named editor gets a new item only on Linux", arguments: [
        (HostSystem.linux, "Mousepad", "org.xfce.mousepad", "escreve bom dia no Mousepad", true),
        (HostSystem.mac, "Notas", "com.apple.Notes", "escreve bom dia no Notas", false),
        (HostSystem.windows, "Bloco de Notas", #"C:\Windows\System32\notepad.exe"#, "escreve bom dia no Bloco de Notas", false),
    ])
    func namedEditorDestination(_ system: HostSystem, _ name: String, _ bundleID: String, _ said: String, _ makesNewItem: Bool) async {
        var editor = ItemMac.editor(name, bundleID, pid: 501, menu: "New Document")
        editor.pages = ["CONTEUDO QUE JA EXISTE NAO APAGAR"]
        editor.cursor = 0
        let mac = ItemMac(front: name, [editor])
        let catalog = Catalog(apps: [InstalledApp(displayName: name, bundleID: bundleID, path: "/tmp/editor.desktop", writesText: system == .linux)])
        var engine = TurnRouterEngine(fastPath: FastPathEngine(appResolver: catalog, system: system),
                                       generator: WritingByVoiceTests.Model(plans: [], texts: ["bom dia"]))
        engine.textModelWait = TextModelWaitLimits(firstText: .seconds(60), betweenText: .seconds(60), firstTextBeforeNewTry: .seconds(60))
        let overlay = LoopFakeOverlay(confirmationBehavior: .deny())
        let coordinator = SessionCoordinator(
            dependencies: .init(
                router: WritingRouter(engine: engine),
                gate: SafetyStepGate(ownProcessIdentity: AgentProcessIdentity(pids: [ItemMac.own.pid], bundleIDPrefixes: ["dev.versailles"], processNames: ["Versailles"]), preferencesStore: InMemoryConfirmationPreferencesStore()),
                executor: FakeStepExecutor(customHandler: { mac.perform($0) }),
                observer: mac, voice: FakeVoiceIO(), overlay: overlay, journal: ActionJournal(),
                eventBus: EventBus(), diagnostics: { _ in }, frontWaiter: mac, newItemMenuProbe: mac, openApplications: mac),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(1), speakReplies: false),
            applicationResolver: catalog, system: system, timeSource: mac.clock)
        await coordinator.runTurn(transcript: Transcript(id: UUID(), text: said, isFinal: true, locale: "pt-BR", startedAt: Date(), updatedAt: Date(), providerID: "test", origin: .shortcut))
        await coordinator.stop()
        let pages = mac.pages(name)
        if makesNewItem {
            #expect(pages == ["CONTEUDO QUE JA EXISTE NAO APAGAR", "bom dia"], "\(system) \(pages) \(mac.done)")
        } else {
            #expect(pages.count == 1 && pages[0].hasPrefix("CONTEUDO QUE JA EXISTE NAO APAGAR") && pages[0].hasSuffix("bom dia"),
                    "\(system) \(pages) \(mac.done)")
        }
        #expect(mac.done.contains("cmd+n \(name)") == makesNewItem, "\(system) \(mac.done)")
        #expect(await overlay.confirmationRequests.isEmpty, "\(system) \(mac.done)")
    }

    /// Deterministic catalog by name (first match), like `InstalledAppResolver` over equal names:
    /// two editors whose translated name is the same word. Used to probe which one a request reaches.
    private struct FirstByNameCatalog: FastPathApplicationResolving {
        let apps: [InstalledApp]
        func resolveApplication(named name: String) -> FastPathApplication? { resolveExactApplication(named: name) }
        func resolveExactApplication(named name: String) -> FastPathApplication? {
            let said = TextNormalizer.normalize(name)
            return apps.first { $0.bundleID == name || TextNormalizer.normalize($0.displayName) == said || $0.alternateNames.contains { TextNormalizer.normalize($0) == said } }
                .map { FastPathApplication(displayName: $0.displayName, bundleID: $0.bundleID, writesText: $0.writesText) }
        }
        func resolveApplication(bundleID: String) -> FastPathApplication? {
            apps.first { $0.bundleID.caseInsensitiveCompare(bundleID) == .orderedSame }
                .map { FastPathApplication(displayName: $0.displayName, bundleID: $0.bundleID, writesText: $0.writesText) }
        }
        func sameNameApplications(for name: String) -> [FastPathApplication] {
            let said = TextNormalizer.normalize(name)
            return apps.filter { TextNormalizer.normalize($0.displayName) == said || $0.alternateNames.contains { TextNormalizer.normalize($0) == said } }
                .map { FastPathApplication(displayName: $0.displayName, bundleID: $0.bundleID, writesText: $0.writesText) }
        }
    }

    /// Sonda (caso do revisor 1): dois editores com o mesmo nome traduzido. "escreve bom dia no Editor
    /// de Texto" nao pode cair num deles por ordem do catalogo: na duvida, modelo/pergunta, nunca a frente.
    @Test func anAmbiguousSpokenNameWritesNowhereLocally() async {
        var a = ItemMac.editor("Editor A", "org.example.editor.a", pid: 601, menu: "New Document")
        a.pages = ["DOC A"]; a.cursor = 0
        var b = ItemMac.editor("Editor B", "org.example.editor.b", pid: 602, menu: "New Document")
        b.pages = ["DOC B"]; b.cursor = 0
        let mac = ItemMac(front: "Editor B", [a, b])
        let catalog = FirstByNameCatalog(apps: [
            InstalledApp(displayName: "Editor A", bundleID: "org.example.editor.a", path: "/usr/share/applications/a.desktop", alternateNames: ["Editor de Texto"], writesText: true),
            InstalledApp(displayName: "Editor B", bundleID: "org.example.editor.b", path: "/usr/share/applications/b.desktop", alternateNames: ["Editor de Texto"], writesText: true),
        ])
        var engine = TurnRouterEngine(fastPath: FastPathEngine(appResolver: catalog, system: .linux),
                                       generator: WritingByVoiceTests.Model(plans: [], texts: ["bom dia"]))
        engine.textModelWait = TextModelWaitLimits(firstText: .seconds(60), betweenText: .seconds(60), firstTextBeforeNewTry: .seconds(60))
        let overlay = LoopFakeOverlay(confirmationBehavior: .deny())
        let coordinator = SessionCoordinator(
            dependencies: .init(
                router: WritingRouter(engine: engine),
                gate: SafetyStepGate(ownProcessIdentity: AgentProcessIdentity(pids: [ItemMac.own.pid], bundleIDPrefixes: ["dev.versailles"], processNames: ["Versailles"]), preferencesStore: InMemoryConfirmationPreferencesStore()),
                executor: FakeStepExecutor(customHandler: { mac.perform($0) }),
                observer: mac, voice: FakeVoiceIO(), overlay: overlay, journal: ActionJournal(),
                eventBus: EventBus(), diagnostics: { _ in }, frontWaiter: mac, newItemMenuProbe: mac, openApplications: mac),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(1), speakReplies: false),
            applicationResolver: catalog, system: .linux, timeSource: mac.clock)
        let engine2 = FastPathEngine(appResolver: catalog, system: .linux)
        let place = engine2.textPlace(in: "escreve bom dia no Editor de Texto")
        print("probe textPlace -> app=\(place?.application?.bundleID ?? "nil") kind=\(String(describing: place?.kind))")
        await coordinator.runTurn(transcript: Transcript(id: UUID(), text: "escreve bom dia no Editor de Texto", isFinal: true, locale: "pt-BR", startedAt: Date(), updatedAt: Date(), providerID: "test", origin: .shortcut))
        await coordinator.stop()
        print("probe done=\(mac.done) pagesA=\(mac.pages("Editor A")) pagesB=\(mac.pages("Editor B")) typed=\(mac.allTyped)")
        // Esperado apos o conserto: nada digitado em nenhum dos dois (modelo/pergunta).
        #expect(mac.allTyped.isEmpty, "done=\(mac.done) A=\(mac.pages("Editor A")) B=\(mac.pages("Editor B"))")
        #expect(mac.pages("Editor A") == ["DOC A"] && mac.pages("Editor B") == ["DOC B"])
    }

    /// Sonda (caso do revisor 2): janela chamada "Pluma.txt" em frente, num editor ja aberto (outro
    /// programa). O pedido nomeia o Pluma: o ditado nao pode ir para o editor em frente.
    @Test func anotherEditorsWindowWithThatTitleDoesNotTakeTheDictation() async {
        var front = ItemMac.editor("OutroEditor", "org.example.other", pid: 701, menu: "New Document")
        front.pages = ["DOC DO OUTRO EDITOR"]; front.cursor = 0; front.title = "Pluma.txt"
        var pluma = ItemMac.editor("Pluma", "org.example.pluma", pid: 702, menu: "New Document")
        pluma.pages = ["DOC DO PLUMA"]; pluma.cursor = 0; pluma.title = "Pluma.txt — Pluma"
        let mac = ItemMac(front: "OutroEditor", [front, pluma])
        let catalog = FirstByNameCatalog(apps: [
            InstalledApp(displayName: "OutroEditor", bundleID: "org.example.other", path: "/usr/share/applications/other.desktop", writesText: true),
            InstalledApp(displayName: "Pluma", bundleID: "org.example.pluma", path: "/usr/share/applications/pluma.desktop", writesText: true),
        ])
        var engine = TurnRouterEngine(fastPath: FastPathEngine(appResolver: catalog, system: .linux),
                                       generator: WritingByVoiceTests.Model(plans: [], texts: ["bom dia"]))
        engine.textModelWait = TextModelWaitLimits(firstText: .seconds(60), betweenText: .seconds(60), firstTextBeforeNewTry: .seconds(60))
        let overlay = LoopFakeOverlay(confirmationBehavior: .deny())
        let coordinator = SessionCoordinator(
            dependencies: .init(
                router: WritingRouter(engine: engine),
                gate: SafetyStepGate(ownProcessIdentity: AgentProcessIdentity(pids: [ItemMac.own.pid], bundleIDPrefixes: ["dev.versailles"], processNames: ["Versailles"]), preferencesStore: InMemoryConfirmationPreferencesStore()),
                executor: FakeStepExecutor(customHandler: { mac.perform($0) }),
                observer: mac, voice: FakeVoiceIO(), overlay: overlay, journal: ActionJournal(),
                eventBus: EventBus(), diagnostics: { _ in }, frontWaiter: mac, newItemMenuProbe: mac, openApplications: mac),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(1), speakReplies: false),
            applicationResolver: catalog, system: .linux, timeSource: mac.clock)
        await coordinator.runTurn(transcript: Transcript(id: UUID(), text: "escreve bom dia no Pluma", isFinal: true, locale: "pt-BR", startedAt: Date(), updatedAt: Date(), providerID: "test", origin: .shortcut))
        await coordinator.stop()
        #expect(mac.pages("OutroEditor") == ["DOC DO OUTRO EDITOR"], "done=\(mac.done)")
        let plumaPages = mac.pages("Pluma")
        #expect(plumaPages.first == "DOC DO PLUMA" && plumaPages.count <= 2 && plumaPages.dropFirst().allSatisfy { $0 == "bom dia" }, "done=\(mac.done) pluma=\(plumaPages)")
    }
}
