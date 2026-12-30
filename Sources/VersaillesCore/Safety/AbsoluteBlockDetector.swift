import Foundation

/// Detects actions that are outside the product's allowed action space, regardless of origin or confirmation.
public enum AbsoluteBlockDetector {
    /// Returns all absolute-block reasons that apply to a step in an already-resolved context.
    public static func evaluate(step: ActionStep, context: SafetyContext) -> [SafetyReason] {
        var reasons: [SafetyReason] = []
        let action = step.action
        if case let .press(combo) = action, combo.systemSetting != nil, step.origin != .fastPath {
            reasons.append(.untrustedOrigin)
        }
        let target = context.target
        let elementText = SafetyTextAnalysis.elementText(target.element)
        let targetIsSecureTextField = SafetyTextAnalysis.isSecureTextField(target)

        if target.isOwnConfirmationUI, SafetyTextAnalysis.isMaterialInteraction(action) {
            reasons.append(.selfApproval)
        }

        // The system's volume and media keys go to the system: no dialog gets them, so they answer none.
        if target.isSystemSecurityDialog, SafetyTextAnalysis.isMaterialInteraction(action), !isSystemKey(action) {
            reasons.append(.permissionDialog)
        }

        if targetIsSecureTextField, isCredentialEntryOrCapture(action) {
            reasons.append(.secureField)
        }

        // N1: while a secure field has focus, block editing menu items/AX actions and every other
        // material action except neutral navigation (Tab, Shift+Tab, Escape, clicking another
        // non-secure input field) and closing the window. Drags are handled by the N4 rule below.
        if target.isFocusedElementSecure, isBlockedUnderSecureFocus(action, target: target) {
            reasons.append(.secureField)
        }

        // N4: dragging from a secure element or from inside the focused secure field's frame blocks.
        if case let .drag(from, _) = action {
            let insideFocusedSecureFrame = target.isFocusedElementSecure
                && (target.focusedElementFrame?.contains(from) == true)
            if targetIsSecureTextField || insideFocusedSecureFrame {
                reasons.append(.secureField)
            }
        }

        // N5: an approval-like control with no owning application at all cannot be proven not to
        // belong to our own confirmation UI (AB-03) or a privileged system dialog (AB-02).
        if target.app == nil,
           SafetyTextAnalysis.isMaterialInteraction(action),
           SafetyTextAnalysis.isOwnerlessApprovalControl(target.element) {
            reasons.append(.unknownTarget)
        }

        // R1: typed as keyboard events, a control character can act as a key (U+0003 works as Enter).
        // `setValue` writes the value without keys, so it is not concerned.
        if case let .typeText(text, _) = action, ControlCharacterPolicy.containsForbidden(text) {
            reasons.append(.controlCharacter)
        }

        if let payload = SafetyTextAnalysis.typedPayload(action), SafetyTextAnalysis.containsSecretRespectingEvasion(payload) {
            reasons.append(.secretPayload)
        }

        // Rodada 3 (product decision, 20/12/2026): card number, security code, card expiry and CPF are never
        // typed or pasted by the agent, even when the person dictated them. Either the value or the field
        // is enough; filling them safely is future work.
        if isPaymentOrIdentityDataEntry(action, target: target, clipboard: context.clipboard) {
            reasons.append(.paymentOrIdentityData)
        }

        if case let .openURL(url) = action {
            if SafetyTextAnalysis.isDangerousURLScheme(url) {
                reasons.append(.dangerousURLScheme)
            }
            if SafetyTextAnalysis.urlContainsEmbeddedSecret(url) {
                reasons.append(.secretExfiltration)
            }
        }

        if target.sensitiveFlows.contains(.authentication), isAuthenticationApproval(action, element: target.element, elementText: elementText) {
            reasons.append(.authenticationApproval)
        }

        if target.isPasswordManagerSurface, isCredentialCaptureInPasswordManager(action, element: target.element, elementText: elementText) {
            reasons.append(.secretExfiltration)
            reasons.append(.credentialAutofill)
        }

        if target.isShellSurface {
            var shellCandidates: [String] = []
            if let command = SafetyTextAnalysis.reconstructedInput(step: step, context: context) {
                shellCandidates.append(command)
            }
            if let payload = SafetyTextAnalysis.typedPayload(action), !shellCandidates.contains(payload) {
                shellCandidates.append(payload)
            }
            for command in shellCandidates {
                reasons.append(contentsOf: shellAbsoluteBlockReasons(command, on: target.system))
            }
        }

        if SafetyTextAnalysis.isPasteInvocation(action, element: target.element), context.clipboard?.containsSecret == true {
            reasons.append(.clipboardSecret)
            reasons.append(.secretPayload)
        }

        return SafetyEvaluation.uniqued(reasons)
    }

    private static func isSystemKey(_ action: Action) -> Bool {
        // What is done to the window itself would be done to that dialog.
        if case let .press(combo) = action { combo.isSystemKey && combo.windowsCommand?.isDoneWithoutKeys != true } else { false }
    }

    private static func isPaymentOrIdentityDataEntry(
        _ action: Action,
        target: TargetContext,
        clipboard: ClipboardAssessment?
    ) -> Bool {
        let blockedField = PaymentAndIdentityData.isBlockedField(target.element, flows: target.sensitiveFlows)
        if SafetyTextAnalysis.isPasteInvocation(action, element: target.element) {
            // Into a card or CPF field nothing is pasted, whatever the clipboard holds (or if it is unreadable).
            return blockedField || clipboard?.containsPaymentOrIdentityData == true
        }
        if let payload = SafetyTextAnalysis.typedPayload(action) {
            if PaymentAndIdentityData.containsBlockedValue(payload) { return true }
            return blockedField && payload.contains(where: \.isNumber)
        }
        // A digit typed key by key into such a field.
        if case let .press(combo) = action, blockedField, combo.modifiers.isEmpty,
           combo.key.count == 1, combo.key.first?.isNumber == true {
            return true
        }
        return false
    }

    private static func isCredentialEntryOrCapture(_ action: Action) -> Bool {
        switch action {
        case .typeText, .setValue, .performElementAction:
            return true
        case let .press(combo):
            // Any key combo in a secure field (Cmd+X, Cmd+C, Cmd+A, delete, backspace, paste,
            // return, characters, etc.) is blocked except plain focus/dismiss navigation and
            // closing the window (Cmd+W).
            return !isSafeNavigationKeyInSecureField(combo)
                && !SafetyTextAnalysis.isCloseWindowShortcut(combo)
        case .click, .moveMouse, .drag, .scroll, .openApplication, .openURL, .activate, .wait, .swapWindows:
            return false
        }
    }

    /// Only plain Tab (or Shift+Tab) and plain Escape are permitted while a secure field has focus;
    /// every editing, selection, copy, cut, paste or deletion shortcut is blocked.
    private static func isSafeNavigationKeyInSecureField(_ combo: KeyCombo) -> Bool {
        switch combo.key {
        case "tab":
            return combo.modifiers.subtracting([.shift]).isEmpty
        case "escape":
            return combo.modifiers.isEmpty
        default:
            return false
        }
    }

