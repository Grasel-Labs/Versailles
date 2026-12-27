import Foundation
import Observation
import VersaillesCore
import VersaillesProviders

@MainActor @Observable
public final class QuebraGalhoAccount {
    public enum Phase: Equatable {
        case signedOut, starting, waiting(QuebraGalhoSignIn.Approval), connected(String), signingOut, reconnect
        case failed(QuebraGalhoSignIn.Failure)
    }

    public private(set) var phase: Phase = .signedOut
    public private(set) var catalog: [ProviderModelInfo]?
    public private(set) var notice: String?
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

    private let client: QuebraGalhoSignIn
    private let defaults: UserDefaults
    private let open: (URL) -> Bool
    private let changed: () async -> Void
    private let modelsLoaded: () async -> Void
    private var work: Task<Void, Never>?
    private var attempt = 0
    private var beforeSignIn: Phase = .signedOut
    private static let nameKey = "quebraGalho.signIn.name"

    /// `open` tells whether the browser took the link. `changed` runs when the key comes or goes, and `modelsLoaded` when
    /// the list of what the key allows arrives: the moment to save `replacements(in:)`.
    public init(client: QuebraGalhoSignIn, defaults: UserDefaults, open: @escaping (URL) -> Bool,
                changed: @escaping () async -> Void = {}, modelsLoaded: @escaping () async -> Void = {}) {
        self.client = client
        self.defaults = defaults
        self.open = open
        self.changed = changed
        self.modelsLoaded = modelsLoaded
    }

    public func load() async {
        guard work == nil else { return }
        // An old failure says nothing to who opens the page again, except for a key still to be revoked.
        if case let .failed(reason) = phase, reason != .revokeManually { phase = .signedOut }
        guard let name = defaults.string(forKey: Self.nameKey) else { return }
        do {
            let key = try await client.secrets.secret(for: QuebraGalhoSignIn.reference)
            guard work == nil, !Task.isCancelled else { return }
            if key?.reveal().isEmpty != false {
                phase = .reconnect
                return
            }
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
                let name = try await client.signIn(clock: clock) { approval in
                    phase = .waiting(approval)
                    show(approval)
                }
                defaults.set(name, forKey: Self.nameKey)
                notice = nil
                catalog = nil
                phase = .connected(name)
                await changed()
            } catch {
                let failure = error as? QuebraGalhoSignIn.Failure ?? .unavailable
                // Cancelling needs no answer, unless it left a key behind.
                if mine == attempt, !Task.isCancelled || failure == .revokeManually {
                    notice = nil
                    phase = .failed(failure)
                }
            }
            if mine == attempt { work = nil }
            // Closing the page does not stop this: the other use may need another model too.
            await refreshModels()
        }
    }

    private func show(_ approval: QuebraGalhoSignIn.Approval) {
        notice = open(approval.link) ? nil
            : appText("O navegador não abriu. Copie o link e abra-o no navegador.", "The browser didn’t open. Copy the link and open it in your browser.")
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
                let confirmed = try await client.signOut()
                forgetLogin()
                if !confirmed {
                    notice = appText("A chave foi apagada deste aparelho. Revogue-a também no painel do QuebraGalho.",
                                     "The key was removed from this device. Revoke it in the QuebraGalho dashboard too.")
                }
                await changed()
            } catch {
                phase = before
                notice = appText("Não foi possível apagar a chave deste aparelho.", "Couldn’t remove the key from this device.")
            }
        }
    }

    public func forgetLogin() {
        defaults.removeObject(forKey: Self.nameKey)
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
            else { notice = appText("Não foi possível listar os modelos.", "Couldn’t load the models.") }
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

    func settle() async { await work?.value }
}
