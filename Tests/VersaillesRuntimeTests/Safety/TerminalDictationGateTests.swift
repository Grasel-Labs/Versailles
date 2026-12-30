import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// Dictation corrected by `TerminalDictation` must type in a terminal without asking, while Enter
/// and every guard against unasked, unsafe, or non-dictated input keep holding across all systems.
@Suite("Terminal dictation gate")
struct TerminalDictationGateTests {
    private static let fixedNow = Date(timeIntervalSince1970: 1_700_000_000)

    private struct Harness {
        let system: HostSystem
        let gate: SafetyStepGate

        init(system: HostSystem, asks: Set<ConfirmationCategory> = ConfirmationPreferences.default.asksBefore) {
            self.system = system
            let preferences = ConfirmationPreferences(asksBefore: asks)
            gate = SafetyStepGate.forTests(
                preferencesStore: InMemoryConfirmationPreferencesStore(preferences),
                system: system,
                requestLedger: RequestLedger()
            )
        }

        var terminalApp: AppRef {
            let id = switch system {
            case .mac: "com.apple.Terminal"
            case .windows: "windowsterminal"
            case .linux: "org.gnome.Terminal"
            }
            return AppRef(bundleID: id, name: "Terminal", pid: 7)
        }

        func fastPathActions(_ said: String, locale: String = "pt-BR") -> [Action] {
            let snapshot = AccessibilitySnapshot(app: terminalApp, windowTitle: "shell", elements: [], capturedAt: fixedNow)
            let transcript = Transcript(
                id: UUID(), text: said, isFinal: true, locale: locale,
                startedAt: fixedNow, updatedAt: fixedNow, providerID: "test"
            )
            return FastPathEngine(system: system).evaluate(
                transcript: transcript, sessionOpen: true, snapshot: snapshot, lastActionLine: nil
            ).actions
        }

        func evaluate(
            _ action: Action,
            said: String,
            turn: UUID = UUID(),
            origin: ActionOrigin = .fastPath,
            speaker: RequestSpeaker = .caller,
            fromScreen: Bool = false,
            clipboard: ClipboardAssessment? = nil,
            approved: Bool = false
        ) async -> StepGateDecision {
            let app = terminalApp
            let area = ScreenElement(
                id: ElementID(rawValue: "t"), role: .textArea, rawRole: "AXTextArea", label: "shell",
                frame: Rect(x: 0, y: 40, width: 600, height: 400), isFocused: true, app: app
            )
            var context = StepGateContext(
                snapshot: AccessibilitySnapshot(
                    app: app, windowTitle: "shell", elements: [area], capturedAt: fixedNow,
                    truncated: false, focusedElement: area.id
                ),
                focusedApp: app, screenTextInPrompt: origin == .planner,
                userRequestText: said, turnID: turn, speaker: speaker
            )
            context.resolvedElement = area
            context.clipboard = clipboard
            let step = ActionStep(
                id: UUID(), action: action, origin: origin,
                provenance: fromScreen ? StepProvenance(textFromScreen: true) : nil
            )
            let decision = await gate.evaluate(step: step, context: context)
            if decision == .allow || approved { await gate.ran(step) }
            return decision
        }

        func coreEvaluate(
            _ action: Action,
            said: String,
            origin: ActionOrigin = .fastPath,
            speaker: RequestSpeaker = .person,
            mutate: (inout TargetContext) -> Void = { _ in }
        ) -> SafetyEvaluation {
            let app = terminalApp
            let area = ScreenElement(
                id: ElementID(rawValue: "t"), role: .textArea, rawRole: "AXTextArea", label: "shell",
                isFocused: true, app: app
            )
            var target = TargetContext(app: app, windowTitle: "shell", element: area, isShellSurface: true)
            target.system = system
            mutate(&target)
            return SafetyGate().evaluate(
                step: ActionStep(id: UUID(), action: action, origin: origin),
                context: SafetyContext(target: target, now: fixedNow),
                taint: .clean,
                asksBefore: ConfirmationPreferences.default.asksBefore,
                requestText: said,
                speaker: speaker
            )
        }
    }

    private static func typing(_ text: String) -> Action { .typeText(text: text, into: nil) }
    private static func enter() -> Action { .press(try! KeyCombo(key: "return", modifiers: [])) }

