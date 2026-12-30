import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

/// What the lines of this system alone remember.
struct OwnPageState {
    /// The voices that say the answers, where they are not the system's.
    var answers: WindowsVoiceModels?
    var answersPhase = WindowsVoiceModels.Phase.idle
    /// What the test of the microphone hears, shown while it runs.
    var heard = ""
}

/// What Settings asks of the desktop, and how it is joined to the app: what `WindowsSettings+System.swift` is on Windows.
extension WindowsSettings {
    public init(assembly: WindowsSessionAssembly, host: WindowsUIHost) {
        let permissions = WindowsPermissionsProvider()
        let transport = URLSessionTransport()
        let open: @Sendable (URL) async -> Void = { page in
            do { try await assembly.applications.open(url: page) } catch { WindowsTrace.log("settings: the page did not open: \(error)") }
        }
        let version = Self.installedVersion() ?? "dev", language = Locale.preferredLanguages.first
        // By the file that runs and not by `Bundle`, which believes a variable of the environment: a report goes only where the package says.
        let program = processExecutablePath(pid: getpid()).map { URL(fileURLWithPath: $0) }
        let sender: (any FailureReportSending)? = Self.configuredReportEndpoint(beside: program).flatMap { try? HTTPFailureReportSender(endpoint: $0) }
        var outside = Outside(
            open: { host.openSettings($0, section: $1) },
            update: { host.updateSettings($0) },
            close: { host.closeSettings() },
            setFailureLog: { on in
                try? await assembly.failureLog.setEnabled(on)
                if !on { WindowsTrace.removeAllFiles() }
            },
            beginMicrophoneTest: { await assembly.beginMicrophoneTest(onLevel: $0, onEnded: $1) },
            stopMicrophoneTest: { await assembly.stopMicrophoneTest() },
            isSettingsHeldByPerson: { host.isSettingsHeld },
            setTheme: { host.setTheme($0) },
            microphone: { await permissions.status(.microphone) },
            openMicrophoneSettings: { await permissions.openSystemSettings(for: .microphone) },
            openSoundSettings: { await permissions.openSystemSettings(for: .microphone) },
            openPage: open,
            openCalculator: { await assembly.openCalculator() },
            computer: { await WindowsHardwareProfileProvider().current() },
            version: Self.installedVersion(),
            loginItem: LinuxLoginItem(),
            sessionPartsChanged: { assembly.sessionPartsChanged() },
            acceptsClaudeRisk: { await Self.askAboutClaudeRisk(host) },
            showClaudeNotice: { _ = await host.ask(ClaudeCodeRiskNotice.title(), ClaudeCodeRiskNotice.body(), yes: nil) },
            setSilent: { await assembly.setSilentMode($0) },
            voiceResidencyChanged: { Task { await assembly.voiceSettingsChanged() } },
            wakeChanged: { _ in Task { await assembly.voiceSettingsChanged() } },
            refreshWake: { Task { @MainActor in assembly.voiceSession.wake?.controller?.refresh() } },
            wakeTest: { await assembly.wakeTestSnapshot() },
            setWakeTesting: { await assembly.setWakeTesting($0) },
            retryWake: { await assembly.retryWake() },
            acceptWakeTestForm: { await assembly.acceptWakeTestForm($0) },
            setShortcut: { host.setShortcut($0, name: $1) },
            showLevel: { host.showSettingsLevel($0) },
            openURL: { page in
                guard page.scheme?.lowercased() == "https" else { return }
                Task { await open(page) }
            },
            openSignIn: { SignInSystem.openBrowser($0) },
            failureLog: assembly.failureLog,
            removeTraceLogs: { WindowsTrace.removeAllFiles() },
            reportEnvironment: {
                let computer = await WindowsHardwareProfileProvider().current()
                return FailureReportEnvironment(appVersion: version, systemName: "Linux", systemVersion: Self.systemName(of: computer),
                                                localeIdentifier: language ?? Locale.current.identifier, macModel: nil)
            },
            reportSender: sender,
            copyToClipboard: { host.copy($0) },
            // Not known yet when it is asked: the window says it later (`takeOwn`).
            saveReportFile: { host.save(String(decoding: $0, as: UTF8.self), as: "Versailles.json") ? nil : false },
            setupFinished: { assembly.historySites.setupFinished() },
            test: { entry, configuration in
                await ProviderConnectionTester(secretStore: assembly.secrets, transport: transport,
                                               configuration: configuration).test(entry)
            },
            testPaid: { entry, configuration in
                await ProviderConnectionTester(secretStore: assembly.secrets, transport: transport,
                                               configuration: configuration).testJevWithRealCall(entry)
            })
        outside.device = onLinux(outside.device)
        outside.testBySpeaking(on: assembly)
        self.init(store: assembly.configurationStore, secrets: assembly.secrets, voice: assembly.voiceModels, outside: outside,
                  transport: transport)
        assembly.join(self)
        let answers = assembly.answerVoices
        turns.yield { await $0.hear(answers) }
    }

    /// The person's yes to using their Claude plan here, asked once, with the notice the Mac app shows. "No" is the default.
    private static func askAboutClaudeRisk(_ host: WindowsUIHost) async -> Bool {
        let consent = ClaudeCodeRiskConsent()
        if consent.isAccepted { return true }
        guard await host.ask(ClaudeCodeRiskNotice.title(), ClaudeCodeRiskNotice.body(), yes: ClaudeCodeRiskNotice.acceptButton()) else { return false }
        consent.accept()
        return true
    }

