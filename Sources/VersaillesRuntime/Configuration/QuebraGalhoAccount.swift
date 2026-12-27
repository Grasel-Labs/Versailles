import Foundation
import Observation
import VersaillesCore
import VersaillesProviders

@MainActor @Observable
public final class QuebraGalhoAccount {
    public enum Phase: Equatable, Sendable {
        case signedOut, starting, waiting(QuebraGalhoSignIn.Approval), connected(String), signingOut, reconnect
        case failed(QuebraGalhoSignIn.Failure)
    }

    /// Everything a page shows of the login, as a value: a page outside the main thread keeps a copy.
    public struct State: Equatable, Sendable {
        public fileprivate(set) var phase: Phase = .signedOut
        public fileprivate(set) var catalog: [ProviderModelInfo]?
        public fileprivate(set) var notice: String?

        public init() {}

        public var connected: Bool {
            if case .connected = phase { return true }
            return false
        }

        /// No login going on and none to renew: a pasted key works as it always did.
        public var isIdle: Bool {
            switch phase {
            case .signedOut, .failed: true
            default: false
            }
        }

        public func models(for entry: ConfiguredProvider) -> [String] {
            (catalog ?? []).filter { $0.serves(entry) }.map(\.id)
        }

        public func selection(for entry: ConfiguredProvider) -> String? {
            let names = models(for: entry)
            return names.contains(entry.model) ? entry.model : names.first
        }

        /// `entry` with the key of the login, while there is one.
        public func withLogin(_ entry: ConfiguredProvider) -> ConfiguredProvider {
            var entry = entry
            if connected, entry.sharedKeyService == .quebraGalho { entry.secretRef = QuebraGalhoSignIn.reference }
            return entry
        }

        /// Whether the key allows the model of `entry`. Without a list there is nothing to refuse it for.
        public func allows(_ entry: ConfiguredProvider) -> Bool {
            catalog == nil || models(for: entry).contains(entry.model)
        }

        /// The entries of either use whose model the key does not allow, each with the first model it does.
        public func replacements(in configuration: ProvidersConfiguration) -> [ConfiguredProvider] {
            configuration.providers.compactMap { entry in
                guard entry.sharedKeyService == .quebraGalho, entry.secretRef == QuebraGalhoSignIn.reference,
                      let name = selection(for: entry), name != entry.model else { return nil }
                return entry.withModel(name).fitted()
            }
        }
    }

    public private(set) var state = State() {
        didSet { if state != oldValue { stateChanged() } }
    }
    public private(set) var phase: Phase { get { state.phase } set { state.phase = newValue } }
    public private(set) var catalog: [ProviderModelInfo]? { get { state.catalog } set { state.catalog = newValue } }
    public private(set) var notice: String? { get { state.notice } set { state.notice = newValue } }
    public var connected: Bool { state.connected }
    public var isIdle: Bool { state.isIdle }

    private let client: QuebraGalhoSignIn
    private let defaults: UserDefaults
    private let open: @MainActor (URL) -> Bool
    private let changed: () async -> Void
    private let modelsLoaded: () async -> Void
    private let stateChanged: () -> Void
    private let languages: [String]
    private var work: Task<Void, Never>?
    private var listing: Task<Void, Never>?
    private var attempt = 0
    private var beforeSignIn: Phase = .signedOut
    private static let nameKey = "quebraGalho.signIn.name"
    private static let markKey = "quebraGalho.signIn.mark"
    /// Of the key that `connected` speaks of.
    private var mark: String?

