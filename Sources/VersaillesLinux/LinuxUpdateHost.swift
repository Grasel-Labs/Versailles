import Foundation
import FoundationNetworking
import VersaillesCore
import VersaillesRuntime

/// The installer started this program only to see whether it starts: by now the system has loaded every library of it. It says which
/// version it is and leaves, before it opens anything.
public func leaveIfOnlyAsked(arguments: [String] = CommandLine.arguments) {
    guard arguments.dropFirst().first == "--update-probe" else { return }
    print(WindowsSettings.installedVersion() ?? "")
    leave(0)
}

/// What the rule of the updates asks of the desktop.
@MainActor
enum UpdateHost {
    static func leave() { kill(getpid(), SIGTERM) }
    static func open(_ page: URL) { Task { try? await WindowsApplicationController().open(url: page) } }
    static func whenTheSystemLeaves(_ tell: @escaping @MainActor () -> Void) -> AnyObject? { nil }
}

extension UpdateModel {
    /// The one of the app. A package goes in with the password of the administrator, which only the person has: the system asks for
    /// it, and never this app. `arguments` may bring a local feed, to try a version before publishing it.
    public static func live(arguments: [String] = CommandLine.arguments) -> UpdateModel {
        var source: UpdateSource? = .gitHub
        #if DEBUG
        if let index = arguments.firstIndex(of: "--update-feed") {
            source = arguments.indices.contains(index + 1) ? UpdateSource(localFeed: arguments[index + 1]) : nil
        }
        #endif
        let current = source == nil ? nil : WindowsSettings.installedVersion().flatMap(AppVersionNumber.init)
        let transfer = UpdateTransfer(source: source ?? .gitHub)
        if let current, LinuxUpdateInstall.canReplace(Bundle.main.executableURL?.deletingLastPathComponent()) {
            let work = Work.live(LinuxUpdateInstall(current: current), from: transfer)
            return UpdateModel(current: current, canReplace: true, settings: UpdateSettings(), work: work)
        }
        // Built here, or of a package from before the installer: it only tells.
        var work = Work.unavailable
        work.offer = { try await UpdateRefusal.sayingWhy(.offline) { try await transfer.offer() } }
        work = remembering(work, in: .standard)
        return UpdateModel(current: current, canReplace: false, settings: UpdateSettings(), work: work)
    }

    /// The version found last is still the one to get when the app opens again before the next look. Nothing of it is on this computer
    /// to be found, as on the others.
    static func remembering(_ work: Work, in defaults: UserDefaults) -> Work {
        let key = "Versailles.updates.offered", offer = work.offer
        nonisolated(unsafe) let kept = defaults
        var work = work
        work.offer = {
            let found = try await offer()
            kept.set(found?.version.description, forKey: key)
            return found
        }
        work.refused = { kept.string(forKey: key).flatMap(AppVersionNumber.init) }
        return work
    }
}

extension UpdateRefusal {
    /// A trouble of the network, or of the disk, told as what it is and not as a file that did not check.
    static func sayingWhy<Result>(_ network: UpdateRefusal, _ work: () async throws -> Result) async throws -> Result {
        do { return try await work() } catch let error as URLError where error.code != .cancelled {
            throw network
        } catch let error as CocoaError where error.code == .fileWriteOutOfSpace {
            throw UpdateRefusal.noRoom
        }
    }
}

extension UpdateModel.Work {
    static func live(_ install: LinuxUpdateInstall, from transfer: UpdateTransfer) -> Self {
        var work = Self.unavailable
        work.offer = { try await UpdateRefusal.sayingWhy(.offline) { try await transfer.offer() } }
        work.bring = { offer in try await UpdateRefusal.sayingWhy(.connectionLost) { try await install.bring(offer, from: transfer) } }
        work.ready = { try install.readyVersion() }
        work.discard = { try install.discardReady() }
        work.refused = { install.refused }
        work.install = { version, _ in try await install.putIn(version) }
        work.hasPower = { UpdatePower.isEnough() }
        work.staysOpen = true
        return work
    }
}

/// What bringing a version would spend. Asked only when there is one to bring.
enum LinuxSpending {
    /// The word of NetworkManager: 1 is yes, and 3 a guess that it is, as with the network of a phone. Nil when it does not say.
    static func isMetered(_ answer: Int?) -> Bool { answer == 1 || answer == 3 }

