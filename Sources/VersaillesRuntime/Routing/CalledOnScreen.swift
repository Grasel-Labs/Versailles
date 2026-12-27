import VersaillesCore

/// The orders of whoever called that the screen in front settles: "copia isso", "cola aqui", "click the Send button", "abre a nota
/// Compras".
///
/// No model is asked, and the gate still judges each as what a model chose: what it asked before a cut, a paste or a click on "Delete" while a model did
/// them, it asks now.
enum CalledOnScreen {
    /// On a copy or a cut of what is selected. Nothing may be, and only the clipboard tells.
    static let takingRationale = "asked to take what is selected"
    static let pastingRationale = "asked to paste what was copied"

    /// Whether `step` is the copy, the cut or the paste of whoever called. Right after an answer "copia isso" and "cola aqui" may be about it.
    static func isOfTheClipboard(_ step: ActionStep) -> Bool { [takingRationale, pastingRationale].contains(step.rationale) }

    static func step(for transcript: Transcript, on screen: AccessibilitySnapshot, system: HostSystem = .current) -> (action: Action, rationale: String?)? {
        let grammar = FastPathEngine(system: system)
        if let keys = grammar.clipboardOrder(transcript, on: screen) { return (keys, EndCheck.copies(keys) ? takingRationale : pastingRationale) }
        guard let name = grammar.buttonAsked(transcript) else {
            return grammar.isCalledOrder(transcript) ? ItemOpening.action(for: transcript.text, on: screen).map { ($0, nil) } : nil
        }
        // One that is greyed is still the one meant, and a link of the same name is another thing.
        let named = screen.elements.filter { element in
            element.role == .button && [element.title, element.label].contains { $0.map(TextNormalizer.normalize) == name }
        }
        guard named.count == 1, named[0].isEnabled, named[0].actions.contains("AXPress") || named[0].frame != nil else { return nil }
        return (.click(target: .element(named[0].id), button: .left, count: 1), nil)
    }

    /// What the model is told when `keys` took nothing.
    static func nothingTaken(by keys: Action, on system: HostSystem) -> String {
        guard case let .press(combo) = keys, combo.key == "x" else { return EndCheck.Doubt.nothingCopied.note(on: system) }
        return "Nothing was cut: nothing is selected, and the text is as it was. If the request and the screen say which text it is, select it and press "
            + "\(system == .mac ? "cmd+x" : "ctrl+x"). Otherwise ask which."
    }
}
