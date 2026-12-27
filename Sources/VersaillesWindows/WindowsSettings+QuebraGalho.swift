import Foundation
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

/// "Sign In with QuebraGalho", where the key of QuebraGalho is asked for. The account and its rules are the Mac's (`QuebraGalhoAccount`); this is
/// what the page says of them.
extension WindowsSettings {
    /// One for as long as the app is open. What it tells comes one after the other with what is done in the window.
    private func quebraGalhoAccount() async -> QuebraGalhoAccount {
        if let quebraGalhoModel { return quebraGalhoModel }
        let turns = turns
        let client = QuebraGalhoSignIn(secrets: secrets, transport: transport, version: outside.version ?? "dev", device: outside.device)
        let made = await QuebraGalhoAccount(
            client: client, defaults: defaults, open: outside.openSignIn, languages: languages,
            changed: { turns.yield { await $0.quebraGalhoKeyChanged() } },
            modelsLoaded: { turns.yield { await $0.updateQuebraGalhoModels() } },
            stateChanged: { turns.yield { await $0.quebraGalhoMoved() } })
        // Another turn may have made it while this one waited.
        if let quebraGalhoModel { return quebraGalhoModel }
        quebraGalhoModel = made
        return made
    }

    func takeQuebraGalho(_ action: String) async {
        let account: QuebraGalhoAccount = await quebraGalhoAccount()
        switch action {
        case "signIn":
            // The key that was being typed gives way to the login.
            changeQuebraGalhoForm(edit: { $0.manual = false; $0.key = "" }, new: { $0.manual = false; $0.shared?.useAnotherKey(false) })
            await account.signIn(clock: outside.signInClock)
            next = "provider.quebragalho.cancel"
        case "useKey":
            changeQuebraGalhoForm(edit: { $0.manual = true }, new: { $0.manual = true })
            if case .addKind = provider.mode { next = "provider.new.key" } else { next = "provider.edit.key" }
        case "reopen": await account.reopen()
        case "copy":
            if case let .waiting(approval) = quebraGalho.phase { _ = outside.copyToClipboard(approval.link.absoluteString) }
        case "cancel":
            await account.cancel()
            next = "provider.quebragalho.signIn"
        case "signOut": await account.signOut()
        case "models": Task { await account.refreshModels() }
        default: return
        }
        await readQuebraGalho()
    }

    /// Looks at the saved login when its control comes to the page. The answer comes by itself: the service may take its time.
    func loadQuebraGalho() async {
        guard showsQuebraGalho else { return }
        let account: QuebraGalhoAccount = await quebraGalhoAccount()
        await readQuebraGalho()
        Task { await account.load() }
    }

    /// A login waits only while somebody sees its code.
    func leaveQuebraGalho() async {
        guard !showsQuebraGalho, let quebraGalhoModel else { return }
        await quebraGalhoModel.cancel()
        await readQuebraGalho()
    }

    /// A test said that the service no longer takes the key.
    func quebraGalhoRefused(_ entry: ConfiguredProvider) async {
        guard entry.secretRef == SharedKeyService.quebraGalho.secretRef else { return }
        await quebraGalhoAccount().requireReconnect()
        await readQuebraGalho()
    }

    /// A pasted key took the place of the one of the login.
    func quebraGalhoKeyPasted() async {
        await quebraGalhoAccount().forgetLogin()
        await readQuebraGalho()
    }

    private func readQuebraGalho() async {
        guard let quebraGalhoModel else { return }
        let before = quebraGalho.phase
        quebraGalho = await quebraGalhoModel.state
        if quebraGalho.phase == .signedOut, before != .signedOut { await lookForSavedQuebraGalhoKey() }
        fitQuebraGalhoModels()
    }

    private func quebraGalhoMoved() async {
        await readQuebraGalho()
        showChanges()
    }

    private func lookForSavedQuebraGalhoKey() async {
        guard case let .addKind(state) = provider.mode, let shared = state.shared, shared.service == .quebraGalho else { return }
        let found = await shared.hasSavedKey(in: editing)
        changeQuebraGalhoForm(new: { if found { $0.shared?.savedKeyWasFound() } else { $0.shared?.savedKeyWasRemoved() } })
    }

