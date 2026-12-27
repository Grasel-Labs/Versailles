import Foundation
import VersaillesCore

/// `press cmd+=`, `press cmd+shift+:`, `press esc`: the key by its symbol, or by a name that is not the one of the grammar. It is
/// turned into the grammar's own before anything judges it, so one shortcut has one name for the safety gate and the history.
enum KeyByAnotherName {
    /// `press *`, `press times`, `press ÷` on a calculator: the sign of a sum, typed as a whole sum is (`type "12*8="`). No key has × and ÷,
    /// and where * and / are is not the same on every keyboard. Only for a calculator: elsewhere a sign alone may be a command.
    static func signOfASum(in line: String) -> Action? {
        guard let written = key(in: line) else { return nil }
        let name = written.count == 1 ? written : written.replacingOccurrences(of: "[ _]+", with: "-", options: .regularExpression)
        return signs.first { $0.value.contains(name) }.map { .typeText(text: $0.key, into: nil) }
    }

    private static let signs: [String: Set<String>] = [
        "+": ["+", "plus", "plus-sign", "add"], "-": ["-", "−", "–", "minus", "minus-sign", "subtract"],
        "*": ["*", "×", "times", "multiply", "multiplied-by", "asterisk", "star"], "/": ["/", "÷", "slash", "divide", "divided-by", "division"],
    ]

    /// What a `press` line says to press, in lower case and with no quotes around it.
    private static func key(in line: String) -> String? {
        guard line.lowercased().hasPrefix("press ") else { return nil }
        let written = line.dropFirst(6).trimmingCharacters(in: .whitespaces).lowercased()
        return written.count > 2 && written.hasPrefix("\"") && written.hasSuffix("\"") ? String(written.dropFirst().dropLast()) : written
    }

    static func press(in line: String, on system: HostSystem = .current) -> Action? {
        guard let written = key(in: line) else { return nil }
        var parts = written.split(separator: "+", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        // `cmd++`: the last one is the key.
        if parts.count > 1, parts.suffix(2) == ["", ""] { parts.replaceSubrange((parts.count - 2)..., with: ["plus"]) }
        if parts.count == 1, let command = WindowsCommand(rawValue: parts[0].replacingOccurrences(of: "[ _]+", with: "-", options: .regularExpression)),
           command.isKnown(on: system) {
            return .press(KeyCombo(command))
        }
        guard let name = parts.popLast(), let key = named(name) else { return nil }
        if key.sign == .plus, parts.contains(where: ["cmd", "command", "ctrl", "control"].contains) {
            // The shortcut told as ⌘+ is the one of ⌘=, with no shift: that is the key the sign is on.
            parts.removeAll { $0 == "shift" }
        } else if key.sign != .own, !parts.contains("shift") {
            parts.append("shift")
        }
        return Action(line: "press " + (parts + [key.name.rawValue]).joined(separator: "+"))
    }

    private enum Sign { case own, shifted, plus }

    private static func named(_ written: String) -> (name: KeyName, sign: Sign)? {
        // "page up", "left_bracket"; `-` and `_` alone are keys.
        let name = written.count == 1 ? written : written.replacingOccurrences(of: "[ _]+", with: "-", options: .regularExpression)
        if ["+", "plus", "plus-sign"].contains(name) { return (.equal, .plus) }
        if let key = KeyName(rawValue: name) ?? own.first(where: { $0.value.contains(name) })?.key { return (key, .own) }
        return shifted.first { $0.value.contains(name) }.map { ($0.key, .shifted) }
    }

    private static let own: [KeyName: Set<String>] = [
        .equal: ["=", "equals", "equal-sign", "equals-sign"], .minus: ["-", "−", "–", "hyphen", "dash", "minus-sign"],
        .comma: [","], .period: [".", "dot", "full-stop"], .slash: ["/", "forward-slash"], .backslash: ["\\", "back-slash"],
        .semicolon: [";", "semi-colon"], .quote: ["'", "apostrophe", "single-quote"], .grave: ["`", "backtick", "back-tick", "backquote", "grave-accent"],
        .leftBracket: ["[", "open-bracket", "left-square-bracket", "bracket-left"],
        .rightBracket: ["]", "close-bracket", "right-square-bracket", "bracket-right"],
        .return: ["enter"], .escape: ["esc"], .delete: ["backspace"], .space: ["spacebar", "space-bar"],
        .pageUp: ["pageup", "pgup"], .pageDown: ["pagedown", "pgdn", "pgdown"],
        .up: ["up-arrow", "arrow-up", "arrowup"], .down: ["down-arrow", "arrow-down", "arrowdown"],
        .left: ["left-arrow", "arrow-left", "arrowleft"], .right: ["right-arrow", "arrow-right", "arrowright"],
    ]
    /// Typed with shift held. Not the signs over the digits: `#` alone deletes in some mail pages, and the gate knows it by no name.
    private static let shifted: [KeyName: Set<String>] = [
        .semicolon: [":", "colon"], .slash: ["?", "question-mark"], .comma: ["<", "less-than"], .period: [">", "greater-than"],
        .leftBracket: ["{", "left-brace", "open-brace"], .rightBracket: ["}", "right-brace", "close-brace"],
        .backslash: ["|", "pipe"], .grave: ["~", "tilde"], .minus: ["_", "underscore"], .quote: ["double-quote"],
    ]
}