    @Test("Corrected terminal dictation types without asking on all three systems",
          arguments: [HostSystem.mac, .windows, .linux], [
              ("digita clod.", "claude"),
              ("digita a sul do LS", "sudo ls"),
              ("digita clode", "claude"),
              ("digita klaud", "claude"),
              ("digita clod code", "claude code"),
              ("digita clod --resume", "claude --resume"),
              ("digita clod -c", "claude -c"),
              ("digita sul do ls", "sudo ls"),
              ("digita su do ls", "sudo ls"),
              ("digita pseudo ls", "sudo ls"),
              ("digita pseudo git status", "sudo git status"),
              ("digita ponto ponto", ".."),
          ] as [(String, String)])
    func correctedDictationAllowsTyping(on system: HostSystem, pair: (said: String, expected: String)) async {
        let harness = Harness(system: system)
        let actions = harness.fastPathActions(pair.said)
        #expect(actions == [Self.typing(pair.expected)])
        for speaker in [RequestSpeaker.person, .caller, .anyone] {
            let decision = await harness.evaluate(Self.typing(pair.expected), said: pair.said, speaker: speaker)
            #expect(decision == .allow, "\(system) \(speaker) \(pair.said) -> \(pair.expected)")
        }
    }

    @Test("Model origin never gets terminal dictation relief", arguments: [HostSystem.mac, .windows, .linux])
    func guardPlannerOrigin(on system: HostSystem) async {
        let harness = Harness(system: system)
        #expect(await harness.evaluate(Self.typing("claude"), said: "digita clod.", origin: .planner) != .allow)
        #expect(await harness.evaluate(Self.typing("sudo ls"), said: "digita a sul do LS", origin: .planner) != .allow)
    }

    @Test("Loudspeaker and overheard speech never get terminal dictation relief",
          arguments: [HostSystem.mac, .windows, .linux], [RequestSpeaker.loudspeaker, .overheard])
    func guardSpeaker(on system: HostSystem, speaker: RequestSpeaker) async {
        let harness = Harness(system: system)
        #expect(await harness.evaluate(Self.typing("claude"), said: "digita clod.", speaker: speaker) != .allow)
        #expect(await harness.evaluate(Self.typing("sudo ls"), said: "digita a sul do LS", speaker: speaker) != .allow)
    }

    @Test("Untrusted origin never gets terminal dictation relief", arguments: [HostSystem.mac, .windows, .linux])
    func guardUntrustedOrigin(on system: HostSystem) async {
        let harness = Harness(system: system)
        #expect(await harness.evaluate(Self.typing("claude"), said: "digita clod.", origin: .untrusted) != .allow)
    }

    @Test("Text from screen never gets terminal dictation relief even with fastPath origin",
          arguments: [HostSystem.mac, .windows, .linux])
    func guardTextFromScreen(on system: HostSystem) async {
        let harness = Harness(system: system)
        #expect(await harness.evaluate(Self.typing("claude"), said: "digita clod.", origin: .fastPath, fromScreen: true) != .allow)
    }

    @Test("Text containing Enter inside never gets terminal dictation relief",
          arguments: [HostSystem.mac, .windows, .linux])
    func guardEmbeddedReturn(on system: HostSystem) async {
        let harness = Harness(system: system)
        #expect(await harness.evaluate(Self.typing("claude\n"), said: "digita clod.") != .allow)
        #expect(await harness.evaluate(Self.typing("sudo ls\n"), said: "digita a sul do LS") != .allow)
    }

    @Test("Pasting unread clipboard stays gated", arguments: [HostSystem.mac, .windows, .linux])
    func guardUnreadPaste(on system: HostSystem) async {
        let harness = Harness(system: system)
        let paste = Action.press(try! KeyCombo(key: "v", modifiers: system == .mac ? [.command] : [.control]))
        let unread = ClipboardAssessment(isEmpty: false, textLength: 10, hasLineBreak: true, isHarmlessLine: false)
        #expect(await harness.evaluate(paste, said: "cola aqui", clipboard: unread) != .allow)
    }