    /// Plugged in, or with battery to spare. The battery of a mouse is not one of the computer.
    static func hasPower(_ supplies: URL = URL(fileURLWithPath: "/sys/class/power_supply", isDirectory: true)) -> Bool {
        let all = (try? FileManager.default.contentsOfDirectory(at: supplies, includingPropertiesForKeys: nil)) ?? []
        return !all.contains { supply in
            func read(_ name: String) -> String? {
                (try? String(contentsOf: supply.appending(path: name), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard read("type") == "Battery", read("scope") != "Device", read("status") == "Discharging",
                  let left = read("capacity").flatMap(Double.init) else { return false }
            return left / 100 < UpdatePower.least
        }
    }
}

/// Looks for a new version once a day, tells of it once and shows it in Settings. Nothing of it runs in between: the end of a
/// request, or the person coming back to the computer, is when it is asked whether a day went by.
@MainActor
public final class LinuxUpdates {
    private let model: UpdateModel
    private var state = AgentState.idle
    private var isOpen = false
    private let center: NotificationCenter
    private var asked: [any NSObjectProtocol] = []
    private let pause: @Sendable () async -> Void
    private var waiting: Task<Void, Never>?
    /// The last notice found no room: the person was typing, or was not there.
    private var hadNoRoom = false
    /// Ten seconds apart. After that it waits for the end of a request, or for the person to come back.
    private static let tries = 12

    /// `notice` says whether it was shown. `sinceInput`: the seconds since the person last touched the computer; nil when nobody knows.
    public init(_ model: UpdateModel, settings: WindowsSettings, notice: @escaping (_ title: String, _ text: String) -> Bool,
                sinceInput: @escaping () -> Double? = secondsSinceInput, installed: @escaping () -> Void = SystemNotice.askForLogin, center: NotificationCenter = .default,
                pause: @escaping @Sendable () async -> Void = { try? await Task.sleep(for: .seconds(10)) }) {
        (self.model, self.center, self.pause) = (model, center, pause)
        model.isFree = { [weak self] in self.map { [.idle, .interrupted, .error].contains($0.state) } ?? false }
        // Not over what the person is writing, nor to an empty chair.
        model.announce = { [weak self] text in
            let isShown = sinceInput().map { $0 > 5 && $0 < 120 } != false && notice(UpdateText().noticeTitle, text)
            self?.hadNoRoom = !isShown
            return isShown
        }
        model.changed = { [weak model] in if let model { settings.show(model) } }
        listen(.versaillesUpdateAutomatic) { $0.setAutomatic($1 as? Bool ?? true) }
        listen(.versaillesUpdateLook) { model, _ in model.check() }
        // Nothing leaves: it goes in with the app open, which goes on as it was until the next login.
        model.leave = { [weak model] in
            Task {
                _ = await model?.install()
                if case .installed = model?.phase { installed() }
            }
        }
        listen(.versaillesUpdateRestart) { model, _ in model.restart() }
        listen(.versaillesUpdatePage) { model, _ in
            if case let .available(version) = model.phase { model.openChanges(of: version) }
        }
        settings.show(model)
    }

    isolated deinit {
        waiting?.cancel()
        asked.forEach(center.removeObserver)
    }

    private func listen(_ name: Notification.Name, _ act: @escaping @MainActor (UpdateModel, Any?) -> Void) {
        // With the main queue here, whoever posts from it would wait for itself forever.
        asked.append(center.addObserver(forName: name, object: nil, queue: nil) { [model] note in
            let isOn = note.object as? Bool
            Task { @MainActor in act(model, isOn) }
        })
    }

    /// The app is open and working.
    public func start() {
        isOpen = true
        model.start()
        // A version that never gets here three times is one that does not open: the extension then offers the one before.
        GnomeShell().send("Opened")
    }

    public func change(to state: AgentState) async {
        self.state = state
        guard model.isFree() else { return }
        model.settled()
        await look()
    }

    /// The person is at the computer again.
    public func personReturned() async { await look() }

    /// Not as the app opens, when there is enough to do.
    private func look() async {
        guard isOpen else { return }
        await model.checkIfDue()
        model.settled()
        // Who comes back has just typed a password.
        guard hadNoRoom, waiting == nil else { return }
        waiting = Task { [weak self, pause] in
            for _ in 0..<Self.tries {
                await pause()
                guard !Task.isCancelled, let self, self.hadNoRoom else { break }
                self.model.settled()
            }
            self?.waiting = nil
        }
    }
}

/// What GNOME tells every program about how long nobody uses the computer.
public func secondsSinceInput() -> Double? {
    SessionBus.session.callNow("org.gnome.Mutter.IdleMonitor", "/org/gnome/Mutter/IdleMonitor/Core", "org.gnome.Mutter.IdleMonitor",
                               "GetIdletime", [])?[0]?.number.map { Double($0) / 1000 }
}