    /// The models that the forms show are the ones the key allows.
    private func fitQuebraGalhoModels() {
        guard quebraGalho.connected else { return }
        let (account, rules) = (quebraGalho, editing)
        changeQuebraGalhoForm(edit: { state in
            guard let name = account.selection(for: state.entry), name != state.entry.model else { return }
            state.entry.model = name
            state.modelReplaced = true
        }, new: { state in
            guard let shared = state.shared else { return }
            for use in shared.uses {
                let entry = account.withLogin(shared.entry(for: use, in: rules))
                guard let name = account.selection(for: entry), name != shared.names[use] else { continue }
                state.shared?.names[use] = name
                state.modelReplaced.insert(use)
            }
        })
    }

    /// Changes the form with the login, when one is open, without ending what it is doing.
    private func changeQuebraGalhoForm(edit: (inout ProviderPageState.EditState) -> Void = { _ in },
                                       new: (inout ProviderPageState.NewState) -> Void = { _ in }) {
        guard showsQuebraGalho else { return }
        switch provider.mode {
        case var .edit(state):
            edit(&state)
            provider.mode = .edit(state)
        case var .addKind(state):
            new(&state)
            provider.mode = .addKind(state)
        default: break
        }
    }

    /// After the key came or went: the last tests no longer speak of this account, and the session is built again.
    private func quebraGalhoKeyChanged() async {
        let ids = Set(provider.configuration.providers.filter { $0.secretRef == SharedKeyService.quebraGalho.secretRef }.map(\.id))
        updateConnectionRecords { $0.removeAll { ids.contains($0.providerID) } }
        for id in ids { provider.connectionErrors[id] = nil }
        await inspectProviders()
        if case let .edit(state) = provider.mode {
            let saved = await hasSavedKey(for: state.original)
            changeQuebraGalhoForm(edit: { $0.hasSavedKey = saved })
        }
        await refreshWelcomeAfterProviderSave()
        _ = outside.sessionPartsChanged()
        showChanges()
    }

    /// One key for both uses: another account can change the models of each, even with the form of only one open.
    private func updateQuebraGalhoModels() async {
        await readQuebraGalho()
        let entries = quebraGalho.replacements(in: provider.configuration)
        guard !entries.isEmpty, !provider.isUnreadable else { return }
        if await saveEntries(entries, key: nil) == nil {
            let names = entries.map(\.model).joined(separator: ", ")
            tell(.init(tone: .plain, message: text("O QuebraGalho não libera o modelo que estava escolhido. Agora em uso: \(names).",
                                                   "QuebraGalho doesn't allow the model that was chosen. Now in use: \(names).")))
        } else {
            tell(.init(tone: .bad, message: text("Não foi possível salvar os modelos do QuebraGalho.", "Couldn’t save the QuebraGalho models.")))
        }
        showChanges()
    }

    /// Where the person is.
    private func tell(_ feedback: ProviderPageState.Feedback) {
        switch provider.mode {
        case var .edit(state):
            state.feedback = feedback
            provider.mode = .edit(state)
        case var .addKind(state):
            state.feedback = feedback
            provider.mode = .addKind(state)
        case .list, .add: provider.notice = feedback
        }
    }

    // MARK: - What the forms ask

    func usesQuebraGalhoLogin(_ entry: ConfiguredProvider) -> Bool {
        entry.sharedKeyService == .quebraGalho && entry.secretRef == SharedKeyService.quebraGalho.secretRef
    }

    private var showsQuebraGalho: Bool {
        switch provider.mode {
        case let .edit(state): usesQuebraGalhoLogin(state.entry)
        case let .addKind(state): state.shared?.service == .quebraGalho
        default: false
        }
    }

    /// Whether the entry can be saved, tested and asked for its models.
    func canConnect(_ state: ProviderPageState.EditState) -> Bool {
        guard usesQuebraGalhoLogin(state.entry) else { return state.entry.type != .chatGPTSubscription || chatGPT.isConnected }
        return quebraGalho.connected ? quebraGalho.allows(state.entry) : quebraGalho.isIdle || state.manual
    }

