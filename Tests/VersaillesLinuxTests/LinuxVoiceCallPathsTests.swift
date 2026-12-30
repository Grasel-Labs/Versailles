import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesLinux

private struct IntegrationApps: FastPathApplicationResolving {
    static let installed = ["notas": "Notas", "notes": "Notas", "safari": "Safari"]
    func resolveApplication(named name: String) -> FastPathApplication? {
        guard let display = Self.installed[TextNormalizer.normalize(name)] else { return nil }
        return FastPathApplication(displayName: display, bundleID: display == "Safari" ? "com.apple.Safari" : "com.example." + display)
    }
    func resolveExactApplication(named name: String) -> FastPathApplication? { resolveApplication(named: name) }
    func isApplicationRunning(bundleID: String) -> Bool? { ["com.example.Notas", "com.apple.Safari"].contains(bundleID) }
}

private func integrationBrowser(_ tabs: [String], value: String? = "Rascunho de teste", field: Bool = true,
                                in role: ElementRole = .textField, subrole: String? = nil,
                                called title: String = "Endereço de entrega", app: String = "com.apple.Safari") -> AccessibilitySnapshot {
    let front = AppRef(bundleID: app, name: "Safari", pid: 1)
    var elements: [ScreenElement] = []
    func add(_ role: ElementRole, _ rawRole: String, _ name: String?, _ depth: Int, _ frame: Rect,
             value: String? = nil, subrole: String? = nil, focused: Bool = false) {
        var element = ScreenElement(id: ElementID(rawValue: "e\(elements.count)"), role: role, rawRole: rawRole, subrole: subrole,
                                    title: name, value: value, frame: frame, isEnabled: true, isFocused: focused, app: front)
        element.depth = depth
        elements.append(element)
    }
    add(.window, "AXWindow", "Página inicial", 0, Rect(x: 0, y: 0, width: 1_200, height: 800))
    if !tabs.isEmpty {
        add(.group, "AXTabGroup", nil, 1, Rect(x: 0, y: 0, width: 1_200, height: 30))
        for (index, tab) in tabs.enumerated() {
            add(.tab, "AXRadioButton", tab, 2, Rect(x: Double(index) * 200, y: 0, width: 200, height: 30))
        }
    }
    var focused: ElementID?
    if field {
        let id = ElementID(rawValue: "e\(elements.count)")
        add(role, role == .textArea ? "AXTextArea" : "AXTextField", title, 1,
            Rect(x: 40, y: 200, width: 400, height: 30), value: value, subrole: subrole, focused: true)
        focused = id
    }
    return AccessibilitySnapshot(app: front, windowTitle: "Página inicial", elements: elements,
                                 capturedAt: .distantPast, focusedElement: focused)
}

private let integrationFormat = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)

/// The microphone under `CalledVoiceIO`, which only calls its target check with `.partly` or `.mixed`.
private final class IntegrationSource: WindowsRequestVoice, @unchecked Sendable {
    let (events, input) = AsyncStream<VoiceEvent>.makeStream()
    func setManualEndpointing(_ manual: Bool) async {}
    func finishUtterance() async {}
    func startListening(locale: String, format: AudioFormat) async throws {}
    func stopListening() async {}
    func speak(_ text: String, voice: String?, locale: String) async throws {}
    func stopSpeaking() async {}
    func say(_ text: String) {
        input.yield(.transcript(Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR",
                                           startedAt: Date(), updatedAt: Date(), providerID: "openai-stt")))
    }
}

