import AppKit
import SwiftUI
import VersaillesRuntime

extension SignInSystem {
    /// The kind of Mac, from the name it is sold by or from its identifier. Never the name the person gave it.
    static func macFamily(_ identifier: String) -> String {
        for family in ["MacBook Pro", "MacBook Air", "MacBook", "Mac mini", "Mac Studio", "Mac Pro", "iMac Pro", "iMac"]
        where identifier.replacingOccurrences(of: " ", with: "").lowercased().hasPrefix(family.replacingOccurrences(of: " ", with: "").lowercased()) {
            return family
        }
        return "Mac"
    }

    static var deviceLabel: String {
        macFamily(MacHardwareProfileProvider.productName ?? MacHardwareProfileProvider.sysctlString("hw.model") ?? "")
    }
}

struct QuebraGalhoSignInControl: View {
    let account: QuebraGalhoAccount
    @Binding var manual: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            QuebraGalhoPanel(phase: account.phase, manual: $manual) { action in
                switch action {
                case .start: account.signIn(clock: ContinuousClock())
                case .reopen: account.reopen()
                case .cancel: account.cancel()
                case .signOut: account.signOut()
                case .copy:
                    guard case let .waiting(approval) = account.phase else { return }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(approval.link.absoluteString, forType: .string)
                }
            }
            if let notice = account.notice {
                SetupWarning(message: notice)
                if account.connected && account.catalog == nil {
                    Button(appText("Tentar de novo", "Try Again")) { Task { await account.refreshModels() } }
                }
            }
        }
        .task { await account.load() }
        .onChange(of: account.phase) { _, phase in AccessibilityNotification.Announcement(QuebraGalhoPanel.spoken(phase)).post() }
        .onDisappear { account.cancel() }
    }
}

struct QuebraGalhoPanel: View {
    enum Action { case start, reopen, copy, cancel, signOut }
    let phase: QuebraGalhoAccount.Phase
    @Binding var manual: Bool
    let act: (Action) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            switch phase {
            case .signedOut, .reconnect, .failed:
                if case let .failed(reason) = phase { SetupWarning(message: Self.failure(reason)) }
                if phase == .reconnect { SetupWarning(message: Self.spoken(phase)) }
                HStack(spacing: 8) {
                    Button(title) { manual = false; act(.start) }.buttonStyle(SetupButtonStyle(prominent: true))
                    if !manual { Button(appText("Usar uma chave", "Use a Key")) { manual = true } }
                }
            case .starting, .signingOut:
                HStack {
                    MareProgress().accessibilityHidden(true)
                    Text(phase == .starting ? appText("Abrindo o navegador…", "Opening browser…") : appText("Saindo…", "Signing out…"))
                    if phase == .starting { cancel }
                }
            case let .waiting(approval):
                Text(verbatim: approval.code).font(.system(size: 26, weight: .semibold, design: .monospaced))
                    .accessibilityLabel(Text(verbatim: approval.spokenCode))
                Text(appText("Confira este código na página que abriu", "Check this code on the page that opened"))
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { approvalActions }
                    VStack(alignment: .leading, spacing: 6) { approvalActions }
                }
            case let .connected(name):
                HStack(spacing: 9) {
                    DobraIcon(systemName: "checkmark.circle.fill").font(.title2)
                        .foregroundStyle(Color(dobra: scheme == .dark ? 0x63e4a4 : 0x087542)).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(appText("Conectado", "Connected")).font(.headline)
                        Text(verbatim: name).lineLimit(1).truncationMode(.middle)
                    }.accessibilityElement(children: .combine)
                    Spacer()
                    Button(appText("Sair", "Sign Out")) { act(.signOut) }
                }
            }
        }
        .buttonStyle(SetupButtonStyle())
    }

    static func spoken(_ phase: QuebraGalhoAccount.Phase) -> String {
        switch phase {
        case .signedOut: appText("QuebraGalho desconectado.", "QuebraGalho disconnected.")
        case .starting: appText("Abrindo o navegador…", "Opening browser…")
        case let .waiting(approval):
            appText("Confira este código na página que abriu: \(approval.spokenCode)", "Check this code on the page that opened: \(approval.spokenCode)")
        case let .connected(name): appText("QuebraGalho conectado: \(name).", "QuebraGalho connected: \(name).")
        case .signingOut: appText("Saindo…", "Signing out…")
        case .reconnect: appText("O acesso ao QuebraGalho terminou.", "QuebraGalho access ended.")
        case let .failed(reason): failure(reason)
        }
    }

    private var title: String {
        switch phase {
        case .reconnect: appText("Conectar novamente", "Reconnect")
        case .failed: appText("Tentar de novo", "Try Again")
        default: appText("Entrar com o QuebraGalho", "Sign In with QuebraGalho")
        }
    }

    private var cancel: some View {
        Button(appText("Cancelar", "Cancel")) { act(.cancel) }
            .accessibilityLabel(appText("Cancelar login do QuebraGalho", "Cancel QuebraGalho sign-in"))
    }

    @ViewBuilder private var approvalActions: some View {
        Button(appText("Abrir de novo", "Open Again")) { act(.reopen) }
        Button(appText("Copiar link", "Copy Link")) { act(.copy) }
        cancel
    }

    private static func failure(_ reason: QuebraGalhoSignIn.Failure) -> String {
        switch reason {
        case .denied: appText("O QuebraGalho não autorizou o acesso.", "QuebraGalho denied access.")
        case .expired: appText("O código venceu.", "The code expired.")
        case .offline: appText("Sem conexão com o QuebraGalho.", "Can’t reach QuebraGalho.")
        case .unavailable: appText("Não foi possível entrar no QuebraGalho.", "Couldn’t sign in to QuebraGalho.")
        case .storage: appText("Não foi possível salvar a chave. Ela foi revogada.", "Couldn’t save the key. It was revoked.")
        case .revokeManually: appText("Não foi possível salvar a chave. Revogue-a no painel do QuebraGalho.",
                                    "Couldn’t save the key. Revoke it in the QuebraGalho dashboard.")
        }
    }
}

struct QuebraGalhoModelPicker: View {
    let account: QuebraGalhoAccount
    let entry: ConfiguredProvider
    @Binding var name: String
    @State private var replaced = false

    var body: some View {
        let models = account.models(for: entry)
        VStack(alignment: .leading, spacing: 5) {
            if !models.isEmpty {
                Picker(appText("Modelo", "Model"), selection: $name) {
                    ForEach(models, id: \.self) { Text(verbatim: $0).tag($0) }
                }
                if replaced {
                    Text(appText("O modelo anterior não está disponível. Selecionamos o primeiro liberado.",
                                 "The previous model is unavailable. We selected the first one allowed."))
                        .font(.caption).foregroundStyle(Color.setupSecondary)
                }
            } else if account.catalog != nil {
                SetupWarning(message: appText("Esta chave não libera modelos para este uso.", "This key allows no models for this use."))
            } else if account.notice == nil {
                Text(appText("Carregando modelos…", "Loading models…")).font(.callout)
            } else {
                LabeledContent(appText("Modelo", "Model")) { Text(verbatim: name) }
            }
        }
        .onChange(of: models, initial: true) { _, _ in
            if let choice = account.selection(for: entry), choice != name {
                name = choice
                replaced = true
            }
        }
    }
}