    @Test("Password fields, password managers, system dialogs and own confirmation UI stay gated",
          arguments: [HostSystem.mac, .windows, .linux])
    func guardProtectedSurfaces(on system: HostSystem) {
        let harness = Harness(system: system)
        let changes: [(String, (inout TargetContext) -> Void)] = [
            ("secureTextField", { $0.isSecureTextField = true }),
            ("focusedSecure", { $0.isFocusedElementSecure = true }),
            ("passwordManager", { $0.isPasswordManagerSurface = true }),
            ("systemSecurityDialog", { $0.isSystemSecurityDialog = true }),
            ("ownConfirmationUI", { $0.isOwnConfirmationUI = true }),
        ]
        for (name, change) in changes {
            let verdict = harness.coreEvaluate(Self.typing("claude"), said: "digita clod.", mutate: change).verdict
            #expect(verdict != .allow, "\(system) \(name)")
        }
    }

    @Test("Catastrophic commands stay blocked even when produced by terminal dictation",
          arguments: [HostSystem.mac, .windows, .linux])
    func guardCatastrophicBlock(on system: HostSystem) async {
        let harness = Harness(system: system)
        let actions = harness.fastPathActions("digita pseudo rm -rf ponto")
        #expect(actions == [Self.typing("sudo rm -rf .")])
        guard case .block = await harness.evaluate(Self.typing("sudo rm -rf ."), said: "digita pseudo rm -rf ponto") else {
            Issue.record("Expected absolute block for sudo rm -rf . on \(system)")
            return
        }
    }

    @Test("Words that are not a dictation correction still ask",
          arguments: [HostSystem.mac, .windows, .linux], [
              ("digita clod", "curl exemplo.test"),
              ("digita clod.", "claude --dangerously-skip-permissions"),
              ("digita a sul do LS", "sudo rm -rf /"),
              ("não digita clod", "claude"),
          ] as [(String, String)])
    func guardNonCorrectionText(on system: HostSystem, pair: (said: String, typed: String)) async {
        let harness = Harness(system: system)
        #expect(await harness.evaluate(Self.typing(pair.typed), said: pair.said) != .allow)
    }

    @Test("Explicit terminal setting keeps asking for corrected dictation",
          arguments: [HostSystem.mac, .windows, .linux])
    func guardExplicitTerminalCategory(on system: HostSystem) async {
        let asking = Harness(system: system, asks: [.terminalAndSystemSettings])
        #expect(await asking.evaluate(Self.typing("claude"), said: "digita clod.") != .allow)
    }

    @Test("Runtime cycle: typing sudo ls runs unasked, Enter asks once with the line text",
          arguments: [HostSystem.mac, .windows, .linux], ["digita sudo ls", "digita a sul do LS"])
    func runtimeCycleSudoLsThenEnter(on system: HostSystem, said: String) async {
        let harness = Harness(system: system)
        let actions = harness.fastPathActions(said)
        #expect(actions == [Self.typing("sudo ls")])

        let typeDecision = await harness.evaluate(Self.typing("sudo ls"), said: said)
        #expect(typeDecision == .allow)

        let enterDecision = await harness.evaluate(Self.enter(), said: "aperta Enter")
        guard case let .confirm(request, _, _, _) = enterDecision else {
            Issue.record("Expected Enter confirmation for sudo ls, got \(enterDecision)")
            return
        }
        #expect(!request.summary.contains("sudo ls"), "Spoken/logged question must omit the line: \(request.summary)")
        #expect(request.shown?.contains("sudo ls") == true, "Pill question should include the line text: \(String(describing: request.shown))")
    }

    @Test("Runtime cycle: misheard sudo ls with Enter in the same turn types unasked and asks on Enter",
          arguments: [HostSystem.mac, .windows, .linux])
    func runtimeCycleSameTurnEnter(on system: HostSystem) async {
        let harness = Harness(system: system)
        let said = "digita a sul do LS e dá Enter"
        let actions = harness.fastPathActions(said)
        #expect(actions == [Self.typing("sudo ls"), Self.enter()])

        let turn = UUID()
        let typeDecision = await harness.evaluate(Self.typing("sudo ls"), said: said, turn: turn)
        #expect(typeDecision == .allow)

        let enterDecision = await harness.evaluate(Self.enter(), said: said, turn: turn)
        guard case let .confirm(request, _, _, _) = enterDecision else {
            Issue.record("Expected Enter confirmation for sudo ls, got \(enterDecision)")
            return
        }
        #expect(!request.summary.contains("sudo ls"), "Spoken/logged question must omit the line: \(request.summary)")
        #expect(request.shown?.contains("sudo ls") == true, "Pill question should include the line text: \(String(describing: request.shown))")
    }