@Suite("Linux CalledVoiceIO keeps a tab draft from a measured in-doubt close")
struct LinuxCalledVoiceDraftTests {
    private func transcript(_ said: String, measured: MeasuredVoice?, screen: AccessibilitySnapshot) async -> Transcript? {
        let source = IntegrationSource()
        let apps = IntegrationApps(), reader = FakeAccessibilityReader(snapshots: [screen])
        let fast = FastPathEngine(appResolver: apps)
        let voice = CalledVoiceIO(source, soundPlaying: { true }, isRequest: { _, playing in !playing },
                                  measure: { _ in measured }, isItsTargetHere: { words, value in
                                      await WindowsSessionAssembly.isItsTargetHere(words, measured: value, fastPath: fast,
                                                                                 applications: apps, reader: reader, locale: "pt-BR")
                                  })
        var events = voice.events.makeAsyncIterator()
        voice.goOn()
        try? await voice.startListening(locale: "pt-BR", format: integrationFormat)
        source.say(said)
        source.input.finish()
        var heard: Transcript?
        while let event = await events.next() {
            if case let .transcript(transcript) = event { heard = transcript }
        }
        await voice.stopListening()
        return heard
    }

    @Test("with both in-doubt measurements a visible tab stays over the focused draft",
          arguments: [MeasuredVoice.partly, .mixed], ["fecha a aba do Clube de Xadrez", "fecha a aba do Banco", "fecha aquela aba do Clube de Xadrez", "fecha aquela aba do Banco"])
    func visibleTabStaysOverDraft(measured: MeasuredVoice, said: String) async {
        let tabs = ["Clube de xadrez", "Banco"]
        #expect(await transcript(said, measured: measured, screen: integrationBrowser(tabs)) == nil)
        #expect(await transcript(said, measured: measured, screen: integrationBrowser(tabs, value: ""))?.text == said)
        #expect(await transcript(said, measured: measured, screen: integrationBrowser(tabs, value: "receita de pão", called: "Pesquisar"))?.text == said)
        #expect(await transcript(said, measured: measured, screen: integrationBrowser(tabs, field: false))?.text == said)
        #expect(await transcript(said, measured: measured,
                                 screen: integrationBrowser(tabs, value: "segredo de teste", subrole: "AXSecureTextField", called: "Senha")) == nil)
        #expect(await transcript(said, measured: measured, screen: integrationBrowser(["Receitas de pão"], value: "")) == nil,
                "the tab title still has to be in sight")
    }

    @Test("with both in-doubt measurements Notes does not close over its focused draft")
    func notesStaysOverDraft() async {
        let notes: (String?, String?, String?) -> AccessibilitySnapshot = { value, subrole, title in
            integrationBrowser([], value: value, subrole: subrole, called: title ?? "Endereço de entrega", app: "com.example.Notas")
        }
        #expect(await transcript("fecha o Notas", measured: .partly, screen: notes("Rascunho de teste", nil, nil)) == nil)
        #expect(await transcript("fecha o Notas", measured: .partly, screen: notes("", nil, nil))?.text == "fecha o Notas")
        #expect(await transcript("fecha o Notas", measured: .partly, screen: notes("receita de pão", nil, "Pesquisar"))?.text == "fecha o Notas")
        #expect(await transcript("fecha o Notas", measured: .partly, screen: notes("segredo de teste", "AXSecureTextField", "Senha")) == nil)
        #expect(await transcript("fecha o Notas", measured: .mixed, screen: notes("", nil, nil)) == nil,
                "mixed still permits no non-tab close")
    }
}

/// The wake listening in front of `WindowsSessionAssembly.hasItsTarget`, which may bring nil.
@Suite("Linux WakeController keeps a draft from an unmeasured or in-doubt close", .serialized, .timeLimit(.minutes(2)))
@MainActor
struct LinuxWakeDraftTests {
    @MainActor private final class Bench {
        let clock: SteppedClock, audio: ScriptedWakeAudio, session: ScriptedPresence, status: WakeStatusModel
        let reader: FakeAccessibilityReader, apps: IntegrationApps
        let fast: FastPathEngine, measured: MeasuredVoice?
        var opened: [WakeActivation] = []
        let controller: WakeController