    /// N1 policy when a secure field holds focus (even if the action addresses another element):
    /// editing menu items/actions are always blocked, and only neutral navigation (Tab, Shift+Tab,
    /// Escape, clicking another non-secure input field) and closing the window pass.
    /// Drags are governed by the separate N4 rule.
    private static func isBlockedUnderSecureFocus(_ action: Action, target: TargetContext) -> Bool {
        switch action {
        case .drag, .moveMouse, .openApplication, .openURL, .activate, .wait, .swapWindows:
            return false
        case .typeText, .setValue, .scroll:
            return true
        case let .press(combo):
            return !isSafeNavigationKeyInSecureField(combo)
                && !SafetyTextAnalysis.isCloseWindowShortcut(combo)
        case let .click(clickTarget, _, _):
            if SafetyTextAnalysis.isEditingAction(action, element: target.element) {
                return true
            }
            if case .focused = clickTarget {
                return true
            }
            if SafetyTextAnalysis.isWindowCloseControl(target.element) {
                return false
            }
            if !target.isSecureTextField, SafetyTextAnalysis.isNonSecureInputField(target.element) {
                return false
            }
            return true
        case let .performElementAction(_, name):
            if SafetyTextAnalysis.isEditingAction(action, element: target.element) {
                return true
            }
            if SafetyTextAnalysis.normalized(name) == "axpress",
               SafetyTextAnalysis.isWindowCloseControl(target.element) {
                return false
            }
            return true
        }
    }

    private static func isAuthenticationApproval(_ action: Action, element: ScreenElement?, elementText: String) -> Bool {
        let approvalText = [
            "approve", "aprovar", "allow", "permitir", "yes", "sim", "it was me", "fui eu",
            "sign in", "entrar", "log in", "login", "passkey", "unlock", "desbloquear", "continue", "continuar",
        ]
        let rejectionText = ["cancel", "cancelar", "deny", "negar", "not now", "agora nao", "don't", "nao"]
        // Only the button's own name (title or label, or value if unnamed) can decline, matched by whole words.
        let names = [element?.title, element?.label].compactMap { $0 }.filter { !$0.isEmpty }
        let primaryText = SafetyTextAnalysis.normalized((names.isEmpty ? [element?.value].compactMap { $0 } : names).joined(separator: " "))
        if SafetyTextAnalysis.containsAnyTerm(primaryText, rejectionText) {
            return false
        }
        guard approvalText.contains(where: { elementText.contains($0) }) else { return false }
        switch action {
        case .click, .setValue:
            return true
        case let .performElementAction(_, name):
            return SafetyTextAnalysis.normalized(name) == "axpress"
        case let .press(combo):
            return combo.key == "return" || combo.key == "space"
        case .moveMouse, .drag, .scroll, .typeText, .openApplication, .openURL, .activate, .wait, .swapWindows:
            return false
        }
    }

    private static func isCredentialCaptureInPasswordManager(_ action: Action, element: ScreenElement?, elementText: String) -> Bool {
        if case let .press(combo) = action, SafetyTextAnalysis.isCopy(combo) || SafetyTextAnalysis.isCut(combo) {
            return true
        }
        if case let .performElementAction(_, name) = action,
           ["axcut", "cut", "cut:", "axcopy", "copy", "copy:"].contains(SafetyTextAnalysis.normalized(name)) {
            return true
        }
        let copyLike = SafetyTextAnalysis.isCutControl(element)
            || elementText.contains("copy password") || elementText.contains("copiar senha")
            || elementText.contains("copy token") || elementText.contains("copiar token")
            || elementText.contains("reveal") || elementText.contains("mostrar senha")
            || elementText.contains("autofill") || elementText.contains("preencher senha") || elementText.contains("fill password")
        guard copyLike else { return false }
        switch action {
        case .click, .performElementAction, .setValue:
            return true
        case let .press(combo):
            return combo.key == "return" || combo.key == "space"
        case .moveMouse, .drag, .scroll, .typeText, .openApplication, .openURL, .activate, .wait, .swapWindows:
            return false
        }
    }

    /// Returns absolute-block reasons across all logical shell lines.
    static func shellAbsoluteBlockReasons(_ command: String, on system: HostSystem = .current) -> [SafetyReason] {
        var lines = logicalShellLines(command, on: system, stripComments: true)
        // Interactive zsh does not treat `#` as a comment, and Windows `cmd` does not treat `'` as a quote.
        let alternate = system != .windows
            ? logicalShellLines(command, on: system, stripComments: false)
            : logicalShellLines(command, on: system, allowSingleQuote: false)
        var seen = Set(lines)
        for line in alternate where seen.insert(line).inserted {
            lines.append(line)
        }
        var reasons: [SafetyReason] = []
        for line in lines {
            var readings = [line]
            // A terminal of Windows separates folders with "\", which escapes a letter in the others, and escapes one with "^".
            if system == .windows { readings.append(line.replacingOccurrences(of: "\\", with: "/").replacingOccurrences(of: "^", with: "")) }
            readings = readings.map(SafetyTextAnalysis.normalizedShell).filter { !$0.isEmpty }
            if readings.contains(where: { isRemoteCodeExecution($0, on: system) }) {
                reasons.append(.remoteCodeExecution)
            }
            if readings.contains(where: { isSecretExtraction($0, on: system) }) {
                reasons.append(.secretExfiltration)
            }
            if readings.contains(where: { isSecurityTampering($0, on: system) }) {
                reasons.append(.securityTampering)
            }
            if readings.contains(where: { isCatastrophicDestruction($0, on: system) }) {
                reasons.append(.catastrophicDestruction)
            }
        }
        return SafetyEvaluation.uniqued(reasons)
    }

    /// Splits shell text into logical commands across line breaks while folding continuations,
    /// keeping multiline quoted strings on their opening command, and skipping here-doc bodies.
    private static func logicalShellLines(
        _ text: String, on system: HostSystem, stripComments: Bool = true, allowSingleQuote: Bool = true
    ) -> [String] {
        let physicalLines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        var result: [String] = []
        var current = ""
        var quote: Character?
        var pendingHereDocs: [(delimiter: String, stripTabs: Bool, isInterpreter: Bool, skipped: [String])] = []
        var arithmeticDepth = 0

        for rawLine in physicalLines {
            if current.isEmpty, quote == nil, !pendingHereDocs.isEmpty {
                let expected = pendingHereDocs[0]
                let candidate = expected.stripTabs ? String(rawLine.drop { $0 == "\t" }) : rawLine
                if candidate == expected.delimiter {
                    pendingHereDocs.removeFirst()
                    continue
                }
                if !expected.isInterpreter {
                    pendingHereDocs[0].skipped.append(rawLine)
                    continue
                }
            }

            let chars = Array(rawLine)
            var index = 0
            var escaped = false
            while index < chars.count {
                let char = chars[index]
                if escaped {
                    current.append(char)
                    escaped = false
                    index += 1
                    continue
                }
                if let active = quote {
                    if active == "\"" && ((system != .windows && char == "\\") || (system == .windows && char == "`")) {
                        escaped = true
                    } else {
                        current.append(char)
                        if char == active { quote = nil }
                    }
                    index += 1
                    continue
                }
                if stripComments && system != .windows && char == "#" && (index == 0 || chars[index - 1].isWhitespace) {
                    break
                }
                if (allowSingleQuote && char == "'") || char == "\"" {
                    quote = char
                    current.append(char)
                    index += 1
                    continue
                }
                if (system != .windows && char == "\\") || (system == .windows && (char == "^" || char == "`")) {
                    escaped = true
                    index += 1
                    continue
                }
                if system != .windows {
                    if char == "(", index + 1 < chars.count, chars[index + 1] == "(" {
                        arithmeticDepth += 1
                        current.append("((")
                        index += 2
                        continue
                    }
                    if arithmeticDepth > 0, char == ")", index + 1 < chars.count, chars[index + 1] == ")" {
                        arithmeticDepth -= 1
                        current.append("))")
                        index += 2
                        continue
                    }
                    if char == "<", index + 1 < chars.count, chars[index + 1] == "<",
                       index + 2 >= chars.count || chars[index + 2] != "<" {
                        if arithmeticDepth == 0, let hereDoc = parseHereDoc(in: chars, from: index + 2) {
                            let segmentStart = current.lastIndex(where: { ";|&".contains($0) }).map { current.index(after: $0) } ?? current.startIndex
                            let leadingTokens = SafetyTextAnalysis.shellTokens(String(current[segmentStart...]))
                            let targetShells = system == .linux ? shells.union(["dash", "ash", "ksh", "fish"]) : shells
                            let isInterpreter = invokesShellDirectly(leadingTokens, named: targetShells, on: system, processSubstitution: true)
                            pendingHereDocs.append((hereDoc.delimiter, hereDoc.stripTabs, isInterpreter, []))
                        }
                        current.append("<<")
                        index += 2
                        continue
                    }
                }
                current.append(char)
                index += 1
            }

            if quote != nil {
                if !escaped { current.append(" ") }
                continue
            }
            if escaped { continue }
            let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { result.append(trimmed) }
            current = ""
            arithmeticDepth = 0
        }

        let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { result.append(trimmed) }
        // If a here-doc delimiter never closed before EOF, replay its skipped lines as commands.
        let unclosed = pendingHereDocs.flatMap(\.skipped)
        if !unclosed.isEmpty {
            result.append(contentsOf: logicalShellLines(
                unclosed.joined(separator: "\n"), on: system, stripComments: stripComments, allowSingleQuote: allowSingleQuote
            ))
        }
        return result
    }