    // PORT: GNOME has no voice processing to be asked for.
    static let missing: Set<Outside.Missing> = [.noiseReduction]
    static func copyText(_ text: String) -> Bool { false }
    static func saveJSON(_ data: Data) -> Bool? { false }
    /// What GNOME tells every program (`org.a11y.Status`), on from the moment the person turns the reader on.
    static func isScreenReaderActive() -> Bool {
        SessionBus.session.callNow("org.a11y.Bus", "/org/a11y/bus", "org.freedesktop.DBus.Properties", "Get",
                                   [.text("org.a11y.Status"), .text("ScreenReaderEnabled")])?[0]?.flag == true
    }

    static func isHeldByPerson() -> Bool { false }
    static func showLevel(_ level: Int) {}

    /// The pages are written for Windows; here the same things have other names.
    func text(_ portuguese: String, _ english: String) -> String { onLinux(appText(portuguese, english, preferredLanguages: languages)) }

    static func systemName(of computer: HardwareInfo) -> String {
        "\(computer.osName) \(computer.osVersion.major).\(String(computer.osVersion.minor + 100).dropFirst())"
    }
}

// The natural voice of the answers, which here is a download.
extension WindowsSettings {
    private func hear(_ answers: WindowsVoiceModels?) async {
        own.answers = answers
        await readAnswers()
    }

    private func readAnswers() async { own.answersPhase = await own.answers?.phase ?? .idle }

    private func answersMoved() async {
        await readAnswers()
        showChanges()
    }

    func takeOwn(_ id: String, _ value: String) async -> Taken {
        if id == "saved.report" {
            guard report.open else { return .quiet }
            report.status = value == "1" ? text("Arquivo salvo.", "File saved.")
                : text("Não foi possível salvar o arquivo. Tente em outra pasta.", "The file could not be saved. Try another folder.")
            report.statusTone = value == "1" ? .ok : .bad
            return .shown
        }
        guard id.hasPrefix("answers."), let answers = own.answers,
              let command = WindowsVoiceModels.Command(String(id.dropFirst("answers.".count))) else { return .elsewhere }
        await answers.connect(changed: outside.sessionPartsChanged, moved: { [turns] in turns.yield { await $0.answersMoved() } })
        await answers.perform(command)
        await readAnswers()
        return .shown
    }

    /// From whoever listens, at any moment.
    nonisolated func heardInTheMicrophoneTest(_ words: String) {
        turns.yield { await $0.showHeard(words) }
    }

    private func showHeard(_ words: String) {
        own.heard = words
        showChanges()
    }

    var ownMicrophoneLines: [SettingsLine] {
        own.heard.isEmpty ? [] : [.row(text("Ouvi", "Heard"), "“\(own.heard)”")]
    }

    /// As on the Mac: the first provider that decides is the one most often changed.
    func openOnTheMain() async {
        guard !provider.isUnreadable, let first = provider.configuration.groupedForUI(preferredLanguages: languages).first?.entries.first?.provider else { return }
        await openProviderEditor(first.id)
    }

    func ownLines(of section: SettingsSection) -> [SettingsLine] {
        guard section == .voice, let answers = own.answers, let model = answers.models.first else { return [] }
        let size = "\(model.downloadBytes / 1_000_000) MB", phase = own.answersPhase, id = "answers."
        let about = text("Em português e inglês. Sem ela, a voz é a do sistema.", "In Portuguese and English. Without it, the voice is the system's.")
        var lines: [SettingsLine] = [
            .group(text("Voz das respostas", "Voice of the answers")),
            .row(text("Voz natural", "Natural voice"),
                 "\(about) \(size). \(text("O texto não sai deste computador.", "The text does not leave this computer."))"),
        ]
        if case .downloading(_, let percent) = phase { return lines + [.progress(percent), .button(id + "cancel", text("Cancelar", "Cancel"))] }
        if case .removing = phase { return lines + [.status(.plain, text("Removendo…", "Removing…"))] }
        if case .failed(_, let failure) = phase { lines.append(.status(.bad, failure.text(preferredLanguages: languages))) }
        guard answers.isInstalled(model) else { return lines + [.button(id + "get:\(model.id)", text("Baixar", "Download"))] }
        if answers.inUse == model {
            return lines + [.status(.ok, text("Em uso", "In use")), .button(id + "off", text("Não usar", "Do not use"))]
        }
        return lines + [.button(id + "use:\(model.id)", text("Usar", "Use")), .button(id + "remove:\(model.id)", text("Remover", "Remove"))]
    }
}

extension WindowsSettings.Outside {
    mutating func testBySpeaking(on assembly: WindowsSessionAssembly) {
        prepareSpokenTest = { await assembly.prepareSpokenTest() }
        beginSpokenTestListening = { await assembly.beginSpokenTestListening(onWords: $0, onCancelled: $1) }
        finishSpokenTestListening = { await assembly.finishSpokenTestListening() }
        cancelSpokenTestListening = { await assembly.cancelSpokenTestListening() }
    }
}