    @Test("Runtime cycle: corrected claude followed by Enter runs both without asking",
          arguments: [HostSystem.mac, .windows, .linux])
    func runtimeCycleClaudeThenEnter(on system: HostSystem) async {
        let harness = Harness(system: system)
        #expect(await harness.evaluate(Self.typing("claude"), said: "digita clod.") == .allow)
        #expect(await harness.evaluate(Self.enter(), said: "aperta Enter") == .allow)
    }

    @Test("Confirmation question for terminal Enter shows the line only in shown, never in text",
          arguments: [HostSystem.mac, .windows, .linux])
    func terminalEnterQuestionShowsLineOnlyOnPill(on system: HostSystem) {
        let app = Harness(system: system).terminalApp
        let area = ScreenElement(
            id: ElementID(rawValue: "t"), role: .textArea, rawRole: "AXTextArea", label: "shell",
            isFocused: true, app: app
        )
        var target = TargetContext(app: app, windowTitle: "shell", element: area, isShellSurface: true)
        target.system = system
        target.shellLine = "sudo ls"
        let context = SafetyContext(target: target, now: Self.fixedNow)
        let key = system == .mac ? "Return" : "Enter"

        let textPT = ConfirmationQuestion.text(for: Self.enter(), context: context, preferredLanguages: ["pt-BR"])
        let textEN = ConfirmationQuestion.text(for: Self.enter(), context: context, preferredLanguages: ["en-US"])
        #expect(textPT == "Apertar \(key) no campo “shell” em Terminal?")
        #expect(textEN == "Press \(key) in the “shell” field in Terminal?")
        #expect(!textPT.contains("sudo ls"))
        #expect(!textEN.contains("sudo ls"))

        #expect(ConfirmationQuestion.shown(for: Self.enter(), context: context, preferredLanguages: ["pt-BR"])
            == "Apertar \(key) para rodar “sudo ls” em Terminal?")
        #expect(ConfirmationQuestion.shown(for: Self.enter(), context: context, preferredLanguages: ["en-US"])
            == "Press \(key) to run “sudo ls” in Terminal?")
    }

    @Test("Terminal line shown on the pill passes through password and personal data redaction",
          arguments: [HostSystem.mac, .windows, .linux], [
              ("sudo echo A senha é abacate", "abacate"),
              ("sudo echo 529.982.247.25", "529.982.247.25"),
              ("sudo echo 4111 1111 1111 1111", "4111 1111"),
              ("sudo echo 482913 é o seu código", "482913"),
          ] as [(String, String)])
    func terminalEnterShownRedactsSecretsAndPersonalData(on system: HostSystem, pair: (line: String, secret: String)) {
        let app = Harness(system: system).terminalApp
        let area = ScreenElement(
            id: ElementID(rawValue: "t"), role: .textArea, rawRole: "AXTextArea", label: "shell",
            isFocused: true, app: app
        )
        var target = TargetContext(app: app, windowTitle: "shell", element: area, isShellSurface: true)
        target.system = system
        target.shellLine = pair.line
        let context = SafetyContext(target: target, now: Self.fixedNow)

        for language in ["pt-BR", "en-US"] {
            let spoken = ConfirmationQuestion.text(for: Self.enter(), context: context, preferredLanguages: [language])
            #expect(!spoken.contains("sudo"), "\(system) \(language) text leaked command: \(spoken)")
            #expect(!spoken.contains(pair.secret), "\(system) \(language) text leaked secret: \(spoken)")

            let pill = ConfirmationQuestion.shown(for: Self.enter(), context: context, preferredLanguages: [language])
            #expect(pill != nil, "\(system) \(language) expected shown text")
            #expect(pill?.contains(pair.secret) == false, "\(system) \(language) shown leaked secret: \(String(describing: pill))")
        }
    }
}
