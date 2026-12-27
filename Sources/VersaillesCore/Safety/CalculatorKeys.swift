import Foundation

/// The keys of the calculator that comes with the system, pressed there or on the keyboard. A sum sends nothing to anybody and is worked out
/// again, so none of them asks. Whatever else a calculator has keeps its rule: its memory, its history, its menus, its window, copying and
/// pasting.
enum CalculatorKeys {
    /// Whether that calculator is what `target` is in, with nothing open over it. By which program it is and never by its name; on Windows
    /// where the program lives is not enough, and who signed it was checked too (`TargetContext.editsDocuments`). On Linux a window says by
    /// itself which program it is of, so what was checked is the file that runs.
    static func areInFront(_ target: TargetContext) -> Bool {
        KnownApplications.isSystemCalculator(target.app?.bundleID, on: target.system) && target.returnIsANewLine && target.sensitiveFlows.isEmpty
            && !target.mayShowADialog && !target.isSecureTextField && !target.isFocusedElementSecure && !target.isSystemSecurityDialog
            && !target.isOwnConfirmationUI
    }

    /// Whether all that `action` does is press keys of a sum on the display. With the focus unknown the keys may land anywhere; on a line of
    /// the history Delete takes the line away. A button with the focus is judged as its click too (`KeyOnAButton`).
    static func areAll(of action: Action, on target: TargetContext) -> Bool {
        guard target.isAtACalculator, let role = target.element?.role, !elsewhere.contains(role) else { return false }
        switch action {
        case let .press(combo):
            return combo.modifiers.isEmpty && keys.contains(combo.key) || combo.modifiers == [.shift] && shifted.contains(combo.key)
        case let .typeText(text, _): return !text.isEmpty && text.allSatisfy { $0.isNewline || typed.contains($0) }
        default: return false
        }
    }

    /// Whether `element` is one of the keys that empty the display or take a digit away. The others say nothing that asks, and "Limpar
    /// histórico" or "Clear all memory" is no key of a sum. Each name it has has to be of such a key.
    static func isOneThatClears(_ element: ScreenElement?) -> Bool {
        guard let element, element.role == .button else { return false }
        let names = [element.title, element.label].compactMap { $0.map(SafetyTextAnalysis.normalized) }.filter { !$0.isEmpty }
        return !names.isEmpty && names.allSatisfy(clearing.contains)
    }

    private static let elsewhere: Set<ElementRole> = [.checkbox, .radio, .popUpButton, .link, .menuItem, .menu, .menuBar, .list, .row, .cell]
    private static let keys: Set<String> = [
        "0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "period", "comma", "minus", "slash", "equal", "return", "escape", "delete", "forward-delete", "c",
    ]
    /// Percent, power, times, both parentheses and plus.
    private static let shifted: Set<String> = ["5", "6", "8", "9", "0", "equal"]
    private static let typed = Set("0123456789+-*/=.,%^() ×÷−x")
    private static let clearing: Set<String> = [
        "c", "ac", "ce", "del", "⌫", "delete", "backspace", "clear", "clear all", "all clear", "clear entry",
        "apagar", "excluir", "retroceder", "limpar", "limpar tudo", "limpar entrada",
    ]
}