        init(screen: AccessibilitySnapshot, measured: MeasuredVoice?) {
            let clock = SteppedClock(), audio = ScriptedWakeAudio(), session = ScriptedPresence(), status = WakeStatusModel()
            let apps = IntegrationApps(), fast = FastPathEngine(appResolver: apps), reader = FakeAccessibilityReader()
            self.clock = clock
            self.audio = audio
            self.session = session
            self.status = status
            self.apps = apps
            self.fast = fast
            self.measured = measured
            self.reader = reader
            reader.setSnapshots([screen])
            let controller = WakeController(status: status, environment: .init(
                makeAudio: { [audio] in audio }, makeRecognizer: { ScriptedWakeRecognizer() }, unavailability: { _ in nil },
                requestMicrophoneOpened: {}, assistantIsSpeaking: { false }, soundPlaying: { true }, clock: clock), presence: session.presence)
            self.controller = controller
            controller.isForTheAssistant = { HeardVoice.isForTheAssistant($0, fastPath: fast, locale: "pt-BR", soundPlaying: $1) }
            controller.passesWhenNobodyCanTell = { HeardVoice.opensOrClosesByName($0, fastPath: fast, locale: "pt-BR") }
            controller.isItsTargetHere = { words, value in
                await WindowsSessionAssembly.isItsTargetHere(words, measured: value, fastPath: fast,
                                                           applications: apps, reader: reader, locale: "pt-BR")
            }
            controller.measure = { _ in measured }
            controller.open = { [weak self] in self?.opened.append($0); return true }
        }

        func turnOn() async {
            controller.apply(WakeSettings(isEnabled: true, phrases: ["Versailles"], followUpEnabled: true, followUpSeconds: 120, preferredLanguages: ["pt-BR"]))
            await controller.settleForTesting()
        }
        func say(_ words: String) async {
            var call = WakeActivation(source: .followUp, phrase: nil, request: words, soundWhileSaid: true)
            call.written = words
            await controller.called(call)
        }
        func turnOff() async {
            controller.shutdown()
            await controller.settleForTesting()
        }
    }

    @Test("a visible tab close waits for a draft with nil, partly and mixed",
          arguments: [nil as MeasuredVoice?, .partly, .mixed], ["fecha a aba do Clube de Xadrez", "fecha a aba do Banco"])
    func visibleTabStaysOverDraft(measured: MeasuredVoice?, said: String) async {
        let tabs = ["Clube de xadrez", "Banco"]
        let bench = Bench(screen: integrationBrowser(tabs), measured: measured)
        await bench.turnOn()
        await bench.say(said)
        #expect(bench.opened.isEmpty, "draft")
        bench.reader.setSnapshots([integrationBrowser(tabs, value: "")])
        await bench.say(said)
        #expect(bench.opened.map(\.request) == [said], "empty field")
        bench.opened.removeAll()
        bench.reader.setSnapshots([integrationBrowser(tabs, value: "receita de pão", called: "Pesquisar")])
        await bench.say(said)
        #expect(bench.opened.map(\.request) == [said], "search field")
        bench.opened.removeAll()
        bench.reader.setSnapshots([integrationBrowser(["Receitas de pão"], value: "")])
        await bench.say(said)
        if measured == nil {
            #expect(bench.opened.map(\.request) == [said], "without a measurement only the writing is checked")
            bench.opened.removeAll()
            bench.reader.setSnapshots([integrationBrowser(["Receitas de pão"], value: "Rascunho de teste")])
            await bench.say(said)
            #expect(bench.opened.isEmpty, "a filled draft still waits without a measurement")
        } else {
            #expect(bench.opened.isEmpty, "in doubt the tab title must be in sight")
        }
        await bench.turnOff()
    }