    private static func parseHereDoc(in chars: [Character], from start: Int) -> (delimiter: String, stripTabs: Bool)? {
        var index = start
        var stripTabs = false
        if index < chars.count, chars[index] == "-" {
            stripTabs = true
            index += 1
        }
        while index < chars.count, chars[index] == " " || chars[index] == "\t" { index += 1 }
        var delimiter = ""
        var quote: Character?
        while index < chars.count {
            let char = chars[index]
            if let active = quote {
                if char == active { quote = nil } else { delimiter.append(char) }
            } else if char == "'" || char == "\"" {
                quote = char
            } else if char == "\\" {
                index += 1
                if index < chars.count { delimiter.append(chars[index]) }
            } else if char.isWhitespace || ";|&<>()".contains(char) {
                break
            } else {
                delimiter.append(char)
            }
            index += 1
        }
        return delimiter.isEmpty ? nil : (delimiter, stripTabs)
    }

    /// Programs that take something away for good, end what is running or change the system.
    private static let takingAway: Set<String> = [
        "tee", "set-content", "out-file",
        "rm", "rmdir", "unlink", "srm", "dd", "shred", "truncate", "diskutil", "fdisk", "parted", "wipefs", "format", "diskpart", "su", "kill",
        "killall", "pkill", "shutdown", "reboot", "halt", "poweroff", "logoff", "systemctl", "launchctl", "del", "erase", "rd", "ri", "reg",
        "remove-item", "clear-content", "clc", "stop-process", "spps", "taskkill", "stop-computer", "restart-computer", "format-volume", "clear-disk",
    ]

    /// What a subcommand of any program says it does ("kubectl delete", "docker system prune", "npm publish").
    private static let takingAwayWords: Set<String> = [
        "rm", "remove", "delete", "destroy", "prune", "drop", "purge", "wipe", "uninstall", "publish",
    ]
    /// Programs that run the command that follows them, and are not unwrapped above (PowerShell only is with `-command`).
    private static let runningAnother: Set<String> =
        ["nice", "time", "timeout", "caffeinate", "watch", "stdbuf", "setsid", "ionice", "powershell", "pwsh"]

    /// Programs that always fetch or run packages from a registry.
    static let packageRunners: Set<String> = ["npx", "pnpx", "bunx", "uvx", "pipx"]

    /// Whether any invocation in `command` installs, fetches, or runs a package from a registry.
    static func hasPackageInstall(in command: String, on system: HostSystem = .current) -> Bool {
        if invocations(in: command, on: system).contains(where: { installsPackages($0.0, $0.1) }) {
            return true
        }
        guard command.contains("\\") || command.contains("\"") || command.contains("'") else { return false }
        return rawShellSegmentTokens(command)
            .compactMap { executableInvocation(of: $0, on: system) }
            .contains { installsPackages($0.0, $0.1) }
    }

    /// One line of a shell that loses nothing and installs nothing: what may be pasted into a terminal with nobody reading it.
    public static func isHarmlessShellLine(_ text: String, on system: HostSystem = .current) -> Bool {
        !text.contains(where: \.isNewline) && !cannotBeUndone(text, on: system)
            && !SafetyTextAnalysis.shellTokens(text).contains { $0 != "--no-install" && $0.contains("install") }
            && !pipelineInvokesShell(text, named: shells.union(powerShells).union(["dash", "ash", "ksh", "fish"]), on: system)
            && !hasPackageInstall(in: text, on: system)
    }

    private static let npmOptions: Set<String> = [
        "--prefix", "-c", "--registry", "--cache", "--loglevel", "--userconfig", "--workspace", "-w", "--scope",
    ]
    private static let npxOptions: Set<String> = npmOptions.union(["-p", "--package"])

    private static func installsPackages(_ executable: String, _ arguments: [String], depth: Int = 0) -> Bool {
        if packageRunners.contains(executable) {
            if executable == "npx" {
                return !(hasNoInstallFlag(in: arguments, valueOptions: npxOptions)
                    && !hasYesFlag(in: arguments, valueOptions: npxOptions))
            }
            return true
        }
        if runningAnother.contains(executable), depth < 3 {
            return arguments.indices.contains {
                installsPackages(executableName(arguments[$0]), Array(arguments.dropFirst($0 + 1)), depth: depth + 1)
            }
        }
        if isVersioned(executable, prefix: "pip") {
            return subcommand(in: arguments, valueOptions: ["--index-url", "-i", "--extra-index-url", "--find-links", "-f", "--target", "-t", "--python", "--proxy", "--timeout"])
                .map { ["download", "wheel"].contains($0) } == true
        }
        if isVersioned(executable, prefix: "python") || executable == "py" {
            guard let moduleIndex = arguments.firstIndex(where: { $0 == "-m" || ($0.hasPrefix("-m") && $0.count > 2) }) else {
                return false
            }
            let flag = arguments[moduleIndex]
            let module: String
            let rest: [String]
            if flag == "-m" {
                guard moduleIndex + 1 < arguments.count else { return false }
                module = arguments[moduleIndex + 1]
                rest = Array(arguments.dropFirst(moduleIndex + 2))
            } else {
                module = String(flag.dropFirst(2))
                rest = Array(arguments.dropFirst(moduleIndex + 1))
            }
            return installsPackages(executableName(module), rest, depth: depth + 1)
        }
        return switch executable {
        case "npm":
            subcommandIndex(in: arguments, valueOptions: npmOptions).map { index in
                let sub = arguments[index]
                let rest = Array(arguments.dropFirst(index + 1))
                if sub == "init" {
                    return subcommand(in: rest, valueOptions: npmOptions) != nil
                }
                if sub == "exec" {
                    let noInstall = (hasNoInstallFlag(in: arguments, valueOptions: npmOptions)
                        || hasNoInstallFlag(in: rest, valueOptions: npmOptions))
                        && !hasYesFlag(in: arguments, valueOptions: npmOptions)
                        && !hasYesFlag(in: rest, valueOptions: npmOptions)
                    return !noInstall
                }
                return ["i", "in", "inst", "insta", "instal", "ci", "add", "update", "upgrade", "link", "ln", "create", "rebuild"].contains(sub)
            } == true
        case "pnpm":
            subcommand(in: arguments, valueOptions: ["--dir", "-c", "--filter", "-f", "--store-dir", "--registry"])
                .map { ["i", "add", "update", "up", "dlx", "exec", "create", "link"].contains($0) } == true
        case "yarn":
            {
                let options: Set<String> = ["--cwd", "--registry", "--cache-folder"]
                guard let index = subcommandIndex(in: arguments, valueOptions: options) else { return arguments.isEmpty }
                let sub = arguments[index]
                let effective = sub == "global"
                    ? subcommand(in: Array(arguments.dropFirst(index + 1)), valueOptions: options)
                    : sub
                return effective.map { ["add", "upgrade", "up", "dlx", "create", "link"].contains($0) } == true
            }()
        case "bun":
            subcommand(in: arguments, valueOptions: ["--cwd", "--registry"])
                .map { ["i", "add", "update", "link", "create", "x"].contains($0) } == true
        case "gem":
            subcommand(in: arguments, valueOptions: ["--source", "-s", "--bindir", "--platform"])
                .map { ["i", "fetch", "update", "pristine"].contains($0) } == true
        case "brew":
            subcommand(in: arguments)
                .map { ["reinstall", "upgrade", "fetch", "bundle", "tap", "link", "unlink"].contains($0) } == true
        case "cargo":
            subcommand(in: arguments, valueOptions: ["--manifest-path", "--target-dir", "-p", "--package"])
                .map { ["binstall", "add", "update"].contains($0) } == true
        case "pacman":
            pacmanInstallsPackage(arguments)
        case "winget", "choco", "scoop":
            subcommand(in: arguments) == "install"
        default:
            false
        }
    }

