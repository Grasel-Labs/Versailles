import AppKit
import VersaillesRuntime

/// Forgets what was just said and answered, and the sound kept to judge the last words, when nobody is at this Mac any more (locked,
/// asleep, another user), when the call by voice is turned off and when the app quits. Only notifications of the system: nothing runs while it waits.
@MainActor
public final class ConversationEnd {
    private let conversation: RecentConversation
    private let presence: SessionPresence
    private let defaults: UserDefaults
    private let app: NotificationCenter
    private let forgetSound: @MainActor (_ sparingARequest: Bool) -> Void
    private let personLeft: @MainActor () -> Void
    private var wasOn = false
    private var settings: (any NSObjectProtocol)?
    private var quitting: (any NSObjectProtocol)?

    /// `personLeft`: what was asked for goes too. `filter`: the one that kept the sound of the words (the recording test's own).
    public convenience init(of conversation: RecentConversation, personLeft: @escaping @MainActor () -> Void = {},
                            using filter: MusicFilter = .shared) {
        self.init(of: conversation, presence: SessionPresence(), defaults: .standard,
                  forgetSound: { VoiceInTheRoom.forgetSound(sparingARequest: $0, using: filter) },
                  personLeft: personLeft)
    }

    init(of conversation: RecentConversation, presence: SessionPresence, defaults: UserDefaults, app: NotificationCenter = .default,
         forgetSound: @escaping @MainActor (_ sparingARequest: Bool) -> Void = { VoiceInTheRoom.forgetSound(sparingARequest: $0) },
         personLeft: @escaping @MainActor () -> Void = {}) {
        self.conversation = conversation
        self.presence = presence
        self.defaults = defaults
        self.app = app
        self.forgetSound = forgetSound
        self.personLeft = personLeft
    }

    public var personIsAway: Bool { presence.hasLeft }

    public func start() {
        guard settings == nil else { return }
        presence.start(changed: { [forgetSound] present in
            guard !present else { return }
            forgetSound(false)
        }, personLeft: { [conversation, personLeft] in
            conversation.personLeft()
            personLeft()
        })
        quitting = app.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [forgetSound] _ in
            MainActor.assumeIsolated { forgetSound(false) }
        }
        wasOn = WakeSettings.load(from: defaults).isActive
        settings = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.settingsChanged() } }
    }

    private func settingsChanged() {
        let isOn = WakeSettings.load(from: defaults).isActive
        if wasOn, !isOn {
            conversation.forget()
            forgetSound(true)
        }
        wasOn = isOn
    }
}