    /// Whether the form of a shared key has a key to go on with: of the login, typed or saved.
    func canConfigure(_ state: ProviderPageState.NewState, _ shared: SharedKeyForm) -> Bool {
        shared.service != .quebraGalho || quebraGalho.connected || state.manual || (!shared.needsKey && quebraGalho.isIdle)
    }

    func canSave(_ state: ProviderPageState.NewState, _ shared: SharedKeyForm) -> Bool {
        guard shared.service == .quebraGalho, quebraGalho.connected else { return canConfigure(state, shared) && shared.canSave }
        return shared.canSave && shared.chosen.allSatisfy { quebraGalho.allows(entry(for: $0, of: shared)) }
    }

    func entry(for use: SharedKeyService.Use, of shared: SharedKeyForm) -> ConfiguredProvider {
        let entry = shared.entry(for: use, in: editing)
        return shared.service == .quebraGalho ? quebraGalho.withLogin(entry) : entry
    }

    // MARK: - What the page says

    /// `main`: the sign-in button is the one of the page. Not where Enter in a field already saves.
    func quebraGalhoLines(manual: Bool, main: Bool) -> [SettingsLine] {
        // From the left, one line below the other, as on the Mac.
        let line = SettingsLine.row("", on: .bare)
        let cancel = SettingsLine.button("provider.quebragalho.cancel", text("Cancelar", "Cancel"))
        func signIn(_ title: String) -> [SettingsLine] {
            [line, .button("provider.quebragalho.signIn", title, main ? .main : .plain)]
                + (manual ? [] : [.button("provider.quebragalho.useKey", text("Usar uma chave", "Use a Key"))])
        }
        var lines: [SettingsLine] = switch quebraGalho.phase {
        case .signedOut: signIn(text("Entrar com o QuebraGalho", "Sign In with QuebraGalho"))
        case .reconnect:
            [line, .status(.bad, text("O acesso ao QuebraGalho terminou.", "QuebraGalho access ended."))]
                + signIn(text("Conectar novamente", "Reconnect"))
        case let .failed(reason):
            [line, .status(.bad, reason.message(preferredLanguages: languages))] + signIn(text("Tentar de novo", "Try Again"))
        case .starting: [line, .status(.plain, text("Abrindo o navegador…", "Opening browser…")), cancel]
        case .signingOut: [line, .status(.plain, text("Saindo…", "Signing out…"))]
        case let .waiting(approval):
            [
                line, .code(approval.code, spoken: text("Confira este código na página que abriu: \(approval.spokenCode)",
                                                        "Check this code on the page that opened: \(approval.spokenCode)")),
                .row("", text("Confira este código na página que abriu", "Check this code on the page that opened"), on: .bare),
                line, .button("provider.quebragalho.reopen", text("Abrir de novo", "Open Again")),
                .button("provider.quebragalho.copy", text("Copiar link", "Copy Link")), cancel,
            ]
        case let .connected(name):
            [.row(text("Conectado", "Connected"), name, mark: .check, on: .joined), .button("provider.quebragalho.signOut", text("Sair", "Sign Out"))]
        }
        if let notice = quebraGalho.notice {
            lines += [line, .status(.bad, notice)]
            if quebraGalho.connected, quebraGalho.catalog == nil {
                lines.append(.button("provider.quebragalho.models", text("Tentar de novo", "Try Again")))
            }
        }
        return lines
    }

    /// The models that the key of the login allows for one use, to choose from.
    func quebraGalhoModelLines(_ id: String, _ title: String, entry: ConfiguredProvider, replaced: Bool) -> [SettingsLine] {
        let names = quebraGalho.models(for: entry)
        if !names.isEmpty {
            return [
                .row(title, on: .inline), .list(id, value: entry.model, width: 260, names.map { .init(value: $0, title: $0) }),
            ] + (replaced ? [.row("", text("O modelo anterior não está disponível. Selecionamos o primeiro liberado.",
                                           "The previous model is unavailable. We selected the first one allowed."))] : [])
        }
        if quebraGalho.catalog != nil {
            return [.row(title), .status(.bad, text("Esta chave não libera modelos para este uso.", "This key allows no models for this use."))]
        }
        return [.row(title, quebraGalho.notice == nil ? text("Carregando modelos…", "Loading models…") : entry.model)]
    }
}