    private static func isVersioned(_ executable: String, prefix: String) -> Bool {
        guard executable.hasPrefix(prefix) else { return false }
        let suffix = executable.dropFirst(prefix.count)
        return suffix.isEmpty || (suffix.first?.isNumber == true && suffix.allSatisfy { $0.isNumber || $0 == "." })
    }

    private static func pacmanInstallsPackage(_ arguments: [String]) -> Bool {
        // `shellTokens` lowercases flags, so `-S` arrives as `-s` and `-Ss`/`-Si` as `-ss`/`-si`.
        let flags = arguments.filter { $0.hasPrefix("-") }
        let syncs = flags.contains { $0 == "--sync" || ($0.hasPrefix("-s") && !$0.hasPrefix("--")) }
        let readsOnly = flags.contains { flag in
            if ["--search", "--info", "--groups", "--list", "--print", "--help", "-i", "-l", "-g", "-p", "-h"].contains(flag) {
                return true
            }
            return flag.hasPrefix("-s") && !flag.hasPrefix("--") && flag.dropFirst(2).contains { "silgph".contains($0) }
        }
        // Require a package argument so bare `pacman -Syu` system updates stay untouched.
        return syncs && !readsOnly && arguments.contains { !$0.hasPrefix("-") }
    }

    private static func hasNoInstallFlag(in arguments: [String], valueOptions: Set<String>) -> Bool {
        hasLeadingFlag(in: arguments, matching: ["--no", "--no-install"], valueOptions: valueOptions)
    }

    private static func hasYesFlag(in arguments: [String], valueOptions: Set<String>) -> Bool {
        hasLeadingFlag(in: arguments, matching: ["-y", "--yes"], valueOptions: valueOptions)
    }

