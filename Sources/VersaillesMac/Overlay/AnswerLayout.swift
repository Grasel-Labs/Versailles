import AppKit
import CoreText

/// Where each word of an answer goes: lines broken once, at one fixed width, so a word already on screen never moves
/// to another line while the rest is still being written. The pill's size follows from it.
struct AnswerLayout: Equatable {
    static let fontSize: CGFloat = 17
    static let lineHeight: CGFloat = 23
    static let maximumTextWidth: CGFloat = 400
    /// Past this many lines the pill stops growing and the answer scrolls.
    static let maximumLines = 5
    /// The pill's height with one line, and its corner radius: the same capsule as every other state.
    static let singleLineHeight: CGFloat = 56
    static let leading: CGFloat = 58
    static let trailing: CGFloat = 24

    struct Row: Equatable {
        let text: String
        let characters: Range<Int>
        let width: CGFloat
    }

    let rows: [Row]
    var lines: [String] { rows.map(\.text) }
    let widestLine: CGFloat

    static func font() -> NSFont { .systemFont(ofSize: fontSize, weight: .medium) }

    /// `isComplete`: nothing else comes, so a last line with one short word may borrow the word before it.
    init(_ text: String, isComplete: Bool, maximumWidth: CGFloat = Self.maximumTextWidth, previous: AnswerLayout? = nil) {
        let attributes: [NSAttributedString.Key: Any] = [.font: Self.font()]
        let string = text as NSString
        let typesetter = CTTypesetterCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        var ranges: [NSRange] = []
        var start = 0
        while start < string.length {
            let count = max(1, CTTypesetterSuggestLineBreak(typesetter, start, Double(maximumWidth)))
            ranges.append(NSRange(location: start, length: min(count, string.length - start)))
            start += count
        }
        func width(_ range: NSRange) -> CGFloat {
            let line = string.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
            return ceil((line as NSString).size(withAttributes: attributes).width)
        }
        // A text shown in its own lines keeps them: only a line broken for the width may give a word.
        if isComplete, ranges.count > 1, let last = ranges.last, width(last) < maximumWidth * 0.2,
           !string.substring(with: ranges[ranges.count - 2]).hasSuffix("\n") {
            let above = ranges[ranges.count - 2]
            let trimmed = string.substring(with: above).trimmingCharacters(in: .whitespaces) as NSString
            let space = trimmed.range(of: " ", options: .backwards)
            if space.location != NSNotFound {
                let kept = NSRange(location: above.location, length: space.location + 1)
                let moved = NSRange(location: NSMaxRange(kept), length: NSMaxRange(last) - NSMaxRange(kept))
                // Only when the line above stays the longer one: a lone word is better than a short line over a long one.
                if width(moved) <= maximumWidth, width(kept) >= width(moved) {
                    ranges[ranges.count - 2] = kept
                    ranges[ranges.count - 1] = moved
                }
            }
        }
        // Keep the original character positions, including spaces and paragraph breaks.
        // Only a changed line needs a new width. A correction or final rebalance can change more than one.
        var offset = 0
        rows = ranges.enumerated().map { index, range in
            let raw = string.substring(with: range)
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let first = offset + raw.prefix(while: \.isWhitespace).count
            offset += raw.count
            let characters = first..<(first + line.count)
            if let previous, index < previous.rows.count {
                let old = previous.rows[index]
                if old.characters == characters, old.text == line { return old }
            }
            return Row(text: line, characters: characters, width: width(range))
        }
        widestLine = rows.map(\.width).max() ?? 0
    }

    func visibleRows(at scroll: CGFloat) -> Range<Int> {
        let first = min(rows.count, max(0, Int(floor(scroll / Self.lineHeight))))
        let last = Int(ceil((scroll + visibleHeight) / Self.lineHeight))
        return first..<min(rows.count, max(first, last))
    }

    var scrolls: Bool { rows.count > Self.maximumLines }
    var textHeight: CGFloat { CGFloat(rows.count) * Self.lineHeight }
    /// The part of the text the pill shows at once.
    var visibleHeight: CGFloat { CGFloat(min(max(1, rows.count), Self.maximumLines)) * Self.lineHeight }
    var size: CGSize {
        CGSize(width: max(150, Self.leading + widestLine + Self.trailing),
               height: visibleHeight + Self.singleLineHeight - Self.lineHeight)
    }
}

/// One length of the pill on the Dobra's spring. A new target starts from where the length is and how fast it goes, so
/// an answer that grows while the pill is still opening never makes it stop or jump.
struct DobraSpring: Equatable {
    static let duration: TimeInterval = 0.6
    private static let response = 0.34, damping = 0.9

    private(set) var start: TimeInterval
    private(set) var target: CGFloat
    private var displacement: Double
    private var velocity: Double

    init(_ value: CGFloat, at start: TimeInterval = 0) {
        self.start = start
        target = value
        displacement = 0
        velocity = 0
    }

    mutating func move(to newTarget: CGFloat, at now: TimeInterval) {
        guard newTarget != target else { return }
        let (value, speed) = state(at: now)
        self = Self(newTarget, at: now)
        displacement = Double(value - newTarget)
        velocity = speed
    }

    func value(at now: TimeInterval) -> CGFloat { state(at: now).value }

    private func state(at now: TimeInterval) -> (value: CGFloat, speed: Double) {
        let t = max(0, now - start)
        guard t < Self.duration, displacement != 0 || velocity != 0 else { return (target, 0) }
        let omega = 2 * .pi / Self.response, decay = Self.damping * omega
        let wave = omega * sqrt(1 - Self.damping * Self.damping)
        let b = (velocity + decay * displacement) / wave
        let envelope = exp(-decay * t), c = cos(wave * t), s = sin(wave * t)
        let x = envelope * (displacement * c + b * s)
        let speed = envelope * ((b * wave - decay * displacement) * c - (displacement * wave + decay * b) * s)
        // The last of it is taken to zero before the timeline stops, as in `DobraMotion`.
        let rest = 1 - DobraMotion.ease((t - 0.4) / (Self.duration - 0.4))
        return (target + CGFloat(x * rest), speed * rest)
    }
}