    /// Tells one key from another without keeping it (FNV-1a): the name of an account is only shown with the key it came with.
    nonisolated static func mark(of key: Secret) -> String {
        String(key.reveal().utf8.reduce(0xcbf2_9ce4_8422_2325 as UInt64) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }, radix: 16)
    }

    /// `open` tells whether the browser took the link. `changed` runs when the key comes or goes, and `modelsLoaded` when
    /// the list of what the key allows arrives: the moment to save `state.replacements(in:)`. `stateChanged` runs at every step, for a
    /// page that cannot observe `state`.
    public init(client: QuebraGalhoSignIn, defaults: UserDefaults, open: @escaping @MainActor (URL) -> Bool,
                languages: [String] = Locale.preferredLanguages, changed: @escaping () async -> Void = {},
                modelsLoaded: @escaping () async -> Void = {}, stateChanged: @escaping () -> Void = {}) {
        self.client = client
        self.defaults = defaults
        self.open = open
        self.changed = changed
        self.modelsLoaded = modelsLoaded
        self.stateChanged = stateChanged
        self.languages = languages
    }

    public func load() async {
        guard work == nil else { return }
        // An old failure says nothing to who opens the page again, except for a key still to be revoked.
        if case let .failed(reason) = phase, reason != .revokeManually { phase = .signedOut }
        guard let name = defaults.string(forKey: Self.nameKey) else { return }
        mark = defaults.string(forKey: Self.markKey)
        do {
            let key = try await client.secrets.secret(for: QuebraGalhoSignIn.reference)
            guard work == nil, !Task.isCancelled else { return }
            if key?.reveal().isEmpty != false {
                phase = .reconnect
                return
            }
            // Another key took its place: it works as a pasted one does.
            guard key.map(Self.mark) == mark else { return forgetLogin() }
            // A command already found out that this key is over.
            if QuebraGalhoAPI.isRefused(key) { return requireReconnect() }
        } catch {
            // A vault that cannot be read now is no lost login. Listing the models says what is wrong.
            guard work == nil, !Task.isCancelled else { return }
        }
        phase = .connected(name)
        await refreshModels()
    }

    public func signIn<C: Clock>(clock: C) where C.Duration == Duration {
        let previous = work
        guard previous?.isCancelled != false else { return }
        attempt += 1
        let mine = attempt
        beforeSignIn = phase == .reconnect ? .reconnect : .signedOut
        notice = nil
        phase = .starting
        work = Task {
            // A cancelled attempt may still be revoking the key that had just arrived.
            await previous?.value
            do {
                let grant = try await client.signIn(clock: clock) { approval in
                    phase = .waiting(approval)
                    show(approval)
                }
                // The mark goes last: until then the name does not match the key, and is not shown.
                mark = Self.mark(of: grant.key)
                defaults.set(grant.name, forKey: Self.nameKey)
                defaults.set(mark, forKey: Self.markKey)
                notice = nil
                catalog = nil
                phase = .connected(grant.name)
                await changed()
            } catch {
                let failure = error as? QuebraGalhoSignIn.Failure ?? .unavailable
                // Cancelling needs no answer, unless it left a key behind.
                if mine == attempt, !Task.isCancelled || failure == .revokeManually {
                    notice = nil
                    phase = .failed(failure)
                }
            }
            // Closing the page does not stop this: the other use may need another model too.
            listing = Task { await refreshModels() }
            if mine == attempt { work = nil }
        }
    }

    private func show(_ approval: QuebraGalhoSignIn.Approval) {
        notice = open(approval.link) ? nil
            : say("O navegador não abriu. Copie o link e abra-o no navegador.", "The browser didn’t open. Copy the link and open it in your browser.")
    }

    public func cancel() {
        switch phase {
        case .starting, .waiting:
            work?.cancel()
            notice = nil
            phase = beforeSignIn
        default: break
        }
    }

    public func reopen() {
        if case let .waiting(approval) = phase { show(approval) }
    }

    public func requireReconnect() {
        guard work == nil else { return }
        catalog = nil
        phase = .reconnect
    }

    public func signOut() {
        guard work == nil, connected else { return }
        let before = phase
        phase = .signingOut
        work = Task {
            defer { work = nil }
            do {
                let mark = mark
                let confirmed = try await client.signOut { Self.mark(of: $0) == mark }
                forgetLogin()
                if !confirmed {
                    notice = say("A chave foi apagada deste aparelho. Revogue-a também no painel do QuebraGalho.",
                                     "The key was removed from this device. Revoke it in the QuebraGalho dashboard too.")
                }
                await changed()
            } catch {
                phase = before
                notice = say("Não foi possível apagar a chave deste aparelho.", "Couldn’t remove the key from this device.")
            }
        }
    }

    public func forgetLogin() {
        defaults.removeObject(forKey: Self.nameKey)
        defaults.removeObject(forKey: Self.markKey)
        mark = nil
        phase = .signedOut
        catalog = nil
        notice = nil
    }

    public func refreshModels() async {
        guard connected else { return }
        notice = nil
        let result = await client.catalog()
        guard connected, !Task.isCancelled else { return }
        switch result {
        case .loaded(let models):
            catalog = models
            await modelsLoaded()
        case .unavailable(let report):
            catalog = nil
            if report.httpStatus == 401 { phase = .reconnect }
            else { notice = say("Não foi possível listar os modelos.", "Couldn’t load the models.") }
        }
    }

    private func say(_ portuguese: String, _ english: String) -> String {
        appText(portuguese, english, preferredLanguages: languages)
    }

    func settle() async {
        await work?.value
        await listing?.value
    }
}
