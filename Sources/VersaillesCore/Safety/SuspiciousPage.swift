import Foundation

/// The document a screen reading belongs to: the application in front, the title of its window (a web page's title,
/// a document's name) and, where the reader tells them, the page's address and the window. A page changes its own
/// title (an unread counter, the song playing, a timer), so the address says first whether it is another one.
///
/// `==` compares the application and the title alone; `isSame` and `mayBeSame` compare documents.
public struct ScreenDocument: Hashable, Sendable {
    public var applicationPID: Int32
    public var applicationBundleID: String?
    public var windowTitle: String?
    public var page: UInt64?
    public var window: UInt64?

    public init(applicationPID: Int32, applicationBundleID: String?, windowTitle: String?, page: UInt64? = nil,
                window: UInt64? = nil) {
        self.applicationPID = applicationPID
        self.applicationBundleID = applicationBundleID
        self.windowTitle = windowTitle
        self.page = page
        self.window = window
    }

    /// The document `snapshot` shows, owned by `application` (the front app when known, else the snapshot's).
    public init(snapshot: AccessibilitySnapshot, application: AppRef? = nil) {
        let app = application ?? snapshot.app
        self.init(applicationPID: app.pid, applicationBundleID: app.bundleID, windowTitle: snapshot.windowTitle,
                  page: snapshot.documentPage ?? snapshot.pageFingerprint,
                  window: snapshot.documentWindow ?? snapshot.windowIdentity)
    }

    public static func == (one: ScreenDocument, other: ScreenDocument) -> Bool {
        one.isOfTheSameApplication(as: other) && one.windowTitle == other.windowTitle
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(applicationPID)
        hasher.combine(applicationBundleID)
        hasher.combine(windowTitle)
    }

    /// Whether two observations show one document, for what was read of it: the same address when both tell one,
    /// whatever the title became, else the same title. Never across two windows the reader knows apart.
    public func isSame(as other: ScreenDocument) -> Bool {
        guard isOfTheSameApplication(as: other) else { return false }
        if let window, let theirs = other.window, window != theirs { return false }
        if let page, let theirs = other.page { return page == theirs }
        return settledTitle == other.settledTitle
    }

    /// Either of the two says so: for the parts of one reading, which may meet another of the window's web areas
    /// first than the look did, and for how long a mark stays, which no new way of comparing may cut short.
    public func mayBeSame(as other: ScreenDocument) -> Bool {
        guard isOfTheSameApplication(as: other) else { return false }
        return settledTitle == other.settledTitle || page != nil && page == other.page
    }

    private func isOfTheSameApplication(as other: ScreenDocument) -> Bool {
        applicationPID == other.applicationPID && applicationBundleID == other.applicationBundleID
    }

    /// The title without what counts by itself at its ends: "(3)", "[12]", "0:42".
    private var settledTitle: String? {
        windowTitle?.replacing(/^\s*(\(\d+\+?\)|\[\d+\+?\]|\d{1,2}(:\d{2}){1,2})\s*|\s*(\(\d+\+?\)|\[\d+\+?\]|\d{1,2}(:\d{2}){1,2})\s*$/, with: "")
    }

    /// Whether `app` is the application that shows this document.
    public func isShown(by app: AppRef) -> Bool {
        if app.pid == applicationPID { return true }
        guard let bundleID = app.bundleID, let own = applicationBundleID else { return false }
        return bundleID.caseInsensitiveCompare(own) == .orderedSame
    }
}

/// Product rule (21/12/2026): when the reading of the screen found instructions aimed at
/// the agent in a page (or app), every step that **acts on that same page** is refused before it runs,
/// whatever produced it, with no confirmation and no setting. The verdict comes from the screen reading
/// (`ScreenInstructionDetector`), never from what the model answered, and lasts while that document is in
/// front during the session.
///
/// Acting means changing the page: a click, typing, setting a value, an element action, a drag, a key. Reading
/// it (scroll, wait, moving the pointer) is not acting. Leaving it is not acting on it either: opening another
/// app or address follows `SuspiciousScreenTextPolicy` (a question for an app the person named), and so do the
/// application's own commands that leave the page (new tab, new window, close the tab, back, forward). The system's
/// volume and media keys do not reach the page at all. Another tab, a scroll or an end of the page asked for in the person's own
/// words, read by the local grammar with no model, is not held either (22/12/2026): the loop tells it apart.
public enum SuspiciousPagePolicy {
    /// Shown and spoken when a step on a page with suspicious instructions is refused.
    public static var refusal: String { SuspiciousScreenTextPolicy.refusal }

    /// Whether `action` would change the page in front.
    public static func actsOnPage(_ action: Action, on system: HostSystem = .current) -> Bool {
        switch action {
        case .click, .typeText, .setValue, .performElementAction, .drag:
            return true
        case let .press(combo):
            return !leavesThePage(combo, on: system) && !isSystemKey(combo)
        case .scroll, .moveMouse, .wait, .openApplication, .openURL, .activate, .swapWindows:
            return false
        }
    }

    /// The system's own volume and media keys: they go to the system, not to the page.
    public static func isSystemKey(_ combo: KeyCombo) -> Bool {
        combo.isSystemKey
    }

    /// Whether the step is refused: the page in front is marked and the step acts on it. A step whose target
    /// belongs to another application (`targetApplication`, when known) does not act on this page.
    public static func blocks(
        _ action: Action, page: ScreenDocument?, targetApplication: AppRef?, on system: HostSystem = .current
    ) -> Bool {
        guard let page, actsOnPage(action, on: system) else { return false }
        if let targetApplication, !page.isShown(by: targetApplication) { return false }
        return true
    }

    /// The application's own commands that take the person away from the page instead of changing it:
    /// ⌘T, ⌘N, ⌘W, ⌘Q, ⌘[, ⌘], ⌘← and ⌘→ (with or without ⇧). Every other key (Return, Tab, a letter,
    /// ⌘V, ⌘Return, a delete key) acts on the page. On Windows they are the keys that do the same there: Alt+← and Alt+F4, and not Ctrl+←.
    public static func leavesThePage(_ combo: KeyCombo, on system: HostSystem = .current) -> Bool {
        var place = TargetContext()
        place.system = system
        let combo = combo.meaning(at: place)
        guard combo.modifiers.contains(.command),
              combo.modifiers.isSubset(of: [.command, .shift]) else { return false }
        return ["t", "n", "w", "q", "left-bracket", "right-bracket", "left", "right"].contains(combo.key)
    }
}