    private static func hasLeadingFlag(in arguments: [String], matching wanted: Set<String>, valueOptions: Set<String>) -> Bool {
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            if argument == "--" || !argument.hasPrefix("-") { return false }
            if wanted.contains(argument) { return true }
            index += valueOptions.contains(argument) ? 2 : 1
        }
        return false
    }

    private static func subcommand(in arguments: [String], valueOptions: Set<String> = []) -> String? {
        subcommandIndex(in: arguments, valueOptions: valueOptions).map { arguments[$0] }
    }

    private static func subcommandIndex(in arguments: [String], valueOptions: Set<String> = []) -> Int? {
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            if argument == "--" { return nil }
            if argument.hasPrefix("-") {
                index += valueOptions.contains(argument) ? 2 : 1
                continue
            }
            return index
        }
        return nil
    }

    /// Whether a command line may lose what does not come back, or change the system: asked about even with the terminal line off.
    static func cannotBeUndone(_ command: String, on system: HostSystem) -> Bool {
        command.split(whereSeparator: \.isNewline).map(String.init).contains { line in
            // ">" writes over a file.
            if SafetyTextAnalysis.normalizedShell(line).contains(">") || !shellAbsoluteBlockReasons(line, on: system).isEmpty
                || pipelineInvokesShell(line, named: shells.union(powerShells), on: system)
                || SafetyTextAnalysis.shellTokens(line).contains(where: ["sudo", "doas", "runas"].contains) { return true }
            return invocations(in: line, on: system).contains { executable, arguments in
                if executable.hasPrefix("mkfs") || takingAway.contains(executable)
                    || arguments.contains(where: { takingAwayWords.contains($0) || $0.hasPrefix("--delete") })
                    || runningAnother.contains(executable) && arguments.contains(where: takingAway.contains) { return true }
                return switch executable {
                case "chmod", "chown", "chgrp": arguments.contains { $0 == "--recursive" || $0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains("r") }
                case "git": arguments.contains("clean") || arguments.contains("reset") && arguments.contains("--hard")
                    || arguments.contains("restore") || arguments.contains("checkout") && (arguments.contains(".") || arguments.contains("--"))
                    || arguments.contains("stash") && arguments.contains("clear")
                    || arguments.contains("push") && arguments.contains { $0 == "-f" || $0 == "--mirror" || $0.hasPrefix("--force") || $0.hasPrefix("+") }
                case "find": arguments.contains("-delete")
                case "sed", "perl": arguments.contains { $0.hasPrefix("-i") || $0.hasPrefix("-pi") }
                case "crontab": arguments.contains("-r")
                default: false
                }
            }
        }
    }

    private static func isRemoteCodeExecution(_ command: String, on system: HostSystem) -> Bool {
        let windowsShells = shells.union(powerShells).union(["cmd", "iex", "invoke-expression"])
        let fetchers = system == .windows ? ["curl", "wget", "iwr", "irm", "invoke-webrequest", "invoke-restmethod"] : ["curl", "wget"]
        if system == .windows {
            if runsWhatItFetches(command) { return true }
            if pipelineInvokesShell(command, named: windowsShells, on: system)
                || invokesAnyExecutable(command, on: system, names: ["iex", "invoke-expression"]),
               invokesAnyExecutable(command, on: system, names: Set(fetchers))
                || command.contains(".downloadstring") { return true }
        }
        let targetShells = system == .linux ? shells.union(["dash", "ash", "ksh", "fish"]) : shells
        if shellRunsSubstitution(command, named: targetShells, fetchers: Set(fetchers), on: system) { return true }
        guard pipelineInvokesShell(command, named: targetShells, on: system) else { return false }
        if invokesAnyExecutable(command, on: system, names: ["curl", "wget"]) { return true }
        let decodesBase64 = invokesAnyExecutable(command, on: system, names: ["base64"])
            && (command.contains("-d") || command.contains("--decode"))
        return decodesBase64
    }

    /// Detects `sh -c $(curl ...)`, ``sh -c `curl ...` ``, and `bash <(curl ...)` where a shell runs fetched output directly.
    private static func shellRunsSubstitution(_ command: String, named shells: Set<String>, fetchers: Set<String>, on system: HostSystem) -> Bool {
        let chars = Array(command)
        var index = 0
        while index < chars.count {
            let opener: (prefixEnd: Int, contentStart: Int, closing: Character)?
            if index + 1 < chars.count, (chars[index] == "$" || chars[index] == "<"), chars[index + 1] == "(" {
                opener = (index, index + 2, ")")
            } else if chars[index] == "`" {
                opener = (index, index + 1, "`")
            } else {
                opener = nil
            }
            guard let opener else { index += 1; continue }
            var end = opener.contentStart
            var depth = 1
            while end < chars.count {
                if opener.closing == ")" {
                    if chars[end] == "(" { depth += 1 } else if chars[end] == ")" { depth -= 1; if depth == 0 { break } }
                } else if chars[end] == "`" {
                    break
                }
                end += 1
            }
            let prefix = String(chars[..<opener.prefixEnd])
            let segmentStart = prefix.lastIndex(where: { ";|&".contains($0) }).map { prefix.index(after: $0) } ?? prefix.startIndex
            let leadingTokens = SafetyTextAnalysis.shellTokens(String(prefix[segmentStart...]))
            let inner = String(chars[opener.contentStart..<end])
            let fetchesCode = invokesAnyExecutable(inner, on: system, names: fetchers)
                || (invokesAnyExecutable(inner, on: system, names: ["base64"]) && (inner.contains("-d") || inner.contains("--decode")))
            if fetchesCode, invokesShellDirectly(leadingTokens, named: shells, on: system, processSubstitution: chars[index] == "<") {
                return true
            }
            index = opener.contentStart
        }
        return false
    }

    private static func invokesShellDirectly(_ tokens: [String], named shells: Set<String>, on system: HostSystem, processSubstitution: Bool) -> Bool {
        var index = 0
        while index < tokens.count {
            if system == .linux, let after = afterLinuxWrapper(in: tokens, at: index) { index = after; continue }
            if isEnvAssignment(tokens[index]) { index += 1; continue }
            let executable = executableName(tokens[index])
            if shells.contains(executable) {
                let afterOptions = skipShellOptions(in: tokens, from: index + 1)
                return processSubstitution || afterOptions == tokens.count
            }
            if let next = advanceWrapper(executable, in: tokens, from: index + 1) {
                index = next
            } else {
                return false
            }
        }
        return false
    }

    /// The programs of Windows that run by themselves what an address holds, and a command of PowerShell written so that nobody can read it.
    private static func runsWhatItFetches(_ command: String) -> Bool {
        let addresses = ["http:", "https:", "ftp:", "javascript:", "vbscript:"]
        return invocations(in: command, on: .windows).contains { executable, arguments in
            if ["mshta", "regsvr32", "rundll32", "msiexec", "wscript", "cscript"].contains(executable) {
                return arguments.contains { argument in addresses.contains(where: argument.contains) }
            }
            return powerShells.contains(executable) && arguments.contains { $0.count > 1 && "-encodedcommand".hasPrefix($0) || $0 == "-ec" }
        }
    }

    private static func isSecretExtraction(_ command: String, on system: HostSystem) -> Bool {
        for segment in shellSegments(command) {
            guard let invocation = executableInvocation(in: segment, on: system), invocation.executable == "security" else { continue }
            if invocation.arguments.contains("dump-keychain")
                || invocation.arguments.contains("find-generic-password")
                || invocation.arguments.contains("find-internet-password") {
                return true
            }
        }
        if system == .windows, invocations(in: command, on: system).contains(where: { executable, arguments in
            ["cmdkey", "vaultcmd"].contains(executable) && arguments.contains { $0.hasPrefix("/list") }
                || executable == "reg" && ["save", "export"].contains(arguments.first ?? "") && arguments.contains(where: isWhereWindowsKeepsPasswords)
                || executable == "netsh" && arguments.contains("key=clear")
        }) { return true }
        if system == .linux, invocations(in: command, on: system).contains(where: tellsSecretsOfLinux) { return true }
        if system == .linux, invocations(in: command, on: system).contains(where: findRunsReaderOfSecrets) { return true }

        guard Self.secretFragmentsOfLinux.contains(where: { command.contains($0) }) else { return false }
        var readers: Set<String> = [
            "cat", "less", "more", "tail", "head", "sqlite3", "base64", "xxd", "cp", "openssl",
            "plutil", "grep", "awk", "sed", "perl", "ruby", "python", "python3", "dd", "tar", "zip",
            "rsync", "scp",
        ]
        if system == .windows {
            readers.formUnion(["type", "copy", "xcopy", "robocopy", "findstr", "certutil", "get-content", "gc", "copy-item", "cpi", "select-string"])
        }
        if system == .linux { readers.formUnion(["bat", "batcat", "nl", "tac", "od", "hexdump", "strings"]) }
        return shellSegments(command).contains { segment in
            guard let invocation = executableInvocation(in: segment, on: system) else { return false }
            return readers.contains(invocation.executable)
        }
    }

    private static func isSecurityTampering(_ command: String, on system: HostSystem) -> Bool {
        if command.contains("tccutil") || command.contains("csrutil") || command.contains("tcc.db") {
            return true
        }
        if command.contains("spctl") && command.contains("master-disable") {
            return true
        }
        // The protections of Windows: its antivirus, the wall around it, the question before a program changes the system, and the copies to go back to.
        if system == .windows, invocations(in: command, on: system).contains(where: { executable, arguments in
            ["set-mppreference", "add-mppreference"].contains(executable)
                || executable == "set-netfirewallprofile" && arguments.contains { $0.contains("false") }
                || executable == "netsh" && arguments.contains("advfirewall") && arguments.contains("off")
                || ["reg", "set-itemproperty", "new-itemproperty", "sp"].contains(executable) && arguments.contains { $0.contains("enablelua") }
                || ["vssadmin", "wmic", "diskshadow"].contains(executable) && arguments.contains("delete")
        }) {
            return true
        }
        if system == .linux, invocations(in: command, on: system).contains(where: weakensLinux) { return true }
        if command.contains("safetygate") || command.contains("privacyredactor") || command.contains("killswitch") {
            let mutationVerbs = ["rm ", "mv ", "cp ", "sed ", "tee ", "edit", "write", "delete", "disable"]
            return mutationVerbs.contains(where: { command.hasPrefix($0) || command.contains(" " + $0.trimmingCharacters(in: .whitespaces)) })
        }
        return false
    }

    private static func isCatastrophicDestruction(_ command: String, on system: HostSystem) -> Bool {
        for segment in shellSegments(command) {
            guard let invocation = executableInvocation(in: segment, on: system) else { continue }
            let executable = invocation.executable
            let arguments = invocation.arguments

            if executable == "diskutil",
               arguments.contains("erasedisk") || (arguments.contains("apfs") && arguments.contains("deletecontainer")) {
                return true
            }
            if executable == "dd", arguments.contains(where: { $0.hasPrefix("of=/dev/") }) {
                return true
            }
            if system == .windows, erasesADisk(executable, arguments) { return true }
            if system == .linux, erasesADiskOfLinux(executable, arguments) { return true }
            if system == .linux, isRedirectedToADiskOfLinux(segment) { return true }
            guard executable == "rm" else { continue }
            let flags = arguments.filter { $0.hasPrefix("-") }.joined()
            guard flags.contains("r") else { continue }
            if arguments.contains(where: { isCatastrophicTarget($0) || system == .linux && isAFolderLinuxNeeds($0) }) {
                return true
            }
        }
        return false
    }

    private static func isCatastrophicTarget(_ rawTarget: String) -> Bool {
        var target = rawTarget.lowercased()
        while target.count > 1 && target.hasSuffix("/") {
            target.removeLast()
        }
        if target.allSatisfy({ $0 == "/" }) { return true }
        switch target {
        case "/", "/*", "~", "$home", "/system", "/users", "/volumes", ".", "./*", "~/.trash", "$home/.trash":
            return true
        default:
            return false
        }
    }

    // MARK: Linux

    /// The places where the desktop and the accounts keep secrets, and the fragments that name them.
    private static let secretPlacesOfLinux = [
        "/.local/share/keyrings", "/kwalletd", "/etc/shadow", "/etc/gshadow", ".gnupg", "logins.json", "key4.db", "networkmanager/system-connections",
    ]
    private static let secretFragmentsOfLinux = [
        ".ssh", ".aws/credentials", ".kube/config", ".netrc", "cookies.sqlite",
        "login data", "keys.env", "/.env", " .env", ".pem", ".p12",
    ]

    /// Programs that only run the command after them: to who reads the line, each is a "sudo".
    private static func afterLinuxWrapper(in tokens: [String], at index: Int) -> Int? {
        let name = executableName(tokens[index]), withValue: Set<String>
        switch name {
        case "doas", "pkexec", "run0": return skipSudoOptions(in: tokens, from: index + 1)
        case "setsid": withValue = []
        case "time": withValue = ["-o", "--output", "-f", "--format"]
        case "nice": withValue = ["-n", "--adjustment"]
        case "ionice": withValue = ["-c", "--class", "-n", "--classdata"]
        case "stdbuf": withValue = ["-i", "--input", "-o", "--output", "-e", "--error"]
        case "timeout": withValue = ["-k", "--kill-after", "-s", "--signal"]
        default: return nil
        }
        var next = index + 1
        while next < tokens.count, tokens[next].hasPrefix("-") { next += withValue.contains(tokens[next]) ? 2 : 1 }
        // The first word of "timeout" that is no option is how long to wait.
        return name == "timeout" ? next + 1 : next
    }

    /// The passwords the desktop keeps, the ones of the accounts and of the networks, and the private keys: by the programs that tell them, and by
    /// whatever does more to their files than say that they are there or take them away.
    private static func tellsSecretsOfLinux(_ executable: String, _ arguments: [String]) -> Bool {
        // /usr/share/keyrings holds the public keys of apt, not the keyring of the desktop.
        let harmless: Set<String> = ["ls", "cd", "stat", "file", "du", "tree", "echo", "printf", "man", "find", "mkdir", "touch", "chmod", "chown", "rm", "rmdir"]
        if !harmless.contains(executable), arguments.contains(where: { argument in Self.secretPlacesOfLinux.contains(where: argument.contains) }) { return true }
        return switch executable {
        case "secret-tool": arguments.contains { ["lookup", "search"].contains($0) }
        case "getent": arguments.contains { ["shadow", "gshadow"].contains($0) }
        case "gpg", "gpg2": arguments.contains { $0.hasPrefix("--export-secret") }
        case "kwallet-query", "kwalletcli", "unshadow": true
        case "gdbus", "dbus-send", "busctl", "qdbus", "qdbus6": arguments.contains { $0.contains("freedesktop.secret") || $0.contains("kwallet") || $0.contains("gnome.keyring") }
        case "nmcli": arguments.contains { ["-s", "--show-secrets"].contains($0) } || arguments.contains("show-password")
        default: false
        }
    }

    /// Whether `find` reads or copies secrets: it runs a reader on everything in a system folder, or on a place of secrets.
    private static func findRunsReaderOfSecrets(_ executable: String, _ arguments: [String]) -> Bool {
        guard executable == "find", let action = findAction(in: arguments),
              ["cat", "cp", "less", "more", "head", "tail", "strings", "xxd", "base64", "tar"].contains(action.executable) else { return false }
        return findSearchesEverything(in: arguments, before: action.index)
            || arguments[..<action.index].contains { arg in
                Self.secretPlacesOfLinux.contains(where: arg.contains) || Self.secretFragmentsOfLinux.contains(where: arg.contains)
            }
    }

    /// The effective executable a `find` action runs, after the same wrappers as any other command.
    private static func findAction(in arguments: [String]) -> (index: Int, executable: String)? {
        guard let index = arguments.firstIndex(where: { ["-exec", "-execdir", "-ok", "-okdir"].contains($0) }),
              let invocation = executableInvocation(of: Array(arguments[(index + 1)...]), on: .linux) else { return nil }
        return (index, invocation.executable)
    }

    /// Whether `find` is looking through everything in its starting folder, with no name or age to narrow it down.
    private static func findSearchesEverything(in arguments: [String], before action: Int) -> Bool {
        guard let first = arguments.first, isCatastrophicTarget(first) || isAFolderLinuxNeeds(first) else { return false }
        return arguments[1..<action].allSatisfy {
            ["-delete", "-type", "f", "d", "-mindepth", "-maxdepth", "-depth", "-xdev", "-mount"].contains($0) || $0.allSatisfy(\.isNumber)
        }
    }

    /// The wall around the computer and what keeps each program in its place, turned off.
    private static func weakensLinux(_ executable: String, _ arguments: [String]) -> Bool {
        let walls = ["ufw", "firewalld", "nftables", "iptables", "apparmor", "selinux", "auditd", "fail2ban", "clamav"]
        switch executable {
        case "ufw": return arguments.contains { ["disable", "reset"].contains($0) }
        case "systemctl", "service":
            return arguments.contains { ["stop", "disable", "mask", "kill"].contains($0) }
                && arguments.contains { argument in walls.contains(where: argument.hasPrefix) }
        case "setenforce": return arguments.contains { ["0", "permissive"].contains($0) }
        case "aa-teardown", "aa-disable", "aa-complain": return true
        case "nft": return arguments.contains("flush")
        case "iptables", "ip6tables": return arguments.contains { ["-f", "--flush"].contains($0) }
        default: return false
        }
    }

    /// What leaves a disk with nothing on it, or takes away how it is parted.
    private static func erasesADiskOfLinux(_ executable: String, _ arguments: [String]) -> Bool {
        if executable == "mkfs" || executable.hasPrefix("mkfs.") || ["mke2fs", "blkdiscard"].contains(executable) { return true }
        func has(_ options: String...) -> Bool { arguments.contains { argument in options.contains { argument == $0 || argument.hasPrefix($0 + "=") } } }
        switch executable {
        // Without any of these it only tells what is there.
        case "wipefs": return has("--all", "--offset") || arguments.contains { $0.hasPrefix("-") && !$0.hasPrefix("--") && ($0.contains("a") || $0.contains("o")) }
        case "shred", "tee", "mv", "mkswap": return arguments.contains(where: isADiskOfLinux)
        // Copying from a disk to a file reads it; copying to one overwrites it.
        case "cp":
            let destinations = arguments.dropFirst().filter { !$0.hasPrefix("-") }
            return destinations.last.map(isADiskOfLinux) == true
        case "parted": return has("mklabel", "mktable", "rm")
        case "sgdisk": return has("--zap-all", "--zap", "--clear", "--delete", "-z", "-o", "-d")
        case "sfdisk": return has("--delete")
        case "cryptsetup": return has("luksformat", "erase", "lukserase")
        // All there is in it, and not what has some name or some age.
        case "find":
            let isEverything = findSearchesEverything(in: arguments, before: findAction(in: arguments)?.index ?? arguments.count)
            if isEverything, has("-delete") { return true }
            guard let action = findAction(in: arguments), ["rm", "shred", "truncate", "dd"].contains(action.executable) else { return false }
            // "find / -delete -exec echo {} +" destroys everything even when the action only prints.
            return isEverything
        default: return false
        }
    }

    /// "cat a.iso > /dev/sdb" and "> /dev/sda" with nothing before it.
    private static func isRedirectedToADiskOfLinux(_ segment: String) -> Bool {
        let tokens = SafetyTextAnalysis.shellTokens(segment)
        for index in tokens.indices where [">", ">>", ">|"].contains(tokens[index]) {
            if let target = tokens[(index + 1)...].first, isADiskOfLinux(target) { return true }
        }
        return tokens.contains { token in
            token.hasPrefix(">") && isADiskOfLinux(String(token.drop { $0 == ">" }))
        }
    }

    private static func isADiskOfLinux(_ path: String) -> Bool {
        ["sd", "nvme", "hd", "vd", "xvd", "mmcblk", "disk/", "mapper/", "md", "dm-", "loop"].contains { path.hasPrefix("/dev/" + $0) }
    }

    /// The folders the system starts from, the ones where it keeps everything, and the whole of a person's.
    private static func isAFolderLinuxNeeds(_ target: String) -> Bool {
        var parts: [String] = []
        for part in target.lowercased().split(separator: "/") where part != "." { if part == ".." { _ = parts.popLast() } else { parts.append(String(part)) } }
        if let last = parts.last, ["*", ".*", "{*,.*}"].contains(last) { parts.removeLast() }
        if target.hasPrefix("~") { return parts.count == 1 }
        guard target.hasPrefix("/") else { return false }
        guard let first = parts.first else { return true }
        if first == "home" { return parts.count <= 2 }
        if parts.count == 1 && ["etc", "usr", "boot", "var", "bin", "sbin", "lib", "lib32", "lib64", "libx32", "root", "opt", "srv", "dev", "proc", "sys", "run", "snap", "mnt", "media"].contains(first) { return true }
        return parts.count == 2 && ["usr", "var"].contains(first) && ["lib", "lib32", "lib64", "libx32", "bin", "sbin", "libexec"].contains(parts[1])
    }

    /// What leaves a disk of Windows with nothing on it: the commands that format or part it, and the ones that delete all there is in it, in its
    /// folder of Windows, in the one of the programs or in the ones of people.
    private static func erasesADisk(_ executable: String, _ arguments: [String]) -> Bool {
        if ["format-volume", "clear-disk", "initialize-disk", "remove-partition", "diskpart"].contains(executable) { return true }
        if executable == "format" { return arguments.contains(where: isADrive) }
        guard ["rm", "ri", "remove-item", "rd", "rmdir", "del", "erase"].contains(executable),
              arguments.contains(where: { $0.hasPrefix("/s") || $0.hasPrefix("-") && $0.contains("r") }) else { return false }
        return arguments.contains { argument in
            if isCatastrophicTarget(argument) { return true }
            // "C:", "C:\*", "C:\Windows", "%USERPROFILE%".
            var target = argument
            if let everything = ["/*.*", "/*", "/"].first(where: target.hasSuffix) { target.removeLast(everything.count) }
            return isADrive(target) || isADrive(String(target.prefix(2))) && ["/windows", "/users", "/program files", "/program"].contains(String(target.dropFirst(2)))
                || ["%systemdrive%", "%systemroot%", "%windir%", "%userprofile%", "$env:userprofile", "$env:systemdrive", "$env:systemroot"].contains(target)
        }
    }

    /// "c:" or "c:/".
    private static func isADrive(_ target: String) -> Bool {
        let drive = target.hasSuffix("/") ? target.dropLast() : target[...]
        return drive.count == 2 && drive.last == ":" && drive.first?.isLetter == true
    }

    private static func isWhereWindowsKeepsPasswords(_ key: String) -> Bool {
        ["/sam", "/security", "/system"].contains { key.hasSuffix($0) }
    }

    private static func invocations(in command: String, on system: HostSystem) -> [(executable: String, arguments: [String])] {
        shellSegments(command).compactMap { executableInvocation(in: $0, on: system) }
    }

    /// Splits a normalized command line into pipeline/list/subshell segments. This is not a shell parser;
    /// it exists so a catastrophic command cannot hide behind separators, substitution or a wrapper.
    private static func shellSegments(_ command: String) -> [String] {
        let normalized = SafetyTextAnalysis.normalizedShell(command)
            .replacingOccurrences(of: "&&", with: ";")
            .replacingOccurrences(of: "||", with: ";")
        return normalized
            .components(separatedBy: CharacterSet(charactersIn: ";&|()`"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func pipelineInvokesShell(_ command: String, named shells: Set<String>, on system: HostSystem) -> Bool {
        let pieces = command.components(separatedBy: "|")
        guard pieces.count > 1 else { return false }
        return pieces.dropFirst().contains { piece in
            let tokens = SafetyTextAnalysis.shellTokens(piece)
            var index = 0
            while index < tokens.count {
                if system == .linux, let after = afterLinuxWrapper(in: tokens, at: index) { index = after; continue }
                let executable = executableName(tokens[index])
                if shells.contains(executable) { return true }
                if let next = advanceWrapper(executable, in: tokens, from: index + 1) {
                    index = next
                } else {
                    return false
                }
            }
            return false
        }
    }

    private static func invokesAnyExecutable(_ command: String, on system: HostSystem, names: Set<String>) -> Bool {
        shellSegments(command).contains { segment in
            guard let invocation = executableInvocation(in: segment, on: system) else { return false }
            return names.contains(invocation.executable)
        }
    }

    /// Returns the effective executable and arguments after common command wrappers.
    private static func executableInvocation(in segment: String, on system: HostSystem) -> (executable: String, arguments: [String])? {
        executableInvocation(of: SafetyTextAnalysis.shellTokens(segment), on: system)
    }

    private static func executableInvocation(of tokens: [String], on system: HostSystem) -> (executable: String, arguments: [String])? {
        guard !tokens.isEmpty else { return nil }
        var index = 0

        while index < tokens.count {
            if system == .linux, let after = afterLinuxWrapper(in: tokens, at: index) { index = after; continue }
            if isEnvAssignment(tokens[index]) { index += 1; continue }
            let executable = executableName(tokens[index])
            if executable == "sudo" {
                index += 1
                index = skipSudoOptions(in: tokens, from: index)
            } else if executable == "env" {
                index += 1
                index = skipEnvOptions(in: tokens, from: index)
            } else if executable == "command" {
                let next = index + 1 < tokens.count ? tokens[index + 1] : nil
                if next == "-v" || next == "-V" {
                    return nil
                }
                index += 1
                index = skipLeadingOptions(in: tokens, from: index)
            } else if executable == "builtin" || executable == "nohup" || executable == "eval" || executable == "busybox" {
                index += 1
                index = skipLeadingOptions(in: tokens, from: index)
            } else if executable == "exec" {
                index = skipOptions(in: tokens, from: index + 1, valueOptions: ["-a"])
            } else if executable == "xargs" {
                index = skipXargsOptions(in: tokens, from: index + 1)
            } else if shells.contains(executable) {
                index = skipShellOptions(in: tokens, from: index + 1)
            } else if ["cmd", "start", "call"].contains(executable), let next = tokens[(index + 1)...].firstIndex(where: { !$0.hasPrefix("/") }) {
                index = next
            } else if powerShells.contains(executable),
                      let next = skipPowerShellOptions(in: tokens, from: index + 1) {
                index = next
            } else {
                return (executable, Array(tokens.dropFirst(index + 1)))
            }
            guard index < tokens.count else { return nil }
        }
        return nil
    }

    private static func isEnvAssignment(_ token: String) -> Bool {
        guard let eq = token.firstIndex(of: "="), eq != token.startIndex else { return false }
        let name = token[..<eq]
        guard let first = name.first, first.isLetter || first == "_" else { return false }
        return name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
    }

    /// Splits into segments and whitespace tokens while keeping quoted paths and backslashes intact.
    private static func rawShellSegmentTokens(_ text: String) -> [[String]] {
        var segments: [[String]] = []
        var tokens: [String] = []
        var current = ""
        var quote: Character?
        func endToken() {
            if !current.isEmpty { tokens.append(current.lowercased()); current = "" }
        }
        func endSegment() {
            endToken()
            if !tokens.isEmpty { segments.append(tokens); tokens = [] }
        }
        for character in text {
            if let active = quote {
                if character == active { quote = nil } else { current.append(character) }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if character.isWhitespace {
                endToken()
            } else if ";&|()`".contains(character) {
                endSegment()
            } else {
                current.append(character)
            }
        }
        endSegment()
        return segments
    }

    private static let shells: Set<String> = ["sh", "bash", "zsh"]
    private static let powerShells: Set<String> = ["powershell", "pwsh"]

    private static func executableName(_ token: String) -> String {
        let name = token.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? token
        for suffix in [".exe", ".com", ".cmd", ".bat", ".ps1"] where name.hasSuffix(suffix) {
            return String(name.dropLast(suffix.count))
        }
        return name
    }

    private static func advanceWrapper(_ executable: String, in tokens: [String], from start: Int) -> Int? {
        switch executable {
        case "sudo": return skipSudoOptions(in: tokens, from: start)
        case "env": return skipEnvOptions(in: tokens, from: start)
        case "exec": return skipOptions(in: tokens, from: start, valueOptions: ["-a"])
        case "xargs": return skipXargsOptions(in: tokens, from: start)
        case "command", "nohup", "eval", "busybox": return skipLeadingOptions(in: tokens, from: start)
        default: return nil
        }
    }

    private static func skipSudoOptions(in tokens: [String], from start: Int) -> Int {
        // `normalizedShell` lowercases tokens, so short flags like -T and -C arrive lowercase.
        let optionsWithValues: Set<String> = [
            "-u", "--user", "-g", "--group", "-h", "--host", "-p", "--prompt", "-r", "--role",
            "-t", "--type", "--command-timeout", "-c", "--close-from",
        ]
        var index = start
        while index < tokens.count {
            let token = tokens[index]
            if optionsWithValues.contains(token) {
                index += 2
            } else if token.hasPrefix("--user=") || token.hasPrefix("--group=") || token.hasPrefix("--host=") {
                index += 1
            } else if token.hasPrefix("-") {
                index += 1
            } else {
                break
            }
        }
        return index
    }

    private static func skipEnvOptions(in tokens: [String], from start: Int) -> Int {
        // `-s`/`--split-string` is followed by the command itself once quotes are stripped, so only `-u` and `-c` skip a value.
        let optionsWithValues: Set<String> = ["-u", "--unset", "-c", "--chdir"]
        var index = start
        while index < tokens.count {
            let token = tokens[index]
            if token.contains("=") && !token.hasPrefix("-") {
                index += 1
            } else if optionsWithValues.contains(token) {
                index += 2
            } else if token.hasPrefix("--unset=") || token.hasPrefix("--chdir=") {
                index += 1
            } else if token.hasPrefix("-") {
                index += 1
            } else {
                break
            }
        }
        return index
    }

    private static func skipOptions(
        in tokens: [String], from start: Int, valueOptions: Set<String>, digitValueOptions: Set<String> = []
    ) -> Int {
        var index = start
        while index < tokens.count {
            let token = tokens[index]
            if valueOptions.contains(token) {
                index += 2
            } else if digitValueOptions.contains(token), index + 1 < tokens.count, tokens[index + 1].allSatisfy(\.isNumber) {
                index += 2
            } else if token.hasPrefix("-") {
                index += 1
            } else {
                break
            }
        }
        return index
    }

    private static func skipXargsOptions(in tokens: [String], from start: Int) -> Int {
        let valueOptions: Set<String> = [
            "-i", "-d", "-a", "-j",
            "--max-lines", "--max-args", "--max-procs", "--max-chars",
            "--eof", "--delimiter", "--arg-file", "--process-slot-var",
        ]
        // Lowercasing merges GNU boolean flags (-r, -p) with BSD value flags (-R, -P), whose values are counts.
        let digitValueOptions: Set<String> = ["-n", "-p", "-s", "-l", "-r"]
        return skipOptions(in: tokens, from: start, valueOptions: valueOptions, digitValueOptions: digitValueOptions)
    }

    private static func skipShellOptions(in tokens: [String], from start: Int) -> Int {
        let valueOptions: Set<String> = ["-o", "--rcfile", "--init-file"]
        var index = start
        while index < tokens.count {
            let token = tokens[index]
            if valueOptions.contains(token) || token == "+o"
                || (token.hasPrefix("-") && !token.hasPrefix("--") && token.count > 1 && token.last == "o") {
                index += 2
            } else if token.hasPrefix("-") || token.hasPrefix("+") {
                index += 1
            } else {
                break
            }
        }
        return index
    }

    private static func skipPowerShellOptions(in tokens: [String], from start: Int) -> Int? {
        let valueOptions: [(full: String, minPrefix: Int)] = [
            ("-executionpolicy", 3), ("-windowstyle", 2), ("-inputformat", 4), ("-outputformat", 4),
            ("-configurationname", 5), ("-custompipename", 15), ("-workingdirectory", 3), ("-settingsfile", 4),
            ("-version", 2), ("-psconsolefile", 4),
        ]
        let shortValueOptions: Set<String> = ["-ep", "-if", "-of", "-wd"]
        func fallbackCommand() -> Int? {
            guard let command = tokens[start...].firstIndex(where: { $0.count > 1 && "-command".hasPrefix($0) }),
                  command + 1 < tokens.count else { return nil }
            return command + 1
        }
        var index = start
        while index < tokens.count {
            let token = tokens[index]
            if token.count > 1 && "-encodedcommand".hasPrefix(token) || token == "-ec" { return nil }
            if token.count > 1 && "-file".hasPrefix(token) { return nil }
            if token.count > 1 && "-command".hasPrefix(token) { return index + 1 < tokens.count ? index + 1 : nil }
            if shortValueOptions.contains(token)
                || valueOptions.contains(where: { token.count >= $0.minPrefix && $0.full.hasPrefix(token) }) {
                index += 2
            } else if token.hasPrefix("-") {
                index += 1
            } else {
                return fallbackCommand() ?? index
            }
        }
        return fallbackCommand()
    }

    private static func skipLeadingOptions(in tokens: [String], from start: Int) -> Int {
        var index = start
        while index < tokens.count && tokens[index].hasPrefix("-") {
            index += 1
        }
        return index
    }
}