    @Test("a named-in-sentence tab close waits for a draft with partly and mixed",
          arguments: [MeasuredVoice.partly, .mixed], ["fecha aquela aba do Clube de Xadrez", "fecha aquela aba do Banco"])
    func namedTabCloseWaitsForDraft(measured: MeasuredVoice, said: String) async {
        let tabs = ["Clube de xadrez", "Banco"]
        let bench = Bench(screen: integrationBrowser(tabs), measured: measured)
        await bench.turnOn()
        await bench.say(said)
        #expect(bench.opened.isEmpty, "draft")
        bench.reader.setSnapshots([integrationBrowser(tabs, value: "")])
        await bench.say(said)
        #expect(bench.opened.map(\.request) == [said], "empty field")
        bench.opened.removeAll()
        bench.reader.setSnapshots([integrationBrowser(tabs, value: "receita de pão", called: "Pesquisar")])
        await bench.say(said)
        #expect(bench.opened.map(\.request) == [said], "search field")
        bench.opened.removeAll()
        bench.reader.setSnapshots([integrationBrowser(["Receitas de pão"], value: "")])
        await bench.say(said)
        #expect(bench.opened.isEmpty, "title not in sight")
        bench.reader.setSnapshots([integrationBrowser(tabs, value: "segredo de teste", subrole: "AXSecureTextField", called: "Senha")])
        await bench.say(said)
        #expect(bench.opened.isEmpty, "secure field")
        await bench.turnOff()
    }

    @Test("an unmeasured named-in-sentence tab close remains unaccepted",
          arguments: ["fecha aquela aba do Clube de Xadrez", "fecha aquela aba do Banco"])
    func unmeasuredNamedTabCloseStaysUnaccepted(said: String) async {
        let tabs = ["Clube de xadrez", "Banco"]
        let bench = Bench(screen: integrationBrowser(tabs, value: ""), measured: nil)
        await bench.turnOn()
        await bench.say(said)
        #expect(bench.opened.isEmpty, "unmeasured speech does not expand")
        bench.reader.setSnapshots([integrationBrowser(tabs, value: "receita de pão", called: "Pesquisar")])
        await bench.say(said)
        #expect(bench.opened.isEmpty, "unmeasured search")
        bench.reader.setSnapshots([integrationBrowser(["Receitas de pão"], value: "")])
        await bench.say(said)
        #expect(bench.opened.isEmpty, "unmeasured without title")
        await bench.turnOff()
    }

    @Test("closing Notes waits for its draft with nil and partly, and stays unexpanded for mixed",
          arguments: [nil as MeasuredVoice?, .partly])
    func notesStaysOverDraft(measured: MeasuredVoice?) async {
        let notes: (String?, String?, String?) -> AccessibilitySnapshot = { value, subrole, title in
            integrationBrowser([], value: value, subrole: subrole, called: title ?? "Endereço de entrega", app: "com.example.Notas")
        }
        let bench = Bench(screen: notes("Rascunho de teste", nil, nil), measured: measured)
        await bench.turnOn()
        await bench.say("fecha o Notas")
        #expect(bench.opened.isEmpty, "draft")
        bench.reader.setSnapshots([notes("", nil, nil)])
        await bench.say("fecha o Notas")
        #expect(bench.opened.map(\.request) == ["fecha o Notas"], "empty field")
        bench.opened.removeAll()
        bench.reader.setSnapshots([notes("receita de pão", nil, "Pesquisar")])
        await bench.say("fecha o Notas")
        #expect(bench.opened.map(\.request) == ["fecha o Notas"], "search field")
        bench.opened.removeAll()
        bench.reader.setSnapshots([notes("segredo de teste", "AXSecureTextField", "Senha")])
        await bench.say("fecha o Notas")
        #expect(bench.opened.isEmpty, "secure field")
        await bench.turnOff()
    }

    @Test("mixed does not expand closing Notes")
    func mixedStillCannotCloseNotes() async {
        let screen = integrationBrowser([], value: "", app: "com.example.Notas")
        let bench = Bench(screen: screen, measured: .mixed)
        await bench.turnOn()
        await bench.say("fecha o Notas")
        #expect(bench.opened.isEmpty)
        await bench.turnOff()
    }
}
