import Foundation

/// A request to swap two windows: each one goes to the place and size of the other. Names are the display names
/// the application catalog gives, or nil when the request names neither of them. The bundle identifiers, when known,
/// choose the windows; the names stay for the sentence.
public struct WindowSwap: Hashable, Codable, Sendable {
    public var first: String?
    public var second: String?
    public var firstBundleID: String?
    public var secondBundleID: String?

    public init(first: String? = nil, second: String? = nil, firstBundleID: String? = nil, secondBundleID: String? = nil) {
        self.first = first
        self.second = second
        self.firstBundleID = firstBundleID
        self.secondBundleID = secondBundleID
    }
}

/// Why a window cannot be moved for a swap.
public enum WindowMoveBlock: String, Hashable, Codable, Sendable {
    case fullScreen, maximized, system
}

/// One window on the screen, as the platform sees it when a swap is asked.
public struct SwappableWindow: Hashable, Sendable {
    /// Platform identity of the window.
    public var id: UInt64
    public var app: AppRef
    /// Frame in global screen points, from the top left of the main screen, as `WindowPlace` counts.
    public var frame: Rect
    /// Free area of the screen the window is on (menu bar and Dock left out).
    public var area: Rect
    /// The window in front: the front application's frontmost window.
    public var isFront: Bool
    /// Nil for a window that moves and resizes; why not otherwise.
    public var block: WindowMoveBlock?

    public init(id: UInt64, app: AppRef, frame: Rect, area: Rect, isFront: Bool = false, block: WindowMoveBlock? = nil) {
        self.id = id
        self.app = app
        self.frame = frame
        self.area = area
        self.isFront = isFront
        self.block = block
    }
}

/// A window the application placed recently, for a swap that names none of the two. `frame`: nil when the platform
/// kept no frame; `place`: the place asked, when the platform kept it, so two placements at the same place overlap.
public struct RecentlyPlacedWindow: Hashable, Sendable {
    public var app: AppRef
    public var frame: Rect?
    public var place: WindowPlace?

    public init(app: AppRef, frame: Rect? = nil, place: WindowPlace? = nil) {
        self.app = app
        self.frame = frame
        self.place = place
    }
}

/// Where one window of a swap goes: to the frame the other one had, in the place the other one filled.
public struct WindowMove: Hashable, Sendable {
    public var id: UInt64
    public var app: AppRef
    public var from: Rect
    /// The frame of the other window, exact.
    public var to: Rect
    /// Where a window that keeps its own size leans, within `area`, when it refuses `to`.
    public var place: WindowPlace
    public var area: Rect

    public init(id: UInt64, app: AppRef, from: Rect, to: Rect, place: WindowPlace, area: Rect) {
        self.id = id
        self.app = app
        self.from = from
        self.to = to
        self.place = place
        self.area = area
    }
}

/// Where a window was before a swap, kept to put both back.
public struct WindowRestore: Hashable, Sendable {
    public var id: UInt64
    public var app: AppRef
    public var frame: Rect
    public var area: Rect

    public init(id: UInt64, app: AppRef, frame: Rect, area: Rect) {
        self.id = id
        self.app = app
        self.frame = frame
        self.area = area
    }
}

/// What moving the windows of a swap came to.
public enum WindowMoveOutcome: Hashable, Sendable {
    /// Both are where they were asked, with where each was to put them back.
    case done(undo: [WindowRestore])
    /// A window cannot be moved: nothing was moved.
    case blocked(app: AppRef, why: WindowMoveBlock)
    /// The program refused to let one of them go there: both are put back as they were.
    case refused(app: AppRef)
    /// The person took a window in hand: nothing more was done.
    case taken
    /// There are not two windows to swap.
    case notEnoughWindows
    /// The platform cannot do it.
    case unavailable
}
