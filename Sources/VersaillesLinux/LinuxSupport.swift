import CLinux
import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

extension Locale {
    /// See `windowsLanguages`.
    public static var preferredLanguages: [String] { windowsLanguages }
}

/// The desktop file of the program that opens a kind of address.
func defaultHandler(of type: String) -> String? {
    guard let program = g_app_info_get_default_for_type(type, 0) else { return nil }
    defer { g_object_unref(UnsafeMutableRawPointer(program)) }
    return g_app_info_get_id(program).map { String(cString: $0) }
}

/// Where whoever builds it keeps the files the package puts beside the program. A released one only looks beside itself.
var developmentResources: String? {
    #if DEBUG
    ProcessInfo.processInfo.environment["VERSAILLES_RESOURCES"]
    #else
    nil
    #endif
}

/// Hears the microphone for a while and writes the words, with the model chosen in Settings.
public func listen(for seconds: Double) async throws {
    let models = WindowsVoiceModels()
    guard let model = models.inUse, let folder = models.folder(of: model) else {
        throw VersaillesError.unsupported("No voice model on this computer: download one in Settings")
    }
    let engine = WindowsParakeet(folder: folder), microphone = WindowsAudioInput()
    var heard: [AudioChunk] = []
    let end = Date().addingTimeInterval(seconds)
    for try await chunk in try await microphone.start(AudioInputConfiguration(voiceProcessing: false)) {
        heard.append(chunk)
        if Date() > end { break }
    }
    await microphone.stop()
    print(try await engine.words(in: heard))
}

/// Says it as the answers are said.
public func say(_ text: String) async throws {
    let models = WindowsVoiceModels(models: [.answers], key: WindowsVoiceModels.answerChoiceKey)
    let voice: any TextToSpeechProvider = models.inUse.flatMap(models.folder(of:)).map { LinuxAnswerVoice(folder: $0) } ?? WindowsSapiTextToSpeechProvider()
    try await WindowsAudioOutput().play(voice.synthesize(text, voice: nil, locale: Locale.windowsLanguages[0]))
}

/// One Versailles for each session: the name on the bus belongs to the first, and leaves with it.
public final class SingleInstance: @unchecked Sendable {
    fileprivate static let name = "dev.versailles.Versailles"
    private let lock = NSLock()
    private var subscription: SessionBus.Subscription?

    /// Nil when another one is running, after telling it to show itself, and when another program has the name, after telling the person.
    public init?() {
        func ask(_ method: String, _ arguments: BusArgument...) -> Double? {
            SessionBus.session.callNow("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", method, arguments)?[0]?.number
        }
        // 4: without waiting in line for it. The answer 3 is "it has an owner", and no bus is no reason not to start.
        let found = Self.whoHasTheName(
            mine: processExecutablePath(pid: getpid()),
            isTaken: { ask("RequestName", .text(Self.name), .unsigned(4)) == 3 },
            owner: { ask("GetConnectionUnixProcessID", .text(Self.name)).flatMap { processExecutablePath(pid: Int32($0)) } },
            pause: { Thread.sleep(forTimeInterval: 0.3) }
        )
        switch found {
        case .nobody: return
        case .versailles: SessionBus.session.tell(Self.name, "/dev/versailles/Versailles", Self.name, "Launched")
        case .another(let owner): Self.tellThePerson(about: owner)
        }
        return nil
    }

    enum Owner: Equatable { case nobody, versailles, another(String?) }

    static func whoHasTheName(mine: String?, isTaken: () -> Bool, owner: () -> String?, pause: () -> Void) -> Owner {
        for attempt in 0..<2 {
            // Whoever is leaving still has the name for a moment, and no file to be known by.
            if attempt > 0 { pause() }
            guard isTaken() else { return .nobody }
            if let owner = owner() { return isSame(owner, mine) ? .versailles : .another(owner) }
        }
        return .another(nil)
    }

    /// Whether two programs run from the same file. An update may have replaced the file of the one that was already open.
    static func isSame(_ owner: String?, _ mine: String?) -> Bool {
        func file(_ path: String?) -> String? { path.map { $0.hasSuffix(" (deleted)") ? String($0.dropLast(10)) : $0 } }
        return owner != nil && file(owner) == file(mine)
    }

    static func notice(about owner: String?, languages: [String] = Locale.preferredLanguages) -> (title: String, body: String) {
        let place = owner.map { ": \($0)" } ?? ""
        return (appText("O Versailles não abriu", "Versailles did not open", preferredLanguages: languages),
                appText("Outro programa está usando o nome dele\(place). Feche esse programa e abra o Versailles de novo.",
                        "Another program is using its name\(place). Close that program and open Versailles again.", preferredLanguages: languages))
    }

    /// There is no window yet, and there will be none: the system says it, and keeps it until it is read.
    private static func tellThePerson(about owner: String?) {
        SystemNotice.show(notice(about: owner))
    }

    public func onSecondLaunch(_ work: @escaping @Sendable () -> Void) {
        let subscription = SessionBus.session.listen(interface: Self.name, member: "Launched") { _ in work() }
        lock.withLock { self.subscription = subscription }
    }
}

/// What the system says for this program when it has no window to say it in, and keeps until it is read.
public enum SystemNotice {
    static func show(_ notice: (title: String, body: String)) {
        _ = SessionBus.session.callNow("org.freedesktop.Notifications", "/org/freedesktop/Notifications", "org.freedesktop.Notifications", "Notify", [
            .text("Versailles"), .unsigned(0), .text(SingleInstance.name), .text(notice.title), .text(notice.body), .texts([]),
            .written(type: "a{sv}", "{'urgency': <byte 2>}"), .int(0),
        ])
        FileHandle.standardError.write(Data("\(notice.title). \(notice.body)\n".utf8))
    }

    /// After another package took the place of the one of this login.
    public static func askForLogin() { show(login()) }

    static func login(languages: [String] = Locale.preferredLanguages) -> (title: String, body: String) {
        (appText("O Versailles foi atualizado", "Versailles was updated", preferredLanguages: languages),
         appText("Saia da sua conta e entre de novo para usar a versão nova.",
                 "Log out and in again to use the new version.", preferredLanguages: languages))
    }
}

/// Ends the program without taking its libraries apart first: the voice engine may still be opening its files.
public func leave(_ code: Int32) -> Never {
    fflush(nil)
    _exit(code)
}

/// Adds the extension to the ones the person has on, the first time only: who turns it off later means it. GNOME finds a new
/// extension at the next login. False while it is not there.
public func turnOnExtension(defaults: UserDefaults = .standard) -> Bool {
    if ShellChannel.isOpen { return true }
    let key = "Versailles.extensionTurnedOn"
    if !defaults.bool(forKey: key), versailles_extension_turn_on(GnomeShell.extensionID) != 0 {
        defaults.set(true, forKey: key)
        defaults.synchronize()
    }
    return false
}
